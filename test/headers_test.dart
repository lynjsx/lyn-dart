/// What goes out in headers, sign-ins without an id, and migrations that fail.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';
import 'served.dart';

void registerHeaderTests() {
  group('Headers', () {
    test('an address in any script goes out percent-encoded, in one line and to this site, however the redirect is made', () async {
      final dir = Directory(Directory.systemTemp.createTempSync('lyn_headers_').resolveSymbolicLinksSync());
      void write(String path, String text) => File('${dir.path}/$path')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
      write('lyn.json', '{}');
      write('ui/pages/index.lynd', "LynNode Home({String next = '/'}) {\n  Page.redirectLocal(next);\n  return <p>x</p>;\n}\n");
      write('ui/api/go.lynd', "@Route('/api/go')\nLynResponse go({String next = '/'}) => LynResponse.redirect(next);\n"
          "@Route('/api/own')\nLynResponse own({String next = '/'}) => LynResponse(status: 302, headers: {'location': next, 'X-Name': 'a \u00e9\t\u010d'}, "
          "cookies: [LynCookie(name: 'a', value: '\u010d', path: '/\u010d')], setCookies: const ['b=\u010d']);\n");
      final app = await Served.start(dir, await freePort());
      try {
        await app.until('running at');
        for (final (next, sent) in [
          ('/%C4%8D', '/%C4%8D'), ('/%C3%A9', '/%C3%A9'), ('/%ED%95%9C%20a', '/%ED%95%9C%20a'), ('/%C4%AF/other.example', '/%C4%AF/other.example'), //
          ('/%C4%8D%C4%8A', '/%C4%8D%C4%8A'), ('/%F0%9F%98%80?q=%25C4#%C4%8D', '/%F0%9F%98%80?q=%C4'), ('/a?b=c%26d%23e', '/a?b=c&d#e'),
        ]) {
          for (final path in ['/', '/api/go', '/api/own']) {
            final (status, answer) = await app.raw(['GET $path?next=$next HTTP/1.1', 'Host: 127.0.0.1:${app.port}']);
            final head = answer.split('\r\n\r\n').first.split('\r\n');
            expect([status, [for (final line in head) if (line.toLowerCase().startsWith('location:')) line.substring(10)]], [302, [sent]], '$path $next: $answer');
            expect(head.where((line) => !line.contains(': ')).length, 1, answer);
          }
        }
        final (_, own) = await app.raw(['GET /api/own HTTP/1.1', 'Host: 127.0.0.1:${app.port}']);
        expectContains(own.toLowerCase(), 'x-name: a %c3%a9\t%c4%8d\r\n');
        expectContains(own, 'b=%C4%8D\r\n');
        expectContains(own, 'a=%C4%8D; Path=/%C4%8D; HttpOnly');
        // Neither a line break nor another site gets that far
        for (final next in ['/a%0D%0AX-Evil:%201', '//other.example', '/%09/other.example']) {
          final (status, answer) = await app.raw(['GET /api/go?next=$next HTTP/1.1', 'Host: 127.0.0.1:${app.port}', 'X-Forwarded-For: 192.0.2.7']);
          expect(status, 500);
          expectNotContains(answer.toLowerCase(), 'location:');
        }
      } finally {
        await app.stop();
        dir.deleteSync(recursive: true);
      }
    });
  });

  test('OAuth: a profile without an id signs nobody in, whoever the provider is', () async {
    for (final provider in ['google', 'discord', 'microsoft', 'acme']) {
      for (final id in [null, '', '  ', [1], {'a': 1}, true, false, double.nan]) {
        final e = await expectThrowsAsync<StateError>(() => OAuth.normalizeUser(provider, {'id': id, 'email': 'a@x.yz', 'email_verified': true}), '$provider $id');
        expectContains(e.message, 'The profile that $provider sent has no id');
      }
      await expectThrowsAsync<StateError>(() => OAuth.normalizeUser(provider, {'name': 'Kim'}), provider);
      expect([(await OAuth.normalizeUser(provider, {'id': 0})).id, (await OAuth.normalizeUser(provider, {'id': 'k1'})).id], ['0', 'k1'], provider);
    }
    Outbound.fake((method, url, headers, body) => OutboundResponse(status: 200, headers: const {}, bodyBytes: utf8.encode('[]')));
    try {
      await expectThrowsAsync<StateError>(() => OAuth.normalizeUser('github', {'login': 'kim'}));
      expect((await OAuth.normalizeUser('github', {'login': 'kim', 'id': 9007199254740993})).id, '9007199254740993');
    } finally {
      Outbound.fake(null);
    }
  });

  test('a migration that fails is named, up and down, and the password in its reason is not shown', () async {
    final dir = Directory.systemTemp.createTempSync('lyn_migration_');
    try {
      Db.connect('sqlite::memory:');
      final app = LynApp(LynConfig.load(dir.path));
      Never fail() => throw StateError('no route to mysql://app:S3cr/et@1@db.example/x');
      app.migrations.addAll([Migration(name: '2026_01_first', up: () => Schema.create('a', (t) => t.id()), down: fail), Migration(name: '2026_02_second', up: fail, down: () {})]);
      Future<(int, String)> run(String command) async {
        final said = <String>[];
        return (await runAppTask(app, [command], out: said.add, err: said.add), said.join('\n'));
      }

      expect(await run('migrate'), (1, 'migrate failed: The migration 2026_02_second failed: Bad state: no route to mysql://••••••••@db.example/x'));
      expect((await run('migrate:status')).$2, 'applied  2026_01_first\npending  2026_02_second');
      expect(await run('migrate:rollback'), (1, 'migrate:rollback failed: The migration 2026_01_first failed: Bad state: no route to mysql://••••••••@db.example/x'));
      expect((await run('migrate:status')).$2, 'applied  2026_01_first\npending  2026_02_second');
    } finally {
      Db.disconnectAll();
      Db.useDefault(null);
      dir.deleteSync(recursive: true);
    }
  });

  test('in the browser: no <script> or <base> from data, one broken component alone, fields named like the DOM\'s own, half an emoji, focus', () async {
    final dir = Directory(Directory.systemTemp.createTempSync('lyn_browser_').resolveSymbolicLinksSync());
    try {
      void write(String path, String text) => File('${dir.path}/$path')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
      write('lyn.json', '{"navigation": "mpa"}'); // (so that no script waits for another file)
      write('ui/pages/index.lynd', r"""
String save(String text) => 'saved';
LynNode Count({String name = '', String more = ''}) {
  var n = state(0);
  return <section><div html={more} /><button id={name} onClick={() => n++}>{name} {n}</button></section>;
}
LynNode Broken() {
  var n = state(0);
  return <button onClick={() => n++}>{n}</button>;
}
LynNode Index() {
  var a = state('');
  var url = state('/file.pdf');
  var said = state('');
  var rows = state(['a', 'b', 'c']);
  return (
    <main>
      <Broken />
      <Count name="fine" />
      <Count name="named" more={'<form><input name="closest"><input name="parentElement"></form>'} />
      <button id="go" onClick={() { a = 'window.ran = true'; url = 'javascript:alert(1)'; rows = ['c', 'b', 'a']; }}>go</button>
      <button id="cut" onClick={() => said = save('\u{1F600}'.substring(0, 1) + '!')}>{said}</button>
      {a != '' ? <base href={a} /> : null}
      {a != '' ? <script>{a}</script> : null}
      {a != '' ? <p id="shown">{a}</p> : null}
      <object id="object" data={url}></object>
      <ul>{rows.map((r) => <li key={r}><input id={'row-' + r} /></li>).toList()}</ul>
    </main>
  );
}
""");
      final project = LynProject(LynConfig.load(dir.path));
      expect(project.compileAll().diagnostics, const []);
      final String page;
      try {
        page = (await project.handle(LynRequest(method: 'GET', rawUri: '/', headers: const {'host': 'localhost'}, remoteAddr: '127.0.0.1'))).body;
      } finally {
        project.dispose();
      }
      expectContains(page, 'data="/file.pdf"');
      const start = '__lyn.guard("Broken", () => {\n';
      expectContains(page, start);
      final inline = page
          .replaceFirst(start, "${start}throw new Error('kaput');")
          .replaceAllMapped(RegExp(r'<script src="[^"]*/(\w+)\.js\?[^"]*"[^>]*></script>'), (m) => '<script>${BrowserRuntime.escapeScriptBody(BrowserRuntime.assetJs(m[1]!))}</script>');
      write('page.html', inline);
      if (Directory('node_modules/jsdom').existsSync()) {
        final r = await Process.run('node', ['test/browser-fixes.mjs', '${dir.path}/page.html']);
        expect(r.exitCode, 0, '${r.stdout}${r.stderr}');
      } else {
        expect(Platform.environment['CI'], null, 'CI has jsdom');
        print('  (without jsdom: npm ci --ignore-scripts)');
      }
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  test('the address of an <object> is one that runs nothing', () {
    expect(Html.attribute('data', 'javascript:alert(1)'), ' data="about:blank"');
    expect(Html.attribute('data', 'data:text/html,<script>'), ' data="about:blank"');
    expect(Html.attribute('data', '/a.pdf'), ' data="/a.pdf"');
    expect(Html.attribute('data-x', 'javascript:x'), ' data-x="javascript:x"');
  });
}
