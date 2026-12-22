/// Which column each value of a statement goes to or is compared with, for the profiler: a password has no name in
/// `INSERT INTO users (id, name, password) VALUES (1, ?, ?)`, but its column has one.
library;

/// A placeholder or a literal text of a statement, from [start] to [end], and its [column] if there is one.
class SqlValue {
  final int start;
  final int end;

  /// The binding it stands for, or null for a literal.
  final int? binding;
  String? column;
  SqlValue(this.start, this.end, this.binding);
}

typedef _Token = ({String text, int start, int end, String kind});

abstract final class SqlColumns {
  static final RegExp _token = RegExp(
      r'''(?<skip>\s+|--[^\n]*|/\*[\s\S]*?(?:\*/|$))|(?<text>'(?:[^']|'')*(?:'|$))|"(?<q1>(?:[^"]|"")*)"|`(?<q2>[^`]*)`|\[(?<q3>[^\]]*)\]'''
      r'''|(?<slot>\?\d*|\$\d+)|(?<number>\d[\w.]*)|(?<word>[\p{L}_][\p{L}\p{N}_$]*)|(?<mark><=|>=|<>|!=|==|\|\||::|[\s\S])''',
      unicode: true);
  static const _operators = {'=', '==', '<', '>', '<=', '>=', '<>', '!=', 'LIKE', 'ILIKE', 'IN', 'BETWEEN', 'IS', 'GLOB', 'REGEXP', 'MATCH', 'RLIKE'};

  static List<SqlValue> of(String sql) {
    final tokens = <_Token>[];
    for (final m in _token.allMatches(sql)) {
      String? group(String name) => m.namedGroup(name);
      if (group('skip') != null) continue;
      final quoted = group('q1') ?? group('q2') ?? group('q3');
      final kind = quoted != null
          ? 'name'
          : const ['text', 'slot', 'number', 'word', 'mark'].firstWhere((k) => group(k) != null);
      tokens.add((text: quoted ?? m[0]!, start: m.start, end: m.end, kind: kind));
    }
    final values = <int, SqlValue>{};
    var next = 0;
    for (final (i, t) in tokens.indexed) {
      if (t.kind == 'slot') {
        final number = int.tryParse(t.text.substring(1));
        values[i] = SqlValue(t.start, t.end, number == null ? next++ : number - 1);
      } else if (t.kind == 'text') {
        values[i] = SqlValue(t.start, t.end, null);
      }
    }
    final rowsEnd = _insert(tokens, values);
    for (final MapEntry(key: i, value: v) in values.entries) {
      if (i >= rowsEnd) v.column = _before(tokens, i) ?? _after(tokens, i);
    }
    return values.values.toList();
  }

  static bool _is(_Token t, String word) => t.kind == 'word' && t.text.toUpperCase() == word;

  /// The columns of an INSERT's rows, by the place of each value in its row. Returns where the rows end.
  static int _insert(List<_Token> tokens, Map<int, SqlValue> values) {
    var i = tokens.indexWhere((t) => _is(t, 'INTO'));
    if (i < 0 || !tokens.take(i).any((t) => _is(t, 'INSERT') || _is(t, 'REPLACE'))) return 0;
    while (i < tokens.length && tokens[i].text != '(' && !_is(tokens[i], 'VALUES') && !_is(tokens[i], 'SELECT')) {
      i++;
    }
    final columns = <String>[];
    if (i < tokens.length && tokens[i].text == '(') {
      for (i++; i < tokens.length && tokens[i].text != ')'; i++) {
        if (tokens[i].kind == 'word' || tokens[i].kind == 'name') columns.add(tokens[i].text);
      }
    }
    while (i < tokens.length && !_is(tokens[i], 'VALUES') && !_is(tokens[i], 'SELECT')) {
      i++;
    }
    if (i >= tokens.length) return 0;
    // SELECT ?, ? has its values where it stands, VALUES (?, ?), (?, ?) a level down
    final level = _is(tokens[i], 'SELECT') ? 0 : 1;
    var depth = 0, place = 0;
    for (i++; i < tokens.length; i++) {
      final t = tokens[i];
      if (depth == 0 && (_is(t, 'ON') || _is(t, 'RETURNING') || _is(t, 'FROM') || _is(t, 'AS'))) return i;
      if (t.text == '(' && t.kind == 'mark') {
        depth++;
        if (depth == level) place = 0;
      } else if (t.text == ')' && t.kind == 'mark') {
        depth--;
      } else if (t.text == ',' && t.kind == 'mark' && depth == level) {
        place++;
      } else if (depth >= level && place < columns.length) {
        values[i]?.column = columns[place];
      }
    }
    return i;
  }

  /// The column in `column = ?`, `lower(t.column) LIKE lower(?)`, `column IN (?, ?)`, `column BETWEEN ? AND ?`.
  static String? _before(List<_Token> tokens, int at) {
    var i = at - 1;
    for (; i >= 0; i--) {
      final t = tokens[i];
      if (t.kind == 'mark' && const {'(', ',', '||', '::', '+', '-', '*', '/'}.contains(t.text)) continue;
      if (t.kind == 'slot' || t.kind == 'text' || t.kind == 'number') continue;
      final word = t.text.toUpperCase();
      if (_operators.contains(word) && t.kind != 'name') break;
      if (t.kind == 'word' && word == 'AND') {
        // The second of BETWEEN's
        if (i > 1 && _is(tokens[i - 2], 'BETWEEN')) continue;
        return null;
      }
      if (t.kind == 'word' && tokens[i + 1].text == '(') continue; // a function
      return null;
    }
    for (i--; i >= 0; i--) {
      final t = tokens[i];
      if (_is(t, 'NOT') || t.text == ')') continue;
      return t.kind == 'word' || t.kind == 'name' ? t.text : null;
    }
    return null;
  }

  /// The column in `? = column`.
  static String? _after(List<_Token> tokens, int at) {
    var i = at + 1;
    while (i < tokens.length && tokens[i].text == ')') {
      i++;
    }
    if (i >= tokens.length || !_operators.contains(tokens[i].text.toUpperCase())) return null;
    String? name;
    for (i++; i < tokens.length; i++) {
      final t = tokens[i];
      if (t.kind == 'word' || t.kind == 'name') {
        name = t.text;
        if (i + 1 < tokens.length && (tokens[i + 1].text == '.' || tokens[i + 1].text == '(')) continue;
        return name;
      }
      if (t.text != '(' && t.text != '.') return null;
    }
    return name;
  }
}
