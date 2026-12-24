/// lyn.json, the layout of a project, `lynd new` and what the generators write where.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/cli.dart';
import 'package:lyn_dart/src/cli/scaffold.dart';
import 'package:lyn_dart/src/dev/activity_store.dart';
import 'harness.dart';
import 'served.dart';

Future<(int, String, String)> _run(List<String> args) async {
  final out = StringBuffer();
  final err = StringBuffer();
  final code = await LynCli.run(args, out: out, err: err);
  return (code, '$out', '$err');
}

/// A folder of its own with [files], removed afterwards. Its name has a space in it.
Future<void> _inFolder(Map<String, String> files, Future<void> Function(String dir) body) async {
  final tmp = Directory(Directory.systemTemp.createTempSync('lyn config ').resolveSymbolicLinksSync());
  try {
    files.forEach((path, text) => File('${tmp.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text));
    await body(tmp.path);
  } finally {
    Env.reset();
    Db.disconnectAll();
    if (Platform.isMacOS || Platform.isLinux) Process.runSync('chmod', ['-R', 'u+w', tmp.path]);
    tmp.deleteSync(recursive: true);
  }
}

String _refusal(String dir) {
  try {
    LynConfig.load(dir);
  } on LynConfigException catch (e) {
    return '$e';
  }
  return '';
}

void registerProjectConfigTests() {
  group('Project configuration', () {
    test('a build deletes nothing but earlier builds, also when "cache" is the app itself', () async {
      final theirs = ['gen/tasks/a.csv', 'gen/task-lists/a.csv', 'gen/task1-1/a.csv', 'studio/mail/list.json', 'public/a.css', 'data/a.csv'];
      await _inFolder({
        'lyn.json': jsonEncode({'cache': '.'}),
        'ui/pages/index.lynd': "import 'package:lyn_dart/lyn_dart.dart';\n\nLynNode Index() {\n  return (<main>Home</main>);\n}\n",
        for (final f in theirs) f: f,
        'gen/task2-1/lyn_bundle.dart': '// of a command that was killed',
      }, (dir) async {
        for (final d in ['gen/tasks', 'gen/task-lists', 'gen/task1-1', 'gen/task2-1']) {
          Process.runSync('touch', ['-t', '202601010000', '$dir/$d']);
        }
        final project = LynProject(LynConfig.load(dir))..ownBuild();
        expect(project.compileAll().ok, true);
        final task = File(project.lastBundlePath!).parent;
        expect(task.existsSync(), true);
        project.removeBuild();
        expect(task.existsSync(), false);
        final first = LynProject(LynConfig.load(dir))..compileAll();
        final number = int.parse(RegExp(r'[/\\]b(\d+)[/\\]lyn_bundle').firstMatch(first.lastBundlePath!)![1]!);
        File('$dir/gen/b${number + 1}/a.csv')
          ..parent.createSync()
          ..writeAsStringSync('theirs');
        expect(LynProject(LynConfig.load(dir)).compileAll().ok, true);
        expect(File('$dir/gen/b${number + 1}/a.csv').readAsStringSync(), 'theirs');
        ActivityStore(dir).clearMails();
        for (final f in theirs) {
          expect(File('$dir/$f').existsSync() ? File('$dir/$f').readAsStringSync() : 'gone', f);
        }
        expect(Directory('$dir/gen/task2-1').existsSync(), false);
      });
    });

    test('every standard key counts, and has its default when it is missing', () async {
      await _inFolder({
        'lyn.json': jsonEncode({
          'name': ' My app ', 'sources': ['src', 'more'], 'pages': 'src/routes', 'components': 'more/parts', 'public': 'web', 'cache': 'tmp/c', //
          'navigation': 'mpa', 'bootstrap': 'app/main.dart', 'database': 'data/my.sqlite', 'migrations': 'data/changes', 'port': 9123, 'later': 1,
        }),
      }, (dir) async {
        final c = LynConfig.load(dir);
        expect([
          c.name, c.title, c.sourceDirs, c.uiDir, c.pagesDir, c.componentsDir, c.publicDir, c.cacheDir, c.navigation, c.bootstrap, //
          c.databaseFile, c.migrationsDir, c.port, c.problems, c.renamed,
        ], [
          'My app', 'My app', ['$dir/src', '$dir/more'], '$dir/src', '$dir/src/routes', '$dir/more/parts', '$dir/web', '$dir/tmp/c', 'mpa', //
          '$dir/app/main.dart', '$dir/data/my.sqlite', '$dir/data/changes', 9123, const <String>[], const <String>[],
        ]);
      });
      await _inFolder({'lyn.json': '\uFEFF{\r\n}\r\n', 'app/boot.dart': ''}, (dir) async {
        final c = LynConfig.load(dir);
        expect([
          c.name, c.sourceDirs, c.pagesDir, c.componentsDir, c.publicDir, c.cacheDir, c.navigation, c.bootstrap, c.databaseFile, c.migrationsDir, c.port, //
        ], [
          null, ['$dir/ui'], '$dir/ui/pages', '$dir/ui/components', '$dir/public', '$dir/.lyn-cache', 'spa', '$dir/app/boot.dart', null, //
          '$dir/database/migrations', 8080,
        ]);
      });
    });

    test('old keys and folders are read, and the new names said once', () async {
      await _inFolder({
        'lyn.json': jsonEncode({'title': 'Shop', 'ui': 'ui', 'navigation': 'ssr', 'admin': true}),
        'ui/Pages/Index.lynd': 'LynNode Index() => (<p>hi</p>);',
        'ui/Components/Card.lynd': 'LynNode Card() => (<p>card</p>);',
        'migrations/1_a.dart': '',
      }, (dir) async {
        final c = LynConfig.load(dir);
        expect([c.name, c.navigation, c.admin, c.pagesDir, c.componentsDir, c.migrationsDir],
            ['Shop', 'mpa', true, '$dir/ui/Pages', '$dir/ui/Components', '$dir/migrations']);
        final (code, _, err) = await _run(['check', dir]);
        expect(code, 0, 'old names are no error');
        expect(err.trim().split('\n').length, 1, err);
        expectContains(err, '"title" is now "name"');
        expectContains(err, '"ui" is now "sources": ["ui"]');
        expectContains(err, 'migrations/ is now database/migrations/');
      });
      await _inFolder({
        'lyn.json': jsonEncode({'title': 'Old', 'name': 'New', 'ui': 'old', 'sources': {'fresh': r'App\Ui'}}),
        'migrations/1_a.dart': '', 'database/migrations/1_a.dart': '', //
      }, (dir) async {
        final c = LynConfig.load(dir);
        expect([c.name, c.sourceDirs, c.migrationsDir], ['New', ['$dir/fresh'], '$dir/database/migrations'], 'the new names count');
        expectContains(c.renamed.join(), 'doesn\'t count');
      });
    });

    test('one wrong value is named, its default used, and the others count; check and build fail with it', () async {
      const wrong = {
        'name': 7, 'pages': 3, 'components': <String, String>{}, 'public': <Object>[], 'cache': true, 'navigation': 'fast', 'database': 1, //
        'migrations': false, 'port': 'http', 'admin': 'yes', 'services': 4, 'storage': '',
      };
      for (final MapEntry(:key, :value) in wrong.entries) {
        await _inFolder({
          'lyn.json': jsonEncode({if (key != 'name') 'name': 'Kept', key: value}),
          'ui/pages/index.lynd': 'LynNode Index() => (<p>hi</p>);', //
        }, (dir) async {
          final c = LynConfig.load(dir);
          expect(c.problems.length, 1, key);
          expectContains(c.problems.single, '"$key" must be');
          expect(c.name, key == 'name' ? null : 'Kept', key);
          expect([c.port, c.navigation, c.pagesDir, c.publicDir], [8080, 'spa', '$dir/ui/pages', '$dir/public'], key);
          final (code, _, err) = await _run(['check', dir]);
          expect(code, 1, key);
          expect('"$key" must be'.allMatches(err).length, 1, err);
          if (key == 'port') expect((await _run(['build', dir])).$1, 1);
        });
      }
      for (final port in [0, -1, 65536, 80.5]) {
        await _inFolder({'lyn.json': '{"port": $port}'}, (dir) async => expect(LynConfig.load(dir).port, 8080, '$port'));
      }
      // All of `public` is served: never the project with its database and secrets
      for (final public in ['.', '..', '/', 'public/..', '']) {
        await _inFolder({'lyn.json': jsonEncode({'public': public})}, (dir) async {
          final c = LynConfig.load(dir);
          expect([c.publicDir, c.problems.length], ['$dir/public', 1], public);
        });
      }
      await _inFolder({'lyn.json': '{"pages": false}'}, (dir) async => expect(LynConfig.load(dir).pagesDir, null));
    });

    test('what an app can\'t run without stops it: broken JSON, sources, the bootstrap', () async {
      final refused = {
        '{"name": "x",\n "port": 80,,}': 'line 2', '[1]': 'must be a JSON object', '"x"': 'must be a JSON object', '{"sources": 4}': '"sources"', //
        '{"sources": []}': '"sources"', '{"sources": [""]}': '"sources"', '{"sources": "ui"}': '"sources"', '{"bootstrap": 3}': '"bootstrap"',
        '{"bootstrap": "a\\u0000b"}': '"bootstrap"',
      };
      for (final MapEntry(key: json, value: message) in refused.entries) {
        await _inFolder({'lyn.json': json}, (dir) async {
          expectContains(_refusal(dir), message, json);
          final (code, _, err) = await _run(['check', dir]);
          expect(code, 1, json);
          expectContains(err, message);
        });
      }
      await _inFolder({'lyn.json': '{"bootstrap": "app/gone.dart"}', 'ui/pages/index.lynd': 'LynNode Index() => (<p>hi</p>);'}, (dir) async {
        final (code, _, err) = await _run(['check', dir]);
        expect(code, 1);
        expectContains(err, 'There is no file app/gone.dart');
      });
      await _inFolder({'lyn.json': ''}, (dir) async => expect(LynConfig.load(dir).port, 8080, 'an empty file has no keys'));
    });

    test('every source folder belongs to the app, and app/ may be imported from it', () async {
      await _inFolder({
        'lyn.json': jsonEncode({'sources': ['ui', 'billing'], 'bootstrap': 'app/boot.dart', 'database': 'database/app.sqlite'}),
        'app/boot.dart': "import 'package:lyn_dart/lyn_dart.dart';\nvoid bootstrap(LynApp app) { Context.set('by', 'boot'); }",
        'app/prices.dart': "String money(int c) => '\$c cents';",
        'ui/pages/index.lynd': "import '../../../app/prices.dart';\nLynNode Index() => (<main><Bill />{money(450)} {Context.get('by')} {Db.select('SELECT 41 + 1 AS n').first['n']}</main>);",
        'billing/bill.lynd': 'LynNode Bill() => (<p>BILL</p>);', //
      }, (dir) async {
        final project = LynProject(LynConfig.load(dir));
        expect(project.compileAll().diagnostics, const <Object>[]);
        try {
          expect(File('$dir/database/app.sqlite').existsSync(), false, 'made by the first query, not before');
          final res = await project.handleInWorker(LynRequest(method: 'GET', rawUri: '/', remoteAddr: '127.0.0.1'));
          for (final text in ['BILL', '450 cents', 'boot', '42']) {
            expectContains(res.body, text);
          }
          expect(File('$dir/database/app.sqlite').existsSync(), true);
        } finally {
          project.dispose();
        }
      });
    });

    test('the bootstrap\'s own connection wins over "database"', () {
      try {
        Db.disconnectAll();
        Db.useDefault('/nonexistent/never.sqlite');
        expect(Db.hasConnection, true);
        Db.connect(':memory:');
        expect(Db.select('SELECT 1 AS n').single['n'], 1);
        Db.disconnectAll();
        expect(Db.hasConnection, false);
      } finally {
        Db.disconnectAll();
      }
    });
  });

  group('lynd new', () {
    const base = {
      'lyn.json', '.env', '.env.example', '.gitignore', 'app/boot.dart', 'ui/pages', 'ui/components', 'public', 'database/migrations', //
    };

    test('every preset has the standard layout and lyn.json, and its app works', () async {
      await _inFolder(const {}, (dir) async {
        for (final preset in NewApp.presets) {
          final app = '$dir/my-$preset shop';
          final (code, out, err) = await _run(['new', app, if (preset != 'default') '--$preset']);
          expect([code, err], [0, ''], preset);
          expectContains(out, 'lynd serve');
          for (final path in base) {
            expect(FileSystemEntity.typeSync('$app/$path') != FileSystemEntityType.notFound, true, '$preset $path');
          }
          final json = jsonDecode(File('$app/lyn.json').readAsStringSync()) as Map;
          expect(json.keys.join(' '), 'name sources pages components extension public cache navigation bootstrap database migrations port');
          expect(json['name'], 'My ${preset[0].toUpperCase()}${preset.substring(1)} Shop');
          final env = File('$app/.env').readAsStringSync();
          expectTrue(RegExp(r'^APP_KEY=[0-9a-f]{64}$', multiLine: true).hasMatch(env), env);
          expectNotContains(File('$app/.env.example').readAsStringSync(), RegExp(r'APP_KEY=(\w+)').firstMatch(env)![1]!);
          if (!Platform.isWindows) expect(File('$app/.env').statSync().mode & 0x3f, 0, 'nobody else reads the key');
          for (final ignored in ['.env', '.lyn-cache/', 'database/*.sqlite']) {
            expect(LineSplitter.split(File('$app/.gitignore').readAsStringSync()).contains(ignored), true, ignored);
          }

          expect((await _run(['check', app])).$1, 0, preset);
          final analyzed = Process.runSync('dart', ['analyze', '$app/.lyn-cache/gen']);
          expect(analyzed.exitCode, 0, '${analyzed.stdout}');
          if (preset != 'minimal') expect((await _run(['migrate', '--dir', app])).$1, 0, preset);
          final project = LynProject.fromDir(app, dev: true);
          try {
            Future<LynResponse> get(String path) => project.handleInWorker(LynRequest(method: 'GET', rawUri: path, headers: const {'host': 'localhost'}, remoteAddr: '127.0.0.1'));
            expect((await get(preset == 'api' ? '/api/health' : '/')).status, 200, preset);
            if (preset == 'api') expect(jsonDecode((await get('/api/items')).body)['total'], 0);
            if (preset == 'default') {
              expect((await get('/dashboard')).status, 302);
              expect((await get('/login')).status, 200);
            }
            if (preset == 'saas') expect((await get('/projects')).status, 302);
            expectContains((await get('/_lyn/admin')).body, 'My ${preset[0].toUpperCase()}${preset.substring(1)} Shop Admin');
          } finally {
            project.dispose();
            Permissions.reset();
            Env.reset();
          }
        }
      });
    });

    test('a folder with files of yours is left alone; one with a new repository\'s isn\'t, and keeps them', () async {
      await _inFolder({'taken/notes.txt': 'mine', 'repo/README.md': 'mine', 'repo/.gitignore': 'mine', 'repo/.git/HEAD': 'x', 'file': ''}, (dir) async {
        for (final target in ['taken', 'file']) {
          final (code, _, err) = await _run(['new', '$dir/$target']);
          expect(code, 1, target);
          expectContains(err, target);
        }
        expect(Directory('$dir/taken').listSync().length, 1);
        expect((await _run(['new', '$dir/repo', '--minimal'])).$1, 0);
        expect([File('$dir/repo/README.md').readAsStringSync(), File('$dir/repo/.gitignore').readAsStringSync()], ['mine', 'mine']);
        expect((await _run(['new', '$dir/repo'])).$1, 1, 'a second time');
        expect((await _run(['new'])).$1, 1);
        expect((await _run(['new', '$dir/x', '--fancy'])).$1, 1);
        expect(Directory('$dir/x').existsSync(), false);
      });
    });

    test('a name with quotes, dollars, markup or an emoji can\'t break the code', () async {
      await _inFolder(const {}, (dir) async {
        for (final name in ["it's \$5 {x} <b>", 'café-🍵', '...', '-']) {
          expect(NewApp.titleOf('$dir/$name').isNotEmpty, true);
          NewApp.write('$dir/$name', 'minimal');
          expect((await _run(['check', '--dir', '$dir/$name'])).$1, 0, name);
        }
        expect(NewApp.titleOf('/srv/my_shop-app/'), 'My Shop App');
      });
    });
  });

  group('Generators', () {
    test('they write where lyn.json says, and nothing with a name that isn\'t one', () async {
      await _inFolder({
        'lyn.json': jsonEncode({'sources': ['src'], 'pages': 'src/routes', 'components': 'src/parts', 'migrations': 'data/changes'}), //
      }, (dir) async {
        expect((await _run(['make', 'Card', '--dir', dir])).$1, 0);
        expect((await _run(['make:page', 'about', '--dir', dir])).$1, 0);
        expect((await _run(['make:model', 'Order', '--dir', dir])).$1, 0);
        expect((await _run(['make:migration', 'orders', '--dir', dir])).$1, 0);
        expect((await _run(['ui:add', 'DataTable', '--dir', dir])).$1, 0);
        for (final path in ['src/parts/Card.lynd', 'src/routes/about.lynd', 'app/models/order.dart', 'src/parts/DataTable.lynd']) {
          expect(File('$dir/$path').existsSync(), true, path);
        }
        expect(Directory('$dir/data/changes').listSync().length, 1);
        expect(Directory('$dir/ui').existsSync(), false);
        expect((await _run(['make', 'Card', '--dir', dir])).$1, 1, 'it exists');
        for (final bad in ['../Card', 'a b', '1x', "x'y", '']) {
          for (final what in ['make', 'make:page', 'make:model', 'make:migration']) {
            expect((await _run([what, bad, '--dir', dir])).$1, 1, '$what $bad');
          }
        }
        expect((await _run(['check', dir])).$1, 0);
      });
    });

    test('lowercase folders on every disk, and ui/Pages where a project has it', () async {
      await _inFolder({'lyn.json': '{}', 'ui/Pages/.keep': '', 'ui/Components/.keep': ''}, (dir) async {
        await _run(['make', 'Card', '--dir', dir]);
        await _run(['make:page', 'about', '--dir', dir]);
        expect([for (final e in Directory('$dir/ui').listSync()) e.path.split('/').last]..sort(), ['Components', 'Pages']);
        expect(File('$dir/ui/Pages/about.lynd').existsSync(), true);
      });
      await _inFolder({'lyn.json': '{}'}, (dir) async {
        await _run(['make', 'Card', '--dir', dir]);
        expect(Directory('$dir/ui').listSync().single.path.split('/').last, 'components');
      });
    });
  });

  group('The .env file', () {
    Future<void> read(Object text, void Function(String? Function(String name) of) body) => _inFolder({}, (dir) async {
          final file = File('$dir/.env');
          text is String ? file.writeAsStringSync(text) : file.writeAsBytesSync(text as List<int>);
          Env.reset();
          Env.load(dir);
          body(Env.get);
        });

    test('comments, quotes, export and variables in a value are read as in other languages', () async {
      await read('APP_ENV=production # the server\nA="x # y" # why\nB=\'\${APP_ENV} # y\'\t# why\nC=a#b\nCOLOR=#fff\nEMPTY= # nothing\nexport D=1\nexport\tE=2\n'
          'exporter=3\nEARLY=\${LATE}/\${D}\nLATE="late\${NOBODY}"\nLOOP=\${POOL}\nPOOL=\${LOOP}\nQ="it"s"\n #X=1\nG = spaced \nOPEN="a # b\r\n', (of) {
        expect({for (final n in ['APP_ENV', 'A', 'B', 'C', 'COLOR', 'EMPTY', 'D', 'E', 'exporter', 'EARLY', 'LATE', 'Q', 'X', '#X', 'G', 'OPEN']) n: of(n)}, {
          'APP_ENV': 'production', 'A': 'x # y', 'B': r'${APP_ENV} # y', 'C': 'a#b', 'COLOR': '#fff', 'EMPTY': '', 'D': '1', 'E': '2', //
          'exporter': '3', 'EARLY': r'late${NOBODY}/1', 'LATE': r'late${NOBODY}', 'Q': 'it"s', 'X': null, '#X': null, 'G': 'spaced', 'OPEN': '"a',
        });
        expectTrue(of('LOOP')!.contains(r'${'), 'no endless loop');
        expectTrue(Env.isProduction());
        expect(Env.unknownStage, null);
      });
    });

    test('a file that is no UTF-8 is read as Latin-1, and one in UTF-16 stops the start', () async {
      final umlaut = [0xC3, 0x84, 0x3D, 0x31, 10]; // Ä=1
      await read([...utf8.encode('NAME=Caf'), 0xE9, 10, ...utf8.encode('APP_ENV=prod\n')], (of) => expect([of('NAME'), Env.isProduction()], ['Caf\u00e9', true]));
      await read([0xEF, 0xBB, 0xBF, ...utf8.encode('APP_ENV=prod\nN='), 0xE9, 10], (of) => expect([of('N'), Env.isProduction()], ['\u00e9', true]));
      await read(umlaut, (of) => expect(of('\u00c4'), '1'));
      const text = 'APP_ENV=production\n';
      for (final bytes in [
        [0xFF, 0xFE, for (final c in text.codeUnits) ...[c, 0]], [0xFE, 0xFF, for (final c in text.codeUnits) ...[0, c]], [for (final c in text.codeUnits) ...[c, 0]], //
      ]) {
        final e = await expectThrowsAsync<FormatException>(() => read(bytes, (_) {}));
        expectContains(e.message, 'Save it as UTF-8');
      }
    });

    test('only the names of a developer\'s environment are development; the first variable that says something counts', () {
      try {
        for (final (lyn, app, production, warned) in [
          ('', '', false, false), (null, null, false, false), (null, 'Development', false, false), (null, 'dev', false, false), (null, ' LOCAL ', false, false), //
          (null, 'test', false, false), (null, 'testing', false, false), (null, 'PROD', true, false), (null, 'production', true, false), (null, 'staging', true, true), //
          (null, 'productoin', true, true), (null, r'${STAGE}', true, true), ('local', 'production', false, false), (' ', 'production', true, false), ('live', 'local', true, true),
        ]) {
          Env.reset();
          if (lyn != null) Env.set('LYN_ENV', lyn);
          if (app != null) Env.set('APP_ENV', app);
          expect([Env.isProduction(), Env.unknownStage != null], [production, warned], '$lyn, $app');
        }
        expect(Env.unknownStage, 'LYN_ENV=live counts as production. For development, write development, local or test');
      } finally {
        Env.reset();
      }
    });

    test('lynd serve with a comment behind APP_ENV=production, or a name nobody knows, has no Studio, and says so', () async {
      for (final (line, warning) in [('APP_ENV=production # the server', ''), ('APP_ENV=prodction', 'APP_ENV=prodction counts as production')]) {
        await _inFolder({'lyn.json': '{}', '.env': '$line\n', 'ui/pages/index.lynd': "LynNode Home() => <p>open</p>;\n"}, (dir) async {
          final app = await Served.start(Directory(dir), await freePort());
          try {
            await app.until('running at');
            expect([(await app.get('/')).$1, (await app.get('/_lyn/studio')).$1, (await app.get('/_lyn/hmr')).$1], [200, 404, 404], line);
            if (warning.isNotEmpty) expectContains('${app.output}', warning);
          } finally {
            await app.stop();
          }
        });
      }
    });
  });
}
