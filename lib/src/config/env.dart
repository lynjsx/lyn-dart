/// Environment (.env), production detection (H-02), secret length checks (H-03), and the Config store. (lyn.json:
/// `lyn_config.dart`.)
library;

import 'dart:convert';
import 'dart:io';

export 'lyn_config.dart';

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
    final text = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final clean = line.startsWith('export ') ? line.substring(7).trim() : line;
      final idx = clean.indexOf('=');
      if (idx <= 0) continue;
      final key = clean.substring(0, idx).trim();
      var val = clean.substring(idx + 1).trim();
      if (val.length >= 2 &&
          ((val.startsWith('"') && val.endsWith('"')) ||
              (val.startsWith("'") && val.endsWith("'")))) {
        val = val.substring(1, val.length - 1);
      }
      if (!override &&
          (_values.containsKey(key) || Platform.environment.containsKey(key))) {
        continue;
      }
      _values[key] = val;
    }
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

  /// Every variable there is, those of the .env file first.
  static Map<String, String> all() => {...Platform.environment, ..._values};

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
