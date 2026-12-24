/// Edge cases of the shared Studio, the Admin Console and the project format that need the real `lynd serve`, several
/// processes, or a database other than SQLite.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/cli.dart';
import 'harness.dart';
import 'served.dart';
import 'studio_fixture.dart';

class _Late extends Migrator {
  _Late(super.migrations);
  @override
  List<String> applied() => const [];
}

/// A database of another kind: it answers with [answers], and keeps what it was asked.
class _OtherDb implements DbDriver {
  @override
  final String dialect;
  final Object Function(String sql, List<dynamic> params) answers;
  final List<String> asked = [];
  _OtherDb(this.dialect, this.answers);

  @override
  List<Map<String, dynamic>> select(String sql, [List<dynamic> params = const []]) {
    asked.add(sql);
    final answer = answers(sql, params);
    return answer is List<Map<String, dynamic>> ? answer : throw answer;
  }

  @override
  int execute(String sql, [List<dynamic> params = const []]) {
    asked.add(sql);
    return 0;
  }

  @override
  int get lastInsertId => 0;
  @override
  void close() {}
}

Future<(int, String, String)> _run(List<String> args) async {
  final out = StringBuffer(), err = StringBuffer();
  final code = await LynCli.run(args, out: out, err: err);
  return (code, '$out', '$err');
}

Future<void> _inFolder(Map<String, String> files, Future<void> Function(Directory dir) body) async {
  final dir = Directory(Directory.systemTemp.createTempSync('lyn edge ').resolveSymbolicLinksSync());
  try {
    files.forEach((path, text) => File('${dir.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text));
    await body(dir);
  } finally {
    Env.reset();
    dir.deleteSync(recursive: true);
  }
}

/// An address of this computer that isn't a loopback one: who connects to it is a visitor from the network.
Future<String?> _networkAddress() async {
  for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    for (final a in i.addresses) {
      if (!a.isLoopback && !a.isLinkLocal) return a.address;
    }
  }
  return null;
}

const _app = {
  'lyn.json': '{"name":"Edge","database":"database/app.sqlite","admin":true}',
  'ui/pages/index.lynd': 'LynNode Index() => (<p>Home</p>);\n',
  'app/boot.dart': """
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) {
  if (Schema.hasTable('users')) return;
  Schema.create('users', (t) { t.id(); t.string('email'); t.string('role'); });
  Db.table('users').insert({'email': 'ada@example.com', 'role': 'admin'});
}
""",
};

void registerEdgeCaseTests() {
  test('Lyn\'s own folder is found from a script and a folder elsewhere, as in the isolate that runs an app', () async {
    await _inFolder({'a.dart': "import 'package:lyn_dart/src/project.dart';\nvoid main() => print(LynProject.lynDartPackageRoot());\n"}, (dir) async {
      final here = Directory.current.resolveSymbolicLinksSync();
      final res = Process.runSync(Platform.resolvedExecutable, ['--packages=$here/.dart_tool/package_config.json', '${dir.path}/a.dart'],
          workingDirectory: dir.path, environment: {...Platform.environment}..remove('LYN_DART_HOME'), includeParentEnvironment: false);
      expect([res.exitCode, Directory('${res.stdout}'.trim()).resolveSymbolicLinksSync()], [0, here], '${res.stderr}');
    });
  });

  group('lynd serve, from elsewhere', () {
    test('Studio, hot reload, the console and its quick sign-in are for this computer, whatever a tunnel sends', () async {
      await _inFolder(_app, (dir) async {
        final served = await Served.start(dir, await freePort(), args: ['--host', '0.0.0.0']);
        try {
          await served.until('running at', seconds: 60);
          final here = 'Host: localhost:${served.port}';
          final accounts = utf8.encode('{"id":1}'), sql = utf8.encode('{"sql":"SELECT 1 AS a"}');
          List<String> page(String path, [List<String> more = const []]) => ['GET $path HTTP/1.1', here, ...more];
          List<String> call(String path, String header, [List<String> more = const []]) =>
              ['POST $path HTTP/1.1', here, '$header: 1', 'Content-Type: application/json', ...more];
          final query = call('/_lyn/studio/api/db/query', 'X-Lyn-Studio'), signIn = call('/_lyn/admin/api/dev-login', 'X-Lyn-Admin');

          expect((await served.raw(page('/_lyn/studio'))).$1, 200);
          expect((await served.raw(query, body: sql)).$1, 200);
          expect((await served.raw(page('/_lyn/hmr?poll=1'))).$1, 200);
          Future<String> quickSignIn() async {
            final (status, answer) = await served.raw(signIn, body: accounts);
            expect(status, 200, answer);
            return RegExp(r'set-cookie: (lyn_session=[^;]+)', caseSensitive: false).firstMatch(answer)![1]!;
          }

          Future<int> schema(String cookie, [List<String> more = const []]) async =>
              (await served.raw(page('/_lyn/admin/api/schema', ['X-Lyn-Admin: 1', 'Cookie: $cookie', ...more]))).$1;

          final cookie = await quickSignIn();
          // A proxy that only names this computer is one of this computer
          expect((await served.raw(page('/_lyn/studio', ['X-Forwarded-For: 127.0.0.1, ::1']))).$1, 200);
          for (final passedOn in [
            ['X-Forwarded-For: 203.0.113.9'],
            ['x_forwarded_for: 203.0.113.9'],
            ['X.Forwarded.For: 203.0.113.9'],
            ['X-Forwarded-For: 127.0.0.1', 'X-Forwarded-For: 203.0.113.9'],
            ['X-Forwarded-For: 203.0.113.9', 'X-Forwarded-For: 127.0.0.1'],
            ['X-Real-IP: 203.0.113.9'],
            ['CF-Connecting-IP: 2001:db8::9'],
            ['True-Client-IP: 203.0.113.9'],
            ['X-Client-IP: 203.0.113.9'],
            ['X-Cluster-Client-IP: 203.0.113.9'],
            ['Fly-Client-IP: 203.0.113.9'],
            ['X-Original-Forwarded-For: 203.0.113.9'],
            ['Forwarded: for="127.0.0.1:, for=203.0.113.9'],
            ['X-Forwarded-Host: dev.example'],
            ['X-Forwarded-For: unknown'],
          ]) {
            for (final (lines, body) in [(page('/_lyn/studio'), const <int>[]), (query, sql), (page('/_lyn/hmr?poll=1'), const <int>[]), (signIn, accounts)]) {
              expect((await served.raw([...lines, ...passedOn], body: body)).$1, 403, '${lines.first} with $passedOn');
            }
            // The session of a quick sign-in, taken along
            expect(await schema(cookie, passedOn), 403, '$passedOn');
            expect(await schema(cookie), 200);
          }

          for (final host in ['dev.example', 'localhost.evil.example', '127.0.0.1.evil.example', 'localhost:80@evil.example', '\u00e4\u00ff', 'a\u0001b', '']) {
            final (status, answer) = await served.raw(['GET /_lyn/studio/api/overview HTTP/1.1', 'Host: $host']);
            // (without a name nothing was rebound; what isn't HTTP the server refuses itself)
            expectTrue(host.isEmpty ? status == 200 || status == 400 : status == 403 || status == 400, 'Host "$host": $status $answer');
          }
          for (final site in ['cross-site', 'same-site\u00ff', 'x']) {
            expectTrue(const [400, 403].contains((await served.raw(page('/_lyn/studio', ['Sec-Fetch-Site: $site']))).$1), site);
          }
          for (final origin in ['https://evil.example', 'http://localhost', '\u00e4\u00ff']) {
            expectTrue(const [400, 403].contains((await served.raw([...query, 'Origin: $origin'], body: sql)).$1), origin);
          }

          // Another computer of the network: it connects to the address there, and may write what it likes
          final network = await _networkAddress();
          if (network == null) return print('  (no network here: visitors from another computer not tried)');
          expect((await served.raw(page('/'), host: network)).$1, 200, 'the app itself is there for them');
          for (final more in [<String>[], ['X-Forwarded-For: 127.0.0.1'], ['Forwarded: for=127.0.0.1;host=localhost']]) {
            for (final (lines, body) in [(page('/_lyn/studio'), const <int>[]), (query, sql), (page('/_lyn/hmr?poll=1'), const <int>[]), (signIn, accounts)]) {
              expect((await served.raw([...lines, ...more], host: network, body: body)).$1, 403, '${lines.first} from $network with $more');
            }
          }
        } finally {
          await served.stop();
        }
      });
    });

    test('a body that is too large gets 413, and the server goes on', () async {
      await _inFolder(_app, (dir) async {
        final served = await Served.start(dir, await freePort());
        try {
          await served.until('running at', seconds: 60);
          final big = Uint8List(LynRequest.maxUploadBytes + 1); // (one byte more than is taken)
          for (final (path, header) in [('/_lyn/studio/api/db/query', 'X-Lyn-Studio'), ('/_lyn/admin/api/login', 'X-Lyn-Admin')]) {
            final (status, _) = await served.raw(['POST $path HTTP/1.1', 'Host: localhost:${served.port}', '$header: 1'], body: big);
            expect(status, 413, path);
          }
          expect((await served.get('/')).$1, 200);
        } finally {
          await served.stop();
        }
      });
    });

    test('in production there is no Studio, no hot reload and no quick sign-in', () async {
      await _inFolder(_app, (dir) async {
        final served = await Served.start(dir, await freePort(), env: {'APP_ENV': 'production', 'APP_KEY': 'k' * 32, 'LYN_ADMIN_PASSWORD': 'correct horse'});
        try {
          await served.until('running at', seconds: 60);
          expectNotContains('${served.output}', 'Lyn Studio');
          for (final path in ['/_lyn/studio', '/_lyn/studio/api/overview', '/_lyn/hmr']) {
            expect((await served.get(path)).$1, 404, path);
          }
          final (status, page) = await served.get('/_lyn/admin');
          expect(status, 200);
          expectNotContains(page, 'ada@example.com');
          final here = ['Host: localhost:${served.port}', 'X-Lyn-Admin: 1', 'Content-Type: application/json'];
          expect((await served.raw(['GET /_lyn/admin/api/schema HTTP/1.1', ...here])).$1, 401);
          expect((await served.raw(['POST /_lyn/admin/api/dev-login HTTP/1.1', ...here], body: utf8.encode('{"id":1}'))).$1, 403);
          expect((await served.raw(['POST /_lyn/admin/api/login HTTP/1.1', ...here], body: utf8.encode('{"username":"admin","password":"correct horse"}'))).$1, 200);
        } finally {
          await served.stop();
        }
      });
    });
  });

  group('Several at once', () {
    test('lynd migrate in several processes applies each migration once', () async {
      await _inFolder({
        'lyn.json': '{"database":"database/app.sqlite"}',
        for (var i = 1; i <= 3; i++)
          'database/migrations/00${i}_t$i.dart': "import 'package:lyn_dart/lyn_dart.dart';\n"
              "final migration = Migration(name: '00${i}_t$i', up: () => Schema.create('t$i', (t) => t.id()), down: () => Schema.dropIfExists('t$i'));\n",
        'ui/pages/index.lynd': 'LynNode Index() => (<p>Home</p>);\n',
      }, (dir) async {
        final all = await Future.wait([for (var i = 0; i < 3; i++) Process.run('bin/lynd', ['migrate', '--dir', dir.path])]);
        for (final r in all) {
          expect(r.exitCode, 0, '${r.stdout}${r.stderr}');
        }
        final said = all.map((r) => '${r.stdout}').join();
        for (var i = 1; i <= 3; i++) {
          expect('Migrated 00${i}_t$i'.allMatches(said).length, 1, said);
        }
        final status = await Process.run('bin/lynd', ['migrate:status', '--dir', dir.path]);
        expect('applied'.allMatches('${status.stdout}').length, 3, '${status.stdout}');
        expect(Directory('${dir.path}/.lyn-cache/gen').listSync(), const [], 'each removes the code it made');
      });
    });
  });

  group('A migration that another process was faster with', () {
    test('isn\'t applied or undone a second time', () {
      Db.connect('sqlite::memory:');
      try {
        var ups = 0, downs = 0;
        final all = [Migration(name: 'one', up: () => ups++, down: () => downs++)];
        expect(Migrator(all).run(), ['one']);
        // It looked before the other one was done
        expect(_Late(all).run(), const <String>[]);
        expect([ups, Migrator(all).applied()], [1, ['one']]);
        expect([Migrator(all).rollback(), Migrator(all).rollback(), downs], [['one'], const <String>[], 1]);
      } finally {
        Db.disconnectAll();
      }
    });
  });

  group('Databases other than SQLite', () {
    test('columns with their keys, from the catalog that a reader sees too', () async {
      for (final (dialect, catalog, yes, no) in [('pgsql', 'pg_index', true, false), ('mysql', 'information_schema.columns', 1, 0), ('sqlsrv', 'KEY_COLUMN_USAGE', '1', '0'), ('pgsql', 'pg_attribute', 't', 'f')]) {
        final db = _OtherDb(dialect, (sql, params) => [
              {'name': 'id', 'type': 'integer', 'nullable': no, 'default_value': null, 'pk': yes},
              {'name': 'note', 'type': 'text', 'nullable': yes, 'default_value': "'x'", 'pk': no},
            ]);
        Db.connectDriver(db);
        try {
          expect([for (final c in Schema.describe('Order-items')) [c.name, c.type, c.nullable, c.defaultValue, c.primaryKey]],
              [['id', 'integer', false, null, true], ['note', 'text', true, "'x'", false]], dialect);
          expect([for (final c in Schema.columns('notes')) c['name']], ['id', 'note']);
          expectContains(db.asked.first, catalog);
          expectNotContains(dialect == 'pgsql' ? db.asked.first : '', 'information_schema');
        } finally {
          Db.disconnectAll();
        }
      }
    });

    test('a boolean\'s default is written as the database takes it', () {
      for (final (dialect, on, off) in [('pgsql', 'DEFAULT TRUE', 'DEFAULT FALSE'), ('mysql', 'DEFAULT 1', 'DEFAULT 0'), ('sqlite', 'DEFAULT 1', 'DEFAULT 0')]) {
        final db = _OtherDb(dialect, (sql, params) => <Map<String, dynamic>>[]);
        Db.connectDriver(db);
        try {
          Schema.create('t', (t) {
            t.boolean('a').defaultValue(true);
            t.boolean('b').defaultValue(false);
          });
          final made = db.asked.firstWhere((q) => q.startsWith('CREATE TABLE'));
          expect([made.contains(on), made.contains(off)], [true, true], '$dialect: $made');
        } finally {
          Db.disconnectAll();
        }
      }
    });

    test('Studio: a table that may not be read doesn\'t hide the others, and reading leaves nothing read-only', () async {
      await withStudio(database: false, (app) async {
        final db = _OtherDb('pgsql', (sql, params) {
          if (sql.contains('information_schema.tables')) return [{'name': 'closed'}, {'name': 'open'}];
          if (sql.contains('pg_attribute')) return params.first == 'open' ? [{'name': 'id', 'type': 'integer', 'nullable': 'f', 'default_value': null, 'pk': 't'}] : StateError('permission denied for table closed');
          if (sql.contains('boom')) return StateError('no such column');
          if (RegExp('count', caseSensitive: false).hasMatch(sql)) return [for (final k in ['c', 'n', 'count', 'total', 'aggregate']) {k: 3}].take(1).map((m) => {...m, 'n': 3, 'count': 3, 'aggregate': 3, 'total': 3}).toList();
          return [for (var i = 1; i <= 3; i++) {'id': i, 'at': DateTime.utc(2026, 1, i), 'took': const Duration(seconds: 1)}];
        });
        Db.connectDriver(db);
        final tables = (await app.get('db/tables'))['tables'] as List;
        expect([for (final t in tables) [t['name'], (t['columns'] as List).length, t['error'] is String]], [['closed', 0, true], ['open', 1, false]]);
        expect((await app.get('db/rows', query: {'table': 'closed'}, status: 500))['error'], 'permission denied for table closed');

        db.asked.clear();
        final read = await app.post('db/query', {'sql': 'SELECT id FROM open'});
        expect([read['count'], read['rows'][0]], [3, {'id': 1, 'at': '2026-01-01T00:00:00.000Z', 'took': '0:00:01.000000'}]);
        expect(db.asked, ['BEGIN', 'SET TRANSACTION READ ONLY', 'SELECT id FROM open', 'ROLLBACK']);
        db.asked.clear();
        expectContains(await app.refused('db/query', {'sql': 'SELECT boom FROM open'}, 500), 'no such column');
        expect(db.asked.last, 'ROLLBACK', 'also when the statement fails');
        db.asked.clear();
        await app.post('db/query', {'sql': 'BEGIN', 'allowWrite': true});
        expect(db.asked, ['BEGIN', 'ROLLBACK'], 'what somebody typed leaves no transaction to the app');
      });
      await withStudio(database: false, (app) async {
        final db = _OtherDb('sqlsrv', (sql, params) => sql.contains('INFORMATION_SCHEMA')
            ? [{'name': 'a]b', 'type': 'int', 'nullable': 0, 'default_value': null, 'pk': 1}]
            : [{'a]b': 1, 'n': 1, 'count': 1, 'aggregate': 1}]);
        Db.connectDriver(db);
        await app.get('db/rows', query: {'table': 'a]b', 'page': '2', 'perPage': '10'});
        expectTrue(db.asked.contains('SELECT * FROM [a]]b] ORDER BY [a]]b] OFFSET 10 ROWS FETCH NEXT 10 ROWS ONLY'), db.asked.join('\n'));
      });
      final mysql = _OtherDb('mysql', (sql, params) => [for (var i = 0; i < 5; i++) {'id': i}]);
      try {
        final read = Db.connectDriver(mysql).readOnly('SELECT id FROM t', keep: 2);
        expect([read.rows.length, read.count, mysql.asked], [2, 5, ['SET TRANSACTION READ ONLY', 'BEGIN', 'SELECT id FROM t', 'ROLLBACK']]);
        expect(Schema.tables().length, 5);
        expectContains(mysql.asked.last, 'DATABASE()');
      } finally {
        Db.disconnectAll();
      }
    });
  });

  group('Values that must survive', () {
    test('a queued mail\'s attachment of any bytes, through the jobs table', () async {
      await withStudio((app) async {
        final sent = Mailer.fake();
        final bytes = Uint8List.fromList([for (var i = 0; i < 256; i++) i, 0, 13, 10, 0xff]);
        Mailer.queue(MailMessage()
          ..from('a@example.com')
          ..to('b@example.com')
          ..subject('Größe 😀')
          ..text('hi')
          ..attach('Bild "1".png', bytes)
          ..attach('empty.bin', const []));
        expect(sent.messages, const []);
        expect(((await app.get('queue'))['jobs'] as List).length, 1, 'the job is in the database');
        await LynQueue.work();
        final mail = sent.messages.single;
        expect([for (final a in mail.attachments) [a.name, a.contentType, a.bytes]],
            [['Bild "1".png', 'image/png', bytes], ['empty.bin', 'application/octet-stream', const <int>[]]]);
        Mailer.reset();
      });
    });

    test('a job that another worker takes between the look and the claim isn\'t taken twice', () async {
      await withStudio((app) async {
        final ran = <Object?>[];
        LynQueue.register('contested', (job) async => ran.add(job.payload['n']));
        int one(String sql, [List<Object?> values = const []]) => Db.execute(sql, values);
        const take = "UPDATE _lyn_jobs SET status = 'running', attempts = attempts + 1, claimed_at = ? WHERE job_id = ?";
        LynQueue.ensureTables();
        final now = DateTime.now().millisecondsSinceEpoch;
        // The jobs that run when [others] comes right after each time that a job was read to be claimed
        Future<List<Object?>> claims(int jobs, String status, void Function(String id) others) async {
          Db.execute('DELETE FROM ${LynQueue.jobsTable}');
          ran.clear();
          for (var n = 1; n <= jobs; n++) {
            LynQueue.dispatch('contested', {'n': n});
          }
          if (status == 'running') one("UPDATE _lyn_jobs SET status = 'running', attempts = 1, claimed_at = 5");
          var inside = false;
          void hook(String sql, List<dynamic> bindings, double ms) {
            if (inside || !sql.startsWith('SELECT') || !sql.contains('lyn_jobs') || !bindings.contains(status) || !sql.contains(status == 'pending' ? 'available_at' : 'claimed_at')) return;
            inside = true;
            final found = Db.select("SELECT job_id FROM _lyn_jobs WHERE status = ? ORDER BY id LIMIT 1", [status]);
            if (found.isNotEmpty) others('${found.first['job_id']}');
            inside = false;
          }

          Db.onQuery(hook);
          try {
            await LynQueue.work();
          } finally {
            Db.offQuery(hook);
          }
          return List.of(ran);
        }

        List<Object?> rows() => [for (final r in Db.select('SELECT status, attempts FROM _lyn_jobs ORDER BY id')) '${r['status']} ${r['attempts']}'];
        expect(await claims(2, 'pending', (_) {}), [1, 2]);
        expect(await claims(1, 'pending', (id) => one(take, [now, id])), const [], 'the only one');
        expect(rows(), ['running 1']);
        var first = true;
        final second = await claims(3, 'pending', (id) {
          if (first) one(take, [now, id]);
          first = false;
        });
        expect(second, [2, 3], 'the first one: those behind it run');
        expect(rows(), ['running 1', 'completed 1', 'completed 1']);
        expect(await claims(3, 'pending', (id) => one(take, [now, id])), const [], 'every time');
        expect(rows(), ['running 1', 'running 1', 'running 1']);
        expect(await claims(1, 'pending', (id) => one('UPDATE _lyn_jobs SET available_at = ? WHERE job_id = ?', [now + 60000, id])), const [], 'put off');
        expect(await claims(1, 'pending', (id) => one('DELETE FROM _lyn_jobs WHERE job_id = ?', [id])), const [], 'gone');
        // One whose worker died, taken over by another in between, isn't put back
        expect(await claims(1, 'running', (id) => one(take, [now, id])), const []);
        expect(rows(), ['running 2']);
        expect(await claims(1, 'running', (_) {}), [1]);
        expect(rows(), ['completed 2']);
      });
    });

    test('the memory of a cache may hold what isn\'t JSON; a page still shows its size', () async {
      final store = MemoryCacheStore();
      store.put('when', DateTime.utc(2026, 1, 1));
      expect([for (final e in await store.entries(5)) [e.key, e.bytes]], [['when', '${DateTime.utc(2026, 1, 1)}'.length]]);
    });

    test('settings: a copy keeps what it isn\'t given', () async {
      await _inFolder({'lyn.json': '{"name":"A","sources":["ui","more"],"components":"parts","database":"x.sqlite","port":9000,"storage":"files","public":"web","services":{"a":"http://x"},"pages":"screens"}'}, (dir) async {
        final config = LynConfig.load(dir.path);
        List<Object?> all(LynConfig c) => [
              c.root, c.sourceDirs, c.uiDir, c.pagesDir, c.componentsDir, c.publicDir, c.storageDir, c.databaseFile, c.migrationsDir, //
              c.bootstrap, c.port, c.services, c.problems, c.renamed,
            ];
        final copy = config.copyWith(name: 'B', cacheDir: '/tmp/c', dev: true, admin: true, studio: true, navigation: 'mpa');
        expect(all(copy), all(config));
        expect([copy.name, copy.cacheDir, copy.dev, copy.admin, copy.studio, copy.navigation], ['B', '/tmp/c', true, true, true, 'mpa']);
        final same = config.copyWith();
        expect([same.name, same.cacheDir, same.dev, same.admin, same.studio, same.navigation], [config.name, config.cacheDir, false, false, false, 'spa']);
      });
    });

    test('an answer from elsewhere that is larger than expected is dropped', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((r) => r.response
        ..add(Uint8List(5000))
        ..close());
      try {
        final url = 'http://127.0.0.1:${server.port}/';
        expect((await Outbound.send('GET', url)).bodyBytes.length, 5000);
        expect((await Outbound.send('GET', url, maxBytes: 5000)).bodyBytes.length, 5000);
        expectContains('${await expectThrowsAsync<Exception>(() => Outbound.send('GET', url, maxBytes: 4999))}', 'more than 4999 bytes');
      } finally {
        await server.close(force: true);
      }
    });
  });

  group('Generators and their commands', () {
    test('make:crud, ui:crud, ui:export and ui:install, and what they refuse', () async {
      await _inFolder({'lyn.json': '{"pages":"ui/screens","components":"ui/parts"}'}, (dir) async {
        final here = ['--dir', dir.path];
        final (made, out, _) = await _run(['make:crud', 'Tea', 'title', 'price:float', '--virtual', '--public', ...here]);
        expect(made, 0);
        expectContains(out, '${dir.path}/ui/screens/teas.lynd');
        expectContains(out, 'Then open http://127.0.0.1:8080/teas');
        expectContains(out, 'Everyone can open it and change the rows');
        expect(Directory('${dir.path}/database/migrations').listSync().length, 1);
        expectContains((await _run(['make:crud', ...here])).$3, 'Usage: lynd make:crud');
        expectContains((await _run(['make:crud', 'Tea', 'id', ...here])).$3, 'come by themselves');

        expect((await _run(['ui:crud', 'Cup', 'size', ...here])).$1, 0);
        final (again, _, said) = await _run(['ui:crud', 'Cup', 'size', ...here]);
        expect(again, 1);
        expectContains(said, 'exists already');
        expect((await _run(['ui:crud', 'Cup', ...here, '--force'])).$1, 0);

        final box = File('${dir.path}/ui/parts/Box.lynd')..createSync(recursive: true);
        box.writeAsStringSync('LynNode Box() => (<Lid />);\n');
        File('${dir.path}/ui/parts/Lid.lynd').writeAsStringSync('LynNode Lid() => (<i>lid</i>);\n');
        final (exported, bundle, _) = await _run(['ui:export', box.path]);
        expect(exported, 0);
        expect([jsonDecode(bundle)['schema'], jsonDecode(bundle)['requires']], ['lyn-ui/v1', ['Lid']]);
        final file = File('${dir.path}/box.json')..writeAsStringSync(bundle);
        expectContains((await _run(['ui:install', file.path, ...here])).$3, 'Box.lynd');
        box.deleteSync();
        expect((await _run(['ui:install', file.path, ...here])).$1, 0);
        expect(box.readAsStringSync(), 'LynNode Box() => (<Lid />);\n');
        expect((await _run(['ui:install'])).$1, 1);
        // Outside a project only the component itself is looked at
        final alone = Directory('${dir.path}/alone')..createSync();
        expect(UiKit.install(jsonEncode({'schema': 'lyn-ui/v1', 'name': 'A', 'source': 'LynNode A() => (<p>a</p>);'}), alone.path), '${alone.path}/A.lynd');
        expectContains(expectThrows<ArgumentError>(() => UiKit.install(jsonEncode({'schema': 'lyn-ui/v1', 'name': 'B', 'source': 'LynNode B() => (<p>'}), alone.path)).message as String, 'line 1');
      });
    });

    test('serve and build say what is wrong before they start', () async {
      await _inFolder({'lyn.json': '{}'}, (dir) async {
        for (final port in ['x', '65536', '-1', '99999999999']) {
          final (code, _, err) = await _run(['serve', dir.path, '--port=$port']);
          expect([code, err], [1, '--port takes a number from 0 to 65535 (0: any free one).\n'], port);
        }
        final (code, _, err) = await _run(['build', dir.path, '--exe']);
        expect([code, err], [1, 'There are no .lynd files in ${dir.path}/ui.\n']);
      });
    });

    test('a transaction inside another one is in the words of its database, and undone alone', () async {
      for (final (dialect, save, keep, undo) in [
        ('mysql', 'SAVEPOINT lyn_sp_1', 'RELEASE SAVEPOINT lyn_sp_1', 'ROLLBACK TO SAVEPOINT lyn_sp_1'),
        ('sqlsrv', 'SAVE TRANSACTION lyn_sp_1', null, 'ROLLBACK TRANSACTION lyn_sp_1'),
      ]) {
        final db = _OtherDb(dialect, (sql, params) => <Map<String, dynamic>>[]);
        final c = DbConnection(db);
        final begin = dialect == 'sqlsrv' ? 'BEGIN TRANSACTION' : 'BEGIN';
        c.transaction(() {
          c.transaction(() => c.execute('one'));
          expectThrows<StateError>(() => c.transaction(() {
                c.execute('two');
                throw StateError('no');
              }));
        });
        final asked = [begin, save, 'one', if (keep != null) keep, save, 'two', undo, 'COMMIT'];
        expect(db.asked, asked, dialect);
        db.asked.clear();
        await c.transactionAsync(() async {
          await c.transactionAsync(() async => c.execute('one'));
          await expectThrowsAsync<StateError>(() => c.transactionAsync(() async {
                c.execute('two');
                throw StateError('no');
              }));
        });
        expect(db.asked, asked, '$dialect, awaited');
      }
    });
  });
}
