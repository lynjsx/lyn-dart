/// Which columns each value of a statement goes to or is compared with, for the profiler: a password has no name in
/// `INSERT INTO users (id, name, password) VALUES (1, ?, ?)`, but its column has one.
///
/// It reads the statement's words, not its grammar. A value belongs to every column of its expression, on both sides of the
/// `=` (`COALESCE(token, '') = ?`), and to all those of a comparison of several (`(token, id) = (?, ?)`). Where it can't
/// tell, it says so ([SqlColumns.unknown]), and the value is treated as one that could be a secret.
///
/// (The same reader as lyn-php's SqlPlaceholders, which also reads the texts in the statement here.)
library;

/// A text in a statement, from [start] to [end], with its [columns].
typedef SqlText = ({int start, int end, List<String> columns});

/// What was found: the columns of each binding, in their order, and the texts that stand in the statement.
typedef SqlValues = ({List<List<String>> bindings, List<SqlText> texts});

/// What it doesn't read: more brackets in one another, or higher numbers.
class _TooMuch implements Exception {}

class _Expression {
  /// Its columns, and which bracket in it each is from (0: none, it is its own; -1: several).
  final Map<String, int> names;

  /// The expression that its bracket is a part of, and that bracket's number.
  final int? inside;
  final int bracket;

  /// What it takes over from there: all columns, or those from other brackets only.
  final bool seesAll;
  _Expression(this.names, this.inside, this.bracket, {required this.seesAll});
}

/// What is read of an expression so far; the number is the expression's, if it has one.
typedef _Part = ({Map<String, int> names, List<int> places, int? at});

/// An open bracket, or the statement itself, with the expression in it that is read now.
class _Open {
  /// What opened it: `(`, `[`, `CASE`, `VALUES`.
  final String by;
  final int number;

  /// The expression it is a part of.
  int? inside;

  /// The word before the tables of a query (`FROM`), when it is one of them.
  String? source;

  /// Whether it is a query, whose commas end an expression.
  bool isQuery;

  /// The columns whose values it stands for.
  final Map<String, int> given = {};

  /// The columns that the SELECT in it is stored in.
  _Row? into;

  /// The columns of a row's values, and which of them comes now.
  _Row? row;
  int item = 0;

  /// The expression that the WHENs of `CASE a WHEN …` are compared with. Null in a CASE without one.
  _Part? kept;

  Map<String, int> names = {};
  List<int> places = [];
  int? at;

  /// Whether the next AND is BETWEEN's.
  bool isBetween = false;

  /// Whether its columns are among [given].
  bool gives;
  String? tables;

  /// Whether a SELECT can follow.
  bool isFresh;

  _Open(this.by, this.number, {this.inside, this.source, required this.isQuery, this.into, this.row})
      : gives = by == '(' || by == '[',
        isFresh = by == '(';
}

/// The columns of a row by their place. Those of `(VALUES (?, ?)) AS source (id, token)` are told after it.
class _Row {
  Map<int, String> columns;
  final int? later;
  _Row(this.columns, [this.later]);
}

enum _Is { text, quoted, word, named, mark, rest }

class SqlColumns {
  /// Stands for a column whose name the statement doesn't tell, as in `INSERT INTO users VALUES (?, ?)`.
  static const String unknown = '?';

  /// Longer statements aren't read: a request must not wait for its profile.
  static const int _longest = 200000;

  /// Nor are those with more brackets in one another.
  static const int _deepest = 500;

  /// A longer text isn't looked at for the name of a secret.
  static const int _longestName = 200;

  /// An expression with more columns than this has [unknown] for the rest.
  static const int _most = 50;

  /// Words that aren't columns. Those with a value begin another expression: 'any' anywhere; 'query' only as a part of a
  /// query, not in `EXTRACT(YEAR FROM token)`; 'tables' as that, and what follows is where the rows come from.
  static final Map<String, String> _words = {
    for (final w in ('AND OR WHERE ON HAVING SELECT LIMIT OFFSET FETCH ORDER GROUP PARTITION RETURNING UNION INTERSECT EXCEPT MINUS UPDATE DELETE '
            'VALUES WHEN THEN ELSE').split(' '))
      w: 'any',
    'SET': 'query', 'WINDOW': 'query', 'FROM': 'tables', 'JOIN': 'tables', 'USING': 'tables', 'WITH': 'tables', //
    for (final w in ('LIKE ILIKE IN BETWEEN IS REGEXP RLIKE GLOB MATCH SIMILAR NOT NULL ALL ANY SOME DISTINCT AS TO BINARY TRUE FALSE DEFAULT ESCAPE '
            'COLLATE BY FOR ASC DESC ARRAY ROW RECURSIVE END').split(' '))
      w: '',
  };

  /// The words between INSERT and the table.
  static const _beforeTable = {'OR', 'REPLACE', 'IGNORE', 'ROLLBACK', 'ABORT', 'FAIL', 'LOW_PRIORITY', 'HIGH_PRIORITY', 'DELAYED', 'INTO'};

  final String _sql;
  final List<_Is> _types = [];
  final List<String> _texts = [];

  /// A word or a sign in capitals; nothing for what stands in quotes.
  final List<String> _signs = [];
  final List<(int, int)> _at = [];

  /// Of each value, in the order of the statement: which bindings it may stand for, from 1. None: a text, of token [_tokens].
  final List<List<int>> _numbers = [];
  final List<int> _tokens = [];
  final Map<String, int> _named = {};
  int _highest = 0;

  /// The expression each value is in.
  final Map<int, int> _places = {};
  final List<_Expression?> _expressions = [];

  /// The expressions that are alike: a statement may have 65,535 placeholders.
  final Map<String, int> _alike = {};
  final List<_Open> _open = [];
  int _brackets = 0;
  final List<Map<int, String>> _later = [];

  /// The columns that another name stands for (`SELECT token AS t`), by that name in capitals.
  final Map<String, Map<String, int>> _aliases = {};

  /// Whether something is where it can't be: a bracket or CASE that ends without a beginning or the other way round, or a
  /// query's word in a CASE.
  bool _isBroken = false;

  /// Whether a name says that its value is a secret.
  final bool Function(String name) _isSecret;

  SqlColumns._(this._sql, this._isSecret);

  /// What belongs to the values of [sql], which has [bindings] of them: a statement with another number was misread, or is
  /// wrong. Null when nothing can be said about any of them. [isSecret] tells which names matter where they aren't a column's:
  /// `data->>'token'`, `set_password(?)`.
  static SqlValues? of(String sql, int bindings, {bool Function(String name) isSecret = _never}) {
    if (sql.length > _longest) return null;
    // Whether \' ends a text depends on the server (it doesn't in MySQL): where both can be, each says something
    final readings = <SqlValues>[];
    for (final escapes in [false, if (sql.contains(r"\'")) true]) {
      try {
        final found = SqlColumns._(sql, isSecret)._read(escapes: escapes);
        if (found != null && found.bindings.length == bindings) readings.add(found);
      } on _TooMuch {
        break;
      }
    }
    return readings.length < 2 ? readings.firstOrNull : _either(readings.first, readings.last);
  }

  static bool _never(String name) => false;

  /// Two readings in one: the columns that a value has in either. Texts that share a place are one, from the start of the
  /// first to the end of the last.
  static SqlValues _either(SqlValues one, SqlValues other) {
    final texts = <SqlText>[];
    for (final t in [...one.texts, ...other.texts]..sort((a, b) => a.start.compareTo(b.start))) {
      if (texts.isEmpty || t.start >= texts.last.end) {
        texts.add(t);
      } else {
        final last = texts.removeLast();
        texts.add((start: last.start, end: t.end > last.end ? t.end : last.end, columns: {...last.columns, ...t.columns}.toList()));
      }
    }
    return (bindings: [for (final (i, columns) in one.bindings.indexed) {...columns, ...other.bindings[i]}.toList()], texts: texts);
  }

  SqlValues? _read({required bool escapes}) {
    if (!_tokenize(escapes: escapes)) return null;
    _push('');
    for (var i = 0; i < _types.length; i++) {
      i = _token(i);
    }
    if (_isBroken || _open.length > 1) return null;
    _endOfExpression();
    return _result();
  }

  // ---- Words ----

  static bool _isDigit(int c) => c >= 48 && c <= 57;
  static bool _isLetter(int c) => c >= 97 && c <= 122 || c >= 65 && c <= 90 || c == 95;
  static bool _isPlain(int c) => _isLetter(c) || _isDigit(c);

  int _char(int i) => i < _sql.length ? _sql.codeUnitAt(i) : -1;

  void _add(_Is type, int start, int end, [String? text]) {
    final said = text ?? _sql.substring(start, end);
    _types.add(type);
    _texts.add(said);
    _signs.add(switch (type) { _Is.word => said.toUpperCase(), _Is.rest => said, _ => '' });
    _at.add((start, end));
  }

  /// False for a text that doesn't end: it began somewhere else than it looks.
  bool _tokenize({required bool escapes}) {
    final sql = _sql, length = _sql.length;
    int whileIn(int i, bool Function(int c) fits) {
      while (i < length && fits(sql.codeUnitAt(i))) {
        i++;
      }
      return i;
    }

    /// The end of what is quoted from [i] on, where the sign twice is the sign itself; -1 when there is none.
    int quoted(int i, String sign, {bool escapes = false}) {
      for (i++; i < length; i++) {
        if (escapes && sql[i] == r'\') {
          i++;
        } else if (sql[i] == sign) {
          if (i + 1 < length && sql[i + 1] == sign) {
            i++;
          } else {
            return i + 1;
          }
        }
      }
      return -1;
    }

    for (var i = 0; i < length;) {
      final c = sql.codeUnitAt(i), next = _char(i + 1);
      final sign = String.fromCharCode(c);
      var end = i + 1;
      if (c <= 32) {
        // white space
      } else if (sign == '-' && next == 45) {
        final line = sql.indexOf('\n', i);
        end = line < 0 ? length : line;
      } else if (sign == '/' && next == 42) {
        final close = sql.indexOf('*/', i + 2);
        end = close < 0 ? length : close + 2;
      } else if (sign == "'") {
        end = quoted(i, "'", escapes: escapes);
        if (end < 0) return false;
        _add(_Is.text, i, end, end - i > _longestName ? '' : null);
      } else if (sign == '"' || sign == '`') {
        end = quoted(i, sign);
        if (end < 0) return false;
        _add(_Is.quoted, i, end, sql.substring(i + 1, end - 1).replaceAll('$sign$sign', sign));
      } else if (sign == '[') {
        var close = i + 1;
        while (close < length && close - i <= 512 && !const {93, 63, 58, 39, 44}.contains(sql.codeUnitAt(close))) {
          close++;
        }
        final isName = close > i + 1 && _char(close) == 93;
        end = isName ? close + 1 : i + 1;
        isName ? _add(_Is.quoted, i, end, sql.substring(i + 1, close)) : _add(_Is.rest, i, end);
      } else if (_isLetter(c) || c >= 128) {
        end = whileIn(i, (c) => _isPlain(c) || c == 36 || c == 35 || c >= 128);
        _add(_Is.word, i, end);
      } else if (_isDigit(c)) {
        end = whileIn(i, (c) => _isPlain(c) || c == 46);
        _add(_Is.rest, i, end);
      } else if (sign == '?') {
        end = next == 63 ? i + 2 : whileIn(i + 1, _isDigit);
        _add(next == 63 ? _Is.rest : _Is.mark, i, end);
      } else if (sign == r'$' && (next == 36 || _isLetter(next) || _isDigit(next))) {
        end = whileIn(i + 1, _isPlain);
        if (_char(end) == 36 && !_isDigit(next)) {
          // PostgreSQL's $tag$ … $tag$
          final tag = sql.substring(i, end + 1);
          final close = sql.indexOf(tag, end + 1);
          if (close < 0) return false;
          end = close + tag.length;
          _add(_Is.text, i, end, end - i > _longestName ? '' : null);
        } else {
          _add(_isDigit(next) ? _Is.mark : _Is.named, i, end);
        }
      } else if (sign == ':' && next == 58) {
        end = i + 2;
        _add(_Is.rest, i, end);
      } else if ((sign == ':' || sign == '@') && _isLetter(next)) {
        end = whileIn(i + 1, _isPlain);
        _add(_Is.named, i, end);
      } else {
        _add(_Is.rest, i, end);
      }
      i = end;
    }
    return true;
  }

  /// Whether token [i] is this word or sign (not in quotes).
  bool _is(int i, String sign) => i >= 0 && i < _signs.length && _signs[i] == sign;

  // ---- What belongs together ----

  _Open get _top => _open.last;

  /// Reads token [i] and returns the last one that was read with it.
  int _token(int i) {
    final top = _top, type = _types[i], text = _texts[i];
    switch (type) {
      case _Is.named || _Is.mark:
        top.places.add(_numbers.length);
        _numbers.add(type == _Is.named ? [_named[text] ??= ++_highest] : _numbered(text));
        _tokens.add(i);
      case _Is.text:
        top.places.add(_numbers.length);
        _numbers.add(const []);
        _tokens.add(i);
        // The key of a secret in JSON: data->>'token' = ?, json_set(data, '$.token', ?)
        if (_isSecret(text)) _name(top.names, text, 0);
      case _Is.quoted || _Is.word:
        return _word(i, _signs[i]);
      case _Is.rest:
        if (text == '(' || text == '[') {
          _push(text);
        } else if (text == ')' || (text == ']' && top.by == '[')) {
          if (_open.length == 1) _isBroken = true;
          _pop();
        } else if (text == ',' && top.isQuery) {
          _endOfExpression();
          top.item++;
        } else if (text == ';') {
          if (_open.length > 1) _isBroken = true;
          _clause('');
          top.into = null;
        } else if (text == '*' && const ['.', ',', 'SELECT', 'DISTINCT', 'ALL'].any((before) => _is(i - 1, before))) {
          _name(top.names, unknown, 0); // (SELECT * FROM t) = ?
          if (top.row != null) top.row = _Row(const {}); // SELECT u.*, ?: how many columns come before it isn't known
        }
    }
    return i;
  }

  /// The binding of `?`, one more than the highest before it, and of `?2` and `$2`. (For SQLite `$2` is a name, which gets
  /// the next number: it may be either.)
  List<int> _numbered(String mark) {
    if (mark.length == 1) return [++_highest];
    final number = int.tryParse(mark.substring(1)) ?? _longest + 1;
    if (number > _longest) throw _TooMuch();
    final asName = mark[0] == r'$' ? _named[mark] ??= _named.length + 1 : number;
    if (number > _highest) _highest = number;
    return asName == number ? [number] : [number, asName];
  }

  int _word(int i, String word) {
    final top = _top, isQuoted = _types[i] == _Is.quoted;
    final does = isQuoted ? null : _words[word];
    if (word == 'INSERT' || word == 'REPLACE') return _insert(i);
    if (word == 'VALUES' && (_is(i + 1, '(') || _is(i + 1, 'ROW'))) return _values(i);
    if (word == 'CASE') {
      _push('CASE');
      // CASE a WHEN …: what a is compared with is one expression with it
      _top.kept = _is(i + 1, 'WHEN') ? null : (names: {}, places: [], at: null);
    } else if (word == 'END' && top.by == 'CASE') {
      _pop();
    } else if (does == null || does == '') {
      top.isBetween = top.isBetween || word == 'BETWEEN';
      if (word == 'TABLE' && _is(i - 1, '(')) _name(top.names, unknown, 0); // (TABLE t) = ?
      // (a name before a bracket is a function's, one before a dot a table's, one after :: a type's)
      if (does == null && !_is(i + 1, '(') && !_is(i + 1, '.') && !_is(i - 1, '::')) {
        if (top.isQuery && top.tables == null && top.names.isNotEmpty && _is(i - 1, 'AS')) {
          final its = _aliases[_texts[i].toUpperCase()] ??= {};
          for (final name in top.names.keys) {
            _name(its, name, 0);
          }
        }
        _name(top.names, _texts[i], 0);
        top.isFresh = false;
      } else if (does == null && _is(i + 1, '(') && _isSecret(_texts[i])) {
        _name(top.names, _texts[i], 0); // set_password(?, ?)
      }
    } else if (word == 'AND' && top.isBetween) {
      top.isBetween = false; // BETWEEN ? AND ?
    } else if (top.by == 'CASE' && (word == 'WHEN' || word == 'THEN' || word == 'ELSE')) {
      _when(word);
    } else if (word == 'AND' || word == 'OR') {
      _endOfExpression();
    } else if ((does == 'any' || top.isQuery) &&
            !((word == 'FROM' || word == 'ON') && _is(i - 1, 'DISTINCT')) &&
            (word != 'WITH' || (top.names.isEmpty && top.places.isEmpty)) ||
        (word == 'WITH' && top.isFresh)) {
      _clause(word);
    }
    return i;
  }

  /// What begins with one of a query's words.
  void _clause(String word) {
    _endOfExpression();
    final top = _top;
    if (top.by == 'CASE') _isBroken = true;
    top
      ..isQuery = top.isQuery || const {'SELECT', 'WITH', 'UPDATE', 'DELETE', 'VALUES'}.contains(word)
      ..gives = word == 'SELECT' || word == 'VALUES' || !top.isQuery
      ..row = word == 'SELECT' ? top.into : null
      ..item = 0
      ..tables = _words[word] == 'tables' ? word : null
      ..isFresh = const {'UNION', 'INTERSECT', 'EXCEPT', 'MINUS'}.contains(word);
  }

  /// CASE [a] WHEN … THEN … ELSE …: its value is one after THEN or ELSE, the others are only looked at.
  void _when(String word) {
    final top = _top, kept = top.kept;
    final isKept = kept != null && !_isNothing(kept);
    if (kept == null) {
      _endOfExpression();
    } else if (word == 'WHEN' && isKept) {
      _endOfExpression();
      _goOnWith(top, kept);
      top.kept = (names: {}, places: [], at: null);
    } else if (word != 'WHEN' && !top.gives) {
      top.kept = (names: top.names, places: top.places, at: top.at);
      _goOnWith(top, (names: {}, places: [], at: null));
    } else if (word != 'WHEN') {
      _endOfExpression();
    }
    top.gives = word != 'WHEN';
  }

  static bool _isNothing(_Part part) => part.names.isEmpty && part.places.isEmpty && part.at == null;

  static void _goOnWith(_Open top, _Part part) => top
    ..names = part.names
    ..places = part.places
    ..at = part.at;

  static void _name(Map<String, int> names, String name, int bracket) {
    final known = names.containsKey(name) || names.length < _most ? name : unknown;
    names[known] = (names[known] ?? bracket) == bracket ? bracket : -1;
  }

  void _push(String by, [_Row? row]) {
    if (_open.length > _deepest) throw _TooMuch();
    if (_open.isEmpty) return _open.add(_Open(by, ++_brackets, isQuery: true));
    final top = _top;
    _open.add(_Open(
      by,
      ++_brackets,
      inside: top.at ??= _expression(null),
      source: top.tables ?? (top.isQuery && row == null ? null : top.source),
      isQuery: row != null,
      into: by == '(' && top.isFresh ? top.into : null,
      row: row,
    ));
  }

  int _expression(_Expression? expression) {
    _expressions.add(expression);
    return _expressions.length - 1;
  }

  void _pop() {
    if (_open.length < 2) return;
    _endOfExpression();
    final closed = _top, kept = closed.kept;
    if (kept != null && !_isNothing(kept)) {
      _goOnWith(closed, kept);
      closed.gives = false;
      _endOfExpression();
    }
    _open.removeLast();
    for (final name in closed.given.keys) {
      _name(_top.names, name, closed.number); // LOWER(token) = ?
    }
    _top.isFresh = false;
  }

  void _endOfExpression() {
    final top = _top, row = top.row;
    if (top.gives) {
      for (final name in top.names.keys) {
        _name(top.given, name, 0);
      }
    }
    if (top.places.isNotEmpty || top.at != null) {
      var names = top.names;
      if (top.tables != null && top.at != null) _name(names, unknown, 0); // FROM unnest(?, ?) AS new (id, t)
      // A value of a query that is one of the tables of another: where that puts it isn't followed. MERGE's USING calls
      // its values what the table does
      final isValue = top.source != null && top.isQuery && (row != null || top.gives);
      if (isValue && (top.source != 'USING' || names.isEmpty && row == null)) names = {unknown: 0, ...names};
      if (row != null) {
        names = {row.later != null ? '\u0000${row.later} ${top.item}' : row.columns[top.item] ?? unknown: 0, ...names};
      }
      final inside = top.source != null && top.isQuery && !isValue ? null : top.inside;
      final bracket = top.given.isEmpty && top.by != 'CASE' ? 0 : top.number;
      _Expression made() => _Expression(names, inside, bracket, seesAll: !isValue);
      if (top.at != null) {
        _expressions[top.at!] = made();
      } else {
        top.at = _alike['$inside $bracket $isValue\u0000${names.keys.join('\u0000')}'] ??= _expression(made());
      }
      for (final place in top.places) {
        _places[place] = top.at!;
      }
    }
    top
      ..names = {}
      ..places = []
      ..at = null
      ..isBetween = false
      ..isFresh = false;
  }

  SqlValues _result() {
    final around = <Map<String, int>>[], columns = <List<String>>[];
    final alike = <String, Map<String, int>>{};
    for (final e in _expressions) {
      if (e == null) throw _TooMuch(); // (none is left without its columns)
      final inside = e.inside;
      if (inside == null) {
        around.add(const {});
      } else {
        // (what a bracket is in has a lower number, so it is known by now)
        final outer = _expressions[inside]!.names;
        final bracket = outer.containsValue(e.bracket) ? e.bracket : 0;
        around.add(alike['$inside $bracket ${e.seesAll}'] ??= _around(around[inside], outer, bracket, seesAll: e.seesAll));
      }
      columns.add(_told([...around.last.keys, ...e.names.keys]));
    }
    final bindings = List<Set<String>?>.filled(_highest, null);
    final texts = <SqlText>[];
    for (final (place, numbers) in _numbers.indexed) {
      final its = columns[_places[place]!];
      if (numbers.isEmpty) {
        final (start, end) = _at[_tokens[place]];
        texts.add((start: start, end: end, columns: its));
      }
      for (final n in numbers) {
        if (n <= _highest) (bindings[n - 1] ??= {}).addAll(its); // (a number may stand in thousands of places)
      }
    }
    return (bindings: [for (final all in bindings) all?.toList() ?? const [unknown]], texts: texts);
  }

  /// The columns that an expression has from those around it: without what they have from its own bracket. In
  /// `(a = ? OR token = ?)` the first value isn't the token.
  static Map<String, int> _around(Map<String, int> around, Map<String, int> names, int bracket, {required bool seesAll}) {
    final all = {...around};
    names.forEach((name, from) {
      if ((bracket == 0 || from != bracket) && (seesAll || from != 0)) _name(all, name, 0);
    });
    return all;
  }

  static final RegExp _isLater = RegExp(r'^\u0000(\d+) (\d+)$');

  /// The names, each once, and those that came after the rows in their place.
  /// Then those that they are another name for.
  List<String> _told(List<String> names) {
    final told = <String, int>{
      for (final name in names)
        if (_isLater.firstMatch(name) case final m?) _later[int.parse(m[1]!)][int.parse(m[2]!)] ?? unknown: 0 else name: 0,
    };
    if (_aliases.isEmpty) return told.keys.toList();
    final all = told.keys.toList();
    for (var i = 0; i < all.length; i++) {
      for (final name in _aliases[all[i].toUpperCase()]?.keys ?? const <String>[]) {
        if (told.containsKey(name)) continue;
        final before = told.length;
        _name(told, name, 0);
        if (told.length > before) all.add(told.keys.last);
      }
    }
    return all;
  }

  // ---- Rows of values ----

  /// INSERT [OR …|IGNORE] INTO table [AS alias] [(columns)], then VALUES (…), (…), or SELECT …, or SET column = …
  int _insert(int at) {
    var i = at + 1;
    if (_is(i, '(')) {
      // Either MERGE's INSERT (columns) VALUES (…), or the function INSERT(…) or REPLACE(…)
      final names = _names(i);
      return names != null && _is(names.end, 'VALUES') ? _rows(names.end + 1, _Row(names.columns)) : at;
    }
    while (i < _signs.length && _beforeTable.contains(_signs[i])) {
      i++;
    }
    for (i++; _is(i, '.'); i += 2) {} // schema.table
    if (_is(i, 'AS')) i += 2;
    final names = _names(i);
    if (names != null) i = names.end;
    final row = _Row(names?.columns ?? const {});
    final top = _top
      ..isQuery = true
      // (WITH x AS (INSERT …): the values are stored, whatever x is used for)
      ..source = null
      ..inside = null;
    // What may come first: OUTPUT (SQL Server), OVERRIDING … VALUE (PostgreSQL)
    while (i < _signs.length && !_is(i + 1, '(') && !const {'VALUES', 'SELECT', 'SET', 'WITH', '('}.contains(_signs[i])) {
      i++;
    }
    if (_is(i, 'VALUES') || _is(i, 'VALUE')) return _rows(i + 1, row); // (MySQL has both)
    _clause('');
    top
      ..isFresh = true
      ..into = row;
    return i - 1;
  }

  /// Rows of values from token [i] on; returns the last token of them.
  int _rows(int i, _Row row) {
    _clause('VALUES');
    final depth = _open.length;
    while (true) {
      if (_is(i, 'ROW')) i++;
      if (!_is(i, '(')) return i - 1;
      _push('VALUES', row);
      for (i++; i < _types.length && !(_is(i, ')') && _open.length == depth + 1); i++) {
        i = _token(i);
      }
      if (i >= _types.length) _isBroken = true;
      _pop();
      if (!_is(i + 1, ',')) return i;
      i += 2;
    }
  }

  /// VALUES that aren't an INSERT's: `(VALUES (?, ?)) AS source (id, token)`, and MySQL's VALUES(column).
  int _values(int i) {
    if (_is(i + 3, ')') && _types[i + 2] != _Is.mark && _types[i + 2] != _Is.named) return i;
    final into = _top.into;
    if (into != null) return _rows(i + 1, into);
    final number = _later.length;
    _later.add(const {});
    final end = _rows(i + 1, _Row(const {}, number));
    if (_is(end + 1, ')')) {
      final names = _names(end + (_is(end + 2, 'AS') ? 4 : 3));
      if (names != null) {
        _later[number] = names.columns;
        _pop();
        return names.end - 1;
      }
    }
    return end;
  }

  /// The names in the bracket at [i], and what comes after it; null when it isn't a list of names.
  ({Map<int, String> columns, int end})? _names(int i) {
    if (!_is(i, '(')) return null;
    final names = <int, String>{};
    var item = 0;
    for (i++; i < _types.length && !_is(i, ')'); i++) {
      if ((_types[i] == _Is.word || _types[i] == _Is.quoted) && !names.containsKey(item)) {
        names[item] = _texts[i];
      } else if (_is(i, ',')) {
        item++;
      } else {
        return null;
      }
    }
    return (columns: names, end: i + 1);
  }
}
