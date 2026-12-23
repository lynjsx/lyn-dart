/// Application Admin Console (/_lyn/admin) & Granular RBAC Permission Objects tests.
library;

import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

void registerAdminRbacTests() {
  group('Admin Console & Granular RBAC', () {
    test('RBAC engine supports 7-table SQLite persistence, roles, groups, wildcards, OR checks, and Effective Access Inspector', () {
      Db.disconnectAll();
      Permissions.reset();
      Db.connect('sqlite::memory:');
      try {
        Permissions.define('tasks.view', label: 'View Tasks', category: 'Kanban');
        Permissions.define('tasks.delete', label: 'Delete Tasks', category: 'Kanban');
        Permissions.define('billing.refund', label: 'Issue Refunds', category: 'Billing');

        final leadRole = Permissions.createRole(
          'lead',
          'Team Lead',
          permissions: const ['tasks.*'],
        );
        final engGroup = Permissions.createUserGroup('eng', 'Engineering');
        Permissions.assignRoleToGroup(engGroup['id'] as int, leadRole['id'] as int);
        Permissions.addUserToGroup(engGroup['id'] as int, 'user-42');

        expectTrue(Permissions.hasTables());
        final u = {'id': 'user-42', 'name': 'Kenji'};
        expectTrue(Permissions.allowed('tasks.view', user: u));
        expectTrue(Permissions.allowed('tasks.delete', user: u));
        expectFalse(Permissions.allowed('billing.refund', user: u));
        // OR check syntax
        expectTrue(Permissions.allowed('billing.refund|tasks.delete', user: u));
        expectFalse(Permissions.allowed('billing.refund|admin.nuke', user: u));

        // Effective Access Inspector
        final report = Permissions.inspectUser('user-42');
        expectTrue((report['permissions'] as List).contains('tasks.*'));
        expect((report['role_ids'] as List).length, 1);
      } finally {
        Permissions.reset();
        Db.disconnectAll();
      }
    });

    test('Admin Console is fail-closed in production and blocks dev-login in production (H-02)', () async {
      Env.reset();
      Env.set('APP_ENV', 'production');
      try {
        // Unguarded admin throws immediately in production (fail-closed H-02)
        expectThrows<StateError>(() => LynApp()..admin());

        // Even with a guard configured, dev-login is completely disabled in production!
        final guarded = LynApp()..admin(ability: 'admin.access', allowLoopbackDev: true);
        final t = AppTester(guarded);
        final devLogin = await t.postJson(
          '/_lyn/admin/api/dev-login',
          const {},
          headers: const {'x-lyn-admin': '1', 'host': '127.0.0.1'},
        );
        expect(devLogin.status, 403);
      } finally {
        Env.reset();
      }
    });

    test('Admin Console discovers @Admin RPCs, enforces X-Lyn-Admin: 1, executes invoke/export/CSV, and manages RBAC API', () async {
      Env.reset();
      Env.set('APP_ENV', 'local');
      Permissions.reset();
      AdminRegistry.reset();
      try {
        final app = LynApp();
        app.rpc.registerFn(
          'listItems',
          (args, named, req) => [
            {'id': 1, 'name': 'Matcha', 'price': 34},
            {'id': 2, 'name': 'Kyusu', 'price': 68},
          ],
          admin: const AdminAnn(label: 'Items', group: 'Store', view: 'table'),
        );
        app.rpc.registerFn(
          'importItems',
          (args, named, req) {
            final rows = (named['rows'] ?? (args.isNotEmpty ? args.first : const [])) as List;
            return {'imported': rows.length};
          },
          params: const [ParamDef(type: 'List<dynamic>', name: 'rows')],
          admin: const AdminAnn(label: 'Import Items', group: 'Store', view: 'import'),
        );
        app
          ..hot()
          ..studio(impersonationUsersProvider: () => [{'id': 7, 'name': 'Ada', 'role': 'Admin'}, {'id': 8, 'name': 'Bob', 'role': 'member'}])
          ..admin(title: 'Test Admin', allowLoopbackDev: true);
        final t = AppTester(app);

        // Missing X-Lyn-Admin header -> 403
        final missingHdr = await t.get('/_lyn/admin/api/schema');
        expect(missingHdr.status, 403);

        // Dev login on localhost succeeds and sets session cookie
        final login = await t.postJson(
          '/_lyn/admin/api/dev-login',
          const {'id': 7},
          headers: const {'x-lyn-admin': '1', 'host': 'localhost:8080'},
        );
        expect(login.status, 200);
        final cookie = login.setCookies.map((c) => c.split(';').first).join('; ');
        final authHdrs = {'x-lyn-admin': '1', 'host': 'localhost:8080', 'cookie': cookie};

        // Schema discovers both @Admin items
        final meta = await t.get('/_lyn/admin/api/schema', headers: authHdrs);
        expect(meta.status, 200);
        final metaJson = meta.json() as Map<String, dynamic>;
        expect((metaJson['items'] as List).length, 2);

        // Invoke table view
        final invoked = await t.postJson(
          '/_lyn/admin/api/invoke',
          {'id': 'admin_rpc:listItems', 'args': {}},
          headers: authHdrs,
        );
        expect(invoked.status, 200);
        expect(((invoked.json() as Map)['result'] as List).length, 2);

        // Export CSV
        final csvRes = await t.postJson(
          '/_lyn/admin/api/export',
          {'id': 'admin_rpc:listItems', 'args': {}},
          headers: authHdrs,
        );
        expect(csvRes.status, 200);
        expectContains(csvRes.body, 'id,name,price');
        expectContains(csvRes.body, 'Matcha');

        // CSV Import
        final impRes = await t.postJson(
          '/_lyn/admin/api/invoke',
          {'id': 'admin_rpc:importItems', 'csv': 'name,price\nSencha,22\nChasen,29\n'},
          headers: authHdrs,
        );
        expect(impRes.status, 200);
        expect(((impRes.json() as Map)['result'] as Map)['imported'], 2);

        // RBAC Role & Group management via Admin API
        final roleRes = await t.postJson(
          '/_lyn/admin/api/rbac/roles',
          {'name': 'Auditor', 'permissions': ['items.view']},
          headers: authHdrs,
        );
        expect(roleRes.status, 200);
        expect(((roleRes.json() as Map)['role'] as Map)['slug'], 'auditor');
      } finally {
        AdminRegistry.reset();
        Permissions.reset();
        Env.reset();
      }
    });

    test('a page that needs no database is shown while that is down; what checks a permission still fails', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_rights_');
      final errors = <String>[];
      ErrorLog.handler = (where, error, stack) => errors.add('$where: $error');
      try {
        final app = LynApp(LynConfig.load(dir.path, dev: true))
          ..registerPage('/plain', 'Plain', (p, r) => LynNode.raw('<p>plain</p>'))
          ..registerPage('/', 'Home', (p, r) => ComponentContext.island(LynNode.raw('<p>open</p>'), id: 'i1', component: 'Home', state: const {}, props: const {}, dartHelpers: const ['isAllowed']))
          ..registerPage('/items', 'Items', (p, r) => LynNode.raw('<p>items</p>'), permissions: const [PermissionAnn(key: 'items.view')]);
        Permissions.define('items.view');
        Db.register('default', () => throw StateError('no route to the database'), isDefault: true, dialect: 'mysql');
        final t = AppTester(app)..actingAs({'id': 'u1', 'name': 'Kim'});
        expect((await t.get('/plain')).status, 200);
        expect(errors, const <String>[], 'its browser code asks for no permission');
        for (var i = 0; i < 3; i++) {
          final page = await t.get('/');
          expect([page.status, page.body.contains('<p>open</p>')], [200, true], page.body);
        }
        expect(errors.length, 1, '$errors');
        expectContains(errors.single, 'no route to the database');
        expect((await t.get('/items')).status, 500);
        expectThrows<StateError>(() => Permissions.allowed('items.view', user: {'id': 'u1'}));
      } finally {
        ErrorLog.handler = null;
        Permissions.reset();
        Db.disconnectAll();
        Db.useDefault(null);
        Auth.reset();
        dir.deleteSync(recursive: true);
      }
    });

    test('a role that another process takes away counts from the next request on', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_rights_');
      try {
        final path = '${dir.path}/app.sqlite';
        Db.connect('sqlite:$path');
        Permissions.define('items.view');
        final role = Permissions.createRole('reader', 'Reader', permissions: const ['items.view']);
        Permissions.assignRoleToUser('u1', role['id'] as int);
        final app = LynApp(LynConfig.load(dir.path, dev: true))
          ..registerPage('/items', 'Items', (p, r) => LynNode.raw('<p>items</p>'), permissions: const [PermissionAnn(key: 'items.view')]);
        final t = AppTester(app)..actingAs({'id': 'u1', 'name': 'Kim'});
        Future<int> status() async => (await t.get('/items')).status;
        expect([await status(), Permissions.allowed('items.view', user: {'id': 'u1'})], [200, true]);
        final other = DbConnection(SqliteDbDriver(path));
        other.execute('DELETE FROM lyn_user_roles');
        expect([await status(), Permissions.allowed('items.view', user: {'id': 'u1'})], [403, false]);
        other.close();
      } finally {
        Permissions.reset();
        Db.disconnectAll();
        Auth.reset();
        dir.deleteSync(recursive: true);
      }
    });
  });
}
