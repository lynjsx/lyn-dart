/// Which columns the values of a statement belong to, and what the profiler shows of a statement. The cases are lyn-php's.
library;

import 'package:lyn_dart/src/dev/redactor.dart';
import 'package:lyn_dart/src/dev/sql_columns.dart';
import 'harness.dart';

const _mask = Redactor.mask;

/// The columns of each binding, as `a b+c`; null when nothing is known.
String? _columns(String sql, [int? bindings]) {
  for (var n = bindings ?? 0; n <= (bindings ?? 100); n++) {
    final found = SqlColumns.of(sql, n, isSecret: Redactor.isSecret);
    if (found != null) return found.bindings.map((c) => c.join('+')).join(' ');
  }
  return null;
}

String? _texts(String sql, int bindings) => SqlColumns.of(sql, bindings, isSecret: Redactor.isSecret)?.texts.map((t) => '${sql.substring(t.start, t.end)}=${t.columns.join('+')}').join(' ');

void _soon(String what, void Function() act) {
  final watch = Stopwatch()..start();
  act();
  // (a second for the reader; twice that here, as the computer has other things to do as well)
  if (watch.elapsedMilliseconds > 2000) throw TestFailure('$what took ${watch.elapsed}');
}

void registerSqlColumnsTests() {
  group('Studio profiler: columns of values', () {
    test('those of every binding, whatever the statement looks like', () {
      for (final (sql, expected) in [
        // A row's values are counted, not its placeholders
        ('INSERT INTO t (a, secret, b) VALUES (1, ?, ?)', 'secret b'),
        ('INSERT INTO t (a, secret, b) VALUES (\'x, (?\', ?, NULL), (?, \'it\'\'s\', ?)', 'secret a b'),
        ('INSERT INTO t (a, secret, b) VALUES (COALESCE(?, 1, 2), LOWER(?), ?)', 'a secret b'),
        ('INSERT INTO t (a, b, secret) VALUES (?, -1.5e3, ?),(?,?,?)', 'a secret a b secret'),
        ('INSERT INTO t (a, secret) VALUES (/* , ? */ 1, -- , ?\n ?)', 'secret'),
        ('INSERT INTO t (a, tags, secret) VALUES (1, ARRAY[?, ?], ?)', 'tags tags secret'),
        ('INSERT INTO t (a, secret) VALUES (CASE WHEN ? THEN 1 ELSE 2 END, ?)', 'a secret'),
        ('INSERT INTO t (a, owner) VALUES (?, (SELECT id FROM u WHERE token = ?))', 'a owner+token'),
        // Names in quotes, with a schema, with signs in them
        ('INSERT INTO "my db"."my (t)" ("a, b", "secret"" (x)") VALUES (1, ?)', 'secret" (x)'),
        ('INSERT INTO `s`.`t` (`a`, `VALUES`, `secret`) VALUES (1, 2, ?)', 'secret'),
        ('INSERT INTO [dbo].[my t] ([a], [secret (x)]) OUTPUT inserted.id VALUES (1, ?)', 'secret (x)'),
        ('insert\n into\tt(a,secret)values(1,?)', 'secret'),
        ('INSERT INTO t ("ключ", пароль) VALUES (1, ?)', 'пароль'),
        // Every way to begin and to go on
        ('INSERT OR REPLACE INTO t (a, secret) VALUES (1, ?)', 'secret'),
        ('INSERT IGNORE INTO t (a, secret) VALUE (1, ?)', 'secret'),
        ('REPLACE INTO t (a, secret) VALUES (1, ?)', 'secret'),
        ('INSERT INTO t AS x (a, secret) OVERRIDING SYSTEM VALUE VALUES (1, ?)', 'secret'),
        ('INSERT INTO t (a, secret) VALUES (1, ?) ON CONFLICT (a) DO UPDATE SET b = ?, secret = excluded.secret, c = ? RETURNING id', 'secret b c'),
        ('INSERT INTO t (a, secret) VALUES (1, ?) ON DUPLICATE KEY UPDATE a = VALUES(a), secret = ?, b = ?', 'secret secret b'),
        ('INSERT INTO t SET a = ?, secret = ?', 'a secret'),
        ('INSERT INTO t (a, secret, b) SELECT 1, ?, ? FROM u WHERE id = ? UNION ALL SELECT ?, ?, 3', 'secret b id a secret'),
        ('INSERT INTO t (a, secret) (SELECT 1, ? FROM u WHERE id = ?)', 'secret id'),
        ('WITH u AS (SELECT id FROM v WHERE n = ?) INSERT INTO t (a, secret) SELECT id, ? FROM u', 'n secret'),
        ('INSERT INTO t (a, secret) WITH u AS (SELECT 1 WHERE n = ?) SELECT 1, ? FROM u', 'n secret'),
        ('INSERT INTO a (x, y) VALUES (?, ?); UPDATE b SET z = ?', 'x y z'),
        ('INSERT INTO t DEFAULT VALUES', ''),
        // The columns aren't told
        ('INSERT INTO t VALUES (1, ?, ?)', '? ?'),
        ('INSERT INTO t SELECT ?, ? FROM u WHERE id = ?', '? ? id'),
        ('INSERT INTO t (a) VALUES (?, ?)', 'a ?'),
        ('INSERT INTO t', ''),
        ('INSERT', ''),
        // Values that aren't an INSERT's
        ('MERGE INTO t USING (SELECT ? AS [a], ? AS [secret]) AS [s] ON (t.a = s.a) WHEN NOT MATCHED THEN INSERT ([a], [secret]) VALUES ([s].[a], ?);', 'a secret secret'),
        ('MERGE INTO t USING (VALUES (1, ?, ?), (?, ?, ?)) AS s (a, secret, b) ON t.a = s.a', 'secret b a secret b'),
        ('SELECT * FROM (VALUES (?, ?)) v', '? ?'),
        ('SELECT * FROM (VALUES ROW(?, 1), ROW(2, ?)) AS v (a, secret)', 'a+? secret+?'),
        // Comparisons
        ('SELECT * FROM t WHERE a = 1 AND "t"."secret" = ? OR b <> ? LIMIT ? OFFSET ?', 'secret b  '),
        ('SELECT * FROM t WHERE secret IN (?, ?) AND b NOT IN (?) AND c NOT LIKE ? AND ? < d', 'secret secret b c d'),
        ('SELECT * FROM t WHERE secret BETWEEN ? AND ? AND ? = b', 'secret secret b'),
        ('UPDATE t SET a = a + ?, secret = COALESCE(?, secret), b = CASE WHEN c = ? THEN ? ELSE b END WHERE LOWER(d) = ?', 'a secret b+c b d'),
        ('UPDATE t SET a = REPLACE(a, ?, ?), b = INSERT(b, 1, 2, ?), secret = ?', 'a a b secret'),
        ('SELECT * FROM t WHERE LOWER(?) = secret', 'secret'),
        ('SELECT * FROM t WHERE CAST(? AS TEXT) = secret', 'secret+TEXT'),
        ('SELECT ?, secret FROM t WHERE x->>\'a\' = ? AND data ?? \'k\' AND e = ?', ' x e'),
        // Texts and comments with question marks in them
        ('SELECT \'?\', "a?", `b?` FROM t WHERE a = \$\$ ? \$\$ AND b = \$x\$ ? \$\$ \$x\$ AND c = ? /* ? */ -- ?', 'c'),
        // All columns of the expression, on both sides
        ('SELECT * FROM t WHERE (secret, a) = (?, ?) AND b = ?', 'secret+a secret+a b'),
        ('SELECT * FROM t WHERE (a, secret) IN ((?, ?), (?, ?))', 'a+secret a+secret a+secret a+secret'),
        ('UPDATE t SET (secret, a) = ROW(?, ?), b = ?', 'secret+a secret+a b'),
        ('SELECT * FROM t WHERE COALESCE(secret, \'\') = ? AND ? = COALESCE(b, secret, \'x\')', 'secret b+secret'),
        ('SELECT * FROM t WHERE ? = LOWER(t.secret) OR ? = b', 'secret b'),
        ('SELECT * FROM t WHERE secret || a = ? AND ? IN (b, secret)', 'secret+a b+secret'),
        ('SELECT * FROM t WHERE (a = ? OR secret = ?) AND NOT (secret = 1 AND a = 2) AND b = ?', 'a secret b'),
        ('SELECT * FROM t WHERE secret IS NOT DISTINCT FROM ? AND SUBSTRING(secret FROM ? FOR 2) = b', 'secret b+secret'),
        ('SELECT * FROM t WHERE ? = (SELECT secret FROM u WHERE id = ? LIMIT 1) AND a = ?::text', 'secret id a'),
        ('SELECT * FROM t WHERE (SELECT secret FROM u) = ? AND ? = COALESCE(secret, \'\')', 'secret secret'),
        ('SELECT ARRAY[?], b FROM t WHERE secret && ARRAY[?] AND ARRAY[?, 1] = a AND secret = ANY(ARRAY[?])', ' secret a secret'),
        ('UPDATE t SET a = ARRAY[?], secret = ARRAY[b, ?]', 'a secret+b'),
        ('SELECT * FROM t WHERE CASE secret WHEN ? THEN 1 WHEN ? THEN ? ELSE ? END = b', 'b+secret b+secret b b'),
        ('SELECT * FROM t WHERE CASE ? WHEN 1 THEN 2 WHEN secret THEN a END = b', 'b+secret'),
        ('SELECT CASE WHEN secret = ? AND c = ? THEN b WHEN c = ? THEN ? END, CASE a WHEN 1 THEN 2 WHEN ? END FROM t', 'secret c c  a'),
        // Every SELECT that an INSERT stores
        ('INSERT INTO t (a, secret) SELECT ?, ? UNION SELECT ?, ? INTERSECT SELECT ?, ?', 'a secret a secret a secret'),
        ('INSERT INTO t (a, secret) (SELECT ?, ?) UNION ALL ((SELECT ?, ?)) ORDER BY 1 LIMIT ?', 'a secret a secret '),
        ('INSERT INTO t (a, secret) SELECT u.*, ? FROM u', '?'),
        ('INSERT INTO t (a, secret) SELECT 1, 2 * ? FROM u ON CONFLICT (a) DO UPDATE SET b = ?', 'secret b'),
        ('INSERT INTO t (a, secret) (VALUES (?, ?))', 'a secret'),
        // A table made on the spot: where its values go isn't followed
        ('INSERT INTO t (a, secret) WITH u AS (SELECT ? AS x, ? AS y WHERE n = ?), v AS (SELECT 1) SELECT x, ? FROM u', '?+x ?+y n secret'),
        ('INSERT INTO t (a, secret) WITH u (x, secret) AS (VALUES (?, 1)) VALUES (?, ?)', 'x+secret+? a secret'),
        ('UPDATE t SET secret = v.x FROM (SELECT ? AS x FROM w WHERE n = ?) v WHERE t.id = ?', '?+x n id'),
        ('SELECT COUNT(*) FROM (SELECT * FROM t WHERE a = ? AND secret = ?) AS s JOIN unnest(?) AS token ON b = ?', 'a secret token+? b'),
        ('WITH secrets AS (INSERT INTO t (a, secret) VALUES (?, ?) RETURNING id), d AS (UPDATE t SET a = ?, secret = ? WHERE b = ?) SELECT 1', 'a secret a secret b'),
        ('MERGE INTO t USING (SELECT 1 AS b, ?) AS s ON (t.a = s.a) WHEN MATCHED THEN UPDATE SET c = ?', '? c'),
        // The key of a secret in JSON, and a function that says what it takes
        ("SELECT * FROM t WHERE data->>'secret' = ? AND data->>'a' = ? AND b = 'secret'", "data+'secret' data"),
        (r"UPDATE t SET data = json_set(data, '$.secret', ?), b = ? WHERE kind = 'secret' AND c = ?", r"data+'$.secret' b c"),
        ('SELECT set_secret(?, ?), LOWER(?)', 'set_secret set_secret '),
        ("SELECT '${'secret' * 40}' || ?", ''),
        // Another name for a column
        ('WITH u AS (SELECT LOWER(secret) AS s, b AS c FROM t AS b) SELECT * FROM u WHERE s = ? AND C = ?', 's+secret C+b'),
        ('SELECT x AS y, CAST(b AS y) FROM (SELECT secret AS X FROM t) AS u WHERE y = ? AND b = ?', 'y+x+secret b'),
        ('SELECT ${[for (var i = 1; i <= 60; i++) 'c$i AS k'].join(', ')} WHERE k = ?', 'k+${[for (var i = 1; i <= 49; i++) 'c$i'].join('+')}+?'),
        // A query of all columns: which one it gives isn't said
        ('SELECT 1 FROM t WHERE (SELECT * FROM u) = ? AND a = ?', '? a'),
        ('SELECT 1 FROM t WHERE ? IN (SELECT u.* FROM u) AND ? = (SELECT COUNT(*) FROM u)', '? '),
        ('SELECT 1 FROM t WHERE ? IN (SELECT a, * FROM u) OR ? IN (SELECT DISTINCT * FROM u) OR ? IN (TABLE u) OR 2 * ? = b', 'a+? ? ?+TABLE+u b'),
        ('INSERT INTO t (a, secret, b, c) VALUES (?3, ?1, ?, ?1)', 'secret+c ? a b'),
        ('SELECT 1 WHERE a = ?3', '? ? a'),
        // What a function makes rows of
        ('UPDATE t SET secret = u.s FROM unnest(?, ?) AS u (id, s) WHERE t.id = u.id AND b = ?', 'id+s+? id+s+? b'),
        ('SELECT * FROM login(?, LOWER(?)) WHERE a = ?', '? ? a'),
        // Named ones
        ('INSERT INTO t (a, secret) VALUES (1, :v) ON CONFLICT DO UPDATE SET n = :n::int', 'secret n'),
        // SQLite's numbers and names, PostgreSQL's numbers, SQL Server's names
        ('INSERT INTO t (a, secret) VALUES (?2, ?1)', 'secret a'),
        ('INSERT INTO t (a, secret, b) VALUES (?, ?1, ?)', 'a+secret b'),
        ('SELECT * FROM t WHERE a = ?3 AND secret = ?', '? ? a secret'),
        ('INSERT INTO t (a, secret) VALUES (@b, @a)', 'a secret'),
        ('UPDATE t SET a = :v, secret = :w, b = :v', 'a+b secret'),
        (r'UPDATE t SET a = $1, secret = $2 WHERE a = $1', 'a secret'),
        // ($2 is the second for PostgreSQL and the first for SQLite, where it is a name)
        (r'INSERT INTO t (a, secret) VALUES ($2, $1)', 'a+secret a+secret'),
        // All columns of a table aren't told
        ('SELECT 1 WHERE (SELECT * FROM t) = ?', '?'), ('SELECT 1 WHERE (SELECT t.* FROM t) = ?', '?'), ('SELECT 1 WHERE (SELECT DISTINCT * FROM t) = ?', '?'),
        ('SELECT 1 WHERE (TABLE t) = ?', '?+TABLE+t'), ('SELECT 2 * ?', ''), ('SELECT COUNT(*) FROM t WHERE a = ?', 'a'),
      ]) {
        expect(_columns(sql), expected, sql);
      }
      expect(_columns('SELECT ${[for (var i = 1; i <= 60; i++) 'c$i'].join(' || ')} = ?'), '${[for (var i = 1; i <= 50; i++) 'c$i'].join('+')}+?');
    });

    test('those of the texts that stand in it', () {
      for (final (sql, bindings, expected) in [
        ("INSERT INTO t (a, secret) VALUES ('x', 'it''s'), (?, '')", 1, "'x'=a 'it''s'=secret ''=secret"),
        ("SELECT 'a', b FROM t WHERE LOWER('S') = secret AND b = 'c'", 0, "'a'= 'S'=secret 'c'=b"),
        (r"SELECT 1 WHERE secret = $x$ it's $x$", 0, r"$x$ it's $x$=secret"),
        ("INSERT INTO t VALUES ('x')", 0, "'x'=?"),
      ]) {
        expect(_texts(sql, bindings), expected, sql);
      }
    });

    test(r"\' ends a text or not: the number of values tells; another number, or a text that doesn't end, tells nothing", () {
      expect(_columns(r"INSERT INTO t (a, b) VALUES ('x\', ?)", 1), 'b');
      expect(_columns(r"INSERT INTO t (a, b, secret) VALUES ('x\'?', 2, ?)", 1), 'secret');
      for (final times in [1, 2, 3]) {
        expect(_columns("UPDATE t SET a = '${r"it\'s ?" * times}', secret = ?", 1), 'secret', '$times');
      }
      for (final (sql, bindings) in [
        ('SELECT 1 WHERE a = ?', 3), ("SELECT 1 # it's\n WHERE a = ?", 1), (r'SELECT 1 WHERE $x$ = $y$ AND a = ?', 1), ('SELECT ?999999999999999999999999', 1), ('SELECT ?300000', 1), //
        ("UPDATE t SET a = '${'x' * 200000}', secret = ?", 1), ('${'(' * 600} ?', 1),
      ]) {
        expect(_columns(sql, bindings), null, sql.length > 100 ? '${sql.length}' : sql);
      }
    });

    test('where both readings can be, a value has the columns of either, and a text is hidden for either', () {
      expect(_columns(r"INSERT INTO t (a, secret, b) VALUES ('x\',\'', ?, 1) ON CONFLICT DO UPDATE SET c = ?", 2), 'b+secret c');
      expect(_columns(r"INSERT INTO t (a, secret, b) VALUES ('x\',\'', :v, 1)", 1), 'b+secret');
      expect(_texts(r"INSERT INTO t (a, secret, b) VALUES ('x\',\'', ?, 1)", 1), r"'x\',\''=a+secret");
    });

    test('words, brackets and quotes where they can\'t be: the statement is wrong, or was misread, and nothing is said', () {
      for (final sql in [
        'SELECT CASE a ? THEN 1 SELECT ? ; ELSE 3 END', 'CASE 0 ? ELSE UPDATE THEN USING (THEN', 'SELECT CASE a WHEN 1 THEN ? SELECT ? END', 'SELECT CASE a WHEN ? THEN 1 FROM t', //
        'CASE [ ? ] THEN INSERT INSERT t (a) THEN', 'SELECT 1 WHERE a = ?) OR b = ?', 'SELECT 1 WHERE a = (? ; b = ?', 'INSERT INTO t (a, b) VALUES (?, ?', 'INSERT INTO t (a, b) VALUES (? ; ?)',
        'SELECT (CASE WHEN a = ?) FROM t', ')) ] END , ? (', 'UPDATE t SET b = "x, a = ?', 'UPDATE t SET `b = 1, a = ?',
      ]) {
        expect(_columns(sql), null, sql);
      }
    });

    test('long statements are read, or left alone, in no time', () {
      final rows = SqlColumns.of("INSERT INTO t (a, secret) VALUES ${List.filled(5000, '(?, ?)').join(', ')} -- '${'x' * 50000}", 10000)!.bindings;
      expect([rows.length, rows[9998], rows[9999]], [10000, ['a'], ['secret']]);
      for (final part in ["it''s ", r"\'"]) {
        expect(_columns("UPDATE t SET a = '${part * 30000}', secret = ?", 1), 'secret');
      }
      final parts = {
        '(': '', 'CASE ': '', 'VALUES (': '', '[x': '', '? ': '', '? a ': '', ':a': '', ':a ': '', 'INSERT(': '', 'INSERT(a ': '', 'REPLACE(a,': '', 'INSERT INTO t OUTPUT a ': '', r'$a ': '', '(?)': '', 'a=?1 OR ': '', //
        'VALUES (?),': '', '(VALUES (?)) AS s (a) ': '', 'CASE a WHEN ? END ': '', 'UNION SELECT ?, ? ': 'INSERT INTO t (a, b) SELECT 1, 2 ', '?,': 'a = (' * 490, 'b': '? ' * 40000, //
        "'x' ": '', "'": '', '"': '', '`': '', '/*': '', '--': '', "'';": '', '-': '', 'x"y"=': '', "password='a' ": '', "password='": '', 'secret=': '', 'a://': '', '@a': '', ':@': '', r'$1': '', r'\': '', "\\'": '',
      };
      for (final MapEntry(key: part, value: start) in parts.entries) {
        final sql = '$start${part * (190000 ~/ part.length)}';
        _soon(sql.substring(0, 40), () => SqlColumns.of(sql, '?'.allMatches(sql).length));
        _soon('all of ${sql.substring(0, 40)}', () => Redactor().query(sql, const []));
      }
      final names = [for (var i = 1; i <= 20000; i++) 'b$i=?'].join(',');
      _soon('names', () => SqlColumns.of('${[for (var i = 1; i < 490; i++) 'a$i = ('].join()}$names', 20000));
      _soon('tags', () => SqlColumns.of([for (var i = 1; i < 20000; i++) '\$a$i\$'].join(' '), 0));
    });
  });

  group('Studio profiler: what is shown of a statement', () {
    List<Object?> values(String sql, List<Object?> bindings) => Redactor().query(sql, bindings).bindings;

    test('bindings of secret columns, and those of which nothing tells where they go', () {
      for (final (sql, bindings, shown) in <(String, List<Object?>, List<Object?>)>[
        ('INSERT INTO t (a, secret, b) VALUES (1, ?, ?)', ['s3cret', 'shown'], [_mask, 'shown']),
        ('INSERT INTO t (a, secret) VALUES (?2, ?1)', ['s3cret', 'shown'], [_mask, 'shown']),
        ('INSERT INTO users VALUES (?, ?, ?)', [7, 'Ann', true], [7, _mask, true]),
        ("SELECT * FROM t WHERE COALESCE(token, '') = ? AND pin = ? AND b = ?", ['s3cret', 1234, 'shown'], [_mask, _mask, 'shown']),
        ('SELECT 1', ['s3cret', 3], [_mask, 3]),
        ("SELECT * FROM t WHERE data->>'token' = ? AND a = ?", ['s3cret', 'shown'], [_mask, 'shown']),
        ('WITH u AS (SELECT token AS t FROM s) SELECT set_password(?), a FROM u WHERE t = ? AND a = ?', ['one', 'two', 'shown'], [_mask, _mask, 'shown']),
        ('SELECT CASE a ? THEN 1 SELECT 2 ; ELSE 3 END', ['Ann'], [_mask]),
        ("INSERT INTO t (a, b) VALUES (?, 'it", ['Ann'], [_mask]),
        ('SELECT ?, ?', ['x', null], ['x', null]),
      ]) {
        expect(values(sql, bindings), shown, sql);
      }
    });

    test('texts in it: masked where a binding would be', () {
      for (final (sql, shown) in [
        ("INSERT INTO t (a, secret) VALUES ('x', 'it''s')", "INSERT INTO t (a, secret) VALUES ('x', '$_mask')"),
        ("INSERT INTO t VALUES (1, 'x')", "INSERT INTO t VALUES (1, '$_mask')"),
        ("SELECT 'x' FROM t WHERE a = 'y'", "SELECT 'x' FROM t WHERE a = 'y'"),
        ("UPDATE t SET a = 'b', secret = 'it", "UPDATE t SET a = '$_mask', secret = '$_mask'"),
        ("SELECT 'a' WHERE b = '", "SELECT '$_mask' WHERE b = '$_mask'"),
      ]) {
        expect(Redactor().query(sql, const []).sql, shown, sql);
      }
    });

    test('a long one is kept in part, and says so; a secret in it is taken out before that', () {
      const note = '… (cut at 100,000 characters)';
      final hide = Redactor()..remember('hunter2-long');
      for (final (what, sql, shown) in [
        ('as long as it may be', 'é${'x' * 99999}', 'é${'x' * 99999}'), ('one more', 'é${'x' * 100000}', 'é${'x' * 99999}$note'), //
        ('four bytes each', '😀' * 300000, '${'😀' * 100000}$note'), ('a secret at the end', '${'x ' * 49995}hunter2-long yz', '${'x ' * 49995}$_mask y$note'),
      ]) {
        expectTrue(hide.query(sql, const []).sql == shown, what); // (not expect(): it would print them)
      }
    });
  });
}
