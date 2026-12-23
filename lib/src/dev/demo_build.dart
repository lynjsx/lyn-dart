/// The program of a process of its own that turns a component and its demo (`demo.lynd` in the folder it is given) into
/// `demo.dill`. Started by `remote_demo.dart`.
library;

import 'dart:io';
import '../compiler/analyzer.dart';
import '../compiler/file_compiler.dart';
import '../core/errors.dart';
import '../core/json_util.dart';
import 'process_group.dart';

Future<void> main(List<String> args) async {
  ProcessGroup.own();
  try {
    await _build(args[0]);
    exit(0);
  } on CompileError catch (e) {
    stderr.writeln('line ${e.line}: ${e.message}');
  } on FormatException catch (e) {
    stderr.writeln(e.message);
  }
  exit(1);
}

/// Dart reaches the rest of the system only through what a file imports, so that is what a demo doesn't get to choose. Any
/// text that could be such a line is refused, wherever it stands: what one reads as a comment, another reads as code.
final RegExp _directive = RegExp(r'''(?<![\w$])(import|export|part|library|augment)(?:\s*(?:r?['"]|/[*/])|\s+(?:of|augment)\b)''');
const _allowed = {'package:lyn_dart/lyn_dart.dart', 'dart:core', 'dart:async', 'dart:collection', 'dart:convert', 'dart:math'};

/// What stands for code that isn't in the file, or tells the compiler more than a demo has to say: `external`, `@pragma`.
String? _notItsOwn(String code) {
  final bare = StringBuffer();
  for (var p = 0; p < code.length;) {
    final next = Analyzer.skipWsAndComments(code, p);
    if (next > p) {
      bare.write(' ');
      p = next;
    } else if (code[p] == "'" || code[p] == '"') {
      bare.write("''");
      p = Analyzer.skipString(code, p);
    } else {
      bare.write(code[p++]);
    }
  }
  return RegExp(r'(?<![\w$.])external (?:[\w$]|\()|@ ?(?:[\w$]+ ?\. ?)?pragma\b').firstMatch('$bare')?[0];
}

Future<void> _build(String dir) async {
  final source = File('$dir/demo.lynd').readAsStringSync().replaceAllMapped(
      RegExp(r'''^\s*import\s+['"]([\w:/.]+)['"](?:\s+as\s+\w+)?\s*;[ \t]*$''', multiLine: true), (m) => _allowed.contains(m[1]) ? '' : m[0]!);
  void check(String text) {
    final found = _directive.firstMatch(text);
    if (found == null) return;
    final line = text.substring(found.start).split('\n').first;
    throw FormatException('A demo can only use what renders markup, and has no "${line.length > 80 ? '${line.substring(0, 80)}...' : line}"');
  }

  check(source);
  const name = 'LynStudioDemo';
  final made = FileCompiler.compileSource(source, file: 'demo.lynd', className: name);
  final components = [for (final c in made.analysis.components) c.name];
  if (!components.contains('Demo')) throw const FormatException('The demo has no component named Demo');

  const start = "import 'package:lyn_dart/lyn_dart.dart';\n// __LYN_SHARED_IMPORT__\n";
  final at = made.dartCode.indexOf(start);
  if (at < 0) throw StateError('The start of the generated file has changed');
  final code = made.dartCode.substring(at + start.length);
  check(code);
  final foreign = _notItsOwn(code);
  if (foreign != null) throw FormatException('A demo can only use code of its own, and has no "${foreign.startsWith('@') ? '@pragma' : 'external'}"');
  File('$dir/lyn_demo.dart').writeAsStringSync("import 'dart:async';\nimport 'dart:collection';\nimport 'dart:convert';\nimport 'dart:math' as math;\n"
      "import 'package:lyn_dart/src/dev/demo_library.dart';\n$code");
  File('$dir/main.dart').writeAsStringSync('''
import 'package:lyn_dart/src/dev/demo_page.dart';
import 'lyn_demo.dart';

void main(List<String> args) {
  final demo = $name();
  runDemo(args, {
${components.map((c) => '    ${LynJson.dartQuote(c)}: demo.$c,').join('\n')}
  }, const {
${made.jsComponents.entries.map((e) => '    ${LynJson.dartQuote(e.key)}: ${LynJson.dartQuote(e.value)},').join('\n')}
  });
}
''');
  final res = await Process.run(Platform.resolvedExecutable, ['compile', 'kernel', '--packages=$dir/packages.json', '$dir/main.dart', '-o', '$dir/demo.dill']);
  if (res.exitCode == 0) return;
  final errors = [
    for (final m in RegExp(r'^.*?lyn_demo\.dart:(\d+):\d+: Error: (.*)$', multiLine: true).allMatches('${res.stdout}\n${res.stderr}')) m[2]!,
  ];
  throw FormatException(errors.isEmpty ? '${res.stdout}\n${res.stderr}'.trim() : errors.take(5).join('\n'));
}
