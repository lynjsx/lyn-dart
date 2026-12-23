/// What a page of `lynd make:crud` or of Studio gives the browser, and how .env is read. The tests of a fault fail on 0.5.1.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/crud.dart';
import 'harness.dart';

/// Neighbours that JavaScript has one number for: 9007199254740992.
const _low = 9007199254740992, _high = _low + 1;

const _bootstrap = r"""
import 'package:lyn_dart/lyn_dart.dart';
void bootstrap(LynApp app) => Db.connect('sqlite:${app.config.root}/data.sqlite');
""";

const _users = [
  "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL, password_hash TEXT NOT NULL DEFAULT 'hash-of-new', role TEXT NOT NULL, "
      "is_admin INTEGER NOT NULL DEFAULT 0, otp TEXT, pwd TEXT, created_at TEXT, updated_at TEXT)",
  "INSERT INTO users (id, name, password_hash, role, otp, pwd) VALUES (1, 'Ana', 'hash-of-ana', 'role-of-ana', 'otp-of-ana', 'pwd-of-ana')",
];

class _App {
  final LynProject project;
  _App(this.project);

  Future<LynResponse> send(String method, String uri, [Object? body, Map<String, String> headers = const {}]) => project.handleInWorker(LynRequest(
        method: method, rawUri: uri, rawBody: utf8.encode(body == null ? '' : jsonEncode(body)), //
        headers: {'host': 'localhost', 'content-type': 'application/json', 'x-lyn-rpc': '1', ...headers},
      ));

  /// The status, and the result or the error.
  Future<(int, dynamic)> rpc(String fn, List<Object?> args) async {
    final res = await send('POST', '/_lyn/rpc', {'fn': fn, 'args': args});
    final body = jsonDecode(res.body);
    return (res.status, body['ok'] == true ? body['result'] : body['error']);
  }

  /// Has Studio write a page, and starts the app with it.
  Future<Map<String, dynamic>> studioCrud(Map<String, Object?> body) async {
    final res = await send('POST', '/_lyn/studio/api/ui/crud', body, {'x-lyn-studio': '1'});
    expect(project.compileAll().diagnostics, const []);
    await project.startWorker();
    return jsonDecode(res.body) as Map<String, dynamic>;
  }
}

/// An app with these tables; [write] writes the pages before it is compiled.
Future<void> _withApp(List<String> sql, Future<void> Function(_App app) body, {void Function(LynConfig config)? write}) async {
  final dir = Directory(Directory.systemTemp.createTempSync('lyn_pages_').resolveSymbolicLinksSync());
  LynProject? project;
  try {
    File('${dir.path}/lyn.json').writeAsStringSync('{"bootstrap": "bootstrap.dart"}');
    File('${dir.path}/bootstrap.dart').writeAsStringSync(_bootstrap);
    File('${dir.path}/ui/pages/index.lynd')
      ..createSync(recursive: true)
      ..writeAsStringSync('LynNode Home() => (<p>Home</p>);');
    final db = Db.connect('sqlite:${dir.path}/data.sqlite');
    sql.forEach(db.execute);
    final config = LynConfig.load(dir.path, dev: true, studio: true);
    write?.call(config);
    project = LynProject(config);
    expect(project.compileAll().diagnostics, const []);
    await body(_App(project));
  } finally {
    project?.dispose();
    Db.disconnectAll();
    Permissions.reset();
    Env.reset();
    dir.deleteSync(recursive: true);
  }
}

String? _read(String text, String key) {
  final dir = Directory.systemTemp.createTempSync('lyn_env_');
  try {
    File('${dir.path}/.env').writeAsStringSync(text);
    Env.reset();
    Env.load(dir.path);
    return Env.loaded(key);
  } finally {
    dir.deleteSync(recursive: true);
  }
}

void registerGeneratedPagesTests() {
  group('Generated pages', () {
    test('make:crud: the page and its functions send the page\'s own columns only', () async {
      await _withApp(_users, write: (config) => Crud('User', const ['name', 'role']).write(config), (app) async {
        final shown = {'id': 1, 'name': 'Ana', 'role': 'role-of-ana'}; // (role: named by the developer)
        final page = await app.send('GET', '/users');
        expect(page.status, 200);
        expectContains(page.body, 'Ana');
        for (final hidden in ['hash-of-ana', 'otp-of-ana', 'pwd-of-ana', 'password_hash']) {
          expectNotContains(page.body, hidden);
        }
        expect((await app.rpc('listUser', ['', 1])).$2['data'], [shown]);
        expect((await app.rpc('saveUser', [1, {...shown, 'name': 'Anna', 'password_hash': 'mine', 'is_admin': 1}])), (200, 1));
        expect((await app.rpc('listUser', ['anna', 1])).$2['data'], [{...shown, 'name': 'Anna'}]);
        final row = Db.table('users').first()!;
        expect([row['password_hash'], row['is_admin']], ['hash-of-ana', 0]);
      });
    });

    test('Studio: a page for a table leaves out columns that hold secrets or decide who may do what', () async {
      await _withApp([..._users, 'CREATE TABLE keys (id INTEGER PRIMARY KEY, api_key TEXT NOT NULL, permissions TEXT)'], (app) async {
        final made = await app.studioCrud({'model': 'users'});
        expect(made['path'], 'ui/pages/users.lynd');
        expect((await app.rpc('listUsers', ['', 1])).$2['data'], [{'id': 1, 'name': 'Ana'}]);
        final page = File('${app.project.config.root}/ui/pages/users.lynd').readAsStringSync();
        expectContains(page, 'set it in saveUsers(): role\n', 'what a new row needs is named');
        expect(await app.rpc('saveUsers', [1, {'name': 'Anna', 'role': 'boss', 'is_admin': 1}]), (200, 1));
        final row = Db.table('users').first()!;
        expect([row['name'], row['role'], row['is_admin']], ['Anna', 'role-of-ana', 0]);

        // Named by the developer, they are taken; and a table of nothing else needs that
        expect((await app.studioCrud({'model': 'users', 'fields': 'name, role', 'force': true}))['ok'], true);
        expect((await app.rpc('listUsers', ['', 1])).$2['data'], [{'id': 1, 'name': 'Anna', 'role': 'role-of-ana'}]);
        final refused = await app.studioCrud({'model': 'keys'});
        expect(refused['ok'], false);
        expectContains('${refused['error']}', 'api_key, permissions');
      });
    });

    test('ids and whole numbers past 2^53 stay exact, and only that row is changed', () async {
      await _withApp([
        'CREATE TABLE orders (id INTEGER PRIMARY KEY, name TEXT NOT NULL, stamp BIGINT, created_at TEXT, updated_at TEXT)',
        "INSERT INTO orders (id, name, stamp) VALUES (3, 'small', 7), ($_low, 'low', -$_high), ($_high, 'high', $_high)",
        "CREATE TRIGGER ghosts BEFORE INSERT ON orders WHEN NEW.name = 'ghost' BEGIN SELECT RAISE(IGNORE); END",
        "CREATE TRIGGER stays BEFORE UPDATE ON orders WHEN NEW.name = 'ghost' BEGIN SELECT RAISE(IGNORE); END",
        "CREATE TRIGGER kept BEFORE DELETE ON orders WHEN OLD.name = 'kept' BEGIN SELECT RAISE(IGNORE); END",
      ], write: (config) => Crud('Order', const ['name', 'stamp:int']).write(config), (app) async {
        String names() => [for (final r in Db.table('orders').orderBy('id', 'DESC').get()) r['name']].join(',');
        // What the page's own Delete button sends for its first row, and what it shows of the answer
        final page = await app.send('GET', '/orders');
        final ran = await BrowserSession().runScript(html: page.body, scriptBody: """
          const sent = [];
          globalThis.confirm = window.confirm = () => true;
          globalThis.fetch = async (url, options) => {
            const call = JSON.parse(options.body);
            sent.push(call);
            const answer = call.fn === 'deleteOrder' ? { ok: false, error: 'This row is gone' } : { ok: true, result: { data: [], total: 0, current_page: 1, last_page: 1 } };
            return { ok: answer.ok, status: answer.ok ? 200 : 404, headers: { get: () => 'application/json' }, json: async () => answer, text: async () => JSON.stringify(answer) };
          };
          [...document.querySelectorAll('button')].find((b) => b.textContent === 'Delete').click();
          for (let i = 0; i < 5; i++) await flush();
          return { sent, text: document.querySelector('main').textContent };
        """);
        final sent = (ran.data['sent'] as List).first;
        expect(sent['fn'], 'deleteOrder');
        expect(await app.rpc('deleteOrder', sent['args'] as List), (200, null));
        expect(names(), 'low,small', 'the button deletes the row it stands in');
        expectContains('${ran.data['text']}', 'This row is gone');
        Db.table('orders').insert({'id': _high, 'name': 'high', 'stamp': _high});

        final shown = {'id': '$_high', 'name': 'high', 'stamp': '$_high'};
        expect((await app.rpc('listOrder', ['', 1])).$2['data'], [
          shown, {'id': '$_low', 'name': 'low', 'stamp': '-$_high'}, {'id': 3, 'name': 'small', 'stamp': 7}, // (small ones stay numbers)
        ]);
        expect(await app.rpc('saveOrder', ['$_high', {...shown, 'name': 'changed'}]), (200, '$_high'));
        expect(names(), 'changed,low,small');
        expect(Db.table('orders').where('id', _high).first()!['stamp'], _high, 'saved as it was shown, it is as it was');
        expect(await app.rpc('saveOrder', [3, {'name': 'kept', 'stamp': 8}]), (200, 3));

        // Said only when it happened
        expect(await app.rpc('deleteOrder', ['$_high']), (200, null));
        expect(await app.rpc('deleteOrder', ['$_high']), (404, 'This row is gone, or the database keeps it'));
        expect(await app.rpc('deleteOrder', [3]), (404, 'This row is gone, or the database keeps it'));
        expect((await app.rpc('saveOrder', ['$_high', shown])).$1, 404);
        expect((await app.rpc('saveOrder', [3, {'name': 'ghost', 'stamp': 1}])).$1, 404);
        expect(await app.rpc('saveOrder', [0, {'name': 'ghost', 'stamp': 1}]), (422, "The database didn't take this row"));
        expect(names(), 'low,kept');
        expect(await app.rpc('saveOrder', [0, {'name': 'new', 'stamp': 1}]), (200, '$_high'), 'the id of a new row');
      });
    });
  });

  group('.env', () {
    test('a comment behind a value isn\'t part of it, so APP_ENV="production" # live is production', () {
      try {
        for (final line in [
          'APP_ENV="production" # live', "APP_ENV='production' # live", 'APP_ENV = "production"\t# live', 'APP_ENV="production" #', //
          'APP_ENV="production" # the "live" one', "APP_ENV='production' # it's 'live'", 'APP_ENV=production # live', 'APP_ENV=production\t# live',
          'export APP_ENV="production" # live\r', 'LYN_ENV="production" # live', 'export APP_ENV=production',
        ]) {
          expect(_read('\uFEFF$line\nNEXT=1\n', line.contains('LYN') ? 'LYN_ENV' : 'APP_ENV'), 'production', line);
          expect(Env.isProduction(), true, line);
        }
        // Without a byte order mark, and with Windows line endings
        for (final text in ['APP_ENV=production # x', 'A=1\r\nAPP_ENV=production\r\nB=1\r\n', 'A=1\r\nAPP_ENV="production" # x\r\nB=1\r\n']) {
          expect(_read(text, 'APP_ENV'), 'production', text);
          expect(Env.isProduction(), true, text);
        }
      } finally {
        Env.reset();
      }
    });

    test('a file with a letter that is not UTF-8 stops the app, which does not run without its settings', () {
      final dir = Directory.systemTemp.createTempSync('lyn_env_');
      try {
        File('${dir.path}/.env').writeAsBytesSync(latin1.encode('NAME=Caf\u00e9\nAPP_ENV=production\n'));
        expectThrows<FileSystemException>(() => LynConfig.load(dir.path));
      } finally {
        Env.reset();
        dir.deleteSync(recursive: true);
      }
    });

    test('what was read right before is read as before', () {
      try {
        for (final (written, read) in [
          ('"a # b"', 'a # b'), ("'a # b'", 'a # b'), ('a#b', 'a#b'), ('#fff', '#fff'), ('""', ''), ("''", ''), ('"', '"'), ('"a', '"a'), //
          ('"a"b"', 'a"b'), (r'"C:\dir"', r'C:\dir'), ('', ''), ('a b', 'a b'), ('"a" b', '"a" b'), ('a=b', 'a=b'),
        ]) {
          expect(_read('K=$written', 'K'), read, written);
        }
      } finally {
        Env.reset();
      }
    });
  });
}
