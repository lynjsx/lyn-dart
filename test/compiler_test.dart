/// Compiler, reactivity, 0-byte static JS, LineMap, RBAC JSX gating, minimal projection & compile-time security tests.
library;

import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

void registerCompilerTests() {
  group('Compiler (.lynd)', () {
    test('static component emits 0 bytes of JavaScript', () {
      final cf = FileCompiler.compileSource('''
LynNode StaticBanner(String title) {
  return (
    <section class="banner">
      <h1>{title}</h1>
      <p>Pure server HTML</p>
    </section>
  );
}
''', file: 'StaticBanner.lynd');

      expect(cf.jsComponents['StaticBanner'], '');
      expect(cf.meta['StaticBanner']?.interactive, false);
      expect(cf.meta['StaticBanner']?.jsBytes, 0);
      expectContains(cf.dartCode, 'Html.element("section"');
      expectContains(cf.dartCode, 'prop<String>(__p, "title"');
    });

    test('reactive state, generic state<T>, derived vars, and events compile cleanly', () {
      final cf = FileCompiler.compileSource('''
LynNode Counter() {
  var count = state(0);
  var items = state<List<dynamic>>([]);
  final doubled = count * 2;
  return (
    <div>
      <button onClick={() { count = count + 1; }}>+</button>
      <span>{count} / {doubled} / {items.length}</span>
    </div>
  );
}
''', file: 'Counter.lynd');

      expect(cf.meta['Counter']?.interactive, true);
      final js = cf.jsComponents['Counter']!;
      expectContains(js, '__lyn.register("Counter"');
      expectContains(js, 's.count = (s.count + 1)');
      expectContains(js, '(s.count * 2)');
      expectNotContains(cf.dartCode, 'state<List<dynamic>>');
      expectContains(cf.dartCode, '__lynState["items"] = items;');
    });

    test('library shop.ui.pages; is the namespace of a file, and is not copied below the imports', () {
      const card = 'LynNode Card(String title) {\n  return (<b class="card">{title}</b>);\n}\n';
      final cf = FileCompiler.compileSource("// The card\nlibrary shop.ui.components;\n\nimport 'dart:convert';\n\n$card", file: 'Card.lynd');
      expectNotContains(cf.dartCode, 'library shop');
      expectContains(cf.dartCode, "import 'dart:convert';");
      final plain = expectThrows<CompileError>(
          () => FileCompiler.compileSource('\n\nLynNode Bad() {\n  return (<p onclick={() {}}>x</p>);\n}\n', file: 'Bad.lynd'));
      final named = expectThrows<CompileError>(
          () => FileCompiler.compileSource('library shop.ui;\n\nLynNode Bad() {\n  return (<p onclick={() {}}>x</p>);\n}\n', file: 'Bad.lynd'));
      expect(named.line, plain.line);
      for (final (message, source) in [
        ('library goes first', '${card}library shop.ui;\n'),
        ('library goes first', "import 'dart:convert';\nlibrary shop.ui;\n$card"),
        ('library goes first', '@Auth()\nlibrary shop.ui;\n$card'),
        ('in shop.ui already', 'library shop.ui;\nlibrary shop.api;\n$card'),
        ('Write the namespace as', 'library;\n$card'),
      ]) {
        expectContains(expectThrows<CompileError>(() => FileCompiler.compileSource(source, file: 'Card.lynd')).message, message);
      }
    });

    test('rejects lowercase onclick={...} at compile time (finding #13)', () {
      final err = expectThrows<CompileError>(() {
        FileCompiler.compileSource('''
LynNode Bad() {
  var n = state(0);
  return <button onclick={() { n = n + 1; }}>Click</button>;
}
''', file: 'Bad.lynd');
      });
      expectContains(err.message.toLowerCase(), 'onclick');
    });

    test('rejects srcdoc={...} iframe injection at compile time (H-25)', () {
      final err = expectThrows<CompileError>(() {
        FileCompiler.compileSource('''
LynNode BadFrame(String html) {
  return <iframe srcdoc={html}></iframe>;
}
''', file: 'BadFrame.lynd');
      });
      expectContains(err.message.toLowerCase(), 'srcdoc');
    });

    test('rejects html={...} combined with child elements at compile time', () {
      expectThrows<CompileError>(() {
        FileCompiler.compileSource('''
LynNode BadHtml(String raw) {
  return <div html={raw}><span>child</span></div>;
}
''', file: 'BadHtml.lynd');
      });
    });

    test('RBAC permission="..." gates SSR & JS without leaking permission attribute', () {
      final cf = FileCompiler.compileSource('''
LynNode Toolbar() {
  var count = state(0);
  return (
    <div>
      <button permission="tasks.delete" onClick={() { count = 0; }}>Reset</button>
    </div>
  );
}
''', file: 'Toolbar.lynd');

      expectTrue(cf.analysis.discoveredPermissions.contains('tasks.delete'));
      expectContains(cf.dartCode, 'isAllowed("tasks.delete")');
      expectNotContains(cf.dartCode, '"permission": "tasks.delete"');
    });

    test('minimal state projection (finding #14) projects only keys read by browser', () {
      final cf = FileCompiler.compileSource('''
LynNode ProfileCard() {
  final user = {'name': 'Ada', 'role': 'admin', 'password_hash': 'SECRET'};
  var open = state(false);
  return (
    <div>
      <button onClick={() { open = !open; }}>Toggle</button>
      {open ? <p>{user['name']}</p> : null}
    </div>
  );
}
''', file: 'ProfileCard.lynd');

      expectContains(cf.dartCode, 'ComponentContext.projectKeys(user, const ["name"])');
      final projected = ComponentContext.projectKeys(
        {'name': 'Ada', 'password_hash': 'SECRET'},
        const ['name'],
      ) as Map<String, dynamic>;
      expect(projected, {'name': 'Ada'});
      expectFalse(projected.containsKey('password_hash'));
    });

    test('call() supports both handle style and Dart 3 record destructuring', () {
      final cf = FileCompiler.compileSource('''
String saveNote(String text) => text.trim();

LynNode NoteBox() {
  var text = state('');
  final (data, status, error, loading, run, progress) = call('saveNote');
  return (
    <div>
      <button onClick={() { run(text); }}>Save ({status} {progress}%)</button>
      {loading ? <span>Saving...</span> : <span>{data}</span>}
    </div>
  );
}
''', file: 'NoteBox.lynd');

      final js = cf.jsComponents['NoteBox']!;
      expectContains(js, 'calls:');
      expectContains(js, 's.__call(0, s.text)');
      expectTrue(cf.meta['NoteBox']!.modules.contains('call'));
    });

    test('live() 1-arg auto-tracks DB reads and 2-arg binds explicit channel', () {
      final cf = FileCompiler.compileSource('''
List<dynamic> fetchRows() => [];

LynNode Feed() {
  var autoRows = live(fetchRows());
  var chanRows = live('feed:main', fetchRows());
  return <div>{autoRows.length} / {chanRows.length}</div>;
}
''', file: 'Feed.lynd');

      expectContains(cf.dartCode, 'Live.trackReads(() => fetchRows())');
      expectContains(cf.dartCode, "__lynLive[\"chanRows\"]");
      expectTrue(cf.meta['Feed']!.modules.contains('live'));
    });

    test('1:1 LineMap maps generated Dart lines back to .lynd source lines', () {
      final cf = FileCompiler.compileSource('''
// line 1
// line 2
String ping() {
  return 'pong';
}
''', file: 'Ping.lynd');

      final genLines = cf.dartCode.split('\n');
      final retIdx = genLines.indexWhere((l) => l.contains("return 'pong';")) + 1;
      expectTrue(retIdx > 0, 'return line should exist');
      expect(cf.sourceLine(retIdx), 4, 'generated return line should map back to .lynd line 4');
    });

    test('Page.redirect inside JS handler enforces sameOrigin: true by default (H-09)', () {
      final cf = FileCompiler.compileSource('''
LynNode Go() {
  var target = state('/home');
  return (
    <div>
      <button onClick={() { Page.redirect(target); }}>Local</button>
      <button onClick={() { Page.redirect(target, external: true); }}>Ext</button>
    </div>
  );
}
''', file: 'Go.lynd');

      final js = cf.jsComponents['Go']!;
      expectContains(js, 'sameOrigin: true');
      expectContains(js, 'sameOrigin: !(true)');
    });
  });
}
