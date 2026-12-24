/// The project's configuration: `lyn.json`, with the keys and defaults that every Lyn port has (docs/project-structure.md).
library;

import 'dart:convert';
import 'dart:io';
import '../compiler/source_file.dart';
import '../dev/mask.dart';
import 'env.dart';

/// A `lyn.json` that can't be used at all: running without it could leave an app without its sign-in and access rules.
class LynConfigException implements Exception {
  final String message;
  const LynConfigException(this.message);

  @override
  String toString() => message;
}

class LynConfig {
  static const int defaultPort = 8080;

  final String root;

  /// The app's name (`name`), null when lyn.json gives none.
  final String? name;

  /// The first source folder.
  final String uiDir;
  final List<String>? _sourceDirs;
  final String? pagesDir;

  /// What the generators name source files (`extension`): `lynd` or `ldart`. Files of both are read.
  final String extension;
  final String? _componentsDir;
  final String cacheDir;
  final String publicDir;
  final String storageDir;

  /// The SQLite file that is used when the bootstrap file connects no database (`database`), null for none.
  final String? databaseFile;
  final String migrationsDir;
  final String navigation; // 'spa' or 'mpa'
  final String? bootstrap;
  final int port;
  final bool dev;
  final bool admin;
  final bool studio;
  /// Where the services are, by name: one address, or several with commas between them.
  final Map<String, String> services;

  /// What is wrong in lyn.json, one line per key. The key's default is used, and the others count.
  final List<String> problems;

  /// The old names that lyn.json and the folders have, with the new ones.
  final List<String> renamed;

  const LynConfig({
    required this.root,
    required this.uiDir,
    List<String>? sourceDirs,
    this.pagesDir,
    this.extension = 'lynd',
    String? componentsDir,
    required this.cacheDir,
    required this.publicDir,
    required this.storageDir,
    this.databaseFile,
    required this.migrationsDir,
    String navigation = 'spa',
    this.bootstrap,
    this.port = defaultPort,
    this.dev = false,
    this.admin = false,
    this.studio = false,
    String? name,
    String? title,
    this.services = const {},
    this.problems = const [],
    this.renamed = const [],
  })  : _sourceDirs = sourceDirs,
        _componentsDir = componentsDir,
        navigation = navigation == 'spa' ? 'spa' : 'mpa',
        name = name ?? title;

  /// The source folders (`sources`): every .lynd file in them belongs to the app.
  List<String> get sourceDirs => _sourceDirs ?? [uiDir];

  /// Where `lynd make`, `ui:add` and Studio put components.
  String get componentsDir => _componentsDir ?? '$uiDir${Platform.pathSeparator}components';

  /// The title of a page that sets none: the app's name in lyn.json, else APP_NAME, else its folder's.
  String get title => [name, Env.get('APP_NAME'), root.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull].nonNulls.map((s) => s.trim()).firstWhere((s) => s.isNotEmpty, orElse: () => 'App');

  static LynConfig load(String rootDir, {bool? dev, bool? admin, bool? studio}) {
    final root = _clean(Directory(rootDir).absolute.path);
    Env.load(root);
    final file = File(_join(root, 'lyn.json'));
    final keys = _Keys(file.existsSync() ? _read(file) : const {});

    final sources = [for (final rel in keys.sources()) _join(root, rel)];
    final ui = sources.first;
    final pages = keys.folderOrNone('pages');
    // Everything in it is served, so it can't be the project's folder, with the database and the source code
    String? public(String? rel) {
      if (rel == null) return null;
      final dir = _join(root, rel);
      if (root != dir && !root.startsWith('$dir${Platform.pathSeparator}') && dir != '/') return dir;
      keys.problems.add('"public" must be a folder of its own, as all of it is served: using "public"');
      return null;
    }

    final publicDir = public(keys.path('public')) ?? _join(root, 'public');
    var migrations = keys.path('migrations');
    if (migrations == null) {
      migrations = 'database/migrations';
      if (!Directory(_join(root, migrations)).existsSync() && Directory(_join(root, 'migrations')).existsSync()) {
        migrations = 'migrations';
        keys.renamed.add('the folder migrations/ is now database/migrations/');
      }
    }
    var bootstrap = keys.bootstrap();
    if (bootstrap == null && File(_join(root, 'app/boot.dart')).existsSync()) bootstrap = 'app/boot.dart';
    var database = keys.path('database');
    final scheme = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]+:').firstMatch(database ?? '')?[0];
    if (database != null && scheme != null) {
      final path = database.substring(scheme.length).replaceFirst(RegExp('^//'), ''); // (sqlite:///srv/app.sqlite)
      if (scheme.toLowerCase() != 'sqlite:' || path.trim().isEmpty) {
        throw LynConfigException('lyn.json: "database" is the path of an SQLite file, such as "database/app.sqlite", and not '
            '${Mask.secrets(database)}. Connect any other database in the bootstrap file');
      }
      database = path;
    }

    final isProd = Env.isProduction();
    final effectiveDev = isProd ? false : (dev ?? keys.flag('dev') ?? false);
    return LynConfig(
      root: root,
      uiDir: ui,
      sourceDirs: sources,
      pagesDir: pages == '' ? null : (pages == null ? _inSource(ui, 'pages') : _join(root, pages)),
      componentsDir: switch (keys.path('components')) { final rel? => _join(root, rel), _ => _inSource(ui, 'components') },
      extension: keys.extension(),
      cacheDir: _join(root, keys.path('cache') ?? '.lyn-cache'),
      publicDir: publicDir,
      storageDir: _join(root, keys.path('storage') ?? 'storage'),
      databaseFile: database == null || database == ':memory:' ? database : _join(root, database),
      migrationsDir: _join(root, migrations),
      navigation: keys.navigation(),
      bootstrap: bootstrap == null ? null : _join(root, bootstrap),
      port: keys.port(),
      dev: effectiveDev,
      admin: admin ?? keys.flag('admin') ?? false,
      studio: isProd ? false : (studio ?? effectiveDev),
      name: keys.appName(),
      services: keys.services(),
      problems: keys.problems,
      renamed: keys.renamed,
    );
  }

  static Map<String, dynamic> _read(File file) {
    var text = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    if (text.trim().isEmpty) return const {};
    final Object? found;
    try {
      found = jsonDecode(text);
    } on FormatException catch (e) {
      final before = text.substring(0, (e.offset ?? 0).clamp(0, text.length));
      throw LynConfigException('${file.path} is not valid JSON (line ${'\n'.allMatches(before).length + 1}): ${e.message}');
    }
    if (found is Map<String, dynamic>) return found;
    throw LynConfigException('${file.path} must be a JSON object: {"name": "My app"}');
  }

  static bool _isAbsolute(String path) => path.startsWith('/') || path.startsWith('\\') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);

  static String _join(String base, String path) => _clean(_isAbsolute(path) ? path : '$base${Platform.pathSeparator}$path');

  /// Without `.`, `..` and a slash at the end.
  static String _clean(String path) {
    final windows = Platform.isWindows;
    var out = Uri.file(path, windows: windows).normalizePath().toFilePath(windows: windows);
    while (out.length > 1 && (out.endsWith('/') || out.endsWith('\\')) && !RegExp(r'^[A-Za-z]:\\$').hasMatch(out)) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }

  /// `ui/pages`, or `ui/Pages` when that is what the disk has: its name is taken as it is there.
  static String _inSource(String source, String name) {
    final dir = Directory(source);
    if (dir.existsSync()) {
      for (final entity in dir.listSync(followLinks: false)) {
        final found = entity.path.split(Platform.pathSeparator).last;
        if (entity is Directory && found.toLowerCase() == name) return entity.absolute.path;
      }
    }
    return '$source${Platform.pathSeparator}$name';
  }

  LynConfig copyWith({bool? dev, bool? admin, bool? studio, String? navigation, String? title, String? name, String? cacheDir}) => LynConfig(
        root: root,
        uiDir: uiDir,
        sourceDirs: sourceDirs,
        pagesDir: pagesDir,
        extension: extension,
        componentsDir: componentsDir,
        cacheDir: cacheDir ?? this.cacheDir,
        publicDir: publicDir,
        storageDir: storageDir,
        databaseFile: databaseFile,
        migrationsDir: migrationsDir,
        navigation: navigation ?? this.navigation,
        bootstrap: bootstrap,
        port: port,
        dev: dev ?? this.dev,
        admin: admin ?? this.admin,
        studio: studio ?? this.studio,
        name: name ?? title ?? this.name,
        services: services,
        problems: problems,
        renamed: renamed,
      );
}

/// The keys of a lyn.json. One with a wrong value is named in [problems]; null, like a missing one, is the default.
class _Keys {
  final Map<String, dynamic> _json;
  final List<String> problems = [];
  final List<String> renamed = [];

  _Keys(this._json);

  void _wrong(String key, String expected, Object? used) => problems.add('"$key" must be $expected: using ${jsonEncode(used)}');

  static bool _isPath(Object? value) => value is String && value.trim().isNotEmpty && !value.contains('\u0000');

  /// The value by its new name, or by the one it had before.
  Object? _renamed(String key, String old, [String? shown]) {
    final before = _json[old];
    if (before == null) return _json[key];
    renamed.add(_json[key] == null ? '"$old" is now ${shown ?? '"$key"'}' : '"$old" is now "$key", which is there too: "$old" doesn\'t count');
    return _json[key] ?? before;
  }

  String? path(String key) {
    final value = _json[key];
    if (value == null) return null;
    if (_isPath(value)) return value as String;
    const defaults = {
      'components': 'components of the first source folder', 'public': 'public', 'cache': '.lyn-cache', 'migrations': 'database/migrations', //
      'storage': 'storage', 'pages': 'pages of the first source folder',
    };
    _wrong(key, key == 'database' ? 'the path of a file' : 'the path of a folder', defaults[key]);
    return null;
  }

  /// [path], or '' for `false`.
  String? folderOrNone(String key) => _json[key] == false ? '' : path(key);

  List<String> sources() {
    final old = _json['ui'];
    final value = _renamed('sources', 'ui', '"sources": ["ui"]');
    if (value == null) return const ['ui'];
    final folders = switch (value) {
      Map() => value.keys.toList(),
      List() => value,
      _ => identical(value, old) && _json['sources'] == null ? [value] : const <Object?>[],
    };
    if (folders.isEmpty || !folders.every(_isPath)) {
      throw const LynConfigException('lyn.json: "sources" must be a list of folders, such as ["ui"]');
    }
    return folders.cast<String>();
  }

  String? bootstrap() {
    final value = _json['bootstrap'];
    if (value == null || _isPath(value)) return value as String?;
    throw const LynConfigException('lyn.json: "bootstrap" must be the path of a Dart file, such as "app/boot.dart"');
  }

  String? appName() {
    final value = _renamed('name', 'title');
    if (value is String) return value.trim().isEmpty ? null : value.trim();
    if (value != null) _wrong('name', 'a text', null);
    return null;
  }

  String navigation() {
    final value = _json['navigation'];
    if (value == null || value == 'spa') return 'spa';
    if (value == 'mpa' || value == 'ssr') return 'mpa'; // (its name in other places)
    _wrong('navigation', '"spa" or "mpa"', 'spa');
    return 'spa';
  }

  String extension() {
    final value = _json['extension'];
    if (SourceFile.extensions.contains(value)) return value as String;
    if (value != null) _wrong('extension', SourceFile.extensions.map((e) => '"$e"').join(' or '), SourceFile.extensions.first);
    return SourceFile.extensions.first;
  }

  int port() {
    final value = _json['port'];
    if (value is int && value > 0 && value < 65536) return value;
    if (value != null) _wrong('port', 'a number from 1 to 65535', LynConfig.defaultPort);
    return LynConfig.defaultPort;
  }

  bool? flag(String key) {
    final value = _json[key];
    if (value is bool || value == null) return value as bool?;
    _wrong(key, 'true or false', false);
    return null;
  }

  Map<String, String> services() {
    final value = _json['services'];
    if (value == null) return const {};
    final services = <String, String>{};
    if (value is Map) {
      for (final MapEntry(:key, value: at) in value.entries) {
        if (at is String) services['$key'] = at;
        if (at is List && at.every((e) => e is String)) services['$key'] = at.join(',');
      }
      if (services.length == value.length) return services;
    }
    _wrong('services', 'an object with an address, or a list of addresses, for each service', <String, String>{});
    return const {};
  }
}
