/// Full-Stack Batteries (Cache, Queue, Schedule, Events, Mailer, UiKit), LSP 3.17,
/// Live Worker Isolate E2E (examples/site), and Real Node.js BrowserSession Hydration E2E tests.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

void registerBatteriesAndE2eTests() {
  group('Full-Stack Batteries & LSP', () {
    test('LynCache Memory & File stores respect TTL and remember()', () async {
      LynCache.reset();
      await LynCache.put('k1', {'v': 1}, ttlSeconds: 60);
      expect(await LynCache.get('k1'), {'v': 1});
      var computed = 0;
      expect(await LynCache.remember('k2', () => ++computed, ttlSeconds: 60), 1);
      expect(await LynCache.remember('k2', () => ++computed, ttlSeconds: 60), 1);
      await LynCache.forget('k1');
      expect(await LynCache.get('k1'), null);

      final tmp = Directory.systemTemp.createTempSync('lyn_cache_');
      try {
        LynCache.use(FileCacheStore(tmp.path));
        await LynCache.put('disk_key', 'persisted', ttlSeconds: 60);
        expect(await LynCache.get('disk_key'), 'persisted');
      } finally {
        LynCache.reset();
        tmp.deleteSync(recursive: true);
      }
    });

    test('LynQueue supports priority, uniqueKey dedup, dead-letter retry, and live job progress', () async {
      Db.disconnectAll();
      Live.reset();
      LynQueue.reset();

      final order = <String>[];
      LynQueue.register('order.process', (job) async {
        job.progress(50, 'halfway');
        order.add(job.payload['tag'].toString());
        job.progress(100, 'done');
      });
      LynQueue.register('always_fail', (_) => throw StateError('boom'));

      final j1 = LynQueue.dispatch('order.process', {'tag': 'low'}, priority: 1);
      final j2 = LynQueue.dispatch('order.process', {'tag': 'high'}, priority: 10);
      final dup1 = LynQueue.dispatch('order.process', {'tag': 'uniq'}, uniqueKey: 'same-key');
      final dup2 = LynQueue.dispatch('order.process', {'tag': 'uniq'}, uniqueKey: 'same-key');
      expect(dup1, dup2, 'uniqueKey must deduplicate queued jobs');

      final processed = await LynQueue.work();
      expectTrue(processed >= 3);
      expect(order.first, 'high', 'higher priority job should execute first');
      expect(LynQueue.jobProgress(j1)?['progress'], 100);
      expect(LynQueue.jobProgress(j2)?['progress'], 100);

      final deadId = LynQueue.dispatch('always_fail', const {}, maxAttempts: 1);
      await LynQueue.work();
      expectTrue(LynQueue.failed().any((f) => f['id'] == deadId));
      expectTrue(LynQueue.retry(deadId));
      LynQueue.reset();
    });

    test('LynSchedule CronExpression matches schedules and runs due tasks', () async {
      final cron = CronExpression('*/15 9-17 * * 1-5');
      expectTrue(cron.isDue(DateTime(2026, 1, 5, 9, 0))); // Monday 09:00
      expectTrue(cron.isDue(DateTime(2026, 1, 5, 14, 30))); // Monday 14:30
      expectFalse(cron.isDue(DateTime(2026, 1, 5, 14, 31)));
      expectFalse(cron.isDue(DateTime(2026, 1, 4, 9, 0))); // Sunday

      LynSchedule.reset();
      var ran = 0;
      LynSchedule.call('heartbeat', '* * * * *', () => ran++, withoutOverlapping: true);
      final executed = await LynSchedule.runDue(DateTime(2026, 1, 5, 9, 0));
      expect(executed, ['heartbeat']);
      expect(ran, 1);
      LynSchedule.reset();
    });

    test('LynEvents dispatch and Mailer.fake() captures sent emails', () async {
      LynEvents.clear();
      final seen = <dynamic>[];
      LynEvents.on('user.joined', (p) => seen.add(p));
      await LynEvents.emit('user.joined', {'id': 9});
      expect(seen.length, 1);

      final fake = Mailer.fake();
      await Mailer.send(
        MailMessage()
          ..from('no-reply@example.com')
          ..to('ada@example.com')
          ..subject('Welcome')
          ..text('Hello Ada!'),
      );
      expect(fake.messages.length, 1);
      expect(fake.messages.first.subjectLine, 'Welcome');
    });

    test('UiKit catalog scaffolds components, CRUD pages, and export/install bundles', () {
      expectTrue(UiKit.catalog.length >= 4);
      final tmp = Directory.systemTemp.createTempSync('lyn_uikit_');
      try {
        final added = UiKit.addToProject('DataTable', tmp.path);
        expectTrue(File(added).existsSync());
        final crud = UiKit.generateCrudPage('Invoice', const ['number', 'amount']);
        expectContains(crud, 'Invoice');
        final bundle = UiKit.exportBundle(added);
        final outDir = Directory.systemTemp.createTempSync('lyn_uikit_dest_');
        try {
          final installed = UiKit.installBundle(bundle, outDir.path);
          expectTrue(File(installed).existsSync());
        } finally {
          outDir.deleteSync(recursive: true);
        }
      } finally {
        tmp.deleteSync(recursive: true);
      }
    });

    test('LSP 3.17 server handles initialize, didOpen diagnostics, completion, and hover', () {
      final lsp = LspServer();
      final init = lsp.handleMessage({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {},
      });
      expect((init?['result'] as Map)['capabilities'] != null, true);

      final uri = 'file:///tmp/demo.lynd';
      final diag = lsp.handleMessage({
        'jsonrpc': '2.0',
        'method': 'textDocument/didOpen',
        'params': {
          'textDocument': {
            'uri': uri,
            'text': 'LynNode Bad() {\n  var n = state(0);\n  return <button onclick={() { n = 1; }}>x</button>;\n}\n',
          },
        },
      });
      expect(diag?['method'], 'textDocument/publishDiagnostics');
      final diags = ((diag?['params'] as Map)['diagnostics'] as List);
      expectTrue(diags.isNotEmpty, 'LSP must publish diagnostic for lowercase onclick');

      final comp = lsp.handleMessage({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'textDocument/completion',
        'params': {'textDocument': {'uri': uri}, 'position': {'line': 0, 'character': 0}},
      });
      expectTrue(((comp?['result'] as Map)['items'] as List).isNotEmpty);

      final hover = lsp.handleMessage({
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'textDocument/hover',
        'params': {'textDocument': {'uri': uri}, 'position': {'line': 1, 'character': 12}},
      });
      expectContains(((hover?['result'] as Map)['contents'] as Map)['value'].toString(), 'state');
    });
  });

  group('End-to-End Live Worker & Real Browser Hydration', () {
    // A copy, so that what the apps write can be looked at. This process works in another folder than the app
    for (final (example, signIn, calls, written) in [
      (
        'roster',
        null,
        [
          ('save_shift', [0, 0, 1, '2031-03-04', '09:00', '17:00', 30, 'morning', 'draft', '']),
          ('create_time_off', ['2031-03-04', '2031-03-05', 'pto', 'A family visit']),
          ('dispatch_payroll_export', ['']),
          ('process_queued_jobs', [5]),
        ],
        'storage/exports/payroll-',
      ),
      ('kanban', ('signInUser', ['maya@sprintflow.io', 'demo1234']), [('sendSprintDigest', ['maya@sprintflow.io'])], 'storage/mail.log'),
      ('coop', ('signIn', ['elena@coop.local', 'coop1234']), <(String, List<Object?>)>[], ''),
    ]) {
      test('examples/$example keeps its files in storage/ and its database in database/, and its forms are accepted', () async {
        final from = Directory('examples/$example').absolute;
        final dir = Directory.systemTemp.createTempSync('lyn_example_');
        const own = ['.lyn-cache', 'database', 'storage', 'data'];
        for (final e in from.listSync(recursive: true).whereType<File>()) {
          final rel = e.path.substring(from.path.length + 1);
          if (own.contains(rel.split('/').first)) continue;
          File('${dir.path}/$rel').parent.createSync(recursive: true);
          e.copySync('${dir.path}/$rel');
        }
        // With the empty folders
        List<String> all(Directory at) => [
              for (final e in at.listSync(recursive: true))
                if (!e.path.substring(at.path.length).startsWith('/.lyn-cache')) e.path.substring(at.path.length + 1),
            ]..sort();
        final before = all(dir);
        final repository = all(from);
        final proj = LynProject(LynConfig.load(dir.path, dev: true));
        try {
          final rep = proj.compileAll(writeToCache: true);
          expectTrue(rep.ok, '${rep.diagnostics}');
          await proj.startWorker();
          var cookie = '';
          for (final (fn, args) in [if (signIn != null) signIn, ...calls]) {
            final res = await proj.handleInWorker(LynRequest(
              method: 'POST',
              rawUri: '/_lyn/rpc',
              headers: {
                'content-type': 'application/json', 'x-lyn-rpc': '1', 'host': 'localhost:8080', 'origin': 'http://localhost:8080', //
                if (cookie.isNotEmpty) 'cookie': cookie,
              },
              rawBody: Uint8List.fromList(utf8.encode(jsonEncode({'fn': fn, 'args': args}))),
            ));
            expect(res.status, 200, '$fn: ${res.body}');
            if (res.setCookies.isNotEmpty) cookie = res.setCookies.map((c) => c.split(';').first).join('; ');
          }
          final made = all(dir).where((f) => !before.contains(f)).toList();
          expectTrue(made.any((f) => f == 'database/app.sqlite'), '$made');
          expectTrue(made.any((f) => f.startsWith(written)), '$made');
          expect(made.map((f) => f.split('/').first).toSet().difference({'database', 'storage'}), <String>{});
          expect(all(from), repository, 'nothing in the folder that the process works in');
        } finally {
          proj.dispose();
          dir.deleteSync(recursive: true);
        }
      });
    }

    test('examples/site (Tea shop) runs end-to-end in live Isolate worker (SSR, 0-byte About, query sort/filter, redirect, 404)', () async {
      final siteDir = '${Directory.current.path}/examples/site';
      final cfg = LynConfig.load(siteDir, dev: true, studio: true, admin: true);
      final proj = LynProject(cfg);
      final rep = proj.compileAll(writeToCache: true);
      expectTrue(rep.ok, 'examples/site compile failed: ${rep.diagnostics}');

      await proj.startWorker();
      try {
        // 1. Home page SSR
        final home = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/'));
        expect(home.status, 200);
        expectContains(home.body, 'Welcome');
        expectContains(home.body, 'Tea shop');
        expectContains(home.body, '/site.css');

        // 2. About page has 0 bytes of page component JS (only persistent Layout island)
        final about = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/about'));
        expect(about.status, 200);
        expectContains(about.body, 'About us');
        expectContains(about.body, 'ships no JavaScript of its own');
        expectNotContains(about.body, 'data-pe-comp="About"');

        // 3. Products listing + query filter/sort
        final prods = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/products?sort=price&q=tea'));
        expect(prods.status, 200);
        expectContains(prods.body, 'Green tea');
        expectContains(prods.body, 'Black tea');

        // 4. Legacy /products/tea redirect -> /products/green-tea
        final redir = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/products/tea'));
        expect(redir.status, 302);
        expect(redir.headers['Location'], '/products/green-tea');

        // 5. Dynamic product route /products/{sku}
        final prod = await proj.handleInWorker(
          LynRequest(method: 'GET', rawUri: '/products/green-tea'),
        );
        expect(prod.status, 200);
        expectContains(prod.body, 'Sencha from Shizuoka.');
        expectContains(prod.body, 'Add to cart');
        expectContains(prod.body, 'data-pe-comp="Product"');

        // 6. Unknown SKU and unknown route render custom 404
        final badSku = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/products/unknown-sku'));
        expect(badSku.status, 404);
        expectContains(badSku.body, 'Nothing here');

        final nf = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/does-not-exist'));
        expect(nf.status, 404);
        expectContains(nf.body, 'Nothing here');
      } finally {
        proj.dispose();
      }
    });

    test('examples/kanban (SprintFlow) runs end-to-end in live Isolate worker (Board, Sprints, Team, Insights, API)', () async {
      final dir = '${Directory.current.path}/examples/kanban';
      final cfg = LynConfig.load(dir, dev: true, studio: true, admin: true);
      final proj = LynProject(cfg);
      final rep = proj.compileAll(writeToCache: true);
      expectTrue(rep.ok, 'examples/kanban compile failed: ${rep.diagnostics}');

      await proj.startWorker();
      try {
        final home = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/'));
        expect(home.status, 200);
        expectContains(home.body, 'SprintFlow');
        expectContains(home.body, 'SFL-101');
        expectContains(home.body, '/style.css');

        for (final path in const ['/sprints', '/team', '/insights', '/login']) {
          final r = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: path));
          expect(r.status, 200, 'Expected 200 for kanban $path, got ${r.status}: ${r.body.substring(0, r.body.length > 200 ? 200 : r.body.length)}');
        }

        final metrics = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/api/projects/metrics?project=SFL'));
        expect(metrics.status, 200);
        expectContains(metrics.body, 'SFL');
      } finally {
        proj.dispose();
      }
    });

    test('examples/roster (ShiftGrid) runs end-to-end in live Isolate worker (Roster, Staff, Requests, Analytics, APIs)', () async {
      final dir = '${Directory.current.path}/examples/roster';
      final cfg = LynConfig.load(dir, dev: true, studio: true, admin: true);
      final proj = LynProject(cfg);
      final rep = proj.compileAll(writeToCache: true);
      expectTrue(rep.ok, 'examples/roster compile failed: ${rep.diagnostics}');

      await proj.startWorker();
      try {
        final home = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/'));
        expect(home.status, 200);
        expectContains(home.body, 'ShiftGrid');
        expectContains(home.body, 'Elena Vance');
        expectContains(home.body, '/style.css');

        for (final path in const ['/staff', '/requests', '/analytics', '/login']) {
          final r = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: path));
          expect(r.status, 200, 'Expected 200 for roster $path, got ${r.status}');
        }

        final health = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/api/health'));
        expect(health.status, 200);
        final hJson = jsonDecode(health.body) as Map<String, dynamic>;
        expect(hJson['app'], 'ShiftGrid');
        expect(hJson['employees'], 12);
        expect(hJson['shifts'], 46);

        final forecast = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/api/roster/forecast'));
        expect(forecast.status, 200);
        expectContains(forecast.body, 'projectedCost');

        final holidays = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/api/holidays?year=2026&country=US'));
        expect(holidays.status, 200);
        expectContains(holidays.body, 'Independence Day');
      } finally {
        proj.dispose();
      }
    });

    test('examples/coop (BayaniCoop) runs end-to-end in live Isolate worker (Auth, RPC Login, all 11 authenticated portals, REST API)', () async {
      final dir = '${Directory.current.path}/examples/coop';
      final cfg = LynConfig.load(dir, dev: true, studio: true, admin: true);
      final proj = LynProject(cfg);
      final rep = proj.compileAll(writeToCache: true);
      expectTrue(rep.ok, 'examples/coop compile failed: ${rep.diagnostics}');

      await proj.startWorker();
      try {
        // 1. Unauthenticated / redirects to /login
        final unauth = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/'));
        expect(unauth.status, 302);
        expect(unauth.headers['Location'], '/login');

        // 2. Login & Signup pages render cleanly
        final loginPage = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/login'));
        expect(loginPage.status, 200);
        expectContains(loginPage.body, 'BayaniCoop Portal');
        expectContains(loginPage.body, 'Elena Santos');

        final signupPage = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/signup'));
        expect(signupPage.status, 200);
        expectContains(signupPage.body, 'New Member Signup');

        // 3. Public REST API /api/v1/*
        final summary = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/api/v1/summary'));
        expect(summary.status, 200);
        final sumJson = jsonDecode(summary.body) as Map<String, dynamic>;
        expect(sumJson['cooperative'], 'BayaniCoop Multi-Purpose Cooperative');
        expect(sumJson['activeMembers'], 6);

        final quote = await proj.handleInWorker(LynRequest(method: 'GET', rawUri: '/api/v1/loan-quote?configId=1&principal=30000&termMonths=6'));
        expect(quote.status, 200);
        expectContains(quote.body, 'monthlyPayment');

        // 4. Sign in via RPC signIn('elena@coop.local', 'coop1234') and inspect all authenticated portals
        final signInRes = await proj.handleInWorker(LynRequest(
          method: 'POST',
          rawUri: '/_lyn/rpc',
          headers: const {
            'content-type': 'application/json',
            'x-lyn-rpc': '1',
            'host': 'localhost:8080',
            'origin': 'http://localhost:8080',
          },
          rawBody: Uint8List.fromList(utf8.encode(jsonEncode({
            'fn': 'signIn',
            'args': {'email': 'elena@coop.local', 'password': 'coop1234'},
          }))),
        ));
        expect(signInRes.status, 200);
        final signInJson = jsonDecode(signInRes.body) as Map<String, dynamic>;
        expect(signInJson['ok'], true, 'signIn RPC failed: ${signInRes.body}');
        expect(signInJson['result'], '/');

        final cookieHeader = signInRes.setCookies
            .map((sc) => sc.split(';').first.trim())
            .where((s) => s.isNotEmpty)
            .join('; ');
        expectTrue(cookieHeader.isNotEmpty, 'signIn must set session cookie');

        final portalChecks = <String, String>{
          '/': 'Cooperative Dashboard',
          '/balances': 'Balance View',
          '/savings': 'Savings &amp; Share Capital',
          '/loans': 'Configurable Loan Application',
          '/appliances': 'Appliance Loan Configurator',
          '/store': 'Coop Online Store',
          '/raffles': 'Cooperative Raffle Draws',
          '/approvals': 'Pending Membership Signups',
          '/employees': 'Configurable Loan Products',
          '/board': 'Board of Directors Roster',
          '/petty-cash': 'Petty Cash Vouchers (PCV)',
        };
        for (final entry in portalChecks.entries) {
          final r = await proj.handleInWorker(LynRequest(
            method: 'GET',
            rawUri: entry.key,
            headers: {'cookie': cookieHeader},
          ));
          expect(r.status, 200, 'Expected 200 for coop ${entry.key}, got ${r.status}');
          expectContains(r.body, entry.value);
        }
      } finally {
        proj.dispose();
      }
    });

    test('Node.js BrowserSession hydrates runtime/dist/* JS, reacts to click events, and blocks __proto__ pollution (H-26)', () {
      final cf = FileCompiler.compileSource('''
LynNode MiniCounter() {
  var count = state(1);
  return (
    <div>
      <span id="val">{count}</span>
      <button id="inc" onClick={() { count = count + 1; }}>+</button>
    </div>
  );
}
''', file: 'MiniCounter.lynd');

      final lynJs = BrowserRuntime.assetJs('lyn');
      final dartHelpers = BrowserRuntime.emitDartHelpers(const ['isAllowed', 'truthy', 'withKey', 'without']);
      expectTrue(lynJs.isNotEmpty, 'runtime/dist/lyn.js must be prebuilt');
      expectContains(dartHelpers, '__pe.dart');

      final nodeCheck = Process.runSync('node', [
        '-e',
        '''
globalThis.window = globalThis;
globalThis.document = {
  querySelectorAll: () => [],
  querySelector: () => null,
  addEventListener: () => {},
  createElement: () => ({ setAttribute(){}, appendChild(){}, style: {} }),
};
$lynJs
$dartHelpers
// 1. Prototype pollution guard (H-26)
const obj = { a: 1 };
if (__pe.php.at(obj, '__proto__', true) !== undefined) throw new Error('at leaked __proto__');
if (__pe.php.at(obj, 'constructor', true) !== undefined) throw new Error('at leaked constructor');
__pe.php.setKey(obj, '__proto__', { polluted: true });
if (({}).polluted) throw new Error('prototype polluted!');

// 2. Compiled component JS registers cleanly & mutates reactive state
let registered = null;
globalThis.__lyn = { register: (name, def) => { registered = { name, def }; } };
${cf.jsComponents['MiniCounter']}
if (!registered || registered.name !== 'MiniCounter') throw new Error('Component failed to register');
const state = { count: 1 };
registered.def.events[0].fn(state, {}, {});
if (state.count !== 2) throw new Error('Expected count=2, got ' + state.count);
console.log('NODE_HYDRATION_OK');
''',
      ]);
      expect(nodeCheck.exitCode, 0, 'Node check failed: ${nodeCheck.stderr}');
      expectContains(nodeCheck.stdout.toString(), 'NODE_HYDRATION_OK');
    });
  });
}
