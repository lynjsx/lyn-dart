/// The pages of Studio and the Admin Console with what lyn-dart really answers, for an app with something in every section
/// and for one with nothing. The scripts in test/pages are lyn-php's, unchanged (its tests/js): smoke.js opens every view,
/// pages.js, access.js and activity.js use them as a person does. They run in the small document of dom.js; the cases of
/// activity.js once more in jsdom, which reads and writes HTML as a browser does (`npm ci --ignore-scripts`; CI has it).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/dev/activity_store.dart';
import 'harness.dart';
import 'studio_fixture.dart';

const _commit = 'a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4', _badge = 'components/Feedback/StatusBadge', _library = 'repo=lynjsx/php-components&branch=';
const _ui = 'lib/src/dev/ui';
const _studioCall = {'x-lyn-studio': '1', 'x-lyn-admin': '1', 'content-type': 'application/json', 'sec-fetch-site': 'same-origin', 'host': 'localhost:8080'};

typedef _Answers = Map<String, Map<String, dynamic>>;

/// What GitHub has: a library with one component, its demo, docs and picture. [empty]: a library with nothing.
void _gitHub({bool empty = false}) => Outbound.fake((method, url, headers, body) {
      OutboundResponse of(int status, String body) => OutboundResponse(status: status, headers: const {}, bodyBytes: Uint8List.fromList(utf8.encode(body)));
      final files = {
        '/registry.json': jsonEncode({
          'components': [
            if (!empty)
              {
                'name': 'StatusBadge', 'version': '1.1.0', 'category': 'Feedback', 'author': 'Jane Dev', 'website': 'https://janedev.example', 'contributedAt': '2026-12-10', //
                'description': 'A small pill', 'tags': ['badge', 'status'], 'file': '$_badge/component/StatusBadge.lynd', 'demo': '$_badge/demo/Demo.lynd',
                'docs': '$_badge/docs/README.md', 'faq': '$_badge/faq/FAQ.md', 'image': '$_badge/preview.png',
              },
          ],
        }),
        '/component/StatusBadge.lynd': 'LynNode StatusBadge(String label) => (<span>{label}</span>);\n',
        '/demo/Demo.lynd': '// (the cases look for this: function Demo)\nLynNode Demo() => (<StatusBadge label="Online" />);\n',
        '/docs/README.md': '# StatusBadge\n\nA **pill**.\n', '/faq/FAQ.md': '## Why?\n\nBecause.\n',
      };
      if (url.startsWith('https://api.github.com/repos/')) return of(200, jsonEncode({'sha': _commit}));
      for (final f in files.entries) {
        if (url.endsWith(f.key)) return of(200, f.value);
      }
      return of(404, 'Not Found');
    });

Future<Map<String, dynamic>> _ask(StudioApp app, String side, String action, {Object? body}) async {
  final res = await app.tester.request(body == null ? 'GET' : 'POST', '/_lyn/$side/api/$action', headers: _studioCall, body: body == null ? null : utf8.encode(jsonEncode(body)));
  if (res.status != 200) throw TestFailure('$action: ${res.status} ${res.body}');
  return jsonDecode(res.body) as Map<String, dynamic>;
}

Future<_Answers> _ofNothing({required bool database}) async {
  final all = _Answers();
  await withStudio(database: database, setUp: (app) => app.admin(allowLoopbackDev: true), (app) async {
    _gitHub(empty: true);
    all['studio'] = {
      for (final a in const [
        'overview', 'routes', 'graph', 'services', 'middlewares', 'impersonation', 'db/connections', 'db/tables', 'migrations', 'queue', 'live', 'schedules', 'mail', 'cache', //
        'profiler', 'ui/catalog', 'ui/remote?repo=lynjsx/dart-components&branch=main', 'diagnostics',
      ])
        a: await _ask(app, 'studio', a),
    };
    all['admin'] = {for (final a in const ['schema', 'docs', 'rbac']) a: await _ask(app, 'admin', a)};
    if (database) expect(Schema.tables(), const [], 'reading everything made no table');
    // (the lock files and what is kept of the profiler are .lyn-cache's)
    expect(Directory(app.dir).listSync().map((f) => f.uri.pathSegments.where((p) => p.isNotEmpty).last).where((n) => !n.startsWith('.lyn-cache')).toList()..sort(),
        [if (database) 'database', 'lyn.json']);
  });
  return all;
}

Future<dynamic> _nothing(List<dynamic> args, Map<String, dynamic> named, LynRequest request) async => {'ok': true};

void _shop(LynApp app) {
  RateLimiter.reset();
  Auth.defineGate('admin', (user, args) => user['role'] == 'admin');
  Permissions.define('cards.view', label: 'View cards', category: 'Cards', sources: const [
    {'kind': 'jsx_tag', 'tag': 'div', 'component': 'Card', 'file': 'ui/components/Card.lynd', 'line': 2},
  ]);
  AdminRegistry.group('Cards', icon: 'tasks', order: 1, description: 'Every card');
  AdminRegistry.register('rebuild', (args, r) => {'ok': true}, group: 'Maintenance', label: 'Rebuild the index');
  const component = 'ui/components/Card.lynd', api = 'ui/api/cards.lynd';
  app
    ..registerPage('/', 'Index', (props, r) => const LynNode('<b>Shop</b>'), layouts: const ['Layout'])
    ..registerEndpoint('/api/cards', 'cards', (r) => {'items': [{'id': 1, 'title': 'One', 'n': 5}, {'id': 2, 'title': 'Two', 'n': 7}]}, //
        auth: const AuthAnn(), file: api, line: 3, params: const [ParamDef(type: 'String', name: 'status', defaultExpr: "'open'"), ParamDef(type: 'int', name: 'page', defaultExpr: '1')],
        admin: const AdminAnn(group: 'Cards', view: 'table', label: 'All cards', columns: ['title', 'n'], fields: {
          'status': {'label': 'Status', 'type': 'select', 'options': {'open': 'Open', 'done': 'Done'}, 'help': 'Which ones', 'placeholder': 'any'},
        }))
    ..registerEndpoint('/api/cards/import', 'importCards', (r) => {'imported': 0}, methods: const ['POST'], file: api, line: 9,
        params: const [ParamDef(type: 'UploadedFile', name: 'file'), ParamDef(type: 'bool', name: 'dryRun', defaultExpr: 'false')],
        admin: const AdminAnn(group: 'Cards', view: 'import', label: 'Import cards', columns: ['title', 'n']))
    ..use(Cors())
    ..admin(allowLoopbackDev: true);
  app.rpc
    ..registerFn('cardNumbers', (a, n, r) async => {'cards': 2, 'open': true}, file: api, line: 14, admin: const AdminAnn(group: 'Reports', view: 'stats', label: 'Numbers', icon: 'chart', groupOrder: 3))
    ..registerFn('save_card', _nothing, auth: const AuthAnn('admin'), file: component, line: 7, params: const [ParamDef(type: 'String', name: 'title'), ParamDef(type: 'int', name: 'copies', defaultExpr: '1')],
        admin: const AdminAnn(group: 'Cards', view: 'action', label: 'Save a card', confirmMessage: 'Sure?', danger: true));
  app.migrations.add(Migration(name: 'create_notes', up: () => Schema.create('notes', (t) => t.id()), down: () => Schema.dropIfExists('notes')));
}

Future<_Answers> _ofShop() async {
  final all = _Answers();
  await withStudio(config: const {'name': 'Shop', 'navigation': 'mpa'}, setUp: _shop, files: const {
    '.env': 'APP_NAME=Shop\nAPP_SECRET=0123456789abcdef0123456789abcdef\n',
    'ui/pages/layout.lynd': 'LynNode Layout(LynNode children) {\n  final cart = context("cart", []);\n  return (<main><span>{cart.length}</span>{children}</main>);\n}\n',
    'ui/pages/index.lynd': 'LynNode Index() {\n  final cart = context("cart", []);\n  return (<section><b>{cart.length}</b><Card title="Cart" count={2}><Add /></Card></section>);\n}\n',
    'ui/components/Card.lynd': 'LynNode Card(String title, {int count = 0, LynNode? children}) {\n  final locale = context("locale", "en");\n'
        '  return (<div lang={locale} permission="cards.view"><h2>{title}</h2>{children}</div>);\n}\nLynNode Add() => (<button onClick={() { save_card("x"); }}>Add</button>);\n'
        "@Auth('admin')\n@Server\nString save_card(String title, {int copies = 1}) => title;\n",
  }, (app) async {
    Schema.create('users', (t) {
      t.id();
      for (final name in ['name', 'email', 'role', 'password']) {
        t.string(name);
      }
    });
    for (final (name, role) in [('Ada', 'admin'), ('Bob', 'editor'), ('Cy', 'viewer')]) {
      Db.table('users').insert({'name': name, 'email': '${name.toLowerCase()}@example.com', 'role': role, 'password': 'x'});
    }
    // A job that waits, one that failed, one that says how far it is
    LynQueue.register('fails', (job) => throw StateError('No paper'));
    LynQueue.register('counts', (job) => job.progress(50, 'Half'));
    LynQueue.register('waits', (job) {});
    LynQueue.dispatch('fails', {'n': 1}, maxAttempts: 1);
    LynQueue.dispatch('counts', {'n': 2});
    await LynQueue.work();
    LynQueue.dispatch('waits', {'n': 3}, delaySeconds: 3600);
    Mesh.register('billing', ['http://127.0.0.1:9']);
    await LynCache.put('cards.all', [1, 2], ttlSeconds: 60);
    await LynCache.put('cards.kept', [1]);
    Permissions.saveCustom('cards.print', label: 'Print cards', category: 'Cards', description: 'On paper');
    final role = Permissions.createRole('editors', 'Editors', description: 'Who edit', permissions: ['cards.view', 'cards.print'])['id'] as int;
    final desk = Permissions.createUserGroup('desk', 'Desk', description: 'The desk')['id'] as int;
    Permissions.setGroupRoles(desk, [role]);
    Permissions.setGroupMembers(desk, ['2']);

    // Events, tasks that ran, failed and can't run, and mail, kept as a server with Studio does
    ActivityStore(app.app.config.cacheDir).renew();
    ActivityStore.keepIn(app.app.config.cacheDir);
    Live.reset();
    Live.allow('orders');
    Live.allow('orders:{id}');
    Live.publish('orders', {'id': 1, 'note': '</script>'});
    Live.publish('job:17');
    LynSchedule.call('clean-up', '0 3 * * *', () {});
    LynSchedule.call('report', '0 0 31 2 *', () => throw StateError('No space left'));
    LynSchedule.call('odd', 'not a cron', () {});
    for (final task in LynSchedule.list().take(2)) {
      await LynSchedule.runNow(task);
    }
    Mailer.use(ArrayMailTransport());
    await Mailer.send(MailMessage()
        .from('shop@example.com', 'Shop')
        .to('ann@example.com', 'Ann')
        .to('bob@example.com')
        .cc('cy@example.com')
        .bcc('di@example.com')
        .replyTo('desk@example.com', 'Desk')
        .header('X-Order', '7')
        .subject('Your order')
        .text('It is on its way')
        .html('<h1>Hello</h1><p><a href="https://shop.example/reset?token=abc">Choose a new password</a></p>')
        .attach('invoice.pdf', utf8.encode('twenty-three bytes long')));
    Mailer.use(_Down());
    await expectThrowsAsync<Object>(() => Mailer.send(MailMessage().from('shop@example.com').to('eve@example.com').text('Hi')));

    _gitHub();
    // Requests for the profiler: a page, a server function and one that is refused
    await app.tester.get('/?q=1');
    await app.tester.request('POST', '/_lyn/rpc', headers: {..._studioCall, 'x-lyn-rpc': '1'}, body: utf8.encode('{"fn":"save_card","args":["x"]}'));
    await app.tester.get('/api/cards');

    final studio = all['studio'] = {
      for (final a in const [
        'overview', 'routes', 'services', 'middlewares', 'impersonation', 'db/connections', 'db/tables', 'db/rows?table=users&page=1', 'migrations', 'queue', 'live', 'schedules', //
        'mail', 'cache', 'ui/catalog', 'ui/remote?${_library}main',
      ])
        a: await _ask(app, 'studio', a),
    };
    for (final m in studio['mail']['messages'] as List) {
      studio['mail/message?id=${m['id']}'] = await _ask(app, 'studio', 'mail/message?id=${m['id']}');
    }
    // With a file that doesn't compile and one that uses a component there isn't
    app.write('ui/components/Broken.lynd', 'LynNode Broken() => (<div>);\n');
    app.write('ui/components/Lost.lynd', 'LynNode Lost() => (<Missing title="x" />);\n');
    for (final a in const ['graph', 'diagnostics']) {
      studio[a] = await _ask(app, 'studio', a);
    }
    for (final file in const ['component/StatusBadge.lynd', 'demo/Demo.lynd', 'docs/README.md', 'faq/FAQ.md']) {
      final a = 'ui/remote/preview?file=$_badge/$file&$_library$_commit';
      studio[a] = await _ask(app, 'studio', a);
    }
    studio['profiler'] = await _ask(app, 'studio', 'profiler'); // (before the console's: they are requests too)
    final admin = all['admin'] = {'dev-login': await _ask(app, 'admin', 'dev-login', body: {'id': '1'})};
    for (final a in const ['schema', 'docs', 'rbac', 'rbac/inspect?userId=2&check=cards.view']) {
      admin[a] = await _ask(app, 'admin', a);
    }
  });
  return all;
}

class _Down implements MailTransport {
  @override
  Future<void> send(MailMessage message) => throw StateError("smtp://app:S3cr/et@1@mail.example.com doesn't answer");
}

/// What the page can show and lyn-dart has no way to say (an event's name, a task's description and time zone), and what it
/// says in words of its own (a mailer of the app goes by the name of its class). It knows how many follow a channel, which
/// lyn-php doesn't. lyn-php's cases look for them, so they are put in, as the API's document has them.
_Answers _asPhpHasIt(_Answers full) {
  final all = {for (final e in (jsonDecode(jsonEncode(full)) as Map<String, dynamic>).entries) e.key: e.value as Map<String, dynamic>};
  final studio = all['studio']!;
  for (final e in studio['live']['events'] as List) {
    if (e['channel'] == 'job:17') e['event'] = 'finished';
  }
  for (final c in studio['live']['channels'] as List) {
    c['subscribers'] = null;
  }
  for (final p in studio['diagnostics']['problems'] as List) {
    p['message'] = '${p['message']}'.replaceFirst('Unclosed JSX tag: expected </div>', '<div> is never closed');
  }
  studio['overview']['text']['crudAuthLabel'] = 'Protect with <code>@Auth</code>'; // ("()" would be an empty namespace there)
  for (final m in [...studio['mail']['messages'] as List, for (final e in studio.entries) if (e.key.startsWith('mail/message')) e.value]) {
    if (m['transport'] == '_Down') m['transport'] = 'custom';
  }
  final tasks = studio['schedules']['tasks'] as List;
  tasks[0]
    ..['description'] = 'Old <files> go'
    ..['timezone'] = 'Asia/Tokyo';
  tasks[2]['problem'] = 'Invalid cron expression: ${tasks[2]['problem']}';
  return all;
}

void registerSharedPagesTests() {
  group('Studio\'s and the console\'s pages with what they are answered', () {
    late Directory dir;
    (int, String) node(String script, List<String> args, {String? dom}) {
      final ran = Process.runSync('node', ['test/pages/$script', ...args], environment: {if (dom != null) 'LYN_TEST_DOM': dom});
      return (ran.exitCode, '${ran.stdout}${ran.stderr}');
    }

    String file(String name, Object answers) => (File('${dir.path}/$name.json')..writeAsStringSync(jsonEncode(answers))).path;

    void smoke(String name, _Answers answers, int atLeast) {
      final (code, said) = node('smoke.js', [file(name, answers), _ui]);
      expectTrue(code == 0 && said.contains(' views, nothing wrong'), '$name: $said');
      expectTrue(int.parse(said.trim().split(' ').first) >= atLeast, said);
    }

    List<String> cases(String script) {
      final names = [for (final m in RegExp(r'^ {2,4}async (\w+)\(\) \{$', multiLine: true).allMatches(File('test/pages/$script').readAsStringSync())) m[1]!];
      expectTrue(names.length > 10, '$script has cases');
      return names;
    }

    void use(String answers, List<String> names, {String? only, String? dom}) {
      final (_, said) = node('pages.js', [_ui, answers, if (only != null) only], dom: dom);
      final results = <Map<String, dynamic>>[];
      for (final line in LineSplitter.split(said.trim())) {
        try {
          results.add(jsonDecode(line) as Map<String, dynamic>);
        } on FormatException {
          throw TestFailure('pages.js: $said');
        }
      }
      expect([for (final r in results) if (r['ok'] != true) '${r['name']}: ${r['message']}'].join('\n'), '');
      expect({for (final r in results) r['name']}.toList()..sort(), names.toSet().toList()..sort(), 'every case ran');
    }

    Future<void> inFolder(Future<void> Function() body) async {
      dir = Directory.systemTemp.createTempSync('lyn_pages_');
      try {
        await body();
      } finally {
        dir.deleteSync(recursive: true);
      }
    }

    test('an app with nothing, with and without a database', () => inFolder(() async {
          smoke('nothing', await _ofNothing(database: false), 18);
          smoke('empty', await _ofNothing(database: true), 18);
        }));

    test('an app with something in every section, opened and used', () => inFolder(() async {
          final full = await _ofShop();
          expectNotContains(jsonEncode(full), 'S3cr');
          smoke('full', full, 60);
          final broken = {for (final e in full.entries) e.key: {...e.value}};
          broken['studio']!.remove('mail');
          final (code, said) = node('smoke.js', [file('broken', broken), _ui]);
          expect(code, 1);
          expectContains(said, 'studio activity/mail: there is no answer for mail');

          final like = file('like', _asPhpHasIt(full)), activity = cases('activity.js');
          use(like, [...activity, ...cases('pages.js'), ...cases('access.js')]);
          if (Directory('node_modules/jsdom').existsSync()) {
            use(like, activity, only: 'activity', dom: './jsdom.js');
          } else {
            expect(Platform.environment['CI'], null, 'CI has jsdom');
            print('  (without jsdom: npm ci --ignore-scripts)');
          }
        }));
  });
}
