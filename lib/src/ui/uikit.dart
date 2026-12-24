/// The UI kit: components that come with Lyn, and bundles (`lyn-ui/v1`) to pass components on, as `lynd ui:*` and Lyn Studio
/// install them.
library;

import 'dart:convert';
import 'dart:io';
import '../compiler/analyzer.dart';
import '../compiler/file_compiler.dart';
import '../compiler/jsx_ast.dart';
import '../compiler/source_file.dart';
import '../config/env.dart';
import '../core/errors.dart';
import '../project.dart';

class UiComponentInfo {
  final String name;
  final String summary;
  final String category;
  final List<String> tags;
  final String version;

  const UiComponentInfo({
    required this.name,
    required this.summary,
    required this.category,
    this.tags = const [],
    this.version = '1.0.0',
  });

  Map<String, dynamic> toMap() => {
        'name': name,
        'version': version,
        'category': category,
        'description': summary,
        'tags': tags,
      };
}

class UiKit {
  static const String schema = 'lyn-ui/v1';

  /// The schema of bundles made before 0.6.
  static const String _oldSchema = 'lyn-dart-ui-bundle/v1';

  /// The most characters of a component to install. The ones here have a few thousand.
  static const int maxSource = 200000;

  static const List<UiComponentInfo> catalog = [
    UiComponentInfo(
      name: 'DataTable',
      summary: 'Live search, column sorting, row selection, per-page selector, and pagination.',
      category: 'Data',
      tags: ['table', 'list', 'sort', 'search', 'pagination'],
    ),
    UiComponentInfo(
      name: 'Pagination',
      summary: 'Standalone reactive pagination control.',
      category: 'Navigation',
      tags: ['pagination', 'navigation'],
    ),
    UiComponentInfo(
      name: 'VirtualList',
      summary: 'A list that renders only the rows in view, for 10,000 rows and more.',
      category: 'Data',
      tags: ['virtual', 'list', 'performance', 'scroll'],
    ),
    UiComponentInfo(
      name: 'CrudPanel',
      summary: 'Search, create, inline edit, and delete list panel.',
      category: 'CRUD',
      tags: ['crud', 'table', 'form', 'admin'],
    ),
  ];

  static String? resolveComponentsDir() {
    final candidates = <String>[
      '${Directory.current.path}/lib/src/ui/components',
      '${File.fromUri(Platform.script).parent.parent.path}/lib/src/ui/components',
    ];
    final home = Platform.environment['LYN_DART_HOME'];
    if (home != null && home.isNotEmpty) {
      candidates.add('$home/lib/src/ui/components');
    }
    var cur = Directory.current;
    for (var i = 0; i < 6; i++) {
      candidates.add('${cur.path}/lib/src/ui/components');
      final p = cur.parent;
      if (p.path == cur.path) break;
      cur = p;
    }
    for (final c in candidates) {
      if (File('$c/DataTable.lynd').existsSync()) return c;
    }
    return null;
  }

  static String? sourceOf(String name) {
    final clean = name.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    final dir = resolveComponentsDir();
    if (dir == null) return null;
    final f = File('$dir/$clean.lynd');
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  /// The name of a component's file and function: no path, letters and digits, a capital first.
  static String cleanName(String name) {
    final clean = name.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    if (name.contains(RegExp(r'[/\\]|\.\.')) || !RegExp(r'^[A-Za-z]').hasMatch(clean) || clean.length > 100) {
      throw ArgumentError('"$name" can\'t be the name of a component');
    }
    return clean[0].toUpperCase() + clean.substring(1);
  }

  /// Writes [text] to a new file, or with [overwrite] over the one there is. Never through a link, which could lead out of
  /// the project. Of two at once one writes it, and the other says that it exists.
  static void writeNew(String path, String text, {bool overwrite = false, String what = 'component'}) {
    if (FileSystemEntity.isLinkSync(path)) throw ArgumentError('$path is a symbolic link: not writing through it');
    final file = File(path);
    try {
      file.parent.createSync(recursive: true);
      if (!overwrite) file.createSync(exclusive: true);
      file.writeAsStringSync(text, flush: true);
    } on FileSystemException catch (e) {
      if (!overwrite && file.existsSync()) throw ArgumentError('The $what $path exists already. Choose to overwrite it (--force)');
      throw StateError('Can\'t write $path: ${e.osError?.message ?? e.message}');
    }
  }

  /// Copies the built-in component [name] into the folder [destDir]. Returns the new file's path.
  static String add(String name, String destDir, {bool overwrite = false, String? extension}) {
    final found = catalog.where((c) => c.name.toLowerCase() == name.toLowerCase()).firstOrNull;
    final source = found == null ? null : sourceOf(found.name);
    if (source == null) {
      throw ArgumentError('There is no component "$name" in the UI kit. It has: ${catalog.map((c) => c.name).join(', ')}');
    }
    final path = SourceFile.target(destDir, found!.name, extension);
    writeNew(path, source, overwrite: overwrite);
    return path;
  }

  /// [add], to the components folder of the project in [projectDir].
  static String addToProject(String name, String projectDir, {bool overwrite = false}) {
    final config = LynConfig.load(projectDir);
    return add(name, config.componentsDir, overwrite: overwrite, extension: config.extension);
  }

  /// Generates a complete reactive CRUD page `.lynd` for [resourceName] and [fields].
  static String generateCrudPage(String resourceName, List<String> fieldNames) {
    final cleanName = resourceName.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    final pascal = cleanName.isEmpty
        ? 'Items'
        : '${cleanName[0].toUpperCase()}${cleanName.substring(1)}';
    final cols = fieldNames.isEmpty ? ['name', 'status'] : fieldNames;
    String title(String name) => '${name[0].toUpperCase()}${name.substring(1)}';
    final fields = cols.map((c) => c.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '')).where((c) => c.isNotEmpty).toList();
    final empty = '{${fields.map((c) => "'$c': ''").join(', ')}}';
    final inputs = fields.map((c) => '''
        <input value={str(get(draft, '$c'))} placeholder="${title(c)}" onInput={(e) { draft = withKey(draft, '$c', e.target.value); }} />''').join('\n');
    final heads = fields.map((c) => '<th>${title(c)}</th>').join();
    final cells = fields.map((c) => "<td>{str(get(row, '$c'))}</td>").join();

    return '''/// A list of ${pascal.toLowerCase()} rows to add to, change and delete from. Made by `lynd ui:crud`.
/// The rows are only in the page: read them from your database where `rows` starts, and save them in server functions that the
/// handlers call.
LynNode ${pascal}CrudPage() {
  Page.title('$pascal');
  List<dynamic> rows = state([{'id': 1, ${fields.map((c) => "'$c': 'Sample $c'").join(', ')}}]);
  Dict draft = state($empty);
  var editing = state(0);
  var nextId = state(2);

  return (
    <main>
      <h1>$pascal</h1>
      <form onSubmit={(e) {
        e.preventDefault();
        if (trim(get(draft, '${fields.first}')) == '') return;
        if (editing == 0) {
          rows = [...rows, withKey(draft, 'id', nextId)];
          nextId = nextId + 1;
        } else {
          rows = rows.map((r) => r['id'] == editing ? withKey(draft, 'id', editing) : r).toList();
        }
        draft = $empty;
        editing = 0;
      }}>
$inputs
        <button type="submit">{editing == 0 ? 'Add' : 'Save'}</button>
      </form>
      <table>
        <thead><tr>$heads<th></th></tr></thead>
        <tbody>
          {rows.map((row) => (
            <tr key={row['id']}>
              $cells
              <td>
                <button type="button" onClick={() { draft = row; editing = row['id']; }}>Edit</button>
                <button type="button" onClick={() { rows = rows.where((r) => r['id'] != row['id']).toList(); }}>Delete</button>
              </td>
            </tr>
          )).toList()}
        </tbody>
      </table>
    </main>
  );
}
''';
  }

  /// The bundle of a component file: JSON to pass it on. In a [project] it may use other components of it, which the bundle
  /// names under `requires`. [meta]: name, version, description, author, license, tags.
  static Map<String, dynamic> exportBundle(String componentFilePath, {Map<String, dynamic> meta = const {}, LynProject? project}) {
    final file = File(componentFilePath);
    if (!file.existsSync()) throw ArgumentError('Component file not found: $componentFilePath');
    final source = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
    final analysis = FileCompiler.compileSource(source, file: file.absolute.path).analysis;
    if (analysis.components.isEmpty) throw ArgumentError('There is no component in $componentFilePath');
    final name = cleanName('${meta['name'] ?? SourceFile.nameOf(file.path)}');
    final requires = project == null ? const <String>[] : _uses(analysis, source, file.absolute.path, project);
    return {
      'schema': schema,
      'name': name,
      'version': '${meta['version'] ?? '1.0.0'}',
      'description': '${meta['description'] ?? 'Shareable Lyn UI component ($name)'}',
      'author': '${meta['author'] ?? ''}',
      'license': '${meta['license'] ?? 'MIT'}',
      'tags': [for (final t in meta['tags'] is List ? meta['tags'] as List : const ['lyn-ui']) '$t'],
      'components': [for (final c in analysis.components) c.name],
      'source': source,
      if (requires.isNotEmpty) 'requires': requires,
    };
  }

  /// What else of the [project] a file uses: components in its markup, and functions it calls.
  static List<String> _uses(Analysis analysis, String source, String path, LynProject project) {
    final own = {for (final c in analysis.components) c.name, for (final f in analysis.functions) f.name};
    final tags = <String>{};
    void walk(JsxNode node) {
      if (node is! JsxElement) return;
      if (node.isComponent) tags.add(node.tag);
      node.children.forEach(walk);
    }

    analysis.jsxNodes.forEach(walk);
    final others = <String>{};
    for (final other in project.discoverLyndFiles()) {
      if (other == path) continue;
      try {
        final a = Analyzer(File(other).readAsStringSync(), other).analyze();
        others
          ..addAll([for (final c in a.components) if (tags.contains(c.name)) c.name])
          ..addAll([for (final f in a.functions) if (!f.isPrivate && RegExp('(?<![\\w.])${f.name}\\s*\\(').hasMatch(source)) f.name]);
      } on Exception {
        // (a file with an error has nothing to use)
      }
    }
    return others.difference(own).toList()..sort();
  }

  /// Installs a bundle into the folder [destDir], once it compiles there. Returns the new file's path.
  static String install(String rawJson, String destDir, {bool overwrite = false, LynProject? project}) {
    final Object? bundle;
    try {
      bundle = jsonDecode(rawJson);
    } on FormatException catch (e) {
      throw ArgumentError('This is no bundle: ${e.message}');
    }
    if (bundle is! Map) throw ArgumentError('This is no bundle: it must be a JSON object');
    if (bundle['schema'] != schema && bundle['format'] != _oldSchema) throw ArgumentError('This is no bundle: its "schema" must be "$schema"');
    final name = bundle['name'];
    final source = bundle['source'];
    if (name is! String || source is! String) throw ArgumentError('The bundle\'s "name" and "source" must be texts');
    if (source.trim().isEmpty) throw ArgumentError('The bundle has no source');
    final requires = bundle['requires'];
    return installSource(cleanName(name), source, destDir,
        overwrite: overwrite, project: project, requires: [for (final r in requires is List ? requires : const []) '$r']);
  }

  /// Writes a component from elsewhere, unless it is too large or the [project] doesn't compile with it.
  static String installSource(String name, String source, String destDir,
      {bool overwrite = false, LynProject? project, List<String> requires = const []}) {
    if (source.length > maxSource) throw ArgumentError('$name is larger than $maxSource characters, the most a component to install may have');
    final path = SourceFile.target(destDir, name, project?.config.extension);
    final wrong = project == null ? _alone(path, source) : project.problemsWith(path, source);
    if (wrong.isNotEmpty) {
      final missing = project == null ? const <String>[] : requires.where((r) => !project.has(r)).toList();
      throw ArgumentError(missing.isEmpty
          ? '$name does not compile here: ${wrong.first}'
          : '$name needs ${missing.join(', ')}, which this project doesn\'t have: install that first (${wrong.first})');
    }
    writeNew(path, source, overwrite: overwrite);
    return path;
  }

  static List<String> _alone(String path, String source) {
    try {
      FileCompiler.compileSource(source, file: path);
      return const [];
    } on CompileError catch (e) {
      return ['line ${e.line}: ${e.message}'];
    }
  }

  /// [install], to the components folder of the project in [projectDir].
  static String installBundle(Map<String, dynamic> bundle, String projectDir, {bool overwrite = false}) =>
      installBundleJson(jsonEncode(bundle), projectDir, overwrite: overwrite);

  static String installBundleJson(String rawJson, String projectDir, {bool overwrite = false}) {
    final config = LynConfig.load(projectDir);
    return install(rawJson, config.componentsDir, overwrite: overwrite, project: LynProject(config));
  }
}
