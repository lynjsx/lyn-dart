/// The one place that takes secrets out of the messages that Studio and the Admin Console show or keep, and cuts texts.
///
/// A driver's error can repeat the address it was given, password included.
library;

import 'dart:io';
import '../config/env.dart';

abstract final class Mask {
  static const String hidden = '••••••••';
  static const int _characters = 1000;

  /// More of a message than this isn't even looked at.
  static const int _bytes = 64 * 1024;

  /// What a shell sets to a path, not to a secret, whatever the name looks like.
  static const _paths = {'PWD', 'OLDPWD', 'SSH_AUTH_SOCK'};

  /// What [secrets] leaves of [message], at most 1,000 characters of it.
  static String message(String message) => cut(secrets(start(message, _bytes).text), _characters);

  /// An error as [message], without the name that Dart puts before some.
  static String error(Object error) => message(switch (error) {
        ArgumentError(:final message?) => '$message',
        StateError(:final message) => message,
        FormatException(:final message) => message,
        _ => '$error'.replaceFirst(RegExp(r'^(?:Exception|FileSystemException): '), ''),
      });

  /// [message] without the user and password of an address (also one that can't be parsed, or has no scheme), the values of
  /// `password=` and the like, and the values of secret settings.
  static String secrets(String message) {
    final values = <String>{
      for (final MapEntry(key: name, :value) in Env.all().entries)
        // (a shorter one is in every text)
        if (value.length >= 4 && Env.isSecretName(name) && !_isPath(name, value)) ...[value, Uri.encodeComponent(value)],
    }.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    var text = message;
    if (values.isNotEmpty) text = text.replaceAll(RegExp(values.map(RegExp.escape).join('|')), hidden);
    return text
        .replaceAllMapped(RegExp(r'\S+'), (m) => _address(m[0]!))
        .replaceAllMapped(_password, (m) => '${m[1]}${m[2]}$hidden');
  }

  static final _password = RegExp(r'''(?<![A-Za-z])(password|passwd|pwd)(\s*=\s*)(?:"[^"]*"?|'[^']*'?|[^\s;,&)]+)''', caseSensitive: false);

  /// Whether a setting is a path of the shell's, or a folder: the app's own is in every message that names a file of it.
  static bool _isPath(String name, String value) =>
      _paths.contains(name) || RegExp(r'^(?:/|[A-Za-z]:[/\\])').hasMatch(value) && FileSystemEntity.isDirectorySync(value);

  /// A word without what an address in it has before its last @ (S3cr/et@1 is a password somebody has):
  /// `redis://app:secret@host`, and `app:secret@host`. `ann@x.example` has no password, and stays.
  static String _address(String word) {
    final at = word.lastIndexOf('@');
    if (at < 0) return word;
    final before = word.substring(0, at);
    final scheme = before.indexOf('://');
    if (scheme >= 0) return '${before.substring(0, scheme + 3)}$hidden${word.substring(at)}';
    // The first colon with something behind it; not one after a closing quote, as in {"id":7,"to":"ann@x.example"}
    for (var colon = before.indexOf(':'); colon >= 0; colon = before.indexOf(':', colon + 1)) {
      if (colon == at - 1 || _quoteEnds(before.substring(colon > 8 ? colon - 8 : 0, colon))) continue;
      final user = before.lastIndexOf(RegExp('["\'`(<\\[{=,;]'), colon) + 1;
      return '${before.substring(0, user)}$hidden${word.substring(at)}';
    }
    return word;
  }

  /// Whether [text] ends with a quote that closes: one at the start, or after a sign (`dsn=':secret@host'`), opens.
  static bool _quoteEnds(String text) {
    final name = text.replaceFirst(RegExp(r'''["'\\]+$'''), ''); // (also \", in JSON that is a text of other JSON)
    return RegExp('["\']\$').hasMatch(text) && name.isNotEmpty && !'(<[{=,;:`'.contains(name[name.length - 1]);
  }

  // ---- Cutting ----

  /// At most [characters] (code points) of [text], then … when there was more.
  static String cut(String text, int characters) {
    if (text.length <= characters) return text;
    var end = 0;
    for (var n = 0; n < characters && end < text.length; n++) {
      end += _isPair(text, end) ? 2 : 1;
    }
    return end < text.length ? '${text.substring(0, end)}…' : text;
  }

  /// The start of a text of any size, at most [bytes] of UTF-8 and then … when there was more. The rest is never looked at.
  static ({String text, bool isCut}) start(String text, int bytes) {
    if (text.length * 3 <= bytes) return (text: text, isCut: false);
    var end = 0;
    for (var size = 0; end < text.length;) {
      final c = text.codeUnitAt(end);
      final pair = _isPair(text, end);
      size += c < 0x80 ? 1 : (c < 0x800 ? 2 : (pair ? 4 : 3));
      if (size > bytes) return (text: '${text.substring(0, end)}…', isCut: true);
      end += pair ? 2 : 1;
    }
    return (text: text, isCut: false);
  }

  static bool _isPair(String text, int at) =>
      at + 1 < text.length && (text.codeUnitAt(at) & 0xFC00) == 0xD800 && (text.codeUnitAt(at + 1) & 0xFC00) == 0xDC00;
}
