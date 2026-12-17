/// Conditions in a component's body: what the browser shows in every state, what a page gives away, and what is refused.
library;

import 'package:lyn_dart/lyn_dart.dart';
import 'flow_cases.dart';
import 'flow_harness.dart';
import 'harness.dart';

CompiledFile _compile(String body) => FileCompiler.compileSource('''
String loadIt() => 'x';
LynNode Other() { return <i>other</i>; }
LynNode Box({bool admin = false, String secret = '', String other = '', List<dynamic> rows = const []}) {
  var n = state(0);
  var m = state(false);
  ${body.replaceAllMapped(RegExp(r'VIEW<(.*?)>VIEW'), (m) => view(m[1]!))}
}
''', file: 'Box.lynd');

void registerFlowTests() {
  group('Conditions in the body', () {
    test('${flowCases.length} bodies show in every state what the server shows, and give nothing else away', () async {
      final app = await FlowApp.start(flowCases);
      try {
        final problems = <String>[];
        for (final name in flowCases.keys) {
          for (final admin in const [false, true]) {
            problems.addAll(await app.problems(name, admin: admin));
          }
        }
        if (problems.isNotEmpty) throw TestFailure('${problems.length} problems:\n${problems.take(25).join('\n')}');
      } finally {
        app.stop();
      }
    });

    for (final MapEntry(key: what, value: (body, message)) in flowErrors.entries) {
      test('is refused, at its line: $what', () {
        final e = expectThrows<CompileError>(() => _compile(body));
        expectContains(e.message, message);
        expect(e.line, 6);
      });
    }

    test('an if on props alone, without state, adds no JavaScript', () {
      final cf = FileCompiler.compileSource('''
LynNode Plain({bool admin = false}) {
  if (!admin) return null;
  return <p>{admin ? 'yes' : 'no'}</p>;
}
''', file: 'Plain.lynd');
      expect(cf.jsComponents['Plain'], '');
      expectContains(cf.dartCode, 'return LynNode.empty;');
    });
  });
}
