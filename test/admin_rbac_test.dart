/// Application Admin Console (/_lyn/admin) & Granular RBAC Permission Objects tests.
library;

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
  });
}
