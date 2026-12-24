/// Files that are damaged, replaced or can't be read, a database that is away, and requests that end too early: what was
/// written isn't lost without a word, and nothing opens because of them.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';
import 'studio_fixture.dart';

const _garbage = 'this is a text, and longer than the header of a database file has to be. ';

void _inFolder(void Function(String dir) body) {
  final dir = Directory.systemTemp.createTempSync('lyn_broken_');
  try {
    body(dir.path);
  } finally {
    Db.disconnectAll();
    Env.reset();
    dir.deleteSync(recursive: true);
  }
}

void _remove(String database) {
  for (final e in const ['', '-wal', '-shm']) {
    if (File('$database$e').existsSync()) File('$database$e').deleteSync();
  }
}

/// A database with the table `notes`, and [names] in it.
void _make(String path, List<String> names) {
  final other = DbConnection(SqliteDbDriver(path));
  other.execute('CREATE TABLE notes (name TEXT)');
  for (final name in names) {
    other.execute('INSERT INTO notes VALUES (?)', [name]);
  }
  other.close();
}

List<Object?> _names(String path) {
  final other = DbConnection(SqliteDbDriver(path));
  try {
    return [for (final row in other.select('SELECT name FROM notes ORDER BY name')) row['name']];
  } finally {
    other.close();
  }
}

/// Runs [body] and gives what went to the log.
Future<List<String>> _logged(Future<void> Function() body) async {
  final log = <String>[];
  ErrorLog.handler = (where, e, stack) => log.add('$where: $e');
  try {
    await body();
  } finally {
    ErrorLog.handler = null;
  }
  return log;
}

void registerBrokenFilesTests() {
  group('A database file that changes while the app runs', () {
    test('was replaced: the new one is read and written; deleted: an error, and no empty one in its place', () {
      _inFolder((dir) {
        final path = '$dir/app.sqlite';
        _make(path, ['old']);
        Db.connect(path);
        void add(String name) => Db.table('notes').insert({'name': name});
        add('before');

        _make('$path.new', ['new']);
        _remove(path);
        File('$path.new').renameSync(path);
        add('after');
        expect(_names(path), ['after', 'new']);
        expect(Db.table('notes').count(), 2);

        _remove(path);
        for (final use in <void Function()>[() => add('lost'), () => Db.table('notes').count(), () => Db.transaction(() => add('lost'))]) {
          expectContains(expectThrows<StateError>(use).message, 'is gone');
        }
        expect(File(path).existsSync(), false);
        _make(path, []);
        add('again');
        expect(_names(path), ['again']);
      });
    });

    test('is replaced during a transaction: that one fails, and the next goes to the new file', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_broken_');
      try {
        final path = '${dir.path}/app.sqlite';
        _make(path, []);
        Db.connect(path);
        void replace() {
          _remove(path);
          _make(path, []);
        }

        expectThrows<StateError>(() => Db.transaction(() {
              Db.table('notes').insert({'name': 'lost'});
              replace();
            }));
        await expectThrowsAsync<StateError>(() => Db.transactionAsync(() async {
              Db.table('notes').insert({'name': 'lost'});
              replace();
            }));
        Db.transaction(() => Db.table('notes').insert({'name': 'one'}));
        await Db.transactionAsync(() async => Db.table('notes').insert({'name': 'two'}));
        expect(_names(path), ['one', 'two']);
      } finally {
        Db.disconnectAll();
        dir.deleteSync(recursive: true);
      }
    });

    test('was damaged: errors until it is right again, without a restart', () {
      _inFolder((dir) {
        final path = '$dir/app.sqlite';
        _make('$path.good', ['kept']);
        File(path).writeAsStringSync(_garbage * 100);
        Db.connect(path);
        for (var i = 0; i < 2; i++) {
          expectContains(expectThrows<StateError>(() => Db.table('notes').count()).message, 'not a database');
        }
        File(path).writeAsBytesSync(File('$path.good').readAsBytesSync());
        expect(Db.table('notes').count(), 1);
      });
    });

    test('has no tables of Lyn: jobs and sessions make theirs again, also after a transaction that was undone', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_broken_');
      try {
        LynQueue.reset();
        final path = '${dir.path}/app.sqlite';
        Db.connect(path);
        expectThrows<StateError>(() => Db.transaction(() {
              LynQueue.dispatch('tea', {});
              throw StateError('undone');
            }));
        LynQueue.dispatch('tea', {});
        final sessions = DatabaseSessions();
        await sessions.create('a' * 64, {'n': 1}, 60);
        _remove(path);
        _make(path, []);
        LynQueue.dispatch('tea', {});
        expect(await sessions.load('a' * 64), null);
        await sessions.create('b' * 64, {'n': 2}, 60);
        expect([LynQueue.stats()['total'], await sessions.load('b' * 64)], [1, {'n': 2}]);
      } finally {
        LynQueue.reset();
        Db.disconnectAll();
        dir.deleteSync(recursive: true);
      }
    });
  });

  test('sessions in a database that is away at the start are kept there once it is back', () async {
    var isDown = true;
    Db.register('default', () => isDown ? throw StateError('away') : DbConnection(SqliteDbDriver(':memory:')), isDefault: true);
    try {
      late DatabaseSessions sessions;
      expect((await _logged(() async => sessions = DatabaseSessions())).length, 1);
      isDown = false;
      await sessions.create('a' * 64, {'n': 1}, 60);
      expect(await sessions.load('a' * 64), {'n': 1});
    } finally {
      Db.disconnectAll();
    }
  });

  test('a job whose payload can\'t be read fails, keeps what it had, and doesn\'t hold up those behind it', () async {
    for (final payload in ['{broken', '[1]', 'null', '']) {
      LynQueue.reset();
      Db.connect(':memory:');
      try {
        final ran = <Object?>[];
        LynQueue.register('tea', (job) async => ran.add(job.payload['cup']));
        final bad = LynQueue.dispatch('tea', {'cup': 1}, maxAttempts: 1);
        Db.table(LynQueue.jobsTable).where('job_id', bad).update({'payload': payload});
        LynQueue.dispatch('tea', {'cup': 2});
        final log = await _logged(() async => expect(await LynQueue.work(), 2, payload));
        expect([ran, log.length], [[2], 1], payload);
        final failed = LynQueue.failures().single;
        expect([failed['id'], failed['attempts'], failed['message']], [bad, 1, 'The job failed']);
        expectContains('${failed['error']}', "payload can't be read");
        expect(Db.table(LynQueue.jobsTable).where('job_id', bad).first()!['payload'], payload);
        expect(LynQueue.stats()['completed'], 1);
      } finally {
        LynQueue.reset();
        Db.disconnectAll();
      }
    }
  });

  test('queue:work --watch goes on after the database was away; one that isn\'t there at the start ends it', () async {
    final dir = Directory.systemTemp.createTempSync('lyn_broken_');
    final file = File('${dir.path}/w.sqlite');
    Db.register('default', () => DbConnection(SqliteDbDriver(file.path)), isDefault: true);
    LynQueue.reset();
    try {
      final ran = <Object?>[], errors = <String>[];
      LynQueue.register('tea', (job) async => ran.add(job.payload['cup']));
      LynQueue.dispatch('tea', {'cup': 1});
      void away(bool isAway) => File('${file.path}${isAway ? '' : '.away'}').renameSync('${file.path}${isAway ? '.away' : ''}');
      ErrorLog.handler = (where, error, stack) {
        errors.add('$error');
        away(false);
        LynQueue.dispatch('tea', {'cup': 2});
      };
      // (what `out` throws ends the endless command)
      await runAppTask(LynApp(), ['queue:work', '--watch'], err: (_) {}, out: (line) {
        if (!line.startsWith('Processed')) return;
        if (ran.length == 2) throw StateError('enough');
        away(true);
      });
      expect(ran, [1, 2]);
      expect([for (final e in errors) e.contains('is gone')], [true]);

      away(true);
      final said = <String>[];
      expect(await runAppTask(LynApp(), ['queue:work', '--watch'], err: said.add, out: (_) {}), 1);
      expect([said.single.contains('is gone'), errors.length], [true, 1]);
    } finally {
      ErrorLog.handler = null;
      LynQueue.reset();
      Db.disconnectAll();
      dir.deleteSync(recursive: true);
    }
  });

  test('a .env that is there and can\'t be read is an error, and means production from then on', () {
    if (Platform.isWindows || Process.runSync('id', ['-u']).stdout.toString().trim() == '0') return; // (root reads everything)
    if (Platform.environment['APP_ENV'] != null || Platform.environment['LYN_ENV'] != null) return;
    _inFolder((dir) {
      final file = File('$dir/.env')..writeAsStringSync('APP_ENV=production\n');
      void fails(String what) {
        Env.reset();
        expect(Env.isProduction(), false);
        expectThrows<FileSystemException>(() => Env.load(dir), what);
        expect(Env.isProduction(), true, what);
        expect(Env.get('APP_ENV'), null);
      }

      void chmod(String mode, String path) => Process.runSync('chmod', [mode, path]);
      chmod('000', file.path);
      fails('the file');
      chmod('600', file.path);
      chmod('000', dir);
      try {
        fails('its folder');
      } finally {
        chmod('700', dir);
      }
      file.deleteSync();
      Directory(file.path).createSync();
      fails('a folder by that name');
      Directory(file.path).deleteSync();
      Link(file.path).createSync('$dir/nowhere');
      fails('a link to nothing');
      Link(file.path).deleteSync();

      file.writeAsStringSync('APP_ENV=local\n');
      Env.load(dir);
      expect(Env.isProduction(), false);
      Env.reset();
      file.deleteSync();
      Env.load(dir);
      expect(Env.isProduction(), false, 'no file is no error');
    });
  });

  group('The console with a rule of the app that needs the database', () {
    Future<void> check(void Function(LynApp app) admin, int api, String reason, {Map<String, dynamic>? user}) async {
      final log = await _logged(() => withStudio(database: false, config: {'name': 'Tea'}, setUp: (app) {
            RateLimiter.reset();
            app.rpc.registerFn('listOrders', (args, named, req) async => const [], admin: const AdminAnn());
            admin(app);
          }, (app) async {
            Db.register('default', () => throw StateError("can't open mysql://app:S3cr/et@1@db.example/x"), isDefault: true, dialect: 'mysql');
            if (user != null) app.tester.actingAs(user);
            for (final from in ['127.0.0.1', '192.0.2.7']) {
              final page = await app.tester.request('GET', '/_lyn/admin', headers: const {'host': 'localhost:8080'}, remoteAddr: from);
              expect([page.status, page.body.contains(reason.split("'").last)], [403, true], page.body);
              final answer = await app.tester.request('GET', '/_lyn/admin/api/schema', headers: const {'x-lyn-admin': '1', 'host': 'localhost:8080'}, remoteAddr: from);
              expect([answer.status, jsonDecode(answer.body)], [api, {'ok': false, 'error': reason}]);
              expectNotContains(page.body, 'db.example');
            }
          }));
      expect([log.isNotEmpty, log.every((l) => l.contains('db.example'))], [true, true], '$log');
    }

    test('a guard that throws lets nobody in, and tells nobody what the driver said', () => check(
          (app) => app.admin(guard: (r) => Db.table('admins').count() > 0),
          503,
          "The app's guard for this console failed, so nobody gets in. The server's terminal or log has the details.",
        ));

    test('an ability that is looked up there lets nobody in; a gate in the code does', () async {
      await check(
        (app) => app.admin(ability: 'admin.access'),
        503,
        "The database can't be reached, so Lyn can't check who may use this console. The server's terminal or log has the details.",
        user: {'id': 1, 'name': 'Ada'},
      );
      await _logged(() => withStudio(database: false, setUp: (app) {
            Auth.defineGate('admin.access', (user, args) => true);
            app.admin(ability: 'admin.access');
          }, (app) async {
            Db.register('default', () => throw StateError('away'), isDefault: true, dialect: 'mysql');
            app.tester.actingAs({'id': 1, 'name': 'Ada'});
            expect((await app.tester.get('/_lyn/admin')).status, 200);
          }));
      Auth.reset();
    });
  });

  test('a page that missed 100,000 live events gets the newest ones, and the last one of each of its channels', () async {
    Live.reset();
    try {
      Live.allow('busy');
      Live.allow('quiet');
      final start = Live.latestCursor();
      Live.publish('quiet', 'first');
      final quiet = Live.publish('quiet', 'last');
      for (var i = 0; i < 100000; i++) {
        Live.publish('busy', i);
      }
      LynResponse ask(int since, [String more = '']) =>
          Live.handleRequest(LynRequest(method: 'GET', rawUri: '/_lyn/live?channels=busy,quiet&since=$since$more'));
      List<Object?> payloads(LynResponse res) => [for (final e in (jsonDecode(res.body) as Map)['events'] as List) e['payload']];
      final all = payloads(ask(start));
      expect([all.length, all[0], all.last], [Live.maxMemoryEvents + 1, 'last', 99999]);
      expect(payloads(ask(quiet.id)).contains('last'), false);
      final pushed = utf8.decode(await ask(start, '&stream=1').stream!.first);
      expect('data: '.allMatches(pushed).length, Live.maxMemoryEvents + 1);
    } finally {
      Live.reset();
    }
  });

  test('a request whose body ends too early is a 400, and never reaches the app', () async {
    final dir = Directory.systemTemp.createTempSync('lyn_broken_');
    final app = LynApp(LynConfig.load(dir.path));
    final seen = <String>[];
    app.registerEndpoint('/pay', 'pay', (req) async => LynResponse.text((seen..add(req.body)).last), methods: ['POST']);
    final server = await app.listen(port: 0);
    Future<String> send(String text) async {
      final socket = await Socket.connect('127.0.0.1', server.port);
      socket.write('POST /pay HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n$text');
      await socket.flush();
      await socket.close(); // (the writing side)
      return socket.cast<List<int>>().transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
    }

    try {
      for (final cut in ['Content-Length: 10\r\n\r\namount=1', 'Transfer-Encoding: chunked\r\n\r\na\r\namount=1', 'Transfer-Encoding: chunked\r\n\r\n8\r\namount=1\r\n']) {
        final answer = await send(cut);
        expectTrue(answer.startsWith('HTTP/1.1 400 '), answer);
      }
      expect(seen, const <String>[]);
      await send('Content-Length: 10\r\n\r\namount=100');
      await send('Transfer-Encoding: chunked\r\n\r\n8\r\namount=1\r\n2\r\n00\r\n0\r\n\r\n');
      expect(seen, ['amount=100', 'amount=100']);
    } finally {
      await app.close();
      dir.deleteSync(recursive: true);
    }
  });
}
