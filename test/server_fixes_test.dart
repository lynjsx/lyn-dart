/// What wasn't safe or didn't work on the server's side before 0.1.0. Each test fails without its fix.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';
import 'served.dart';

const _json = {'content-type': 'application/json'};
const _admin = {'x-lyn-admin': '1', 'content-type': 'application/json', 'host': 'localhost:8080'};

/// An app made of [files], running in its worker as `lynd serve` runs it.
class _App {
  final Directory dir;
  final LynProject project;
  String? cookie;
  _App(this.dir, this.project);

  Future<LynResponse> send(String method, String uri, {Map<String, String> headers = const {}, String? body}) async {
    final res = await project.handleInWorker(LynRequest(
      method: method,
      rawUri: uri,
      headers: {'host': 'localhost:8080', if (cookie != null) 'cookie': cookie!, ...headers},
      rawBody: Uint8List.fromList(utf8.encode(body ?? '')),
      remoteAddr: '127.0.0.1',
    ));
    for (final c in res.setCookies) {
      if (c.startsWith('lyn_session=')) cookie = c.split(';').first;
    }
    return res;
  }

  Future<LynResponse> get(String uri, [Map<String, String> headers = const {}]) => send('GET', uri, headers: headers);

  Future<LynResponse> rpc(String fn, [dynamic args = const [], Map<String, String> headers = const {}]) =>
      send('POST', '/_lyn/rpc', headers: {..._json, 'x-lyn-rpc': '1', ...headers}, body: jsonEncode({'fn': fn, 'args': args}));
}

Future<void> _withApp(
  Map<String, String> files,
  Future<void> Function(_App app) body, {
  Map<String, dynamic> config = const {},
  bool dev = false,
}) async {
  final dir = Directory(Directory.systemTemp.createTempSync('lyn_fixes_').resolveSymbolicLinksSync());
  final project = LynProject(_write(dir, files, config, dev));
  try {
    final report = project.compileAll();
    expect(report.diagnostics, const []);
    await body(_App(dir, project));
  } finally {
    project.dispose();
    Permissions.reset();
    Env.reset();
    dir.deleteSync(recursive: true);
  }
}

LynConfig _write(Directory dir, Map<String, String> files, [Map<String, dynamic> config = const {}, bool dev = false]) {
  files.forEach((path, code) => File('${dir.path}/$path')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(code));
  File('${dir.path}/lyn.json').writeAsStringSync(jsonEncode({
    if (files.containsKey('bootstrap.dart')) 'bootstrap': 'bootstrap.dart',
    ...config,
  }));
  return LynConfig.load(dir.path, dev: dev, studio: dev);
}

List<String> _diagnostics(Map<String, String> files) {
  final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
  try {
    return [for (final d in LynProject(_write(dir, files)).compileAll(writeToCache: false).diagnostics) '${d['message']}'];
  } finally {
    Permissions.reset();
    dir.deleteSync(recursive: true);
  }
}

const _guardedApp = {
  'lib/stamp.dart': '''
import 'package:lyn_dart/lyn_dart.dart';
class Stamp implements LynMiddleware {
  final String value;
  const Stamp([this.value = 'yes']);
  @override
  Future<LynResponse> handle(LynRequest request, NextHandler next) async => (await next(request)).withHeader('X-Stamp', value);
}
class Closed implements LynMiddleware {
  @override
  Future<LynResponse> handle(LynRequest request, NextHandler next) async => LynResponse.redirect('/login');
}
''',
  'bootstrap.dart': '''
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) {
  Auth.defineGate('boss', (user, args) => user['role'] == 'boss');
}
''',
  'ui/api/all.lynd': '''
import '../../../lib/stamp.dart';
@Route('/api/login', methods: ['POST'])
Dict login(String role) { Auth.login({'id': 1, 'role': role, 'permissions': role == 'boss' ? ['tasks.*'] : []}); return {'ok': true}; }
@Route('/api/perm') @Permission('tasks.delete') Dict epPerm() => {'ok': true};
@Route('/api/rate') @RateLimit(max: 2, perSeconds: 60) Dict epRate() => {'ok': true};
@Route('/api/mw') @Middleware(Stamp) Dict epMw() => {'ok': true};
@Route('/api/closed') @Middleware(Closed) Dict epClosed() => {'ok': true};
@Permission('tasks.delete') Dict rPerm() => {'ok': true};
@Middleware(Stamp) Dict rMw() => {'ok': true};
@Middleware([Stamp('a'), Closed]) Dict rClosed() => {'ok': true};
@Admin(view: 'action') Dict wipe() => {'ran': true};
@Admin(view: 'action') @Auth('boss') Dict wipeGuarded() => {'ran': true};
@Admin(view: 'action', ability: 'orders.purge') @Auth() Dict wipeAbility() => {'ran': true};
@Route('/api/wipe') @Admin(view: 'action') Dict epWipe() => {'ran': true};
''',
  'ui/pages/index.lynd': '''
import '../../../lib/stamp.dart';
LynNode Index() { var x = state(null); return (<main><button onClick={() { x = rPerm(); x = rMw(); x = rClosed(); }}>go</button><Inner /><InnerBoss /></main>); }
@Auth() LynNode Inner() { return (<p>INNER</p>); }
@Auth('boss') LynNode InnerBoss() { return (<p>BOSS</p>); }
@Route('/p/rate') @RateLimit(max: 2, perSeconds: 60) LynNode PRate() { return (<p>rate</p>); }
@Route('/p/mw') @Middleware(Stamp('page')) LynNode PMw() { return (<p>mw</p>); }
@Route('/p/perm') @Permission('tasks.delete', fallback: '<p>Ask</p>') LynNode PPerm() { return (<p>perm</p>); }
''',
  'ui/pages/staff/layout.lynd': '''
import '../../../lib/stamp.dart';
@Auth('boss') @Middleware(Stamp('layout')) LynNode StaffLayout(LynNode children) { return (<div>{children}</div>); }
''',
  'ui/pages/staff/plan.lynd': "LynNode Plan() { var salaries = state('SECRET'); return (<p>{salaries}</p>); }",
};

void registerServerFixesTests() {
  group('Local requests', () {
    test('a proxied request or one for another host is not local for the admin console, its dev login and Studio', () async {
      Env.reset();
      final app = LynApp()
        ..hot()
        ..studio(impersonationUsersProvider: () => [{'id': 1, 'name': 'Ada', 'role': 'admin'}])
        ..admin(allowLoopbackDev: true);
      Future<int> get(String path, Map<String, String> headers, {String from = '127.0.0.1'}) async =>
          (await app.handle(LynRequest(method: 'GET', rawUri: path, headers: headers, remoteAddr: from))).status;
      Future<int> devLogin(Map<String, String> headers) async => (await app.handle(LynRequest(
            method: 'POST', rawUri: '/_lyn/admin/api/dev-login', headers: {..._admin, ...headers}, body: '{"id":1}', remoteAddr: '127.0.0.1'))).status;

      const paths = ['/_lyn/admin/api/schema', '/_lyn/studio/api/overview', '/_lyn/hmr'];
      for (final path in paths) {
        expect(await get(path, _admin), 200, path);
        expect(await get(path, {..._admin, 'host': '[::1]:8080'}, from: '::1'), 200, path);
        for (final proxied in [
          {'x-forwarded-for': '203.0.113.9'}, {'forwarded': 'for=203.0.113.9'}, {'x-real-ip': '203.0.113.9'},
          {'x-cluster-client-ip': '203.0.113.9'}, {'host': 'shop.example.com'},
        ]) {
          expect(await get(path, {..._admin, ...proxied}), 403, '$path $proxied');
        }
        // (a page can't point the name of an IP address elsewhere)
        expect(await get(path, {..._admin, 'host': '192.168.1.20:8080'}), 200, path);
        expect(await get(path, _admin, from: '203.0.113.9'), 403, path);
      }
      expect(await devLogin({}), 200);
      expect(await devLogin({'x-forwarded-for': '203.0.113.9'}), 403);
      expect(await devLogin({'host': 'shop.example.com'}), 403);

      // Also when a password is set: the dev login must not be a way around it
      Env.set('LYN_ADMIN_PASSWORD', 'secret');
      try {
        expect(await devLogin({'host': 'shop.example.com'}), 403);
        expect(await get('/_lyn/admin/api/schema', {..._admin, 'x-forwarded-for': '203.0.113.9'}), 401);
      } finally {
        Env.reset();
      }
    });
  });

  group('Guards', () {
    test('every guard runs on server functions, endpoints, pages, layouts and components', () async {
      await _withApp(_guardedApp, (app) async {
        // Guest
        expect((await app.rpc('rPerm')).status, 403);
        expect((await app.get('/api/perm')).status, 403);
        expect((await app.get('/p/perm')).body, '<p>Ask</p>');
        for (final url in ['/api/rate', '/p/rate']) {
          expect([for (var i = 0; i < 3; i++) (await app.get(url)).status], [200, 200, 429], url);
          expectTrue((await app.get(url)).header('retry-after') != null, 'Retry-After');
        }
        expect((await app.get('/api/mw')).header('x-stamp'), 'yes');
        expect((await app.get('/p/mw')).header('x-stamp'), 'page');
        expect((await app.rpc('rMw')).header('x-stamp'), 'yes');
        expect((await app.get('/api/closed')).status, 302);
        final closed = await app.rpc('rClosed');
        expect(closed.status, 403);
        expectNotContains(closed.body, 'result');
        final guest = (await app.get('/')).body;
        expectNotContains(guest, 'INNER');
        expectNotContains(guest, 'BOSS');
        final staff = await app.get('/staff/plan');
        expect(staff.status, 401);
        expectNotContains(staff.body, 'SECRET');

        // A member, then the boss
        await app.send('POST', '/api/login', headers: _json, body: '{"role":"member"}');
        expect((await app.rpc('rPerm')).status, 403);
        final member = (await app.get('/')).body;
        expectContains(member, 'INNER');
        expectNotContains(member, '>BOSS<');
        expect((await app.get('/staff/plan')).status, 403);
        await app.send('POST', '/api/login', headers: _json, body: '{"role":"boss"}');
        expect((await app.rpc('rPerm')).status, 200);
        expect((await app.get('/api/perm')).status, 200);
        expectContains((await app.get('/')).body, '>BOSS<');
        expect((await app.get('/staff/plan')).header('x-stamp'), 'layout');
      });
    });

    test('a guard that cannot run on a component inside a page is a compile error', () {
      for (final guard in ['@RateLimit(max: 2)', '@Middleware(Stamp)']) {
        final found = _diagnostics({
          'ui/pages/index.lynd': 'LynNode Index() { return (<main><Part /></main>); }\n$guard LynNode Part() { return (<p>x</p>); }',
        });
        expect(found.length, 1, guard);
        expectContains(found.single, '<Part /> is a component inside a page');
      }
    });

    test('@Admin functions and endpoints without a guard of their own need the console, at /_lyn/rpc and at their URL', () async {
      // The console is off: nobody
      await _withApp(_guardedApp, (app) async {
        expect((await app.rpc('wipe')).status, 403);
        expect((await app.get('/api/wipe')).status, 403);
        expect((await app.rpc('wipeGuarded')).status, 401);
      });
      // The console asks for a password
      await _withApp({..._guardedApp, '.env': 'LYN_ADMIN_PASSWORD=secret\n'}, (app) async {
        expect((await app.rpc('wipe')).status, 401);
        expect((await app.get('/api/wipe')).status, 401);
        await app.send('POST', '/api/login', headers: _json, body: '{"role":"boss"}');
        expect((await app.rpc('wipe')).status, 401, 'a user of the app is not a user of the console');
        expect((await app.rpc('wipeGuarded')).status, 200);
        expect((await app.rpc('wipeAbility')).status, 403);
        final login = await app.send('POST', '/_lyn/admin/api/login', headers: _admin, body: '{"username":"admin","password":"secret"}');
        expect(login.status, 200);
        expect((await app.rpc('wipe')).status, 200);
        expect((await app.get('/api/wipe')).status, 200);
        expect((await app.get('/api/wipe', {'sec-fetch-site': 'cross-site'})).status, 403);
      }, config: {'admin': true});
    });
  });

  group('Database', () {
    test('where(column, value) never takes the value for an operator', () {
      Db.connect('sqlite::memory:');
      try {
        Schema.create('users', (t) { t.id(); t.string('token').nullable(); });
        Db.table('users').insert({'token': 'abc'});
        Db.table('users').insert({'token': '!='});
        Db.table('users').insert({'token': null});
        for (final (value, found) in [('!=', 1), ('<>', 0), ('>', 0), ('LIKE', 0), ('abc', 1), (null, 1)]) {
          expect(Db.table('users').where('token', value).count(), found, 'where token $value');
          expect(Db.table('users').where('token', 'none').orWhere('token', value).count(), found, 'orWhere token $value');
          expect(Model.query(_User.new).where('token', value).count(), found, 'model $value');
        }
        expect(Db.table('users').where('token', '!=', 'abc').count(), 1);
        expect(Db.table('users').where('token', '!=', null).count(), 2);
        expect(Db.table('users').where('token', '=', null).count(), 1);
        expect(Db.table('users').where('token', '>', null).count(), 0);
        expect(Validator.validate({'t': '<>'}, {'t': 'unique:users,token'}), {'t': '<>'});
      } finally {
        Db.disconnectAll();
      }
    });
  });

  group('Transactions', () {
    Future<void> withDb(String dsn, Future<void> Function() body) async {
      Db.connect(dsn);
      Schema.create('t', (t) { t.id(); t.string('who').unique(); });
      try {
        await body();
      } finally {
        Db.disconnectAll();
        Live.reset();
        for (final f in Directory.systemTemp.listSync()) {
          if (f.path.contains('lyn_tx_$pid')) f.deleteSync();
        }
      }
    }

    List<dynamic> rows() => [for (final r in Db.table('t').orderBy('id').get()) r['who']];
    Future<void> pause([int ms = 30]) => Future.delayed(Duration(milliseconds: ms));

    String file() => '${Directory.systemTemp.path}/lyn_tx_$pid.sqlite'; // (known when a test runs, see runRegisteredTests)
    for (final onFile in [true, false]) {
      test('an asynchronous callback is one transaction, on ${onFile ? 'a file' : 'a database in memory'}', () async {
        await withDb(onFile ? file() : ':memory:', () async {
          // Committed as a whole, and its value comes back with its type
          final sum = Db.transactionAsync(() async {
            Db.table('t').insert({'who': 'a'});
            await pause();
            final id = Db.table('t').insertGetId({'who': 'b'});
            return id + rows().length;
          });
          expect(await sum + 0, 4);
          expect(rows(), ['a', 'b']);

          // Rolled back as a whole, also what came before the first await, and nobody hears of it
          Live.watch('t');
          final events = Live.latestCursor();
          await expectThrowsAsync<StateError>(() => Db.transactionAsync(() async {
                Db.table('t').insert({'who': 'c'});
                await pause();
                await Db.transactionAsync(() async {
                  Db.table('t').insert({'who': 'd'});
                  await pause();
                });
                throw StateError('no');
              }));
          expect(rows(), ['a', 'b']);
          expect(Live.latestCursor(), events);

          // A part that fails is rolled back alone
          await Db.transactionAsync(() async {
            Db.table('t').insert({'who': 'c'});
            try {
              await Db.transactionAsync(() async {
                Db.table('t').insert({'who': 'd'});
                await pause();
                throw 'no';
              });
            } catch (_) {}
          });
          expect(rows(), ['a', 'b', 'c']);
          expectTrue(Live.latestCursor() > events, 'committed writes are announced');

          // They take turns
          await Future.wait([
            for (final n in ['x', 'y', 'z'])
              Db.transactionAsync(() async {
                final before = Db.table('t').count();
                await pause(10);
                expect(Db.table('t').count(), before);
                Db.table('t').insert({'who': n});
              }),
          ]);
          expect(rows().length, 6);
        });
      });

      test('what other requests do meanwhile is not part of it, on ${onFile ? 'a file' : 'a database in memory'}', () async {
        await withDb(onFile ? file() : ':memory:', () async {
          final app = LynApp();
          app.rpc.registerFn('add', (a, n, r) => Db.table('t').insert({'who': 'other'}));
          app.registerEndpoint('/list', 'list', (r) => rows());
          final t = AppTester(app);
          final open = Db.transactionAsync(() async {
            Db.table('t').insert({'who': 'mine'});
            await pause(80);
            throw 'roll back';
          });
          final ended = open.then((_) => true, onError: (_) => false);
          await pause(10);
          expectThrows<DatabaseBusyException>(() => Db.table('t').insert({'who': 'direct'}));
          expect((await t.get('/list')).json(), const []);
          expect((await t.rpc('add')).status, 200, 'waits for its turn');
          expect(await ended, false);
          expect(rows(), ['other']);
        });
      });
    }

    test('transaction refuses an asynchronous callback, and code that goes on after the end gets an error', () async {
      await withDb(':memory:', () async {
        Future<void> both() async {
          Db.table('t').insert({'who': 'a'});
          await pause(1);
          Db.table('t').insert({'who': 'b'});
        }

        expectContains('${expectThrows<ArgumentError>(() => Db.transaction(both))}', 'Db.transactionAsync');
        expectThrows<ArgumentError>(() => Db.transaction<void>(both));
        await pause(20);
        expect(rows(), const []);
        Object? late;
        await Db.transactionAsync(() async {
          unawaited(pause(20).then((_) => Db.table('t').insert({'who': 'c'})).then<void>((_) {}, onError: (Object e) => late = e));
        });
        await pause(40);
        expect(rows(), const []);
        expectContains('$late', 'This transaction has ended');
        expect(Db.transaction(() => Db.table('t').insertGetId({'who': 'sync'})), 1);
      });
    });
  });

  group('Jobs and schedules', () {
    String file() => '${Directory.systemTemp.path}/lyn_jobs_$pid.sqlite';
    // As another process: nothing in memory, the same database
    void restart(void Function() handlers) {
      Db.disconnectAll();
      LynQueue.reset();
      Live.reset();
      Db.connect(file());
      handlers();
    }

    Future<void> clean() async {
      LynQueue.reset();
      Db.disconnectAll();
      Live.reset();
      for (final f in Directory.systemTemp.listSync()) {
        if (f.path.contains('lyn_jobs_$pid')) f.deleteSync();
      }
    }

    test('jobs that waited when the process stopped run in the next one, and their uniqueKey is free afterwards', () async {
      try {
        restart(() {});
        final id = LynQueue.dispatch('export', {'year': 2026}, uniqueKey: 'export', ownerId: '7');
        LynQueue.dispatch('export', {'year': 1}, priority: 5);
        LynQueue.dispatch('unknown', {});

        final years = <dynamic>[];
        restart(() => LynQueue.register('export', (job) {
              years.add(job.payload['year']);
              return {'rows': 3};
            }));
        expect(LynQueue.dispatch('export', {'year': 5}, uniqueKey: 'export'), id, 'still waiting');
        expect(await LynQueue.work(), 2);
        expect(years, [1, 2026]);
        final done = LynQueue.jobProgress(id)!;
        expect([done['status'], done['progress'], done['result'], done['ownerId']], ['completed', 100, {'rows': 3}, '7']);
        expectTrue(LynQueue.dispatch('export', {'year': 6}, uniqueKey: 'export') != id);
        expect(LynQueue.stats()['pending'], 2, 'a job without a handler here waits for a process that has one');

        // One that was running when its process stopped
        expect(await LynQueue.work(), 1);
        final stuck = LynQueue.dispatch('export', {'year': 9});
        Db.table('_lyn_jobs').where('job_id', stuck).update({'status': 'running', 'attempts': 1, 'claimed_at': DateTime.now().millisecondsSinceEpoch});
        expect(await LynQueue.work(), 0, 'it may still run');
        Db.table('_lyn_jobs').where('job_id', stuck).update({'claimed_at': DateTime.now().millisecondsSinceEpoch - 121000});
        expect(await LynQueue.work(), 1);
        expect(LynQueue.jobProgress(stuck)!['status'], 'completed');
      } finally {
        await clean();
      }
    });

    test('a page hears that a job started, failed, or was worked on by another process', () async {
      try {
        restart(() {
          LynQueue.register('bad', (job) => throw const RpcError('The file has no rows'));
          Live.allow('job:*');
        });
        final t = AppTester(LynApp());
        Future<List<dynamic>> heard(String id) async => [
              for (final e in (await t.get('/_lyn/live?channels=job:$id')).jsonMap()['events'] as List)
                [((e as Map)['payload'] as Map)['status'], (e['payload'] as Map)['message']],
            ];
        final id = LynQueue.dispatch('bad', const {}, maxAttempts: 1);
        expect(LynQueue.jobProgress(id)!['status'], 'pending');
        await LynQueue.work();
        expect(await heard(id), [['running', 'Queued'], ['failed', 'The file has no rows']]);

        final other = LynQueue.dispatch('elsewhere', const {});
        expect(LynQueue.jobProgress(other)!['status'], 'pending');
        expect(await heard(other), const []);
        Db.table('_lyn_jobs').where('job_id', other).update({'status': 'running', 'progress': 40, 'message': 'Reading'});
        expect(await heard(other), [['running', 'Reading']]);
        expect((await heard(other)).length, 1, 'told once');
      } finally {
        await clean();
      }
    });

    test('a scheduled task that throws does not keep the others from running', () async {
      LynSchedule.reset();
      var ran = 0;
      LynSchedule.call('bad', '* * * * *', () => throw StateError('no'), withoutOverlapping: true);
      LynSchedule.call('good', '* * * * *', () => ran++);
      expect(await LynSchedule.runDue(), ['good']);
      expect(await LynSchedule.runDue(), ['good']);
      expect(ran, 2);
      expect(LynSchedule.lastErrors.keys.toList(), ['bad']);
      LynSchedule.reset();
    });
  });

  group('Mail', () {
    MailMessage message() => MailMessage()
      ..from('shop@example.com', 'Tea, Inc')
      ..replyTo('help@example.com')
      ..to('a@example.com', 'Zoë')
      ..cc('b@example.com')
      ..bcc('c@example.com')
      ..header('X-Tag', 'spring')
      ..subject('Grüße aus dem Teeladen, mit vielen Worten und noch einigen mehr')
      ..html('<p>${'x' * 3000}</p>');

    test('a queued message arrives as it was, also in a process that only works on the queue', () async {
      LynQueue.reset();
      Mailer.queue(message());
      LynQueue.register('_lyn_mail_send', (_) => throw StateError('the old handler'));
      LynApp(); // as the app in that process
      final box = Mailer.fake();
      expect(await LynQueue.work(), 1);
      expect(box.messages.single.toMap(), message().toMap());
      Mailer.reset();
      LynQueue.reset();
    });

    test('the HTTP services get every address, and SMTP a message that old servers read', () async {
      final sent = <String, String>{};
      OutboundHttp.fake((method, url, headers, body) {
        sent[url.contains('resend') ? 'resend' : url.contains('postmark') ? 'postmark' : 'mailgun'] = utf8.decode(body).replaceAll('%40', '@');
        return OutboundResponse(status: 200, headers: const {}, bodyBytes: Uint8List(0));
      });
      try {
        for (final driver in ['resend', 'postmark', 'mailgun']) {
          await HttpApiMailTransport(driver: driver, apiKey: 'k', domain: 'example.com').send(message());
          for (final part in ['b@example.com', 'c@example.com', 'help@example.com', 'spring']) {
            expectContains(sent[driver]!, part, driver);
          }
        }
      } finally {
        OutboundHttp.fake(null);
      }
      final mime = message().toMime();
      expectNotContains(mime.replaceAll(RegExp(r'Message-ID: .*'), ''), 'c@example.com');
      expectTrue(mime.codeUnits.every((c) => c < 128));
      expectTrue(mime.split('\r\n').every((l) => l.length <= 78), 'long lines');
      expectTrue(RegExp(r'^Date: \w{3}, \d\d \w{3} \d{4} [\d:]{8} \+0000\r$', multiLine: true).hasMatch(mime), 'Date');
      expectTrue(RegExp(r'^Message-ID: <\w+@example.com>\r$', multiLine: true).hasMatch(mime), 'Message-ID');
      final subject = RegExp(r'=\?UTF-8\?B\?([^?]+)\?=').allMatches(mime.split('Date:').first.split('Subject:').last);
      expect(subject.map((m) => utf8.decode(base64.decode(m.group(1)!))).join(), message().subjectLine);
    });
  });

  group('Generators', () {
    test('make:model, ui:add and ui:crud write code that compiles', () async {
      final dir = Directory(Directory.systemTemp.createTempSync('lyn_fixes_').resolveSymbolicLinksSync());
      Future<void> lynd(List<String> args) async {
        final res = await Process.run('bin/lynd', [...args, '--dir', dir.path]);
        expect(res.exitCode, 0, '${res.stderr}');
      }

      try {
        _write(dir, {
          'ui/pages/index.lynd': """
List<Dict> people() => [for (var i = 1; i <= 100; i++) {'id': i, 'name': 'Person \$i'}];
LynNode Index() {
  return (<main><DataTable rows={people()} columns={[{'key': 'name', 'label': 'Name'}]} perPage={10} /><VirtualList items={people()} height={200} />
    <CrudPanel initialRows={people()} /><Pagination total={5} /></main>);
}
""",
        }, {'cache': 'lyn-cache'});
        await lynd(['make:model', 'Post']);
        for (final c in UiKit.catalog) {
          await lynd(['ui:add', c.name]);
        }
        await lynd(['ui:crud', 'Product', 'name,price']);
        final project = LynProject(LynConfig.load(dir.path));
        expect(project.compileAll().diagnostics, const []);
        File('${dir.path}/.dart_tool/package_config.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(File('${dir.path}/lyn-cache/.dart_tool/package_config.json').readAsStringSync());
        final analyzed = Process.runSync('dart', ['analyze', dir.path]);
        expectNotContains('${analyzed.stdout}', 'error -');
        final page = (await project.handleInWorker(LynRequest(method: 'GET', rawUri: '/', headers: const {'host': 'localhost'}))).body;
        expectContains(page, 'style="height:200px;');
        expect(RegExp('<tr data-').allMatches(page).length + RegExp('<tr style="border-bottom:1px solid #f1f5f9"').allMatches(page).length, 10);
        project.dispose();
      } finally {
        Permissions.reset();
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('Commands that need the app', () {
    test('migrate, queue:* and schedule:* run in the app of the folder', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
      _write(dir, {
        'bootstrap.dart': """
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) {
  Db.connect('sqlite:\${app.config.root}/data.sqlite');
  LynQueue.register('hello', (job) { if (job.payload['fail'] == true) throw StateError('broken'); return 1; });
  LynSchedule.call('tidy', '* * * * *', () => print('tidied'));
  if (Schema.hasTable('notes') && !Schema.hasTable('_lyn_jobs')) {
    LynQueue.dispatch('hello', {});
    LynQueue.dispatch('hello', {'fail': true}, maxAttempts: 1);
  }
}
""",
        'ui/pages/index.lynd': 'LynNode Index() { return (<p>x</p>); }',
      });
      Future<(int, String)> lynd(List<String> args) async {
        final res = await Process.run('bin/lynd', [...args, '--dir', dir.path]);
        return (res.exitCode, '${res.stdout}${res.stderr}');
      }

      try {
        for (final name in ['notes', 'tags']) {
          expect((await lynd(['make:migration', name])).$1, 0);
        }
        expectContains((await lynd(['migrate:status'])).$2, 'pending');
        final (status, migrated) = await lynd(['migrate']);
        expect(status, 0);
        expect(RegExp(r'Migrated \d{4}_\d\d_\d\d_\d{6}_(\w+)').allMatches(migrated).map((m) => m.group(1)).toList(), ['notes', 'tags']);
        expect((await lynd(['migrate'])).$2.trim(), 'Nothing to migrate.');

        expectContains((await lynd(['queue:work'])).$2, 'Processed 2 job(s).');
        final failed = jsonDecode((await lynd(['queue:failed'])).$2) as List;
        expect((failed.single as Map)['error'], 'Bad state: broken');
        expect((await lynd(['queue:retry', (failed.single as Map)['id'] as String])).$1, 0);
        expect((await lynd(['queue:retry', 'job_none'])).$1, 1);
        expectContains((await lynd(['schedule:list'])).$2, 'tidy');
        final (ok, ran) = await lynd(['schedule:run']);
        expect(ok, 0);
        expectContains(ran, 'Ran 1 task(s): tidy');

        expectContains((await lynd(['migrate:rollback'])).$2, 'Rolled back');
        expectContains((await lynd(['migrate:status'])).$2, 'pending');
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('Admin console', () {
    test('every option of @Admin, @AdminField and @Permission reaches it, and the bootstrap file has the last word', () async {
      const files = {
        'bootstrap.dart': """
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) => app.admin(title: 'Back office', allowLoopbackDev: true);
""",
        'ui/api/a.lynd': """
@AdminField('item', label: 'Item name', placeholder: 'It\\'s tea', options: ['a', 'b'], required: true)
@AdminField('total', type: 'number', min: 1, max: 9, step: 2, rows: 4, defaultValue: 3, help: 'How many')
@Admin(group: 'Shop', label: 'Add', view: 'form', icon: 'plus', columns: ['id', 'item'], sampleHeaders: ['item'], exportCsv: false,
  confirm: true, confirmMessage: 'Sure?', doc: 'Adds one.', danger: true, autoLoad: false, groupOrder: 7)
@Permission('orders.add', label: 'Add orders', group: 'Shop', description: 'New ones', enforce: false)
Dict add(String item, [int total = 1]) => {};
@Admin(hidden: true) Dict secret() => {};
@Admin(view: 'table') @Route('/api/list/{shop}') List<Dict> list(String shop) => [{'shop': shop}];
""",
      };
      await _withApp(files, (app) async {
        final schema = jsonDecode((await app.get('/_lyn/admin/api/schema', _admin)).body) as Map<String, dynamic>;
        expect(schema['title'], 'Back office');
        final items = {for (final i in schema['items'] as List) (i as Map)['fn']: i};
        expect(items.keys.toList()..sort(), ['add', 'list'], 'without the hidden one');
        final add = items['add'] as Map;
        for (final MapEntry(:key, :value) in {
          'icon': 'plus', 'columns': ['id', 'item'], 'confirm': 'Sure?', 'description': 'Adds one.', 'attributes': ['@Admin()'],
          'danger': true, 'autoLoad': false, 'groupOrder': 7, 'submitLabel': 'Submit',
        }.entries) {
          expect(add[key], value, key);
        }
        final item = (add['params'] as List).first as Map;
        expect([item['label'], item['placeholder'], item['options'], item['required']], ['Item name', "It's tea", [{'value': 'a', 'label': 'a'}, {'value': 'b', 'label': 'b'}], true]);
        final total = (add['params'] as List).last as Map;
        expect([for (final k in ['input', 'min', 'max', 'step', 'rows', 'default', 'help']) total[k]], ['number', '1', '9', '2', 4, 3, 'How many']);
        final listed = await app.send('POST', '/_lyn/admin/api/invoke', headers: _admin, body: '{"id":"endpoint:GET:/api/list/{shop}","args":{"shop":"x"}}');
        expect(jsonDecode(listed.body)['result'], [{'shop': 'x'}]);
        final rbac = jsonDecode((await app.get('/_lyn/admin/api/rbac', _admin)).body) as Map;
        final key = (rbac['permissions'] as List).single as Map;
        expect([key['label'], key['category'], key['description']], ['Add orders', 'Shop', 'New ones']);
      }, config: {'admin': true});
    });
  });

  group('The admin console', () {
    const files = {
      'bootstrap.dart': '''
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) {
  Db.connect('sqlite:\${app.config.root}/a.sqlite');
  Schema.create('users', (t) { t.id(); t.string('name'); t.string('email'); t.string('role'); t.string('password_hash'); });
  if (Db.table('users').count() == 0) {
    for (final name in ['ada', 'bob', 'eve']) {
      Db.table('users').insert({'name': name, 'email': '\$name@x.yz', 'role': name == 'ada' ? 'boss' : name == 'bob' ? 'clerk' : 'member',
        'password_hash': Auth.hashPassword('pw', iterations: 1000)});
    }
  }
  Auth.configure(credentialsResolver: (input) => Db.table('users').where('email', input['email']).first());
  Auth.defineGate('admin.access', (user, args) => user['role'] != 'member');
  Auth.defineGate('boss', (user, args) => user['role'] == 'boss');
  Auth.defineGate('*', (user, args) => user['role'] == 'boss');
  app.admin(title: 'Shop <b>', ability: 'admin.access');
}
''',
      'ui/pages/index.lynd': "LynNode Home() { return (<b permission=\"orders.delete\">x</b>); }",
      'ui/api/a.lynd': '''
@Admin(group: 'Shop floor', view: 'table', order: 1) List<Dict> allOrders() => [{'item': 'Tea, green', 'total': 3}];
@Admin(view: 'stats') @Auth('boss') Dict profit() => {'sum': 9};
@Admin(view: 'form') @Permission('orders.add') Dict add(String item, {int total = 1, bool gift = false, String? note, List<String>? tags}) => {'item': item};
@Admin(view: 'form') @RateLimit(max: 1, perSeconds: 60) Dict once(String item) => validate({'item': item}, {'item': 'min:3'});
@Admin(view: 'import') Dict bring(List<dynamic> rows) => {'rows': rows};
@Admin(view: 'detail') @Route('/api/one/{id}') Dict one(int id, {int more = 2}) => {'id': id, 'more': more};
@Route('/api/in-as-eve') Dict inAsEve() { Auth.login(Db.table('users').where('name', 'eve').first()); return {}; }
@Admin(view: 'custom') @Route('/api/plain') LynResponse plain() => LynResponse.text('just text');
''',
    };

    test('its pages are filled in, and the sign-in page takes the accounts of the app', () async {
      await _withApp(files, (app) async {
        expectContains((await app.get('/_lyn/admin')).body, 'const LOGIN = ');
        final login = (await app.get('/_lyn/admin/login')).body;
        expect(RegExp('__[A-Z_]+__').hasMatch(login), false);
        expectContains(login, 'Shop &lt;b&gt;');
        Future<int> signIn(String name, [String password = 'pw']) async => (await app.send('POST', '/_lyn/admin/api/login',
            headers: _admin, body: jsonEncode({'email': '$name@x.yz', 'password': password}))).status;
        expect([await signIn('ada', 'no'), await signIn('nobody')], [401, 401]);

        expect(await signIn('eve'), 403, 'an account without the ability');
        expect((await app.get('/api/in-as-eve')).status, 200);
        final refused = await app.get('/_lyn/admin');
        expect(refused.status, 403);
        expectContains(refused.body, 'lacks the required &#39;admin.access&#39; permission');

        expect(await signIn('ada'), 200);
        final page = await app.get('/_lyn/admin');
        expect([page.status, RegExp('__[A-Z_]+__').hasMatch(page.body)], [200, false]);
        expectContains(page.body, 'const BASE = "/_lyn/admin"');
        final user = jsonDecode((await app.get('/_lyn/admin/api/schema', _admin)).body)['user'] as Map;
        expect(user.keys.toList()..sort(), ['email', 'id', 'name', 'role']);
      });
    });

    test('an item is described as its page needs it, and runs with the guards of its function', () async {
      await _withApp(files, (app) async {
        Future<(int, dynamic)> call(String id, Map<String, dynamic> args, [String? csv]) async {
          final res = await app.send('POST', '/_lyn/admin/api/invoke',
              headers: _admin, body: jsonEncode({'id': id, 'args': args, if (csv != null) 'csv': csv}));
          return (res.status, jsonDecode(res.body));
        }

        Future<Map<String, dynamic>> items(String name) async {
          await app.send('POST', '/_lyn/admin/api/login', headers: _admin, body: jsonEncode({'email': '$name@x.yz', 'password': 'pw'}));
          final schema = jsonDecode((await app.get('/_lyn/admin/api/schema', _admin)).body);
          return {for (final i in schema['items']) i['fn'] as String: i};
        }

        final bob = await items('bob');
        expect(bob.containsKey('profit') || bob.containsKey('add'), false, 'what Bob may not use');
        expect((await call('admin_rpc:profit', {})).$1, 403);
        expect((await call('admin_rpc:add', {'item': 'x'})).$1, 403);

        final ada = await items('ada');
        expect([ada['allOrders']['title'], ada['allOrders']['groupSlug'], ada['allOrders']['autoLoad']], ['All Orders', 'shop-floor', true]);
        expect([ada['one']['autoLoad'], ada['one']['placeholders'], ada['one']['method']], [false, ['id'], 'GET']);
        expect([for (final p in ada['once']['params']) [p['input'], p['required']]], [['text', true]]);
        expect((await call('admin_rpc:profit', {})).$2['result'], {'sum': 9});
        expect((await call('endpoint:GET:/api/one/{id}', {'id': '7'})).$2['result'], {'id': 7, 'more': 2});
        expect((await call('endpoint:GET:/api/plain', {})).$2['result'], 'just text');
        final (status, answer) = await call('admin_rpc:once', {'item': 'x'});
        expect([status, (answer['errors'] as Map).keys.toList()], [422, ['item']]);
        expect((await call('admin_rpc:once', {'item': 'x'})).$1, 429);
        expect((await call('admin_rpc:bring', {}, 'item,note\r\n"Mug, big","two\nlines"\n')).$2['result'], {
          'rows': [{'item': 'Mug, big', 'note': 'two\nlines'}],
        });
        expectContains((await app.send('POST', '/_lyn/admin/api/export', headers: _admin, body: '{"id":"admin_rpc:allOrders"}')).body, '"Tea, green",3');
      });
    });

    test('roles, groups and added permissions are saved, changed and deleted', () async {
      await _withApp(files, (app) async {
        Future<void> signIn() => app.send('POST', '/_lyn/admin/api/login', headers: _admin, body: '{"email":"ada@x.yz","password":"pw"}');
        await signIn();
        Future<dynamic> rbac(String path, Map<String, dynamic> body, [String method = 'POST']) async =>
            jsonDecode((await app.send(method, '/_lyn/admin/api/rbac$path', headers: _admin, body: jsonEncode(body))).body);

        final role = (await rbac('/roles', {'name': 'Clerk', 'permissions': ['orders.view']}))['role'];
        expect((await rbac('/roles', {'name': 'clerk'}))['ok'], false, 'a second one does not replace the first');
        expect((await rbac('/roles', {'id': role['id'], 'name': 'Desk', 'permissions': ['orders.*']}))['role']['permissions'], ['orders.*']);

        final group = (await rbac('/groups', {'name': 'Sales', 'roleIds': [role['id']], 'memberIds': []}))['group'];
        final saved = (await rbac('/groups', {'id': group['id'], 'name': 'Sales', 'roleIds': [role['id']], 'memberIds': ['2']}))['group'];
        expect([saved['name'], saved['roleIds'], saved['memberIds']], ['Sales', [role['id']], ['2']]);

        final seen = jsonDecode((await app.get('/_lyn/admin/api/rbac/inspect?userId=2&check=orders.delete', _admin)).body);
        expect([seen['check']['allowed'], seen['roles'].single['sources'], seen['groups'].single['name']], [true, ['group: Sales'], 'Sales']);

        expect((await rbac('/permissions', {'key': 'orders.delete'}))['ok'], false, 'the code has this one');
        await rbac('/permissions', {'key': 'billing.pay', 'label': 'Pay'});
        await app.project.startWorker();
        await signIn();
        final state = jsonDecode((await app.get('/_lyn/admin/api/rbac', _admin)).body);
        expect({for (final p in state['permissions']) p['key']: p['isCustom']}['billing.pay'], true, 'kept over a restart');
        expect([for (final u in state['users']) (u as Map).containsKey('password_hash')], [false, false, false]);
        await rbac('/permissions', {'key': 'billing.pay'}, 'DELETE');
        await rbac('/groups', {'id': group['id']}, 'DELETE');
        expect((await rbac('/roles', {'id': role['id']}, 'DELETE'))['deleted'], true);
        expect(jsonDecode((await app.get('/_lyn/admin/api/rbac', _admin)).body)['roles'], const []);
      });
    });

    test('permissions that one user map brings along are not those of another user with the same id', () {
      Permissions.reset();
      expect(Permissions.allowed('a.b', user: {'id': 1, 'permissions': ['*']}), true);
      expect(Permissions.allowed('a.b', user: {'id': 1}), false);
      Permissions.reset();
    });
  });

  group('Endpoints', () {
    test('parameters get their types from the path, the query, JSON and forms; what does not fit is refused', () async {
      await _withApp({
        'ui/api/a.lynd': """
@Route('/items/{id}') Dict item(int id, {int page = 1, String tab = 'a', bool? open}) => {'id': id + 1, 'page': page, 'tab': tab, 'open': open};
@Route('/tags') Dict tags(List<int> id, [List<String> tag = const ['none']]) => {'id': id, 'tag': tag};
@Route('/price', methods: ['POST']) Dict price(double price, String title, {Dict extra = const {}}) => {'price': price, 'title': title, 'extra': extra};
@Route('/raw', methods: ['POST']) Dict raw(LynRequest req) { try { return req.jsonMap(); } on FormatException { throw RpcError('mine', 422); } }
""",
      }, (app) async {
        Future<void> check(Future<LynResponse> res, int status, String body) async {
          expect((await res).body, body);
          expect((await res).status, status);
        }

        Future<LynResponse> post(String url, String body, [Map<String, String> headers = _json]) => app.send('POST', url, headers: headers, body: body);
        const form = {'content-type': 'application/x-www-form-urlencoded'};
        await check(app.get('/items/5'), 200, '{"id":6,"page":1,"tab":"a","open":null}');
        await check(app.get('/items/5?page=2&tab=b&open=true'), 200, '{"id":6,"page":2,"tab":"b","open":true}');
        await check(app.get('/items/5?page='), 200, '{"id":6,"page":1,"tab":"a","open":null}');
        await check(app.get('/items/5?page=x'), 400, '{"ok":false,"error":"Argument \\"page\\" must be int"}');
        await check(app.get('/items/abc'), 404, '{"ok":false,"error":"Not Found"}');
        await check(app.get('/tags?id=3&id=1&tag=x'), 200, '{"id":[3,1],"tag":["x"]}');
        await check(app.get('/tags'), 400, '{"ok":false,"error":"Missing parameter \\"id\\""}');
        await check(post('/price', '{"price":2,"title":5,"extra":{"a":1}}'), 200, '{"price":2.0,"title":"5","extra":{"a":1}}');
        await check(post('/price', 'price=1.5&title=Tea', form), 200, '{"price":1.5,"title":"Tea","extra":{}}');
        await check(post('/price', '{"price":"NaN","title":"x"}'), 400, '{"ok":false,"error":"Argument \\"price\\" must be double"}');
        await check(post('/price', '{bad'), 400, '{"ok":false,"error":"Invalid JSON: Unexpected character"}');
        await check(post('/raw', '{bad'), 422, '{"ok":false,"error":"mine"}');
      });
    });

    test('a server function gets typed lists, and a page that follows live() hears of events after a restart', () {
      final (args, _) = ServerRegistry.bindAndCoerceArgs(const [ParamDef(type: 'List<int>', name: 'ids')], [[1, '2', 3.0]]);
      expectTrue(args.single is List<int>);
      expect(args.single, [1, 2, 3]);
      expectThrows<RpcError>(() => ServerRegistry.bindAndCoerceArgs(const [ParamDef(type: 'List<int>', name: 'ids')], [['x']]));

      Live.reset();
      final seen = Live.publish('news').id;
      sleep(const Duration(milliseconds: 5));
      Live.reset(); // as a new process
      Live.publish('news');
      expect(Live.since(['news'], seen).length, 1);
      Live.reset();
    });
  });

  group('lynd serve', () {
    test('an error in Dart code, or in the bootstrap file, ends the command with the line of the source', () async {
      for (final (files, line) in [
        ({'ui/pages/index.lynd': "LynNode Index() {\n  int n = 'x';\n  return (<p>{n}</p>);\n}"}, 'ui/pages/index.lynd:2:1: '),
        ({'bootstrap.dart': "import 'package:lyn_dart/lyn_dart.dart';\nvoid bootstrap(LynApp app) { throw StateError('no database'); }",
          'ui/pages/index.lynd': 'LynNode Index() { return (<p>x</p>); }'}, 'no database'),
      ]) {
        final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
        _write(dir, files);
        final served = await Served.start(dir, await freePort());
        try {
          expect(await served.process.exitCode.timeout(const Duration(seconds: 30)), 1);
          await served.until(line, seconds: 1);
        } finally {
          await served.stop();
          dir.deleteSync(recursive: true);
        }
      }
    });

    test('a port in use ends the command', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
      _write(dir, {'ui/pages/index.lynd': 'LynNode Index() { return (<p>x</p>); }'});
      final other = await ServerSocket.bind('127.0.0.1', 0);
      final served = await Served.start(dir, other.port);
      try {
        expect(await served.process.exitCode.timeout(const Duration(seconds: 30)), 1);
        await served.until("Can't listen on 127.0.0.1:${other.port}", seconds: 1);
      } finally {
        await served.stop();
        await other.close();
        dir.deleteSync(recursive: true);
      }
    });

    test('requests run side by side, a stream arrives event by event, and an uncaught error does not stop the app', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
      _write(dir, {
        'bootstrap.dart': """
import 'dart:async';
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) {
  Live.allow('news');
  Timer(const Duration(milliseconds: 10), () => throw StateError('in a timer'));
}
""",
        'ui/api/a.lynd': """
@Route('/api/slow') Future<Dict> slow() async { await Future.delayed(const Duration(seconds: 3)); return {}; }
@Route('/api/fast') Dict fast() => {'ok': true};
@Route('/api/say') Dict say() { Live.publish('news', {'n': 1}); return {}; }
""",
      });
      final served = await Served.start(dir, await freePort());
      try {
        await served.until('running at');
        await served.until('in a timer');
        final watch = Stopwatch()..start();
        final slow = served.get('/api/slow');
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect((await served.get('/api/fast')).$1, 200);
        expectTrue(watch.elapsedMilliseconds < 2500, 'waited for the slow request');
        expect((await slow).$1, 200);

        final events = StreamIterator((await served.open('/_lyn/live?channels=news&stream=1')).transform(utf8.decoder));
        await events.moveNext();
        for (var i = 0; i < 2; i++) {
          await served.get('/api/say');
          expectTrue(await events.moveNext().timeout(const Duration(seconds: 3)));
          expectContains(events.current, '"channel":"news"');
        }
        unawaited(events.cancel()); // (before Dart 3.6 it waits for the end of the stream)
      } finally {
        await served.stop();
        dir.deleteSync(recursive: true);
      }
    });

    test('pages hear of a change once the app runs it, of an error with its place, and sessions live on', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
      String page(String text, [String more = '']) => "import '../../../lib/a.dart';\nLynNode Index() {\n$more\n  return (<p>$text {word()}</p>);\n}";
      _write(dir, {
        'bootstrap.dart': "import 'package:lyn_dart/lyn_dart.dart';\nvoid bootstrap(LynApp app) {}",
        'lib/a.dart': "String word() => 'one';",
        'public/app.css': 'p{}',
        'ui/api/a.lynd': "@Route('/api/in') Dict signIn() { Auth.login({'id': 7}); return {}; }\n@Route('/api/me') Dict me() => {'user': Auth.user()};",
        'ui/pages/index.lynd': page('first'),
      });
      void edit(String path, String code) => File('${dir.path}/$path').writeAsStringSync(code);
      final served = await Served.start(dir, await freePort());
      const html = {'accept': 'text/html'};
      try {
        await served.until('running at');
        final cookie = (await served.open('/api/in')).headers['set-cookie']!.single.split(';').first;
        final events = StreamIterator((await served.open('/_lyn/hmr', {'accept': 'text/event-stream'})).transform(utf8.decoder));
        Future<Map<String, dynamic>> next() async {
          while (await events.moveNext().timeout(const Duration(seconds: 20))) {
            final data = RegExp(r'^data: (.*)$', multiLine: true).firstMatch(events.current);
            if (data != null) return jsonDecode(data.group(1)!) as Map<String, dynamic>;
          }
          throw const TestFailure('the stream ended');
        }

        final first = await next();
        edit('ui/pages/index.lynd', page('second'));
        final second = await next();
        expectTrue(second['code'] != first['code']);
        expect(second['changed'], ['ui/pages/index.lynd']);
        expectContains((await served.get('/', html)).$2, 'second one');

        edit('lib/a.dart', "String word() => 'two';");
        await next();
        expectContains((await served.get('/', html)).$2, 'second two');

        for (final (code, message) in [
          (page('x').replaceAll('</p>', '</b>'), 'index.lynd:4:'),
          (page('x', "  int n = 'x';"), "index.lynd:3:1: A value of type 'String'"),
        ]) {
          edit('ui/pages/index.lynd', code);
          await next();
          final (status, body) = await served.get('/', html);
          expect(status, 500);
          expectContains(body.replaceAll('&#039;', "'"), message);
          expect((await served.get('/api/me')).$1, 200, 'the app before the error goes on');
          await served.until(message, seconds: 1);
        }
        edit('ui/pages/index.lynd', page('third'));
        await next();
        expectContains((await served.get('/', html)).$2, 'third two');

        edit('public/app.css', 'p{color:red}');
        final css = await next();
        expectTrue(css['css'] != first['css']);
        expect((await served.get('/api/me', {'cookie': cookie})).$2, '{"user":{"id":7}}');
        unawaited(events.cancel()); // (before Dart 3.6 it waits for the end of the stream)
      } finally {
        await served.stop();
        dir.deleteSync(recursive: true);
      }
    });

    test('a second change within the same second is seen', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
      final project = LynProject(_write(dir, {'ui/pages/index.lynd': 'LynNode Index() { return (<p>a</p>); }'}, const {}, true))..compileAll();
      try {
        final file = File('${dir.path}/ui/pages/index.lynd');
        final time = file.lastModifiedSync();
        file
          ..writeAsStringSync('LynNode Index() { return (<p>b</p>); }')
          ..setLastModifiedSync(time);
        expect(await project.reloadIfChanged(), true);
      } finally {
        project.dispose();
        dir.deleteSync(recursive: true);
      }
    });

    test('a server that listens by itself streams too', () async {
      final events = StreamController<String>();
      final app = LynApp()..registerEndpoint('/events', 'events', (r) => LynResponse.sse(events.stream));
      final server = await app.listen(port: 0);
      final client = HttpClient();
      try {
        final res = await (await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}/events'))).close();
        final got = StreamIterator(res.transform(utf8.decoder));
        await got.moveNext();
        events.add('data: 1\n\n');
        expectTrue(await got.moveNext().timeout(const Duration(seconds: 3)));
        expect(got.current, 'data: 1\n\n');
        await events.close();
        expect(await got.moveNext(), false);
      } finally {
        client.close(force: true);
        await app.close();
      }
    });
  });

  group('Service nodes', () {
    const app = {
      'ui/pages/index.lynd': """
@Service('billing') @RateLimit(max: 1, perSeconds: 60) Dict charge(int n) => {'n': n, 'by': Mesh.selfName()};
@Service('billing') Dict refund(int n) => {'refunded': n};
LynNode Index() { var r = state(null); return (<button onClick={() { r = charge(1); }}>go</button>); }
""",
    };

    test('a service function that no page calls is not there for a browser, alone or in a batch', () async {
      await _withApp(app, (a) async {
        expect((await a.rpc('charge', [1])).status, 200);
        final refund = await a.rpc('refund', [1]);
        expect(refund.status, 404, refund.body);
        final batch = await a.send('POST', '/_lyn/rpc', headers: {..._json, 'x-lyn-rpc': '1'}, body: '{"batch":[{"fn":"refund","args":[1]}]}');
        expectContains(batch.body, '"status":404');
        expectTrue(!batch.body.contains('refunded'));
        // A service's name in the split list doesn't open the way to its node either
        Mesh.register('billing', ['http://127.0.0.1:1']);
        try {
          expect((await a.rpc('refund', [1])).status, 404);
        } finally {
          Mesh.reset();
        }
      });
    });

    test('lynd serve --service starts a node that answers signed calls only, and counts their visitors', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
      _write(dir, app);
      final port = await freePort();
      final proc = await Process.start('bin/lynd', ['serve', '--dir', dir.path, '--port', '$port', '--service', 'billing'],
          environment: {'INTERNAL_SERVICE_KEY': 'k' * 40});
      final client = HttpClient();
      Future<(int, String)> call(Map<String, String> headers, [String fn = 'charge']) async {
        final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port/_lyn/rpc'));
        final all = {..._json, 'x-lyn-rpc': '1', ...headers};
        all.forEach(req.headers.set);
        req.write('{"fn":"$fn","args":[1]}');
        final res = await req.close();
        return (res.statusCode, await utf8.decodeStream(res));
      }

      try {
        await proc.stdout.transform(utf8.decoder).firstWhere((l) => l.contains('running at'));
        expect((await call({})).$1, 401);
        Env.set('INTERNAL_SERVICE_KEY', 'k' * 40);
        Future<(int, String)> signed(String ip) => call({
              'authorization': 'Bearer ${ServiceAuth.issue(callerService: 'gateway', targetService: 'billing', rawBody: '{"fn":"charge","args":[1]}', clientIp: ip)}',
            });
        final (status, body) = await signed('203.0.113.1');
        expect(status, 200, body);
        expectContains(body, '"by":"billing"');
        expect((await signed('203.0.113.1')).$1, 429);
        expect((await signed('203.0.113.2')).$1, 200, 'another visitor has a count of their own');
        final refund = await call({
          'authorization': 'Bearer ${ServiceAuth.issue(callerService: 'gateway', targetService: 'billing', rawBody: '{"fn":"refund","args":[1]}')}',
        }, 'refund');
        expect(refund.$1, 200, refund.$2);
        expectContains(refund.$2, '"refunded":1');
        expect((await call({}, 'refund')).$1, 401);
      } finally {
        client.close(force: true);
        proc.kill();
        await proc.exitCode;
        Env.reset();
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('Studio', () {
    const app = {
      'bootstrap.dart': '''
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) {
  Db.connect('sqlite:\${app.config.root}/s.sqlite');
  Schema.create('users', (t) { t.id(); t.string('name'); t.string('role'); t.string('password_hash'); });
  if (Db.table('users').count() == 0) Db.table('users').insert({'name': 'Ada', 'role': 'boss', 'password_hash': 'hash-of-ada'});
  Auth.defineGate('admin', (user, args) => user['role'] == 'boss');
  LynQueue.register('bad', (j) => throw StateError('broken'));
  LynQueue.register('good', (j) => {'rows': 3});
  if (LynQueue.stats()['total'] == 0) { LynQueue.dispatch('bad', {}, maxAttempts: 1); LynQueue.dispatch('good', {}); }
}
''',
      'migrations/1_tags.dart': '''
import 'package:lyn_dart/lyn_dart.dart';
final migration = Migration(name: '1_tags', up: () => Schema.create('tags', (t) { t.id(); }), down: () => Schema.dropIfExists('tags'));
''',
      'ui/pages/index.lynd': "LynNode Home() { int n = 0; return (<button onClick={() { n = add(n); }}>{n}</button>); }",
      'ui/pages/team/[id].lynd': "@Auth('boss') LynNode Team(String id) { return (<p>{id}</p>); }",
      'ui/api/app.lynd': '''
@Route('/api/crash') Dict crash() => throw StateError('kaput');
@Route('/api/me') Dict me() => {'name': Auth.user()?['name']};
@RateLimit(max: 5, perSeconds: 60) int add(int a, {int b = 1}) => a + b;
''',
    };
    const post = {'x-lyn-studio': '1', 'content-type': 'application/json'};

    test('its API answers in the shapes that its page reads', () async {
      await _withApp(app, dev: true, (app) async {
        Future<dynamic> api(String path, [Map<String, dynamic>? body]) async {
          final res = body == null
              ? await app.get('/_lyn/studio/api/$path')
              : await app.send('POST', '/_lyn/studio/api/$path', headers: post, body: jsonEncode(body));
          return jsonDecode(res.body);
        }

        final page = (await app.get('/_lyn/studio')).body;
        expect(page.contains('function switchTab') && !page.contains('__LYN_STUDIO__'), true);
        // The component graph: its tab, and the view every Lyn port shares
        expect([page.contains('data-tab="graph"'), page.contains('window.LynGraph')], [true, true]);
        final graphRes = await app.get('/_lyn/studio/api/graph');
        expect(graphRes.status, 200);
        final graph = jsonDecode(graphRes.body);
        expect({for (final c in graph['components']) c['id']: [c['kind'], c['route']]},
            {'Home': ['page', '/'], 'Team': ['page', '/team/[id]']});
        expect(graph['components'].firstWhere((c) => c['id'] == 'Team')['props'],
            [{'name': 'id', 'type': 'String', 'required': true, 'default': null}]);

        final overview = await api('overview');
        expect([overview['pagesCount'], overview['endpointsCount'], overview['serverFunctionsCount']], [2, 2, 1]);
        expect([overview['componentsCount'], overview['interactiveComponentsCount'], overview['dbDriver']], [2, 1, 'sqlite']);

        final routes = await api('routes');
        expect(routes['pages'].firstWhere((p) => p['component'] == 'Team')['attributes'], ["@Auth('boss')"]);
        expect(routes['serverFunctions'].single['attributes'], ['@RateLimit(max: 5, perSeconds: 60)']);
        expect(routes['serverFunctions'].single['params'].first['name'], 'a');

        final users = (await api('db/tables'))['tables'].firstWhere((t) => t['name'] == 'users');
        expect([users['rows'], for (final c in users['columns']) c['name']], [1, 'id', 'name', 'role', 'password_hash']);
        expect((await api('db/rows?table=users'))['items'].single['name'], 'Ada');

        expect((await api('migrations'))['migrations'].single['status'], 'pending');
        await api('migrations/run', {});
        expect((await api('migrations'))['migrations'].single['status'], 'ran');

        expect((await api('queue/work', {}))['processed'], 2);
        final queue = await api('queue');
        expect([queue['failed'].single['name'], queue['stats']['failed']], ['bad', 1]);
        expect((await api('queue/retry', {'id': queue['failed'].single['id']}))['retried'], 1);

        await api('impersonation/start', {'id': 1});
        expect(jsonDecode((await app.get('/api/me')).body), {'name': 'Ada'});
        await api('impersonation/stop', {});
        expect(jsonDecode((await app.get('/api/me')).body), {'name': null});

        expect((await api('diagnostics'))['problems'], const []);
        File('${app.dir.path}/ui/bad.lynd').writeAsStringSync('LynNode Bad() => (<p>');
        final problems = (await api('diagnostics'))['problems'];
        expect(problems.first['file'], 'ui/bad.lynd');

        File('${app.dir.path}/ui/bad.lynd').deleteSync();
        expect((await api('ui/crud', {'model': 'users'}))['path'], 'ui/pages/users.lynd');
        expectContains((await api('ui/crud', {'model': 'users'}))['error'], 'exists already', 'an existing file is kept');

        // The page of a table with secrets: neither what it sends nor what it saves has them, or who may do what
        final source = File('${app.dir.path}/ui/pages/users.lynd').readAsStringSync();
        expectContains(source, '// Left out, but the table wants a value in a new row, so set it in saveUsers(): role, password_hash\n');
        final made = LynProject(LynConfig.load(app.dir.path, dev: true, studio: true)); // (as after a reload)
        final reloaded = _App(app.dir, made);
        Future<LynResponse> ask(String method, String uri, [Map<String, Object?>? body]) =>
            reloaded.send(method, uri, headers: const {'content-type': 'application/json', 'x-lyn-rpc': '1', 'x-lyn-studio': '1'}, body: body == null ? null : jsonEncode(body));
        // The page of the accounts is for admins, whatever was ticked
        expect((await ask('GET', '/users')).status, 401);
        expect((await ask('POST', '/_lyn/studio/api/impersonation/start', {'id': 1})).status, 200);
        final sent = [(await ask('GET', '/users')).body, (await ask('POST', '/_lyn/rpc', {'fn': 'listUsers', 'args': ['', 1]})).body];
        for (final body in sent) {
          expectContains(body, 'Ada');
          for (final kept in ['hash-of-ada', 'boss']) {
            expect(body.contains(kept), false, '$kept in $body');
          }
        }
        final saved = await ask('POST', '/_lyn/rpc', {'fn': 'saveUsers', 'args': [1, {'name': 'Ada L.', 'role': 'member', 'password_hash': 'x'}, false]});
        expect(jsonDecode(saved.body)['result'], 1);
        final file = Db.connect('sqlite:${app.dir.path}/s.sqlite', name: 'the-file', isDefault: false);
        final ada = Db.table('users', 'the-file').where('id', 1).first()!;
        file.close();
        expect([ada['name'], ada['role'], ada['password_hash']], ['Ada L.', 'boss', 'hash-of-ada']);
        made.dispose();
      });
    });

    test('the profiler keeps the status, the handler, the user and the error, and no secrets', () async {
      await _withApp(app, dev: true, (app) async {
        await app.get('/api/crash?token=abc123');
        await app.get('/team/7');
        await app.get('/nope');
        final raw = (await app.get('/_lyn/studio/api/profiler')).body;
        expect(raw.contains('abc123'), false);
        final entries = jsonDecode(raw)['entries'] as List;
        expect([for (final e in entries) e['status']], [404, 401, 500]);
        expect(entries.last['error'], 'Bad state: kaput');
        expect(entries.last['route']['handler'], 'crash');
      });
    });
  });

  group('AppTester', () {
    test('actingAs signs the requests in', () async {
      final app = LynApp(LynConfig.load(Directory.systemTemp.path));
      app.registerEndpoint('/api/me', 'me', (r) => {'name': Auth.user()?['name'], 'boss': Auth.can('boss')});
      Auth.defineGate('boss', (user, args) => user['role'] == 'boss');
      final t = AppTester(app);
      t.actingAs({'id': 7, 'name': 'Ada', 'role': 'boss'});
      expect((await t.get('/api/me')).json(), {'name': 'Ada', 'boss': true});
      t.actingAs(null);
      expect((await t.get('/api/me')).json(), {'name': null, 'boss': false});
    });
  });

  group('Components that refuse', () {
    test('what stands inside them is not rendered, and nothing of it is in the page', () async {
      const files = {
        'bootstrap.dart': '''
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) => Auth.defineGate('boss', (user, args) => user['role'] == 'boss');
''',
        'ui/components/all.lynd': '''
@Permission('secret.see', fallback: '<p>No access</p>') LynNode Vault({LynNode children = LynNode.empty}) { return (<section>{children}</section>); }
@Auth() LynNode Members({LynNode children = LynNode.empty}) { return (<section>{children}</section>); }
@Auth('boss') LynNode Bosses({LynNode children = LynNode.empty, String note = ''}) { return (<section>{children}</section>); }
LynNode Box({LynNode children = LynNode.empty}) { return (<div>{children}</div>); }
List<String> asked = [];
String secret(String from) { asked.add(from); return 'STATE-' + from; }
LynNode Inner({String mark = ''}) { Page.head('<meta name="m" content="HEAD">'); var v = state(secret(mark)); return (<button onClick={() { v = 'CODE'; }}>{v}</button>); }
''',
        'ui/pages/index.lynd': '''
LynNode Index() { return (<main><Vault><Box><Inner mark="A" /></Box></Vault><Members><Inner mark="B" /></Members><Bosses note={secret('N')}><Inner mark="C" /></Bosses>
  <Box permission="secret.see"><Inner mark="D" /></Box></main>); }
''',
        'ui/pages/own.lynd': '''
LynNode Own() { var n = state(0); final rows = [{'id': 1, 'name': secret('R')}]; final name = secret('S');
  return (<main><b onClick={() { n++; }}>{n}</b><Vault><button onClick={() { n = name.length; }}>{n > 0 ? rows[0]['name'] : ''}</button></Vault></main>); }
''',
        'ui/api/a.lynd': '''
@Route('/api/in') Dict signIn(String role) { Auth.login({'id': role, 'role': role, 'permissions': role == 'boss' ? ['secret.*'] : []}); return {}; }
@Route('/api/asked') List<String> askedFor() { final out = [...asked]; asked.clear(); return out; }
''',
      };
      await _withApp(files, (app) async {
        Future<List<dynamic>> asked() async => jsonDecode((await app.get('/api/asked')).body) as List;
        final guest = (await app.get('/')).body;
        expectContains(guest, 'No access');
        for (final part in ['STATE', 'CODE', 'HEAD', 'data-pe-state', '__lyn.register']) {
          expectNotContains(guest, part);
        }
        expect(await asked(), [], 'it is not even rendered');

        final own = (await app.get('/own')).body;
        expectNotContains(own, 'STATE');
        await app.get('/api/in?role=member');
        final member = (await app.get('/')).body;
        expectContains(member, 'STATE-B');
        for (final mark in ['A', 'C', 'D', 'N']) {
          expectNotContains(member, 'STATE-$mark');
        }
        await app.get('/api/in?role=boss');
        final boss = (await app.get('/')).body;
        for (final mark in ['A', 'B', 'C', 'D']) {
          expectContains(boss, 'STATE-$mark');
        }
        expectContains((await app.get('/own')).body, '"STATE-R"');
      });
    });
  });

  group('Roles in the admin console', () {
    test('who gets in cannot give themselves more: full access, or admin.rbac within what one holds', () async {
      const files = {
        'bootstrap.dart': '''
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) {
  Db.connect('sqlite:\${app.config.root}/a.sqlite');
  Permissions.ensureTables();
  if (Permissions.listRoles().isEmpty) {
    final support = Permissions.createRole('support', 'Support', permissions: ['console', 'tickets.*']);
    final manager = Permissions.createRole('manager', 'Manager', permissions: ['console', 'admin.rbac', 'tickets.read']);
    final boss = Permissions.createRole('boss', 'Boss', permissions: ['*']);
    Permissions.assignRoleToUser('sam', support['id'] as int);
    Permissions.assignRoleToUser('rita', manager['id'] as int);
    final bosses = Permissions.createUserGroup('bosses', 'Bosses');
    Permissions.assignRoleToGroup(bosses['id'] as int, boss['id'] as int);
    Permissions.addUserToGroup(bosses['id'] as int, 'root');
  }
  app.admin(ability: 'console');
}
''',
        'ui/api/a.lynd': '''
@Route('/api/in') Dict signIn(String id) { Auth.login({'id': id}); return {}; }
@Route('/api/may') bool may(String key) => isAllowed(key);
''',
      };
      await _withApp(files, (app) async {
        Future<(int, dynamic)> rbac(String path, [Map<String, dynamic>? body, String method = 'POST']) async {
          final res = body == null
              ? await app.get('/_lyn/admin/api/rbac$path', _admin)
              : await app.send(method, '/_lyn/admin/api/rbac$path', headers: _admin, body: jsonEncode(body));
          return (res.status, jsonDecode(res.body));
        }

        Future<dynamic> schema() async => jsonDecode((await app.get('/_lyn/admin/api/schema', _admin)).body);
        const support = 1, manager = 2, boss = 3, bosses = 1;

        await app.get('/api/in?id=sam');
        expect((await schema())['rbacSummary'], {'permissions': 0, 'roles': 0, 'groups': 0});
        for (final (path, body) in <(String, Map<String, dynamic>?)>[
          ('', null),
          ('/inspect?userId=root', null),
          ('/roles', {'name': 'Mine', 'permissions': ['*']}),
          ('/roles', {'id': support, 'name': 'Support', 'permissions': ['*']}),
          ('/groups', {'id': bosses, 'name': 'Bosses', 'memberIds': ['sam']}),
          ('/permissions', {'key': 'admin.rbac'}),
        ]) {
          expect((await rbac(path, body)).$1, 403, '$path $body');
        }
        expect((await rbac('/roles', {'id': manager}, 'DELETE')).$1, 403);

        await app.get('/api/in?id=rita');
        expect((await schema())['rbacSummary']['roles'], 3);
        expect((await rbac('')).$1, 200);
        final (made, answer) = await rbac('/roles', {'name': 'Reader', 'permissions': ['tickets.read']});
        expect(made, 200);
        final reader = answer['role']['id'] as int;
        for (final (path, body) in <(String, Map<String, dynamic>)>[
          ('/roles', {'name': 'Up', 'permissions': ['tickets.*']}),
          ('/roles', {'name': 'Up', 'permissions': ['tickets.read|*']}),
          ('/roles', {'id': reader, 'name': 'Reader', 'permissions': ['tickets.read', 'orders.view']}),
          ('/roles', {'id': support, 'name': 'Renamed'}),
          ('/roles', {'id': boss, 'name': 'Boss', 'permissions': <String>[]}),
          ('/groups', {'name': 'Up', 'roleIds': [boss], 'memberIds': ['rita']}),
          ('/groups', {'id': bosses, 'name': 'Bosses', 'roleIds': <int>[], 'memberIds': ['rita']}),
          ('/groups', {'id': bosses, 'name': 'Bosses', 'memberIds': ['root', 'rita']}),
        ]) {
          expect((await rbac(path, body)).$1, 403, '$path $body');
        }
        expectContains((await rbac('/roles', {'name': 'Up', 'permissions': ['orders.view']})).$2['error'] as String, 'orders.view');
        for (final path in ['/roles', '/groups']) {
          expect((await rbac(path, {'id': path == '/roles' ? boss : bosses}, 'DELETE')).$1, 403, path);
        }
        final group = (await rbac('/groups', {'name': 'Readers', 'roleIds': [reader], 'memberIds': ['tom']})).$2['group'];
        expect((await rbac('/groups', {'id': group['id'], 'name': 'Readers', 'roleIds': [reader, boss]})).$1, 403);
        expect((await app.get('/api/may?key=orders.view')).body, 'false');

        await app.get('/api/in?id=root');
        expect((await rbac('/roles', {'name': 'Up', 'permissions': ['tickets.*']})).$1, 200);
        expect((await rbac('/roles', {'id': support}, 'DELETE')).$2['deleted'], true);
      });
    });
  });

  group('Page parameters', () {
    test('what does not fit is a 404 in the path and a 400 in the query, never 0', () async {
      await _withApp({
        'ui/pages/order/[id].lynd': '''
LynNode Order(int id, {int page = 1, double? max, bool open = false, List<String> tag = const [], String note = '', LynNode children = LynNode.empty}) {
  return (<p>{'\$id/\$page/\$max/\$open/\${tag.join('+')}/\$note'}</p>);
}
''',
        'ui/pages/any.lynd': "LynNode Any(Dict props) { return (<p>{props['a']}</p>); }",
        'ui/pages/404.lynd': 'LynNode Missing() { return (<p>No such page</p>); }',
      }, (app) async {
        Future<String> seen(String uri) async {
          final res = await app.get(uri);
          return '${res.status} ${RegExp(r'<p>(.*?)</p>').firstMatch(res.body)?[1] ?? res.body}';
        }

        expect(await seen('/order/7'), '200 7/1/null/false//');
        expect(await seen('/order/7?page=2&max=1.5&open=true&tag=a&tag=b&note=x'), '200 7/2/1.5/true/a+b/x');
        expect(await seen('/order/7?page=&max='), '200 7/1/null/false//', 'an empty one is as good as none');
        expect(await seen('/order/abc'), '404 No such page');
        expect(await seen('/order/1.5'), '404 No such page');
        expect(await seen('/order/7?page=abc'), '400 Argument "page" must be int');
        expect(await seen('/order/7?open=maybe'), '400 Argument "open" must be bool');
        expect(await seen('/order/7?children=x'), '200 7/1/null/false//', 'markup does not come from a URL');
        expect(await seen('/any?a=1'), '200 1');
      });
    });
  });

  test("the guide's example of BrowserSession runs, from the folder of an app", () async {
    final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
    final example = RegExp(r'```dart\n(// test/browser_test\.dart\n.*?)```', dotAll: true).firstMatch(File('docs/testing.md').readAsStringSync())![1]!;
    _write(dir, {
      'ui/pages/index.lynd': 'LynNode Index() { var n = state(0); return (<button onClick={() { n++; }}>{n} clicks</button>); }',
      'test/browser_test.dart': example,
    });
    try {
      expect((await Process.run('bin/lynd', ['build', dir.path])).exitCode, 0);
      final ran = await Process.run(Platform.resolvedExecutable,
          ['--packages=.lyn-cache/.dart_tool/package_config.json', 'test/browser_test.dart'], workingDirectory: dir.path);
      expect('${ran.stdout}${ran.stderr}'.trim(), '1 clicks');
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  test('an app built as the guide says runs alone, in production, with its database, console and errors', () async {
    final root = Directory.current.path;
    final dir = Directory(Directory.systemTemp.createTempSync('lyn_fixes_').resolveSymbolicLinksSync());
    final guide = File('docs/building-and-deploying.md').readAsStringSync();
    final own = RegExp(r'```dart\n(// bin/shop\.dart\n.*?)```', dotAll: true).firstMatch(guide)![1]!;
    final ownBuild = RegExp(r'```bash\n(lynd build\ndart compile exe .*?)```', dotAll: true).firstMatch(guide)![1]!;
    _write(dir, {
      'bin/shop.dart': own,
      'build.sh': 'set -e\nlynd build --exe\n$ownBuild',
      'public/app.css': 'p{}',
      'bootstrap.dart': """
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) {
  Db.connect('sqlite:\${app.config.root}/data.sqlite');
  Schema.create('notes', (t) { t.id(); t.string('body'); });
  Db.table('notes').insert({'body': 'stored'});
  app.admin(title: 'Shop admin');
}
""",
      'ui/pages/index.lynd': "LynNode Index() { var n = state(0); return (<main><button onClick={() { n++; }}>{n}</button>{Db.table('notes').first()!['body']}</main>); }",
      'ui/api/a.lynd': "@Route('/api/crash') Dict crash() =>\n  throw StateError('kaput');",
    });
    final port = await freePort();
    final env = {'PATH': '$root/bin:${Platform.environment['PATH']}', 'APP_ENV': 'production', 'PORT': '$port',
      'APP_KEY': 'k' * 40, 'LYN_ADMIN_PASSWORD': 'secret'};
    Process? server;
    final client = HttpClient();
    try {
      final built = await Process.run('sh', ['build.sh'], workingDirectory: dir.path, environment: env);
      expect(built.exitCode, 0, '${built.stdout}${built.stderr}');
      final task = await Process.run('./shop', ['queue:status'], workingDirectory: dir.path, environment: env);
      expect(task.exitCode, 0, '${task.stdout}${task.stderr}');
      // Away from the sources and the repository
      final alone = Directory('${dir.path}/dist').renameSync('${dir.path}_dist');
      server = await Process.start('./server', const [], workingDirectory: alone.path, environment: env);
      final output = StringBuffer();
      server.stdout.transform(utf8.decoder).listen(output.write);
      server.stderr.transform(utf8.decoder).listen(output.write);
      for (var i = 0; i < 100 && !'$output'.contains('Listening'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      Future<(int, String)> get(String path) async {
        final res = await (await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'))).close();
        return (res.statusCode, await utf8.decodeStream(res));
      }

      final (status, page) = await get('/');
      expect(status, 200);
      expectContains(page, 'stored');
      for (final path in [RegExp(r'src="(/_lyn/assets/lyn\.js[^"]*)"').firstMatch(page)![1]!, '/app.css', '/_lyn/health']) {
        expect((await get(path)).$1, 200, path);
      }
      expectContains((await get('/_lyn/admin/login')).$2, 'Sign in to Shop admin');
      expect((await get('/_lyn/studio')).$1, 404);
      expectNotContains((await get('/api/crash')).$2, 'kaput');
      expectContains('$output', 'GET /api/crash: Bad state: kaput\n    at ui/api/a.lynd:');
      alone.deleteSync(recursive: true);
    } finally {
      client.close(force: true);
      server?.kill();
      await server?.exitCode;
      dir.deleteSync(recursive: true);
    }
  });

  group('From the second round of hardening', () {
    LynApp app() => LynApp(LynConfig.load(Directory.systemTemp.path));

    test('ErrorLog.clean takes time in proportion to the message', () {
      for (final text in ['password' * 250, 'a-' * 1000, 'x=' * 1000, '://a:' * 400, 'Bearer ' * 300]) {
        final watch = Stopwatch()..start();
        ErrorLog.clean(text);
        expectTrue(watch.elapsedMilliseconds < 200, '${text.substring(0, 10)}: ${watch.elapsedMilliseconds} ms');
      }
      for (final secret in ['password=hunter2x', '"api_key": "hunter2x"', 'DB_PASSWORD: hunter2x', "{token: 'hunter2x'}", 'Authorization: Basic hunter2x',
        'https://me:hunter2x@example.com/x', 'x-session-token=hunter2x']) {
        expectNotContains(ErrorLog.clean(secret), 'hunter2x', secret);
      }
      expect(ErrorLog.clean('Not found: key 5 of design: blue'), 'Not found: key 5 of design: blue');
    });

    test('personal answers are not for shared caches', () async {
      final a = app()
        ..registerEndpoint('/in', 'in', (r) { Session.put('x', 1); return {}; })
        ..registerEndpoint('/plain', 'plain', (r) => {})
        ..registerEndpoint('/public', 'public', (r) => LynResponse.json({}).withHeader('Cache-Control', 'public, max-age=60'))
        ..registerPage('/', 'Home', (p, r) => const LynNode('<p>x</p>'));
      final t = AppTester(a);
      expect((await t.get('/plain')).header('cache-control'), null);
      expect((await t.get('/')).header('cache-control'), 'private, no-cache', 'it has a token of the session');
      expect((await t.get('/in')).header('cache-control'), 'private, no-cache');
      expect((await t.get('/plain')).header('cache-control'), 'private, no-cache', 'asked with a cookie');
      expect((await t.get('/public')).header('cache-control'), 'public, max-age=60', 'as the app says');
      expect((await t.rpc('none')).header('cache-control'), 'no-store');
    });

    test('a session starts when something is kept in it, and its cookie is never in an answer for shared caches', () async {
      final a = app()
        ..registerEndpoint('/plain', 'plain', (r) => {'x': Session.get('x')})
        ..registerEndpoint('/mixed', 'mixed', (r) {
          Session.put('x', 1);
          return LynResponse.json({}).withHeader('Cache-Control', 'public, max-age=60');
        })
        ..registerPage('/news', 'News', (p, r) {
          Page.header('Cache-Control', 'public, max-age=60');
          return const LynNode('<p>x</p>');
        });
      for (final path in ['/plain', '/news', '/_lyn/health', '/nope', '/_lyn/assets/lyn.js?v=${BrowserRuntime.version()}']) {
        final res = await AppTester(a).get(path);
        expect([for (final c in res.setCookies) if (c.contains('lyn_session')) c], const [], path);
      }
      expect((await AppTester(a).get('/news')).header('cache-control'), 'public, max-age=60');
      final mixed = await AppTester(a).get('/mixed');
      expect(mixed.setCookies.length, 1);
      expect(mixed.header('cache-control'), 'private, no-cache');
    });

    test('permissions granted in a request stay in it', () async {
      Permissions.reset();
      final t = AppTester(app()
        ..registerEndpoint('/grant', 'grant', (r) { Permissions.grant(['a.b']); return {'may': Permissions.allowed('a.b')}; })
        ..registerEndpoint('/may', 'may', (r) => {'may': Permissions.allowed('a.b')}));
      expect((await t.get('/grant')).json(), {'may': true});
      expect((await t.get('/may')).json(), {'may': false});
      Permissions.reset();
    });

    test('rules check the type they are given', () {
      for (final (rule, value) in [
        ('numeric', double.nan), ('numeric', 'NaN'), ('numeric', 'Infinity'), ('numeric|max:5', '1e999'), ('max:3', {'a': 1}), ('min:1', true),
        ('email', ['a@b.c']), ('integer', '12\n x'), ('required|max:2', [1, 2, 3]), ('between:1,9', {'a': 1}),
      ]) {
        expectThrows<ValidationError>(() => validate({'v': value}, {'v': rule}));
      }
      expect(validate({'v': '5.5'}, {'v': 'numeric|min:1'}), {'v': 5.5});
    });

    test('exported cells are text to a spreadsheet, never formulas', () {
      expect(AdminPanel.toCsv([{'=h': '=HYPERLINK("http://x")', 'b': '+1-2', 'c': '@x', 'd': -5, 'e': '-5', 'f': 'ok'}]).trim().split('\n'),
          ["'=h,b,c,d,e,f", "\"'=HYPERLINK(\"\"http://x\"\")\",'+1-2,'@x,-5,-5,ok"]);
      final page = File('lib/src/dev/ui/admin.html').readAsStringSync();
      final fn = RegExp(r'^  const csvText = .*;\n  const escCsv = .*;$', multiLine: true).firstMatch(page)![0]!;
      final ran = Process.runSync('node', ['-e', '$fn console.log([escCsv("=1"), escCsv("-5"), escCsv(-5), escCsv("\\t=1"), escCsv("a")].join("|"))']);
      expect('${ran.stdout}'.trim(), '"\'=1"|"-5"|"-5"|"\'\t=1"|"a"');
    });

    test('guesses at the console are limited by account, and by network for IPv6', () async {
      Env.set('LYN_ADMIN_PASSWORD', 'right');
      RateLimiter.reset();
      try {
        final t = AppTester(app()..admin());
        Future<int> guess(String name, String ip, [String password = 'no']) async => (await t.fromIp(ip).postJson(
            '/_lyn/admin/api/login', {'username': name, 'password': password}, headers: const {'x-lyn-admin': '1'})).status;
        final codes = [for (var i = 0; i < 40; i++) await guess('admin', '198.51.100.$i')];
        expect([codes.first, codes.last], [401, 429]);
        RateLimiter.reset();
        final v6 = [for (var i = 0; i < 12; i++) await guess('u$i', '2001:db8::${i + 1}')];
        expect(v6.last, 429);
        expect(await guess('u99', '2001:db8:1::1'), 401);
      } finally {
        Env.reset();
        RateLimiter.reset();
      }
    });

    test('files that exist are kept, and links are not followed', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
      final outside = File('${dir.path}/outside.txt');
      try {
        _write(dir, {'ui/components/Card.lynd': 'mine', 'ui/pages/about.lynd': 'mine'});
        Link('${dir.path}/ui/components/Box.lynd').createSync(outside.path);
        expect(await _lynd(['make', 'Card', '--dir', dir.path]), 1);
        expect(await _lynd(['make:page', 'about', '--dir', dir.path]), 1);
        expect(File('${dir.path}/ui/components/Card.lynd').readAsStringSync(), 'mine');
        expectThrows<Object>(() => UiKit.installBundle({'format': 'lyn-dart-ui-bundle/v1', 'name': 'Box', 'source': 'LynNode Box() { return (<p>x</p>); }'}, dir.path));
        expect(outside.existsSync(), false);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });

  test('one version everywhere', () {
    String read(String path) => File(path).readAsStringSync();
    expectContains(read('pubspec.yaml'), '\nversion: $lynVersion\n');
    expectContains(read('llms.txt'), '# Lyn Dart (.lynd · v$lynVersion)');
    expectContains(read('SECURITY.md'), '| ${lynVersion.split('.').take(2).join('.')}.x ');
    for (final path in ['README.md', 'docs/README.md', 'docs/limits.md', 'docs/getting-started.md', 'docs/editors.md']) {
      expectContains(read(path), lynVersion, path);
    }
    for (final file in Directory('docs').listSync().whereType<File>()) {
      expectNotContains(file.readAsStringSync(), '0.8.1', file.path);
    }
  });

  group('Errors', () {
    test('lynd serve logs them with their place, and without what came with the request', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_fixes_');
      _write(dir, {
        '.env': 'SHOP_API_KEY=sk-very-secret-value\n',
        'bootstrap.dart': """
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) {
  LynQueue.register('tidy', (job) => throw StateError('no broom, password=hunter2'));
  LynQueue.start();
}
""",
        'ui/pages/order/[id].lynd': "LynNode Order(String id) {\n  final String? none = null;\n  return (<p>{none!}</p>);\n}",
        'ui/api/a.lynd': """
@Route('/api/reset/{token}', methods: ['GET', 'POST'])
Dict reset(String token) =>
  throw Exception('refused with \${Env.get('SHOP_API_KEY')} and Authorization: Bearer abc.def');
@Auth() @Route('/api/closed') Dict closed() => {};
@RateLimit(max: 9, perSeconds: 60) Dict call(String secret) => throw StateError('kaput\\nline two');
@Route('/api/known') Dict known() => throw RpcError('Not today', 409);
@Route('/api/job') Dict job() { LynQueue.dispatch('tidy', {'card': '4242'}, maxAttempts: 1); return {}; }
LynNode Button() { var r = state(''); return (<button onClick={() { r = str(call('x')); }}>go</button>); }
""",
      });
      final served = await Served.start(dir, await freePort());
      try {
        await served.until('running at');
        final (status, page) = await served.get('/order/7?token=QUERYTOKEN');
        expect(status, 500);
        expectContains(page, 'ui/pages/order/[id].lynd:3', 'the error page of development');
        await served.until('GET /order/[id]: ');
        await served.until('ui/pages/order/[id].lynd:3');
        expect((await served.get('/api/reset/PATHTOKEN', {'cookie': 'lyn_session=COOKIESECRET'})).$1, 500);
        await served.until('GET /api/reset/{token}: ');
        await served.until('ui/api/a.lynd:2');
        final rpc = await served.client.postUrl(Uri.parse('http://127.0.0.1:${served.port}/_lyn/rpc'));
        rpc.headers
          ..set('content-type', 'application/json')
          ..set('x-lyn-rpc', '1');
        rpc.write('{"fn":"call","args":["ARGSECRET"]}');
        expect((await rpc.close()).statusCode, 500);
        await served.until('call(): ');
        await served.until('ui/api/a.lynd:5');
        await served.get('/api/job');
        await served.until('Job tidy');
        await served.get('/api/closed');
        await served.get('/api/known');
        await served.get('/nope');
        final log = '${served.output}';
        for (final part in ['QUERYTOKEN', 'PATHTOKEN', 'COOKIESECRET', 'ARGSECRET', 'sk-very-secret-value', 'abc.def', 'hunter2', '4242']) {
          expectNotContains(log, part);
        }
        for (final part in ['/api/closed', 'Not today', '/nope']) {
          expectNotContains(log, part, 'an answer, not an error');
        }
        expect('kaput'.allMatches(log).length, 1, 'once');
        expectNotContains(log, '\nline two', 'a message cannot pretend to be a line of its own');
      } finally {
        await served.stop();
        dir.deleteSync(recursive: true);
      }
    });

    test('ErrorLog.handler takes them over', () async {
      final seen = <(String, Object)>[];
      ErrorLog.handler = (where, error, stack) => seen.add((where, error));
      try {
        final app = LynApp(LynConfig.load(Directory.systemTemp.path));
        app.registerEndpoint('/api/x', 'x', (r) => throw StateError('boom'));
        expect((await AppTester(app).get('/api/x')).status, 500);
        expect([seen.single.$1, '${seen.single.$2}'], ['GET /api/x', 'Bad state: boom']);
      } finally {
        ErrorLog.handler = null;
      }
    });
  });
}

Future<int> _lynd(List<String> args) async => (await Process.run('bin/lynd', args)).exitCode;

class _User extends Model {
  @override
  String get table => 'users';
}
