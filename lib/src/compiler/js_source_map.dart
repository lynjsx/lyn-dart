/// Breakpoints in browser code: the JavaScript of a component as `lynd serve` sends it to a browser on the same computer, with
/// an inline source map.
///
/// Every statement of a handler, a call() callback and a local function stands on a line of its own, so that a breakpoint on its
/// line in the .lynd file stops there and not in code that runs while the page loads. [DartToJs] marks the statements, and
/// [finish] turns the marks into the map. A mark is a line number between two characters of the private use area.
library;

import 'dart:convert';
import 'dart:io';
import 'dart_ast.dart';
import 'dart_parser.dart';

class JsSourceMap {
  static const _open = '\uE000', _close = '\uE001';
  static final _mark = RegExp('$_open(\\d+)$_close');

  /// Whether a source can be marked: it has no such characters itself.
  static bool usable(String source) => !source.contains(_open) && !source.contains(_close);

  static String mark(int line) => '$_open$line$_close';

  /// Ends the lines of a function: what comes after it stands on a line that isn't in the map.
  static final end = mark(0);

  static String strip(String js) => js.replaceAll(_mark, '');

  /// The code to run while debugging. Null when it has no marks, or isn't the code of the page ([plain]) otherwise.
  /// [functions]: the marked ones. The map has only their text, so nothing that runs on the server comes to the browser with it.
  static String? finish(String marked, String plain, {required String component, required String file, required String source, required Iterable<Node> functions}) {
    if (!marked.contains(_open) || strip(marked) != plain) return null;
    final js = marked.replaceAllMapped(_mark, (m) => '\n${m[0]}');
    final mappings = <String>[];
    var before = 0;
    for (final line in js.split('\n')) {
      final at = int.parse(_mark.matchAsPrefix(line)?[1] ?? '0');
      mappings.add(at == 0 ? '' : 'AA${_vlq(at - 1 - before)}A');
      if (at > 0) before = at - 1;
    }
    final path = File(file).absolute.uri.normalizePath().toString().replaceAll('[', '%5B').replaceAll(']', '%5D');
    final map = jsonEncode({
      'version': 3,
      'sources': [path],
      'sourcesContent': [_only(source, functions)],
      'names': const <String>[],
      'mappings': mappings.join(';'),
    });
    final name = '${file.split(RegExp(r'[/\\]')).last}.$component'.replaceAll(RegExp(r'[^\p{L}\p{Nd}._\-\[\]]', unicode: true), '_');
    return '${strip(js).trimRight()}\n//# sourceURL=lyn:///$name.js\n'
        '//# sourceMappingURL=data:application/json;charset=utf-8;base64,${base64Encode(utf8.encode(map))}\n';
  }

  /// [source] with spaces for all but the code of [functions], without its comments.
  static String _only(String source, Iterable<Node> functions) {
    final lines = source.split('\n');
    final out = [for (final l in lines) List.filled(l.length, 32)];
    for (final f in functions) {
      final code = f.src.text;
      var line = f.line, at = f.start, column = 0;
      for (final (start, end) in DartParser.tokens(Src(code.substring(f.start, f.end), 1))) {
        final between = '\n'.allMatches(code.substring(at, f.start + start)).length;
        if (between > 0) column = 0;
        line += between;
        at = f.start + start;
        // (in the parsed code a piece of markup stands as a call, so a place is found by its line and its text)
        for (final part in code.substring(at, f.start + end).split('\n').indexed) {
          if (part.$1 > 0) {
            line++;
            column = 0;
          }
          if (line > lines.length) break;
          final found = lines[line - 1].indexOf(part.$2, column);
          if (found < 0) continue;
          out[line - 1].setRange(found, found + part.$2.length, part.$2.codeUnits);
          column = found + part.$2.length;
        }
        at = f.start + end;
      }
    }
    return out.map(String.fromCharCodes).join('\n');
  }

  static String _vlq(int n) {
    const digits = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    var v = n < 0 ? (-n << 1) | 1 : n << 1;
    final out = StringBuffer();
    do {
      final digit = v & 31;
      v >>= 5;
      out.write(digits[v > 0 ? digit | 32 : digit]);
    } while (v > 0);
    return out.toString();
  }
}
