/// Environment (.env), production detection (H-02), secret length checks (H-03),
/// Config store, and lyn.json project configuration.
library;

import 'dart:convert';
import 'dart:io';

class Env {
  static final Map<String, String> _values = {};
  static String? _loadedPath;

  static void load(String dirOrFile, {bool override = false}) {
    final target = FileSystemEntity.isDirectorySync(dirOrFile)
        ? '$dirOrFile${Platform.pathSeparator}.env'
        : dirOrFile;
    final file = File(target);
    if (!file.existsSync()) return;
    _loadedPath = file.absolute.path;
    final lines = file.readAsLinesSync();
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final clean = line.startsWith('export ') ? line.substring(7).trim() : line;
      final idx = clean.indexOf('=');
      if (idx <= 0) continue;
      final key = clean.substring(0, idx).trim();
      final val = _value(clean.substring(idx + 1));
      if (!override &&
          (_values.containsKey(key) || Platform.environment.containsKey(key))) {
        continue;
      }
      _values[key] = val;
    }
  }

  /// What a line says after its `=`, without quotes and a comment behind it.
  static String _value(String given) {
    final text = given.trim();
    final quote = text.isEmpty ? '' : text[0];
    if (quote == '"' || quote == "'") {
      for (var end = text.indexOf(quote, 1); end > 0; end = text.indexOf(quote, end + 1)) {
        if (RegExp(r'^\s*(?:#.*)?$').hasMatch(text.substring(end + 1))) return text.substring(1, end);
      }
    }
    // (#fff right after the = is a value)
    final comment = RegExp(r'[ \t]#').firstMatch(given);
    return (comment == null ? given : given.substring(0, comment.start)).trim();
  }

  static String? get(String key, [String? defaultValue]) {
    if (_values.containsKey(key)) return _values[key];
    if (Platform.environment.containsKey(key)) return Platform.environment[key];
    return defaultValue;
  }

  static void set(String key, String value) {
    _values[key] = value;
  }

  static void unset(String key) {
    _values.remove(key);
  }

  static void reset() {
    _values.clear();
    _loadedPath = null;
  }

  static String? get loadedPath => _loadedPath;

  /// Explicit production detection (H-02): LYN_ENV checked first, else APP_ENV.
  /// Matches 'production' or 'prod' case-insensitively.
  static bool isProduction() {
    final lynEnv = get('LYN_ENV')?.trim().toLowerCase();
    if (lynEnv != null && lynEnv.isNotEmpty) {
      return lynEnv == 'production' || lynEnv == 'prod';
    }
    final appEnv = get('APP_ENV')?.trim().toLowerCase();
    if (appEnv != null && appEnv.isNotEmpty) {
      return appEnv == 'production' || appEnv == 'prod';
    }
    return false;
  }

  /// Validates a signing/HMAC secret (H-03):
  /// - Never empty in any environment (no default/fallback secret).
  /// - Must be at least 32 bytes in production.
  static String checkSecret(String? secret, String name) {
    final s = secret ?? '';
    if (s.isEmpty) {
      throw StateError(
        '$name is not configured. Set a strong secret (at least 32 bytes).',
      );
    }
    if (isProduction() && utf8.encode(s).length < 32) {
      throw StateError(
        '$name must be at least 32 bytes in production (got ${utf8.encode(s).length} bytes).',
      );
    }
    return s;
  }

  static final RegExp _secretKeyRe = RegExp(
    r'(KEY|SECRET|PASS|TOKEN|AUTH|PRIVATE|DSN|CREDENTIAL|COOKIE|CERT|SIGN)',
    caseSensitive: false,
  );

  /// Whether a value by this name is one to keep out of sight.
  static bool isSecretName(String name) => _secretKeyRe.hasMatch(name);

  /// The values of variables with such names, for keeping them out of logs.
  static Iterable<String> secretValues() => {...Platform.environment, ..._values}
      .entries
      .where((e) => e.value.length >= 8 && isSecretName(e.key))
      .map((e) => e.value);

  /// Redacted environment view for Lyn Studio Overview.
  static Map<String, String> maskedMap() {
    final out = <String, String>{};
    for (final k in _studioKeys()) {
      final v = get(k) ?? '';
      out[k] = _secretKeyRe.hasMatch(k)
          ? (v.isEmpty ? '(empty)' : '•••••• (${v.length} chars)')
          : v;
    }
    return out;
  }

  /// The variables for Studio's .env view, as maskedMap() picks them: a secret's value has its middle hidden
  /// (`sk_l••••••••3f9a`) and `masked` says so. The full value is only sent when asked for, through
  /// [loaded], and only for values from a .env file (`file` is true for those).
  static List<Map<String, Object>> partlyMasked() {
    final out = <Map<String, Object>>[];
    for (final k in _studioKeys()) {
      final v = get(k) ?? '';
      final secret = _secretKeyRe.hasMatch(k);
      out.add({
        'key': k,
        'value': secret ? (v.isEmpty ? '(empty)' : maskMiddle(v)) : v,
        'masked': secret,
        'file': _values.containsKey(k),
      });
    }
    return out;
  }

  /// Hides the middle of a value, keeping a few characters at each end so two values can be told apart. Values
  /// under 8 characters are hidden whole, so the ends never give most of them away. Counts characters (code
  /// points, not UTF-16 units), so a character is never cut in half.
  static String maskMiddle(String value) {
    final chars = value.runes.toList();
    if (chars.length < 8) return '••••••••';
    final keep = chars.length >= 16 ? 4 : 2;
    return String.fromCharCodes(chars.take(keep)) +
        '••••••••' +
        String.fromCharCodes(chars.skip(chars.length - keep));
  }

  /// A value loaded from a .env file (not the process environment), or null.
  static String? loaded(String key) => _values[key];

  static List<String> _studioKeys() {
    final keys = <String>{..._values.keys};
    for (final k in Platform.environment.keys) {
      if (k.startsWith('APP_') ||
          k.startsWith('LYN_') ||
          k.startsWith('DB_') ||
          k.startsWith('MAIL_') ||
          k.startsWith('REDIS_') ||
          k.startsWith('S3_') ||
          k.startsWith('OAUTH_') ||
          k.startsWith('INTERNAL_')) {
        keys.add(k);
      }
    }
    return keys.toList()..sort();
  }
}

/// Top-level helper mirroring phpeir's env().
String? env(String key, [String? defaultValue]) => Env.get(key, defaultValue);

/// Dot-notation application config store.
class Config {
  static final Map<String, dynamic> _data = {};

  static void setAll(Map<String, dynamic> values) {
    _data.addAll(values);
  }

  static void set(String key, dynamic value) {
    final parts = key.split('.');
    Map<String, dynamic> cur = _data;
    for (var i = 0; i < parts.length - 1; i++) {
      final p = parts[i];
      if (cur[p] is! Map<String, dynamic>) {
        cur[p] = <String, dynamic>{};
      }
      cur = cur[p] as Map<String, dynamic>;
    }
    cur[parts.last] = value;
  }

  static dynamic get(String key, [dynamic defaultValue]) {
    final parts = key.split('.');
    dynamic cur = _data;
    for (final p in parts) {
      if (cur is Map && cur.containsKey(p)) {
        cur = cur[p];
      } else {
        return defaultValue;
      }
    }
    return cur ?? defaultValue;
  }

  static void reset() => _data.clear();
}

dynamic config(String key, [dynamic defaultValue]) =>
    Config.get(key, defaultValue);

/// Project configuration loaded from `lyn.json`.
class LynConfig {
  final String root;
  final String uiDir;
  final String? pagesDir;
  final String cacheDir;
  final String publicDir;
  final String storageDir;
  final String migrationsDir;
  final String navigation; // 'spa' or 'ssr'
  final String? bootstrap;
  final bool dev;
  final bool admin;
  final bool studio;
  final String title;
  final Map<String, String> services;

  const LynConfig({
    required this.root,
    required this.uiDir,
    this.pagesDir,
    required this.cacheDir,
    required this.publicDir,
    required this.storageDir,
    required this.migrationsDir,
    this.navigation = 'spa',
    this.bootstrap,
    this.dev = false,
    this.admin = false,
    this.studio = false,
    this.title = 'Lyn Dart App',
    this.services = const {},
  });

  static String _join(String base, String rel) {
    if (rel.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(rel)) {
      return rel;
    }
    final cleanBase = base.endsWith('/') || base.endsWith('\\')
        ? base.substring(0, base.length - 1)
        : base;
    return '$cleanBase${Platform.pathSeparator}$rel';
  }

  static LynConfig load(String rootDir, {bool? dev, bool? admin, bool? studio}) {
    final absRoot = Directory(rootDir).absolute.path;
    Env.load(absRoot);

    final jsonFile = File(_join(absRoot, 'lyn.json'));
    Map<String, dynamic> raw = {};
    if (jsonFile.existsSync()) {
      final decoded = jsonDecode(jsonFile.readAsStringSync());
      if (decoded is Map<String, dynamic>) raw = decoded;
    }

    var uiRel = 'ui';
    if (raw['ui'] is String) {
      uiRel = raw['ui'] as String;
    } else if (raw['sources'] is Map && (raw['sources'] as Map).isNotEmpty) {
      uiRel = (raw['sources'] as Map).keys.first.toString();
    }

    final uiDir = _join(absRoot, uiRel);
    String? pagesDir;
    if (raw['pages'] == false) {
      pagesDir = null;
    } else if (raw['pages'] is String) {
      pagesDir = _join(absRoot, raw['pages'] as String);
    } else {
      final lowerPages = _join(uiDir, 'pages');
      String? foundPages;
      final uiDirectory = Directory(uiDir);
      if (uiDirectory.existsSync()) {
        for (final entity in uiDirectory.listSync(followLinks: false)) {
          if (entity is Directory) {
            final seg = entity.path.split(Platform.pathSeparator).where((s) => s.isNotEmpty).last;
            if (seg.toLowerCase() == 'pages') {
              foundPages = entity.absolute.path;
              break;
            }
          }
        }
      }
      pagesDir = foundPages ?? lowerPages;
    }

    final cacheRel = raw['cache'] is String ? raw['cache'] as String : '.lyn-cache';
    final publicRel = raw['public'] is String ? raw['public'] as String : 'public';
    final storageRel = raw['storage'] is String ? raw['storage'] as String : 'storage';
    final migRel = raw['migrations'] is String ? raw['migrations'] as String : 'migrations';
    final nav = raw['navigation'] == 'ssr' ? 'ssr' : 'spa';
    final boot = raw['bootstrap'] is String
        ? _join(absRoot, raw['bootstrap'] as String)
        : null;
    final title = raw['title'] is String ? raw['title'] as String : 'Lyn Dart App';

    final services = <String, String>{};
    if (raw['services'] is Map) {
      (raw['services'] as Map).forEach((k, v) {
        services[k.toString()] = v.toString();
      });
    }

    final isProd = Env.isProduction();
    final effectiveDev = isProd ? false : (dev ?? (raw['dev'] == true));
    final effectiveStudio = isProd ? false : (studio ?? effectiveDev);
    final effectiveAdmin = admin ?? (raw['admin'] == true);

    return LynConfig(
      root: absRoot,
      uiDir: uiDir,
      pagesDir: pagesDir,
      cacheDir: _join(absRoot, cacheRel),
      publicDir: _join(absRoot, publicRel),
      storageDir: _join(absRoot, storageRel),
      migrationsDir: _join(absRoot, migRel),
      navigation: nav,
      bootstrap: boot,
      dev: effectiveDev,
      admin: effectiveAdmin,
      studio: effectiveStudio,
      title: title,
      services: services,
    );
  }

  LynConfig copyWith({
    bool? dev,
    bool? admin,
    bool? studio,
    String? navigation,
    String? title,
    String? cacheDir,
  }) =>
      LynConfig(
        root: root,
        uiDir: uiDir,
        pagesDir: pagesDir,
        cacheDir: cacheDir ?? this.cacheDir,
        publicDir: publicDir,
        storageDir: storageDir,
        migrationsDir: migrationsDir,
        navigation: navigation ?? this.navigation,
        bootstrap: bootstrap,
        dev: dev ?? this.dev,
        admin: admin ?? this.admin,
        studio: studio ?? this.studio,
        title: title ?? this.title,
        services: services,
      );
}
