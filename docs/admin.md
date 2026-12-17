# Admin Console

The admin console is a place for an app's own admin functions at `/_lyn/admin`: lists, forms, CSV imports and actions, taken from functions
you mark with `@Admin`, and the management of roles and **Permission Objects**.

Turn it on with `"admin": true` in `lyn.json` (`lynd new` does), with `lynd serve --admin`, or in the bootstrap file:

```dart
// bootstrap.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  Db.connect('sqlite:${app.config.root}/data.sqlite');
  Schema.create('orders', (t) {
    t.id();
    t.string('item');
    t.integer('total');
  });
  app.admin(title: 'Shop admin', ability: 'admin.access');
}
```

With both, the settings in the bootstrap file count.

## Admin functions

```dart
// ui/api/admin.lynd
/// All orders, newest first.
@Auth('admin.access')
@Admin(group: 'Orders', label: 'All orders', view: 'table', order: 1)
List<Dict> adminOrders() => Db.table('orders').orderBy('id', 'DESC').get();

@Auth('admin.access')
@Admin(group: 'Orders', label: 'Totals', view: 'stats', order: 2)
Dict adminTotals() => {'orders': Db.table('orders').count(), 'sum': Db.table('orders').sum('total')};

@Auth('admin.access')
@Admin(group: 'Orders', label: 'Add an order', view: 'form', submitLabel: 'Save', order: 3)
Dict adminAddOrder(String item, int total) {
  final clean = validate({'item': item, 'total': total}, {'item': 'required|max:80', 'total': 'integer|min:0'});
  return {'id': Db.table('orders').insertGetId(clean)};
}

@Auth('admin.access')
@Admin(group: 'Orders', label: 'Import orders', view: 'import', order: 4)
Dict adminImportOrders(List<dynamic> rows) {
  for (final row in rows) {
    Db.table('orders').insert({'item': row['item'], 'total': toInt(row['total'])});
  }
  return {'imported': rows.length};
}

@Auth('admin.access')
@Admin(group: 'Orders', label: 'Delete all', view: 'action', ability: 'orders.purge', confirm: true, order: 5)
Dict adminPurge() => {'deleted': Db.table('orders').delete()};
```

`@Admin` can also stand on an endpoint, under its `@Route`.

### Who may call them

A function with `@Admin` belongs to the console. Without `@Auth` or `@Permission` of its own, only who [may use the console](#who-gets-in) can
call it, also from a page of your app or, for an endpoint, at its URL. While the console is off, nobody can.

With a guard of its own, as in the example, that guard decides for calls from elsewhere. `ability:` is asked for in any case.

The console asks for the same things: `ability:`, `@Auth` and `@Permission`, of the user who is in the console. Items that this user may not
use aren't listed. `@RateLimit` and `@Middleware` run too. Who signed in with the password from the environment may use everything, and so may
you on your own computer while the console is open there.

### Options

| Option | Default | Meaning |
| --- | --- | --- |
| `group` | `'General'` | Group in the console |
| `label` | the function's name, as words | Title |
| `view` | `'auto'` | How the result is meant to be shown, see below |
| `description` | the function's `///` comment | |
| `order` | `100` | Lower first |
| `ability` | none | Ability needed to call it |
| `confirm` | `false` | Ask before running |
| `submitLabel` | `'Run'` | Text of the button |
| `icon` | by the view | Icon name. The page *Docs* of the console lists them |
| `columns` | all | Columns of a table, in order |
| `sampleHeaders` | none | Columns of the CSV template of an import |
| `exportCsv` | `true` | Offer a table as CSV |
| `confirmMessage` | `''` | Text of the question that `confirm` asks |
| `doc` | `''` | A longer text, shown below the description |
| `hidden` | `false` | Leave it out of the console. It can still be called by who may use the console |

`@AdminField` describes one input, above the function it belongs to:

```dart
// ui/api/prices.lynd
@AdminField('currency', label: 'Currency', options: ['EUR', 'USD'], required: true)
@AdminField('rate', label: 'Exchange rate', placeholder: '1.08', help: 'Per euro')
@Admin(group: 'Prices', label: 'Set a rate', view: 'form', confirm: true, confirmMessage: 'Change all prices?')
Dict setRate(String currency, double rate) => {'currency': currency, 'rate': rate};
```

### Views

| `view` | Return |
| --- | --- |
| `table`, `log` | A list of maps. It can be searched, sorted and saved as CSV |
| `stats` | A map: a number for each key, and a table for each list of maps |
| `detail` | A map |
| `chart` | A list of `{'label': 'Open', 'value': 12}`, or a map of numbers |
| `form` | Any map. The parameters are the inputs |
| `import` | Any map. A parameter `List<dynamic> rows` gets the rows of a CSV file, as maps by column name, all values as text |
| `action` | Any map |
| `custom` | Anything |

Tables, logs, numbers, charts and details load by themselves when their tab opens, unless they need an input first. Everything else waits for
its button, also an item without a `view`.

### Items from Dart code

```dart
AdminRegistry.group('Orders', label: 'Orders', icon: 'box', order: 1);
AdminRegistry.register(
  'orders.search',
  (args, request) => Db.table('orders').where('item', 'LIKE', '%${args['q'] ?? ''}%').get(),
  group: 'Orders',
  label: 'Search orders',
  view: 'table',
  columns: ['id', 'item'],
  params: const [ParamDef(type: 'String', name: 'q', defaultExpr: "''")],
  fields: const {'q': {'label': 'Item', 'placeholder': 'Tea'}},
);
```

Put this in the bootstrap file. Items registered this way are reached through the console only.

## Who gets in

The first of these that is set decides:

| Setting of `app.admin(...)` | Who gets in |
| --- | --- |
| `guard: (request) => bool` | Whoever your function accepts |
| `ability: 'admin.access'` | Users signed in to your app who have that [ability](auth-and-middleware.md#abilities) |
| `authenticate: (name, password, request) async => {...}` | Whoever signs in with a name and password that your function accepts. It returns a user map, or `null`. Abilities and permissions are asked of that map; with `'isSuperAdmin': true` it has them all |
| `LYN_ADMIN_PASSWORD` in the environment | Whoever signs in with it |
| none of these | In production the app doesn't start. While developing, with `"admin": true` or `allowLoopbackDev: true`: you, without signing in. Otherwise nobody |

Other settings: `title`, `prefix: '/back-office'`, `builtInLogin: false` (403 instead of a redirect to the sign-in page), and `allowedHosts`,
or `LYN_ADMIN_HOSTS`, for the host names it answers to.

The development rules are for your own computer only: a request that came through a proxy, or for another host name than `localhost`, isn't
let in by them. Still, run every copy of the app that others can reach, a test site too, with `APP_ENV=production`.

### Signing in

With `ability:`, the console's sign-in page at `/_lyn/admin/login` takes the accounts of your app, if you set
[`credentialsResolver`](auth-and-middleware.md#signing-in). Signing in to the app works as well. While developing, with
`allowLoopbackDev: true`, the page has a button that lets you in as a local admin.

With a password from the environment, the name is `LYN_ADMIN_USER`, or `admin`. Better than the password itself is its hash in
`LYN_ADMIN_PASSWORD_HASH`, made with `Auth.hashPassword`. Someone who signed in this way may use every item. More than 10 attempts a minute
from one address, or 30 in 15 minutes at one name from anywhere, get 429.

## The API

Every call needs the header `X-Lyn-Admin: 1` and must come from the same site.

```bash
A=http://127.0.0.1:8080/_lyn/admin/api
curl -c jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"…"}' $A/login
# {"ok":true,"user":{"id":"admin","username":"admin","role":"admin","isSuperAdmin":true}}

curl -b jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' \
  -d '{"id":"rpc:adminAddOrder","args":{"item":"Mug","total":9}}' $A/invoke
# {"ok":true,"data":{"id":2}}

curl -b jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' \
  -d '{"id":"rpc:adminImportOrders","csv":"item,total\nCup,3\nPot,12"}' $A/invoke
# {"ok":true,"data":{"imported":2}}
```

| Call | Does |
| --- | --- |
| `POST login`, `POST logout` | |
| `GET schema` | Groups, and the items you may use, with their inputs |
| `POST invoke` | Runs an item: `{"id": …, "args": {…}}`, with `"csv"` for an import. Ids are `rpc:<function>`, `ep:<endpoint function>`, or the id you registered |
| `POST export` | The same, answered as a CSV file when the result is a list of maps |
| `GET rbac` | Permission Objects, roles, groups, and the accounts of the `users` table |
| `POST rbac/permissions` | `{"key": "orders.view", "label": "See orders"}`. `{"op": "delete", "key": …}` removes one that was added here |
| `POST rbac/roles` | `{"name": "Clerk", "permissions": ["orders.*"]}`. With an `"id"` it changes that role. `{"op": "delete", "id": 1}` |
| `POST rbac/groups` | `{"name": "Sales", "roleIds": [1], "memberIds": [7]}`. With an `"id"` it changes that group. `"op"` can be `assign_role` and `remove_role` (`groupId`, `roleId`), `add_member` and `remove_member` (`groupId`, `userId`), `assign_user_role` (`userId`, `roleId`), or `delete` (`id`) |
| `POST rbac/inspect` | `{"user": 7, "check": "orders.delete"}`: the groups, roles and permissions of a user, and whether one is allowed |

Errors look like `{"ok":false,"error":"Forbidden"}`, with 401 for nobody signed in, 403 for not allowed and 422 for failed validation.

Exported cells that start like a formula (`=1+1`) get a `'` in front, so a spreadsheet shows them and doesn't run them. In CSV for an import, a value in quotes may contain commas and line breaks, and `""` is a quote.

## Roles and Permission Objects

A Permission Object is a permission key the app knows, with a label and a category. They come from:

| Source | Example |
| --- | --- |
| Markup | `<button permission="orders.delete">` |
| Annotations | `@Permission('orders.view', label: 'See orders', group: 'Orders')` |
| Checks in `.lynd` files | `isAllowed('orders.edit')` |
| Dart code | `Permissions.define('orders.refund', label: 'Refund', category: 'Orders')` |
| The console | Access Control, Permission Objects |

Roles hold permissions, groups hold roles and users, and a user has the sum. Manage them under Access Control, with the calls above, or
[from code](auth-and-middleware.md#permissions). With a database they are stored in tables; without one they are gone after a restart.

### Who may change roles

Getting into the console isn't enough. Everybody else gets a 403, and doesn't see Access Control:

| | May |
| --- | --- |
| Full access: the permission `*` (or a gate with that name), who signed in with the password from the environment, a map with `'isSuperAdmin': true` from `authenticate`, and you on your own computer while the console is open there | Change everything |
| The permission `admin.rbac` | See roles, groups and users. Make, change, hand out and delete those whose permissions they hold themselves |

The first one with `*` comes from the bootstrap file: `Permissions.createRole('owner', 'Owner', permissions: ['*'])` and
`assignRoleToUser`. Or sign in with the password from the environment, which works next to `ability:`.

What the keys allow is up to your code: `isAllowed('orders.delete')`.
