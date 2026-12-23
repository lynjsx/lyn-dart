/// What a page carries, so that it also works when navigation swaps it into another one.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

/// An app of [files], served for [use].
Future<void> withApp(Map<String, String> files, Future<void> Function(LynProject app) use) async {
  final dir = Directory.systemTemp.createTempSync('lyn_page_');
  final project = LynProject(LynConfig.load((dir..createSync()).path));
  try {
    File('${dir.path}/lyn.json').writeAsStringSync('{}');
    files.forEach((name, code) => File('${dir.path}/ui/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(code));
    final report = project.compileAll();
    if (!report.ok) throw TestFailure('does not compile: ${report.diagnostics}');
    await project.startWorker();
    await use(project);
  } finally {
    project.dispose();
    dir.deleteSync(recursive: true);
  }
}

Future<String> pageOf(LynProject app, String path) async {
  final res = await app.handleInWorker(LynRequest(method: 'GET', rawUri: path));
  if (res.status != 200) throw TestFailure('$path: ${res.status} ${res.body}');
  return res.body;
}

/// The props of the only island in [page].
Map<String, dynamic> propsOf(String page) {
  final json = RegExp(r'data-pe-state="[^"]*">(.*?)</script>').allMatches(page).single[1]!;
  return (jsonDecode(json) as Map)['props'] as Map<String, dynamic>;
}

void registerPageTests() {
  group('Pages', () {
    const files = {
      'pages/layout.lynd': '''
LynNode Layout({LynNode children = LynNode.empty}) {
  Page.title('Layout');
  var open = state(false);
  return (<div><button onClick={() { open = !open; }}>{open ? 'close' : 'menu'}</button>{children}</div>);
}
''',
      'pages/index.lynd': "LynNode Index() { return <a href=\"/counter\">count</a>; }",
      'pages/counter.lynd': '''
LynNode Counter() {
  Page.title('Counter');
  var n = state(1);
  return (<main><button onClick={() { n = n + 1; }}>+</button>{n > 1 ? <b>{n}</b> : null}</main>);
}
''',
    };

    test('an island has its state right after it, inside the slot that navigation swaps', () async {
      await withApp(files, (app) async {
        final page = await pageOf(app, '/counter');
        final slot = RegExp(r'<lyn-slot data-pe-slot="RootLayout">(.*?)</lyn-slot>', dotAll: true).firstMatch(page)![1]!;
        final id = RegExp(r'data-pe-id="([^"]+)" data-pe-comp="Counter"').firstMatch(slot)![1]!;
        expectContains(slot, '<script type="application/json" data-pe-state="$id">{"state":{"n":1}');
        // Two pages in one document: no two islands with one id
        final again = await pageOf(app, '/counter');
        expectNotContains(again, 'data-pe-id="$id"');
      });
    });

    test('a page names the runtime modules its components need, for a document without them', () async {
      await withApp(files, (app) async {
        final page = await pageOf(app, '/counter');
        final script = RegExp(r'<script data-lyn-components>(.*?)</script>', dotAll: true).firstMatch(page)![1]!;
        expectContains(script, '(["blocks"], () => {');
        expectContains(script, '.js?v=${BrowserRuntime.version()}');
        expectContains(script, 'if (Date.now() - last > 60000) window.location.reload()'); // not again and again
      });
    });

    test("what stands inside a component belongs to the one around it, unless that can't work", () async {
      const card = "LynNode Card({LynNode children = LynNode.empty}) { return <section>{children}</section>; }";
      const page = "LynNode Index() { var n = state(0); return (<main><Card>\n<button id=\"inc\" onClick={() { n = n + 1; }}>{n} times</button></Card></main>); }";
      await withApp({'Card.lynd': card, 'pages/index.lynd': page}, (app) async {
        final ran = await BrowserSession(runtimeDistDir: BrowserRuntime.resolveDistDir()!).runScript(
          html: await pageOf(app, '/'),
          scriptBody: "document.querySelector('#inc').click(); await flush(); return { text: document.querySelector('#inc').textContent };",
        );
        expect(ran.consoleErrors, []);
        expect(ran.data['text'], '1 times');
      });
      final open = card.replaceFirst('{ return <section>', '{ var open = state(true); return <section hidden={!open}>');
      final refused = await expectThrowsAsync<TestFailure>(() => withApp({'Card.lynd': open, 'pages/index.lynd': page}, (_) async {}));
      expectContains(refused.message, 'line: 2');
      expectContains(refused.message, 'This markup stands inside <Card>');
    });

    test('a textarea with a value keeps its text, in a real document too', () async {
      const page = r'''
LynNode Index() {
  var t = state('saved text');
  var lines = state('\nsecond');
  var none = state<String?>(null);
  var n = state(0);
  var open = state(true);
  var own = state<String?>('its own');
  var yes = state(true);
  return (<form>
    <button type="button" id="again" onClick={() { n = n + 1; }}>+</button>
    <button type="button" id="change" onClick={() { t = 'new'; lines = 'x\r\ny'; }}>change</button>
    <button type="button" id="hide" onClick={() { open = !open; }}>hide</button>
    {open ? <b>{n}<textarea class="value" value={t} onInput={(e) { t = e.target.value; }}></textarea><textarea class="lines" value={lines}></textarea>
      <textarea class="empty" value={none}></textarea><textarea class="both" value={t}>child {n}</textarea></b> : null}
    <div>{open ? <section><b>x</b><i>{n}</i>{t != '' ? <u><textarea class="hole" value={t}></textarea><textarea class="holechild">{t}</textarea></u> : null}</section> : null}</div>
    <p>{own == null ? <textarea class="own">child {n}</textarea> : <textarea class="own" value={own} onInput={(e) { own = e.target.value; }}></textarea>}<textarea class="yes" value={yes}></textarea><button type="button" id="unset" onClick={() { own = null; n = n + 1; }}>-</button></p>
  </form>);
}
''';
      await withApp({'pages/index.lynd': page}, (app) async {
        final html = await pageOf(app, '/');
        expectContains(html, '<textarea class="lines">\n\nsecond</textarea>', 'browsers leave out the first line break');
        final file = File('${app.config.root}/page.html')..writeAsStringSync(html);
        final ran = Process.runSync('node', ['test/pages/textarea.js', file.path, BrowserRuntime.resolveDistDir()!]);
        if (ran.exitCode != 0) throw TestFailure('${ran.stdout}${ran.stderr}');
      });
    });

    test("a layout's title is for pages without one", () async {
      await withApp(files, (app) async {
        expectContains(await pageOf(app, '/counter'), '<title>Counter</title>');
        expectContains(await pageOf(app, '/'), '<title>Layout</title>');
      });
    });
  });
}
