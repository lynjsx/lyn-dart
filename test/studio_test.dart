/// Studio's API against the contract of all Lyn ports: what each action answers, what it refuses, and who it lets in.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/dev/port_info.dart';
import 'package:lyn_dart/src/dev/sql_guard.dart';
import 'harness.dart';
import 'shapes.dart';
import 'studio_fixture.dart';

/// The files that every Lyn port serves as lyn-php has them. To take over a new version: copy the files, then these.
const sharedHashes = {
  'studio.html': '1af507295f019ce5d2013dccbcea52c4df0565350ab44c1b7bfd67b395355c7c',
  'studio-graph.js': '7fa92d536a4584e9d39c6a51505d993c2cf44e47338fc7f1133c532c4e035125',
  'admin.html': 'f9b534977f4673dbffa9e72bfd425f4fba7b3fb0e84acf7d586c30bf368269ec',
  'admin-login.html': '5220f7b6c6574481085bf999c6433bf12d7172de22af5c00d9eecd8f4c4ddc14',
  'admin-forbidden.html': '0bed1b8ecdfe8ff33415ce8d042afc007ca486075eadeed1a5bd02b8ab32e16a',
};

String sharedFile(String name) => File('lib/src/dev/ui/$name').readAsStringSync();

const _reads = ['overview', 'routes', 'graph', 'services', 'middlewares', 'impersonation', 'db/connections', 'db/tables', 'migrations', 'queue', 'schedules', 'cache', 'profiler', 'ui/catalog', 'diagnostics'];
const _mutations = [
  'impersonation/start', 'impersonation/stop', 'env/reveal', 'db/query', 'migrations/run', 'migrations/rollback', 'queue/work', 'queue/retry', //
  'queue/forget', 'live/send', 'schedules/run', 'mail/clear', 'cache/forget', 'cache/flush', 'profiler/clear', 'ui/remote/install', 'ui/add', 'ui/crud', 'ui/export', 'ui/install',
];
const _calls = ['live', 'mail', 'mail/message', 'ui/remote', 'ui/remote/preview'];

/// Names that a table, column or file can have, and a page must take.
const _oddNames = ['order-items', 'select', 'two words', 'quo"te', "apos'trophe", 'back`tick', 'br]acket', 'größe', '😀', '</script>', 'new\nline', r'back\slash', '%', '1st'];

const _index = {'ui/pages/index.lynd': 'LynNode Home() { var n = state(0); return (<button onClick={() { n = n + 1; }}>{n}</button>); }\n'};

String _q(String name) => '"${name.replaceAll('"', '""')}"';

void registerStudioTests() {
  group('Studio', () {
    test('the shared files are those of lyn-php, and Studio serves them as they are', () async {
      for (final MapEntry(key: name, value: hash) in sharedHashes.entries) {
        expect(bytesToHex(sha256Bytes(File('lib/src/dev/ui/$name').readAsBytesSync())), hash, name);
      }
      expect(Directory('lib/src/dev/ui').listSync().length, sharedHashes.length);
      await withStudio((app) async {
        for (final path in ['/_lyn/studio', '/_lyn/studio/']) {
          final page = await app.tester.get(path);
          expect(page.status, 200);
          expect(page.body, sharedFile('studio.html').replaceFirst('__STUDIO_GRAPH_JS__', sharedFile('studio-graph.js')));
          expect([
            for (final h in ['content-type', 'cache-control', 'x-content-type-options', 'x-frame-options', 'referrer-policy']) page.header(h)?.toLowerCase(),
          ], ['text/html; charset=utf-8', 'no-store', 'nosniff', 'deny', 'no-referrer']);
        }
        expect((await app.tester.get('/_lyn/studio/other')).status, 404);
        expect((await app.get('nothing', status: 404))['error'], 'Unknown studio endpoint');
      });
    });

    test('the scripts of the pages are JavaScript that parses', () {
      final dir = Directory.systemTemp.createTempSync('lyn_js_');
      try {
        for (final (page, values) in [
          ('studio.html', {'__STUDIO_GRAPH_JS__': sharedFile('studio-graph.js')}),
          ('admin.html', {'__BASE_JSON__': '"/_lyn/admin"'}),
          ('admin-login.html', {'__BASE_JSON__': '"/_lyn/admin"', '__LOGIN_JSON__': '{"studioUrl":null,"devAccounts":[]}'}),
        ]) {
          var html = sharedFile(page);
          values.forEach((k, v) => html = html.split(k).join(v));
          final scripts = RegExp(r'<script(?![^>]*\btype=")[^>]*>([\s\S]*?)</script>').allMatches(html).toList();
          expectTrue(scripts.isNotEmpty, page);
          for (final (i, m) in scripts.indexed) {
            final file = File('${dir.path}/$i.js')..writeAsStringSync(m[1]!);
            final checked = Process.runSync('node', ['--check', file.path]);
            expect(checked.exitCode, 0, '$page: ${checked.stderr}');
          }
        }
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('every action answers in an app with nothing: no database, no pages, no .env', () async {
      await withStudio(database: false, (app) async {
        final overview = await app.get('overview');
        expect([for (final k in ['filesCount', 'pagesCount', 'dbConnected', 'dbDriver', 'tablesCount', 'recentRequests']) overview[k]], [0, 0, false, null, 0, 0]);
        expect(overview['env'], const []);
        expect(overview['features'], PortInfo.studioFeatures);
        expect([overview['framework']['id'], overview['framework']['version'], overview['framework']['fileExt']], ['lyn-dart', lynVersion, '.lynd']);
        for (final action in _reads) {
          await app.get(action);
        }
        expect((await app.get('db/tables'))['connected'], false);
        expect((await app.get('queue'))['stats'], null);
        for (final (action, body) in [
          ('db/query', {'sql': 'SELECT 1'}), ('migrations/run', null), ('migrations/rollback', null), ('queue/work', null), //
          ('queue/retry', {'all': true}), ('queue/forget', {'id': 1}),
        ]) {
          expectContains(await app.refused(action, body, 400), 'Database is not connected', action);
        }
        await app.get('db/rows', query: {'table': 'x'}, status: 400);
        await app.post('impersonation/start', {'id': 1}, 404);
      });
    });

    test('what the features and texts name is what the page has', () {
      final page = sharedFile('studio.html');
      for (final key in PortInfo.studioText.keys) {
        expectContains(page, key);
      }
      final admin = sharedFile('admin.html');
      for (final key in PortInfo.adminText.keys) {
        expectContains(admin, key);
      }
      expect([PortInfo.studioFeatures.length, PortInfo.studioFeatures.toSet().length], [29, 29]);
    });

    test('Studio answers only at names of this computer, and to its own page', () async {
      await withStudio((app) async {
        Env.set('LYN_STUDIO_HOSTS', 'studio.test, other.test');
        Future<int> status(Map<String, String> headers, {String from = '127.0.0.1', String path = '/_lyn/studio/api/overview'}) async =>
            (await app.app.handle(LynRequest(method: 'GET', rawUri: path, headers: headers, remoteAddr: from))).status;
        for (final host in ['localhost', 'LOCALHOST:8080', 'my.localhost:1', '127.0.0.1:80', '[::1]:8080', '192.168.1.20:8080', 'studio.test:8080', 'OTHER.test']) {
          expect(await status({'host': host}), 200, host);
        }
        expect(await status(const {}), 200, 'no Host at all');
        for (final host in ['evil.test', 'localhost.evil.test', 'localhost:80@evil.test', '[::1].evil.test', 'localhost\u0000', 'b\u00ffd', '\uFFFD\uFFFD']) {
          expect(await status({'host': host}), 403, host);
          expect(await status({'host': host}, path: '/_lyn/studio'), 403, host);
        }
        for (final site in ['cross-site', 'CROSS-SITE', 'x', '\uFFFD', '\u0000']) {
          expect(await status({'host': 'localhost', 'sec-fetch-site': site}), 403, site);
        }
        for (final origin in ['http://evil.test', 'http://localhost:81', 'https://localhost:444', 'localhost', '\uFFFD', 'http://localhost\u0000', 'http://localhost/x']) {
          expect(await status({'host': 'localhost', 'origin': origin}), 403, origin);
        }
        for (final (host, origin) in [('localhost', 'http://localhost'), ('localhost:443', 'https://localhost'), ('localhost:8080', 'null'), ('[::1]:8080', 'http://[::1]:8080')]) {
          expect(await status({'host': host, 'origin': origin}), 200, '$host $origin');
        }
        // An address elsewhere, and a tunnel at this computer
        expect(await status({'host': 'localhost'}, from: '192.168.1.30'), 403);
        expect(await status({'host': 'studio.test', 'x-forwarded-for': '203.0.113.9'}), 403);
      });
    });

    test('a guard decides alone, with true and nothing else', () async {
      dynamic answer = true;
      await withStudio(studio: false, setUp: (app) => app.studio(guard: (r) => answer == true), (app) async {
        Future<int> status(String host, {String from = '203.0.113.9'}) async =>
            (await app.app.handle(LynRequest(method: 'GET', rawUri: '/_lyn/studio/api/routes', headers: {'host': host}, remoteAddr: from))).status;
        expect(await status('shop.example'), 200);
        answer = 1;
        expect([await status('shop.example'), await status('localhost', from: '127.0.0.1')], [403, 403]);
      });
      await withStudio(studio: false, setUp: (app) => app.studio(guard: (r) => true, allowedHosts: ['shop.example']), (app) async {
        for (final (host, status) in [('shop.example', 200), ('shop.example:81', 200), ('localhost', 403), ('evil.test', 403)]) {
          expect((await app.tester.get('/_lyn/studio/api/routes', headers: {'host': host})).status, status, host);
        }
      });
    });

    test('what changes something takes POST, the header and the own site', () async {
      await withStudio((app) async {
        for (final action in _mutations) {
          final uri = '/_lyn/studio/api/$action';
          final get = await app.tester.get(uri, headers: studioCall);
          expect([get.status, get.header('allow')], [405, 'POST'], action);
          for (final (headers, why) in [
            ({...studioCall, 'x-lyn-studio': ''}, 'no header'), ({...studioCall, 'x-lyn-studio': 'yes'}, 'another header'), //
            ({...studioCall, 'sec-fetch-site': 'same-site'}, 'a site beside'), ({...studioCall, 'sec-fetch-site': 'cross-site'}, 'another site'),
            ({...studioCall, 'origin': 'http://evil.test'}, 'another origin'),
          ]) {
            expect((await app.tester.request('POST', uri, headers: headers, body: utf8.encode('{}'))).status, 403, '$action, $why');
          }
        }
        for (final action in _calls) {
          expect((await app.tester.get('/_lyn/studio/api/$action')).status, 403, action);
          expect((await app.tester.get('/_lyn/studio/api/$action', headers: {...studioCall, 'sec-fetch-site': 'same-site'})).status, 403, action);
        }
        for (final site in ['', 'none', 'same-site', 'cross-site']) {
          final res = await app.tester.get('/_lyn/studio/api/ui/remote/demo?file=a.lynd&demo=b.lynd', headers: {if (site != '') 'sec-fetch-site': site});
          expect(res.status, 403, 'a frame of $site');
        }
      });
    });

    test('a body that is no object, and a field of the wrong type, are refused by name', () async {
      await withStudio((app) async {
        for (final action in _mutations.where((a) => !const {'migrations/run', 'migrations/rollback', 'impersonation/stop', 'profiler/clear'}.contains(a))) {
          for (final body in ['[1]', '"text"', '7', 'null', '{"a":', '\u0000', '{"a":1}}']) {
            expect(await app.refused(action, body, 400), 'Send a JSON object', '$action $body');
          }
        }
        for (final (action, field, wrong) in [
          ('impersonation/start', 'id', [1]), ('impersonation/start', 'id', 1.5), ('impersonation/start', 'email', {'a': 1}), ('env/reveal', 'key', ['A']), //
          ('db/query', 'sql', ['SELECT 1']), ('queue/work', 'maxJobs', 'many'), ('queue/work', 'queue', {}), ('queue/retry', 'id', true),
          ('queue/retry', 'all', 'yes'), ('queue/forget', 'all', 1), ('cache/forget', 'key', [1]), ('ui/add', 'name', {}), ('ui/add', 'force', 'true'),
          ('ui/crud', 'model', [1]), ('ui/crud', 'auth', 'no'), ('ui/crud', 'virtual', 2), ('ui/export', 'file', ['a']), ('ui/install', 'bundle', {'a': 1}),
          ('ui/remote/install', 'file', []), ('ui/remote/install', 'force', 1), ('ui/remote/install', 'commit', {}),
        ]) {
          expectContains(await app.refused(action, {field: wrong}, 422), '"$field"', '$action $field');
        }
        // Missing, null and empty
        for (final (action, body, status) in [
          ('impersonation/start', null, 400), ('impersonation/start', {'id': '', 'email': null}, 400), ('env/reveal', {'key': null}, 404), //
          ('db/query', {'sql': '  '}, 400), ('queue/retry', null, 400), ('queue/forget', {'all': false}, 400), ('cache/forget', null, 422),
          ('ui/remote/install', null, 400), ('ui/add', {'name': ' '}, 400), ('ui/crud', null, 400), ('ui/export', null, 400), ('ui/install', {'bundle': ''}, 400),
        ]) {
          await app.post(action, body, status);
        }
        for (final wrong in ['yes', 2, 1, [1], {'a': 1}, 'true']) {
          expectContains(await app.refused('db/query', {'sql': 'CREATE TABLE made (a)', 'allowWrite': wrong}, 422), 'allowWrite', '$wrong');
        }
        expect(Schema.hasTable('made'), false);
      });
    });

    test('routes and middlewares: every page, endpoint and function with its guards', () async {
      await withStudio(files: {
        'ui/pages/index.lynd': _index.values.single,
        'ui/pages/team/layout.lynd': 'LynNode TeamLayout(LynNode children) => (<main>{children}</main>);',
        'ui/pages/team/[id].lynd': "@Auth('boss') LynNode Team(String id) => (<p>{id}</p>);",
      }, setUp: (app) {
        const id = ParamDef(name: 'id', type: 'int', isRequired: true);
        const note = ParamDef(name: 'note', type: 'String?', isNamed: true);
        app
          ..use(const Cors(origins: ['https://a.example']))
          ..registerPage('/', 'Home', (p, r) => LynNode('<p>home</p>'))
          ..registerPage('/team/[id]', 'Team', (p, r) => LynNode('<p>team</p>'), params: const [id], auth: const AuthAnn('boss'))
          ..registerEndpoint('/api/things/{id}', 'thing', (r) => {'ok': true},
              methods: const ['GET', 'DELETE'], params: const [id, note], permissions: const [PermissionAnn(key: 'things.see')], rateLimits: const [RateLimitAnn(5, 60)])
          ..rpc.register(ServerFunctionEntry(name: 'save', handler: (args, named, r) => null, params: const [id, note], auth: const AuthAnn(), file: 'ui/api/app.lynd', line: 7, callers: const ['Home']));
      }, (app) async {
        final routes = await app.get('routes');
        expect(routes['pages'], [
          {'method': 'GET', 'path': '/', 'component': 'Home', 'layouts': [], 'attributes': []},
          {'method': 'GET', 'path': '/team/[id]', 'component': 'Team', 'layouts': ['TeamLayout'], 'attributes': ["@Auth('boss')"]},
        ]);
        expect([for (final e in routes['endpoints']) [e['method'], e['path'], e['function']]], [['GET', '/api/things/{id}', 'thing'], ['DELETE', '/api/things/{id}', 'thing']]);
        expect(routes['endpoints'][0]['attributes'], ["@Permission('things.see')", '@RateLimit(max: 5, perSeconds: 60)']);
        expect(routes['endpoints'][0]['params'][1], {'name': 'note', 'type': 'String?', 'optional': true, 'nullable': true});
        final fn = routes['serverFunctions'].single;
        expect([fn['function'], fn['path'], fn['line'], fn['callers'], fn['signature'], fn['attributes']],
            ['save', 'ui/api/app.lynd', 7, ['Home'], 'save(int id, {String? note})', ['@Auth()']]);
        final all = await app.get('middlewares');
        expect(all['global'], ['SecurityHeaders', 'Cors']);
        expect({for (final r in all['routes']) '${r['method']} ${r['target']}': r['protected']},
            {'GET /': false, 'GET /team/[id]': true, 'GET /api/things/{id}': true, 'DELETE /api/things/{id}': true, 'RPC save()': true});
        final graph = await app.get('graph');
        expect({for (final c in graph['components']) c['id']: c['kind']}, {'Home': 'page', 'TeamLayout': 'layout', 'Team': 'page'});
      });
    });

    test('services are listed with all their addresses', () async {
      await withStudio(setUp: (_) => Mesh.register('billing', ['http://10.0.0.5:8080', 'http://10.0.0.6:8080']), (app) async {
        try {
          final service = ((await app.get('services'))['services'] as List).single;
          expect([service['name'], service['url'], service['replicas'], service['retries']], ['billing', 'http://10.0.0.5:8080', 2, 1]);
        } finally {
          Mesh.reset();
        }
      });
    });

    test('.env: secrets are hidden, and shown one at a time', () async {
      const secret = r"sk_live_</script>'$0123456789";
      await withStudio(files: {'.env': 'STRIPE_SECRET="$secret"\r\nAPP_NAME=Größe 😀\r\nEMPTY=\r\n'}, (app) async {
        final res = await app.tester.get('/_lyn/studio/api/overview');
        expectNotContains(res.body, '0123456');
        final env = {for (final v in (await app.get('overview'))['env']) v['key']: v};
        expect(env['APP_NAME'], {'key': 'APP_NAME', 'value': 'Größe 😀', 'masked': false});
        expect(env['STRIPE_SECRET']['masked'], true);
        expect((await app.post('env/reveal', {'key': 'STRIPE_SECRET'}))['value'], secret);
        for (final key in ['PATH', 'APP_ENV', 'nothing', '']) {
          await app.post('env/reveal', {'key': key}, 404);
        }
      });
    });

    test('accounts to act as: those of the users table, without their passwords', () async {
      await withStudio(setUp: (app) {
        app.registerEndpoint('/api/me', 'me', (r) => {'name': Auth.user()?['name'], 'secret': Auth.user()?['password']});
      }, (app) async {
        expect((await app.get('impersonation'))['accounts'], const []);
        Db.execute('CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, role TEXT, password TEXT)');
        expect((await app.get('impersonation'))['accounts'], const []);
        for (var i = 1; i <= 60; i++) {
          Db.table('users').insert({'name': i == 1 ? "Ada </script> 'O'" : 'U$i', 'email': 'u$i@x.test', 'role': 'staff', 'password': 'hash$i'});
        }
        final answer = await app.get('impersonation');
        expect([answer['accounts'].length, answer['accounts'][0]], [50, {'id': 1, 'name': "Ada </script> 'O'", 'email': 'u1@x.test', 'role': 'staff'}]);
        expect([answer['currentUser'], answer['isImpersonating'], answer['impersonatorId']], [null, false, null]);

        for (final id in ['abc', '7x', 0, 99, '1 OR 1=1', -1, '1.0']) {
          expectContains(await app.refused('impersonation/start', {'id': id}, 404), "'$id'");
        }
        await app.post('impersonation/start', {'email': 'nobody@x.test'}, 404);
        expect((await app.get('impersonation'))['isImpersonating'], false, 'a refusal leaves the session');
        final as2 = await app.post('impersonation/start', {'id': 2});
        expect([as2['currentUser']['name'], as2['isImpersonating']], ['U2', true]);
        expect((await app.tester.get('/api/me')).json(), {'name': 'U2', 'secret': null});
        expect((await app.post('impersonation/start', {'id': '3'}))['currentUser']['name'], 'U3');
        expect((await app.post('impersonation/start', {'email': 'u4@x.test'}))['currentUser']['name'], 'U4');
        final back = await app.post('impersonation/stop');
        expect([back['currentUser'], back['isImpersonating'], back['impersonatorId']], [null, false, null]);
        expect((await app.post('impersonation/stop'))['isImpersonating'], false, 'twice is harmless');
      });
      // Someone who is signed in comes back as themselves, and text ids work
      await withStudio(database: false, studio: false, setUp: (app) {
        app
          ..studio(impersonationUsersProvider: () => [{'id': 'ada', 'name': 'Ada', 'password': 'x'}, {'id': 9007199254740993, 'name': 'Big'}, {'name': 'without an id'}])
          ..registerEndpoint('/api/in', 'signIn', (r) {
            Auth.login({'id': 5, 'name': 'Eve'});
            return {'ok': true};
          });
      }, (app) async {
        await app.tester.get('/api/in');
        expect((await app.get('impersonation'))['accounts'], [{'id': 'ada', 'name': 'Ada'}, {'id': '9007199254740993', 'name': 'Big'}]);
        final ada = await app.post('impersonation/start', {'id': 'ada'});
        expect([ada['currentUser']['name'], ada['impersonatorId']], ['Ada', 5]);
        expect((await app.post('impersonation/start', {'id': '9007199254740993'}))['impersonatorId'], 5);
        expect((await app.post('impersonation/stop'))['currentUser']['name'], 'Eve');
      });
    });
  });

  group('Studio database', () {
    test('tables and rows of any name, with NULL, bytes, big numbers and without a primary key', () async {
      await withStudio((app) async {
        expect((await app.get('db/tables'))['tables'], const []);
        for (final name in _oddNames) {
          Db.execute('CREATE TABLE ${_q(name)} (${_q(name)} TEXT, n INTEGER)');
          Db.execute('INSERT INTO ${_q(name)} VALUES (?, 9007199254740993), (NULL, 5)', [name]);
        }
        Db.execute('CREATE TABLE "empty" (a INTEGER, b TEXT NOT NULL DEFAULT \'x\', PRIMARY KEY (b, a))');
        Db.execute('CREATE TABLE bytes (id INTEGER PRIMARY KEY, data BLOB)');
        Db.execute("INSERT INTO bytes (data) VALUES (x'00FF10'), (zeroblob(100))");
        Db.execute('CREATE VIEW broken AS SELECT * FROM gone');
        final answer = await app.get('db/tables');
        final tables = {for (final t in answer['tables']) t['name']: t};
        expect([answer['driver'], for (final n in _oddNames) tables[n]?['rows']], ['sqlite', for (final _ in _oddNames) 2]);
        expect(tables['empty']['columns'],
            [{'name': 'a', 'type': 'INTEGER', 'nullable': false, 'default': null, 'pk': true}, {'name': 'b', 'type': 'TEXT', 'nullable': false, 'default': "'x'", 'pk': true}]);
        for (final name in _oddNames) {
          final rows = await app.get('db/rows', query: {'table': name});
          expect(rows['items'], [{name: name, 'n': '9007199254740993'}, {name: null, 'n': 5}], name);
        }
        expect(await app.get('db/rows', query: {'table': 'empty'}).then((r) => [r['items'], r['total'], r['page'], r['lastPage'], r['hasMore']]), [const [], 0, 1, 1, false]);
        final bytes = (await app.get('db/rows', query: {'table': 'bytes'}))['items'];
        expect(bytes[0]['data'], 'binary, 3 bytes: 0x00ff10');
        expectContains(bytes[1]['data'], 'binary, 100 bytes: 0x0000');
        for (final table in ['', 'nothing', 'bytes; DROP TABLE bytes', 'sqlite_master"']) {
          await app.get('db/rows', query: {'table': table}, status: 404);
        }
      });
    });

    test('rows come in pages, in the order of the key', () async {
      await withStudio((app) async {
        Db.execute('CREATE TABLE n (id INTEGER PRIMARY KEY)');
        Db.execute('WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM c WHERE i < 250) INSERT INTO n SELECT i FROM c');
        Future<List<dynamic>> page(Map<String, String> q) async {
          final r = await app.get('db/rows', query: {'table': 'n', ...q});
          return [r['items'].length, r['items'].isEmpty ? null : r['items'][0]['id'], r['page'], r['perPage'], r['lastPage'], r['hasMore']];
        }

        expect(await page({}), [25, 1, 1, 25, 10, true]);
        expect(await page({'page': '3', 'perPage': '100'}), [50, 201, 3, 100, 3, false]);
        expect(await page({'page': '-5', 'perPage': '5000'}), [100, 1, 1, 100, 3, true]);
        expect(await page({'page': 'x', 'perPage': '0'}), [1, 1, 1, 1, 250, true]);
        expect(await page({'page': '99999999999999999999'}), [25, 1, 1, 25, 10, true]);
        expect(await page({'page': '400'}), [0, null, 400, 25, 10, false]);

        final query = await app.post('db/query', {'sql': 'SELECT id, id * 9007199254740993 AS big FROM n'});
        expect([query['rows'].length, query['count'], query['rows'][0]], [200, 250, {'id': 1, 'big': '9007199254740993'}]);
      });
    });

    test('the SQL Runner only reads, unless writing is allowed', () async {
      await withStudio((app) async {
        Db.execute('CREATE TABLE t (a)');
        Db.execute('INSERT INTO t VALUES (1), (2)');
        for (final sql in ['SELECT * FROM t', 'select 1;', 'WITH x AS (SELECT 1) SELECT * FROM x', 'VALUES (1)', 'EXPLAIN SELECT 1', 'PRAGMA table_info(t)', '-- all\nSELECT \'DELETE\' /* it */ FROM t', 'SELECT "update" FROM (SELECT 1 AS "update")']) {
          expect((await app.post('db/query', {'sql': sql}))['type'], 'select', sql);
        }
        for (final (sql, why) in [
          ('DELETE FROM t', 'a read starts with'), ('SELECT 1; DELETE FROM t', 'only one statement'), ('WITH x AS (SELECT 1) DELETE FROM t', 'DELETE is not'), //
          ('PRAGMA user_version = 5', 'would set'), ('PRAGMA writable_schema', 'not one of those'), ("ATTACH 'x' AS y", 'a read starts with'),
          ("SELECT load_extension('x')", 'does more'), ('SELECT /* /* */ 1', 'comment'), ("SELECT 'a", 'quote'), ('SELECT 1\u0000', 'NUL'),
          ('EXPLAIN DELETE FROM t', 'DELETE is not'), ('SELECT\u00a01', 'space'), ('', ''), //
        ]) {
          if (sql.isEmpty) continue;
          final said = await app.refused('db/query', {'sql': sql}, 403);
          expectContains(said, 'Not run, because ');
          expectContains(said, why, sql);
          expectContains(said, '. To run it anyway, enable "Allow write queries"');
        }
        expect(Db.table('t').count(), 2);
        final wrote = await app.post('db/query', {'sql': 'DELETE FROM t WHERE a = 1', 'allowWrite': true});
        expect([wrote['type'], wrote['affected']], ['statement', 1]);
        expect((await app.post('db/query', {'sql': 'SELECT * FROM t', 'allowWrite': true}))['type'], 'select');
        // A read that fails, and one that is stopped, leave the app's connection as it was
        await app.post('db/query', {'sql': 'SELECT nothing FROM t'}, 500);
        SqlGuard.limit = const Duration(milliseconds: 200);
        try {
          expectContains(await app.refused('db/query', {'sql': 'WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM c) SELECT count(*) FROM c'}, 500), 'longer than');
        } finally {
          SqlGuard.limit = const Duration(seconds: 10);
        }
        Db.table('t').insert({'a': 3});
        expect(Db.table('t').count(), 2);
      });
    });

    test('a write in the SQL Runner that is stopped, fails or begins a transaction leaves none open for the app', () async {
      await withStudio((app) async {
        Db.execute('CREATE TABLE t (a INTEGER PRIMARY KEY)');
        Db.table('t').insert({'a': 100});
        final other = SqliteFfiDatabase.open((Db.connection().driver as SqliteDbDriver).path);
        const endless = 'INSERT INTO t WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM c) SELECT i FROM c WHERE i < 0';
        SqlGuard.writeLimit = const Duration(milliseconds: 200);
        try {
          var next = 100;
          for (final (sql, status, why) in [
            ('BEGIN', 422, 'was rolled back'), ('BEGIN IMMEDIATE', 422, 'was rolled back'), ('SAVEPOINT s', 422, 'was rolled back'), //
            (endless, 500, 'longer than'), ('INSERT INTO t VALUES (100)', 500, 'UNIQUE'),
          ]) {
            expectContains(await app.refused('db/query', {'sql': sql, 'allowWrite': true}, status), why, sql);
            // What the app writes next is there for everybody
            Db.table('t').insert({'a': ++next});
            expect(other.select('SELECT count(*) AS n FROM t WHERE a = $next').first['n'], 1, sql);
          }
          // In a transaction of the app's own, nothing is taken back
          Db.transaction(() {
            Db.table('t').insert({'a': 1});
            expect(Db.connection().executeTyped('INSERT INTO t VALUES (2)'), (1, false));
          });
          expect(other.select('SELECT count(*) AS n FROM t WHERE a < 3').first['n'], 2);
        } finally {
          SqlGuard.writeLimit = const Duration(seconds: 30);
          other.close();
        }
      });
    });

    test('other databases read comments and quotes in their own way, and what is unclear is refused', () {
      for (final (dialect, sql) in [
        ('mysql', 'SELECT 1 # x'), ('mysql', 'SELECT 5--1'), ('mysql', r"SELECT 'a\' DELETE'"), ('mysql', 'SELECT /*! SLEEP(9) */ 1'), //
        ('mysql', "SELECT * FROM t INTO OUTFILE '/tmp/x'"), ('mysql', 'SHOW TABLES INTO x'), ('mysql', 'SELECT SLEEP(5)'), ('pgsql', r'SELECT $$a$$'),
        ('pgsql', r'SELECT 1$a$x$a$'), ('pgsql', 'SELECT pg_sleep(5)'), ('pgsql', "SELECT nextval('s')"), ('pgsql', 'SELECT "pg_read_file"(\'x\')'),
        ('pgsql', 'SELECT 1INTO x'), ('sqlsrv', 'EXEC sp_help'), ('sqlsrv', 'SELECT * INTO x FROM t'), ('sqlsrv', 'WAITFOR DELAY 1'), ('mysql', 'SELECT 1 -- a\rDELETE'),
      ]) {
        expectTrue(SqlGuard.problem(sql, dialect) != null, '$dialect: $sql');
      }
      for (final (dialect, sql) in [
        ('mysql', 'SHOW CREATE TABLE t'), ('mysql', 'SELECT `delete` FROM t -- all'), ('mysql', 'DESCRIBE t'), ('pgsql', r'SELECT * FROM t WHERE a = $1'), //
        ('pgsql', "SELECT 'it''s'"), ('sqlsrv', 'SELECT [a]]b] FROM [t]'), ('sqlite', 'SELECT [update] FROM t'), ('sqlite', 'PRAGMA main.table_info("t")'),
      ]) {
        expect(SqlGuard.problem(sql, dialect), null, '$dialect: $sql');
      }
    });

    test('migrations: listed without making a table, run and taken back, also twice', () async {
      Migration one(String name, String table) =>
          Migration(name: name, up: () => Schema.create(table, (t) => t.id()), down: () => Schema.dropIfExists(table));
      await withStudio(setUp: (app) => app.migrations.addAll([one('1_a', 'a'), one('2_b', 'b')]), (app) async {
        final before = await app.get('migrations');
        expect([for (final m in before['migrations']) [m['migration'], m['status'], m['batch'], m['ran_at']]], [['1_a', 'pending', null, null], ['2_b', 'pending', null, null]]);
        expect(Schema.tables(), const [], 'looking makes none');
        expect((await app.post('migrations/run'))['applied'], ['1_a', '2_b']);
        expect((await app.post('migrations/run'))['applied'], const []);
        expect([for (final m in (await app.get('migrations'))['migrations']) [m['status'], m['batch'], m['ran_at'] is String]], [['ran', 1, true], ['ran', 1, true]]);
        app.app.migrations.add(one('3_c', 'c'));
        expect((await app.post('migrations/run'))['applied'], ['3_c']);
        expect((await app.post('migrations/rollback'))['rolledBack'], ['3_c']);
        expect((await app.post('migrations/rollback'))['rolledBack'], ['2_b', '1_a']);
        expect((await app.post('migrations/rollback'))['rolledBack'], const []);
        expect(Schema.hasTable('a'), false);
        // One that fails says so, and those before it stay
        app.app.migrations.add(Migration(name: '4_bad', up: () => Db.execute('CREATE TABLE a (x)'), down: () {}));
        await app.post('migrations/run', null, 500);
        expect([for (final m in (await app.get('migrations'))['migrations']) m['status']], ['ran', 'ran', 'ran', 'pending']);
      });
    });
  });

  group('Studio queue and cache', () {
    test('jobs are shown, worked, retried and removed by the id they have', () async {
      var broken = true;
      await withStudio(setUp: (app) {
        LynQueue.register('mail', (job) {
          job.progress(50, 'half </b> from redis://app:S3cr/et@1@h/0');
          if (broken) throw StateError("no 'post' today");
          return {'sent': 1};
        });
      }, (app) async {
        final empty = await app.get('queue');
        expect([empty['connected'], empty['initialized'], empty['stats']['pending']], [true, false, 0]);
        expect(Schema.tables(), const [], 'looking makes no table');
        final id = LynQueue.dispatch('mail', {'to': 'größe 😀', 'big': 9007199254740993}, queue: 'post', maxAttempts: 1);
        LynQueue.dispatch('mail', {}, queue: 'post', maxAttempts: 1);
        LynQueue.dispatch('mail', {}, queue: 'late', delaySeconds: 600);
        final before = await app.get('queue');
        expect(before['stats'], {'pending': 2, 'delayed': 1, 'reserved': 0, 'failed': 0, 'queues': {'late': 1, 'post': 2}});
        expect(before['jobs'].map((j) => j['id']).contains(id), true);
        expect((await app.post('queue/work', {'queue': 'post', 'maxJobs': '1'}))['processed'], 1);
        expect((await app.post('queue/work', {'queue': 'post'}))['stats']['failed'], 2);
        final after = await app.get('queue');
        final failed = after['failed'].firstWhere((j) => j['id'] == id);
        expect([failed['exception_class'], failed['error_message'], failed['trace'] is String], ['StateError', "Bad state: no 'post' today", true]);
        expect(jsonDecode(failed['payload'])['to'], 'größe 😀');

        for (final wrong in ['x', '${id}x', 0]) {
          await app.post('queue/retry', {'id': wrong}, 404);
          await app.post('queue/forget', {'id': wrong}, 404);
        }
        broken = false;
        final retried = await app.post('queue/retry', {'id': id});
        expect([retried['retried'], retried['jobId'], retried['stats']['pending']], [1, id, 1]);
        await app.post('queue/retry', {'id': id}, 404);
        expect((await app.post('queue/work', {'queue': 'post'}))['processed'], 1);
        final done = (await app.get('queue'))['progress'].firstWhere((j) => j['jobId'] == id);
        expect([done['status'], done['message'], done['result']], ['completed', 'half </b> from redis://••••••••@h/0', {'sent': 1}]);
        expect((await app.post('queue/forget', {'all': true}))['removed'], 1);
        expect((await app.post('queue/forget', {'all': true}))['removed'], 0);
        expect((await app.post('queue/retry', {'all': true}))['retried'], 0);
      });
    });

    test('the cache is listed by its keys, never with values, whichever store it has', () async {
      final folder = Directory.systemTemp.createTempSync('lyn_cache_');
      try {
        for (final store in <CacheStore>[MemoryCacheStore(), FileCacheStore(folder.path)]) {
          await withStudio((app) async {
            LynCache.use(store);
            await LynCache.put("k'</script> 😀", 'top secret', ttlSeconds: 100);
            await LynCache.put('gone', 1, ttlSeconds: 1);
            await Future<void>.delayed(const Duration(milliseconds: 1100));
            final shown = await app.get('cache');
            expect([shown['listed'], shown['error'], shown['entries'].length, shown['entries'][0]['key']], [true, null, 1, "k'</script> 😀"]);
            expectTrue((shown['entries'][0]['expiresAt'] - shown['now'] as num).abs() <= 101 && shown['entries'][0]['bytes'] > 5);
            expectNotContains(jsonEncode(shown), 'top secret');
            expect((await app.post('cache/forget', {'key': "k'</script> 😀"}))['ok'], true);
            expect((await app.post('cache/forget', {'key': "k'</script> 😀"}))['ok'], false);
            for (var i = 0; i < 210; i++) {
              await LynCache.put('n$i', i);
            }
            expect((await app.get('cache'))['entries'].length, 200);
            await app.post('cache/flush');
            expect((await app.get('cache'))['entries'], const []);
          });
        }
        await withStudio((app) async {
          LynCache.use(_Unlisted());
          final unlisted = await app.get('cache');
          expect([for (final k in ['listed', 'entries', 'error']) unlisted[k]], [false, const [], null]);
          LynCache.use(_Unreachable());
          expectContains((await app.get('cache'))['error'] as String, 'no answer');
        });
      } finally {
        folder.deleteSync(recursive: true);
      }
    });
  });

  test('Studio contract :: every action has a shape, and none is left untried', () {
    final named = {..._reads, ..._mutations, ..._calls, 'db/rows'};
    // (lyn-dart has no workflows and no traces)
    expect(Shapes.contract.names.where((n) => !named.contains(n)).toList(), ['workflows', 'workflows/run', 'traces', 'traces/trace', 'traces/clear', 'schema', 'rbac', 'rbac/permissions', 'rbac/roles', 'rbac/groups', 'rbac/inspect']);
  });
}

class _Unlisted implements CacheStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Unreachable extends MemoryCacheStore {
  @override
  List<CacheKey> entries(int limit) => throw const SocketException('no answer');
}
