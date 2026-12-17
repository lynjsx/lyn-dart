# Application Admin Console & Granular RBAC

Mount the built-in Admin Console at `/_lyn/admin`:

```dart
app.admin(
  title: 'Acme Operations',
  ability: 'admin.access',
  allowLoopbackDev: !Env.isProduction(),
);
```

## Production Fail-Closed Guarantee
In production (`APP_ENV=production`), `/_lyn/admin` refuses all traffic unless at least one authentication mechanism is configured (`guard`, `ability`, `authenticate`, or `LYN_ADMIN_PASSWORD*`). Dev quick-login (`POST /_lyn/admin/api/dev-login`) is completely disabled in production.

## `@Admin` Auto-Discovery & 9 Typed Renderers
Annotate any server function or endpoint with `@Admin(...)`:

```dart
@Admin(label: 'Loan Ledger', group: 'Operations', view: 'table')
List<Map<String, dynamic>> listLoans() => Db.table('loans').get();

@Admin(label: 'Import CSV', group: 'Operations', view: 'import')
Map<String, dynamic> importRows(List<dynamic> rows) => {'imported': rows.length};
```

Supported views: `table`, `stats`, `chart`, `log`, `detail`, `form`, `import`, `action`, `custom`.

## Granular RBAC Permission Objects
- Auto-discovered from `<button permission="tasks.delete">`, `@Permission('tasks.delete')`, `isAllowed('...')`, and `Permissions.define(...)`.
- Backed by 7 SQL tables (`lyn_permission_objects`, `lyn_roles`, `lyn_role_permissions`, `lyn_user_groups`, `lyn_user_group_members`, `lyn_group_roles`, `lyn_user_roles`) with automatic in-memory fallback.
- Supports wildcards (`*`, `tasks.*`) and OR checks (`tasks.edit|tasks.admin`).
- Includes an **Effective Access Inspector** inside `/_lyn/admin` showing why any user has or lacks any permission.
