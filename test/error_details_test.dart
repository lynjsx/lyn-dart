/// What an error tells: the right line of the .lynd file, to the developer at this computer only, and to nobody a password.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/cli.dart';
import 'package:lyn_dart/src/dev/mask.dart';
import 'package:lyn_dart/src/dev/redactor.dart';
import 'harness.dart';
import 'served.dart';

const _html = {'accept': 'text/html'};
const _elsewhere = {'X-Forwarded-For': '192.0.2.7'};

/// Nobody but the developer reads any of these.
const _details = ['no route to', 'StateError', 'Bad state', 'the-source-line', 'index.lynd', 'boom.lynd', 'broken.lynd', 'fail.lynd', '.dart', 'S3cr', '#0'];
const _password = 'S3cr/et@1';
const _fail = "throw StateError('no route to mysql://app:$_password@db.example/shop'); // the-source-line";

Directory _app(Map<String, String> files) {
  final dir = Directory(Directory.systemTemp.createTempSync('lyn_details_').resolveSymbolicLinksSync());
  files.forEach((path, code) => File('${dir.path}/$path')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(code));
  return dir;
}

LynRequest _from(String peer, String uri, [Map<String, String> headers = const {}]) => LynRequest(method: 'GET', rawUri: uri, headers: headers, remoteAddr: peer);

/// Calls of at() with the number of their own line, wherever a statement or an expression can stand.
const _places = '''
import '../../../app/at.dart';

final first = at(3, 'top');
class Shop {
  final name = 'x';
  String title() => at(6, name);
}

/// Helps.
String shout(String text) {
  final loud = text.toUpperCase();
  return at(12, loud);
}

LynNode Card({String title = '', LynNode children = LynNode.empty}) {
  final shown =
      at(17, title);
  return (
    <section class={at(19, 'card')}>
      <h2
        class={at(21, 'big')}
        title={
          at(23, 'long')
        }
      >
        {at(26, shown)}
      </h2>
      {children}
    </section>
  );
}

String tail() => at(33, 'tail');

LynNode Index({String fail = ''}) {
  wanted = int.tryParse(fail) ?? 0;
  first;
  var open = state(at(38, true));
  final items = [1, 2];
  if (items.length >
      at(41, 1)) {
    at(42, '');
  }
  return (
    <main>
      <h1>{Shop().title()} {shout('a')} {tail()}</h1>
      <Card title={at(47, 'one')}>
        <p>
          {at(49, 'inside')}
        </p>
        {items.map((i) {
          final twice = i * 2;
          at(53, '');
          return (
            <li>
              {at(56, twice)}
            </li>
          );
        }).toList()}
      </Card>
      <button onClick={() => open = !open}>{open ? at(61, 'yes') : 'no'}</button>
      {at(62, true)
          ? <b>
              {at(64, 'b')}
            </b>
          : at(66, null)}
      {at(67, 'last')}
    </main>
  );
}
''';

const _at = '''
int wanted = 0;
T at<T>(int line, T value) => wanted == line ? throw StateError('here') : value;
''';

void registerErrorDetailsTests() {
  group('Error details', () {
    test('an error names its line of the .lynd file, wherever it stands: also in markup of several lines, after it, and at the top', () async {
      final dir = _app({'ui/pages/index.lynd': _places, 'app/at.dart': _at});
      final real = Directory('${dir.path}/real cache')..createSync();
      Link('${dir.path}/linked').createSync(real.path); // (a cache that releases share, behind a link)
      File('${dir.path}/lyn.json').writeAsStringSync('{"cache": "linked"}');
      final project = LynProject(LynConfig.load(dir.path, dev: true));
      try {
        expect(project.compileAll().diagnostics, const []);
        final ok = await project.handle(_from('127.0.0.1', '/'));
        expect(ok.status, 200, ok.body);
        // Looking at the project meanwhile, as Studio's preview of a component does, forgets nothing of the running app
        expect(project.problemsWith('${dir.path}/ui/pages/other.lynd', 'LynNode Other() => <p>x</p>;'), const []);
        final lines = [for (final m in RegExp(r'at\((\d+),').allMatches(_places)) int.parse(m[1]!)];
        final counted = [for (final (i, l) in _places.split('\n').indexed) if (RegExp(r'\bat\(\d').hasMatch(l)) i + 1];
        expect(lines.toSet().toList(), counted, 'the sample says its own lines');
        for (final line in lines.where((l) => l != 3 && l != 66)) {
          final res = await project.handle(_from('127.0.0.1', '/?fail=$line'));
          expect(res.status, 500, 'line $line: ${res.body}');
          expectContains(res.body, 'ui/pages/index.lynd:$line</div>', 'line $line');
          expectContains(res.body, '<span class="hl">&gt;${'$line'.padLeft(4)} |', 'line $line');
        }
      } finally {
        project.dispose();
        dir.deleteSync(recursive: true);
      }
      // A variable of the file is made at its first use: in an app where that fails
      final top = _app({'ui/pages/index.lynd': "import '../../../app/at.dart';\n\nfinal first =\n    at(4, 'top');\n@deprecated\nfinal second = at(6, 'top');\nLynNode Home({String fail = ''}) {\n  wanted = int.parse(fail);\n  first;\n  second;\n  return <p>x</p>;\n}\n", 'app/at.dart': _at});
      final other = LynProject(LynConfig.load(top.path, dev: true));
      try {
        for (final line in [4, 6]) {
          expectContains((await other.handle(_from('127.0.0.1', '/?fail=$line'))).body, 'ui/pages/index.lynd:$line</div>');
        }
      } finally {
        other.dispose();
        top.deleteSync(recursive: true);
      }
    });

    test('lynd serve: message, class, place, code and stack are for this computer only, and the password for nobody', () async {
      final dir = _app({
        'ui/pages/index.lynd': "String save() {\n  $_fail\n}\nLynNode Home() {\n  var n = state('');\n  return <button onClick={() => n = save()}>{n}</button>;\n}\n",
        'ui/pages/boom.lynd': 'LynNode Boom() {\n  $_fail\n}\n',
        'ui/api/fail.lynd': "@Route('/api/fail')\nDict fail() {\n  $_fail\n}\n@Route('/api/gone')\nDict gone() => throw const RpcError('It is sold out', 409);\n",
        'lyn.json': '{}',
      });
      final app = await Served.start(dir, await freePort());
      try {
        await app.until('running at');
        Future<void> hidden(String path, Map<String, String> headers, String plain) async {
          final (status, body) = await app.get(path, {...headers, ..._elsewhere});
          expect(status, 500, body);
          expectContains(body, plain, path);
          for (final detail in _details) {
            expectNotContains(body, detail, path);
          }
        }

        for (final (path, line) in [('/boom', 'boom.lynd:2'), ('/api/fail', 'fail.lynd:3')]) {
          final (status, body) = await app.get(path, _html);
          expect(status, 500);
          for (final detail in ['StateError', 'no route to mysql://${Mask.hidden}@db.example/shop', 'the-source-line', line, '#0']) {
            expectContains(body, detail, path);
          }
          expectNotContains(body, 'S3cr', path);
          await hidden(path, _html, 'The details are in the terminal of the development server');
          final (_, json) = await app.get(path, {'accept': 'application/json'});
          expect([jsonDecode(json)['exception'], jsonDecode(json)['error'], '${jsonDecode(json)['file']}:${jsonDecode(json)['line']}'.endsWith(line)],
              ['StateError', 'Bad state: no route to mysql://${Mask.hidden}@db.example/shop', true]);
          await hidden(path, {'accept': 'application/json'}, '{"ok":false,"error":"Internal Server Error"}');
        }
        // A server function's answer, and an error that is made for the visitor: the same for everybody
        for (final headers in [const <String, String>{}, _elsewhere]) {
          final req = await app.client.postUrl(Uri.parse('http://127.0.0.1:${app.port}/_lyn/rpc'));
          for (final h in {'content-type': 'application/json', 'x-lyn-rpc': '1', ...headers}.entries) {
            req.headers.set(h.key, h.value);
          }
          req.write('{"fn":"save","args":[]}');
          final res = await req.close();
          final body = await utf8.decodeStream(res);
          expect(res.statusCode, 500);
          for (final detail in _details) {
            expectNotContains(body, detail);
          }
          expect((await app.get('/api/gone', headers)).$1, 409);
          expectContains((await app.get('/api/gone', headers)).$2, 'It is sold out');
        }
        // A change that doesn't compile: every page shows it, but its code is the developer's
        File('${dir.path}/ui/pages/broken.lynd').writeAsStringSync("final dsn = 'mysql://app:$_password@db.example/x';\nLynNode Broken() => (<main><p>no route to</main>);\n");
        await app.until('broken.lynd');
        final (status, body) = await app.get('/', _html);
        expect(status, 500);
        expectContains(body, 'broken.lynd:2');
        expectContains(body, 'final dsn = &#039;mysql://${Mask.hidden}@db.example/x');
        expectNotContains(body, 'S3cr');
        await hidden('/', _html, 'Something went wrong');
        final log = '${app.output}';
        expectContains(log, 'no route to mysql://${Mask.hidden}@db.example/shop');
        expectContains(log, 'ui/pages/boom.lynd:2');
        expectNotContains(log, 'S3cr');
      } finally {
        await app.stop();
        dir.deleteSync(recursive: true);
      }
    });

    test('an app that serves itself: who connected counts, and nobody can claim to be local', () async {
      final dir = _app({'lyn.json': '{}'});
      try {
        final app = LynApp(LynConfig.load(dir.path, dev: true))..registerPage('/boom', 'Boom', (p, r) => throw StateError('secret plan'));
        Future<String> body(String peer, [Map<String, String> headers = const {}]) async => (await app.handle(_from(peer, '/boom', headers))).body;
        for (final peer in ['127.0.0.1', '::1', '::ffff:127.0.0.1']) {
          expectContains(await body(peer), 'secret plan', peer);
        }
        for (final peer in ['192.0.2.7', '', '10.0.0.4', '2001:db8::1']) {
          final plain = await body(peer, {'x-forwarded-for': '127.0.0.1'});
          expectNotContains(plain, 'secret plan', peer);
          expectContains(plain, '<title>Lyn error</title>', peer);
        }
        Env.set('APP_ENV', 'production');
        expectNotContains(await body('127.0.0.1'), 'secret plan');
        expectContains(DevErrorPage.render(StateError('x'), StackTrace.empty, dev: true).body, 'Something went wrong', 'who asks is not known');
      } finally {
        Env.reset();
        dir.deleteSync(recursive: true);
      }
    });

    test('a source file that is no UTF-8, or shorter by now, is no second error', () {
      final dir = _app({});
      try {
        final file = File('${dir.path}/x.lynd')..writeAsBytesSync([0xE9, 10, 0x61]);
        final local = _from('127.0.0.1', '/');
        expectContains(DevErrorPage.render(CompileError('wrong', file.path, 1), StackTrace.empty, dev: true, request: local).body, '\uFFFD');
        file.writeAsStringSync('');
        expectContains(DevErrorPage.render(CompileError('wrong', file.path, 9), StackTrace.empty, dev: true, request: local).body, 'wrong');
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('an address inside an address keeps its secret to itself, however often it is encoded', () {
      const o = Mask.hidden;
      bool secret(String name) => Redactor.isSecret(name);
      expect(Mask.addresses('/a?page=1#token=x', secret), '/a?page=1#token=x', 'only a query');
      expect(Mask.addresses('/a?api_key=1&x=1&reset%5Ftoken=2', secret), '/a?api_key=$o&x=1&reset%5Ftoken=$o');
      expect(Mask.addresses('/a?token=&b', secret), '/a?token=&b');
      for (final next in ['/x?token=abc123', '%2Fx%3Ftoken%3Dabc123', '%252Fx%253Fa%253D1%2526token%253Dabc123', '/x?a=1%26token=abc123', '%25252525252Fx']) {
        expect(Mask.addresses('/login?next=$next&b=2', secret), '/login?next=$o&b=2', next);
        expect(Redactor().url('/login?next=$next&b=2'), '/login?next=$o&b=2', next);
        expect(Redactor().text('next=$next&b=2'), 'next=$o&b=2', next);
      }
      for (final next in ['/x?page=2', '%2Fx%3Fpage%3D2', '100%25', 'a%', '%2Ftoken%3Dabc', '/x?token=', '%FF%3F']) {
        expect(Mask.addresses('/login?next=$next&b=2', secret), '/login?next=$next&b=2', next);
        expect(Redactor().url('/login?next=$next&b=2'), '/login?next=$next&b=2', next);
      }
      expect(Mask.message('GET https://api.example/v1?api_key=abc123&page=2 failed'), 'GET https://api.example/v1?api_key=$o&page=2 failed');
      // A field that was read, and the places that repeat what was in it
      final hide = Redactor()..collect({'next': '/reset?a=1&token=abc123'});
      expect(hide.value({'next': '/reset?a=1&token=abc123', 'plain': 'a=b', 'twice': '%2Fx%3Ftoken%3Dother9'}), {'next': '/reset?a=1&token=$o', 'plain': 'a=b', 'twice': o});
      expect(hide.text('saved abc123'), 'saved $o');
    });

    test('the fields of a long page are looked through in no time', () {
      final row = '<tr><td><input type="checkbox" name="row" value="1"></td></tr>';
      final watch = Stopwatch()..start();
      expect(Redactor().text(row * 1000).length, row.length * 1000);
      Redactor().text('name="' * 11000);
      Redactor().text('content-disposition: name="' * 2500);
      Redactor().text('content-disposition: name="a"\n' * 2200);
      Redactor().url('/${'a' * 60000}');
      expectTrue(watch.elapsedMilliseconds < 1500, '${watch.elapsed}');
      const o = Redactor.mask;
      for (final (html, shown) in [
        ('<input name="token" value="abc">', '<input name="token" value="$o">'), ('<input value="abc" type="hidden" name="_token">', '<input value="$o" type="hidden" name="_token">'), //
        ('<meta name="csrf-token" content="abc"><p name="x" content="abc">', '<meta name="csrf-token" content="$o"><p name="x" content="abc">'), ('<input name="password"><b value="1">', '<input name="password"><b value="1">'), //
        ('<input name="password" value="cut o', '<input name="password" value="$o'),
      ]) {
        expect(Redactor().text(html), shown);
      }
    });
  });

  group('Annotations', () {
    List<String> check(Map<String, String> files) {
      final dir = _app({'lyn.json': '{}', ...files});
      try {
        return [for (final d in LynProject(LynConfig.load(dir.path)).compileAll(writeToCache: false).diagnostics) '${'${d['file']}'.split('/').last}:${d['line']}: ${d['message']}'];
      } finally {
        Permissions.reset();
        dir.deleteSync(recursive: true);
      }
    }

    test('a name that does not exist is an error with its line, and so is one of Lyn\'s where it does nothing', () {
      for (final (code, error) in [
        ('\n@Atuh()\nString secret() => "x";', "2: There is no annotation @Atuh. Did you mean @Auth?"),
        ('@RateLimits(max: 1)\nString secret() => "x";', '1: There is no annotation @RateLimits. Did you mean @RateLimit?'),
        ("@Get('/x')\nDict x() => dict('a', 1);", "1: There is no annotation @Get. Did you mean @Route('/path', methods: ['GET'])?"),
        ('@Wrong.sort()\nLynNode Home() => <p>a</p>;', '1: There is no annotation @Wrong.sort'),
        ("import 'dart:math' as math;\n@Atuh()\nString secret() => 'x';", '2: There is no annotation @Atuh. Did you mean @Auth?'),
        ('@Auth()\nclass Shop {}', '1: @Auth is for functions and components. Here it stands above class Shop, where it does nothing'),
        ("@Permission('a.b')\nfinal x = 1;", '1: @Permission is for functions and components. Here it stands above a variable, where it does nothing'),
        ('@Auth()\ntypedef X = int;', '1: @Auth is for functions and components. Here it stands above a typedef, where it does nothing'),
        ("@Auth()\nimport 'dart:io';", '1: @Auth is for functions and components. Here it stands above an import, where it does nothing'),
        ('final x = 1;\nLynNode Bad( {\n', '2: The ( after Bad is never closed'),
        ('final x = 1;\n@Auth()\n', '2: @Auth is for functions and components. Here it stands above the end of the file, where it does nothing'),
        ('final x = 1;\n@deprecated\n', '2: @deprecated stands above the end of the file, and belongs to nothing'),
        ("@Admin()\nLynNode Home() => <p>a</p>;", '1: @Admin is for functions. <Home /> is a component, where it does nothing'),
        ("@Service('x')\nLynNode Home() => <p>a</p>;", '1: @Service is for functions. <Home /> is a component, where it does nothing'),
        ("@AdminField('x')\nString go(String x) => x;", "1: @AdminField describes a parameter of a function with @Admin, which go() doesn't have"),
      ]) {
        expect(check({'ui/pages/index.lynd': code}), ['index.lynd:$error'], code);
      }
    });

    test('Dart\'s own and the app\'s keep working, wherever they are declared', () async {
      final dir = _app({
        'lyn.json': '{}',
        'app/marks.dart': 'class Audited { final String why; const Audited(this.why); }\nconst quick = 1;\n',
        'ui/marks.lynd': "class Slow {\n  const Slow([int? ms]);\n}\nconst audited = Slow();\n",
        'ui/pages/index.lynd': "import '../../../app/marks.dart' as m;\nimport '../../../app/marks.dart';\n\n@Slow(3)\n@m.Audited('why')\n@quick\n@audited\n@deprecated\n@pragma('vm:never-inline')\nString hello() => 'hello';\n"
            "@Audited('page')\n@Auth()\nLynNode Home() => <p>{hello()}</p>;\n\n@audited\nclass Shop {}\n@deprecated // (soon)\nfinal old = 1;\n",
      });
      final project = LynProject(LynConfig.load(dir.path, dev: true));
      try {
        final report = project.compileAll();
        expect(report.diagnostics, const []);
        final code = project.compiledFiles.values.firstWhere((c) => c.file.endsWith('index.lynd')).dartCode;
        for (final kept in ['@Slow(3)', "@m.Audited('why')", '@quick', "@pragma('vm:never-inline')", "@Audited('page')", '@audited\nclass Shop', '@deprecated // (soon)\nfinal old']) {
          expectContains(code, kept);
        }
        expect((await project.handle(_from('127.0.0.1', '/'))).status, 401, '@Auth among them still guards');
        expect([for (final (_, a) in project.importedAnnotations) a.name], ['m.Audited', 'quick', 'Audited']);

        final out = StringBuffer(), err = StringBuffer();
        expect(await LynCli.run(['check', dir.path], out: out, err: err), 0, '$err');
        // One that the imported file could have, and hasn't: the check asks Dart, and so does the start
        final page = File('${dir.path}/ui/pages/index.lynd');
        page.writeAsStringSync(page.readAsStringSync().replaceFirst('@Auth()', '@Atuh()'));
        err.clear();
        expect(await LynCli.run(['check', dir.path], out: out, err: err), 1);
        expectContains('$err', 'ui/pages/index.lynd:12:1: @Atuh()');
        project.compileAll();
        final failed = await expectThrowsAsync<DartErrors>(project.startWorker);
        expectContains('$failed', 'ui/pages/index.lynd:12:1:');
      } finally {
        project.dispose();
        Permissions.reset();
        dir.deleteSync(recursive: true);
      }
    });
  });
}
