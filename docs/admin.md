# Admin Console

The admin console is a place for an app's own admin functions at `/_lyn/admin`: lists, forms, CSV imports and actions, taken from functions
you mark with `@Admin`, and the management of roles and **Permission Objects**.

Turn it on with `"admin": true` in `lyn.json`, with `lynd serve --admin`, or in the bootstrap file:

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  Schema.create('orders', (t) {
    t.id();
    t.string('item');
    t.integer('total');
  });
  app.admin(title: 'Shop admin', ability: 'admin.access');
}
```

With both, the settings in the bootstrap file count. `lynd serve` has the console on your own computer also without either.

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
use aren't listed. `@RateLimit` and `@Middleware` run too. Who signed in with the password from the environment, or as an administrator of the
`users` table while developing, may use everything, and so may you on your own computer while the console is open there. An endpoint with
`@Admin` can also be called at its own URL by who is signed in to the console.

### Options

| Option | Default | Meaning |
| --- | --- | --- |
| `group` | `'General'` | Its tab in the console |
| `groupOrder` | the order of its items | The place of the tab, lower first |
| `label` | the function's name, as words | Title |
| `view` | `'auto'` | How the result is meant to be shown, see [below](#views) |
| `description` | the function's `///` comment, or `doc` | Text below the title |
| `order` | `100` | Lower first |
| `ability` | none | Ability needed to call it |
| `confirm` | `false` | Ask before running |
| `confirmMessage` | `''` | Text of that question |
| `danger` | by the name | For what deletes or can't be undone: a red button, and a question first |
| `autoLoad` | what only reads and needs no value | Run it when its tab opens |
| `submitLabel` | `'Run'` | Text of the button |
| `icon` | by the view | Icon name. The page *Docs* of the console lists them |
| `columns` | all | Columns of a table, in order |
| `sampleHeaders` | none | Columns of the CSV template of an import |
| `hidden` | `false` | Leave it out of the console. It can still be called by who may use the console |

`exportCsv` is kept for older apps: the page offers every table as CSV.

`@AdminField` describes one input, above the function it belongs to:

```dart
// ui/api/prices.lynd
@AdminField('currency', label: 'Currency', options: ['EUR', 'USD'], required: true)
@AdminField('rate', label: 'Exchange rate', placeholder: '1.08', help: 'Per euro')
@Admin(group: 'Prices', label: 'Set a rate', view: 'form', confirm: true, confirmMessage: 'Change all prices?')
Dict setRate(String currency, double rate) => {'currency': currency, 'rate': rate};
```

Its other options are `type`, `help`, `placeholder`, `defaultValue`, `min`, `max` and `step` for numbers and dates, and `rows` for the height of
a `textarea`.

### Without `@Admin`

Functions and endpoints that look like an administrator's are in the console too: a name such as `adminOrders` or `admin_orders`, a path such as
`/api/admin/orders`, or `@Auth` with an ability that has `admin` in it. **Their own guards are all that protects them**: the console lists
them, and doesn't close them to others. `app.admin(autoDiscover: false)` leaves them out, `includeAll: true` shows every endpoint and
public function.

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

Without a `view` the name decides: `listOrders` and a `GET` endpoint are tables, `orderStats` numbers, `importUsers` an import, `deleteOrder`
an action with a red button. Tables, logs, numbers, charts and details load by themselves when their tab opens, unless they need an input first.
Everything else waits for its button.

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
| `guard: (request) => bool` | Whoever your function returns `true` for |
| `ability: 'admin.access'` | Users signed in to your app who have that [ability](auth-and-middleware.md#abilities) |
| `authenticate: (name, password, request) async => {...}` | Whoever signs in with a name and password that your function accepts. It returns a user map, or `null`. Abilities and permissions are asked of that map; with `'isSuperAdmin': true` it has them all |
| `LYN_ADMIN_PASSWORD` in the environment | Whoever signs in with it |
| none of these | In production the app doesn't start. While developing, with `"admin": true` or `allowLoopbackDev: true`: you at your own computer. When the database has a `users` table you sign in with an administrator's account, otherwise without. Everybody else gets a 403 |

Other settings: `title` (`<name> Admin`, with the `name` of lyn.json), `prefix: '/back-office'`, `requireLogin: true` or `false` for the last row,
`builtInLogin: false` (a redirect to `/login` of your app instead of the console's sign-in page), and `allowedHosts`, or `LYN_ADMIN_HOSTS`, for
the host names it answers to.

The development rules are for your own computer only. A request that came through a proxy or a tunnel for somebody else isn't let in by them, nor
one for another host name than `localhost`, an IP address or an allowed one. What passes on no address can't be told from you, though: read
[Tunnels, proxies and other computers](studio.md#tunnels-proxies-and-other-computers). Run every copy of the app that others can reach, a test
site too, with `APP_ENV=production`.

### Signing in

The sign-in page is at `/_lyn/admin/login`, and `/_lyn/admin` shows it to whom isn't signed in. Which accounts it takes:

- With `ability:`, those of your app, by [`credentialsResolver`](auth-and-middleware.md#signing-in) or the `users` table. Signing in to the app
  works as well.
- With a password from the environment, the name `LYN_ADMIN_USER` or `LYN_ADMIN_EMAIL`, or else `admin`. Better than the password itself is its hash in
  `LYN_ADMIN_PASSWORD_HASH`, made with `Auth.hashPassword`. Someone who signed in this way may use every item.
- While developing without either, accounts of the `users` table (`password_hash` or `password`, made with `Auth.hashPassword`) whose `role` is
  `admin`, `super`, `superadmin`, `super_admin` or `owner`.

The last case has a **quick sign-in** too: the page lists the administrators' accounts, and one click signs you in without the password. It works
at your own computer, at `localhost`, and only while no password, guard, ability or authenticator is set. The same goes for a session made that
way: it opens the console nowhere else, and ends when one of these is set.

A session also ends when the account's password or role changes, or it is deleted, and when `LYN_ADMIN_PASSWORD` or the name in the environment
changes. With `authenticate:` it lasts as long as the app's [session](auth-and-middleware.md#sessions).

More than 10 attempts a minute from one address, or 20 in 5 minutes at one account from addresses that never signed in to it, get 429.

## The API

Every call needs the header `X-Lyn-Admin: 1` and must come from the same site. It is the same in every Lyn port.

```bash
A=http://127.0.0.1:8080/_lyn/admin/api
curl -c jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"…"}' $A/login
# {"ok":true,"user":{"id":"env-admin","name":"admin","email":"admin","role":"admin"}}

curl -b jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' \
  -d '{"id":"admin_rpc:adminAddOrder","args":{"item":"Mug","total":9}}' $A/invoke
# {"ok":true,"status":200,"result":{"id":2},"durationMs":0.84}

curl -b jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' \
  -d '{"id":"admin_rpc:adminImportOrders","csv":"item,total\nCup,3\nPot,12"}' $A/invoke
# {"ok":true,"status":200,"result":{"imported":2},"durationMs":0.31}
```

| Call | Does |
| --- | --- |
| `POST login`, `POST logout` | `email` or `username`, and `password` |
| `POST dev-login` | `{"id": 1}`: the quick sign-in |
| `GET schema` | Groups, and the items you may use, with their inputs |
| `POST invoke` | Runs an item: `{"id": …, "args": {…}}`, with `"csv"` for an import. Ids are `admin_rpc:<function>`, `rpc:<function>` for one [without `@Admin`](#without-admin), `endpoint:GET:/api/orders`, and `registered:<id>`. The answer's `status` is that of the item, too |
| `POST export` | The same, answered as a CSV file when the result is a list of maps |
| `GET docs` | The texts of the page *Docs* |
| `GET rbac` | Permission Objects, roles, groups, and the first 200 accounts of the `users` table |
| `GET rbac/inspect?userId=7&check=orders.delete` | The groups, roles and permissions of a user, and whether one is allowed |
| `POST rbac/permissions` | `{"key": "orders.view", "label": "See orders"}`. `DELETE` with `{"key": …}` removes one that was added here |
| `POST rbac/roles` | `{"name": "Clerk", "permissions": ["orders.*"]}`. With an `"id"` it changes that role. `DELETE` with `{"id": 1}` |
| `POST rbac/groups` | `{"name": "Sales", "roleIds": [1], "memberIds": [7]}`. With an `"id"` it changes that group. `DELETE` with `{"id": 1}` |

Errors look like `{"ok":false,"error":"Forbidden"}`, with 401 for nobody signed in, 403 for not allowed and 422 for a wrong value; failed
validation adds `errors`, by field.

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

A change is stored whole or not at all, and an id that no role or group has is refused (422). While the database can't be reached the console lets nobody
in, also at your own computer, since only the database tells whether there are accounts: its page answers 403, the API 503, and the terminal or the log has the
reason. What doesn't ask the database goes on: the password from the environment, and a `guard` or an `authenticate` of yours that needs no table. A `guard` that
throws lets nobody in, with the same answers. `ability:` needs the database when the ability is a Permission Object, and not when it is a gate in your code.
Until the database is back, the console shows no roles, and leaves out items whose ability it can't look up.

Roles hold permissions, groups hold roles and users, and a user has the sum. Manage them under Access Control, with the calls above, or
[from code](auth-and-middleware.md#permissions). With a database they are stored in tables; without one they are gone after a restart.

### Who may change roles

Getting into the console isn't enough. Everybody else gets a 403, and doesn't see Access Control:

| | May |
| --- | --- |
| Full access: the permission `*` or `admin` (or a gate with that name), an account whose `role` is an administrator's, who signed in with the password from the environment, a map with `'isSuperAdmin': true` from `authenticate`, and you on your own computer while the console is open there | Change everything |
| The permission `admin.rbac` | See roles, groups and users. Make, change, hand out and delete those whose permissions they hold themselves |

The first one with `*` comes from the bootstrap file: `Permissions.createRole('owner', 'Owner', permissions: ['*'])` and
`assignRoleToUser`. Or sign in with the password from the environment, which works next to `ability:`.

What the keys allow is up to your code: `isAllowed('orders.delete')`.
