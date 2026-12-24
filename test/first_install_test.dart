/// From `lynd new` to a page over a table: the steps that the commands print work as they are printed, and what is refused
/// writes nothing.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/cli.dart';
import 'package:lyn_dart/src/cli/command_line.dart';
import 'package:lyn_dart/src/cli/crud.dart';
import 'package:lyn_dart/src/cli/scaffold.dart';
import 'package:lyn_dart/src/db/migration_files.dart';
import 'harness.dart';

final _repo = Directory.current.path;

Future<(int, String, String)> _run(List<String> args) async {
  final out = StringBuffer(), err = StringBuffer();
  final code = await LynCli.run(args, out: out, err: err);
  return (code, '$out', '$err');
}

/// A command line in a shell, as somebody pastes it, with a PATH that has no `lynd` unless [path] is one with it.
Future<(int, String)> _shell(String line, {required String dir, String? path, Map<String, String> env = const {}}) async {
  final r = await Process.run('bash', ['-c', line],
      workingDirectory: dir, environment: {'PATH': [if (path != null) path, File(Platform.resolvedExecutable).parent.path, '/usr/bin', '/bin'].join(':'), ...env});
  return (r.exitCode, '${r.stdout}${r.stderr}');
}

Future<void> _inFolder(Future<void> Function(String dir) act) async {
  final dir = Directory(Directory.systemTemp.createTempSync('lyn first ').resolveSymbolicLinksSync());
  try {
    await act(dir.path);
  } finally {
    Db.disconnectAll();
    dir.deleteSync(recursive: true);
  }
}

List<String> _files(String dir) => [for (final f in Directory(dir).listSync(recursive: true).whereType<File>()) f.path.substring(dir.length + 1)]..sort();

/// Starts [line] in [dir], and gives its first address.
Future<(Process, String)> _serve(String line, String dir, {Map<String, String> env = const {}, StringBuffer? printed}) async {
  final process = await Process.start('bash', ['-c', 'exec $line'], workingDirectory: dir, environment: env);
  final at = Completer<String>();
  final said = printed ?? StringBuffer();
  for (final s in [process.stdout, process.stderr]) {
    s.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
      said.writeln(l);
      final m = RegExp(r'^(?:Lyn Dart dev server running at|Listening on) (http://\S+)$').firstMatch(l);
      if (m != null && !at.isCompleted) at.complete(m[1]!);
    });
  }
  unawaited(process.exitCode.then((code) {
    if (!at.isCompleted) at.completeError(TestFailure('ended with $code: $said'));
  }));
  return (process, await at.future.timeout(const Duration(minutes: 2)));
}

/// A visitor with cookies, who follows no redirects.
class _Visitor {
  final String at;
  final _client = HttpClient();
  final _cookies = <String, String>{};
  _Visitor(this.at);

  Future<(int, String, String?)> _send(String method, String path, [Object? body, Map<String, String> headers = const {}]) async {
    final req = await _client.openUrl(method, Uri.parse('$at$path'));
    req.followRedirects = false;
    if (_cookies.isNotEmpty) req.headers.set('cookie', _cookies.entries.map((e) => '${e.key}=${e.value}').join('; '));
    final token = _cookies['XSRF-TOKEN'];
    if (token != null) req.headers.set('x-xsrf-token', Uri.decodeComponent(token));
    headers.forEach(req.headers.set);
    if (body != null) {
      req.headers.set('content-type', 'application/json');
      req.write(jsonEncode(body));
    }
    final res = await req.close();
    for (final c in res.cookies) {
      _cookies[c.name] = c.value;
    }
    return (res.statusCode, await utf8.decodeStream(res), res.headers.value('location'));
  }

  Future<(int, String, String?)> get(String path) => _send('GET', path);
  Future<(int, dynamic)> rpc(String fn, List<Object?> args) async {
    final (status, body, _) = await _send('POST', '/_lyn/rpc', {'fn': fn, 'args': args}, {'x-lyn-rpc': '1'});
    return (status, jsonDecode(body));
  }

  Future<(int, String, String?)> studio(String action, Object body) => _send('POST', '/_lyn/studio/api/$action', body, {'x-lyn-studio': '1'});
  void close() => _client.close(force: true);
}

void registerFirstInstallTests() {
  group('First install', () {
    test('what `lynd new` prints works when it is copied, also for a folder with a space and a quote in its name', () async {
      await _inFolder((dir) async {
        final (made, said) = await _shell("'$_repo/bin/lynd' new \"it's mine\"", dir: dir);
        expect(made, 0, said);
        final steps = [for (final l in said.split('\n')) if (l.startsWith('  ')) l.trim()];
        expect([steps.length, steps.first], [3, r"cd 'it'\''s mine'"]);
        expect(steps[1], '${Shell.quote('$_repo/bin/lynd')} migrate', 'lynd is not on the PATH: the whole path is printed');
        final (migrated, out) = await _shell('${steps[0]} && ${steps[1]}', dir: dir);
        expect(migrated, 0, out);
        expectContains(out, 'Migrated 001_create_users');
        final (server, at) = await _serve('${steps[2]} --port 0', "$dir/it's mine");
        final visitor = _Visitor(at);
        try {
          for (final (path, title) in [('/', "It's Mine"), ('/login', 'Sign in'), ('/register', 'Sign up')]) {
            final (status, page, _) = await visitor.get(path);
            expect(status, 200, path);
            expectContains(page.replaceAll('&#039;', "'"), '<title>$title</title>');
          }
        } finally {
          visitor.close();
          server.kill();
          await server.exitCode;
        }
      });
    });

    test('the command is called by its name when that name is this program', () async {
      await _inFolder((dir) async {
        Directory('$dir/bin').createSync();
        final own = File('$dir/bin/lynd')..writeAsStringSync('#!/bin/sh\n');
        Process.runSync('chmod', ['755', own.path]);
        Directory('$dir/links').createSync();
        Link('$dir/links/lynd').createSync('$_repo/bin/lynd');
        final here = '$_repo/bin/lynd';
        expect(Shell.lynd({'LYND_COMMAND': here, 'PATH': '$_repo/bin:/usr/bin'}), 'lynd');
        expect(Shell.lynd({'LYND_COMMAND': here, 'PATH': '/nowhere:$dir/links'}), 'lynd');
        expect(Shell.lynd({'LYND_COMMAND': here, 'PATH': '$dir/bin:$_repo/bin'}), Shell.quote(here), 'another program has the name');
        expect(Shell.lynd({'LYND_COMMAND': here, 'PATH': 'bin'}), Shell.quote(here), 'a relative folder is another one after cd');
        expect(Shell.lynd({}), 'lynd');
        // By a link, from another folder, with nothing left in the home folder
        final home = Directory('$dir/home')..createSync();
        final (code, said) = await _shell("'$dir/links/lynd' version", dir: '/', env: {'HOME': home.path});
        expect(code, 0, said);
        expectContains(said, 'lyn-dart');
        expect(_files(home.path).where((f) => !f.toLowerCase().contains('dart')).toList(), const []);
        expect([Shell.quote('a/b-1.x'), Shell.quote('a b'), Shell.quote(r'$x')], ['a/b-1.x', "'a b'", r"'$x'"]);
      });
    });

    test('without Dart the command says what to install', () async {
      final r = await Process.run('/bin/bash', ['$_repo/bin/lynd', 'version'], environment: {'PATH': '/usr/bin:/bin'}, includeParentEnvironment: false);
      if (r.exitCode != 0) expectContains('${r.stderr}', "Dart isn't here");
    });

    test('an unknown command or option is refused, and nothing is written', () async {
      await _inFolder((dir) async {
        expect((await _run(['new', '$dir/app', '--minimal'])).$1, 0);
        final before = _files('$dir/app');
        for (final (args, why) in [
          (['make:cruud', 'Tea'], 'Unknown command "make:cruud". There are new, serve,'), (['new', '$dir/x', '--sass'], 'Unknown option --sass for lynd new. There are --minimal, --api, --saas'),
          (['new', '$dir/x', '--api', '--saas'], 'Choose one of --api, --saas'), (['new', '$dir/x', 'y'], '"y" is one word too many'),
          (['check', '$dir/app', '--fast'], 'Unknown option --fast for lynd check. It has none'), (['serve', '$dir/app', '--prot', '9000'], 'Unknown option --prot'), //
          (['make', 'Card', '$dir/app', '--island'], 'Unknown option --island'), (['migrate', '$dir/app', '--fresh'], 'Unknown option --fresh'), (['ui:add', 'DataTable', '$dir/app', '--al'], 'There are --all, --force'),
          (['make:crud', 'Tea', '--dir', '$dir/app', '--fields'], '--fields needs a value'), (['make:crud', 'Tea', '--dir', '$dir/app', '--fields=a:money'], 'There is no type "money" for a: string, text'),
          (['make:crud', 'Tea', '--dir', '$dir/app', '--auth', '--public'], 'Choose one'), (['make:crud', 'Tea', '--dir', '$dir/none'], 'There is no folder'),
        ]) {
          final (code, _, err) = await _run(args);
          expect(code, 1, '$args');
          expectContains(err, why, '$args');
        }
        expect(_files('$dir/app'), before);
        expect(Directory('$dir/x').existsSync(), false);
        expectContains((await _run(['new', '--help'])).$2, 'Usage: lynd <command>');
        expectContains((await _run(['make:crud'])).$3, 'Usage: lynd make:crud');
      });
    });

    test('in a folder without an app the commands say so and leave it empty; below an app they find it', () async {
      await _inFolder((dir) async {
        Directory('$dir/empty').createSync();
        for (final args in [['serve'], ['dev'], ['check'], ['list'], ['build'], ['clear'], ['migrate'], ['migrate:status'], ['ui:add', '--all']]) {
          final (code, _, err) = await _run([...args, '--dir', '$dir/empty']);
          expect([code, err], [1, 'There is no lyn.json in $dir/empty or above: lynd new my-app makes an app\n'], '$args');
        }
        for (final args in [['make', 'Card'], ['make:component', 'Card'], ['make:page', 'a'], ['make:crud', 'Tea'], ['make:migration', 'a'], ['make:model', 'Tea'], ['ui:add', 'DataTable']]) {
          final (code, _, err) = await _run([...args, '--dir', '$dir/empty']);
          expect([code, err], [1, 'There is no lyn.json in $dir/empty or above: lynd new my-app makes an app\n'], '$args');
        }
        expect(Directory('$dir/empty').listSync(), const []);
        expect((await _run(['new', '$dir/app', '--api'])).$1, 0);
        expectContains((await _run(['check', '$dir/app/ui/api'])).$2, 'Checked 2 .lynd file(s)');
        expect((await _run(['make:component', 'Card', '--dir', '$dir/app/ui'])).$1, 0);
        expect(File('$dir/app/ui/components/Card.lynd').existsSync(), true);
      });
    });

    test('a new app goes into an empty folder or a new repository, and its secrets are its owner\'s alone', () async {
      await _inFolder((dir) async {
        for (final (name, file, code) in [('a', null, 0), ('b', '.git/HEAD', 0), ('c', 'README.md', 1), ('d', '.gitignore', 1), ('e', 'app.txt', 1)]) {
          Directory('$dir/$name').createSync();
          if (file != null) {
            File('$dir/$name/$file')
              ..createSync(recursive: true)
              ..writeAsStringSync('mine');
          }
          final (got, _, err) = await _run(['new', '$dir/$name', '--minimal']);
          expect(got, code, name);
          if (code == 1) {
            expectContains(err, 'exists already and is not empty');
            expect(_files('$dir/$name'), [file]);
          }
        }
        expect(File('$dir/a/.env').statSync().mode & 0x1ff, 0x180);
        for (final kept in ['.env', '.lyn-cache/', '*.sqlite', 'dist/', 'build/']) {
          expectTrue(File('$dir/a/.gitignore').readAsLinesSync().contains(kept), kept);
        }
        final before = Directory.current;
        try {
          Directory.current = Directory('$dir/x y')..createSync();
          expect((await _run(['new', '.', '--api'])).$2, 'Created "X Y" (api) in .\n${NewApp.nextSteps('.', 'api')}\n');
          expectNotContains(NewApp.nextSteps('.', 'api'), 'cd ');
        } finally {
          Directory.current = before;
        }
      });
    });

    test('migrations are named by the time in UTC, each later than the one before', () async {
      final now = DateTime.utc(2026, 12, 31, 23, 59, 59);
      expect(MigrationFiles.stamp(const [], now), '2026_12_31_235959');
      expect(MigrationFiles.stamp(const ['001_create_users.dart', '1797654321000_a.dart', '2026_12_30_000000_a.dart'], now), '2026_12_31_235959');
      expect(MigrationFiles.stamp(const ['2026_12_31_235959_a.dart'], now), '2027_01_01_000000');
      expect(MigrationFiles.stamp(const ['2030_01_01_000000_a.dart', '2029_01_01_000000_b.dart'], now), '2030_01_01_000001');
      await _inFolder((dir) async {
        expect((await _run(['new', '$dir/app'])).$1, 0);
        for (final args in [['make:migration', 'create_cups_table'], ['make:migration', 'add_origin'], ['make:migration', 'notes'], ['make:crud', 'Tea', 'name']]) {
          final (code, said, err) = await _run([...args, '--dir', '$dir/app']);
          expect(code, 0, err);
          expectContains(said, 'lynd migrate');
        }
        final names = _files('$dir/app/database/migrations');
        expect([for (final n in names) n.replaceFirst(RegExp(r'^\d{4}_\d\d_\d\d_\d{6}_'), '')], ['001_create_users.dart', 'create_cups_table.dart', 'add_origin.dart', 'notes.dart', 'create_teas.dart']);
        expectContains(File('$dir/app/database/migrations/${names[2]}').readAsStringSync(), "// Schema.table('teas'");
        final (code, said, err) = await _run(['migrate', '$dir/app']);
        expect(code, 0, err);
        expect(said.trim().split('\n').length, 5);
        final db = Db.connect('sqlite:$dir/app/database/app.sqlite');
        expect([for (final t in ['cups', 'notes', 'teas', 'add_origin']) Schema.hasTable(t)], [true, true, true, false]);
        db.close();
        expect((await _run(['queue:failed', '$dir/app'])).$2, 'No failed jobs.\n');
      });
    });

    test('make:crud says who may open the page and how to get in', () async {
      expect([for (final n in ['Tea', 'LogEntry', 'Category', 'Box', 'Day', 'News', 'Person', 'user_role']) Crud.tableFor(n)], ['teas', 'log_entries', 'categories', 'boxes', 'days', 'news', 'persons', 'user_roles']);
      await _inFolder((dir) async {
        expect((await _run(['new', '$dir/shop'])).$1, 0);
        final here = ['--dir', '$dir/shop'];
        final (_, tea, _) = await _run(['make:crud', 'Tea', '--fields=name:string,price:float', ...here]);
        expectContains(tea, "Next:\n  cd ${Shell.quote('$dir/shop')}\n  lynd migrate\n  lynd serve\nThen open http://127.0.0.1:8080/teas\nWhoever is signed in can open it and change the rows. Sign up at http://127.0.0.1:8080/register, or sign in at http://127.0.0.1:8080/login.");
        expectContains(File('$dir/shop/ui/pages/teas.lynd').readAsStringSync(), "'price': r'required|numeric'");
        // The accounts: admins only, and with the columns of the table once it is there
        expectContains((await _run(['make:crud', 'User', ...here])).$3, "makes the table \"users\", which the database doesn't have yet: run `lynd migrate` first");
        expect((await _run(['migrate', '$dir/shop'])).$1, 0);
        final (code, users, err) = await _run(['make:crud', 'User', ...here]);
        expect(code, 0, err);
        expectContains(users, "Only admins can open it (@Auth('admin')).");
        expectContains(users, "UPDATE users SET role = 'admin' WHERE email = 'you@example.com'");
        expectNotContains(users, 'defineGate');
        final page = File('$dir/shop/ui/pages/users.lynd').readAsStringSync();
        expect([RegExp(r"@Auth\('admin'\)").allMatches(page).length, page.contains("'email'"), page.contains('password_hash')], [4, true, true]);
        expectNotContains(page, "select(['id', 'password_hash'");
        File('$dir/shop/app/boot.dart').writeAsStringSync("import 'package:lyn_dart/lyn_dart.dart';\nvoid bootstrap(LynApp app) {}\n");
        expectContains((await _run(['make:crud', 'User', '--force', ...here])).$2, "Auth.defineGate('admin', (user, args)");
        // Without a sign-in page nobody gets in, which is said; and --public opens it, also the accounts
        expect((await _run(['new', '$dir/m', '--minimal'])).$1, 0);
        expectContains((await _run(['make:crud', 'Tea', '--dir', '$dir/m'])).$2, 'This app has no sign-in page (/login), so nobody can yet');
        expectContains((await _run(['make:crud', 'User', '--public', '--dir', '$dir/m'])).$2, 'Everyone can open it and change the rows');
        expectNotContains(File('$dir/m/ui/pages/users.lynd').readAsStringSync(), '@Auth');
        // The table that an earlier version made for this name
        File('$dir/m/database/migrations/1797654321000_create_logentrys.dart').writeAsStringSync('');
        expect(Crud.tableFor('LogEntry', '$dir/m/database/migrations'), 'logentrys');
        final (all, listed, _) = await _run(['ui:add', '--all', '--dir', '$dir/m']);
        expect([all, 'Installed UI component'.allMatches(listed).length], [0, UiKit.catalog.length]);
        expectContains((await _run(['ui:add', '--all', '--dir', '$dir/m'])).$2, 'Kept what is there');
        expect((await _run(['check', '$dir/m'])).$1, 0);
        final (cleared, how, _) = await _run(['clear', '$dir/m']);
        expect(cleared, 0);
        expectContains(how, 'Cleared 1 build');
        expectContains((await _run(['clear', '$dir/m'])).$2, 'Nothing to clear');
      });
    });

    test('the saas starter keeps people apart, and make:crud\'s pages keep strangers out', () async {
      await _inFolder((dir) async {
        final app = '$dir/shop';
        for (final args in [['new', app, '--saas'], ['make:crud', 'Tea', 'name', 'price:float', '--dir', app], ['migrate', app], ['make:crud', 'User', '--dir', app], ['check', app]]) {
          final (code, _, err) = await _run(args);
          expect(code, 0, '$args $err');
        }
        final (server, at) = await _serve("'$_repo/bin/lynd' serve '$app' --port 0", dir);
        final guest = _Visitor(at), ann = _Visitor(at), bob = _Visitor(at);
        try {
          for (final page in ['/', '/login', '/register']) {
            expect((await guest.get(page)).$1, 200, page);
          }
          for (final page in ['/dashboard', '/projects', '/settings', '/teas', '/users']) {
            final (status, _, to) = await guest.get(page);
            expect([status, to], [302, '/login'], page);
          }
          for (final (fn, args) in [('addProject', ['x']), ('removeProject', [1]), ('saveName', ['x']), ('listTea', ['', 1]), ('saveTea', [0, {}, true]), ('deleteTea', [1]), ('listUser', ['', 1])]) {
            expect((await guest.rpc(fn, args)).$1, 401, fn);
          }
          expect((await ann.rpc('signUp', ['Ann', 'ann@example.com', 'short'])).$1, 422);
          expect((await ann.rpc('signUp', ['Ann', ' Ann@Example.com ', 'correct horse'])).$1, 200);
          final (taken, why) = await bob.rpc('signUp', ['Bob', 'ann@example.com', 'another one']);
          expect([taken, why['error']], [422, 'There is an account with this email']);
          expect((await bob.rpc('signUp', ['Bob', 'bob@example.com', 'another one'])).$1, 200);
          expectContains((await ann.get('/dashboard')).$2, 'Hello, Ann');
          expect((await ann.get('/login')).$3, '/dashboard');
          final (_, hers) = await ann.rpc('addProject', ['Hers']);
          expect(hers['result'][0]['name'], 'Hers');
          expect(((await bob.rpc('addProject', ['His'])).$2['result'] as List).length, 1);
          expect((await bob.rpc('removeProject', [hers['result'][0]['id']])).$1, 404);
          expectNotContains((await bob.get('/projects')).$2, 'Hers');
          expect((await ann.rpc('removeProject', [hers['result'][0]['id']])).$2['result'], const []);
          expect((await ann.rpc('saveName', ['Anna'])).$1, 200);
          expectContains((await ann.get('/dashboard')).$2, 'Hello, Anna');
          // A page over a table: whoever is signed in. That of the accounts: an admin, made as the command says
          expect((await bob.rpc('saveTea', [0, {'name': 'Assam', 'price': '4.5'}, true])).$2['result'], 1);
          expectContains((await ann.get('/teas')).$2, 'Assam');
          expect([(await ann.get('/users')).$1, (await ann.rpc('listUser', ['', 1])).$1], [403, 403]);
          expect((await guest.studio('db/query', {'sql': "UPDATE users SET role = 'admin' WHERE email = 'ann@example.com'", 'allowWrite': true})).$1, 200);
          final (status, page, _) = await ann.get('/users');
          expect(status, 200);
          expectContains(page, 'bob@example.com');
          expectNotContains(page, 'pbkdf2');
          expect((await bob.get('/users')).$1, 403);
          expect((await ann.rpc('signOut', [])).$1, 200);
          expect((await ann.get('/settings')).$3, '/login');
          expect([(await ann.rpc('signIn', ['ann@example.com', 'wrong'])).$1, (await ann.rpc('signIn', ['nobody@example.com', 'wrong'])).$1], [401, 401]);
          expect((await ann.rpc('signIn', ['ANN@example.com ', 'correct horse'])).$1, 200);
          final (made, body, _) = await guest.studio('ui/crud', {'model': 'users', 'auth': false, 'force': true});
          expect(made, 200, body);
          expectContains(jsonDecode(body)['mode'] as String, 'for admins only');
        } finally {
          for (final v in [guest, ann, bob]) {
            v.close();
          }
          server.kill();
          await server.exitCode;
        }
      });
    });

    test('a page without a title has the app\'s name, and one behind @Auth without a sign-in page answers 401', () async {
      await _inFolder((dir) async {
        Directory('$dir/tea-shop/ui/pages').createSync(recursive: true);
        File('$dir/tea-shop/lyn.json').writeAsStringSync('{}');
        File('$dir/tea-shop/ui/pages/index.lynd').writeAsStringSync('LynNode Index() => (<p>Home</p>);\n');
        File('$dir/tea-shop/ui/pages/own.lynd').writeAsStringSync('@Auth()\nLynNode Own() => (<p>Own</p>);\n');
        Future<String> title() async {
          final project = LynProject(LynConfig.load('$dir/tea-shop'));
          expect(project.compileAll().ok, true);
          final res = await project.handleInWorker(LynRequest(method: 'GET', rawUri: '/', headers: const {'host': 'localhost'}));
          expect((await project.handleInWorker(LynRequest(method: 'GET', rawUri: '/own', headers: const {'host': 'localhost'}))).status, 401);
          project.dispose();
          return RegExp('<title>(.*?)</title>').firstMatch(res.body)![1]!;
        }

        expect(await title(), 'tea-shop');
        File('$dir/tea-shop/.env').writeAsStringSync('APP_NAME="From env"\n');
        expect(await title(), 'From env');
        Env.unset('APP_NAME');
        File('$dir/tea-shop/lyn.json').writeAsStringSync('{"name": "Tea"}');
        expect(await title(), 'Tea');
        Env.unset('APP_NAME');
      });
    });

    test('a built app is for production, says what it lacks, and an app that was moved goes on', () async {
      await _inFolder((dir) async {
        expect((await _run(['new', '$dir/shop'])).$1, 0);
        final (built, said, err) = await _run(['build', '$dir/shop', '--exe']);
        expect(built, 0, err);
        expectContains(said, '  ./server migrate\n  ./server\nNo account is made in advance: the first one signs up at /register.');
        final env = {'PORT': '0', 'APP_ENV': '', 'LYN_ENV': '', 'APP_KEY': ''};
        for (final (args, why) in [('migrate --fresh', 'Unknown option --fresh'), ('serv', 'Unknown command "serv". There are serve, '), ('serve --port 1', 'The program takes PORT and HOST'), ('--port 1', '--port is not an option')]) {
          final (code, out) = await _shell('./server $args', dir: '$dir/shop/dist', env: env);
          expect(code, 1, args);
          expectContains(out, why);
        }
        expect(Directory('$dir/shop/dist/database').existsSync(), false);
        expectContains((await _shell('./server migrate', dir: '$dir/shop/dist', env: env)).$2, 'Migrated 001_create_users');
        final printed = StringBuffer();
        final (server, at) = await _serve('./server', '$dir/shop/dist', env: env, printed: printed);
        final visitor = _Visitor(at);
        try {
          expect((await visitor.get('/_lyn/studio')).$1, 404);
          expect((await visitor.rpc('signIn', ['admin@example.com', 'password'])).$1, 401);
          expect((await visitor.rpc('signUp', ['Ann', 'ann@example.com', 'correct horse'])).$1, 200);
          expectContains((await visitor.get('/dashboard')).$2, 'Hello, Ann');
          expectContains('$printed', 'WARNING: APP_KEY is not set');
        } finally {
          visitor.close();
          server.kill();
          await server.exitCode;
        }
        expect((await _run(['migrate', '$dir/shop'])).$1, 0);
        Directory('$dir/shop').renameSync('$dir/moved');
        expectContains((await _run(['migrate:status', '$dir/moved'])).$2, 'applied  001_create_users');
      });
    });
  });
}
