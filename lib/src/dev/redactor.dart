/// Takes secrets out of what the profiler keeps of a request: values by secret names, wherever they stand, and the same
/// values where the request repeats them (its URL, a header, a query, an error).
library;

import 'dart:convert';
import 'mask.dart';
import 'sql_columns.dart';

class Redactor {
  static const String mask = '••••••••';
  static const _names = [
    'password', 'passwd', 'pwd', 'passphrase', 'secret', 'token', 'credential', 'authorization', 'creditcard', 'cardnumber', 'cvv', //
    'apikey', 'privatekey', 'accesskey', 'signingkey', 'encryptionkey', 'appkey', 'signature', 'cookie', 'sessionid',
  ];
  static const _maxText = 1024;

  /// Values that were hidden, to hide them again elsewhere.
  final Set<String> _seen = {};

  /// The parts of a path that the app's route names, `{token}` in `/reset/{token}`. Null for a path that no route has.
  final Map<String, String>? Function(String path)? routeParams;

  Redactor({this.routeParams});

  static bool isSecret(String name) {
    final plain = name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), ''); // apiKey, api_key, api-key
    return _names.any(plain.contains) || RegExp(r'(?<![A-Za-z])(?:ssn|otp|pin|sig)(?![a-z])', caseSensitive: false).hasMatch(name);
  }

  void remember(Object? value) {
    if (value is Map) return value.values.forEach(remember);
    if (value is Iterable) return value.forEach(remember);
    if (value is String && value.isNotEmpty || value is num && '$value'.length >= 4) _seen.add('$value');
  }

  /// Notes the secrets of a parsed body or of parameters, before anything of the request is written down.
  void collect(Object? value) {
    if (value is Map) {
      value.forEach((k, v) => isSecret('$k') ? remember(v) : collect(v));
    } else if (value is Iterable) {
      value.forEach(collect);
    } else if (value is String && value.contains(_queryLike)) {
      Mask.secretsOf(value, isSecret).forEach(remember); // (/login?next=/reset?token=...)
    }
  }

  static final _queryLike = RegExp('=|%(?:25)*3D', caseSensitive: false);

  /// A value of its own: an address in it keeps its secrets to itself, however often it is encoded.
  static String _address(String text) {
    if (!text.contains(_queryLike)) return text;
    final shown = Mask.addresses(text, isSecret);
    return Mask.holdsSecret(shown, isSecret) ? mask : shown;
  }

  /// Without the values under secret names, and shorter where it is long.
  Object? value(Object? value, [int depth = 0]) {
    if (depth > 8) return '…';
    switch (value) {
      case Map():
        final entries = value.entries.take(100);
        return <String, Object?>{
          for (final e in entries) '${e.key}': isSecret('${e.key}') ? mask : this.value(e.value, depth + 1),
          if (value.length > 100) '…': '(${value.length - 100} more)',
        };
      case Iterable():
        return [for (final v in value.take(100)) this.value(v, depth + 1), if (value.length > 100) '… (${value.length - 100} more)'];
      case String():
        final text = _address(forget(value));
        return text.length > _maxText ? '${_cut(text, _maxText)}…' : text;
      case null || num() || bool():
        return value;
      default:
        return '${value.runtimeType}';
    }
  }

  static String _cut(String text, int length) =>
      text.substring(0, length > 0 && length < text.length && (text.codeUnitAt(length) & 0xFC00) == 0xDC00 ? length - 1 : length);

  static String cut(String text, int length) => text.length > length ? '${_cut(text, length)}…' : text;

  /// Without the values hidden elsewhere (but not those so short that they are in every text).
  String forget(String text) {
    final forms = <String>{
      for (final s in _seen)
        if (s.length >= 4) ...[s, Uri.encodeComponent(s), Uri.encodeQueryComponent(s), jsonEncode(s).substring(1, jsonEncode(s).length - 1), const HtmlEscape().convert(s)],
    }.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    if (forms.isEmpty) return text;
    return text.replaceAll(RegExp(forms.map(RegExp.escape).join('|')), mask);
  }

  static final RegExp _pair = RegExp(r'(?<before>"(?<key>(?:[^"\\]|\\.)*)"\s*:\s*)(?:"(?:[^"\\]|\\.)*"?|[^\s,}\]"\[{]+)', dotAll: true);
  static final RegExp _open = RegExp(r'"((?:[^"\\]|\\.)*)"\s*:\s*[\[{]', dotAll: true);
  static final RegExp _form = RegExp(r'(?<before>(?:^|[?&;#\s])(?<key>[^=&?;#\s"<>]{1,200})=)(?<value>[^&;\s"<>#]+)');
  static final RegExp _part = RegExp(
    r'(?<before>^content-disposition:[^\r\n]{0,500}?\bname="(?<key>[^"\r\n]*)"[^\r\n]*(?:\r?\n[^\r\n]+){0,20}\r?\n\r?\n)(?:(?!\r?\n--)[\s\S])+',
    multiLine: true,
    caseSensitive: false,
  );
  static final RegExp _attribute = RegExp(r'<|\b(name|value|content)="([^"]*)');
  static final RegExp _known = RegExp(r'''pbkdf2\$[^\s"'<>&]+|\$(?:2[abxy]|argon2id?)\$[^\s"'<>&]+|\beyJ[\w-]+\.[\w-]+(?:\.[\w-]*)?''');

  /// Text that isn't parsed: JSON that is cut off or broken, a form or the query of a URL, the parts of a multipart body,
  /// the fields of a page; and tokens and password hashes anywhere.
  String text(String given) {
    var text = forget(given);
    String hide(Match m) => isSecret(_name((m as RegExpMatch).namedGroup('key')!)) || m.groupNames.contains('value') && Mask.holdsSecret(m.namedGroup('value')!, isSecret)
        ? '${m.namedGroup('before')}$mask'
        : m[0]!;
    text = text.replaceAllMapped(_pair, hide);
    // "tokens": [... or "args": [...: where it ends isn't known, and arguments go by position. All that follows goes
    for (final m in _open.allMatches(text)) {
      if (m[1] != 'args' && !isSecret(_name(m[1]!))) continue;
      text = '${text.substring(0, m.end)}$mask';
      break;
    }
    return _fields([_form, _part].fold(text, (t, pattern) => t.replaceAllMapped(pattern, hide))).replaceAll(_known, mask);
  }

  /// A page without the values of its fields that have a secret name: `<input name="token" value="...">`, `<meta name="csrf-token"
  /// content="...">`. It goes through the text once, for a page can have thousands of them.
  static String _fields(String text) {
    final hidden = <(int, int)>[];
    var secret = false;
    (int, int)? value;
    for (final m in _attribute.allMatches(text)) {
      if (m[1] == null) {
        secret = false;
        value = null;
      } else if (m[1] == 'name') {
        secret = isSecret(_name(m[2]!));
      } else if (m[2]!.isNotEmpty) {
        value = (m.end - m[2]!.length, m.end);
      }
      if (secret && value != null) {
        hidden.add(value);
        value = null;
      }
    }
    if (hidden.isEmpty) return text;
    final out = StringBuffer();
    var from = 0;
    for (final (start, end) in hidden) {
      out.write('${text.substring(from, start)}$mask');
      from = end;
    }
    return '$out${text.substring(from)}';
  }

  /// A name as it was meant: `pass%77ord` and `pass\u0077ord` are password.
  static String _name(String name) {
    try {
      return Uri.decodeComponent(name.replaceAllMapped(RegExp(r'\\u([0-9a-fA-F]{4})'), (m) => String.fromCharCode(int.parse(m[1]!, radix: 16))));
    } on ArgumentError {
      return name;
    }
  }

  /// A URL, also one in the middle of a header: without the secrets in its query, and in its path where the route names them.
  String url(String given) {
    final hidden = given.replaceAllMapped(RegExp(r'(?<origin>[a-z][a-z0-9+.-]{0,30}://[^/?#\s"<>;,]*)?(?<path>/[^?#\s"<>;,]*)', caseSensitive: false), (m) {
      final origin = ((m as RegExpMatch).namedGroup('origin') ?? '').replaceFirst(RegExp('//[^@]*@'), '//$mask@');
      final path = m.namedGroup('path')!;
      final secrets = [
        for (final e in (routeParams?.call(path) ?? const <String, String>{}).entries)
          if (isSecret(e.key) && e.value.isNotEmpty) e.value,
      ];
      return '$origin${path.split('/').map((part) => secrets.contains(part) || secrets.contains(_name(part)) ? mask : part).join('/')}';
    });
    return text(hidden);
  }

  Map<String, String> headers(Map<String, String> headers) => {for (final e in headers.entries) e.key: isSecret(e.key) ? mask : url(e.value)};

  /// The longest statement that is kept, in characters.
  static const int _maxSql = 100000;

  /// A statement and its bindings, without those that go to a secret column, and those of which nothing tells where they go.
  ({String sql, List<Object?> bindings}) query(String sql, List<Object?> bindings) {
    final found = SqlColumns.of(sql, bindings.length, isSecret: isSecret);
    final known = <String, bool>{}; // (thousands of values can have the same column)
    bool secret(String column) => known[column] ??= isSecret(column);
    final out = [
      for (final (i, value) in bindings.indexed)
        switch (found?.bindings[i] ?? const [SqlColumns.unknown]) {
          _ when value == null || value is bool => value,
          final columns when columns.any(secret) || (value is! num && columns.contains(SqlColumns.unknown)) => mask,
          _ => value,
        },
    ];
    final shown = _cutSql(forget(_withoutTexts(sql, found?.texts.where((t) => t.columns.any((c) => c == SqlColumns.unknown || secret(c))))));
    return (
      sql: text(shown),
      bindings: [
        for (final b in out)
          b is List<int>
              ? 'binary, ${b.length} bytes'
              : b is String || b is num
                  ? (_seen.contains('$b') ? mask : (b is String ? cut(b.replaceAll(_known, mask), _maxText) : b))
                  : b is bool || b == null
                      ? b
                      : '$b',
      ],
    );
  }

  /// [sql] with a mask for each of [texts]; for each text there is when they aren't known.
  static String _withoutTexts(String sql, Iterable<SqlText>? texts) {
    final out = StringBuffer();
    var from = 0;
    void hide(int start, int end) {
      out.write("${sql.substring(from, start)}'$mask'");
      from = end;
    }

    texts?.forEach((t) => hide(t.start, t.end));
    while (texts == null) {
      final start = sql.indexOf("'", from), end = start < 0 ? -1 : sql.indexOf("'", start + 1);
      if (start < 0) break;
      hide(start, end < 0 ? sql.length : end + 1);
    }
    return '$out${sql.substring(from)}';
  }

  static String _cutSql(String sql) {
    final cut = Mask.cut(sql, _maxSql);
    return cut == sql ? sql : '$cut (cut at 100,000 characters)';
  }
}
