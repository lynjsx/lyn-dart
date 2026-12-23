/// Studio's UI Kit: the catalog, components from GitHub and their demos, the CRUD generator and bundles.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/crud.dart';
import 'package:lyn_dart/src/core/private_files.dart';
import 'package:lyn_dart/src/dev/remote_demo.dart';
import 'package:lyn_dart/src/ui/remote_registry.dart';
import 'harness.dart';
import 'studio_fixture.dart';

const _sha = '0123456789abcdef0123456789abcdef01234567';
const _sha2 = 'ffffffffffffffffffffffffffffffffffffffff';
const _card = 'LynNode Card(String title) => (<section>{title}</section>);\n';
const _demo = 'LynNode Demo() { var n = state(1); return (<main><Card title="größe 😀" /><button onClick={() { n = n + 1; }}>{n}</button></main>); }\n';

/// GitHub as far as Studio asks it: [files] by path at one commit, and [answers] for whole URLs.
class _GitHub {
  final Map<String, String> files;
  final Map<String, OutboundResponse> answers = {};
  final List<String> asked = [];
  String commit = _sha;
  int limited = 0;
  _GitHub(this.files);

  static OutboundResponse of(int status, String body) =>
      OutboundResponse(status: status, headers: const {}, bodyBytes: Uint8List.fromList(utf8.encode(body)));

  void answer() => Outbound.fake((method, url, headers, body) {
        asked.add(url);
        if (limited != 0) return of(limited, '{"message":"API rate limit exceeded"}');
        final given = answers[url];
        if (given != null) return given;
        if (url.contains('/commits/')) return url.endsWith('/main') || url.endsWith('/next') ? of(200, jsonEncode({'sha': commit})) : of(422, '{}');
        if (url.contains('/git/trees/')) {
          return of(200, jsonEncode({'tree': [{'path': 'components', 'type': 'tree'}, 7, {'path': 5, 'type': 'blob'}, for (final f in files.keys) {'path': f, 'type': 'blob'}]}));
        }
        final raw = RegExp(r'^https://raw\.githubusercontent\.com/[^/]+/[^/]+/([0-9a-f]+)/(.+)$').firstMatch(url);
        final text = raw == null ? null : files[Uri.decodeComponent(raw[2]!)];
        return text == null ? of(404, 'Not Found') : of(200, text);
      });
}

const _library = {
  'components/Card/component/Card.lynd': _card,
  'components/Card/demo/Demo.lynd': _demo,
  'components/Card/docs/README.md': '# Card <script>',
  'components/Card/faq/FAQ.md': 'Why?',
  'components/Card/preview/card.png': 'PNG',
  'components/forms-inputs/Money/component/Money.lyn-ui.json': '{"schema":"lyn-ui/v1","name":"Money","source":"LynNode Money() => (<b>1</b>);"}',
  'extras/Tail.lynd': 'LynNode Tail() => (<i>t</i>);',
  'README.md': '# Library',
};

void registerStudioUiTests() {
  group('Studio UI kit', () {
    test('the catalog, and adding from it', () async {
      await withStudio(files: {'ui/pages/index.lynd': 'LynNode Home() => (<p>hi</p>);'}, (app) async {
        Db.execute('CREATE TABLE "order-items" (id INTEGER)');
        final before = await app.get('ui/catalog');
        expect([before['componentsDir'], before['tables'], before['files']], ['ui/components', ['order-items'], ['ui/pages/index.lynd']]);
        expect(before['catalog'].every((c) => c['installed'] == false), true);
        expect((await app.post('ui/add', {'name': 'DataTable'}))['path'], 'ui/components/DataTable.lynd');
        expect((await app.get('ui/catalog'))['catalog'].firstWhere((c) => c['name'] == 'DataTable')['installed'], true);
        expectContains(await app.refused('ui/add', {'name': 'DataTable'}, 400), 'exists');
        app.write('ui/components/DataTable.lynd', 'mine');
        expect((await app.post('ui/add', {'name': 'DataTable', 'force': true}))['ok'], true);
        expectContains(app.read('ui/components/DataTable.lynd'), 'LynNode DataTable');
        for (final name in ['Nothing', '../DataTable', '/etc/passwd', 'DataTable\u0000', '😀']) {
          await app.post('ui/add', {'name': name}, 400);
        }
      });
      // The folder of lyn.json, and one that can't be written
      await withStudio(config: {'components': 'ui/parts'}, (app) async {
        expect((await app.post('ui/add', {'name': 'Pagination'}))['path'], 'ui/parts/Pagination.lynd');
        if (Platform.isWindows || Platform.environment['USER'] == 'root') return;
        Process.runSync('chmod', ['-R', 'a-w', app.dir]);
        expectContains(await app.refused('ui/add', {'name': 'VirtualList'}, 500), 'ui/parts');
        expect((await app.get('overview'))['componentsCount'], 1, 'a folder that is read-only can still be looked at');
      });
    });

    test('two installs at once: one writes, the other is told', () async {
      await withStudio((app) async {
        final both = await Future.wait([
          for (var i = 0; i < 2; i++)
            app.tester.request('POST', '/_lyn/studio/api/ui/add', headers: studioCall, body: utf8.encode('{"name":"DataTable"}')).then((r) => r.status),
        ]);
        expect(both..sort(), [200, 400]);
      });
    });

    test('bundles: exported with what they need, and installed only when they compile', () async {
      const page = 'LynNode Fancy() => (<Card title={shout("a")} />);\n';
      await withStudio(files: {
        'ui/components/Card.lynd': _card, 'ui/components/Fancy.lynd': page, 'ui/lib/text.lynd': 'String shout(String s) => upper(s);', //
        'ui/pages/index.lynd': 'LynNode Home() => (<Fancy />);', 'secret.lynd': 'x', '.env': 'A=1',
      }, (app) async {
        final made = (await app.post('ui/export', {'file': 'ui/components/Fancy.lynd', 'name': 'Fancy2', 'version': '2.0.0', 'author': 'Ada </script>', 'description': ' '}))['bundle'];
        expect([made['name'], made['version'], made['author'], made['requires'], made['source'], made['description']],
            ['Fancy2', '2.0.0', 'Ada </script>', ['Card', 'shout'], page, 'Shareable Lyn UI component (Fancy2)']);
        for (final (file, status) in [
          ('../x.lynd', 400), ('ui/../secret.lynd', 400), ('a\u0000.lynd', 400), ('secret.lynd', 404), ('.env', 404), ('ui/none.lynd', 404), (app.path('.env'), 404), //
        ]) {
          await app.post('ui/export', {'file': file}, status);
        }
        // A link leads nowhere outside, and an installation doesn't write through one
        final outside = File('${Directory.systemTemp.path}/lyn-outside-$pid.lynd')..writeAsStringSync('LynNode Outside() => (<p>secret</p>);');
        try {
          Link(app.path('ui/components/Outside.lynd')).createSync(outside.path);
          await app.post('ui/export', {'file': 'ui/components/Outside.lynd'}, 404);
          for (final force in [false, true]) {
            await app.tester.request('POST', '/_lyn/studio/api/ui/install', headers: studioCall, body: utf8.encode(jsonEncode({
              'bundle': jsonEncode({'schema': 'lyn-ui/v1', 'name': 'Outside', 'source': 'LynNode Outside() => (<p>new</p>);'}), 'force': force, //
            })));
            expectContains(outside.readAsStringSync(), 'secret');
          }
        } finally {
          outside.deleteSync();
          final link = app.path('ui/components/Outside.lynd');
          FileSystemEntity.isLinkSync(link) ? Link(link).deleteSync() : File(link).deleteSync();
        }
        final bundle = {...made as Map<String, dynamic>};
        expectContains(await app.refused('ui/install', {'bundle': jsonEncode(bundle)}, 400), 'Fancy');
        bundle['source'] = 'LynNode Fancy2() => (<Card title="b" />);\r\n';
        expect((await app.post('ui/install', {'bundle': jsonEncode(bundle)}))['path'], 'ui/components/Fancy2.lynd');
        await app.post('ui/install', {'bundle': jsonEncode(bundle)}, 400);
        expect((await app.post('ui/install', {'bundle': jsonEncode(bundle), 'force': true}))['ok'], true);
        for (final wrong in ['x', '[]', '{}', '{"schema":"other/v1","name":"A","source":"b"}', '{"schema":"lyn-ui/v1","name":7,"source":"b"}', '{"schema":"lyn-ui/v1","name":"A","source":" "}',
          jsonEncode({'schema': 'lyn-ui/v1', 'name': '../../A', 'source': 'LynNode A() => (<p>a</p>);'}),
          jsonEncode({'schema': 'lyn-ui/v1', 'name': 'A', 'source': 'LynNode A() => (<p>'}),
          jsonEncode({'schema': 'lyn-ui/v1', 'name': 'A', 'source': 'x' * 200001}),
        ]) {
          await app.post('ui/install', {'bundle': wrong}, 400);
        }
        expectContains(await app.refused('ui/install', {'bundle': jsonEncode({'schema': 'lyn-ui/v1', 'name': 'B', 'source': 'LynNode B() => (<Gone />);', 'requires': ['Gone']})}, 400), 'needs Gone');
        expect(Directory(app.path('ui/components')).listSync().length, 3);
        expect((await app.get('diagnostics'))['problems'], const []);
      });
    });

    test('a CRUD page for a table that is there, as it is', () async {
      await withStudio(config: {'pages': 'ui/screens', 'migrations': 'db/changes'}, (app) async {
        Db.execute('CREATE TABLE "Person" (id TEXT PRIMARY KEY, name TEXT NOT NULL, age INTEGER, fee REAL, active BOOLEAN NOT NULL, note TEXT DEFAULT \'x\', born DATE, api_token TEXT, "two words" TEXT, photo BLOB)');
        final made = await app.post('ui/crud', {'model': 'person'});
        expect([made['path'], made['component'], made['table'], made['route'], made['mode']], ['ui/screens/Person.lynd', 'PersonCrud', 'Person', '/person', 'Paginated DataTable']);
        final source = app.read('ui/screens/Person.lynd');
        for (final part in ['api_token', 'photo', 'two words', 'created_at']) {
          expectNotContains(source, part);
        }
        expectContains(source, 'String savePerson(String id, Dict row, bool isNew)');
        expect(Directory(app.path('db/changes')).existsSync(), false, 'no migration for a table that is there');
        expect((await app.get('diagnostics'))['problems'], const []);
        expectContains(await app.refused('ui/crud', {'model': 'person'}, 400), 'exists already');
        // Its own columns, and only those
        final some = await app.post('ui/crud', {'model': 'Person', 'fields': 'name, age:int', 'virtual': true, 'auth': true, 'force': true});
        expect(some['mode'], 'VirtualList');
        expectContains(app.read('ui/screens/Person.lynd'), '@Auth()');
        expectContains(await app.refused('ui/crud', {'model': 'Person', 'fields': 'wages:int', 'force': true}, 400), 'has no column "wages"');
        Db.execute('CREATE TABLE keyless (a TEXT)');
        expectContains(await app.refused('ui/crud', {'model': 'keyless'}, 400), 'no column "id"');
        Db.execute('CREATE TABLE only_id (id INTEGER PRIMARY KEY)');
        expectContains(await app.refused('ui/crud', {'model': 'only_id'}, 400), 'no column to show');
        Db.execute('CREATE TABLE "order-items" (id INTEGER PRIMARY KEY, a TEXT)');
        for (final model in ['order-items', '../x', "a'b", 'a b', '1st', '😀', '</script>', 'x\u0000', 'a' * 200, '_']) {
          await app.post('ui/crud', {'model': model}, 400);
        }
        expect(Directory(app.path('ui/screens')).listSync().length, 1);
      });
    });

    test('a CRUD page for a new model has its migration, and then works', () async {
      await withStudio((app) async {
        final made = await app.post('ui/crud', {'model': 'product', 'fields': 'title, price:float note:text?'});
        expect([made['path'], made['table'], made['route']], ['ui/pages/products.lynd', 'products', '/products']);
        expectContains(made['mode'], 'database/migrations/');
        expect(Directory(app.path('database/migrations')).listSync().length, 1);
        await app.post('ui/crud', {'model': 'product', 'fields': 'title', 'force': true});
        expect(Directory(app.path('database/migrations')).listSync().length, 1, 'its migration is there already');
        expect((await app.get('diagnostics'))['problems'], const []);
        // Where the page would not compile, or another has its URL, nothing is written
        app.write('ui/pages/gadgets/index.lynd', 'LynNode Gadgets() => (<p>g</p>);');
        await app.post('ui/crud', {'model': 'gadget'}, 400);
        expect(File(app.path('ui/pages/gadgets.lynd')).existsSync(), false);
      });
      await withStudio(database: false, (app) async {
        expect((await app.post('ui/crud', {'model': 'Thing'}))['table'], 'things', 'without a database there is no table to look at');
      });
      expect(expectThrows<ArgumentError>(() => Crud('A', [for (var i = 0; i < 201; i++) 'f$i'])).message, 'A page takes at most 200 fields');
    });
  });

  group('Studio online explorer', () {
    test('a library without a registry is listed from its files, and kept for a while', () async {
      final github = _GitHub(_library)..answer();
      await withStudio((app) async {
        github.answer();
        final answer = await app.get('ui/remote');
        expect([answer['repo'], answer['branch'], answer['commit'], answer['source'], answer['empty'], answer['cached']], ['lynjsx/dart-components', 'main', _sha, 'github-tree', false, false]);
        final items = {for (final i in answer['items']) i['name']: i};
        expect(items.keys.toList(), ['Card', 'Money', 'Tail']);
        final card = items['Card'];
        expect([card['file'], card['demo'], card['docs'], card['faq'], card['image'], card['kind'], card['installed'], card['website']], [
          'components/Card/component/Card.lynd', 'components/Card/demo/Demo.lynd', 'components/Card/docs/README.md', 'components/Card/faq/FAQ.md', //
          'components/Card/preview/card.png', 'lyn', false, 'https://github.com/lynjsx',
        ]);
        expect([items['Money']['category'], items['Money']['kind'], items['Tail']['category']], ['Forms Inputs', 'bundle', 'Extras']);
        final asked = github.asked.length;
        expect((await app.get('ui/remote'))['cached'], true);
        expect(github.asked.length, asked);
        expect((await app.get('ui/remote', query: {'refresh': '1'}))['cached'], false);
        // What is kept but cut off is asked again
        for (final f in Directory(app.path('.lyn-cache')).listSync().whereType<File>().where((f) => f.path.contains('remote-ui-'))) {
          f.writeAsStringSync('{"items":');
        }
        expect((await app.get('ui/remote'))['cached'], false);
      });
    });

    test('a registry: only what is text counts, and only http addresses are links', () async {
      Map<String, dynamic> entry(Map<String, dynamic> more) => {'name': 'Card', 'file': 'components/Card/component/Card.lynd', ...more};
      final github = _GitHub({..._library});
      github.files['registry.json'] = jsonEncode({
        'components': [
          entry({'website': 'javascript:alert(1)', 'tags': ['A', 7, null, 'a '], 'version': 2, 'demo': '../../x.lynd', 'image': '//evil/x.png', 'contributor': {'name': 'Ada', 'date': '2026-01-02'}}),
          entry({'name': 'B', 'website': 'https://a.example/x?y=1', 'demo': 'components/Card/demo/Demo.lynd', 'image': 'a b.svg', 'description': ['x']}),
          entry({'name': 'C', 'website': 'data:text/html,x', 'contributor': 'x'}), //
          {'name': 'D', 'file': '../../etc/passwd'}, {'name': 'E'}, 'junk', 5, {'name': 'F', 'file': 'a.exe'},
        ],
      });
      await withStudio((app) async {
        github.answer();
        final answer = await app.get('ui/remote', query: {'repo': 'someone/else', 'branch': 'next'});
        expect([for (final i in answer['items']) [i['name'], i['website'], i['demo'], i['image']]],
            [['Card', null, null, 'evil/x.png'], ['B', 'https://a.example/x?y=1', 'components/Card/demo/Demo.lynd', 'a b.svg'], ['C', null, null, null]]);
        expect([answer['items'][0]['version'], answer['items'][0]['author'], answer['items'][0]['contributedAt'], answer['tags']], ['2', 'Ada', '2026-01-02', ['7', 'a']]);
        expect(answer['items'][1]['imageUrl'], 'https://raw.githubusercontent.com/someone/else/$_sha/a%20b.svg');
        github.files['registry.json'] = '[]';
        expect((await app.get('ui/remote', query: {'refresh': '1'}))['empty'], true);
        github.files['registry.json'] = '<html>';
        expect((await app.get('ui/remote', query: {'refresh': '1'}))['source'], 'github-tree', 'junk is no registry');
      });
    });

    test('GitHub that is empty, limited, broken or away', () async {
      final github = _GitHub(_library);
      await withStudio((app) async {
        github.answer();
        final none = await app.get('ui/remote', query: {'branch': 'gone'});
        expect([none['empty'], none['commit'], none['items'], none['source']], [true, null, const [], 'github']);
        for (final (limit, said) in [(403, '60 requests an hour'), (429, '60 requests an hour'), (301, 'has moved'), (500, 'HTTP 500'), (200, 'Could not find the commit')]) {
          RemoteRegistry.reset();
          github.limited = limit;
          expectContains((await app.get('ui/remote', query: {'refresh': '1'}, status: 500))['error'], said);
        }
        github.limited = 0;
        github.answers['https://api.github.com/repos/lynjsx/dart-components/git/trees/$_sha?recursive=1'] = _GitHub.of(500, 'x');
        expectContains((await app.get('ui/remote', query: {'refresh': '1'}, status: 500))['error'], 'HTTP 500');
        github.answers.updateAll((_, r) => _GitHub.of(409, '{}'));
        expect((await app.get('ui/remote', query: {'refresh': '1'}))['empty'], true);
        github.answers.updateAll((_, r) => _GitHub.of(200, '"junk"'));
        expect((await app.get('ui/remote', query: {'refresh': '1'}))['empty'], true);
        var tries = 0;
        RemoteRegistry.reset();
        Outbound.fake((m, u, h, b) => ++tries > 0 ? throw const SocketException('no route') : _GitHub.of(200, ''));
        expectContains((await app.get('ui/remote', query: {'refresh': '1'}, status: 500))['error'], 'Could not reach GitHub: no route');
        expect(tries, 3);
        for (final (repo, branch) in [('x', 'main'), ('../..', 'main'), ('a/b/c', 'main'), ('a/b?x', 'main'), ('a/b', '../x'), ('a/b', 'x y'), ('a/b', 'x?y')]) {
          await app.get('ui/remote', query: {'repo': repo, 'branch': branch}, status: 500);
        }
      });
    });

    test('a file is shown and installed from the commit that was looked at', () async {
      final github = _GitHub({..._library});
      await withStudio((app) async {
        github.answer();
        const file = 'components/Card/component/Card.lynd';
        final shown = await app.get('ui/remote/preview', query: {'file': file});
        expect([shown['kind'], shown['source'], shown['commit'], shown['sha256'], shown['bundle']], ['lyn', _card, _sha, bytesToHex(sha256Bytes(utf8.encode(_card))), null]);
        expect((await app.get('ui/remote/preview', query: {'file': 'components/Card/docs/README.md'}))['kind'], 'markdown');
        final bundle = await app.get('ui/remote/preview', query: {'file': 'components/forms-inputs/Money/component/Money.lyn-ui.json', 'branch': _sha2});
        expect([bundle['kind'], bundle['bundle']['name'], bundle['source'], bundle['commit']], ['bundle', 'Money', 'LynNode Money() => (<b>1</b>);', _sha2]);
        await app.get('ui/remote/preview', status: 400);
        for (final wrong in ['../x.lynd', '/etc/passwd', 'a.exe', 'components/None.lynd', r'a\b.lynd', 'a\u0000.lynd']) {
          await app.get('ui/remote/preview', query: {'file': wrong}, status: 500);
        }
        // The branch moves on: what was looked at is what comes
        github.commit = _sha2;
        final made = await app.post('ui/remote/install', {'file': file, 'commit': _sha});
        expect([made['path'], made['commit'], made['namespace']], ['ui/components/Card.lynd', _sha, '']);
        expect(app.read('ui/components/Card.lynd'), _card);
        final lock = jsonDecode(app.read('lyn-ui.lock.json'));
        expect([lock['lockfileVersion'], lock['components'].keys.toList(), lock['components']['ui/components/Card.lynd']['commit'], lock['components']['ui/components/Card.lynd']['sha256'] == made['sha256']],
            [1, ['ui/components/Card.lynd'], _sha, true]);
        await app.post('ui/remote/install', {'file': file, 'commit': _sha}, 400);
        for (final wrong in ['main', 'abc', '$_sha ', '${_sha}0', '../$_sha']) {
          await app.post('ui/remote/install', {'file': file, 'commit': wrong, 'force': true}, 422);
        }
        await app.post('ui/remote/install', {'file': 'components/Card/docs/README.md'}, 500);
        // The same commit with another content was changed on the way
        github.files[file] = '$_card// other\n';
        expectContains(await app.refused('ui/remote/install', {'file': file, 'commit': _sha, 'force': true}, 500), 'changed on the way');
        expect(app.read('ui/components/Card.lynd'), _card);
        await app.post('ui/remote/install', {'file': 'components/forms-inputs/Money/component/Money.lyn-ui.json'});
        expect(jsonDecode(app.read('lyn-ui.lock.json'))['components'].length, 2);
        app.write('lyn-ui.lock.json', '<<<<<<< HEAD');
        await app.post('ui/remote/install', {'file': 'extras/Tail.lynd'}, 500);
        expect(app.read('lyn-ui.lock.json'), '<<<<<<< HEAD', 'the record is never written over');
        for (final other in ['{"components":[]}', '[]', '{"lockfileVersion":1}']) {
          app.write('lyn-ui.lock.json', other);
          expectContains(await app.refused('ui/remote/install', {'file': 'extras/Tail.lynd', 'force': true}, 500), 'is not a Lyn UI lock file');
          expect(app.read('lyn-ui.lock.json'), other);
        }
        expectContains((await app.get('ui/remote/preview', query: {'file': file, 'branch': 'gone'}, status: 500))['error'], "no branch or commit 'gone'");
        // GitHub's file server fails, its API has the file
        final raw = 'https://raw.githubusercontent.com/lynjsx/dart-components/$_sha/extras/Tail.lynd';
        github.answers[raw] = _GitHub.of(504, '');
        github.answers['https://api.github.com/repos/lynjsx/dart-components/contents/extras/Tail.lynd?ref=$_sha'] =
            _GitHub.of(200, jsonEncode({'content': base64.encode(utf8.encode('LynNode Tail() => (<i>api</i>);'))}));
        expectContains((await app.get('ui/remote/preview', query: {'file': 'extras/Tail.lynd', 'branch': _sha}))['source'], 'api');
      });
    });
  });

  group('Studio remote demos', () {
    Future<TestResponse> frame(StudioApp app, Map<String, String> query) => app.tester
        .get('${Uri(path: '/_lyn/studio/api/ui/remote/demo', queryParameters: query)}', headers: {'sec-fetch-site': 'same-origin'});
    const card = {'file': 'components/Card/component/Card.lynd', 'demo': 'components/Card/demo/Demo.lynd'};

    test('a demo is a page of its own, from the commit of its component', () async {
      final github = _GitHub({..._library});
      await withStudio(files: {'.env': 'STRIPE_SECRET=sk_live_1'}, (app) async {
        github.answer();
        final res = await frame(app, card);
        expect(res.status, 200, res.body);
        expectContains(res.body, 'größe 😀');
        for (final MapEntry(key: name, value: text) in RemoteDemo.headers.entries) {
          expect(res.header(name.toLowerCase()), text, name);
        }
        expect(github.asked.where((u) => u.contains('raw.')).every((u) => u.contains('/$_sha/')), true);
        for (final (query, status) in [(const <String, String>{}, 400), ({'file': card['file']!}, 400), ({...card, 'demo': 'none.lynd'}, 500)]) {
          final refused = await frame(app, query);
          expect([refused.status, refused.header('content-security-policy')], [status, RemoteDemo.headers['Content-Security-Policy']]);
        }
        expect(Directory(app.path('.lyn-cache')).listSync().where((f) => f.path.contains('lyn-demo-')).length, 0);
      });
    });

    test('a demo gets nothing of the app or this computer, and is stopped in time', () => _demos((run) async {
        for (final code in [
          "import 'dart:io';\nLynNode Demo() => (<b>{File('/etc/passwd').readAsStringSync()}</b>);",
          "LynNode Demo() => (<b>{Platform.environment}</b>);",
          "import 'package:lyn_dart/lyn_dart.dart';\nLynNode Demo() => (<b>{Env.get('PATH')}</b>);",
          "import 'dart:ffi';\nLynNode Demo() => (<b>x</b>);",
          "export 'dart:io';\nLynNode Demo() => (<b>x</b>);",
          "LynNode Demo() => (<b>{Db.select('SELECT 1')}</b>);",
          "import 'dart:isolate';\nLynNode Demo() => (<b>x</b>);", "import 'dart:mirrors';\nLynNode Demo() => (<b>x</b>);", "import 'dart:_internal';\nLynNode Demo() => (<b>x</b>);", //
          "import 'package:lyn_dart/src/db/db.dart';\nLynNode Demo() => (<b>x</b>);", "import 'file:///etc/passwd';\nLynNode Demo() => (<b>x</b>);", "import 'other.dart';\nLynNode Demo() => (<b>x</b>);",
          "import 'dart:math' if (dart.library.io) 'dart:io';\nLynNode Demo() => (<b>x</b>);", "/* */ import /* */ 'dart:io';\nLynNode Demo() => (<b>x</b>);",
          "part '/etc/passwd';\nLynNode Demo() => (<b>x</b>);", "part of other;\nLynNode Demo() => (<b>x</b>);",
          "external int time();\nLynNode Demo() => (<b>{time()}</b>);", "class A { external /**/ static int time(); }\nLynNode Demo() => (<b>x</b>);",
          "class A { @pragma('vm:external-name', 'File_Open') int time() => 1; }\nLynNode Demo() => (<b>x</b>);", "class A { @ /**/ pragma('vm:entry-point') int time() => 1; }\nLynNode Demo() => (<b>x</b>);",
        ]) {
          expectContains(await run(code), 'refused: The demo could not be compiled', code);
        }
        for (final code in [
          "LynNode Demo() { throw 'own words'; return (<b/>); }", "LynNode Inner() { throw 'own words'; return (<b/>); }\nLynNode Demo() => (<b><Inner/></b>);", //
          "LynNode Demo() { scheduleMicrotask(() => throw 'own words'); return (<b/>); }",
        ]) {
          final said = await run(code);
          expectTrue(said.startsWith("refused: The demo doesn't work: ") && said.contains('own words'), said);
        }
        expectContains(await run('LynNode Other() => (<b/>);'), 'refused');
        final watch = Stopwatch()..start();
        expectContains(await run('LynNode Demo() { while (true) {} return (<b/>); }', with_: const RemoteDemo(limit: Duration(seconds: 2))), 'took longer than 2');
        expectTrue(watch.elapsed < const Duration(seconds: 30));
        expectContains(await run("LynNode Demo() => (<b>{'x' * 3000000}</b>);", with_: const RemoteDemo(maxBytes: 1000000)), 'printed more than');
        // The same demo again while it runs
        final slow = run('LynNode Demo() { while (true) {} return (<b/>); }', with_: const RemoteDemo(limit: Duration(seconds: 1)));
        expectContains(await run('LynNode Demo() { while (true) {} return (<b/>); }'), 'still running');
        await slow;
        final page = await run(_demo);
        expectContains(page, '&lt;/title&gt;');
        expectNotContains(page, 'src="');
        // What a demo may use, and words that only look like what it may not
        expectContains(await run("import 'dart:collection';\nimport 'dart:math' as math;\nLynNode Demo() { print('before'); final external = Queue<int>.of([math.max(1, 2)]); "
            "return (<b title={'@pragma external int x();'}>external link to {external.first} // {jsonEncode([1])}</b>); }"), '>external link to 2 // [1]</b>');
      }));

    test('without a sandbox no demo runs, and Studio says why', () => _demos((run) async {
          final missing = '${Directory.systemTemp.path}/no such program';
          expect([for (final os in ['windows', 'linux', 'macos', 'fuchsia']) RemoteDemo.sandboxOf(os, mac: missing, linux: missing)], [null, null, null, null]);
          expect([for (final os in ['windows', 'linux', 'macos']) RemoteDemo.sandboxOf(os, mac: '/bin/sh', linux: '/bin/ls')], [null, '/bin/ls', '/bin/sh']);
          expect(await run(_demo, with_: const RemoteDemo(os: 'windows')), 'refused: ${RemoteDemo.noSandbox}');
          await _withProgram('echo "bwrap: setting up uid map: Permission denied" >&2; exit 1', (program) async {
            expect(await run(_demo, with_: RemoteDemo(os: 'linux', sandbox: program)), 'refused: ${RemoteDemo.noSandbox} (bwrap: setting up uid map: Permission denied)');
          });
          // What the processes get of this one's environment
          await _withProgram('/usr/bin/env', (program) async {
            final env = {for (final line in LineSplitter.split(await run(_demo, with_: RemoteDemo(os: 'linux', sandbox: program)))) line.split('=').first: line};
            for (final own in ['PATH', 'USER', 'LYN_DART_HOME', 'TEST_NAME', 'SSH_AUTH_SOCK']) {
              expectTrue(!env.containsKey(own) || own == 'PATH' && !env[own]!.contains(Platform.environment['PATH'] ?? '-'), '${env[own]}');
            }
            expectContains(env['HOME']!, 'lyn-demo-');
            expectContains(env['TMPDIR']!, 'lyn-demo-');
          });
          final github = _GitHub({..._library});
          await withStudio((app) async {
            github.answer();
            app.app.studioInstance!.remoteDemo = const RemoteDemo(os: 'windows');
            final res = await frame(app, card);
            expect([res.status, res.body], [500, RemoteDemo.noSandbox]);
          });
        }));

    test('the sandbox: nothing of this computer, no connection, no program, and nothing to write to but the folder it is built in', () async {
      final os = Platform.operatingSystem, sandbox = RemoteDemo.sandboxOf(os);
      if (sandbox == null) {
        expect(Platform.environment['CI'], null, 'CI has a sandbox');
        return print('  (no sandbox on this system)');
      }
      final dir = Directory(Directory.systemTemp.createTempSync('lyn sand"box ').resolveSymbolicLinksSync());
      final secret = Directory(Directory.systemTemp.createTempSync('lyn-secret-').resolveSymbolicLinksSync());
      final server = await ServerSocket.bind('127.0.0.1', 0);
      var connections = 0;
      server.listen((socket) {
        connections++;
        socket.destroy();
      });
      try {
        File('${secret.path}/key').writeAsStringSync('k');
        File('${dir.path}/own').writeAsStringSync('mine');
        final dart = File(RemoteDemo.dartProgram()).resolveSymbolicLinksSync();
        final compiled = Process.runSync(dart, ['compile', 'kernel', 'test/fixtures/sandbox_probe.dart', '-o', '${dir.path}/probe.dill']);
        expect(compiled.exitCode, 0, '${compiled.stdout}${compiled.stderr}');
        Future<Map<String, dynamic>> probe(String? framework) async {
          final command = RemoteDemo.command(os, sandbox, dart, dir.path, ['${dir.path}/probe.dill', secret.path, '${server.port}'], framework: framework);
          final res = await Process.run(command.first, command.sublist(1), workingDirectory: dir.path, includeParentEnvironment: false, environment: {'HOME': dir.path});
          expect(res.exitCode, 0, '${res.stdout}${res.stderr}');
          return jsonDecode('${res.stdout}') as Map<String, dynamic>;
        }

        const nothing = {'own file': true, 'secret': false, 'its folder': false, 'password file': false, 'write here': false, 'write there': false, 'connect': false, 'look up': false, 'program': false};
        final ran = await probe(null);
        // (bubblewrap's has the programs of the system, which are as shut in as the demo)
        expect(ran, {...nothing, if (os == 'linux') 'program': true});
        final builds = await probe(Directory.current.path);
        expect(builds, {...nothing, 'write here': true, if (os == 'linux') 'program': true});
        expect([connections, secret.listSync().length], [0, 1]);
      } finally {
        await server.close();
        dir.deleteSync(recursive: true);
        secret.deleteSync(recursive: true);
      }
    });

    test('a demo that is stopped takes the programs along that it started', () => _demos((run) async {
          final left = File('${Directory.systemTemp.path}/left-$pid');
          final here = '"${Platform.resolvedExecutable}" "${Directory.current.path}/test/fixtures/leaves_program.dart" "${left.path}"';
          await _withProgram('exec $here', (program) async {
            expectContains(await run(_demo, with_: RemoteDemo(os: 'linux', sandbox: program, buildLimit: const Duration(seconds: 8))), 'took longer than 8');
          });
          final program = int.parse(left.readAsStringSync());
          for (var i = 0; i < 100 && PrivateFiles.isRunning(program); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          expect(PrivateFiles.isRunning(program), false);
          left.deleteSync();
        }));

    test('what each sandbox is told', () {
      List<String> of(String os, {String? framework}) => RemoteDemo.command(os, '/x/sandbox', '/sdk "1"/bin/dart', '/tmp/d', ['a b'], framework: framework);
      final linux = of('linux');
      String after(List<String> all, String path) => all[all.lastIndexOf(path) - 1] == path ? all[all.lastIndexOf(path) - 2] : 'not there';
      expect(linux.sublist(0, 4), ['/x/sandbox', '--unshare-all', '--die-with-parent', '--new-session']);
      expect([after(linux, '/sdk "1"'), linux.contains('/lyn/lib'), linux.contains('--bind')], ['--ro-bind-try', false, false]);
      expect(linux.sublist(linux.length - 6), ['/bin/sh', '-c', 'ulimit -f 0; ulimit -c 0; exec "\$@"', 'sh', '/sdk "1"/bin/dart', 'a b']);
      final builds = of('linux', framework: '/lyn');
      expect([after(builds, '/lyn/lib'), builds[builds.indexOf('--bind') + 1]], ['--ro-bind-try', '/tmp/d']);
      final mac = of('macos'), profile = mac[mac.indexOf('-p') + 1];
      for (final rule in ['(deny network*)', '(deny process-fork)', '(deny file-write*)\n(allow file-write* (literal "/dev/null"))', r'(allow process-exec* (subpath "/sdk \"1\"/bin"))', '(deny file-map-executable (subpath "/tmp/d"))']) {
        expectContains(profile, rule);
      }
      final building = of('macos', framework: '/lyn').join('\n');
      expectNotContains(building, 'process-fork');
      expectContains(building, '(subpath "/lyn/lib")');
    });
  });
}

/// Gives [body] what runs a demo, and answers its page, or "refused: " and why.
Future<void> _demos(Future<void> Function(Future<String> Function(String demo, {RemoteDemo with_}) run) body) async {
  final dir = Directory.systemTemp.createTempSync('lyn_demo_');
  try {
    await body((demo, {with_ = const RemoteDemo()}) async {
      try {
        return await with_.render(_card, demo, 'Demo </title>', lockDir: dir.path);
      } on RemoteDemoException catch (e) {
        return 'refused: $e';
      }
    });
  } finally {
    dir.deleteSync(recursive: true);
  }
}

Future<void> _withProgram(String script, Future<void> Function(String path) body) async {
  final dir = Directory.systemTemp.createTempSync('lyn_program_');
  try {
    final program = File('${dir.path}/program')..writeAsStringSync('#!/bin/sh\n$script\n');
    Process.runSync('chmod', ['+x', program.path]);
    await body(program.path);
  } finally {
    dir.deleteSync(recursive: true);
  }
}
