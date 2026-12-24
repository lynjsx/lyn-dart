/// Source files end in .lynd or .ldart: both are read, side by side, and lyn.json says which one the generators write.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/cli.dart';
import 'package:lyn_dart/src/cli/scaffold.dart';
import 'package:lyn_dart/src/compiler/source_file.dart';
import 'package:lyn_dart/src/dev/port_info.dart';
import 'package:lyn_dart/src/lsp/host_check.dart';
import 'package:lyn_dart/src/ui/remote_registry.dart';
import 'harness.dart';
import 'served.dart';
import 'studio_fixture.dart';

Future<(int, String, String)> _run(List<String> args) async {
  final out = StringBuffer(), err = StringBuffer();
  final code = await LynCli.run(args, out: out, err: err);
  return (code, '$out', '$err');
}

Future<void> _app(Map<String, String> files, Future<void> Function(String dir) body, {Map<String, Object?> config = const {}}) async {
  final dir = Directory(Directory.systemTemp.createTempSync('lyn ext ').resolveSymbolicLinksSync());
  try {
    ({'lyn.json': jsonEncode(config), ...files}).forEach((path, text) => File('${dir.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text));
    await body(dir.path);
  } finally {
    Env.reset();
    Permissions.reset();
    Db.disconnectAll();
    dir.deleteSync(recursive: true);
  }
}

List<String> _problems(String dir) =>
    [for (final d in LynProject(LynConfig.load(dir)).compileAll(writeToCache: false).diagnostics) '${'${d['file']}'.substring(dir.length + 1)}:${d['line']}: ${d['message']}'];

List<String> _sources(String dir) =>
    [for (final f in Directory(dir).listSync(recursive: true)) if (SourceFile.isSource(f.path) && !f.path.contains('.lyn-cache')) f.path.substring(dir.length + 1)]..sort();

LynRequest _get(String uri) => LynRequest(method: 'GET', rawUri: uri, headers: const {'host': 'localhost'}, remoteAddr: '127.0.0.1');

void registerSourceExtensionTests() {
  group('File extensions', () {
    test('what is a source file, and what it is named', () {
      for (final (path, name) in [('ui/pages/Index.lynd', 'Index'), ('ui/pages/Index.ldart', 'Index'), ('/a.lynd/B.ldart', 'B'), ('Two.lynd.ldart', 'Two.lynd'), (r'C:\x\Kärtchen.ldart', 'Kärtchen')]) {
        expect([SourceFile.isSource(path), SourceFile.nameOf(path)], [true, name], path);
      }
      for (final path in ['Card.dart', 'Card.lynd.bak', 'Card.ldart~', 'Card.lyn-ui.json', 'Card.LDART', 'ldart', '.ldart', 'x/.lynd', 'Cardldart', '']) {
        expect(SourceFile.isSource(path), false, path);
      }
    });

    test('a project of both: pages, layouts, components, functions and types work across them, and a rename changes no address', () async {
      String card(String name) => 'LynNode $name({String text = \'\'}) {\n  var n = state(0);\n  return <b onClick={() => n++}>$name: {text} {n}</b>;\n}\n';
      await _app({
        'ui/pages/layout.ldart': 'LynNode Layout({LynNode children = LynNode.empty}) => <main id="own">{children}</main>;\n',
        'ui/pages/index.lynd': "String save(String x) => shout(x);\nLynNode Index() {\n  var said = state('');\n  return <div onClick={() => said = save('a')}><Fresh text=\"from lynd\" />{said}</div>;\n}\n",
        'ui/pages/blog/[slug].ldart': "LynNode Post({String slug = ''}) => <Old text={shout(slug)} />;\n",
        'ui/pages/not_found.ldart': 'LynNode NotFound() => <p>nothing here</p>;\n',
        'ui/api/ping.ldart': "@Route('/api/ping')\nDict ping() => dict('ok', true);\n",
        'ui/lib/shout.ldart': 'String shout(String s) => s.toUpperCase();\n',
        'ui/components/Fresh.ldart': card('Fresh'),
        'ui/components/Old.lynd': card('Old'),
        'ui/components/notes.ldart.txt': 'not a source',
      }, (dir) async {
        for (final old in [true, false]) {
          if (!old) File('$dir/ui/components/Old.lynd').renameSync('$dir/ui/components/Old.ldart');
          expect(_problems(dir), const <String>[]);
          final project = LynProject(LynConfig.load(dir, dev: true));
          try {
            expect(project.discoverLyndFiles().length, 8);
            Future<(int, String)> get(String path) async {
              final res = await project.handle(_get(path));
              return (res.status, res.body);
            }

            expectContains((await get('/')).$2, '<main id="own">');
            expectContains((await get('/')).$2.replaceAll(RegExp('<!--.*?-->'), ''), 'Fresh: from lynd');
            expectContains((await get('/blog/hello')).$2.replaceAll(RegExp('<!--.*?-->'), ''), 'Old: HELLO');
            expect((await get('/nothing')).$1, 404);
            expectContains((await get('/nothing')).$2, 'nothing here');
            expect(await get('/api/ping'), (200, '{"ok":true}'));
          } finally {
            project.dispose();
          }
        }
      });
    });

    test('one component, page, layout or 404 page in two files is an error that names both', () async {
      const p = 'LynNode';
      for (final (a, b, problem) in [
        ('ui/pages/about.ldart', 'ui/pages/about.lynd', 'Duplicate component name "About": ui/pages/about.ldart:1 declares it too'),
        ('ui/components/X.ldart', 'ui/components/X.lynd', 'Duplicate component name "About": ui/components/X.ldart:1 declares it too'),
      ]) {
        await _app({a: '$p About() => <p>one</p>;', b: '$p About() => <p>two</p>;'}, (dir) async {
          expect(_problems(dir).first, '$b:1: $problem');
          expect((await _run(['check', dir])).$1, 1);
        });
      }
      for (final (a, b, problem) in [
        ('ui/pages/about.ldart', 'ui/pages/about.lynd', 'ui/pages/about.ldart is the page /about too: there can be one'),
        ('ui/pages/shop/layout.ldart', 'ui/pages/shop/layout.lynd', 'ui/pages/shop/layout.ldart is the layout of ui/pages/shop too: there can be one'),
        ('ui/pages/404.lynd', 'ui/pages/not_found.ldart', "ui/pages/404.lynd is the page of ui/pages for an address that there isn't too: there can be one"),
      ]) {
        await _app({a: '$p One({LynNode children = LynNode.empty}) => <p>one{children}</p>;', b: '$p Two({LynNode children = LynNode.empty}) => <p>two{children}</p>;'},
            (dir) async => expect(_problems(dir), ['$b:1: $problem']));
      }
      // The same names in two folders are two things
      await _app({'ui/pages/layout.lynd': '$p L1({LynNode children = LynNode.empty}) => <p>{children}</p>;', 'ui/pages/a/layout.ldart': '$p L2({LynNode children = LynNode.empty}) => <p>{children}</p>;',
        'ui/pages/a/index.lynd': '$p I1() => <p>a</p>;', 'ui/pages/index.ldart': '$p I2() => <p>a</p>;'}, (dir) async => expect(_problems(dir), const <String>[]));
    });

    test('"extension" in lyn.json: one of the two, else the default and a word about it', () async {
      for (final (value, used, wrong) in <(Object?, String, bool)>[
        ('lynd', 'lynd', false), ('ldart', 'ldart', false), (null, 'lynd', false), ('dart', 'lynd', true), ('.ldart', 'lynd', true), ('LDART', 'lynd', true), (7, 'lynd', true), ('', 'lynd', true), //
      ]) {
        await _app(const {}, config: {'extension': value}, (dir) async {
          final config = LynConfig.load(dir);
          expect([config.extension, config.copyWith(dev: true).extension], [used, used], '$value');
          expect(config.problems, wrong ? ['"extension" must be "lynd" or "ldart": using "lynd"'] : const <String>[], '$value');
          expect(PortInfo.framework(config)['fileExt'], '.$used');
        });
      }
      expect(PortInfo.framework()['fileExt'], '.lynd');
    });

    test('the generators write the project\'s extension, and never a second file beside the first', () async {
      await _app(const {}, config: {'extension': 'ldart', 'database': 'app.sqlite'}, (dir) async {
        final here = ['--dir', dir];
        for (final (args, made) in [
          (['make', 'Badge'], 'ui/components/Badge.ldart'), (['make:page', 'about'], 'ui/pages/about.ldart'), (['ui:add', 'DataTable'], 'ui/components/DataTable.ldart'), //
          (['ui:crud', 'Task'], 'ui/pages/task.ldart'), (['make:crud', 'Gadget', 'name'], 'ui/pages/gadgets.ldart'),
        ]) {
          expect((await _run([...args, ...here])).$1, 0, '$args');
          expectTrue(File('$dir/$made').existsSync(), made);
          final (again, _, err) = await _run([...args, ...here]);
          expect(again, 1);
          expectContains(err, made.split('/').last, '$args');
        }
        // The other extension doesn't make a second file either
        File('$dir/lyn.json').writeAsStringSync('{"database": "app.sqlite"}');
        final before = _sources(dir);
        expect((await _run(['make', 'Badge', ...here])).$1, 1);
        expect((await _run(['ui:add', 'DataTable', '--force', ...here])).$1, 0);
        expect((await _run(['make:crud', 'Gadget', 'name', '--force', ...here])).$1, 0);
        expect(_sources(dir), before);
        expect((await _run(['check', dir])).$1, 0);

        final (_, bundle, _) = await _run(['ui:export', '$dir/ui/components/Badge.ldart']);
        expect(jsonDecode(bundle)['name'], 'Badge');
        File('$dir/ui/components/Badge.ldart').deleteSync();
        File('$dir/b.json').writeAsStringSync(bundle);
        expect((await _run(['ui:install', '$dir/b.json', ...here])).$1, 0);
        expectTrue(File('$dir/ui/components/Badge.lynd').existsSync());
      });
    });

    test('lynd new --ext: every preset in .ldart, with "extension" in its lyn.json', () async {
      await _app(const {}, (dir) async {
        for (final preset in NewApp.presets) {
          final app = '$dir/$preset';
          expect((await _run(['new', app, if (preset != 'default') '--$preset', '--ext=ldart'])).$1, 0);
          expectTrue(_sources(app).isNotEmpty && _sources(app).every((f) => f.endsWith('.ldart')), '${_sources(app)}');
          expect(jsonDecode(File('$app/lyn.json').readAsStringSync())['extension'], 'ldart');
          expect(_problems(app), const <String>[], preset);
        }
        expect((await _run(['new', '--ext', 'lynd', '$dir/usual', '--minimal'])).$1, 0);
        expect(jsonDecode(File('$dir/usual/lyn.json').readAsStringSync())['extension'], 'lynd');
        expectTrue(_sources('$dir/usual').every((f) => f.endsWith('.lynd')));
        for (final wrong in ['dart', '.ldart', '', '../x', '1']) {
          final (code, _, err) = await _run(['new', '$dir/wrong', '--minimal', '--ext=$wrong']);
          expect([code, err], [1, "Error: Unknown extension '$wrong': Lyn's source files end in .lynd or .ldart\n"]);
        }
        expect(Directory('$dir/wrong').existsSync(), false);
      });
    });

    test('Studio: installing from a repository, exporting, the kit\'s list and the name of the extension', () => withStudio((app) async {
          const source = "LynNode Chip({String text = ''}) => (<i>{text}</i>);\n";
          Outbound.fake((method, url, headers, body) =>
              OutboundResponse(status: 200, headers: const {}, bodyBytes: utf8.encode('$url'.contains('/commits/') ? '{"sha":"${'a' * 40}"}' : source)));
          expect(((await app.get('overview'))['framework'] as Map)['fileExt'], '.ldart');
          for (final (file, made) in [('components/Chip/component/Chip.lynd', 'Chip'), ('components/Pin.ldart', 'Pin')]) {
            final config = LynConfig.load(app.dir);
            Outbound.fake((method, url, headers, body) => OutboundResponse(
                status: 200, headers: const {}, bodyBytes: utf8.encode('$url'.contains('/commits/') ? '{"sha":"${'a' * 40}"}' : source.replaceAll('Chip', made))));
            final done = await RemoteRegistry.install(file, config, repo: 'someone/components', branch: 'main');
            expect(done.path, '${app.dir}/ui/components/$made.ldart', 'the project\'s extension counts, not the repository\'s');
          }
          for (final wrong in ['components/Chip.dart', 'components/../Chip.ldart', 'Chip.ldart.dart']) {
            await expectThrowsAsync<RemoteRegistryException>(() => RemoteRegistry.install(wrong, LynConfig.load(app.dir), repo: 'someone/components', branch: 'main'), wrong);
          }
          expect((await app.post('ui/add', {'name': 'DataTable'}))['path'], 'ui/components/DataTable.ldart');
          final kit = [for (final c in (await app.get('ui/catalog'))['catalog'] as List) if (c['installed'] == true) c['name']];
          expect(kit, ['DataTable']);
          expect(((await app.post('ui/export', {'file': 'ui/components/Chip.ldart'}))['bundle'] as Map)['name'], 'Chip');
        }, config: {'extension': 'ldart'}));

    test('lynd serve sees a saved and a new .ldart file, and an error names it with its line', () async {
      await _app({'ui/pages/index.ldart': 'LynNode Home() => <p>one</p>;\n'}, (dir) async {
        final app = await Served.start(Directory(dir), await freePort());
        try {
          await app.until('running at');
          expectContains((await app.get('/')).$2, '<p>one</p>');
          File('$dir/ui/pages/index.ldart').writeAsStringSync('LynNode Home() {\n  final x = 1;\n  if (x > 0) throw StateError(\'here\');\n  return <p>two</p>;\n}\n');
          File('$dir/ui/pages/more.ldart').writeAsStringSync('LynNode More() => <p>more</p>;\n');
          await app.until('compiled again');
          expectContains((await app.get('/', {'accept': 'text/html'})).$2, 'ui/pages/index.ldart:3');
          for (var i = 0; i < 100 && (await app.get('/more')).$1 != 200; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          expectContains((await app.get('/more')).$2, '<p>more</p>');
        } finally {
          await app.stop();
        }
      });
    });

    test('the editor\'s check of a .ldart file, with a function of a .lynd file', () async {
      await _app({'ui/lib/a.lynd': 'String hi(String x) => x;\n', 'ui/pages/index.ldart': "LynNode Home() {\n  final a = hi('x');\n  return <p>{a}</p>;\n}\n"}, (dir) async {
        final check = HostCheck();
        try {
          final page = '$dir/ui/pages/index.ldart';
          final text = File(page).readAsStringSync();
          expect(await check.diagnostics(page, text), <dynamic>[]);
          final wrong = await check.diagnostics(page, text.replaceFirst("hi('x')", "hi(nope)"));
          expect([for (final d in wrong) d['range']['start']['line']], [1]);
        } finally {
          check.dispose();
        }
      });
    });
  });

  group('The app a command is about', () {
    test('a folder after the command, --dir, or the current one; a word too many is refused', () async {
      await _app({
        'a/lyn.json': '{"database": "a.sqlite", "bootstrap": "boot.dart"}', 'a/ui/pages/index.lynd': 'LynNode Home() => <p>a</p>;', 'b/notes.txt': '', //
        'a/boot.dart': "import 'package:lyn_dart/lyn_dart.dart';\nvoid bootstrap(LynApp app) {\n  app.migrations.add(Migration(name: 'one', up: () => Schema.create('t', (t) => t.id()), down: () {}));\n  LynSchedule.call('tidy', '@daily', () {});\n}\n",
      }, (dir) async {
        final (code, out, err) = await _run(['migrate', '$dir/a']);
        expect([code, out], [0, 'Migrated one\n'], err);
        expectTrue(File('$dir/a/a.sqlite').existsSync());
        expect((await _run(['migrate:status', '--dir=$dir/a'])).$2, 'applied  one\n');
        expectContains((await _run(['schedule:list', '$dir/a'])).$2, 'tidy');
        expect((await _run(['queue:retry', 'job_1', '$dir/a'])).$3, 'There is no failed job job_1.\n');
        expect((await _run(['queue:retry', '--dir', '$dir/a', 'job_1'])).$3, 'There is no failed job job_1.\n');
        expect((await _run(['queue:work', '--queue', 'mails', '$dir/a'])).$2, 'Processed 0 job(s).\n');
        for (final (args, why) in [
          (['migrate', '$dir/none'], 'There is no folder'), (['migrate', '$dir/b'], 'There are no .lynd files in'), (['migrate', '$dir/a', 'x'], '"x" is one word too many'), //
          (['queue:status', '$dir/a', '--dir', '$dir/a'], 'is one word too many'),
          (['make', 'Card', '$dir/b'], 'is not the folder of a Lyn app'), (['make', 'Card', 'Other'], '"Other" is not the folder'), (['make', 'Card', '$dir/a', 'x'], '"x" is one word too many'),
          (['make', '--dir', '$dir/a'], 'Usage: lynd make <ComponentName>'), (['make:crud', 'Tea', 'name', '$dir/a'], 'is the folder of an app: write --dir'),
        ]) {
          final (code, _, err) = await _run(args);
          expect(code, 1, '$args');
          expectContains(err, why, '$args');
        }
        for (final args in [['make', 'Card'], ['make:page', 'about'], ['make:model', 'Tea'], ['make:migration', 'teas'], ['ui:add', 'Pagination'], ['ui:crud', 'Task'], ['ui:crud', 'Job', 'name,at']]) {
          expect((await _run([...args, '$dir/a'])).$1, 0, '$args');
        }
        expect(_sources('$dir/a'), ['ui/components/Card.lynd', 'ui/components/Pagination.lynd', 'ui/pages/about.lynd', 'ui/pages/index.lynd', 'ui/pages/job.lynd', 'ui/pages/task.lynd']);
        expect([File('$dir/a/app/models/tea.dart').existsSync(), Directory('$dir/a/database/migrations').listSync().length], [true, 1]);
      });
    });

    test('"database" may say sqlite:, and is refused when it names another database', () async {
      for (final (value, file) in [
        ('database/app.sqlite', '/database/app.sqlite'), ('sqlite:database/app.sqlite', '/database/app.sqlite'), ('SQLite:a.sqlite', '/a.sqlite'), ('sqlite::memory:', ':memory:'), (':memory:', ':memory:'), //
      ]) {
        await _app(const {}, config: {'database': value}, (dir) async => expect(LynConfig.load(dir).databaseFile, file.startsWith('/') ? '$dir$file' : file, value));
      }
      await _app(const {}, config: {'database': 'sqlite:///srv/app.sqlite'}, (dir) async => expect(LynConfig.load(dir).databaseFile, '/srv/app.sqlite'));
      for (final value in ['mysql://app:S3cr/et@1@db.example/x', 'file:app.sqlite', 'pgsql:host=x', 'sqlite:', 'sqlite://']) {
        await _app(const {}, config: {'database': value}, (dir) async {
          final e = expectThrows<LynConfigException>(() => LynConfig.load(dir), value);
          expectContains(e.message, '"database" is the path of an SQLite file');
          expectNotContains(e.message, 'S3cr');
          expect(Directory(dir).listSync().length, 1, 'nothing is made');
        });
      }
    });
  });
}
