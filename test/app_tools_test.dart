/// What `lynd` makes and starts: CRUD pages, the folder for a server, and the services of a split app.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/crud.dart';
import 'fake_servers.dart';
import 'harness.dart';

const _bootstrap = r"""
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) {
  Db.connect('sqlite:${app.config.root}/data.sqlite');
  LynSchedule.call('tidy', '* * * * *', () => print('tidied'));
}
""";

const _pay = r"""
import 'dart:io' show pid;
@Service('billing')
Dict charge(int invoice) => {'invoice': invoice, 'by': Mesh.selfName() ?? 'the app itself', 'pid': pid};
LynNode Index() {
  var result = state(null);
  return (<main><button onClick={() { result = charge(5); }}>Charge</button><p>{str(get(result, 'by'))}</p></main>);
}
""";

Directory _app(Map<String, String> files, [Map<String, Object?> config = const {}]) {
  final dir = Directory(Directory.systemTemp.createTempSync('lyn_tools_').resolveSymbolicLinksSync());
  final all = {'lyn.json': jsonEncode({'title': 'Tools', 'bootstrap': 'bootstrap.dart', ...config}), 'bootstrap.dart': _bootstrap, ...files};
  all.forEach((name, text) {
    File('${dir.path}/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  });
  return dir;
}

Future<(int, String)> _lynd(List<String> args) async {
  final r = await Process.run('bin/lynd', args);
  return (r.exitCode, '${r.stdout}${r.stderr}');
}

/// A program, what it has printed, and the port it says it listens on.
class _Running {
  final Process process;
  final StringBuffer printed = StringBuffer();
  final Completer<int> _port = Completer();
  _Running(this.process) {
    for (final s in [process.stdout, process.stderr]) {
      s.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        printed.writeln(line);
        final m = RegExp(r'^(?:Lyn Dart dev server running at|Listening on) http://[\d.]+:(\d+)$').firstMatch(line);
        if (m != null && !_port.isCompleted) _port.complete(int.parse(m[1]!));
      });
    }
    process.exitCode.then((code) {
      if (!_port.isCompleted) _port.completeError(TestFailure('ended with $code: $printed'));
    });
  }
  Future<int> get port => _port.future.timeout(const Duration(minutes: 2), onTimeout: () => throw TestFailure('not ready: $printed'));
}

Future<(int, dynamic)> _rpc(int port, String fn, List<Object?> args, [Map<String, String> headers = const {}]) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port/_lyn/rpc'));
    for (final h in {'content-type': 'application/json', 'x-lyn-rpc': '1', ...headers}.entries) {
      req.headers.set(h.key, h.value);
    }
    req.write(jsonEncode({'fn': fn, 'args': args}));
    final res = await req.close();
    return (res.statusCode, jsonDecode(await utf8.decodeStream(res)));
  } finally {
    client.close(force: true);
  }
}

void registerAppToolsTests() {
  group('App tools', () {
    test('make:crud writes a page that keeps its rows, and the table', () async {
      final dir = _app({});
      try {
        final (made, said) = await _lynd(['make:crud', 'Product', 'title', 'price:float', 'note:text?', 'active:bool', '--public', '--dir', dir.path]);
        expect(made, 0, said);
        expectContains(said, 'Everyone can open it and change the rows');
        expectContains((await _lynd(['make:crud', 'Product', '--dir', dir.path])).$2, 'exists already');
        expect((await _lynd(['make:crud', 'Order', 'at:date', 'n:int?', '--auth', '--dir', dir.path])).$1, 0);
        for (final bad in [['a b'], ['../x'], ['X', 'id'], ['X', 'a:money'], ['X', 'ok:bool?'], ['X', 'a', 'a:int'], ['X', "a');--"]]) {
          expect((await _lynd(['make:crud', ...bad, '--dir', dir.path])).$1, 1, '$bad');
        }
        expectContains((await _lynd(['migrate', '--dir', dir.path])).$2, '_create_products');
        final project = LynProject(LynConfig.load(dir.path));
        expect(project.compileAll().diagnostics, const []);
        Future<(int, dynamic)> rpc(String fn, List<Object?> args) async {
          final res = await project.handleInWorker(LynRequest(
            method: 'POST', rawUri: '/_lyn/rpc', rawBody: utf8.encode(jsonEncode({'fn': fn, 'args': args})), //
            headers: const {'host': 'localhost', 'content-type': 'application/json', 'x-lyn-rpc': '1'},
          ));
          return (res.status, jsonDecode(res.body));
        }

        expect((await rpc('saveProduct', [0, {'title': 'Tea', 'price': '2.5', 'note': '', 'active': true, 'id': 9, 'created_at': 'x'}, true])).$2['result'], 1);
        expect((await rpc('saveProduct', [1, {'title': 'Coffee', 'price': 3, 'active': false}, false])).$1, 200);
        expect((await rpc('saveProduct', [5, {'title': 'Gone', 'price': 3, 'active': false}, false])).$1, 404);
        final (refused, why) = await rpc('saveProduct', [0, {'title': '', 'price': 'much', 'active': true}, true]);
        expect(refused, 422);
        expect((why['data']['errors'] as Map).keys.toList(), ['title', 'price']);
        final list = (await rpc('listProduct', ['off', 1])).$2['result'] as Map;
        expect([list['total'], list['data'][0]['title'], list['data'][0]['price']], [1, 'Coffee', 3.0]);
        expect((await rpc('listProduct', ['tea', 1])).$2['result']['total'], 0);
        expect((await rpc('deleteProduct', [1])).$1, 200);
        expect((await rpc('listProduct', ['', 1])).$2['result']['total'], 0);
        expect((await rpc('listOrder', ['', 1])).$1, 401);
        expect((await rpc('deleteOrder', [1])).$1, 401);
        project.dispose();
      } finally {
        Permissions.reset();
        dir.deleteSync(recursive: true);
      }
    });

    test('a page for a table keeps every whole number, and says only what the database did', () async {
      const low = 9007199254740992, high = low + 1; // (a browser takes both for the first)
      final dir = _app({});
      try {
        final db = Db.connect('sqlite:${dir.path}/data.sqlite');
        db.execute('CREATE TABLE "order" (id INTEGER PRIMARY KEY, name TEXT NOT NULL, stamp BIGINT, n INTEGER, sum NUMERIC, note TEXT NOT NULL DEFAULT \'x\')');
        for (final (id, name) in [(low, 'low'), (high, 'high'), (3, 'small')]) {
          db.execute('INSERT INTO "order" VALUES (?, ?, ?, 7, ?, \'a\')', [id, name, id == 3 ? -9223372036854775807 - 1 : high, high]);
        }
        db.execute('CREATE TRIGGER ghosts BEFORE INSERT ON "order" WHEN NEW.name = \'ghost\' BEGIN SELECT RAISE(IGNORE); END');
        db.execute('CREATE TRIGGER stays BEFORE UPDATE ON "order" WHEN NEW.name = \'ghost\' BEGIN SELECT RAISE(IGNORE); END');
        db.execute('CREATE TRIGGER kept BEFORE DELETE ON "order" WHEN OLD.name = \'kept\' BEGIN SELECT RAISE(IGNORE); END');
        Crud.of('order', const [], auth: false).write(LynConfig.load(dir.path));
        final project = LynProject(LynConfig.load(dir.path));
        expect(project.compileAll().diagnostics, const []);
        Future<LynResponse> send(String method, String path, [Object? body]) => project.handleInWorker(LynRequest(
              method: method, rawUri: path, rawBody: body == null ? null : utf8.encode(jsonEncode(body)), //
              headers: const {'host': 'localhost', 'content-type': 'application/json', 'x-lyn-rpc': '1'},
            ));
        Future<(int, dynamic)> rpc(String fn, List<Object?> args) async {
          final res = await send('POST', '/_lyn/rpc', {'fn': fn, 'args': args});
          final body = jsonDecode(res.body);
          return (res.status, body['ok'] == true ? body['result'] : body['error']);
        }

        Future<List> rows() async => (await rpc('listOrder', ['', 1])).$2['data'];
        final shown = {'id': '$high', 'name': 'high', 'stamp': '$high', 'n': 7, 'sum': '$high', 'note': 'a'};
        expect((await rows()).first, shown);
        expect([for (final r in await rows()) r['id']], ['$high', '$low', 3], 'a small id stays a number');
        expect((await rows()).last['stamp'], '-9223372036854775808');
        final page = await send('GET', '/order');
        expect(page.status, 200);
        expectContains(page.body, '"id":"$high"');
        expectNotContains(page.body, RegExp('[:\\[]$high\\b').stringMatch(page.body) ?? 'a number that a browser rounds');

        // Saved as it was shown, it is as it was; and it is that row
        expect(await rpc('saveOrder', ['$high', shown, false]), (200, '$high'));
        expect((await rows()).first, shown);
        expect(await rpc('saveOrder', ['$high', {...shown, 'name': 'changed'}, false]), (200, '$high'));
        expect([for (final r in await rows()) r['name']], ['changed', 'low', 'small']);
        expect((await rpc('saveOrder', ['$high', {...shown, 'stamp': '9223372036854775808'}, false])).$1, 422, 'more than the database can hold');
        // By number or by text, it is the same row
        expect((await rpc('saveOrder', ['3', {...shown, 'name': 'three'}, false])).$1, 200);
        expect((await rpc('saveOrder', [3, {...shown, 'name': 'small'}, false])).$1, 200);
        expect(await rpc('deleteOrder', ['$high']), (200, null));
        expect([for (final r in await rows()) r['id']], ['$low', 3], 'the row next to it stays');

        // Said only when it happened
        expect(await rpc('deleteOrder', ['$high']), (404, 'This row is gone, or the database keeps it'));
        expect(await rpc('saveOrder', [0, {...shown, 'name': 'ghost'}, true]), (422, "The database didn't take this row"));
        expect(await rpc('saveOrder', [3, {...shown, 'name': 'ghost'}, false]), (422, "The database didn't take this change"));
        expect((await rpc('saveOrder', [3, {...shown, 'name': 'kept'}, false])).$1, 200);
        expect((await rpc('deleteOrder', [3])).$1, 404);
        expect([for (final r in await rows()) r['name']], ['low', 'kept']);
        expect((await rpc('saveOrder', [0, {...shown, 'note': ''}, true])).$1, 422, 'a column that is never empty');
        expect((await rpc('saveOrder', [0, shown, true])).$2, '${low + 1}', 'the id of a new row');
        // Written again while the app has the page
        Crud.of('order', const ['name'], auth: false, virtual: true).write(LynConfig.load(dir.path), overwrite: true);
        expect(project.compileAll().diagnostics, const []);
        await project.startWorker();
        expect((await rpc('listOrder', [''])).$2['data'].first, {'id': '$high', 'name': 'high'});
        project.dispose();
      } finally {
        Db.disconnectAll();
        Permissions.reset();
        dir.deleteSync(recursive: true);
      }
    });

    test('build --exe makes a folder that runs on its own', () async {
      final dir = _app({'ui/pages/index.lynd': _pay, 'public/a/b.txt': 'hello', '.env': 'APP_KEY=secret-of-this-computer'});
      final elsewhere = Directory.systemTemp.createTempSync('lyn_server_');
      _Running? server;
      try {
        final out = '${elsewhere.path}/app';
        Directory(out).createSync();
        File('$out/mine.txt').writeAsStringSync('mine');
        expectContains((await _lynd(['build', '--exe', '--out', out, dir.path])).$2, 'not of an earlier build');
        File('$out/mine.txt').deleteSync();
        final (built, said) = await _lynd(['build', '--exe', '--out', out, dir.path]);
        expect(built, 0, said);
        expectContains(said, 'APP_KEY');
        expect(File('$out/.env').existsSync(), false, 'secrets stay here');
        File('$out/.env').writeAsStringSync('APP_KEY=${'k' * 32}\nPORT=0\n');
        dir.renameSync('${dir.path}-away'); // (nothing may come from there)
        // From another folder, and without lynd's variables
        Future<Process> start([List<String> args = const []]) =>
            Process.start('$out/server', args, workingDirectory: '/', environment: {'PATH': '/usr/bin:/bin'}, includeParentEnvironment: false);
        server = _Running(await start());
        final port = await server.port;
        expect((await _rpc(port, 'charge', [5])).$2['result']['by'], 'the app itself');
        final client = HttpClient();
        Future<(int, String)> get(String path) async {
          final res = await (await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'))).close();
          return (res.statusCode, await utf8.decodeStream(res));
        }

        expect((await get('/a/b.txt')).$2, 'hello');
        expect((await get('/_lyn/assets/lyn.js')).$1, 200);
        expect((await get('/_lyn/studio')).$1, 404, 'in production mode without a setting');
        client.close(force: true);
        expectTrue(File('$out/data.sqlite').existsSync());
        final task = await Process.run('$out/server', ['schedule:list'], workingDirectory: '/');
        expectContains('${task.stdout}', 'tidy');

        // Again, over the program that runs: what is there stays
        Directory('${dir.path}-away').renameSync(dir.path);
        File('${dir.path}/public/a/b.txt').deleteSync();
        expect((await _lynd(['build', '--exe', '--out', out, dir.path])).$1, 0);
        expectTrue(File('$out/.env').existsSync() && File('$out/data.sqlite').existsSync());
        expect(File('$out/public/a/b.txt').existsSync(), false);

        File('${dir.path}/ui/pages/index.lynd').writeAsStringSync('int broken() => "text";\nLynNode Index() => (<p>x</p>);\n');
        final (failed, errors) = await _lynd(['build', '--exe', '--out', out, dir.path]);
        expect(failed, 1);
        expectContains(errors, 'ui/pages/index.lynd:1');
      } finally {
        server?.process.kill();
        await server?.process.exitCode;
        for (final d in [dir, Directory('${dir.path}-away'), elsewhere]) {
          if (d.existsSync()) d.deleteSync(recursive: true);
        }
      }
    });

    test('serve --split starts the services, shares the calls between them, and leaves none behind', () async {
      final dir = _app({'ui/pages/index.lynd': _pay, '.env': 'APP_KEY=${'k' * 32}\n'});
      _Running? web;
      try {
        expectContains((await _lynd(['serve', dir.path, '--split', '--service', 'billing'])).$2, 'Leave --service out');
        web = _Running(await Process.start('bin/lynd', ['serve', dir.path, '--split', '--replicas', '2', '--port', '0']));
        final port = await web.port;
        final answers = [for (var i = 0; i < 4; i++) (await _rpc(port, 'charge', [5])).$2['result'] as Map];
        expect([for (final a in answers) a['by']], List.filled(4, 'billing'));
        final pids = {for (final a in answers) a['pid'] as int};
        expect(pids.length, 2);
        final node = int.parse(RegExp(r'Service billing: http://127\.0\.0\.1:(\d+),').firstMatch('${web.printed}')![1]!);
        expect((await _rpc(node, 'charge', [5])).$1, 401, 'a node takes signed calls only');
        web.process.kill(ProcessSignal.sigkill);
        for (final pid in pids) {
          var there = true;
          for (var i = 0; i < 300 && there; i++) {
            there = Process.runSync('ps', ['-p', '$pid']).exitCode == 0;
            if (there) await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          expect(there, false, 'service $pid ends with the web app');
        }
      } finally {
        web?.process.kill();
        await web?.process.exitCode;
        dir.deleteSync(recursive: true);
      }
    });

    test('two server functions of one name are an error; helpers of one name are not', () async {
      final dir = _app({
        'ui/pages/index.lynd': "String hi() => help();\nString help() => 'a';\nLynNode Index() { var a = state(''); return (<p onClick={() { a = hi(); }}>{a}</p>); }",
        'ui/pages/other.lynd': "String hi() => help();\nString help() => 'b';\nLynNode Other() { var a = state(''); return (<p onClick={() { a = hi(); }}>{a}</p>); }",
      });
      try {
        final found = LynProject(LynConfig.load(dir.path)).compileAll(writeToCache: false).diagnostics;
        expect(found.length, 1);
        expectContains('${found.single['message']}', 'There is a server function hi() in ui/pages/index.lynd:1 too');
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('a function of another file that only live() calls answers the page that asks again', () {
      final dir = _app({
        'ui/data.lynd': "List<int> rows(int n) => [n];\nList<int> others() => [2];\nList<int> unused() => [3];",
        'ui/pages/index.lynd': "LynNode Index() { var a = live('rows', rows(1)); var b = live(others()); final c = unused(); return (<p>{a.length}{b.length}{c.length}</p>); }",
      });
      try {
        final project = LynProject(LynConfig.load(dir.path));
        expect(project.compileAll(writeToCache: false).diagnostics, []);
        expect([for (final (_, fn) in project.serverFunctions) fn.name]..sort(), ['others', 'rows']);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('the component graph: props, what renders what, layouts, contexts, and files that cannot be read', () {
      final dir = _app({
        'bootstrap.dart': "import 'package:lyn_dart/lyn_dart.dart';\nvoid bootstrap(LynApp app) {\n  Context.set('theme', 'dark');\n}\n",
        'ui/pages/layout.lynd': "LynNode Layout(LynNode children) {\n  return (<div class=\"shell\">{children}</div>);\n}\n",
        'ui/pages/index.lynd': '''
LynNode Index() {
  final user = Context.get('user');
  final items = ['a', 'b'];
  return (
    <main>
      <Card title="Hello" count={2}><p>Hi</p></Card>
      {items.map((i) => <Badge label={i} />).toList()}
      <Missing />
    </main>
  );
}
''',
        'ui/components/card.lynd': '''
LynNode Card(String title, {int count = 0, String? note, required LynNode children}) {
  return (<section><h2>{title} ({count})</h2>{children}</section>);
}

LynNode Badge(String label) {
  List<dynamic> cart = context('cart', []);
  return (<button onClick={() { cart = [...cart, label]; }}>{label}</button>);
}

LynNode CartCount() {
  List<dynamic> cart = context('cart', []);
  return (<span>{cart.length}</span>);
}
''',
        'ui/components/broken.lynd': 'LynNode Broken() => (<p>',
      });
      try {
        final graph = LynProject(LynConfig.load(dir.path)).graph();
        final byId = {for (final c in graph['components'] as List) c['id']: c};
        expect([for (final c in graph['components'] as List) c['id']], ['Card', 'Badge', 'CartCount', 'Index', 'Layout']);

        final card = byId['Card'];
        expect([card['file'], card['line'], card['kind'], card['route']], ['ui/components/card.lynd', 1, 'component', null]);
        expect(card['props'], [
          {'name': 'title', 'type': 'String', 'required': true, 'default': null},
          {'name': 'count', 'type': 'int', 'required': false, 'default': '0'},
          {'name': 'note', 'type': 'String?', 'required': false, 'default': null},
          {'name': 'children', 'type': 'LynNode', 'required': true, 'default': null},
        ]);

        final index = byId['Index'];
        expect([index['kind'], index['route'], index['layouts']], ['page', '/', ['Layout']]);
        expect(index['renders'], [
          {'component': 'Card', 'tag': 'Card', 'props': ['title', 'count', 'children'], 'line': 6},
          {'component': 'Badge', 'tag': 'Badge', 'props': ['label'], 'line': 7},
          {'component': null, 'tag': 'Missing', 'props': <String>[], 'line': 8},
        ]);
        expect(byId['Layout']['kind'], 'layout');
        expect(byId['Layout']['layouts'], <String>[]);

        expect(byId['Badge']['contexts'], [
          {'id': 'client:cart', 'key': 'cart', 'kind': 'client', 'access': 'write', 'variable': 'cart'},
        ]);
        expect(byId['CartCount']['contexts'].single['access'], 'read');
        expect(index['contexts'], [
          {'id': 'server:user', 'key': 'user', 'kind': 'server', 'access': 'read'},
        ]);
        expect(graph['contexts'], [
          {'id': 'client:cart', 'key': 'cart', 'kind': 'client', 'default': '[]', 'readers': ['Badge', 'CartCount'], 'writers': ['Badge']},
          {'id': 'server:theme', 'key': 'theme', 'kind': 'server', 'default': null, 'readers': <String>[], 'writers': ['bootstrap.dart']},
          {'id': 'server:user', 'key': 'user', 'kind': 'server', 'default': null, 'readers': ['Index'], 'writers': <String>[]},
        ]);

        final problem = (graph['problems'] as List).single;
        expect([problem['file'], problem['line'] is int], ['ui/components/broken.lynd', true]);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('a token is good once for all processes, and a lock ends with its process', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_once_');
      try {
        final until = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60;
        final (a, b) = (FileReplayStore('${dir.path}/r'), FileReplayStore('${dir.path}/r'));
        expect([a.claim('x', until), b.claim('x', until), b.claim('y', until), a.claim('y', until)], [true, false, true, false]);

        LynSchedule.reset();
        LynSchedule.setLockDirectory('${dir.path}/l');
        var ran = 0;
        LynSchedule.call('tidy', '* * * * *', () => ran++, withoutOverlapping: true);
        expect(await LynSchedule.runDue(), ['tidy']);
        // The file of a process that was killed
        expect(Directory('${dir.path}/l').listSync().length, 1);
        expect(await LynSchedule.runDue(), ['tidy']);
        expect(ran, 2);
      } finally {
        LynSchedule.setLockDirectory(null);
        LynSchedule.reset();
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('Mail', () {
    MailMessage message() => MailMessage()
      ..from('shop@example.com')
      ..to('ada@example.com')
      ..subject('Invoice')
      ..text('Here it is.\n.')
      ..attach('Überweisung "5".pdf', utf8.encode('%PDF'))
      ..attach('a.csv', utf8.encode('x,y'));

    test('attachments, by SMTP, over the HTTP services and through the queue', () async {
      final mime = message().toMime();
      expectContains(mime, 'Content-Type: multipart/mixed');
      expectContains(mime, "filename=\"_berweisung '5'.pdf\";\r\n filename*=UTF-8''%C3%9Cberweisung%20%225%22.pdf");
      expectContains(mime, base64.encode(utf8.encode('%PDF')));
      expectContains(mime, 'Content-Type: text/csv; charset=utf-8');
      expect(MailMessage.fromMap(jsonDecode(jsonEncode(message().toMap())) as Map<String, dynamic>).attachments.first.bytes, utf8.encode('%PDF'));
      for (final bad in ['a\r\nX: y', '../a', '']) {
        expectThrows<ArgumentError>(() => MailMessage().attach(bad, const []));
      }
      expectThrows<ArgumentError>(() => MailMessage().attach('a', const [], contentType: 'text/plain\r\nX: y'));

      final sent = <String, String>{};
      OutboundHttp.fake((method, url, headers, body) {
        sent[Uri.parse(url).host] = utf8.decode(body, allowMalformed: true);
        return OutboundResponse(status: 200, headers: const {}, bodyBytes: utf8.encode('{}'));
      });
      try {
        for (final driver in ['resend', 'postmark', 'mailgun']) {
          await HttpApiMailTransport(driver: driver, apiKey: 'k', domain: 'example.com').send(message());
        }
      } finally {
        OutboundHttp.fake(null);
      }
      expect((jsonDecode(sent['api.resend.com']!)['attachments'] as List).first['content'], base64.encode(utf8.encode('%PDF')));
      expect((jsonDecode(sent['api.postmarkapp.com']!)['Attachments'] as List).last['Name'], 'a.csv');
      expectContains(sent['api.mailgun.net']!, 'name="attachment"; filename="Überweisung %225%22.pdf"\r\nContent-Type: application/pdf\r\n\r\n%PDF\r\n');
    });

    test('SMTP: encrypted before the password, with a certificate that is checked, or nothing is sent', () async {
      final servers = await FakeServers.start();
      SmtpTransport to(String kind, {String host = 'localhost', String encryption = 'tls', bool trust = true}) => SmtpTransport(
            host: host, port: servers.port(kind), encryption: encryption, username: 'ada', password: 'pw', caFile: trust ? servers.ca : null, timeout: const Duration(seconds: 5));
      try {
        for (final (kind, encryption) in [('starttls', 'tls'), ('ssl', 'ssl')]) {
          await to(kind, encryption: encryption).send(message());
          final heard = (await servers.heard()).cast<String>();
          expect(heard.where((l) => l.startsWith('plain ')).toList(), kind == 'ssl' ? const [] : ['plain EHLO localhost', 'plain STARTTLS']);
          expectTrue(heard.any((l) => l.startsWith('tls AUTH PLAIN ')));
          expectTrue(heard.contains('tls RCPT TO:<ada@example.com>'));
          expectTrue(heard.contains('tls ${base64.encode(utf8.encode('%PDF'))}'));
        }
        // No encryption offered, text slipped in before it, a certificate nobody signed, one for another name
        for (final t in [to('bare'), to('early'), to('starttls', trust: false), to('starttls', host: '127.0.0.1'), to('ssl', encryption: 'ssl', trust: false)]) {
          await expectThrowsAsync<Object>(() => t.send(message()));
          expectFalse((await servers.heard()).any((l) => '$l'.contains('AUTH') || '$l'.contains('MAIL FROM')));
        }
      } finally {
        servers.stop();
      }
    });
  });

  test('the browser scripts of another Lyn in the current folder are not taken for ours', () async {
    final here = Directory.current;
    final other = Directory.systemTemp.createTempSync('lyn_other_');
    try {
      File('${other.path}/runtime/dist/lyn.js')
        ..createSync(recursive: true)
        ..writeAsStringSync('// of lyn-php');
      Directory.current = other;
      BrowserRuntime.setDistDir(null);
      final dist = BrowserRuntime.resolveDistDir();
      expectTrue(dist != null && File('$dist/dart.json').existsSync(), '$dist');
    } finally {
      Directory.current = here;
      BrowserRuntime.setDistDir(null);
      other.deleteSync(recursive: true);
    }
  });

  test('related rows that are deleted softly stay away, and AppTester reads live channels', () async {
    Db.connect('sqlite::memory:');
    Live.reset();
    try {
      Schema.create('authors', (t) => t.id());
      Schema.create('books', (t) {
        t.id();
        t.integer('author_id');
        t.softDeletes();
      });
      Db.table('authors').insert({'id': 1});
      Db.table('books').insert({'id': 1, 'author_id': 1});
      Db.table('books').insert({'id': 2, 'author_id': 1, 'deleted_at': '2026-01-01'});
      final author = Model.query(_Author.new).withRelations(['books']).first()!;
      expect([for (final b in author['books'] as List<Model>) b.id], [1]);

      Live.allow('orders');
      final t = AppTester(LynApp(const LynConfig(root: '/x', uiDir: '/x', cacheDir: '/x', publicDir: '/x', storageDir: '/x', migrationsDir: '/x')));
      final before = (await t.live(['orders'])).assertOk().jsonMap()['cursor'] as int;
      Live.publish('orders', {'n': 1});
      (await t.live(['orders'], since: before)).assertOk().assertJsonPath('events.0.payload.n', 1);
    } finally {
      Db.disconnectAll();
      Live.reset();
    }
  });
}

class _Book extends Model {
  @override
  String get table => 'books';
  @override
  bool get softDeletes => true;
}

class _Author extends Model {
  @override
  String get table => 'authors';
  @override
  Map<String, RelationDef> get relations => const {
        'books': RelationDef(kind: RelationKind.hasMany, factory: _Book.new, foreignKey: 'author_id', localKey: 'id'),
      };
}
