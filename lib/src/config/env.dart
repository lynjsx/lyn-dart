/// Environment (.env), production detection (H-02), secret length checks (H-03), and the Config store. (lyn.json:
/// `lyn_config.dart`.)
library;

import 'dart:convert';
import 'dart:io';

export 'lyn_config.dart';

class Env {
  static final Map<String, String> _values = {};
  static String? _loadedPath;

  /// Whether a .env file is there that couldn't be read. It may say that this is production.
  static bool _isUnreadable = false;

  /// Reads the file [dirOrFile], or the .env in that folder, when there is one. Throws when it is there and can't be read, and
  /// [isProduction] is true from then on, unless a variable says otherwise: it may be asked after the error, too.
  static void load(String dirOrFile, {bool override = false}) {
    final target = FileSystemEntity.isDirectorySync(dirOrFile)
        ? '$dirOrFile${Platform.pathSeparator}.env'
        : dirOrFile;
    final file = File(target);
    final String content;
    try {
      content = _decode(file.readAsBytesSync(), target);
    } on PathNotFoundException {
      if (!FileSystemEntity.isLinkSync(target)) return;
      _isUnreadable = true;
      throw FileSystemException('The .env file is a link to a file that is not there', target);
    } catch (_) {
      _isUnreadable = true;
      rethrow;
    }
    _isUnreadable = false;
    _loadedPath = file.absolute.path;
    final given = <String, (String, bool)>{};
    for (final raw in const LineSplitter().convert(content)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final clean = line.replaceFirst(RegExp(r'^export[ \t]+'), '');
      final idx = clean.indexOf('=');
      if (idx <= 0) continue;
      given[clean.substring(0, idx).trim()] = _value(clean.substring(idx + 1));
    }

    // ${NAME}: the variable by that name, wherever in the file it stands. One that nobody set stays as it is written, so
    // that APP_ENV=${STAGE} isn't taken for an APP_ENV that says nothing
    final resolved = <String, String>{};
    final open = <String>{};
    String? resolve(String key) {
      if (resolved.containsKey(key)) return resolved[key];
      final entry = given[key];
      if (entry == null || !override && get(key) != null) return get(key);
      if (!open.add(key)) return null; // (A=${B} and B=${A})
      final (text, hasNames) = entry;
      final value = hasNames ? text.replaceAllMapped(RegExp(r'\$\{([A-Za-z_]\w*)\}'), (m) => resolve(m[1]!) ?? m[0]!) : text;
      open.remove(key);
      return resolved[key] = value;
    }

    given.keys.forEach(resolve);
    _values.addAll(resolved);
  }

  /// The text of a .env file: UTF-8, or Latin-1 where it isn't. A file whose lines can't be read says so: without it the app
  /// would run with none of its settings, as in development.
  static String _decode(List<int> bytes, String path) {
    final mark = bytes.length > 1 ? bytes[0] << 8 | bytes[1] : 0;
    if (mark == 0xFFFE || mark == 0xFEFF || bytes.contains(0)) {
      throw FormatException('$path is not a text in UTF-8 (UTF-16, by the look of it). Save it as UTF-8');
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      final marked = bytes.length > 2 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF;
      return latin1.decode(marked ? bytes.sublist(3) : bytes);
    }
  }

  /// What a line says after its `=`, without quotes and a comment behind it, and whether `${NAME}` in it is a variable.
  static (String, bool) _value(String given) {
    final text = given.trim();
    final quote = text.isEmpty ? '' : text[0];
    if (quote == '"' || quote == "'") {
      for (var end = text.indexOf(quote, 1); end > 0; end = text.indexOf(quote, end + 1)) {
        if (RegExp(r'^\s*(?:#.*)?$').hasMatch(text.substring(end + 1))) return (text.substring(1, end), quote == '"');
      }
    }
    // (#fff right after the = is a value)
    final comment = RegExp(r'[ \t]#').firstMatch(given);
    return ((comment == null ? given : given.substring(0, comment.start)).trim(), true);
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
    _isUnreadable = false;
  }

  /// Every variable there is, those of the .env file first.
  static Map<String, String> all() => {...Platform.environment, ..._values};

  static String? get loadedPath => _loadedPath;

  static const _developmentNames = {'development', 'dev', 'local', 'test', 'testing'};

  /// Whether this is production (H-02): LYN_ENV says it, else APP_ENV, in any case of the letters. A name that isn't one of
  /// `development`, `dev`, `local`, `test` and `testing` counts as production too: a misspelled or unreadable one must not
  /// open Lyn Studio on a server. Without either variable it is development, unless there is a .env file that can't be read.
  static bool isProduction() {
    final name = _stage()?.$2.toLowerCase();
    return name == null ? _isUnreadable : !_developmentNames.contains(name);
  }

  /// What to tell the developer when the app runs as in production only because the name of its environment isn't known.
  static String? get unknownStage => switch (_stage()) {
        (final variable, final name) when isProduction() && !const {'production', 'prod'}.contains(name.toLowerCase()) =>
          '$variable=$name counts as production. For development, write development, local or test',
        _ => null,
      };

  /// Says once, when a server starts in production, that it has no APP_KEY.
  static void warnWithoutKey(void Function(String line) say) {
    if ((get('APP_KEY') ?? '').trim().isEmpty) say('[lyn] WARNING: APP_KEY is not set. Tokens, signed links and OAuth fail without it: put a secret of 32 random bytes or more into .env');
  }

  static (String, String)? _stage() {
    for (final variable in const ['LYN_ENV', 'APP_ENV']) {
      final name = get(variable)?.trim() ?? '';
      if (name.isNotEmpty) return (variable, name);
    }
    return null;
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
  static Iterable<String> secretValues() => all()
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
  /// [loaded], and only for values from a .env file.
  static List<Map<String, Object>> partlyMasked() {
    final out = <Map<String, Object>>[];
    for (final k in _studioKeys()) {
      final v = get(k) ?? '';
      final secret = _secretKeyRe.hasMatch(k);
      out.add({
        'key': k,
        'value': secret ? (v.isEmpty ? '(empty)' : maskMiddle(v)) : v,
        'masked': secret,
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
