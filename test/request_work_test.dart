/// What a request does that its answer doesn't need: queries, connections, sessions and files, counted in production mode.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

/// Counts every look at the disk.
base class _Disk extends IOOverrides {
  final List<String> looks = [];

  T _count<T>(String what, T value) {
    looks.add(what);
    return value;
  }

  @override
  File createFile(String path) => _count(path, super.createFile(path));
  @override
  Directory createDirectory(String path) => _count(path, super.createDirectory(path));
  @override
  FileStat statSync(String path) => _count(path, super.statSync(path));
  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) => _count(path, super.fseGetTypeSync(path, followLinks));
}

/// What a request cost.
class _Cost {
  int queries = 0, connections = 0;
  final _Disk disk = _Disk();
  late LynResponse answer;
  List<int> get counts => [queries, connections, disk.looks.length];
}

void registerRequestWorkTests() {
  group('Work in a request', () {
    test('a request that uses no database, session or permission does nothing with them', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_work_');
      final wasStage = Env.get('APP_ENV');
      _Cost cost = _Cost();
      void count(QueryEvent e) => cost.queries++;
      Db.onQueryEvent(count);
      try {
        Env.set('APP_ENV', 'production');
        Permissions.reset();
        Session.reset();
        Directory('${dir.path}/public').createSync();
        File('${dir.path}/public/a.txt').writeAsStringSync('file');
        void register() {
          Db.disconnectAll();
          Db.register('app', () {
            cost.connections++;
            return DbConnection(SqliteDbDriver('${dir.path}/app.sqlite'), name: 'app');
          }, isDefault: true, dialect: 'sqlite');
        }

        register();
        final app = LynApp(LynConfig.load(dir.path));
        LynNode island(List<String> helpers) => ComponentContext.island(const LynNode('<b>0</b>'),
            id: ComponentContext.current!.nextIslandId(), component: 'Counter', state: const {'n': 0}, props: const {}, modules: const ['blocks'], dartHelpers: helpers);
        app.registerPage('/plain', 'Plain', (_, __) => const LynNode('<p>Plain</p>'));
        app.registerPage('/counter', 'Counter', (_, __) => island(const ['str']), js: '/* Counter */');
        app.registerPage('/asks', 'Asks', (_, __) => island(const ['isAllowed']), js: '/* Asks */');
        app.registerEndpoint('/api/time', 'time', (_) => LynResponse.json({'ok': true}));
        app.registerEndpoint('/api/me', 'me', (_) => LynResponse.json({'user': Auth.user()}));
        app.registerEndpoint('/api/in', 'in', (_) {
          Auth.login({'id': 7});
          return LynResponse.json({'ok': true});
        }, methods: const ['POST']);
        app.rpc.registerFn('add', (args, named, req) => 1);

        String? cookie;
        Future<_Cost> ask(String path, {String method = 'GET', Object? body}) async {
          final c = cost = _Cost();
          c.answer = await IOOverrides.runWithIOOverrides(
              () => app.handle(LynRequest(
                    method: method, rawUri: path, rawBody: body == null ? null : Uint8List.fromList(utf8.encode(jsonEncode(body))), //
                    headers: {'host': 'app.example', 'content-type': 'application/json', 'x-lyn-rpc': '1', if (cookie case final c?) 'cookie': c},
                  )),
              c.disk);
          return c;
        }

        Future<_Cost> call() => ask('/_lyn/rpc', method: 'POST', body: {'fn': 'add', 'args': const []});
        /// [queries, connections, looks at the disk] of the second request, when the app has begun
        Future<List<int>> costOf(String path) async {
          Future<_Cost> go() => path == 'rpc' ? call() : ask(path);
          expect((await go()).answer.status, 200, path);
          return (await go()).counts;
        }

        // Sessions in memory: nothing opens the database, not even at the first request
        expect([for (final path in ['/plain', '/counter', '/api/time', 'rpc']) await costOf(path)], [[0, 0, 1], [0, 0, 1], [0, 0, 1], [0, 0, 0]]);
        expect(File('${dir.path}/app.sqlite').existsSync(), false);
        expectNotContains((await ask('/counter')).answer.body, 'lyn-permissions');
        // Only the page whose browser code asks looks for the tables of roles
        expect((await ask('/asks')).counts, [1, 1, 1]);
        Permissions.define('tasks.edit');
        expectContains((await ask('/asks')).answer.body, '<meta name="lyn-permissions" content="[]">');
        expectNotContains((await ask('/plain')).answer.body, 'lyn-permissions');
        Permissions.reset();
        // A file is served, also a new one with the address of a page
        expect((await ask('/a.txt')).answer.status, 200);
        File('${dir.path}/public/plain').writeAsStringSync('mine');
        expect(utf8.decode((await ask('/plain')).answer.bodyBytes), 'mine');
        File('${dir.path}/public/plain').deleteSync();

        // Sessions in the database: a page keeps its token in one, what asks for nothing doesn't read it
        Session.useDefault();
        cookie = (await ask('/api/in', method: 'POST')).answer.setCookies.first.split(';').first;
        expect([for (final path in ['/plain', '/counter', '/api/time', 'rpc', '/api/me']) (await costOf(path)).first], [1, 1, 0, 0, 1]);
        expect((await ask('/api/me')).answer.body, '{"user":{"id":7}}');
        // It goes on with its use all the same, and what was flashed waits for the request that asks for it
        final row = Db.select('SELECT id, data FROM _lyn_sessions').single;
        final soon = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60;
        Db.execute('UPDATE _lyn_sessions SET data = ?, expires_at = ?', [jsonEncode({...jsonDecode(row['data'] as String) as Map, '_lyn_at': 1, '_lyn_flash': {'notice': 'Saved'}}), soon]);
        Session.reset();
        Session.useDefault();
        expect((await call()).queries > 0, true, 'the first look of this process');
        final after = Db.select('SELECT data, expires_at FROM _lyn_sessions').single;
        expect(after['expires_at'] as int > soon + 3600, true);
        expect(jsonDecode(after['data'] as String)['_lyn_flash'], {'notice': 'Saved'});
        expect((await call()).counts, [0, 0, 0]);
        // An id that nobody has is no session, and the answer gives none
        cookie = 'lyn_session=${'a' * 48}';
        expect((await ask('/api/me')).answer.body, '{"user":null}');
        expect([(await call()).answer.setCookies, Db.table('_lyn_sessions').count()], [const <String>[], 1]);
      } finally {
        Db.offQueryEvent(count);
        Db.disconnectAll();
        Permissions.reset();
        Session.reset();
        wasStage == null ? Env.unset('APP_ENV') : Env.set('APP_ENV', wasStage);
        dir.deleteSync(recursive: true);
      }
    });
  });
}
