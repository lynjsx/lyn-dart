/// Conditions in a component's body: what the browser shows in every state, what a page gives away, and what is refused.
library;

import 'dart:io';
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
        final problems = await app.problems(flowCases.keys);
        // Handlers show nothing by themselves: what their code can come to is what they get
        const given = {
          'HandlerDenied': ('', 'S'),
          'HandlerFlag': ('', 'S'),
          'HandlerFunction': ('P', 'S'),
          'HandlerAfterChange': ('P', 'P'),
          'HandlerLater': ('PS', ''),
          'HandlerSwitch': ('P', 'P'),
          'FieldsHandler': ('', ''),
        };
        for (final MapEntry(key: name, value: (guest, admin)) in given.entries) {
          for (final (who, words) in [(false, guest), (true, admin)]) {
            final page = await app.html(name, n: 1, admin: who);
            if (page.contains(secret) != words.contains('S')) problems.add('$name (admin: $who): $secret');
            if (page.contains(public) != words.contains('P')) problems.add('$name (admin: $who): $public');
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

    test('Page.redirect() in an if follows the state, and gives its target only to who can get there', () {
      final js = _compile("if (n > 1 && admin) Page.redirect('/to/\$secret'); return VIEW<{n}>VIEW;").jsComponents['Box']!;
      expectContains(js, 'kind: "redirect", fn: (s, p) => { if (((s.n > 1) && p.admin)) { return ("/to/" + String(p.secret)); } return null; return null; }');
    });

    test('the components in docs/components.md compile', () {
      final docs = File('docs/components.md').readAsStringSync();
      final code = RegExp(r'```dart\n(.*?)```', dotAll: true).allMatches(docs).map((m) => m[1]!).where((c) => c.contains('LynNode'));
      expectTrue(code.length >= 3);
      for (final c in code) {
        FileCompiler.compileSource(c, file: 'docs.lynd', extraServerFns: const {'loadMessages', 'loadSalaries'});
      }
    });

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
