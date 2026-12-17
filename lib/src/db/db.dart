/// Hardened Database abstraction (H-22, finding #11, #23):
/// - Real zero-dependency SQLite3 via dart:ffi + pluggable DbDriver interface (sqlite/mysql/pgsql/sqlsrv dialects)
/// - Strict SQL identifier validation `^[A-Za-z_][A-Za-z0-9_]*$` & per-dialect quoting
/// - Nested transactions with SAVEPOINT & `immediate: true` write locking
/// - Query listener hooks for Profiler and Live auto-tracking (`trackReads` / `notifyWrite`)
library;

import 'query.dart';
import 'sqlite_ffi.dart';

typedef QueryLogHook = void Function(String sql, List<dynamic> bindings, double durationMs);
typedef TableReadHook = void Function(String table, [dynamic rowId]);
typedef TableWriteHook = void Function(String table, [dynamic rowId]);

abstract class DbDriver {
  String get dialect; // 'sqlite' | 'mysql' | 'pgsql' | 'sqlsrv'
  List<Map<String, dynamic>> select(String sql, [List<dynamic> params = const []]);
  int execute(String sql, [List<dynamic> params = const []]);
  int get lastInsertId;
  void close();
}

class SqliteDbDriver implements DbDriver {
  final SqliteFfiDatabase _db;
  final String path;

  SqliteDbDriver(this.path) : _db = SqliteFfiDatabase.open(path);

  @override
  String get dialect => 'sqlite';

  @override
  List<Map<String, dynamic>> select(String sql, [List<dynamic> params = const []]) =>
      _db.select(sql, params);

  @override
  int execute(String sql, [List<dynamic> params = const []]) =>
      _db.execute(sql, params);

  @override
  int get lastInsertId => _db.lastInsertRowId;

  @override
  void close() => _db.close();
}

class DbConnection {
  final DbDriver driver;
  final String name;
  int _txDepth = 0;

  DbConnection(this.driver, {this.name = 'default'});

  String get dialect => driver.dialect;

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

  List<Map<String, dynamic>> select(String sql, [List<dynamic> params = const []]) {
    _validateParams(params);
    final sw = Stopwatch()..start();
    final rows = driver.select(sql, params);
    sw.stop();
    Db._notifyQuery(sql, params, sw.elapsedMicroseconds / 1000.0);
    return rows;
  }

  int execute(String sql, [List<dynamic> params = const []]) {
    _validateParams(params);
    final sw = Stopwatch()..start();
    final affected = driver.execute(sql, params);
    sw.stop();
    Db._notifyQuery(sql, params, sw.elapsedMicroseconds / 1000.0);
    return affected;
  }

  int get lastInsertId => driver.lastInsertId;

  /// Nested transaction with SAVEPOINT support and optional SQLite `BEGIN IMMEDIATE` (race-safe).
  T transaction<T>(T Function() fn, {bool immediate = false}) {
    final level = _txDepth;
    if (level == 0) {
      final beginSql = immediate && dialect == 'sqlite'
          ? 'BEGIN IMMEDIATE'
          : 'BEGIN';
      execute(beginSql);
    } else {
      execute('SAVEPOINT lyn_sp_$level');
    }
    _txDepth++;
    try {
      final result = fn();
      _txDepth--;
      if (level == 0) {
        execute('COMMIT');
      } else {
        execute('RELEASE SAVEPOINT lyn_sp_$level');
      }
      return result;
    } catch (_) {
      _txDepth--;
      try {
        if (level == 0) {
          execute('ROLLBACK');
        } else {
          execute('ROLLBACK TO SAVEPOINT lyn_sp_$level');
        }
      } catch (_) {}
      rethrow;
    }
  }

  Query table(String tableName) => Query(this, tableName);

  void close() => driver.close();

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
  static String _defaultName = 'default';

  static final List<QueryLogHook> _queryHooks = [];
  static final List<TableReadHook> _readHooks = [];
  static final List<TableWriteHook> _writeHooks = [];

  static bool validIdentifier(String s) => _identRe.hasMatch(s);

  static void register(
    String name,
    DbConnection Function() factory, {
    bool isDefault = false,
  }) {
    _factories[name] = factory;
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

  static bool get hasConnection =>
      _connections.containsKey(_defaultName) || _factories.containsKey(_defaultName);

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

  static void onQuery(QueryLogHook hook) => _queryHooks.add(hook);
  static void offQuery(QueryLogHook hook) => _queryHooks.remove(hook);
  static void onTableRead(TableReadHook hook) => _readHooks.add(hook);
  static void offTableRead(TableReadHook hook) => _readHooks.remove(hook);
  static void onTableWrite(TableWriteHook hook) => _writeHooks.add(hook);
  static void offTableWrite(TableWriteHook hook) => _writeHooks.remove(hook);

  static void _notifyQuery(String sql, List<dynamic> bindings, double ms) {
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
    _defaultName = 'default';
  }
}

Query db(String tableName, [String? connName]) => Db.table(tableName, connName);
