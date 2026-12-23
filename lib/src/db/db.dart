/// Hardened Database abstraction (H-22, finding #11, #23):
/// - Real zero-dependency SQLite3 via dart:ffi + pluggable DbDriver interface (sqlite/mysql/pgsql/sqlsrv dialects)
/// - Strict SQL identifier validation `^[A-Za-z_][A-Za-z0-9_]*$` & per-dialect quoting
/// - Nested transactions with SAVEPOINT & `immediate: true` write locking; asynchronous ones on a connection of their own
/// - Query listener hooks for Profiler and Live auto-tracking (`trackReads` / `notifyWrite`)
library;

import 'dart:async';
import 'dart:io' show File;
import '../core/error_log.dart';
import '../core/errors.dart';
import 'query.dart';
import 'sqlite_ffi.dart';

typedef QueryLogHook = void Function(String sql, List<dynamic> bindings, double durationMs);

/// A statement that ran: on which connection, when (Unix seconds), for how long, and how many rows it gave or changed.
class QueryEvent {
  final String connection;
  final String sql;
  final List<dynamic> bindings;
  final double durationMs;
  final int rows;
  final double time;
  const QueryEvent(this.connection, this.sql, this.bindings, this.durationMs, this.rows, this.time);
}

typedef TableReadHook = void Function(String table, [dynamic rowId]);
typedef TableWriteHook = void Function(String table, [dynamic rowId]);

abstract class DbDriver {
  String get dialect; // 'sqlite' | 'mysql' | 'pgsql' | 'sqlsrv'
  List<Map<String, dynamic>> select(String sql, [List<dynamic> params = const []]);
  int execute(String sql, [List<dynamic> params = const []]);
  int get lastInsertId;
  void close();
}

class SqliteDbDriver implements ForkableDbDriver {
  SqliteFfiDatabase _db;
  final String path;

  SqliteDbDriver(this.path) : _db = SqliteFfiDatabase.open(path);

  @override
  String get dialect => 'sqlite';

  /// The connection, for a statement that begins: a new one when the file was replaced, or couldn't be read before. A file
  /// that was deleted isn't made again, for an empty database in its place would look like an app without accounts.
  SqliteFfiDatabase get _current {
    if (path == ':memory:' || _db.isClosed || _db.isInTransaction || !_db.isBroken && !_db.isMoved) return _db;
    if (!File(path).existsSync()) throw StateError('The database file $path is gone. Put it back, or make a new one with `lynd migrate`');
    final next = SqliteFfiDatabase.open(path);
    _db.close();
    return _db = next;
  }

  /// Another one after each time that the file was opened again.
  Object get opening => _current;

  static final _commit = RegExp(r'^\s*(?:COMMIT|END)\b', caseSensitive: false);

  @override
  List<Map<String, dynamic>> select(String sql, [List<dynamic> params = const []]) =>
      _current.select(sql, params);

  /// See [DbConnection.readOnly].
  ({List<Map<String, dynamic>> rows, int count}) readOnly(String sql, {required int keep, required Duration limit}) =>
      _current.readOnly(sql, keep: keep, limit: limit);

  /// See [DbConnection.executeTyped].
  (int affected, bool leftOpen) executeTyped(String sql, {required Duration limit}) => _current.executeTyped(sql, limit: limit);

  @override
  int execute(String sql, [List<dynamic> params = const []]) {
    final db = _current;
    if (_commit.hasMatch(sql) && db.isInTransaction && db.isMoved) {
      throw StateError('The database file $path was replaced or deleted during a transaction. Nothing of the transaction is stored');
    }
    return db.execute(sql, params);
  }

  @override
  int get lastInsertId => _db.lastInsertRowId;

  @override
  void close() => _db.close();

  @override
  DbDriver? fork() => path == ':memory:' || path.startsWith('file:') ? null : SqliteDbDriver(path);
}

/// A driver that can open another connection to the same database, for a transaction that awaits.
abstract interface class ForkableDbDriver implements DbDriver {
  /// Null when there can't be one, as for a database in memory.
  DbDriver? fork();
}

/// Thrown (HTTP 503) where code would write while an asynchronous transaction of someone else is open.
class DatabaseBusyException extends HttpException {
  const DatabaseBusyException([super.status = 503, super.message = 'The database is busy with another transaction. Try again.']);
}

/// An open transaction. Code that runs inside it finds it through its zone.
class _TransactionScope {
  final DbConnection target;
  bool open = true;

  /// What to do once it is committed: announce writes to live() pages, and what [Db.afterCommit] was given.
  final List<FutureOr<void> Function()> after = [];

  _TransactionScope(this.target);
}

class DbConnection {
  final DbDriver driver;
  final String name;
  int _txDepth = 0;

  /// The asynchronous transaction that is open, the connection such transactions use, and the end of their queue.
  _TransactionScope? _awaiting;
  DbConnection? _fork;
  Future<void> _turn = Future.value();

  DbConnection(this.driver, {this.name = 'default'});

  String get dialect => driver.dialect;

  /// What code found out about the tables, or made, holds while this is the same object: not when the database file was replaced.
  Object get opening => switch (driver) { final SqliteDbDriver d => d.opening, _ => driver };

  /// Whether this code is in a transaction, whose end may take back what it made.
  bool get isInTransaction => _scope != null;

  /// (BEGIN alone starts a block of statements in SQL Server.)
  String get _begin => dialect == 'sqlsrv' ? 'BEGIN TRANSACTION' : 'BEGIN';

  /// Strict SQL identifier validation & per-dialect quoting (H-22).
  String quoteIdentifier(String raw) {
    final trimmed = raw.trim();
    if (trimmed.contains('.')) {
      return trimmed.split('.').map(quoteIdentifier).join('.');
    }
    if (!Db.validIdentifier(trimmed)) {
      throw ArgumentError('Invalid SQL identifier "$raw" (H-22)');
    }
    switch (dialect) {
      case 'mysql':
        return '`$trimmed`';
      case 'sqlsrv':
        return '[$trimmed]';
      default:
        return '"$trimmed"';
    }
  }

  /// The transaction this code runs in, if any.
  _TransactionScope? get _scope {
    final scope = Zone.current[this] as _TransactionScope?;
    if (scope != null && !scope.open) {
      throw StateError('This transaction has ended. Await everything that uses the database inside Db.transaction.');
    }
    return scope;
  }

  static final RegExp _readsOnly = RegExp(r'^\s*(SELECT|EXPLAIN|PRAGMA|VALUES|WITH)\b', caseSensitive: false);

  /// Where this code's statements go: the connection of its own transaction, or this one when no other is in the way.
  DbConnection _target({required bool reads}) {
    final scope = _scope;
    if (scope != null) return scope.target;
    final other = _awaiting;
    if (other != null && (!reads || identical(other.target, this))) throw const DatabaseBusyException();
    return this;
  }

  List<Map<String, dynamic>> select(String sql, [List<dynamic> params = const []]) {
    _validateParams(params);
    final target = _target(reads: _readsOnly.hasMatch(sql));
    final sw = Stopwatch()..start();
    final rows = target.driver.select(sql, params);
    sw.stop();
    Db._notifyQuery(name, sql, params, sw.elapsedMicroseconds / 1000.0, rows.length);
    return rows;
  }

  /// The first [keep] rows of a statement and how many it gave, on a connection that is read-only meanwhile and as it was
  /// afterwards, also when the statement fails. SQLite stops it after [limit].
  ({List<Map<String, dynamic>> rows, int count}) readOnly(String sql, {int keep = 200, Duration limit = const Duration(seconds: 10)}) {
    final target = _target(reads: false);
    final d = target.driver;
    if (d is SqliteDbDriver) return d.readOnly(sql, keep: keep, limit: limit);
    if (target._txDepth > 0) return _first(d.select(sql), keep);
    // (SQL Server has no read-only transaction: what the statement did is undone)
    if (dialect == 'mysql') d.execute('SET TRANSACTION READ ONLY'); // the next one
    d.execute(_begin);
    try {
      if (dialect == 'pgsql') d.execute('SET TRANSACTION READ ONLY');
      return _first(d.select(sql), keep);
    } finally {
      d.execute('ROLLBACK');
    }
  }

  static ({List<Map<String, dynamic>> rows, int count}) _first(List<Map<String, dynamic>> rows, int keep) =>
      (rows: rows.take(keep).toList(), count: rows.length);

  int execute(String sql, [List<dynamic> params = const []]) {
    _validateParams(params);
    return _target(reads: false)._run(sql, params);
  }

  /// Runs a statement that somebody typed, and says how many rows it changed. A transaction that it leaves open is rolled
  /// back, for the app's next writes would be part of it and lost; true says so (SQLite only). SQLite stops it after [limit].
  (int affected, bool leftOpen) executeTyped(String sql, {Duration limit = const Duration(seconds: 30)}) {
    final target = _target(reads: false);
    final d = target.driver;
    if (d is SqliteDbDriver) {
      final sw = Stopwatch()..start();
      final done = d.executeTyped(sql, limit: limit);
      Db._notifyQuery(name, sql, const [], sw.elapsedMicroseconds / 1000.0, done.$1);
      return done;
    }
    if (target._txDepth > 0) return (target._run(sql), false);
    try {
      return (target._run(sql), false);
    } finally {
      try {
        d.execute(dialect == 'sqlsrv' ? 'IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION' : 'ROLLBACK');
      } catch (_) {
        // none was open
      }
    }
  }

  int _run(String sql, [List<dynamic> params = const []]) {
    final sw = Stopwatch()..start();
    final affected = driver.execute(sql, params);
    sw.stop();
    Db._notifyQuery(name, sql, params, sw.elapsedMicroseconds / 1000.0, affected);
    return affected;
  }

  int get lastInsertId => (_scope?.target ?? this).driver.lastInsertId;

  /// Announces a write, after the commit when it is part of a transaction, and not at all when that is rolled back.
  void notifyWrite(String table, [dynamic rowId]) {
    final scope = _scope;
    scope == null ? Db.notifyWrite(table, rowId) : scope.after.add(() => Db.notifyWrite(table, rowId));
  }

  /// Runs [fn] after the commit when this code is in a transaction, and not at all when that is rolled back. Otherwise now.
  void afterCommit(FutureOr<void> Function() fn) {
    final scope = _scope;
    scope == null ? _runAfter(fn) : scope.after.add(fn);
  }

  /// The data is committed, so an error here can't undo it: it goes to the log, and the rest still runs.
  static void _runAfter(FutureOr<void> Function() fn) {
    void report(Object e, StackTrace st) => ErrorLog.report('After a commit', e, st);
    try {
      final result = fn();
      if (result is Future) unawaited(result.then<void>((_) {}, onError: report));
    } catch (e, st) {
      report(e, st);
    }
  }

  /// Runs [fn] in a transaction: committed when it returns, rolled back when it throws. Inside another one it is a savepoint.
  /// [fn] can't await anything: see [transactionAsync].
  T transaction<T>(T Function() fn, {bool immediate = false}) {
    final scope = _scope;
    // (a list of Never is a list of everything: a callback that only throws)
    if (<T>[] is List<Future<Object?>> && <T>[] is! List<int>) throw ArgumentError(_asyncCallback);
    if (scope != null) return scope.target._nested(fn, scope);
    final target = _target(reads: false);
    final own = _TransactionScope(target);
    target._run(immediate && dialect == 'sqlite' ? 'BEGIN IMMEDIATE' : _begin);
    _txDepth++;
    final T result;
    try {
      result = runZoned(fn, zoneValues: {this: own});
      _refuseFuture(result);
      _run('COMMIT');
    } catch (_) {
      _end(own);
      _quietly('ROLLBACK');
      rethrow;
    }
    _end(own);
    own.after.forEach(_runAfter);
    return result;
  }

  static const String _asyncCallback =
      'Db.transaction takes a callback that is not asynchronous; nothing was written. Write `await Db.transactionAsync(() async { ... })`.';

  void _end(_TransactionScope scope) {
    scope.open = false;
    _txDepth = 0;
  }

  static void _refuseFuture(Object? result) {
    if (result is! Future) return;
    result.ignore();
    throw ArgumentError(_asyncCallback);
  }

  void _quietly(String sql) {
    try {
      _run(sql);
    } catch (_) {}
  }

  // Transactions inside a transaction. SQL Server has other words, and nothing to say when one of them went well
  void _save(int level) => _run(dialect == 'sqlsrv' ? 'SAVE TRANSACTION lyn_sp_$level' : 'SAVEPOINT lyn_sp_$level');
  void _undo(int level) => _quietly(dialect == 'sqlsrv' ? 'ROLLBACK TRANSACTION lyn_sp_$level' : 'ROLLBACK TO SAVEPOINT lyn_sp_$level');
  void _keep(int level) {
    if (dialect != 'sqlsrv') _run('RELEASE SAVEPOINT lyn_sp_$level');
  }

  T _nested<T>(T Function() fn, _TransactionScope scope) {
    final level = _txDepth;
    final announced = scope.after.length;
    _save(level);
    _txDepth++;
    try {
      final result = fn();
      _refuseFuture(result);
      _keep(level);
      return result;
    } catch (_) {
      _undo(level);
      scope.after.removeRange(announced, scope.after.length);
      rethrow;
    } finally {
      _txDepth = level;
    }
  }

  Future<T> _nestedAwaited<T>(Future<T> Function() fn, _TransactionScope scope) async {
    final level = _txDepth;
    final announced = scope.after.length;
    _save(level);
    _txDepth++;
    try {
      final result = await fn();
      if (_txDepth != level + 1) throw StateError('Transactions inside one another overlap. Await one before starting the next.');
      _keep(level);
      return result;
    } catch (_) {
      _undo(level);
      scope.after.removeRange(announced, scope.after.length);
      rethrow;
    } finally {
      _txDepth = level;
    }
  }

  /// [transaction] for a callback that awaits. It has a connection of its own, so nothing that other requests do meanwhile
  /// becomes part of it. Such transactions take turns, and requests that may write wait for them (see [Db.whenIdle]).
  Future<T> transactionAsync<T>(Future<T> Function() fn) async {
    final outer = _scope;
    if (outer != null) return outer.target._nestedAwaited(fn, outer);
    final before = _turn;
    final done = Completer<void>();
    _turn = done.future;
    try {
      await before.timeout(const Duration(seconds: 30));
    } on TimeoutException {
      unawaited(before.whenComplete(done.complete));
      throw const DatabaseBusyException();
    }
    try {
      final d = driver;
      if (_fork == null && d is ForkableDbDriver) {
        final forked = d.fork();
        if (forked != null) _fork = DbConnection(forked, name: name);
      }
      final target = _fork ?? this;
      final scope = _TransactionScope(target);
      target._run(dialect == 'sqlite' ? 'BEGIN IMMEDIATE' : _begin);
      target._txDepth++;
      _awaiting = scope;
      final T result;
      try {
        result = await runZoned(fn, zoneValues: {this: scope});
        target._run('COMMIT');
      } catch (_) {
        target._end(scope);
        target._quietly('ROLLBACK');
        rethrow;
      } finally {
        target._end(scope);
        _awaiting = null;
      }
      scope.after.forEach(_runAfter);
      return result;
    } finally {
      done.complete();
    }
  }

  /// Completes when no asynchronous transaction is in the way of writing (or, for [reads], of reading), or after [limit].
  Future<void> whenIdle({bool reads = false, Duration limit = const Duration(seconds: 5)}) async {
    final other = _awaiting;
    if (other == null || Zone.current[this] != null || (reads && !identical(other.target, this))) return;
    await _turn.timeout(limit, onTimeout: () {});
  }

  Query table(String tableName) => Query(this, tableName);

  void close() {
    _fork?.close();
    driver.close();
  }

  static void _validateParams(List<dynamic> params) {
    for (var i = 0; i < params.length; i++) {
      final p = params[i];
      if (p is List || p is Map) {
        throw ArgumentError('Raw List/Map cannot be bound directly as SQL parameter #$i (H-22)');
      }
    }
  }
}

class Db {
  static final RegExp _identRe = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
  static final Map<String, DbConnection> _connections = {};
  static final Map<String, DbConnection Function()> _factories = {};
  static final Map<String, String> _dialects = {};
  static String _defaultName = 'default';

  /// The file of [useDefault], until a connection by that name is made.
  static String? _defaultFile;

  static final List<QueryLogHook> _queryHooks = [];
  static final List<void Function(QueryEvent)> _eventHooks = [];
  static final List<TableReadHook> _readHooks = [];
  static final List<TableWriteHook> _writeHooks = [];

  static bool validIdentifier(String s) => _identRe.hasMatch(s);

  /// A connection that [factory] opens when something uses it first. [dialect] (`sqlite`, `mysql`, `pgsql`, `sqlsrv`) is for
  /// Lyn Studio, which names it without opening the connection.
  static void register(
    String name,
    DbConnection Function() factory, {
    bool isDefault = false,
    String? dialect,
  }) {
    _factories[name] = factory;
    dialect == null ? _dialects.remove(name) : _dialects[name] = dialect;
    if (isDefault || _connections.isEmpty && _factories.length == 1) {
      _defaultName = name;
    }
  }

  static DbConnection connect(
    String dsn, {
    String name = 'default',
    bool isDefault = true,
  }) {
    final existing = _connections.remove(name);
    existing?.close();

    var path = dsn.trim();
    if (path.startsWith('sqlite:')) {
      path = path.substring('sqlite:'.length);
    }
    if (path.isEmpty) path = ':memory:';
    final conn = DbConnection(SqliteDbDriver(path), name: name);
    _connections[name] = conn;
    if (isDefault) _defaultName = name;
    return conn;
  }

  static DbConnection connectDriver(
    DbDriver driver, {
    String name = 'default',
    bool isDefault = true,
  }) {
    final existing = _connections.remove(name);
    existing?.close();
    final conn = DbConnection(driver, name: name);
    _connections[name] = conn;
    if (isDefault) _defaultName = name;
    return conn;
  }

  /// The SQLite database for code that connects none (`database` in lyn.json; null: none). Its file, and the folder it is
  /// in, are made when something uses it first.
  static void useDefault(String? file) => _defaultFile = file;

  static bool get hasConnection =>
      _connections.containsKey(_defaultName) || _factories.containsKey(_defaultName) || (_defaultFile != null && _defaultName == 'default');

  /// The name of the connection that code uses which names none.
  static String get defaultName => _defaultName;

  /// The names of all connections, the default one first and then as they were registered, each with its dialect. None is
  /// opened for that: the dialect is null where the app didn't tell it.
  static Map<String, String?> get connections => {
        for (final name in {if (hasConnection) _defaultName, ..._factories.keys, ..._connections.keys, if (_defaultFile != null) 'default'})
          name: _connections[name]?.dialect ?? (_factories.containsKey(name) ? _dialects[name] : 'sqlite'),
      };

  static DbConnection connection([String? name]) {
    final key = name ?? _defaultName;
    final existing = _connections[key];
    if (existing != null) return existing;
    final factory = _factories[key];
    if (factory != null) {
      final created = factory();
      _connections[key] = created;
      return created;
    }
    final file = _defaultFile;
    if (file != null && key == 'default') {
      if (file != ':memory:') File(file).parent.createSync(recursive: true);
      return _connections[key] = DbConnection(SqliteDbDriver(file), name: key);
    }
    throw StateError('No database connection "$key" configured. Call Db.connect(...) first.');
  }

  static String quoteIdentifier(String raw, [String? connName]) =>
      connection(connName).quoteIdentifier(raw);

  static Query table(String tableName, [String? connName]) =>
      connection(connName).table(tableName);

  static List<Map<String, dynamic>> select(
    String sql, [
    List<dynamic> params = const [],
    String? connName,
  ]) =>
      connection(connName).select(sql, params);

  static int execute(
    String sql, [
    List<dynamic> params = const [],
    String? connName,
  ]) =>
      connection(connName).execute(sql, params);

  static T transaction<T>(
    T Function() fn, {
    bool immediate = false,
    String? connName,
  }) =>
      connection(connName).transaction(fn, immediate: immediate);

  static Future<T> transactionAsync<T>(Future<T> Function() fn, {String? connName}) =>
      connection(connName).transactionAsync(fn);

  /// Runs [fn] once the transaction around this code is committed, and never when it is rolled back. Outside one, at once.
  static void afterCommit(FutureOr<void> Function() fn, {String? connName}) => connection(connName).afterCommit(fn);

  /// Waits for the asynchronous transactions that are open now: see [DbConnection.whenIdle].
  static Future<void> whenIdle({bool reads = false}) async {
    for (final c in _connections.values.toList()) {
      if (c._awaiting != null) await c.whenIdle(reads: reads);
    }
  }

  static void onQuery(QueryLogHook hook) => _queryHooks.add(hook);
  static void offQuery(QueryLogHook hook) => _queryHooks.remove(hook);

  /// [onQuery] with everything there is to know about each statement.
  static void onQueryEvent(void Function(QueryEvent) hook) => _eventHooks.add(hook);
  static void offQueryEvent(void Function(QueryEvent) hook) => _eventHooks.remove(hook);
  static void onTableRead(TableReadHook hook) => _readHooks.add(hook);
  static void offTableRead(TableReadHook hook) => _readHooks.remove(hook);
  static void onTableWrite(TableWriteHook hook) => _writeHooks.add(hook);
  static void offTableWrite(TableWriteHook hook) => _writeHooks.remove(hook);

  static void _notifyQuery(String connection, String sql, List<dynamic> bindings, double ms, int rows) {
    if (_eventHooks.isNotEmpty) {
      final event = QueryEvent(connection, sql, List.of(bindings), ms, rows, DateTime.now().millisecondsSinceEpoch / 1000);
      for (final h in List.of(_eventHooks)) {
        try {
          h(event);
        } catch (_) {}
      }
    }
    for (final h in List<QueryLogHook>.of(_queryHooks)) {
      try {
        h(sql, bindings, ms);
      } catch (_) {}
    }
  }

  static void notifyRead(String table, [dynamic rowId]) {
    for (final h in List<TableReadHook>.of(_readHooks)) {
      try {
        h(table, rowId);
      } catch (_) {}
    }
  }

  static void notifyWrite(String table, [dynamic rowId]) {
    // Finding #23: never let a down live transport throw after a DB write has committed!
    for (final h in List<TableWriteHook>.of(_writeHooks)) {
      try {
        h(table, rowId);
      } catch (_) {}
    }
  }

  static void disconnectAll() {
    for (final c in _connections.values) {
      try {
        c.close();
      } catch (_) {}
    }
    _connections.clear();
    _factories.clear();
    _dialects.clear();
    _defaultFile = null;
    _defaultName = 'default';
  }
}

Query db(String tableName, [String? connName]) => Db.table(tableName, connName);
