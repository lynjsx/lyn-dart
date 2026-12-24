/// What a page carries, so that it also works when navigation swaps it into another one.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

/// An app of [files], served for [use].
Future<void> withApp(Map<String, String> files, Future<void> Function(LynProject app) use, {void Function(LynProject app)? prepare}) async {
  final dir = Directory.systemTemp.createTempSync('lyn_page_');
  final project = LynProject(LynConfig.load((dir..createSync()).path));
  try {
    File('${dir.path}/lyn.json').writeAsStringSync('{}');
    files.forEach((name, code) => File('${dir.path}/ui/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(code));
    final report = project.compileAll();
    if (!report.ok) throw TestFailure('does not compile: ${report.diagnostics}');
    prepare?.call(project);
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

    test('what was typed or chosen in an input before the page started stays, when the server wrote it for the same value', () async {
      const fields = '''
      <input id="{in}-text" value={text} onInput={(e) { text = e.target.value; }}/>
      <input id="{in}-search" type="search" value={text}/>
      <input id="{in}-email" type="email" value={mail}/>
      <input id="{in}-number" type="number" value={num} onInput={(e) { num = int.parse(e.target.value); }}/>
      <input id="{in}-range" type="range" value={num}/>
      <input id="{in}-date" type="date" value={day}/>
      <input id="{in}-null" value={none}/>
      <input id="{in}-false" value={no}/>
      <input id="{in}-zero" value={zero}/>
      <input id="{in}-double" value={whole}/>
      <input id="{in}-true" value={yes}/>
      <input id="{in}-free" type="range"/>
      <input id="{in}-hidden" type="hidden" value={text}/>
      <input id="{in}-file" type="file"/>
      <input id="{in}-on" type="checkbox" value={text} checked={yes} onChange={(e) { yes = e.target.checked; }}/>
      <input id="{in}-off" type="checkbox" value={none} checked={no}/>
      <input id="{in}-left" type="checkbox" checked={yes}/>
      <input id="{in}-alone" type="radio" value={none} checked={yes}/>
      <input id="{in}-a" type="radio" name="{in}" value="a" checked={pick == 'a'}/>
      <input id="{in}-b" type="radio" name="{in}" value="b" checked={pick == 'b'}/>
      <input id="{in}-c" type="radio" name="{in}" value="c" checked={pick == 'c'}/>''';
      const page = r'''
LynNode Index() {
  var n = state(0);
  var open = state(true);
  var text = state('saved');
  var mail = state('saved@example.com');
  var num = state(5);
  var day = state('2026-01-02');
  var none = state<String?>(null);
  var no = state(false);
  var empty = state('');
  var whole = state(5.0);
  var zero = state(0);
  var yes = state(true);
  var pick = state('a');
  var rows = state([1, 2, 3]);
  return (<form>
    <p id="n">{n}</p>
    <div>{open ? <section>{n}{KEEP}<input id="both-keep" type="radio" name="both" checked={pick == 'b'}/></section> : null}</div>
    <div>{open ? <section><b>x</b><i>{n}</i>{n >= 0 ? <u>{COPY}<input id="both-copy" type="radio" name="both" checked={pick == 'a'}/></u> : null}</section> : null}</div>
    <div>{open ? <p id="mixed">{empty}{none}<b id="bold">b</b> {n} of {num}!{none}<input id="mixed-in" value={text}/></p> : null}</div>
    <ul>{rows.map((r) => <li key={r}><b>{n}</b>{r > 0 ? <u><input id={'row-$r'} type="radio" name="row" checked={r == zero + 1}/></u> : null}</li>)}</ul>
  </form>);
}
''';
      final source = page.replaceFirst('{KEEP}', fields.replaceAll('{in}', 'keep')).replaceFirst('{COPY}', fields.replaceAll('{in}', 'copy'));
      await withApp({'pages/index.lynd': source}, (app) async {
        final html = await pageOf(app, '/');
        expectContains(html, '<input id="keep-text" value="saved"');
        final file = File('${app.config.root}/page.html')..writeAsStringSync(html);
        final ran = Process.runSync('node', ['test/pages/typed.js', file.path, BrowserRuntime.resolveDistDir()!]);
        if (ran.exitCode != 0) throw TestFailure('${ran.stdout}${ran.stderr}');
      });
    });

    test("BrowserSession's small document has a browser's rules for inputs, textareas and text (lyn-php's cases)", () async {
      final ran = await BrowserSession().runScript(html: '<p id="p"></p><textarea id="t" value="no">\n\n&lt;b> &amp;lt;</textarea>', scriptBody: r'''
    const same = (a, b, why) => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error((why || '') + JSON.stringify([a, b])); };
    const area = document.querySelector('#t');
    same([area.value, area.childNodes.length], ['\n<b> &lt;', 1]);
    area.defaultValue = 'a';
    same([area.value, area.cloneNode(true).value], ['a', 'a']);
    area.value = 'x\r\ny';
    area.defaultValue = 'b';
    same([area.value, area.defaultValue, area.cloneNode(true).value], ['x\ny', 'b', 'x\ny']);
    const start = document.querySelector('#p').appendChild(document.createTextNode('abc'));
    const rest = start.splitText(1);
    same([start.nodeValue, rest.nodeValue, start.nextSibling === rest, rest.parentNode.textContent], ['a', 'bc', true, 'abc']);
    const input = (attributes, parent) => {
      const el = document.createElement('input');
      for (const [key, value] of Object.entries(attributes)) el.setAttribute(key, value);
      if (parent) parent.appendChild(el);
      return el;
    };
    const text = input({ value: 'a' });
    text.setAttribute('value', 'b');
    same([text.type, text.name, text.value, text.cloneNode(false).value], ['text', '', 'b', 'b']);
    const twin = text.cloneNode(false);
    twin.setAttribute('value', 'z');
    same(twin.value, 'z');
    text.value = 'x\r\ny';
    text.setAttribute('value', 'c');
    same([text.value, text.defaultValue, text.cloneNode(false).value], ['xy', 'c', 'xy'], 'once set, the attribute is only the default');
    text.defaultValue = 'd';
    same(text.getAttribute('value'), 'd');
    const box = input({ type: 'CheckBox', checked: '' });
    same([box.type, box.value, box.checked], ['checkbox', 'on', true]);
    const copy = box.cloneNode(false);
    copy.removeAttribute('checked');
    same(copy.checked, false, 'a copy of an untouched one is untouched');
    box.checked = false;
    same([box.checked, box.defaultChecked, box.cloneNode(false).checked], [false, true, false]);
    box.defaultChecked = false;
    same(box.hasAttribute('checked'), false);
    box.defaultChecked = true;
    same([box.hasAttribute('checked'), box.checked], [true, false]);
    box.value = 'v';
    same(box.getAttribute('value'), 'v');
    const hidden = input({ type: 'hidden', value: 'a' });
    hidden.value = 'b';
    same(hidden.defaultValue, 'b');
    const page = document.createElement('div');
    const [one, two] = [0, 1].map(() => page.appendChild(document.createElement('form')));
    const [a, b, c, other] = [[one, 'r'], [one, 'r'], [two, 'r'], [one, 's']].map(([form, group]) => input({ type: 'radio', name: group }, form));
    for (const el of [c, other, a, b]) el.checked = true;
    same([a, b, c, other].map((el) => el.checked), [false, true, true, true], 'one of a name in each form');
    return { done: true };
''');
      expect([ran.consoleErrors, ran.data], [<String>[], {'done': true}]);
    });

    test("a layout's title is for pages without one", () async {
      await withApp(files, (app) async {
        expectContains(await pageOf(app, '/counter'), '<title>Counter</title>');
        expectContains(await pageOf(app, '/'), '<title>Layout</title>');
      });
    });
  });
}
