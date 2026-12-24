/// Keeps Lyn Studio's SQL Runner read-only unless "Allow write queries" is on: one statement that starts as a read, no word
/// or function that writes, locks or opens files, and a connection that is read-only while it runs.
///
/// Databases disagree about where comments and quotes end, and a write hides wherever this class and the server disagree,
/// so spellings that could be read two ways are refused instead of guessed.
library;

import '../db/db.dart';

/// A part of a statement: a word, a quoted name, a string, or a mark such as `(`.
typedef _Token = ({String kind, String text});

abstract final class SqlGuard {
  static final Set<String> _words = ('INSERT UPDATE DELETE MERGE UPSERT CREATE DROP ALTER TRUNCATE RENAME ATTACH DETACH VACUUM REINDEX'
          ' ANALYZE ANALYSE GRANT REVOKE INTO COPY CALL EXEC EXECUTE DO LOCK UNLOCK SET RESET LOAD HANDLER PREPARE DEALLOCATE'
          ' LISTEN NOTIFY CHECKPOINT CLUSTER BEGIN COMMIT ROLLBACK SAVEPOINT RELEASE OUTFILE DUMPFILE UESCAPE SHUTDOWN KILL'
          ' DBCC BACKUP RESTORE DENY RECONFIGURE WAITFOR WRITETEXT UPDATETEXT BULK')
      .split(' ')
      .toSet();

  /// Functions that read or write the server's files, change something, wait, or run SQL given as text.
  static final RegExp _functions = RegExp(r'^(?:LOAD_EXTENSION|LOAD_FILE|READFILE|WRITEFILE|EDIT|FTS3_TOKENIZER|LO_.*|LOWRITE|LOREAD|NEXTVAL|SETVAL|LASTVAL'
      r'|SET_CONFIG|SLEEP|BENCHMARK|XP_.*|SP_.*|OPENROWSET|OPENQUERY|OPENDATASOURCE|DBLINK.*|QUERY_TO_XML.*|CURSOR_TO_XML.*|TABLE_TO_XML.*'
      r'|SCHEMA_TO_XML.*|DATABASE_TO_XML.*|GET_LOCK|RELEASE_LOCK|RELEASE_ALL_LOCKS|MASTER_.*_WAIT|SOURCE_POS_WAIT|SYS_EXEC|SYS_EVAL'
      r'|PG_(?:READ_|LS_|FILE_|SLEEP|ADVISORY_|TRY_ADVISORY_|LOGICAL_|REPLICATION_|CREATE_|DROP_|COPY_|BACKUP_|START_BACKUP|STOP_BACKUP'
      r'|STAT_RESET|STAT_FILE|WAL_REPLAY_|LOG_|TERMINATE_|CANCEL_|RELOAD_CONF|ROTATE_LOGFILE|SWITCH_WAL|PROMOTE|NOTIFY|EXPORT_SNAPSHOT).*)$');

  /// These take a table's or an index's name in parentheses; for the others, parentheses set the value.
  static const _pragmasOfATable = {
    'table_info', 'table_xinfo', 'index_list', 'index_info', 'index_xinfo', 'foreign_key_list', 'foreign_key_check', //
    'integrity_check', 'quick_check',
  };
  static const _pragmas = {
    'database_list', 'collation_list', 'compile_options', 'function_list', 'module_list', 'pragma_list', 'table_list', //
    'user_version', 'schema_version', 'application_id', 'page_count', 'page_size', 'freelist_count', 'encoding',
    'journal_mode', 'foreign_keys', 'data_version', 'auto_vacuum', 'cache_size', 'synchronous', 'busy_timeout', 'query_only',
    ..._pragmasOfATable,
  };
  static const _reads = {'SELECT', 'WITH', 'VALUES', 'EXPLAIN', 'SHOW', 'DESCRIBE', 'DESC'};

  /// How long a read may take before SQLite stops it: the dev server answers nobody else meanwhile.
  static Duration limit = const Duration(seconds: 10);

  /// The same for one that writes.
  static Duration writeLimit = const Duration(seconds: 30);

  /// Why [sql] can't run as a read on a [dialect] database (sqlite, mysql, pgsql, sqlsrv), or null when it can.
  static String? problem(String sql, String dialect) {
    final (tokens, unclear) = _tokens(sql, dialect);
    if (unclear != null) return unclear;
    while (tokens.isNotEmpty && tokens.last.text == ';') {
      tokens.removeLast();
    }
    if (tokens.any((t) => t.text == ';')) return 'only one statement at a time';
    final first = tokens.isNotEmpty && tokens[0].kind == 'word' ? tokens[0].text.toUpperCase() : '';
    if (first == 'PRAGMA') return _pragmaProblem(tokens.sublist(1));
    if (!_reads.contains(first)) return 'a read starts with SELECT, WITH, VALUES, EXPLAIN, SHOW, DESCRIBE or PRAGMA';
    for (final (i, token) in tokens.indexed) {
      final upper = (token.kind == 'name' ? token.text.substring(1, token.text.length - 1).trim() : token.text).toUpperCase();
      if (token.kind == 'word' && i > 0 && (first != 'SHOW' || upper == 'INTO')) { // (SHOW CREATE TABLE is a read)
        // Servers read 1.0INTO as 1.0 INTO
        final digit = RegExp('^[0-9]').hasMatch(upper);
        for (var at = 0; at == 0 || (digit && at < upper.length); at++) {
          if (_words.contains(upper.substring(at))) return '${upper.substring(at)} is not for reading';
        }
      }
      final called = i + 1 < tokens.length && tokens[i + 1].text == '(';
      if (called && (token.kind == 'word' || token.kind == 'name') && _functions.hasMatch(upper)) {
        return '$upper() does more than read the database';
      }
    }
    return null;
  }

  /// Runs a statement that [problem] accepted, keeping the first [keep] rows and only counting the rest.
  static ({List<Map<String, dynamic>> rows, int count}) read(String sql, int keep, [String? connection]) =>
      Db.connection(connection).readOnly(sql, keep: keep, limit: limit);

  static String? _pragmaProblem(List<_Token> given) {
    final tokens = given.length > 1 && given[1].text == '.' ? given.sublist(2) : given; // main.
    final name = tokens.isEmpty ? '' : tokens[0].text.toLowerCase();
    if (tokens.isEmpty || tokens[0].kind != 'word' || !_pragmas.contains(name)) return 'PRAGMA $name is not one of those that only read';
    final rest = tokens.sublist(1);
    final ofTable = rest.length == 3 && rest[0].text == '(' && rest[1].kind != 'mark' && rest[2].text == ')' && _pragmasOfATable.contains(name);
    return rest.isEmpty || ofTable ? null : 'PRAGMA $name would set a value';
  }

  static final RegExp _word = RegExp(r'[\w\u0080-\uffff][\w$\u0080-\uffff]*');
  static final RegExp _dollar = RegExp(r'\$(?:[A-Za-z_\u0080-\uffff][\w\u0080-\uffff]*)?\$');
  static final RegExp _oddSpace = RegExp(r'[\p{Z}\u0085]', unicode: true);

  /// [sql] in its parts, without comments; or why it can't be told for sure.
  static (List<_Token>, String?) _tokens(String sql, String dialect) {
    final tokens = <_Token>[];
    (List<_Token>, String?) unclear(String why) => (const [], why);
    if (sql.contains('\u0000')) return unclear('it contains a NUL byte');
    final pgsql = dialect == 'pgsql', mysql = dialect == 'mysql';
    for (var i = 0; i < sql.length;) {
      final char = sql[i];
      if (' \t\n\r\f\v'.contains(char)) {
        i++;
      } else if (sql.startsWith('--', i)) {
        if (mysql && i + 2 < sql.length && !' \t\r\n'.contains(sql[i + 2])) {
          return unclear('a -- comment needs a space after the dashes (MySQL reads --1 as arithmetic)');
        }
        final end = sql.indexOf('\n', i);
        final line = sql.substring(i, end < 0 ? sql.length : end);
        if (line.replaceFirst(RegExp(r'\r+$'), '').contains('\r')) return unclear('a comment contains a carriage return');
        i += line.length;
      } else if (sql.startsWith('/*', i)) {
        final end = sql.indexOf('*/', i + 2);
        // (with the * of the end: /*/*/ is nested to some)
        final comment = end < 0 ? '' : sql.substring(i + 2, end + 1);
        if (end < 0 || comment.contains('/*') || RegExp(r'^(?:!|\+|M!)').hasMatch(comment)) {
          return unclear('a comment is nested, not closed, or one that the server runs (/*! */)');
        }
        i = end + 2;
      } else if (char == '#' && mysql) {
        return unclear('it has a # comment; use -- instead');
      } else if (char == r'$' && pgsql && _dollar.matchAsPrefix(sql, i) != null) {
        return unclear('it has a dollar-quoted string');
      } else if (char == "'" || char == '"' || (char == '`' && !pgsql) || (char == '[' && !pgsql && !mysql)) {
        final close = char == '[' ? ']' : char;
        var end = i;
        while (true) {
          end = sql.indexOf(close, end + 1);
          if (end < 0) return unclear('a quote is not closed');
          if (!sql.startsWith(close, end + 1) || (close == ']' && dialect != 'sqlsrv')) break;
          end++;
        }
        final text = sql.substring(i, end + 1);
        if (dialect != 'sqlite' && char != '[' && text.contains(r'\')) return unclear('a backslash inside quotes can be read two ways');
        tokens.add((kind: char == "'" ? 'string' : 'name', text: text));
        i = end + 1;
      } else {
        final word = _word.matchAsPrefix(sql, i)?[0];
        if (word == null) {
          tokens.add((kind: 'mark', text: char));
          i++;
          continue;
        }
        if (_oddSpace.hasMatch(word)) return unclear('it has a space outside quotes that is not an ordinary one');
        if (pgsql && RegExp(r'^[0-9].*\$').hasMatch(word)) return unclear('it has a dollar-quoted string');
        tokens.add((kind: 'word', text: word));
        i += word.length;
      }
    }
    return (tokens, null);
  }
}
