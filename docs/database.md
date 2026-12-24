# Database

Lyn Dart talks to SQLite directly through `dart:ffi`. There is a query builder, a schema builder, migrations and a small model class.
All calls are synchronous: no `await`.

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';
import 'notes.dart';

void bootstrap(LynApp app) {
  Migrator(migrations).run();
}
```

```dart
// app/notes.dart
import 'package:lyn_dart/lyn_dart.dart';

final migrations = [
  Migration(
    name: '2026_01_01_create_notes',
    up: () => Schema.create('notes', (t) {
      t.id();
      t.string('title', 120);
      t.boolean('done').defaultValue(false);
      t.timestamps();
    }),
    down: () => Schema.dropIfExists('notes'),
  ),
];
```

```dart
// ui/pages/index.lynd
List<Dict> openNotes() => Db.table('notes').where('done', '=', 0).orderBy('id', 'DESC').get();

int addNote(String title) {
  final clean = validate({'title': title}, {'title': 'required|max:120'});
  return Db.table('notes').insertGetId(clean);
}

LynNode Index() {
  var draft = state('');
  List<dynamic> notes = state(openNotes());
  return (
    <main>
      <input value={draft} onInput={(e) { draft = e.target.value; }} />
      <button onClick={() { addNote(draft); notes = openNotes(); draft = ''; }}>Add</button>
      <ul>{notes.map((n) => <li key={n['id']}>{n['title']}</li>).toList()}</ul>
    </main>
  );
}
```

To update other visitors' pages as well, see [Live Updates](live.md).

## Connecting

The database is the SQLite file that [`lyn.json`](project-structure.md#lynjson) names: `"database": "database/app.sqlite"`. The first query opens it, or
creates it.

To choose it in code, call `Db.connect('sqlite:/path/to/file.sqlite')` in the bootstrap file; it then counts instead. `sqlite::memory:` is a database in memory, for
tests. Use an absolute path (`app.config.root`), because the working directory may be another one. The connection has foreign keys on, waits up to
5 seconds for a lock, and uses a write-ahead log (WAL) for files.

You may replace the file while the app runs, with a backup for example: the next query opens the new one, and a transaction that was open fails. Move its
`-wal` and `-shm` files away with the old one. While there is no file, queries fail; the app doesn't make an empty one in its place, `lynd migrate` does.

A second database gets a name: `Db.connect('sqlite:$path', name: 'logs', isDefault: false)`, then `Db.table('events', 'logs')`.
`Db.register('reports', () => DbConnection(driver), dialect: 'pgsql')` opens it only when something uses it first. The `dialect` lets
[Studio](studio.md#several-connections) name it before that.

Without either: `No database connection "default" configured. Call Db.connect(...) first.`

**SQLite is the only built-in driver.** The builder can write SQL for MySQL, PostgreSQL and SQL Server, but you must bring the
driver: a class that implements `DbDriver` (`dialect`, `select`, `execute`, `lastInsertId`, `close`, all synchronous), given to
`Db.connectDriver(driver)`.

## Queries

```dart
final rows = Db.table('notes').where('done', '=', 0).orderBy('title').limit(10).get();
final one = Db.table('notes').where('id', '=', 5).first();           // a map, or null
final title = Db.table('notes').where('id', '=', 5).value('title');
final total = Db.table('notes').count();
final any = Db.table('notes').where('title', 'LIKE', '%tea%').exists();
print([rows, one, title, total, any]);
```

| Method | Meaning |
| --- | --- |
| `select(['id', 'title'])` | Columns. Without it, all |
| `where(column, operator, value)`, `orWhere(…)` | Operators: `=`, `!=`, `<>`, `<`, `<=`, `>`, `>=`, `LIKE`, `NOT LIKE`, `ILIKE` (PostgreSQL). `null` as the value becomes `IS NULL` or `IS NOT NULL` |
| `whereIn(column, list)`, `whereNotIn(column, list)` | An empty list matches nothing, or everything with `whereNotIn` |
| `whereNull(column)`, `whereNotNull(column)` | |
| `whereGroup((q) => …)`, `orWhereGroup((q) => …)` | Conditions in [parentheses](#conditions) |
| `distinct()` | Leaves out equal rows |
| `join(table, a, b)`, `leftJoin(table, a, b)` | `join('users', 'users.id', 'notes.user_id')` |
| `orderBy(column, 'DESC')`, `groupBy(column)`, `limit(n)`, `offset(n)` | |
| `get()`, `first()`, `value(column)`, `pluck(column)` | Read: rows, a row, a value, a list with one value of each row |
| `count()`, `sum(c)`, `avg(c)`, `min(c)`, `max(c)`, `exists()` | `sum` to `max` return a `double` |
| `paginate(page: 2, perPage: 15)` | `{data, total, per_page, current_page, last_page}` |
| `insert(map)`, `insertGetId(map)` | Returns the number of rows, or the new id |
| `update(map)`, `delete()` | Returns the number of rows. **Without a `where` they change every row.** After `limit`, `offset`, `join` or `groupBy` they throw and change nothing: read the ids first, then `whereIn('id', ids)` |
| `increment(column, 1)`, `decrement(column, 1)` | Count in the database, so two requests at once both count. A map as third argument sets other columns |
| `upsert(map, ['email'])` | Insert, or update the row with the same `email` |

`where('email', value)` is short for `where('email', '=', value)`: with two arguments the second is always the value. With `null`, `=` finds rows
without a value and `!=` those with one; the other operators find nothing.

### Conditions

```dart
final mine = Db.table('orders')
    .where('status', 'open')
    .whereGroup((q) => q.where('user_id', 7).orWhere('user_id', null))
    .whereNotIn('code', ['A1', 'A2'])
    .get();
// … WHERE status = ? AND (user_id = ? OR user_id IS NULL) AND code NOT IN (?, ?)

final codes = Db.table('orders').orderBy('code').pluck('code');          // ['A3', 'A4']
final buyers = Db.table('orders').distinct().pluck('user_id');
Db.table('products').where('id', 5).decrement('stock', 2, {'sold_at': '2026-12-19'});
print([mine, codes, buyers]);
```

For anything the builder can't say, write SQL with `?` for values:

```dart
final busy = Db.select(
  'SELECT user_id, COUNT(*) AS n FROM notes WHERE done = ? GROUP BY user_id HAVING n > ?',
  [false, 10],
);
final changed = Db.execute('UPDATE notes SET done = 1 WHERE created_at < ?', ['2026-01-01']);
print([busy, changed]);
```

Values are always bound, never pasted into the SQL. Table and column names may only have letters, digits and `_`:
`Invalid SQL identifier "id; drop"`. Numbers, text, booleans (stored as 0 and 1), bytes and `null` can be bound; a `DateTime` is
stored as its `toString()`, so pass `toIso8601String()` yourself. Lists and maps are refused: encode them as JSON.

SQLite errors are `StateError`s with the cause:
`SQLite execute error (19): UNIQUE constraint failed: users.email [SQL: INSERT INTO …]`.

## Transactions

```dart
Db.transaction(() {
  Db.table('accounts').where('id', '=', 1).update({'balance': 50});
  Db.table('accounts').where('id', '=', 2).update({'balance': 150});
});
```

An exception rolls everything back and is thrown on. A transaction inside another one is a savepoint, also in the words of SQL Server. `immediate: true` takes the
write lock at the start, which avoids a failed upgrade when you read first and write later. Events for [live pages](live.md) are sent after the
commit.

`Db.afterCommit` waits for the commit too, and does nothing after a rollback:

```dart
Db.transaction(() {
  final id = Db.table('orders').insertGetId({'code': 'A1', 'user_id': 1});
  Db.afterCommit(() => LynQueue.dispatch('receipt', {'order': id}));
});
```

When something inside has to be awaited, use `transactionAsync`:

```dart
final id = await Db.transactionAsync(() async {
  final order = Db.table('orders').insertGetId({'code': 'A1', 'user_id': 1});
  final res = await Outbound.send('POST', 'https://pay.example.com/charge', body: '{"order":$order}');
  if (!res.ok) throw RpcError('The payment failed', 402);
  return order;
});
print(id);
```

It has a connection of its own: what other requests do meanwhile isn't part of it, and their pages see the database as it was before. SQLite has
one writer at a time, so such transactions take turns, and other requests except `GET` wait for them, up to 5 seconds. Code that writes without
waiting, such as a `GET` endpoint, gets 503 `The database is busy with another transaction. Try again.`; `await Db.whenIdle()` before writing
avoids that. Keep the transaction short, and await everything in it. With a database in memory, all other requests wait.

`Db.transaction` refuses an `async` callback before anything is written. Don't write `BEGIN` and `COMMIT` yourself with an `await` in between: all
requests share one connection, so theirs would join in.

## Tables

```dart
Schema.create('orders', (t) {
  t.id();
  t.string('code', 20).unique();
  t.integer('user_id').index();
  t.text('note').nullable();
  t.float('total').defaultValue(0);
  t.json('lines').nullable();
  t.timestamps();
  t.indexColumns(['user_id', 'code']);
});
```

| Column | Type in SQLite |
| --- | --- |
| `id()` | `INTEGER PRIMARY KEY AUTOINCREMENT` |
| `string(name, 255)`, `text(name)`, `json(name)` | `VARCHAR`, `TEXT`, `TEXT` |
| `integer(name)`, `bigInteger(name)`, `float(name)`, `boolean(name)` | `INTEGER`, `BIGINT`, `REAL`, `INTEGER` |
| `timestamp(name)` | `TEXT` |
| `timestamps()`, `softDeletes()` | Nullable `created_at` and `updated_at`; `deleted_at` |

Columns don't allow `null` unless you add `.nullable()`. `Schema.create` does nothing when the table exists. `Schema.table` changes one:

```dart
Schema.table('orders', (t) {
  t.string('coupon', 20).nullable();          // a new column needs nullable() or defaultValue(…)
  t.integer('items').defaultValue(1).index();
  t.renameColumn('note', 'remark');
  t.dropColumn('lines');
});
```

All of it happens, or on an error nothing. `Schema.hasTable`, `Schema.tables`, `Schema.columns` and
`Schema.dropIfExists` do what they say. There are no foreign key helpers.

## Migrations

A migration has a name, an `up` and a `down`. Make one, and change what it does:

```bash
lynd make:migration create_orders
# Created migration -> /app/database/migrations/1797533855974_create_orders.dart
lynd migrate
# Migrated 1797533855974_create_orders
```

```dart
// database/migrations/1797533855974_create_orders.dart
import 'package:lyn_dart/lyn_dart.dart';

final migration = Migration(
  name: '1797533855974_create_orders',
  up: () {
    Schema.create('customer_orders', (t) {
      t.id();
      t.string('code', 20).unique();
      t.timestamps();
    });
  },
  down: () {
    Schema.dropIfExists('customer_orders');
  },
);
```

| Command | Does |
| --- | --- |
| `lynd migrate` | Applies the ones that haven't run, in the order of their file names, each in a transaction |
| `lynd migrate:status` | Lists them as `applied` or `pending` |
| `lynd migrate:rollback` | Undoes the last batch |

The commands start your app, so the bootstrap file must be able to run before the tables exist. Applied names are kept in the table
`_lyn_migrations`. Every file in `database/migrations/` with a `final migration = …` counts.

In code, the same list is `app.migrations`: `Migrator(app.migrations).run()` in the bootstrap file applies them at every start. You can also keep
them in a list of your own, as at the top of this page; `app.migrations.addAll(migrations)` makes it known to the commands.

Add new migrations to the end, and don't change one that has run somewhere.

## Models

A model is a class for the rows of a table:

```dart
// app/models.dart
import 'package:lyn_dart/lyn_dart.dart';

class Author extends Model {
  @override
  String get table => 'authors';
  @override
  List<String> get fillable => const ['name'];
  @override
  Map<String, RelationDef> get relations => {
        'posts': RelationDef(kind: RelationKind.hasMany, factory: Post.new, foreignKey: 'author_id', localKey: 'id'),
      };
}

class Post extends Model {
  @override
  String get table => 'posts';
  @override
  List<String> get fillable => const ['author_id', 'title', 'meta', 'published'];
  @override
  List<String> get hidden => const ['draft_key'];
  @override
  Map<String, String> get casts => const {'published': 'bool', 'meta': 'json'};
  @override
  bool get timestamps => true;
  @override
  bool get softDeletes => true;
  @override
  Map<String, RelationDef> get relations => {
        'author': RelationDef(kind: RelationKind.belongsTo, factory: Author.new, foreignKey: 'id', localKey: 'author_id'),
      };
}
```

```dart
final post = Model.create(Post.new, {'title': 'Tea', 'author_id': 1, 'meta': {'tags': ['green']}});
post['title'] = 'Green tea';
post.save();

final same = Model.findOrFail(Post.new, post.id);          // or Model.find(…), which gives null
final recent = Model.query(Post.new).where('published', '=', true).orderBy('id', 'DESC').limit(5).get();
final authors = Model.query(Author.new).withRelations(['posts']).get();
print([same['meta']['tags'], recent.length, authors.first.toMap()]);

post.delete();       // sets deleted_at, because of softDeletes
post.restore();
post.forceDelete();
```

| Getter | Meaning |
| --- | --- |
| `fillable` | Columns that `Model.create` and `fill` may set. Empty by default, so nothing is set. Others are skipped without an error |
| `guarded` | The other way round: with `fillable` empty, every column but these. `['*']` by default |
| `hidden` | Left out of `toMap()`. Put passwords and tokens here |
| `casts` | `int`, `double`, `bool`, `json` |
| `timestamps` | Keep `created_at` and `updated_at` |
| `softDeletes` | `delete()` sets `deleted_at`, and queries leave such rows out; `withTrashed()` brings them back |
| `primaryKey` | `'id'` by default |
| `relations` | What `withRelations([...])` can load, each with one extra query |

Columns are read with `post['title']`; there are no typed properties. Return `post.toMap()` from a server function, not the model.

Setting a column with `post['admin'] = true` is your own code and isn't limited by `fillable`.

`foreignKey` is the column in the other table and `localKey` the one in this table, for `hasOne`, `hasMany` and `belongsTo`. For
`belongsToMany` add `pivotTable` and `relatedPivotKey`; `foreignKey` is then the column of this model in the pivot table. Related rows
that are soft deleted stay away.

A dot loads relations of the related rows, with one query for each name:

```dart
final writers = Model.query(Author.new).withRelations(['posts.author']).get();
final post = (writers.first['posts'] as List<Model>).first;
print((post['author'] as Model)['name']);
```

A name that isn't in `relations` is an error.

`lynd make:model Post` writes `app/models/post.dart` to start from.

## In the profiler

[Studio](studio.md) records the SQL of each request.
