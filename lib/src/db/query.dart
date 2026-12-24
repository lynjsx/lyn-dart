/// Hardened Fluent SQL Query Builder (H-22, finding #11):
/// - Every table and column identifier validated and dialect-quoted
/// - Every value parameter-bound (never interpolated)
/// - Multi-dialect LIMIT / OFFSET FETCH, lockForUpdate / sharedLock, upsert
/// - Automatically notifies Db read/write hooks for Live `live()` subscriptions
library;

import 'db.dart';

class _WhereClause {
  final String boolean; // 'AND' | 'OR'
  final String sql;
  final List<dynamic> bindings;
  const _WhereClause(this.boolean, this.sql, this.bindings);
}

/// Stands for a third argument that `where(column, value)` wasn't given: null is a value like any other.
class WhereValue {
  static const notGiven = WhereValue._();
  const WhereValue._();
}

class Query {
  static const Set<String> _allowedOps = {
    '=', '!=', '<>', '<', '<=', '>', '>=', 'LIKE', 'NOT LIKE', 'ILIKE',
  };

  final DbConnection _conn;
  final String tableName;
  final List<String> _selects = [];
  final List<String> _joins = [];
  final List<_WhereClause> _wheres = [];
  final List<String> _orders = [];
  final List<String> _groups = [];
  bool _distinct = false;
  int? _limit;
  int? _offset;
  String? _lockMode; // 'update' | 'share'
  dynamic _trackedRowId;

  Query(this._conn, this.tableName) {
    // Validate table name immediately (H-22)
    _conn.quoteIdentifier(tableName);
  }

  Query select(List<String> columns) {
    _selects.addAll(columns);
    return this;
  }

  /// Leaves out rows that are the same as one before, in the selected columns.
  Query distinct() {
    _distinct = true;
    return this;
  }

  /// `where('id', 5)`, or with an operator `where('id', '>', 5)`. With two arguments the second is always the value, also
  /// when it looks like an operator.
  Query where(String column, dynamic opOrVal, [dynamic value = WhereValue.notGiven]) {
    return _addWhere('AND', column, opOrVal, value);
  }

  Query orWhere(String column, dynamic opOrVal, [dynamic value = WhereValue.notGiven]) {
    return _addWhere('OR', column, opOrVal, value);
  }

  Query _addWhere(String boolOp, String column, dynamic opOrVal, dynamic value) {
    final qCol = _conn.quoteIdentifier(column);
    String op;
    dynamic val;
    if (identical(value, WhereValue.notGiven)) {
      op = '=';
      val = opOrVal;
    } else {
      op = opOrVal.toString().trim().toUpperCase();
      if (!_allowedOps.contains(op)) {
        throw ArgumentError('Unsupported SQL operator "$opOrVal" (H-22)');
      }
      val = value;
    }
    if (column == 'id' && op == '=') _trackedRowId = val;
    if (val == null) {
      // (nothing is less than, greater than or like null)
      final sql = switch (op) {
        '=' => '$qCol IS NULL',
        '!=' || '<>' => '$qCol IS NOT NULL',
        _ => '1 = 0',
      };
      _wheres.add(_WhereClause(boolOp, sql, const []));
    } else {
      _wheres.add(_WhereClause(boolOp, '$qCol $op ?', [val]));
    }
    return this;
  }

  /// Conditions in brackets: `whereGroup((q) => q.where('status', 'open').orWhere('owner', 5))`.
  Query whereGroup(void Function(Query q) conditions) => _addGroup('AND', conditions);

  Query orWhereGroup(void Function(Query q) conditions) => _addGroup('OR', conditions);

  Query _addGroup(String boolOp, void Function(Query q) conditions) {
    final group = Query(_conn, tableName);
    conditions(group);
    // Left out, it would make a delete or an update one of every row
    if (group._wheres.isEmpty) throw ArgumentError('A group of conditions needs one');
    final sql = StringBuffer();
    final bindings = <dynamic>[];
    group._appendConditions(sql, bindings);
    _wheres.add(_WhereClause(boolOp, '($sql)', bindings));
    return this;
  }

  Query whereIn(String column, List<dynamic> values) => _addIn(column, values, 'IN', '1 = 0');

  /// As in SQL, a row where the column is null isn't found.
  Query whereNotIn(String column, List<dynamic> values) => _addIn(column, values, 'NOT IN', '1 = 1');

  Query _addIn(String column, List<dynamic> values, String op, String whenEmpty) {
    final qCol = _conn.quoteIdentifier(column);
    _wheres.add(values.isEmpty
        ? _WhereClause('AND', whenEmpty, const [])
        : _WhereClause('AND', '$qCol $op (${List.filled(values.length, '?').join(', ')})', List.of(values)));
    return this;
  }

  Query whereNull(String column) {
    _wheres.add(_WhereClause('AND', '${_conn.quoteIdentifier(column)} IS NULL', const []));
    return this;
  }

  Query whereNotNull(String column) {
    _wheres.add(_WhereClause('AND', '${_conn.quoteIdentifier(column)} IS NOT NULL', const []));
    return this;
  }

  Query join(String otherTable, String firstCol, String secondCol, {String type = 'INNER'}) {
    final t = type.toUpperCase();
    if (!const {'INNER', 'LEFT', 'RIGHT'}.contains(t)) {
      throw ArgumentError('Invalid join type "$type"');
    }
    _joins.add(
      '$t JOIN ${_conn.quoteIdentifier(otherTable)} ON ${_conn.quoteIdentifier(firstCol)} = ${_conn.quoteIdentifier(secondCol)}',
    );
    return this;
  }

  Query leftJoin(String otherTable, String firstCol, String secondCol) =>
      join(otherTable, firstCol, secondCol, type: 'LEFT');

  Query orderBy(String column, [String direction = 'ASC']) {
    final dir = direction.trim().toUpperCase() == 'DESC' ? 'DESC' : 'ASC';
    _orders.add('${_conn.quoteIdentifier(column)} $dir');
    return this;
  }

  Query groupBy(String column) {
    _groups.add(_conn.quoteIdentifier(column));
    return this;
  }

  Query limit(int n) {
    _limit = n < 0 ? 0 : n;
    return this;
  }

  Query offset(int n) {
    _offset = n < 0 ? 0 : n;
    return this;
  }

  Query lockForUpdate() {
    _lockMode = 'update';
    return this;
  }

  Query sharedLock() {
    _lockMode = 'share';
    return this;
  }

  (String, List<dynamic>) toSelectSql() {
    final cols = _selects.isEmpty
        ? '*'
        : _selects.map((c) => c == '*' ? '*' : _conn.quoteIdentifier(c)).join(', ');
    final sb = StringBuffer(_distinct ? 'SELECT DISTINCT ' : 'SELECT ');
    if (_conn.dialect == 'sqlsrv' && _limit != null && _offset == null) {
      sb.write('TOP $_limit ');
    }
    sb
      ..write(cols)
      ..write(' FROM ')
      ..write(_conn.quoteIdentifier(tableName));

    for (final j in _joins) {
      sb.write(' $j');
    }

    final bindings = <dynamic>[];
    _appendWhere(sb, bindings);

    if (_groups.isNotEmpty) {
      sb.write(' GROUP BY ${_groups.join(', ')}');
    }
    if (_orders.isNotEmpty) {
      sb.write(' ORDER BY ${_orders.join(', ')}');
    }

    if (_conn.dialect == 'sqlsrv') {
      if (_offset != null) {
        if (_orders.isEmpty) sb.write(' ORDER BY (SELECT NULL)');
        sb.write(' OFFSET $_offset ROWS');
        if (_limit != null) sb.write(' FETCH NEXT $_limit ROWS ONLY');
      }
    } else {
      if (_limit != null) sb.write(' LIMIT $_limit');
      if (_offset != null) sb.write(' OFFSET $_offset');
    }

    if (_lockMode != null && _conn.dialect != 'sqlite' && _conn.dialect != 'sqlsrv') {
      if (_lockMode == 'update') {
        sb.write(' FOR UPDATE');
      } else {
        sb.write(_conn.dialect == 'mysql' ? ' LOCK IN SHARE MODE' : ' FOR SHARE');
      }
    }

    return (sb.toString(), bindings);
  }

  /// Tells live() which rows are read: one, or any of the table when something besides its id can find it.
  void _noteRead() => Db.notifyRead(tableName, _wheres.any((w) => w.boolean == 'OR') ? null : _trackedRowId);

  /// One column of every row.
  List<dynamic> pluck(String column) {
    final saved = List.of(_selects);
    _selects
      ..clear()
      ..add(column);
    try {
      final name = column.split('.').last.trim();
      return [for (final row in get()) row[name]];
    } finally {
      _selects
        ..clear()
        ..addAll(saved);
    }
  }

  List<Map<String, dynamic>> get() {
    _noteRead();
    final (sql, bindings) = toSelectSql();
    return _conn.select(sql, bindings);
  }

  Map<String, dynamic>? first() {
    final prevLimit = _limit;
    _limit = 1;
    try {
      final rows = get();
      return rows.isEmpty ? null : rows.first;
    } finally {
      _limit = prevLimit;
    }
  }

  dynamic value(String column) {
    final row = first();
    return row?[column];
  }

  int count([String column = '*']) {
    _noteRead();
    if (_distinct && column == '*') {
      final (sql, bindings) = toSelectSql();
      return (_conn.select('SELECT COUNT(*) AS agg FROM ($sql) AS _lyn_cnt', bindings).first['agg'] as num?)?.toInt() ?? 0;
    }
    final colSql = column == '*' ? '*' : _conn.quoteIdentifier(column);
    final sb = StringBuffer('SELECT COUNT($colSql) AS agg FROM ${_conn.quoteIdentifier(tableName)}');
    for (final j in _joins) {
      sb.write(' $j');
    }
    final bindings = <dynamic>[];
    _appendWhere(sb, bindings);
    if (_groups.isNotEmpty) {
      // Wrap grouped count in subquery so PostgreSQL returns total group count cleanly
      final sub = StringBuffer('SELECT 1 FROM ${_conn.quoteIdentifier(tableName)}');
      for (final j in _joins) {
        sub.write(' $j');
      }
      final subBindings = <dynamic>[];
      _appendWhere(sub, subBindings);
      sub.write(' GROUP BY ${_groups.join(', ')}');
      final rows = _conn.select('SELECT COUNT(*) AS agg FROM ($sub) AS _lyn_cnt', subBindings);
      return (rows.first['agg'] as num?)?.toInt() ?? 0;
    }
    final rows = _conn.select(sb.toString(), bindings);
    return (rows.first['agg'] as num?)?.toInt() ?? 0;
  }

  double aggregate(String fn, String column) {
    final cleanFn = fn.toUpperCase();
    if (!const {'SUM', 'AVG', 'MIN', 'MAX'}.contains(cleanFn)) {
      throw ArgumentError('Unsupported aggregate "$fn"');
    }
    if (_groups.isNotEmpty) throw StateError('$fn() gives one number: leave groupBy() out, or use Db.select');
    _noteRead();
    final sb = StringBuffer(
      'SELECT $cleanFn(${_distinct ? 'DISTINCT ' : ''}${_conn.quoteIdentifier(column)}) AS agg FROM ${_conn.quoteIdentifier(tableName)}',
    );
    for (final j in _joins) {
      sb.write(' $j');
    }
    final bindings = <dynamic>[];
    _appendWhere(sb, bindings);
    final rows = _conn.select(sb.toString(), bindings);
    return (rows.first['agg'] as num?)?.toDouble() ?? 0.0;
  }

  double sum(String column) => aggregate('SUM', column);
  double avg(String column) => aggregate('AVG', column);
  double min(String column) => aggregate('MIN', column);
  double max(String column) => aggregate('MAX', column);

  bool exists() => count() > 0;

  Map<String, dynamic> paginate({int page = 1, int perPage = 15}) {
    final safePer = perPage < 1 ? 15 : perPage;
    final total = count();
    final lastPage = total == 0 ? 1 : ((total + safePer - 1) ~/ safePer);
    final cur = page.clamp(1, lastPage);
    final (ownLimit, ownOffset) = (_limit, _offset); // the query may be used again, for an update() for example
    final List<Map<String, dynamic>> items;
    try {
      items = limit(safePer).offset((cur - 1) * safePer).get();
    } finally {
      _limit = ownLimit;
      _offset = ownOffset;
    }
    return {
      'data': items,
      'total': total,
      'per_page': safePer,
      'current_page': cur,
      'last_page': lastPage,
    };
  }

  int insert(Map<String, dynamic> data) {
    if (data.isEmpty) throw ArgumentError('Cannot insert empty map');
    final cols = data.keys.map(_conn.quoteIdentifier).join(', ');
    final placeholders = List.filled(data.length, '?').join(', ');
    final sql = 'INSERT INTO ${_conn.quoteIdentifier(tableName)} ($cols) VALUES ($placeholders)';
    final affected = _conn.execute(sql, data.values.toList());
    _conn.notifyWrite(tableName, data['id']);
    return affected;
  }

  int insertGetId(Map<String, dynamic> data) {
    insert(data);
    final id = _conn.lastInsertId;
    _conn.notifyWrite(tableName, id);
    return id;
  }

  /// Refuses what an UPDATE or DELETE would leave out of its SQL: it would change every row that the conditions match.
  void _onlyWheres(String what) {
    final part = _joins.isNotEmpty
        ? 'join'
        : _groups.isNotEmpty
            ? 'groupBy'
            : _limit != null
                ? 'limit'
                : _offset != null
                    ? 'offset'
                    : null;
    if (part != null) {
      throw StateError("$what() can't follow $part(), which it would ignore: read the ids of the rows first, then use whereIn('id', ids)");
    }
  }

  /// Changes the rows that the conditions match and says how many. After join, groupBy, limit or offset it throws, and so
  /// do [increment], [decrement] and [delete].
  int update(Map<String, dynamic> data) {
    _onlyWheres('update');
    if (data.isEmpty) return 0;
    final sets = <String>[];
    final bindings = <dynamic>[];
    data.forEach((k, v) {
      sets.add('${_conn.quoteIdentifier(k)} = ?');
      bindings.add(v);
    });
    final sb = StringBuffer(
      'UPDATE ${_conn.quoteIdentifier(tableName)} SET ${sets.join(', ')}',
    );
    _appendWhere(sb, bindings);
    final affected = _conn.execute(sb.toString(), bindings);
    _conn.notifyWrite(tableName, _trackedRowId);
    return affected;
  }

  /// Adds to a number in the database itself, so that two requests at once both count. [also] sets other columns.
  int increment(String column, [num by = 1, Map<String, dynamic> also = const {}]) => _add('increment', column, by, also);

  int decrement(String column, [num by = 1, Map<String, dynamic> also = const {}]) => _add('decrement', column, -by, also);

  int _add(String what, String column, num by, Map<String, dynamic> also) {
    _onlyWheres(what);
    final col = _conn.quoteIdentifier(column);
    final sets = ['$col = $col + ?', for (final k in also.keys) '${_conn.quoteIdentifier(k)} = ?'];
    final bindings = <dynamic>[by, ...also.values];
    final sb = StringBuffer('UPDATE ${_conn.quoteIdentifier(tableName)} SET ${sets.join(', ')}');
    _appendWhere(sb, bindings);
    final affected = _conn.execute(sb.toString(), bindings);
    _conn.notifyWrite(tableName, _trackedRowId);
    return affected;
  }

  int upsert(
    Map<String, dynamic> data,
    List<String> conflictColumns, [
    List<String>? updateColumns,
  ]) {
    if (data.isEmpty) throw ArgumentError('Cannot upsert empty map');
    final cols = data.keys.map(_conn.quoteIdentifier).join(', ');
    final placeholders = List.filled(data.length, '?').join(', ');
    final conflictSql = conflictColumns.map(_conn.quoteIdentifier).join(', ');
    final updCols = (updateColumns ??
            data.keys.where((k) => !conflictColumns.contains(k)).toList())
        .toList();

    String sql;
    if (_conn.dialect == 'mysql') {
      if (updCols.isEmpty) {
        sql = 'INSERT IGNORE INTO ${_conn.quoteIdentifier(tableName)} ($cols) VALUES ($placeholders)';
      } else {
        final upd = updCols
            .map((c) => '${_conn.quoteIdentifier(c)} = VALUES(${_conn.quoteIdentifier(c)})')
            .join(', ');
        sql = 'INSERT INTO ${_conn.quoteIdentifier(tableName)} ($cols) VALUES ($placeholders) ON DUPLICATE KEY UPDATE $upd';
      }
    } else {
      if (updCols.isEmpty) {
        sql = 'INSERT INTO ${_conn.quoteIdentifier(tableName)} ($cols) VALUES ($placeholders) ON CONFLICT ($conflictSql) DO NOTHING';
      } else {
        final upd = updCols
            .map((c) => '${_conn.quoteIdentifier(c)} = excluded.${_conn.quoteIdentifier(c)}')
            .join(', ');
        sql = 'INSERT INTO ${_conn.quoteIdentifier(tableName)} ($cols) VALUES ($placeholders) ON CONFLICT ($conflictSql) DO UPDATE SET $upd';
      }
    }
    final affected = _conn.execute(sql, data.values.toList());
    _conn.notifyWrite(tableName, data['id']);
    return affected;
  }

  int delete() {
    _onlyWheres('delete');
    final sb = StringBuffer('DELETE FROM ${_conn.quoteIdentifier(tableName)}');
    final bindings = <dynamic>[];
    _appendWhere(sb, bindings);
    final affected = _conn.execute(sb.toString(), bindings);
    _conn.notifyWrite(tableName, _trackedRowId);
    return affected;
  }

  void _appendWhere(StringBuffer sb, List<dynamic> bindings) {
    if (_wheres.isEmpty) return;
    sb.write(' WHERE ');
    _appendConditions(sb, bindings);
  }

  void _appendConditions(StringBuffer sb, List<dynamic> bindings) {
    for (var i = 0; i < _wheres.length; i++) {
      if (i > 0) sb.write(' ${_wheres[i].boolean} ');
      sb.write(_wheres[i].sql);
      bindings.addAll(_wheres[i].bindings);
    }
  }
}
