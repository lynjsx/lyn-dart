/// The Admin Console against the contract of all Lyn ports: its pages, who gets in and for how long, what it lists, runs
/// and refuses.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/admin/admin_items.dart';
import 'harness.dart';
import 'shapes.dart';
import 'studio_fixture.dart';
import 'studio_test.dart' show sharedFile;

const _console = '/_lyn/admin';
const _call = {'x-lyn-admin': '1', 'content-type': 'application/json', 'sec-fetch-site': 'same-origin', 'origin': 'http://localhost:8080'};

extension on StudioApp {
  Future<(int, dynamic)> call(String action, {Object? body, String? method, Map<String, String> headers = const {}, String from = '127.0.0.1'}) async {
    final res = await tester.request(method ?? (body == null ? 'GET' : 'POST'), '$_console/api/$action',
        headers: {..._call, ...headers}, body: body == null ? null : utf8.encode(body is String ? body : jsonEncode(body)), remoteAddr: from);
    final answer = jsonDecode(res.body);
    if (res.status == 200) {
      final name = action.split('?').first;
      if (Shapes.contract.names.contains(name)) expect(Shapes.contract.problems(name, answer), const <String>[], '$action: $answer');
    } else {
      expect([answer['ok'], answer['error'] is String && answer['error'] != ''], [false, true], '$action: $answer');
    }
    return (res.status, answer);
  }

  Future<int> login(String name, [String password = 'pw', String from = '127.0.0.1']) async =>
      (await call('login', body: {'email': name, 'password': password}, from: from)).$1;

  Future<int> schemaStatus([Map<String, String> headers = const {}]) async => (await call('schema', headers: headers)).$1;

  /// What the sign-in page is given.
  Future<Map<String, dynamic>> loginData([Map<String, String> headers = const {}]) async {
    final page = (await tester.get('$_console/login', headers: headers)).body;
    return jsonDecode(RegExp(r'^const LOGIN = (.*);$', multiLine: true).firstMatch(page)![1]!) as Map<String, dynamic>;
  }
}

/// An app with a `users` table: Ada (admin), Bob (member) and Eve (Owner).
void _users() {
  Schema.create('users', (t) {
    t.id();
    t.string('name');
    t.string('email');
    t.string('role');
    t.string('password_hash');
    t.string('api_key').nullable();
  });
  final hash = Auth.hashPassword('pw', iterations: 1000);
  for (final (name, role) in [('Ada', 'admin'), ('Bob', 'member'), ('Eve', ' Owner ')]) {
    Db.table('users').insert({'name': name, 'email': '${name.toLowerCase()}@x.yz', 'role': role, 'password_hash': hash, 'api_key': 'sk-123'});
  }
}

Future<void> _withConsole(Future<void> Function(StudioApp app) body,
        {bool users = true, void Function(LynApp app)? admin, Map<String, dynamic> config = const {}, void Function(LynApp app)? more}) =>
    withStudio(body, config: config, setUp: (app) {
      RateLimiter.reset();
      if (users) _users();
      more?.call(app);
      (admin ?? (app) => app.admin(allowLoopbackDev: true))(app);
    });

Future<dynamic> _ok(List<dynamic> args, Map<String, dynamic> named, LynRequest req) async => {'args': args, 'named': named.keys.toList()};

void registerAdminContractTests() {
  group('The console\'s pages', () {
    test('are those of lyn-php apart from their places, and what fills them can\'t end a script', () async {
      const title = '</script><b>"Shop" & \'Co\'';
      await _withConsole(users: false, admin: (app) => app.admin(allowLoopbackDev: true, title: title), (app) async {
        const shown = '&lt;/script&gt;&lt;b&gt;&quot;Shop&quot; &amp; &#39;Co&#39;';
        for (final (path, file) in [('', 'admin.html'), ('/', 'admin.html'), ('/login', 'admin-login.html')]) {
          final page = await app.tester.get('$_console$path');
          expect(page.status, 200);
          var expected = sharedFile(file).replaceAll('__ADMIN_TITLE__', shown).replaceAll('__ADMIN_PREFIX__', _console).replaceAll('__BASE_JSON__', '"$_console"');
          expected = expected.replaceAll('__LOGIN_JSON__', '{"studioUrl":"/_lyn/studio","devAccounts":[]}');
          expect(page.body, expected, path);
          expect([
            for (final h in ['cache-control', 'x-content-type-options', 'x-frame-options', 'content-security-policy', 'cross-origin-resource-policy', 'referrer-policy'])
              page.header(h),
          ], ['no-store', 'nosniff', 'DENY', "frame-ancestors 'none'", 'same-origin', 'no-referrer']);
        }
        for (final (method, path) in [('POST', '/login'), ('POST', ''), ('DELETE', '/')]) {
          final res = await app.tester.request(method, '$_console$path');
          expect([res.status, res.header('allow')], [405, 'GET, HEAD'], '$method $path');
        }
        expect((await app.tester.request('HEAD', _console)).status, 200);
        expect((await app.tester.get('$_console/other')).status, 404);
        expect((await app.call('nothing')).$1, 404);
      });
    });

    test('an account\'s name can\'t end the script of the sign-in page', () async {
      await _withConsole((app) async {
        Db.table('users').where('id', 1).update({'name': '</script><script>alert(1)</script>\u2028&\'"'});
        final page = (await app.tester.get('$_console/login')).body;
        expectNotContains(page, 'alert(1)</script>');
        expect('</script>'.allMatches(page).length, '</script>'.allMatches(sharedFile('admin-login.html')).length);
        expect((await app.loginData())['devAccounts'], [
          {'id': '1', 'name': '</script><script>alert(1)</script>\u2028&\'"', 'email': 'ada@x.yz', 'role': 'admin'},
          {'id': '3', 'name': 'Eve', 'email': 'eve@x.yz', 'role': ' Owner '},
        ]);
      });
    });

    test('the default title is the app\'s name, and Studio\'s address is asked for each time', () async {
      await _withConsole(users: false, config: {'name': 'Tea'}, (app) async {
        final schema = (await app.call('schema')).$2;
        expect([schema['title'], schema['studioUrl'], schema['mode'], schema['loginAvailable'], schema['user']], ['Tea Admin', '/_lyn/studio', 'dev-loopback', false, null]);
      });
      expect(AdminPanel(router: LynRouter(), rpcRegistry: ServerRegistry(), prefix: '/').prefix, _console);
    });
  });

  group('Who gets into the console', () {
    test('only at a name of this computer, also with a password while developing, and at allowed names', () async {
      Future<List<int>> at(StudioApp app, List<String> hosts) async => [for (final h in hosts) (await app.tester.get('$_console/login', headers: {'host': h})).status];
      const own = ['localhost', 'app.localhost:80', '127.0.0.1:8080', '[::1]:9', '192.168.1.9', ''];
      const others = ['evil.test', 'localhost.evil.test', 'localhost:80@evil.test', '[::1].evil.test', 'tea.test'];
      await _withConsole((app) async {
        expect((await at(app, own)).toSet().toList(), [200]);
        expect((await at(app, others)).toSet().toList(), [403]);
        final refused = await app.tester.get('$_console/login', headers: {'host': 'evil.test'});
        expectContains(refused.body, "does not answer to Host 'evil.test'");
        Env.set('LYN_ADMIN_HOSTS', ' tea.test:8080 , ,');
        expect(await at(app, ['tea.test', 'TEA.test:1', 'evil.test']), [200, 200, 403]);
        Env.set('LYN_ADMIN_PASSWORD', 'secret');
        expect(await at(app, ['tea.test', 'evil.test']), [200, 403], 'with a password');
      });
      await _withConsole(admin: (app) => app.admin(ability: 'x'), (app) async {
        expect((await at(app, others.where((h) => h != 'localhost:80@evil.test' && h != '[::1].evil.test').toList())).toSet().toList(), [200], 'a rule of the app\'s own');
      });
      await _withConsole(admin: (app) => app.admin(ability: 'x', allowedHosts: ['admin.tea.test']), (app) async {
        expect(await at(app, ['admin.tea.test', 'localhost', 'evil.test']), [200, 403, 403]);
      });
    });

    test('its API is for its own page: the header, the site and the origin', () async {
      await _withConsole(users: false, (app) async {
        for (final headers in [
          {'x-lyn-admin': ''}, {'x-lyn-admin': 'true'}, {'sec-fetch-site': 'cross-site'}, {'sec-fetch-site': 'same-site'}, {'sec-fetch-site': 'x'}, //
          {'origin': 'http://evil.test'}, {'origin': 'http://localhost:9999'}, {'origin': 'https://evil.test', 'sec-fetch-site': ''},
        ]) {
          expect((await app.call('schema', headers: headers)).$1, 403, '$headers');
          expect((await app.call('logout', body: {}, headers: headers)).$1, 403, '$headers');
        }
        expect(await app.schemaStatus({'origin': 'null', 'sec-fetch-site': 'none'}), 200);
      });
    });

    test('a guard lets in with true alone', () async {
      var answer = false;
      await _withConsole(admin: (app) => app.admin(guard: (r) => answer), (app) async {
        final page = await app.tester.get(_console);
        expect(page.status, 403);
        expect(page.body, sharedFile('admin-forbidden.html')
            .replaceAll('__ADMIN_TITLE__', 'Lyn Admin')
            .replaceAll('__BASE_JSON__', '"$_console"')
            .replaceAll('__REASON__', 'Your request was rejected by the configured admin guard.'));
        expect(await app.schemaStatus(), 403);
        answer = true;
        final (status, schema) = await app.call('schema');
        expect([status, schema['mode'], schema['loginAvailable']], [200, 'guarded', false]);
      });
    });

    test('an ability asks to sign in, then for the ability; without the console\'s page, at the app\'s own', () async {
      void gates(LynApp app) => Auth.defineGate('office', (user, args) => user['name'] == 'Ada');
      await _withConsole(more: gates, admin: (app) => app.admin(ability: 'office', allowLoopbackDev: true), (app) async {
        expectContains((await app.tester.get(_console)).body, 'const LOGIN = ');
        expect((await app.loginData())['devAccounts'], const [], 'no quick sign-in beside a rule');
        expect((await app.call('dev-login', body: {'id': 1})).$1, 403);
        final (status, answer) = await app.call('schema');
        expect([status, answer['error']], [401, 'Unauthenticated']);
        expect(await app.login('bob@x.yz'), 403);
        expect(await app.schemaStatus(), 401, 'signed out again');
        expect(await app.login('ada@x.yz'), 200);
        expect((await app.call('schema')).$2['mode'], 'guarded');
      });
      await _withConsole(more: gates, admin: (app) => app.admin(ability: 'office', builtInLogin: false), (app) async {
        final res = await app.tester.get(_console);
        expect([res.status, res.header('location')], [302, '/login']);
        app.tester.actingAs({'id': 2, 'name': 'Bob'});
        final page = await app.tester.get(_console);
        expect(page.status, 403);
        expectContains(page.body, 'lacks the required &#39;office&#39; permission');
        expect(await app.schemaStatus(), 403);
        app.tester.actingAs({'id': 1, 'name': 'Ada'});
        expect(await app.schemaStatus(), 200);
      });
    });

    test('nobody, where nothing says who may; nobody signs in without accounts', () async {
      await _withConsole(users: false, admin: (app) => app.admin(), (app) async {
        final page = await app.tester.get(_console);
        expect(page.status, 403);
        expectContains(page.body, 'Nothing says who may use this console');
        expect(await app.schemaStatus(), 403);
        final (status, answer) = await app.call('login', body: {'email': 'a', 'password': 'b'});
        expect(status, 400);
        expectContains(answer['error'] as String, 'No authentication backend configured');
      });
      await _withConsole(users: false, admin: (app) => app.admin(allowLoopbackDev: true, requireLogin: true), (app) async {
        expect(await app.schemaStatus(), 401);
      });
      await _withConsole(admin: (app) => app.admin(allowLoopbackDev: true, requireLogin: false), (app) async {
        expect(await app.schemaStatus(), 200);
        expect((await app.call('schema', from: '192.0.2.1')).$1, 403);
      });
    });
  });

  group('Signing in to the console', () {
    test('with the users table: administrators, by email or in capitals, and both fields', () async {
      await _withConsole((app) async {
        expect([await app.schemaStatus(), await app.login('ada@x.yz', 'no'), await app.login('nobody@x.yz')], [401, 401, 401]);
        for (final body in [{'email': 'ada@x.yz'}, {'password': 'pw'}, {'email': ' ', 'password': 'pw'}, <String, dynamic>{}]) {
          expect((await app.call('login', body: body)).$1, 422, '$body');
        }
        expect((await app.call('login', body: {'email': ['ada@x.yz'], 'password': 'pw'})).$1, 422);
        expect((await app.call('login', body: '[1]')).$1, 400);
        final (method, _) = await app.call('login', method: 'GET');
        expect(method, 405);
        RateLimiter.reset();

        final (status, answer) = await app.call('login', body: {'email': 'bob@x.yz', 'password': 'pw'});
        expect(status, 403);
        expectContains(answer['error'] as String, 'a `role` of admin, super, superadmin, super_admin, owner');
        expect(await app.schemaStatus(), 401);

        final before = app.tester.cookies['lyn_session'];
        final signedIn = await app.call('login', body: {'email': 'ADA@x.yz', 'password': 'pw'});
        expect([signedIn.$1, signedIn.$2], [200, {'ok': true, 'user': {'id': 1, 'name': 'Ada', 'email': 'ada@x.yz', 'role': 'admin'}}]);
        expectTrue(app.tester.cookies['lyn_session'] != before, 'a new session');
        final schema = (await app.call('schema')).$2;
        expect([schema['loggedIn'], schema['loginAvailable'], schema['user']], [true, true, signedIn.$2['user']]);
        expect(await app.login('eve@x.yz'), 200, 'whatever the case of the role');
        expect((await app.call('logout', body: {})).$2, {'ok': true});
        expect(await app.schemaStatus(), 401);
      });
    });

    test('ends when the password or the role changes, or the account goes; and in the app as well', () async {
      await _withConsole(more: (app) => app.registerEndpoint('/me', 'me', (r) => {'id': (Auth.user() as Map?)?['id']}), (app) async {
        Future<Object?> me() async => jsonDecode((await app.tester.get('/me')).body)['id'];
        for (final change in <void Function()>[
          () => Db.table('users').where('id', 1).update({'password_hash': Auth.hashPassword('new', iterations: 1000)}),
          () => Db.table('users').where('id', 1).update({'role': 'owner'}),
          () => Db.table('users').where('id', 1).update({'role': 'member'}),
          () => Db.table('users').where('id', 1).delete(),
        ]) {
          Db.table('users').where('id', 1).delete();
          Db.table('users').insert({'id': 1, 'name': 'Ada', 'email': 'ada@x.yz', 'role': 'admin', 'password_hash': Auth.hashPassword('pw', iterations: 1000)});
          RateLimiter.reset();
          expect(await app.login('ada@x.yz'), 200);
          expect([await app.schemaStatus(), await me()], [200, 1]);
          change();
          expect([await app.schemaStatus(), await me()], [401, null]);
        }
      });
    });

    test('with LYN_ADMIN_*: a password or its hash, for a name in any case, until one of them changes', () async {
      await _withConsole((app) async {
        Env.set('LYN_ADMIN_PASSWORD', 'secret');
        expect([await app.login('ada@x.yz'), await app.login('admin', 'no'), await app.login('Admin', 'secret')], [401, 401, 200]);
        final schema = (await app.call('schema')).$2;
        expect([schema['user'], schema['mode']], [{'id': 'env-admin', 'name': 'admin', 'email': 'admin', 'role': 'admin'}, 'guarded']);
        expect((await app.call('rbac')).$1, 200);
        Env.set('LYN_ADMIN_PASSWORD', 'other');
        expect(await app.schemaStatus(), 401);
        Env.set('LYN_ADMIN_PASSWORD_HASH', Auth.hashPassword('hashed', iterations: 1000));
        Env.set('LYN_ADMIN_EMAIL', 'ops@x.yz');
        expect([await app.login('ops@x.yz', 'other'), await app.login('OPS@x.yz', 'hashed'), await app.schemaStatus()], [401, 200, 200]);
        Env.set('LYN_ADMIN_EMAIL', 'boss@x.yz');
        expect(await app.schemaStatus(), 401);
        for (final key in ['LYN_ADMIN_EMAIL', 'LYN_ADMIN_PASSWORD_HASH', 'LYN_ADMIN_PASSWORD']) {
          Env.unset(key);
        }
        expect(await app.login('ada@x.yz'), 200);
        Env.set('LYN_ADMIN_PASSWORD', 'secret');
        expect(await app.schemaStatus(), 401, 'an account of the table doesn\'t get past a password that was set since');
      });
    });

    test('with an authenticator and with a resolver of the app', () async {
      await _withConsole(
        admin: (app) => app.admin(authenticate: (name, password, r) async => password == 'yes' ? {'id': 'x', 'name': name, 'password': 'p', 'permissions': ['a.*']} : null),
        (app) async {
          expect([await app.login('kim', 'no'), await app.login('kim', 'yes')], [401, 200]);
          final schema = (await app.call('schema')).$2;
          expect(schema['user'], {'id': 'x', 'name': 'kim', 'email': null, 'role': null});
          expect((await app.call('rbac')).$1, 403, 'no administrator');
        },
      );
      await _withConsole(
        more: (app) => Auth.configure(credentialsResolver: (c) => c['username'] == 'root' ? Db.table('users').where('id', 1).first() : null),
        (app) async {
          expect([await app.login('ada@x.yz'), await app.login('root'), await app.schemaStatus()], [401, 200, 200]);
          Db.table('users').where('id', 1).update({'role': 'x'});
          expect(await app.schemaStatus(), 401);
        },
      );
    });

    test('a session without a mark, or with another one, is over', () async {
      await _withConsole(more: (app) {
        app.registerEndpoint('/plant', 'plant', (r) {
          Session.set('_lyn_admin_auth', {'id': 1, 'name': 'Ada', 'role': 'admin'});
          if (r.query['mark'] != null) Session.set('_lyn_admin_mark', r.query['mark']);
          return {};
        });
      }, (app) async {
        for (final mark in ['', '?mark=x', '?mark=quick:', '?mark=quick:x']) {
          await app.tester.get('/plant$mark');
          expect(await app.schemaStatus(), 401, mark);
        }
      });
    });

    test('guesses are held up by address and by account, but not from where the owner signed in', () async {
      await _withConsole((app) async {
        // A local visitor's address would be the same one always: a password lets others in
        Env.set('LYN_ADMIN_PASSWORD', 'secret');
        expect(await app.login('admin', 'secret', '198.51.100.7'), 200);
        final guesses = [for (var i = 0; i < 25; i++) await app.login('admin', 'no', '203.0.113.$i')];
        expect([guesses.take(20).toSet().toList(), guesses.skip(20).toSet().toList()], [[401], [429]]);
        expect(await app.login('admin', 'secret', '203.0.113.200'), 429, 'the right one is held up too');
        expect(await app.login('admin', 'secret', '198.51.100.7'), 200, 'the owner is not');

        RateLimiter.reset();
        final own = [for (var i = 0; i < 11; i++) await app.login('n$i', 'no', '198.51.100.9')];
        expect([own.take(10).toSet().toList(), own.last], [[401], 429]);
        final res = await app.tester.request('POST', '$_console/api/login', headers: _call, body: utf8.encode('{}'), remoteAddr: '198.51.100.9');
        expect([res.status, int.parse(res.header('retry-after')!) > 0], [429, true]);

        final dir = Directory('${app.dir}/limits');
        RateLimiter.useDirectory(dir.path);
        expect([await app.login('admin', 'no'), await app.login('admin', 'secret'), RateLimiter.waitFor('x', max: 1)], [401, 200, 0]);
        RateLimiter.hit('x', maxAttempts: 1);
        expectTrue(RateLimiter.waitFor('x', max: 1) > 0);
        RateLimiter.clear('x');
        expect(RateLimiter.waitFor('x', max: 1), 0);
      });
      RateLimiter.reset();
    });
  });

  group('The quick sign-in', () {
    test('is for the developer at this computer, for an administrator\'s account, and for requests like it', () async {
      await _withConsole((app) async {
        Future<int> quick([Object? body, Map<String, String> headers = const {}, String from = '127.0.0.1']) async =>
            (await app.call('dev-login', body: body ?? {'id': 1}, headers: headers, from: from)).$1;
        expect([await quick(<String, dynamic>{}), await quick({'id': null}), await quick({'id': 2}), await quick({'id': 99}), await quick({'id': true})], [422, 422, 403, 403, 422]);
        expect((await app.call('dev-login', method: 'GET')).$1, 405);
        final (status, answer) = await app.call('dev-login', body: {'id': '1'});
        expect([status, answer['user']], [200, {'id': 1, 'name': 'Ada', 'email': 'ada@x.yz', 'role': 'admin'}]);
        expect(await app.schemaStatus(), 200);

        for (final headers in [
          {'x-forwarded-for': '203.0.113.9'}, {'forwarded': 'for=203.0.113.9'}, {'cf-connecting-ip': '203.0.113.9'}, {'x-forwarded-host': 'abc.ngrok.app'}, //
        ]) {
          expect(await quick({'id': 1}, headers), 403, '$headers');
          expect((await app.tester.get('$_console/login', headers: headers)).status, 403);
        }
        expect(await quick({'id': 1}, const {}, '192.0.2.4'), 403);

        // An allowed name may be a tunnel's: neither the sign-in nor its session work there
        Env.set('LYN_ADMIN_HOSTS', 'tea.test');
        const there = {'host': 'tea.test', 'origin': 'http://tea.test'};
        expect(await quick({'id': 1}, there), 403);
        expect((await app.loginData(there)), {'studioUrl': '/_lyn/studio', 'devAccounts': const <Object>[], 'openAtLocalhost': true});
        expect(await quick(), 200);
        expect(await app.schemaStatus(there), 401);
        expect(await app.schemaStatus(), 401, 'and it is over then');

        // Its session ends with a password, a rule or production
        expect([await quick(), await app.schemaStatus()], [200, 200]);
        Env.set('LYN_ADMIN_PASSWORD', 'secret');
        expect([await app.schemaStatus(), await quick()], [401, 403]);
        expect((await app.loginData())['devAccounts'], const []);
        Env.unset('LYN_ADMIN_PASSWORD');
        expect([await quick(), await app.schemaStatus()], [200, 200]);
        Env.set('APP_ENV', 'production');
        expect([await app.schemaStatus(), await quick()], [401, 403]);
        Env.unset('APP_ENV');

        // ... and when the account changes
        expect(await quick(), 200);
        Db.table('users').where('id', 1).update({'role': 'member'});
        expect(await app.schemaStatus(), 401);
      });
    });

    test('takes the accounts that Studio is given, and none while the app isn\'t in development', () async {
      await withStudio(
        studio: false,
        database: false,
        setUp: (app) => app
          ..studio(impersonationUsersProvider: () => [{'id': 'a', 'name': 'Al', 'role': 'admin'}, {'id': 'b', 'name': 'Bo', 'role': 'member'}])
          ..admin(allowLoopbackDev: true),
        (app) async {
          expect([for (final a in (await app.loginData())['devAccounts'] as List) a['id']], ['a']);
          expect((await app.call('dev-login', body: {'id': 'a'})).$1, 200);
          expect((await app.call('schema')).$2['user'], {'id': 'a', 'name': 'Al', 'email': null, 'role': 'admin'});
          expect((await app.call('dev-login', body: {'id': 'b'})).$1, 403);
        },
      );
      final panel = LynApp(LynConfig.load(Directory.systemTemp.path))..admin(allowLoopbackDev: true);
      final res = await AppTester(panel).postJson('$_console/api/dev-login', {'id': 1}, headers: _call);
      expect(res.status, 403);
    });
  });

  group('What the console lists', () {
    test('items by @Admin, by path, name or guard, and by registration, each with what its page needs', () async {
      await _withConsole(users: false, more: (app) {
        app
          ..registerEndpoint('/api/admin/reports/{id}/summary', 'reportSummary', (r) => {'id': r.routeParams['id']},
              params: const [ParamDef(type: 'int', name: 'id'), ParamDef(type: 'DateTime?', name: 'since')], file: 'ui/api/reports.lynd', line: 7)
          ..registerEndpoint('/api/admin', 'root', (r) => {}, methods: ['POST'], params: const [ParamDef(type: 'UploadedFile', name: 'doc'), ParamDef(type: 'String', name: 'notes')])
          ..registerEndpoint('/shop/admin/stock', 'dropStock', (r) => {}, methods: ['DELETE'], params: const [ParamDef(type: 'String', name: 'sku')])
          ..registerEndpoint('/orders', 'orders', (r) => [], auth: const AuthAnn('shop.admin'))
          ..registerEndpoint('/orders/{id}', 'order', (r) => {})
          ..registerEndpoint('/api/admin/hook', 'hook', (r) => {}, admin: const AdminAnn(hidden: true));
        app.rpc
          ..registerFn('adminTotals', _ok, file: 'ui/api/team-stats.lynd', line: 3)
          ..registerFn('administer', _ok)
          ..registerFn('save', _ok)
          ..registerFn('forNodes', _ok, admin: const AdminAnn(), serviceOnly: true)
          ..registerFn('purgeOldLogs', _ok, admin: const AdminAnn(group: 'Ops', groupOrder: 5, submitLabel: ' '), docSummary: 'Takes them away.', params: const [
            ParamDef(type: 'int', name: 'days', isNamed: true, defaultExpr: '30'),
            ParamDef(type: 'List<String>', name: 'tags', isNamed: true, defaultExpr: 'const <String>[]'),
            ParamDef(type: 'String', name: 'apiToken', isNamed: true, isRequired: true),
            ParamDef(type: 'String?', name: 'webhook', isNamed: true, defaultExpr: "'https://x'"),
            ParamDef(type: 'double', name: 'share'),
            ParamDef(type: 'bool', name: 'all', defaultExpr: 'true'),
            ParamDef(type: 'Dict', name: 'more', defaultExpr: '{}'),
            ParamDef(type: 'String', name: 'when', defaultExpr: 'today()'),
            ParamDef(type: 'LynRequest', name: 'request'),
          ]);
        AdminRegistry.register('ops.flush', (args, r) => args, group: 'ops', label: 'Flush', fields: const {
          'tag': {'options': [{'value': 1, 'label': 'One'}, {'value': 'b'}], 'type': 'nonsense'},
        }, params: const [ParamDef(type: 'String', name: 'tag')], confirmMessage: 'Now?', columns: const ['a'], view: 'import');
        AdminRegistry.register('ops.list', (args, r) => args, group: 'Ops', view: 'table', sampleHeaders: const ['h']);
      }, (app) async {
        final schema = (await app.call('schema')).$2;
        final items = {for (final i in schema['items'] as List) i['id'] as String: i as Map<String, dynamic>};
        expect(items.keys.toList()..sort(), [
          'admin_rpc:purgeOldLogs', 'endpoint:DELETE:/shop/admin/stock', 'endpoint:GET:/api/admin/reports/{id}/summary', 'endpoint:GET:/orders', //
          'endpoint:POST:/api/admin', 'registered:ops.flush', 'registered:ops.list', 'rpc:adminTotals',
        ]);
        List<Object?> of(String id, List<String> keys) => [for (final k in keys) items[id]![k]];
        List<Object?> param(String id, String name, List<String> keys) {
          final p = (items[id]!['params'] as List).firstWhere((p) => p['name'] == name) as Map;
          return [for (final k in keys) p[k]];
        }

        expect(of('endpoint:GET:/api/admin/reports/{id}/summary', ['group', 'type', 'title', 'source', 'autoLoad', 'placeholders', 'discovery', 'fn', 'path', 'danger']),
            ['Reports', 'stats', 'Report Summary', 'ui/api/reports.lynd:7', false, ['id'], 'convention', 'reportSummary', '/api/admin/reports/{id}/summary', false]);
        expect(param('endpoint:GET:/api/admin/reports/{id}/summary', 'id', ['source', 'valueType', 'input', 'step', 'required']), ['path', 'int', 'number', '1', true]);
        expect(param('endpoint:GET:/api/admin/reports/{id}/summary', 'since', ['source', 'required', 'nullable']), ['query', false, true]);
        expect(of('endpoint:POST:/api/admin', ['group', 'type', 'hasUpload', 'method', 'confirm']), ['General', 'form', true, 'POST', null]);
        expect([param('endpoint:POST:/api/admin', 'doc', ['source', 'input', 'valueType']), param('endpoint:POST:/api/admin', 'notes', ['source', 'input'])],
            [['file', 'file', 'mixed'], ['body', 'textarea']]);
        expect(of('endpoint:DELETE:/shop/admin/stock', ['type', 'danger', 'confirm', 'submitLabel']), ['action', true, 'Are you sure you want to run Drop Stock?', 'Run Action']);
        expect(param('endpoint:DELETE:/shop/admin/stock', 'sku', ['source']), ['query']);
        expect(of('endpoint:GET:/orders', ['ability', 'type', 'attributes']), ['shop.admin', 'table', ["@Auth('shop.admin')"]]);
        expect(of('rpc:adminTotals', ['kind', 'group', 'source', 'method', 'path']), ['rpc', 'Team Stats', 'ui/api/team-stats.lynd:3', 'POST', null]);

        const purge = 'admin_rpc:purgeOldLogs';
        expect(of(purge, ['kind', 'type', 'danger', 'description', 'discovery', 'autoLoad', 'submitLabel']), ['admin_rpc', 'log', true, 'Takes them away.', 'attribute', false, 'Load']);
        expect([for (final n in ['days', 'tags', 'apiToken', 'webhook', 'share', 'all', 'more', 'when']) param(purge, n, ['input', 'valueType', 'default', 'required', 'source'])], [
          ['number', 'int', 30, false, 'arg'], ['json', 'array', <Object>[], false, 'arg'], ['password', 'string', null, true, 'arg'], ['url', 'string', 'https://x', false, 'arg'], //
          ['number', 'float', null, true, 'arg'], ['checkbox', 'bool', true, false, 'arg'], ['json', 'array', <String, Object>{}, false, 'arg'], ['text', 'string', null, false, 'arg'],
        ]);
        expect(of('registered:ops.flush', ['kind', 'discovery', 'type', 'confirm', 'columns', 'submitLabel', 'groupSlug']), ['admin_rpc', 'registered', 'import', 'Now?', ['a'], 'Import CSV', 'ops']);
        expect(param('registered:ops.flush', 'tag', ['input', 'options']), ['select', [{'value': '1', 'label': 'One'}, {'value': 'b', 'label': 'b'}]]);
        expect(of('registered:ops.list', ['title', 'columns', 'autoLoad']), ['Ops List', ['h'], true]);
        expect(schema['counts'], {
          'total': 8, 'groups': 6, 'endpoints': 4, 'rpcs': 1, 'adminRpcs': 3, 'byType': {'stats': 1, 'form': 1, 'action': 2, 'table': 2, 'log': 1, 'import': 1}, //
        });
        final ops = (schema['groups'] as List).firstWhere((g) => g['slug'] == 'ops');
        expect([ops['count'], ops['order'], ops['types']], [3, 5, {'log': 1, 'import': 1, 'table': 1}], 'one group, whatever the case of its name');
        expect((schema['groups'] as List).first['slug'], 'ops', 'by groupOrder');
      });
    });

    test('the type that a name tells', () {
      final router = LynRouter();
      final rpc = ServerRegistry();
      const names = {
        'importUsers': 'import', 'kpis': 'stats', 'auditTrail': 'log', 'salesTrend': 'chart', 'getOrder': 'detail', 'serverHealth': 'detail', 'listCatalog': 'table', //
        'runBackup': 'action', 'rename': 'action', 'blogPosts': 'action',
      };
      for (final name in names.keys) {
        rpc.registerFn(name, _ok);
      }
      rpc.registerFn('rate', _ok, params: const [ParamDef(type: 'int', name: 'n')]);
      router.addEndpoint('/bulk', 'load', (r) => {}, methods: const ['POST'], params: const [ParamDef(type: 'UploadedFile', name: 'f')]);
      expect({for (final i in AdminItem.all(router, rpc, includeAll: true)) i.name: i.type}, {'load': 'import', ...names, 'rate': 'form'});
      expect(AdminItem.all(router, rpc), const []);
      expect(AdminItem.all(router, rpc..registerFn('adminX', _ok), autoDiscover: false), const []);
    });

    test('groups that would share an address, or take the console\'s own, get one of their own', () async {
      await _withConsole(users: false, more: (app) {
        AdminRegistry.group('r&d', label: 'R&D', icon: 'x', order: 1, description: 'Labs');
        for (final (i, name) in ['R&D', 'R D', '日本', '한국', 'Overview', 'RBAC', 'Docs', 'R-D'].indexed) {
          AdminRegistry.register('i$i', (a, r) => i, group: name, order: 10 + i);
        }
      }, (app) async {
        final schema = (await app.call('schema')).$2;
        final slugs = {for (final g in schema['groups'] as List) g['name']: g['slug']};
        expect(slugs, {
          'R&D': 'r-d', 'R D': 'r-d-2', '日本': 'general', '한국': 'general-2', 'Overview': 'overview-2', 'RBAC': 'rbac-2', 'Docs': 'docs-2', 'R-D': 'r-d-3', //
        });
        expect((schema['groups'] as List).first['description'], 'Labs');
        for (final i in schema['items'] as List) {
          expect(i['groupSlug'], slugs[i['group'] == 'R&D' ? 'R&D' : i['group']]);
        }
      });
    });
  });

  group('What the console runs', () {
    test('an item with its arguments, and what it refuses', () async {
      await _withConsole(users: false, more: (app) {
        app.registerEndpoint('/api/admin/items/{id}', 'item', (r) => {'id': r.routeParams['id'], 'body': r.jsonMap(), 'method': r.method}, methods: ['PUT']);
        app.registerEndpoint('/api/admin/none', 'none', (r) => LynResponse.json({'error': 'Gone'}, status: 410));
        app.rpc.registerFn('fails', (a, n, r) => throw ValidationError({'name': ['is short']}), admin: const AdminAnn());
        app.rpc.registerFn('refuses', (a, n, r) => throw const RpcError('No', 409, {'why': 'late'}), admin: const AdminAnn());
        AdminRegistry.register('sum', (args, r) => (args['a'] as int) + (args['b'] as int? ?? 0), params: const [
          ParamDef(type: 'int', name: 'a', isRequired: true), ParamDef(type: 'int', name: 'b'), //
        ]);
        AdminRegistry.register('boom', (args, r) => throw StateError('kaput'));
        AdminRegistry.register('secret', (args, r) => 1, ability: 'nobody');
      }, (app) async {
        Future<dynamic> invoke(String id, [Object? args]) async => (await app.call('invoke', body: {'id': id, if (args != null) 'args': args})).$2;
        final answer = await invoke('registered:sum', {'a': '2', 'b': 3});
        expect([answer['ok'], answer['status'], answer['result'], answer['durationMs'] is num], [true, 200, 5, true]);
        expect((answer as Map).keys.toList()..sort(), ['durationMs', 'ok', 'result', 'status']);
        expect((await invoke('registered:sum'))['errors'], {'a': ['A is required']});
        expect((await invoke('registered:sum', {'a': 'x'}))['status'], 400);
        expect((await invoke('endpoint:PUT:/api/admin/items/{id}', {'id': 'a/b ü', 'n': 1}))['result'], {'id': 'a/b ü', 'body': {'n': 1}, 'method': 'PUT'});
        final gone = await invoke('endpoint:GET:/api/admin/none', const <Object>[]);
        expect([gone['status'], gone['error']], [410, 'Gone']);
        final failed = await invoke('admin_rpc:fails');
        expect([failed['status'], failed['errors']], [422, {'name': ['is short']}]);
        final refused = await invoke('admin_rpc:refuses');
        expect([refused['status'], refused['error'], refused['data']], [409, 'No', {'why': 'late'}]);
        expectContains((await invoke('registered:boom'))['error'] as String, 'kaput');
        expect((await invoke('registered:secret'))['result'], 1, 'the owner of the computer may');

        for (final (body, status) in <(Object, int)>[
          (<String, dynamic>{}, 400), ({'id': 'rpc:x'}, 404), ({'id': 'registered:sum', 'args': 'x'}, 422), ({'id': 'registered:sum', 'args': [1]}, 422), //
          ({'id': 5.5}, 404), ({'id': <Object>[]}, 422), ('{', 400), ('null', 400), ('"x"', 400), ({'id': 'registered:sum', 'csv': 1.5, 'args': {'a': 1}}, 200),
        ]) {
          expect((await app.call('invoke', body: body)).$1, status, '$body');
        }
        expect((await app.call('invoke')).$1, 405);
        expect((await app.call('schema', body: {})).$1, 405);
      });
    });

    test('in production, an error tells nothing', () async {
      await _withConsole(users: false, more: (app) => AdminRegistry.register('boom', (args, r) => throw StateError('kaput')), (app) async {
        Env.set('LYN_ADMIN_PASSWORD', 'secret');
        Env.set('APP_ENV', 'production');
        expect(await app.login('admin', 'secret'), 200);
        final (status, answer) = await app.call('invoke', body: {'id': 'registered:boom'});
        expect([status, answer['error']], [500, 'Internal Server Error']);
      });
      // Nor does a sign-in whose own backend fails; while developing it says what
      await _withConsole(users: false, admin: (app) => app.admin(authenticate: (name, password, r) async => throw StateError('ldap://10.0.0.7 is down')), (app) async {
        expect(await app.login('admin', 'secret'), 500);
        expectContains((await app.call('login', body: {'username': 'a', 'password': 'b'})).$2['error'], 'ldap');
        Env.set('APP_ENV', 'production');
        final (status, answer) = await app.call('login', body: {'username': 'a', 'password': 'b'});
        expect([status, answer['error']], [500, 'Internal Server Error']);
      });
    });

    test('its page\'s own calls of endpoints have the user of the console, those of other sites haven\'t', () async {
      await _withConsole(more: (app) {
        app
          ..registerEndpoint('/api/admin/open', 'open', (r) => {'ok': 1}, admin: const AdminAnn())
          ..registerEndpoint('/api/admin/guarded', 'guarded', (r) => {'ok': 1}, admin: const AdminAnn(), auth: const AuthAnn('boss'), permissions: const [PermissionAnn(key: 'x.y')])
          ..registerEndpoint('/api/admin/able', 'able', (r) => {'ok': 1}, admin: const AdminAnn(ability: 'boss'))
          ..registerEndpoint('/api/plain', 'plain', (r) => {'ok': 1}, auth: const AuthAnn('boss'));
      }, (app) async {
        Env.set('LYN_ADMIN_PASSWORD', 'secret');
        Future<List<int>> all([Map<String, String> headers = const {}]) async =>
            [for (final p in ['admin/open', 'admin/guarded', 'admin/able', 'plain']) (await app.tester.get('/api/$p', headers: headers)).status];
        expect(await all(), [401, 401, 401, 401]);
        expect(await app.login('admin', 'secret'), 200);
        expect(await all(), [200, 200, 200, 401], 'only what is the console\'s');
        expect(await all({'sec-fetch-site': 'cross-site'}), [403, 401, 403, 401]);
        Env.set('LYN_ADMIN_PASSWORD', 'changed');
        expect(await all(), [401, 401, 401, 401]);
      });
    });

    test('a table as CSV, from the key that holds its rows', () async {
      await _withConsole(users: false, more: (app) {
        AdminRegistry.register('t', (args, r) => {'total': 1, 'items': [{'a': 1, 'b': '=x'}]});
        AdminRegistry.register('n', (args, r) => 5);
        AdminRegistry.register('rows', (args, r) => args);
      }, (app) async {
        final res = await app.tester.request('POST', '$_console/api/export', headers: _call, body: utf8.encode('{"id":"registered:t"}'));
        expect([res.body, res.header('content-type')], ["a,b\n1,'=x\n", 'text/csv; charset=utf-8']);
        expect((await app.tester.request('POST', '$_console/api/export', headers: _call, body: utf8.encode('{"id":"registered:n"}'))).body, '');
        expect((await app.call('export', body: {'id': 'nope'})).$1, 404);
        final (_, answer) = await app.call('invoke', body: {'id': 'registered:rows', 'csv': '\uFEFFa,b\n1,"x ""y"""\n'});
        expect(answer['result']['rows'], [{'a': '1', 'b': 'x "y"'}]);
      });
    });
  });

  group('Access control of the console', () {
    test('answers what the contract says, and refuses what doesn\'t fit', () async {
      await _withConsole((app) async {
        expect(await app.login('ada@x.yz'), 200);
        final (_, empty) = await app.call('rbac');
        expect([empty['dbAvailable'], empty['roles'], empty['groups'], (empty['users'] as List).first], [true, [], [], {'id': '1', 'name': 'Ada', 'email': 'ada@x.yz', 'role': 'admin'}]);

        final role = (await app.call('rbac/roles', body: {'name': 'Desk', 'permissions': ['Orders.*', 'orders.*']})).$2['role'];
        expect([role['slug'], role['permissions'], role['groupIds'], role['permissionCount']], ['desk', ['orders.*'], [], 1]);
        for (final (action, body, status) in <(String, Object, int)>[
          ('rbac/roles', {'name': ''}, 422), ('rbac/roles', {'name': 'DESK'}, 422), ('rbac/roles', {'name': 'x', 'permissions': 'a'}, 422), //
          ('rbac/roles', {'id': 99, 'name': 'x'}, 422), ('rbac/roles', {'id': '1x', 'name': 'x'}, 422), ('rbac/roles', {'name': {'a': 1}}, 422), ('rbac/roles', '[', 400),
          ('rbac/groups', {'name': 'Sales', 'roleIds': [99]}, 422), ('rbac/groups', {'name': 'Sales', 'roleIds': [role['id'], 'x']}, 422),
          ('rbac/groups', {'name': 'Sales', 'memberIds': [true]}, 422), ('rbac/groups', {'id': 99, 'name': 'x'}, 422),
          ('rbac/permissions', {'key': 'no spaces'}, 422), ('rbac/permissions', {'label': 'x'}, 422),
        ]) {
          expect((await app.call(action, body: body)).$1, status, '$action $body');
        }
        expect((await app.call('rbac')).$2['groups'], const [], 'no half a group stays behind');

        final group = (await app.call('rbac/groups', body: {'name': 'Sales', 'roleIds': ['${role['id']}'], 'memberIds': [2, 'ghost']})).$2['group'];
        expect([group['roleIds'], group['memberIds'], group['effectivePermissions'], group['roles'].single['name']], [[role['id']], ['2', 'ghost'], ['orders.*'], 'Desk']);
        final again = (await app.call('rbac/groups', body: {'id': group['id'], 'name': 'Sales 2', 'slug': 'S 2', 'roleIds': <int>[], 'description': 'd'})).$2['group'];
        expect([again['slug'], again['roleIds'], again['memberIds'], again['description']], ['s-2', [], ['2', 'ghost'], 'd']);
        await app.call('rbac/groups', body: {'id': group['id'], 'name': 'Sales', 'roleIds': [role['id']]});

        final odd = (await app.call('rbac/roles', body: {'name': '管理'})).$2['role'];
        expectContains(odd['slug'] as String, 'role-');
        final permission = (await app.call('rbac/permissions', body: {'key': 'Billing.Pay', 'category': 'Money'})).$2['permission'];
        expect([permission['key'], permission['isCustom'], permission['sources']], ['billing.pay', true, [{'kind': 'custom', 'tag': 'Admin Custom'}]]);

        final (_, seen) = await app.call('rbac/inspect?userId=2&check=orders.x');
        expect([seen['user'], seen['check'], seen['roles'].single['sources']], [{'id': 2, 'name': 'Bob', 'email': 'bob@x.yz', 'role': 'member'}, {'key': 'orders.x', 'allowed': true}, ['group: Sales']]);
        for (final (query, status) in [('', 400), ('?userId=', 400), ('?userId=99', 404), ('?userId=2x', 404), ('?userId=ghost', 404)]) {
          expect((await app.call('rbac/inspect$query')).$1, status, query);
        }

        for (final (action, key) in [('rbac/roles', 'id'), ('rbac/groups', 'id'), ('rbac/permissions', 'key')]) {
          expect((await app.call(action, method: 'DELETE')).$1, 400, action);
          final (status, _) = await app.call(action, method: 'PUT', body: '{}');
          expect(status, 405);
          final value = switch (action) { 'rbac/roles' => role['id'], 'rbac/groups' => group['id'], _ => 'billing.pay' };
          expect((await app.call('$action?$key=$value', method: 'DELETE')).$2, {'ok': true, 'deleted': true}, action);
          expect((await app.call(action, method: 'DELETE', body: {key: value})).$2, {'ok': true, 'deleted': false}, action);
        }
        expect((await app.call('rbac', body: {})).$1, 405);
        expect((await app.call('docs')).$2['sections'].map((s) => s['id']).join(' '), 'quickstart discovery attributes groups types fields csv rbac security');
      });
    });

    test('without a database it is kept in memory; and an account of any id can be looked at who has a role', () async {
      await withStudio(database: false, setUp: (app) => app.admin(allowLoopbackDev: true), (app) async {
        final role = (await app.call('rbac/roles', body: {'name': 'Desk', 'permissions': ['a.b']})).$2['role'];
        final (_, state) = await app.call('rbac');
        expect([state['dbAvailable'], (state['roles'] as List).length, state['users']], [false, 1, []]);
        Permissions.assignRoleToUser('sam', role['id'] as int);
        final (_, seen) = await app.call('rbac/inspect?userId=sam');
        expect([seen['user'], seen['permissions'], seen['roles'].single['sources']], [{'id': 'sam'}, ['a.b'], ['direct assignment']]);
        expect((await app.call('rbac/inspect?userId=tom')).$1, 404);
      });
    });

    test('a role or group that isn\'t there is refused, and all of a change is taken back', () async {
      for (final database in [true, false]) {
        await withStudio(database: database, setUp: (app) => app.admin(allowLoopbackDev: true), (app) async {
          Future<String> state() async => jsonEncode((await app.call('rbac')).$2);
          final role = (await app.call('rbac/roles', body: {'name': 'Desk', 'permissions': ['a.b']})).$2['role']['id'] as int;
          final group = (await app.call('rbac/groups', body: {'name': 'Sales', 'roleIds': [role], 'memberIds': ['sam']})).$2['group']['id'] as int;
          final before = await state();
          for (final (action, body, why) in <(String, Object, String)>[
            ('rbac/roles', {'id': 9, 'name': 'x', 'permissions': ['c']}, 'Role #9 not found.'), ('rbac/groups', {'id': 9, 'name': 'x'}, 'User group #9 not found.'), //
            ('rbac/groups', {'id': group, 'name': 'Other', 'roleIds': [role, 9], 'memberIds': <String>[]}, 'Role #9 not found.'),
            ('rbac/groups', {'name': 'New', 'roleIds': [9]}, 'Role #9 not found.'),
          ]) {
            final (status, answer) = await app.call(action, body: body);
            expect([status, answer['error']], [422, why], '$action $body');
          }
          // Each with row "role" there, which a careless comparison would find
          for (final id in ['$role.0', '${role}x', '+$role', role + 0.5, true, [role], {'id': role}]) {
            expect((await app.call('rbac/roles', body: {'id': id, 'name': 'Odd'})).$1, 422, '$id');
            expect((await app.call('rbac/roles', method: 'DELETE', body: {'id': id})).$1, 422, '$id');
            expect((await app.call('rbac/groups', body: {'id': group, 'name': 'Sales', 'roleIds': [id]})).$1, 422, '$id');
          }
          expect((await app.call('rbac/roles', method: 'DELETE', body: {'id': 9})).$2['deleted'], false);
          expect(await state(), before);

          for (final (act, why) in <(void Function(), String)>[
            (() => Permissions.assignRoleToUser('sam', 9), 'Role #9'), (() => Permissions.setRolePermissions(9, ['x']), 'Role #9'), (() => Permissions.updateRole(9, name: 'x'), 'Role #9'), //
            (() => Permissions.setGroupMembers(9, ['sam']), 'User group #9'), (() => Permissions.setGroupRoles(9, []), 'User group #9'), (() => Permissions.updateUserGroup(9, name: 'x'), 'User group #9'),
          ]) {
            expect('${expectThrows(act)}'.contains(why), true, why);
          }
          expect(await state(), before);
          expect(Permissions.deleteUserGroup(9), false);
          // In a change that is taken back, nobody keeps what it gave
          expectThrows(() => Permissions.atomically(() {
                if (Db.hasConnection) Permissions.setRolePermissions(role, ['a.b', 'much.more']);
                Permissions.effectivePermissions(user: {'id': 'sam'});
                throw StateError('no');
              }));
          expect(Permissions.effectivePermissions(user: {'id': 'sam'}), ['a.b']);
        });
      }
    });

    test('roles are given and taken one by one, and only those', () async {
      for (final database in [true, false]) {
        await withStudio(database: database, (app) async {
          int role(String name) => Permissions.createRole(name, name, permissions: ['$name.all'])['id'] as int;
          int group(String name) => Permissions.createUserGroup(name, name)['id'] as int;
          final (a, b, sales, desk) = (role('a'), role('b'), group('sales'), group('desk'));
          List<String> of(String user) => Permissions.effectivePermissions(user: {'id': user});
          for (var twice = 0; twice < 2; twice++) {
            Permissions.assignRoleToGroup(sales, a);
            Permissions.assignRoleToGroup(sales, b);
            Permissions.assignRoleToGroup(desk, a);
            Permissions.addUserToGroup(sales, 'sam');
            Permissions.addUserToGroup(sales, 'tom');
            Permissions.addUserToGroup(desk, 7);
            Permissions.assignRoleToUser('sam', b);
            Permissions.assignRoleToUser('eve', a);
          }
          if (database) expect([Db.table(Permissions.tableGroupRoles).count(), Db.table(Permissions.tableGroupMembers).count(), Db.table(Permissions.tableUserRoles).count()], [3, 3, 2]);
          expect([of('sam'), of('tom'), of('7'), of('eve')], [['a.all', 'b.all'], ['a.all', 'b.all'], ['a.all'], ['a.all']]);
          Permissions.removeRoleFromGroup(sales, b);
          expect([of('sam'), of('tom'), of('7')], [['a.all', 'b.all'], ['a.all'], ['a.all']]);
          Permissions.removeUserFromGroup(sales, 'sam');
          expect([of('sam'), of('tom')], [['b.all'], ['a.all']]);
          expect([Permissions.deleteRole(a), Permissions.deleteRole(a), of('tom'), of('7'), of('eve')], [true, false, const [], const [], const []]);
          expect([Permissions.deleteUserGroup(desk), Permissions.deleteUserGroup(desk), [for (final g in Permissions.listUserGroups()) g['slug']]], [true, false, ['sales']]);

          Permissions.saveCustom('x.y');
          Permissions.setRolePermissions(b, ['x.y', 'z']);
          expect([Permissions.deleteCustom('X.y'), Permissions.deleteCustom('x.y'), Permissions.rolePermissions(b)], [true, false, ['z']]);
          if (database) {
            Db.execute('CREATE TRIGGER no BEFORE INSERT ON ${Permissions.tablePermissions} BEGIN SELECT RAISE(ABORT, \'full\'); END');
            expectThrows(() => Permissions.saveCustom('new.key'));
            expect(Permissions.catalog(), const [], 'one that was not stored isn\'t there');
          }
        });
      }
    });

    test('what an earlier role or group left behind belongs to nobody', () async {
      await _withConsole(users: false, (app) async {
        final role = (await app.call('rbac/roles', body: {'name': 'Desk', 'permissions': ['a.b']})).$2['role']['id'] as int;
        final group = (await app.call('rbac/groups', body: {'name': 'Sales', 'roleIds': [role], 'memberIds': ['sam']})).$2['group']['id'] as int;
        // (as an app does that deletes the row by itself; without the second line SQLite never gives an id again)
        void delete(String table, int id) {
          Db.table(table).where('id', id).delete();
          Db.execute('DELETE FROM sqlite_sequence WHERE name = ?', [table]);
          Permissions.clearCache();
        }

        delete(Permissions.tableGroups, group);
        expect(Permissions.effectivePermissions(user: {'id': 'sam'}), const []);
        expect((await app.call('rbac')).$2['roles'].single['groupIds'], const []);
        final next = (await app.call('rbac/groups', body: {'name': 'Guests'})).$2['group'];
        expect([next['id'], next['roleIds'], next['memberIds']], [group, [], []]);

        Permissions.assignRoleToUser('sam', role);
        Permissions.setGroupRoles(group, [role]);
        delete(Permissions.tableRoles, role);
        expect(Permissions.effectivePermissions(user: {'id': 'sam'}), const []);
        expect((await app.call('rbac')).$2['groups'].single['roleIds'], const []);
        final other = (await app.call('rbac/roles', body: {'name': 'Other'})).$2['role'];
        expect([other['id'], other['permissions'], other['groupIds']], [role, [], []]);
        expect(Permissions.effectivePermissions(user: {'id': 'sam'}), const []);
      });
    });

    test('reading makes no tables; a key deleted elsewhere is gone here', () async {
      await _withConsole(users: false, (app) async {
        await app.call('rbac');
        await app.call('schema');
        expect(Permissions.isActive, false);
        expect(Schema.tables(), const []);
        await app.call('rbac/permissions', body: {'key': 'billing.pay'});
        Db.table(Permissions.tablePermissions).delete();
        expect((await app.call('rbac')).$2['permissions'], const []);
      });
    });
  });

  group('The console while the database is down', () {
    const why = "The database can't be reached, so Lyn can't check who may use this console. The server's terminal or log has the details.";
    const down = [
      ('schema', null), ('docs', null), ('rbac', null), ('rbac/inspect?userId=1', null), ('invoke', {'id': 'admin_rpc:listOrders'}), ('export', {'id': 'admin_rpc:listOrders'}), //
      ('rbac/roles', {'name': 'x'}), ('rbac/groups', {'name': 'x'}), ('rbac/permissions', {'key': 'x'}), ('login', {'email': 'a', 'password': 'b'}), ('dev-login', {'id': 1}),
    ];

    /// [body] with a console whose database fails with [error] as long as the switch says so.
    Future<List<String>> without(Object error, void Function(LynApp app) admin, Future<void> Function(StudioApp app, void Function(bool down) set) body) async {
      final log = <String>[];
      ErrorLog.handler = (where, e, stack) => log.add('$where: $e');
      try {
        await withStudio(database: false, config: {'name': 'Tea'}, setUp: (app) {
          RateLimiter.reset();
          app.rpc.registerFn('listOrders', _ok, admin: const AdminAnn());
          admin(app);
        }, (app) async {
          var isDown = true;
          Db.register('default', () => isDown ? throw error : DbConnection(SqliteDbDriver(':memory:')), isDefault: true, dialect: 'mysql');
          await body(app, (down) => isDown = down);
        });
      } finally {
        ErrorLog.handler = null;
      }
      return log;
    }

    test('lets nobody in and says why, without what the driver said: that is in the log', () async {
      for (final error in <Object>[StateError("can't open mysql://app:S3cr/et@1@db.example/x"), DbDriverError("can't open mysql://app:S3cr/et@1@db.example/x")]) {
        final log = await without(error, (app) => app.admin(allowLoopbackDev: true), (app, set) async {
          for (final (action, body) in down) {
            final (status, answer) = await app.call(action, body: body);
            expect([status, answer], [503, {'ok': false, 'error': why}], action);
          }
          for (final action in ['rbac/roles', 'rbac/groups', 'rbac/permissions']) {
            expect((await app.call(action, method: 'DELETE', body: {'id': 1, 'key': 'x'})).$1, 503, action);
          }
          for (final path in ['', '/', '/login', '/other']) {
            final page = await app.tester.get('$_console$path');
            expect([page.status, page.body.contains(why.replaceAll("'", '&#39;'))], [403, true], '$path ${page.body}');
            expectNotContains(page.body, 'db.example');
          }
          // The function itself, called by its own address
          final direct = await app.tester.request('POST', '/_lyn/rpc', headers: {..._call, 'x-lyn-rpc': '1'}, body: utf8.encode('{"fn":"listOrders","args":[]}'));
          expect([direct.status, jsonDecode(direct.body)['error']], [503, why]);

          set(false);
          expect([(await app.call('schema')).$1, (await app.tester.get(_console)).status], [200, 200], 'no table is an answer: there are no accounts');
          _users();
          expect([(await app.call('schema')).$1, await app.login('ada@x.yz'), (await app.call('schema')).$1], [401, 200, 200]);
          // Who is signed in is looked up at every request
          Db.disconnectAll();
          set(true);
          Db.register('default', () => throw error, isDefault: true, dialect: 'mysql');
          expect([(await app.call('schema')).$1, (await app.tester.get(_console)).status], [503, 403]);
        });
        expectTrue(log.isNotEmpty && log.every((l) => l.contains('db.example')), '$log');
      }
    });

    test('a file that is no database is no "there are no accounts"', () async {
      await withStudio(files: {'database/app.sqlite': 'this is a text, and longer than the header of a database file has to be. ' * 20}, config: {'name': 'Tea'}, setUp: (app) {
        RateLimiter.reset();
        app.admin(allowLoopbackDev: true);
      }, (app) async {
        ErrorLog.handler = (where, e, stack) {};
        try {
          expect([(await app.call('schema')).$1, (await app.tester.get(_console)).status, (await app.tester.get('$_console/login')).status], [503, 403, 403]);
        } finally {
          ErrorLog.handler = null;
        }
      });
    });

    test('whoever gets in without the accounts still does: LYN_ADMIN_PASSWORD, a guard of the app, or no sign-in at all', () async {
      final error = StateError('gone');
      Future<void> opens(StudioApp app) async {
        final (status, schema) = await app.call('schema');
        expect([status, schema['rbacSummary'], (schema['items'] as List).length], [200, {'permissions': 0, 'roles': 0, 'groups': 0}, 1]);
        expect((await app.tester.get(_console)).status, 200);
      }

      await without(error, (app) {
        Env.set('LYN_ADMIN_PASSWORD', 'secret');
        app.admin();
      }, (app, set) async {
        expect([(await app.call('schema')).$1, (await app.tester.get('$_console/login')).status], [401, 200]);
        expect([await app.login('admin', 'no'), await app.login('admin', 'secret')], [401, 200]);
        await opens(app);
      });
      await without(error, (app) => app.admin(guard: (r) => true), (app, set) => opens(app));
      await without(error, (app) => app.admin(requireLogin: false, allowLoopbackDev: true), (app, set) => opens(app));
    });

    test('an item\'s own error is masked; numbers that a browser would change arrive as text', () async {
      await _withConsole(users: false, more: (app) {
        AdminRegistry.register('fails', (args, r) => throw StateError("can't open mysql://app:S3cr/et@1@db.example/x"));
        AdminRegistry.register('refuses', (args, r) => throw const RpcError('no redis://app:S3cr@h/0', 409));
        AdminRegistry.register('big', (args, r) => [{'id': 9007199254740993, 'share': double.nan, 'n': 1.5}]);
      }, (app) async {
        expect((await app.call('invoke', body: {'id': 'registered:fails'})).$2['error'], "can't open mysql://••••••••@db.example/x");
        final (status, answer) = await app.call('invoke', body: {'id': 'registered:refuses'});
        expect([status, answer['error']], [409, 'no redis://••••••••@h/0']);
        final row = (await app.call('invoke', body: {'id': 'registered:big'})).$2['result'][0];
        expect([row['id'], row['n']], ['9007199254740993', 1.5]);
        final csv = await app.tester.request('POST', '$_console/api/export', headers: _call, body: utf8.encode('{"id":"registered:big"}'));
        expectContains(csv.body, '9007199254740993');
      });
    });

    test('with includeAll it says which items nothing pointed to; what changes something never starts by itself', () async {
      await _withConsole(users: false, admin: (app) => app.admin(allowLoopbackDev: true, includeAll: true), more: (app) {
        app.rpc
          ..registerFn('ping', _ok)
          ..registerFn('adminTotals', _ok)
          ..registerFn('purge', _ok, admin: const AdminAnn(view: 'action', autoLoad: true))
          ..registerFn('listOrders', _ok, admin: const AdminAnn(view: 'table', autoLoad: true));
      }, (app) async {
        final items = {for (final i in (await app.call('schema')).$2['items'] as List) i['fn']: [i['discovery'], i['autoLoad']]};
        expect([items['ping']![0], items['adminTotals']![0], items['purge'], items['listOrders']], ['all', 'convention', ['attribute', false], ['attribute', true]]);
      });
    });
  });
}

class DbDriverError implements Exception {
  final String message;
  const DbDriverError(this.message);
  @override
  String toString() => message;
}
