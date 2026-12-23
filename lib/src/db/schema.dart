/// Multi-dialect Schema Builder (SQLite, MySQL, PostgreSQL, SQL Server) and Migrator.
library;

import 'db.dart';

class ColumnDef {
  final String name;
  final String type;
  final int? length;
  bool isNullable = false;
  bool isPrimary = false;
  bool isAutoIncrement = false;
  bool isUnique = false;
  bool isIndexed = false;
  bool hasDefault = false;
  dynamic defaultVal;

  ColumnDef(this.name, this.type, [this.length]);

  ColumnDef nullable() {
    isNullable = true;
    return this;
  }

  ColumnDef unique() {
    isUnique = true;
    return this;
  }

  ColumnDef index() {
    isIndexed = true;
    return this;
  }

  ColumnDef defaultValue(dynamic value) {
    hasDefault = true;
    defaultVal = value;
    return this;
  }
}

class TableBlueprint {
  final String name;
  final List<ColumnDef> columns = [];
  final List<List<String>> compositeIndexes = [];
  final List<(String, String)> _renamed = [];
  final List<String> _dropped = [];

  TableBlueprint(this.name);

  /// In [Schema.table]: gives a column another name.
  void renameColumn(String from, String to) => _renamed.add((from, to));

  /// In [Schema.table]: deletes a column and what is in it.
  void dropColumn(String column) => _dropped.add(column);

  ColumnDef _add(String col, String type, [int? length]) {
    final c = ColumnDef(col, type, length);
    columns.add(c);
    return c;
  }

  ColumnDef id([String name = 'id']) {
    final c = _add(name, 'id');
    c.isPrimary = true;
    c.isAutoIncrement = true;
    return c;
  }

  ColumnDef string(String name, [int length = 255]) => _add(name, 'string', length);
  ColumnDef text(String name) => _add(name, 'text');
  ColumnDef integer(String name) => _add(name, 'integer');
  ColumnDef bigInteger(String name) => _add(name, 'bigInteger');
  ColumnDef float(String name) => _add(name, 'float');
  ColumnDef boolean(String name) => _add(name, 'boolean');
  ColumnDef json(String name) => _add(name, 'json');
  ColumnDef timestamp(String name) => _add(name, 'timestamp');

  void timestamps() {
    timestamp('created_at').nullable();
    timestamp('updated_at').nullable();
  }

  void softDeletes() {
    timestamp('deleted_at').nullable();
  }

  void indexColumns(List<String> cols) => compositeIndexes.add(cols);

  /// The ALTER TABLE statements of [Schema.table]: renames first, then new columns, then those that go.
  List<String> toAlterSql(DbConnection conn) {
    final qTable = conn.quoteIdentifier(name);
    final out = <String>[];
    for (final (from, to) in _renamed) {
      out.add(conn.dialect == 'sqlsrv'
          ? "EXEC sp_rename '${conn.quoteIdentifier(name)}.${conn.quoteIdentifier(from)}', '${conn.quoteIdentifier(to).replaceAll(RegExp(r'[\[\]]'), '')}', 'COLUMN'"
          : 'ALTER TABLE $qTable RENAME COLUMN ${conn.quoteIdentifier(from)} TO ${conn.quoteIdentifier(to)}');
    }
    final indexes = <(List<String>, bool)>[];
    for (final col in columns) {
      if (col.type == 'id') throw ArgumentError('id() is only for a new table: Schema.create');
      if (!col.isNullable && !(col.hasDefault && col.defaultVal != null)) {
        throw ArgumentError('The new column "${col.name}" needs .nullable() or a .defaultValue(...) for the rows that are there');
      }
      out.add([
        'ALTER TABLE $qTable ADD ${conn.dialect == 'sqlsrv' ? '' : 'COLUMN '}${conn.quoteIdentifier(col.name)} ${_sqlType(col, conn.dialect)}',
        if (col.hasDefault) 'DEFAULT ${_formatDefault(col.defaultVal, conn.dialect)}',
        if (!col.isNullable) 'NOT NULL',
      ].join(' '));
      if (col.isUnique || col.isIndexed) indexes.add(([col.name], col.isUnique));
    }
    for (final cols in compositeIndexes) {
      indexes.add((cols, false));
    }
    for (final (cols, unique) in indexes) {
      out.add('CREATE ${unique ? 'UNIQUE ' : ''}INDEX ${conn.quoteIdentifier('idx_${name}_${cols.join('_')}')} ON $qTable (${cols.map(conn.quoteIdentifier).join(', ')})');
    }
    for (final col in _dropped) {
      out.add('ALTER TABLE $qTable DROP COLUMN ${conn.quoteIdentifier(col)}');
    }
    return out;
  }

  /// Generates CREATE TABLE + index statements tailored to [conn.dialect] (finding #11).
  List<String> toCreateSql(DbConnection conn) {
    final qTable = conn.quoteIdentifier(name);
    final defs = <String>[];
    final postIndexes = <String>[];

    for (final col in columns) {
      final qCol = conn.quoteIdentifier(col.name);
      if (col.type == 'id') {
        switch (conn.dialect) {
          case 'mysql':
            defs.add('$qCol BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY');
          case 'pgsql':
            defs.add('$qCol BIGSERIAL PRIMARY KEY');
          case 'sqlsrv':
            defs.add('$qCol BIGINT IDENTITY(1,1) PRIMARY KEY');
          default:
            defs.add('$qCol INTEGER PRIMARY KEY AUTOINCREMENT');
        }
        continue;
      }

      final sqlType = _sqlType(col, conn.dialect);
      final parts = <String>[qCol, sqlType];
      if (!col.isNullable) parts.add('NOT NULL');
      if (col.hasDefault) parts.add('DEFAULT ${_formatDefault(col.defaultVal, conn.dialect)}');
      if (col.isUnique) parts.add('UNIQUE');
      defs.add(parts.join(' '));

      if (col.isIndexed) {
        final idxName = 'idx_${name}_${col.name}';
        if (conn.dialect == 'mysql') {
          defs.add('INDEX ${conn.quoteIdentifier(idxName)} ($qCol)');
        } else if (conn.dialect == 'sqlsrv') {
          postIndexes.add(
            'IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = \'$idxName\') CREATE INDEX ${conn.quoteIdentifier(idxName)} ON $qTable ($qCol)',
          );
        } else {
          postIndexes.add(
            'CREATE INDEX IF NOT EXISTS ${conn.quoteIdentifier(idxName)} ON $qTable ($qCol)',
          );
        }
      }
    }

    for (final cols in compositeIndexes) {
      final idxName = 'idx_${name}_${cols.join('_')}';
      final colSql = cols.map(conn.quoteIdentifier).join(', ');
      if (conn.dialect == 'mysql') {
        defs.add('INDEX ${conn.quoteIdentifier(idxName)} ($colSql)');
      } else {
        postIndexes.add(
          'CREATE INDEX IF NOT EXISTS ${conn.quoteIdentifier(idxName)} ON $qTable ($colSql)',
        );
      }
    }

    final createStmt = conn.dialect == 'sqlsrv'
        ? 'IF OBJECT_ID(\'$name\', \'U\') IS NULL CREATE TABLE $qTable (${defs.join(', ')})'
        : 'CREATE TABLE IF NOT EXISTS $qTable (${defs.join(', ')})';
    return [createStmt, ...postIndexes];
  }

  static String _sqlType(ColumnDef col, String dialect) {
    switch (col.type) {
      case 'string':
        return 'VARCHAR(${col.length ?? 255})';
      case 'text':
        return 'TEXT';
      case 'integer':
        return 'INTEGER';
      case 'bigInteger':
        return 'BIGINT';
      case 'float':
        return dialect == 'pgsql' ? 'DOUBLE PRECISION' : 'REAL';
      case 'boolean':
        return dialect == 'pgsql' ? 'BOOLEAN' : 'INTEGER';
      case 'json':
        return dialect == 'pgsql' ? 'JSONB' : 'TEXT';
      case 'timestamp':
        return dialect == 'sqlite' ? 'TEXT' : 'TIMESTAMP';
      default:
        return 'TEXT';
    }
  }

  static String _formatDefault(dynamic v, String dialect) {
    if (v == null) return 'NULL';
    if (v is bool) return dialect == 'pgsql' ? (v ? 'TRUE' : 'FALSE') : (v ? '1' : '0');
    if (v is num) return v.toString();
    return "'${v.toString().replaceAll("'", "''")}'";
  }
}

class Schema {
  static void create(
    String tableName,
    void Function(TableBlueprint t) build, {
    String? connName,
  }) {
    final conn = Db.connection(connName);
    final bp = TableBlueprint(tableName);
    build(bp);
    for (final sql in bp.toCreateSql(conn)) {
      conn.execute(sql);
    }
  }

  /// Changes a table: new columns and indexes, `renameColumn`, `dropColumn`. All of it, or on an error nothing.
  static void table(String tableName, void Function(TableBlueprint t) change, {String? connName}) {
    final bp = TableBlueprint(tableName);
    change(bp);
    final conn = Db.connection(connName);
    final statements = bp.toAlterSql(conn);
    conn.transaction(() {
      for (final sql in statements) {
        conn.execute(sql);
      }
    });
  }

  static void dropIfExists(String tableName, {String? connName}) {
    final conn = Db.connection(connName);
    conn.execute('DROP TABLE IF EXISTS ${conn.quoteIdentifier(tableName)}');
  }

  static bool hasTable(String tableName, {String? connName}) {
    final conn = Db.connection(connName);
    switch (conn.dialect) {
      case 'sqlite':
        final rows = conn.select(
          "SELECT name FROM sqlite_master WHERE type='table' AND name = ?",
          [tableName],
        );
        return rows.isNotEmpty;
      case 'pgsql':
        final rows = conn.select(
          'SELECT tablename FROM pg_tables WHERE tablename = ? AND schemaname = current_schema()',
          [tableName],
        );
        return rows.isNotEmpty;
      case 'mysql':
        final rows = conn.select(
          'SELECT table_name FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = ?',
          [tableName],
        );
        return rows.isNotEmpty;
      default:
        final rows = conn.select(
          'SELECT TABLE_NAME FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_NAME = ?',
          [tableName],
        );
        return rows.isNotEmpty;
    }
  }

  /// The names of the tables, of the connection's own schema or database.
  static List<String> tables({String? connName}) {
    final conn = Db.connection(connName);
    final rows = conn.select(switch (conn.dialect) {
      'sqlite' => r"SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite\_%' ESCAPE '\' ORDER BY name",
      'mysql' => "SELECT table_name AS name FROM information_schema.tables WHERE table_schema = DATABASE() AND table_type = 'BASE TABLE' ORDER BY table_name",
      'pgsql' =>
        "SELECT table_name AS name FROM information_schema.tables WHERE table_schema = current_schema() AND table_type = 'BASE TABLE' ORDER BY table_name",
      _ => "SELECT TABLE_NAME AS name FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_TYPE = 'BASE TABLE' ORDER BY TABLE_NAME",
    });
    return rows.map((r) => r['name'].toString()).toList();
  }

  static List<Map<String, dynamic>> columns(String tableName, {String? connName}) {
    final conn = Db.connection(connName);
    // (a function rather than the PRAGMA, so that a name can be any text)
    if (conn.dialect == 'sqlite') return conn.select('SELECT * FROM pragma_table_info(?)', [tableName]);
    return [for (final c in describe(tableName, connName: connName)) c.toMap()];
  }

  /// The columns of a table, the same for every database: with the primary key, whether they may be NULL and their defaults.
  static List<ColumnInfo> describe(String tableName, {String? connName}) {
    final conn = Db.connection(connName);
    if (conn.dialect == 'sqlite') {
      return [
        for (final c in columns(tableName, connName: connName))
          ColumnInfo('${c['name']}', '${c['type']}',
              // (INTEGER PRIMARY KEY is never NULL, though it isn't declared so)
              nullable: c['notnull'] == 0 && c['pk'] == 0,
              defaultValue: c['dflt_value']?.toString(),
              primaryKey: (c['pk'] as int) > 0),
      ];
    }
    final rows = conn.select(switch (conn.dialect) {
      // From the catalog: information_schema shows keys only to a table's owner, not to who may just read it
      'pgsql' => '''
SELECT a.attname AS name, format_type(a.atttypid, a.atttypmod) AS type, NOT a.attnotnull AS nullable,
  pg_get_expr(d.adbin, d.adrelid) AS default_value,
  EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = a.attrelid AND i.indisprimary AND a.attnum = ANY (i.indkey)) AS pk
FROM pg_attribute a
JOIN pg_class c ON c.oid = a.attrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
WHERE c.relname = ? AND n.nspname = current_schema() AND a.attnum > 0 AND NOT a.attisdropped
ORDER BY a.attnum''',
      'mysql' => '''
SELECT column_name AS name, column_type AS type, is_nullable = 'YES' AS nullable, column_default AS default_value, column_key = 'PRI' AS pk
FROM information_schema.columns WHERE table_schema = DATABASE() AND table_name = ? ORDER BY ordinal_position''',
      _ => '''
SELECT c.COLUMN_NAME AS name, c.DATA_TYPE AS type, CASE c.IS_NULLABLE WHEN 'YES' THEN 1 ELSE 0 END AS nullable, c.COLUMN_DEFAULT AS default_value,
  CASE WHEN EXISTS (SELECT 1 FROM INFORMATION_SCHEMA.TABLE_CONSTRAINTS t JOIN INFORMATION_SCHEMA.KEY_COLUMN_USAGE k
    ON k.CONSTRAINT_NAME = t.CONSTRAINT_NAME AND k.TABLE_NAME = t.TABLE_NAME
    WHERE t.CONSTRAINT_TYPE = 'PRIMARY KEY' AND k.TABLE_NAME = c.TABLE_NAME AND k.COLUMN_NAME = c.COLUMN_NAME) THEN 1 ELSE 0 END AS pk
FROM INFORMATION_SCHEMA.COLUMNS c WHERE c.TABLE_NAME = ? ORDER BY c.ORDINAL_POSITION''',
    }, [tableName]);
    bool yes(Object? v) => v == true || v == 1 || v == '1' || v == 't' || v == 'true';
    return [
      for (final r in rows)
        ColumnInfo('${r['name']}', '${r['type']}', nullable: yes(r['nullable']), defaultValue: r['default_value']?.toString(), primaryKey: yes(r['pk'])),
    ];
  }
}

/// A column of a table, as the database has it.
class ColumnInfo {
  final String name;
  final String type;
  final bool nullable;
  final String? defaultValue;
  final bool primaryKey;

  const ColumnInfo(this.name, this.type, {this.nullable = true, this.defaultValue, this.primaryKey = false});

  Map<String, dynamic> toMap() => {'name': name, 'type': type, 'nullable': nullable, 'default': defaultValue, 'pk': primaryKey};
}

class Migration {
  final String name;
  final void Function() up;
  final void Function() down;

  const Migration({
    required this.name,
    required this.up,
    required this.down,
  });
}

/// A migration that failed: which one, and why. What it had done is undone.
class MigrationException implements Exception {
  final String migration;
  final Object error;
  const MigrationException(this.migration, this.error);

  static T named<T>(String migration, T Function() run) {
    try {
      return run();
    } catch (e, st) {
      Error.throwWithStackTrace(MigrationException(migration, e), st);
    }
  }

  @override
  String toString() => 'The migration $migration failed: $error';
}

class Migrator {
  static const String tableName = '_lyn_migrations';
  final List<Migration> migrations;
  final String? connName;

  Migrator(this.migrations, {this.connName});

  void ensureTable() {
    Schema.create(tableName, (t) {
      t.id();
      t.string('name', 255).unique();
      t.integer('batch');
      t.timestamp('applied_at');
    }, connName: connName);
  }

  /// (Looking makes no table.)
  bool get _hasTable => Schema.hasTable(tableName, connName: connName);

  List<String> applied() {
    if (!_hasTable) return const [];
    return Db.table(tableName, connName)
        .orderBy('id')
        .get()
        .map((r) => r['name'].toString())
        .toList();
  }

  /// Applies what is new, each migration in a transaction of its own. Two that run at once don't apply one twice.
  List<String> run() {
    ensureTable();
    final done = applied().toSet();
    final maxBatch = Db.table(tableName, connName).max('batch').toInt();
    final batch = maxBatch + 1;
    final ran = <String>[];

    for (final m in migrations) {
      if (done.contains(m.name)) continue;
      final mine = MigrationException.named(m.name, () => Db.transaction(() {
        if (Db.table(tableName, connName).where('name', m.name).exists()) return false;
        m.up();
        Db.table(tableName, connName).insert({
          'name': m.name,
          'batch': batch,
          'applied_at': DateTime.now().toUtc().toIso8601String(),
        });
        return true;
      }, connName: connName, immediate: true));
      if (mine) ran.add(m.name);
    }
    return ran;
  }

  List<String> rollback() {
    if (!_hasTable) return const [];
    final lastBatch = Db.table(tableName, connName).max('batch').toInt();
    if (lastBatch <= 0) return const [];
    final rows = Db.table(tableName, connName)
        .where('batch', lastBatch)
        .orderBy('id', 'DESC')
        .get();
    final byName = {for (final m in migrations) m.name: m};
    final rolled = <String>[];
    for (final r in rows) {
      final name = r['name'].toString();
      final m = byName[name];
      final mine = MigrationException.named(name, () => Db.transaction(() {
        if (!Db.table(tableName, connName).where('name', name).exists()) return false;
        m?.down();
        Db.table(tableName, connName).where('name', name).delete();
        return true;
      }, connName: connName, immediate: true));
      if (mine) rolled.add(name);
    }
    return rolled;
  }

  List<Map<String, dynamic>> status() {
    final done = {
      if (_hasTable)
        for (final r in Db.table(tableName, connName).get()) r['name'].toString(): r,
    };
    return migrations.map((m) {
      final row = done[m.name];
      return {
        'name': m.name,
        'applied': row != null,
        'batch': row?['batch'],
        'applied_at': row?['applied_at'],
      };
    }).toList();
  }
}
