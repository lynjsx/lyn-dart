/// Studio's profiler: what it keeps of a request, and that no secret is in it.
library;

import 'dart:convert';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/dev/redactor.dart';
import 'package:lyn_dart/src/dev/sql_columns.dart';
import 'harness.dart';
import 'studio_fixture.dart';

const _mask = Redactor.mask;

void registerProfilerTests() {
  group('Studio profiler', () {
    void routes(LynApp app) {
      app
        ..registerPage('/reset/[token]', 'Reset', (p, r) => LynNode('<p>reset</p>'))
        ..registerEndpoint('/api/echo', 'echo', (r) => {'got': 'it', 'token': 'answer-secret'}, methods: const ['POST'])
        ..registerEndpoint('/api/sql', 'sql', (r) {
          Db.execute('CREATE TABLE IF NOT EXISTS users (id INTEGER, name TEXT, password TEXT, api_token TEXT)');
          Db.execute('INSERT INTO users (id, name, password) VALUES (1, ?, ?)', ['Ada', 'hash-of-ada']);
          Db.execute("INSERT INTO users VALUES (2, 'Bob', 'x', 'y')");
          Db.execute("UPDATE users SET password = 'literal-secret' WHERE name = ?", ['Ada']);
          Db.select('SELECT * FROM users WHERE api_token = ? AND name = ?', ['token-of-ada', 'Ada']);
          for (var i = 0; i < 60; i++) {
            Db.select('SELECT ?', [i]);
          }
          return {'ok': true};
        })
        ..registerEndpoint('/api/fail', 'fail', (r) => throw StateError('token=${r.query['token']} is wrong'))
        ..registerEndpoint('/api/in', 'signIn', (r) {
          Auth.login({'id': 1, 'name': 'Ada', 'role': 'boss', 'password': 'hash-of-ada'});
          return {'ok': true};
        })
        ..registerEndpoint('/api/go', 'go', (r) => LynResponse.redirect('/next?token=location-secret&a=1'))
        ..rpc.register(ServerFunctionEntry(name: 'changePassword', params: const [
          ParamDef(name: 'user', type: 'String'), ParamDef(name: 'newPassword', type: 'String'), ParamDef(name: 'note', type: 'String'), //
        ], handler: (args, named, r) => 'done with ${args[2]}'));
    }

    test('secrets are hidden wherever they are', () async {
      await withStudio(setUp: routes, (app) async {
        final t = app.tester;
        Future<Map<String, dynamic>> last() async => (await app.get('profiler'))['entries'].first as Map<String, dynamic>;
        Future<Map<String, dynamic>> sent(String body, {String type = 'application/json', String uri = '/api/echo', Map<String, String> headers = const {}}) async {
          await t.request('POST', uri, headers: {'content-type': type, 'sec-fetch-site': 'same-origin', ...headers}, body: Uint8List.fromList(utf8.encode(body)));
          return last();
        }

        void hidden(Map<String, dynamic> entry, [List<String> more = const []]) {
          final text = jsonEncode(entry);
          for (final secret in ['hunter2', 'answer-secret', ...more]) {
            expectNotContains(text, secret);
          }
        }

        var e = await sent('{"user":"ada","password":"hunter2","deep":[{"apiKey":"hunter2x"},{"a":"hunter2 again"}]}',
            uri: '/api/echo?access_token=hunter2q&page=2',
            headers: {'x-api-key': 'hunter2k', 'authorization': 'Bearer hunter2b', 'cookie': 'a=hunter2c', 'referer': 'http://localhost:8080/reset/hunter2r?token=hunter2t&a=1'});
        hidden(e);
        expect([e['method'], e['path'], e['status'], e['route']['kind'], e['route']['handler'], e['params']['query']], ['POST', '/api/echo', 200, 'endpoint', 'echo', {'access_token': _mask, 'page': '2'}]);
        expect(e['params']['body'], {'user': 'ada', 'password': _mask, 'deep': [{'apiKey': _mask}, {'a': '$_mask again'}]});
        expect(e['headers']['referer'], 'http://localhost:8080/reset/$_mask?token=$_mask&a=1');
        expect(e['response']['preview'], {'got': 'it', 'token': _mask});

        for (final (body, type) in [
          ('{"password":"hunter2","x":"${'y' * 70000}"}', 'application/json'), // cut off
          ('{"password":"hunter2"', 'application/json'), ('[{"pass\\u0077ord":"hunter2"}]', 'application/json'), ('{"tokens":["hunter2","hunter2b"], ', 'application/json'), //
          ('{"password":"a\\"hunter2"', 'application/json'), ("password=hunter2&name=ada", 'application/x-www-form-urlencoded'), ('pass%77ord=hunter2', 'text/plain'),
          ('--b\r\ncontent-disposition: form-data; name="password"\r\n\r\nhunter2\r\n--b--\r\n', 'multipart/form-data; boundary=b'),
          ('--b\r\ncontent-disposition: form-data; name="password"\r\n\r\nhunter2', 'multipart/form-data; boundary=b'),
          ('\u0000password=hunter2', 'application/octet-stream'),
        ]) {
          hidden(await sent(body, type: type));
        }
        expect((await sent('größe 😀 \u0000', type: 'text/plain'))['params']['body'], 'größe 😀 \u0000');

        // The arguments of a server function go by their place
        e = await sent(jsonEncode({'fn': 'changePassword', 'args': ['ada', 'hunter2', 'hi']}), uri: '/_lyn/rpc', headers: {'x-lyn-rpc': '1'});
        hidden(e);
        expect([e['route'], e['params']['rpc']], [{'kind': 'rpc', 'handler': 'changePassword', 'params': {}}, {'fn': 'changePassword', 'args': ['ada', _mask, 'hi']}]);
        e = await sent(jsonEncode({'batch': [{'fn': 'changePassword', 'args': ['ada', 'hunter2', 'hi']}, {'fn': 'unknown', 'args': ['hunter2', 5]}]}), uri: '/_lyn/rpc', headers: {'x-lyn-rpc': '1'});
        hidden(e);
        hidden(await sent('{"fn":"changePassword","args":["ada","hunter2","${'y' * 70000}"]}', uri: '/_lyn/rpc', headers: {'x-lyn-rpc': '1'}));

        await t.get('/reset/hunter2');
        e = await last();
        hidden(e);
        expect([e['path'], e['route']['pattern'], e['params']['route']], ['/reset/$_mask', '/reset/[token]', {'token': _mask}]);
        await t.get('/api/fail?token=hunter2');
        e = await last();
        hidden(e);
        expect([e['status'], e['error']], [500, 'Bad state: token=$_mask is wrong']);
        await t.get('/api/go');
        hidden(await last(), ['location-secret']);
        await t.get('/api/in');
        await t.get('/reset/x');
        expect((await last())['context']['user'], {'id': 1, 'name': 'Ada', 'role': 'boss'});
        await t.get('/%zz?%zz=%');
        expect((await last())['uri'], '/%zz?%zz=%');
      });
    });

    test('statements are kept with their values, but for those of secret columns', () async {
      await withStudio(setUp: routes, (app) async {
        await app.tester.get('/api/sql');
        final e = (await app.get('profiler'))['entries'].first;
        expect([e['queryCount'], e['queries'].length], [65, 50]);
        final text = jsonEncode(e);
        for (final secret in ['hash-of-ada', 'literal-secret', 'token-of-ada']) {
          expectNotContains(text, secret);
        }
        final insert = e['queries'].firstWhere((q) => '${q['sql']}'.startsWith('INSERT INTO users (id'));
        expect(insert['bindings'], ['Ada', _mask], 'the literal before them takes a place too');
      });
    });

    test('the last 80 requests stay, newest first, until they are cleared', () async {
      await withStudio(setUp: routes, (app) async {
        for (var i = 0; i < 85; i++) {
          await app.tester.get('/page$i');
        }
        final entries = (await app.get('profiler'))['entries'];
        expect([entries.length, entries.first['path'], entries.last['path'], entries.first['status']], [80, '/page84', '/page5', 404]);
        expect({for (final e in entries) e['id']}.length, 80);
        expect((await app.get('overview'))['recentRequests'], 80);
        await app.post('profiler/clear');
        expect((await app.get('profiler'))['entries'], const []);
      });
    });

    test('which column a value belongs to', () {
      List<String?> columns(String sql) => [for (final v in SqlColumns.of(sql)) v.column];
      for (final (sql, found) in [
        ('INSERT INTO u (id, name, password) VALUES (1, ?, ?)', ['name', 'password']),
        ('INSERT INTO u (id, name, password) VALUES (1, ?, ?), (now(), \'x\', ?)', ['name', 'password', 'name', 'password']),
        ('INSERT INTO u ("id", `na,me`, [pass word]) VALUES (coalesce(?, 1), lower(?), ?)', ['id', 'na,me', 'pass word']),
        ('INSERT INTO u (a, b) SELECT ?, ? FROM t WHERE c = ?', ['a', 'b', 'c']),
        ('INSERT INTO u (a, b) VALUES (?, ?) ON CONFLICT (a) DO UPDATE SET b = ?', ['a', 'b', 'b']),
        ('REPLACE INTO u (a) VALUES (\$1) RETURNING id', ['a']),
        ('INSERT INTO u VALUES (?, ?)', [null, null]),
        ('UPDATE u SET a = ?, "b c" = \'it\'\'s\' WHERE t.d >= ?', ['a', 'b c', 'd']),
        ('SELECT * FROM u WHERE a IN (?, ?) AND b BETWEEN ? AND ? OR lower(c) LIKE lower(?)', ['a', 'a', 'b', 'b', 'c']),
        ('SELECT * FROM u WHERE ? = password AND NOT a = 1 LIMIT ?', ['password', null]),
        ('SELECT ?', [null]), ('SELECT 1 -- a = ?\n, /* b = ? */ \'x', [null]), ('INSERT INTO', []), ('', []), //
      ]) {
        expect(columns(sql), found, sql);
      }
      expect(SqlColumns.of(r'SELECT $2, ?1').map((v) => v.binding).toList(), [1, 0]);
    });

    test('names that are secrets, and names that only look like it', () {
      for (final name in ['password', 'user_password', 'apiKey', 'X-Api-Key', 'csrf-token', 'PIN', 'otp', 'cvv', 'Set-Cookie', 'client_secret']) {
        expect(Redactor.isSecret(name), true, name);
      }
      for (final name in ['name', 'pinned', 'spin', 'author', 'keyboard', 'sigma', 'options', 'pass']) {
        expect(Redactor.isSecret(name), false, name);
      }
      final hide = Redactor()..collect({'password': 'abcd', 'pin': 1234, 'otp': 7, 'token': {'a': ['nested-one']}});
      expect(hide.text('abcd 1234 7 nested-one eyJab.cde.f \$2y\$10\$abc'), '$_mask $_mask 7 $_mask $_mask $_mask');
      expect((hide.value({for (var i = 0; i < 120; i++) 'k$i': i}) as Map).length, 101);
      expect((hide.value(List.filled(120, 1)) as List).last, '… (20 more)');
      dynamic deep = 'x';
      for (var i = 0; i < 12; i++) {
        deep = {'a': deep};
      }
      expectContains(jsonEncode(hide.value(deep)), '…');
      expect(hide.value('${'a' * 1023}😀'), '${'a' * 1023}…', 'no half of an emoji');
      expect(hide.value(DateTime(2026)), 'DateTime');
      expect(hide.query('SELECT ?', [Uint8List(3), true, null, DateTime(2026)]).bindings, ['binary, 3 bytes', true, null, '2026-01-01 00:00:00.000']);
      expect(hide.url('https://ada:pw123@x.test/a?b=1'), 'https://$_mask@x.test/a?b=1');
    });
  });
}
