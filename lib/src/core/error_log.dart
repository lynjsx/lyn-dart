/// Where the exceptions go that a visitor isn't told about.
library;

import 'dart:io';
import '../config/env.dart';
import '../dev/mask.dart';
import '../runtime/source_map.dart';

class ErrorLog {
  /// Gets them instead of the terminal, for a service that collects errors. The message isn't [clean]ed then.
  static void Function(String where, Object error, StackTrace stack)? handler;

  /// Writes [error] to the terminal (stderr): where it happened, the message, and the lines of the app it went through.
  /// Nothing of the request but its route is in it.
  static void report(String where, Object error, [StackTrace stack = StackTrace.empty]) {
    final custom = handler;
    if (custom != null) {
      try {
        return custom(where, error, stack);
      } catch (e) {
        stderr.writeln('[lyn] ErrorLog.handler failed: ${clean('$e')}');
      }
    }
    final time = DateTime.now().toUtc().toIso8601String().substring(0, 19);
    stderr.writeln(['[lyn] ${time}Z $where: ${clean('$error')}', ..._places(stack)].join('\n    at '));
  }

  static final _frame = RegExp(r'^#\d+\s+(.+?) \((.+?):(\d+)(?::\d+)?\)$');

  /// The frames of the app's own code, those of .lynd files with their own lines.
  static List<String> _places(StackTrace stack) {
    final out = <String>[];
    for (final line in '$stack'.split('\n')) {
      final m = _frame.firstMatch(line.trim());
      if (m == null) continue;
      final file = m[2]!;
      final source = LynSourceMap.forFile(file);
      if (source != null) {
        final at = source.sourceLine(int.parse(m[3]!));
        if (at > 0) out.add('${source.displayPath}:$at');
      } else if (!RegExp(r'^(?:dart:|package:lyn_dart/|.*/(?:lyn_bundle|lyn_worker)\.dart$)').hasMatch(file)) {
        out.add('${file.replaceFirst('file://', '')}:${m[3]}');
      }
      if (out.length == 8) break;
    }
    return out;
  }

  static const _hidden = '••••••';
  // (Each starts at most once per place and looks a bounded way ahead: a message may be what a visitor sent)
  static final _bearer = RegExp(r'\b(Bearer|Basic)\s{1,3}[^\s,;"]{1,2000}', caseSensitive: false);
  static final _named = RegExp(
    r'''(?<![\w-])([\w-]{1,60})(["']?\s{0,3}[=:]\s{0,3})("[^"]{0,2000}"|'[^']{0,2000}'|[^\s,;&)}\]]{1,2000})''',
  );
  static final _secretName = RegExp(r'password|passwd|pwd|secret|token|api[_-]?key|authorization|cookie', caseSensitive: false);
  static final _inUrl = RegExp(r'://[^/\s:@]{1,200}:[^/\s@]{1,200}@');
  static final _long = RegExp(r'[A-Za-z0-9_\-]{40,}');

  /// [message] on lines that can't be taken for ones of their own, without the secrets of the environment and what looks
  /// like a password or a token.
  static String clean(String message) {
    var text = Mask.secrets(message.length > 2000 ? '${message.substring(0, 2000)}…' : message);
    for (final secret in Env.secretValues()) {
      text = text.replaceAll(secret, _hidden);
    }
    return text
        .replaceAllMapped(_bearer, (m) => '${m[1]} $_hidden')
        .replaceAllMapped(_named, (m) => _secretName.hasMatch(m[1]!) ? '${m[1]}${m[2]}$_hidden' : m[0]!)
        .replaceAll(_inUrl, '://$_hidden@')
        .replaceAll(_long, _hidden)
        .replaceAll(RegExp(r'[\x00-\x08\x0B-\x1F\x7F]'), ' ')
        .replaceAll('\n', '\n    | ');
  }
}
