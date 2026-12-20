/// Parses the Dart of component bodies, handlers and `{...}` into [Node]s.
library;

import 'analyzer.dart';
import 'dart_ast.dart';

/// What the parser doesn't know, and where.
class DartSyntaxException implements Exception {
  final String message;
  final int line;
  const DartSyntaxException(this.message, this.line);
  @override
  String toString() => message;
}

enum _T { ident, number, string, op, end }

class _Token {
  final _T type;
  final int start;
  final int end;
  final String text;
  const _Token(this.type, this.start, this.end, this.text);
}

class DartParser {
  final Src src;
  final List<_Token> _tokens = [];
  int _i = 0;

  DartParser._(this.src, int from, int to) {
    _scan(from, to);
  }

  /// The statements of [src].
  static List<Stmt> statements(Src src) {
    final p = DartParser._(src, 0, src.text.length);
    final out = <Stmt>[];
    while (p._type != _T.end) {
      p._into(out);
    }
    return out;
  }

  /// [src] as one expression.
  static Expr expression(Src src) {
    final p = DartParser._(src, 0, src.text.length);
    final e = p._expr();
    if (p._is(';')) p._i++;
    if (p._type != _T.end) p._fail('Unexpected "${p._text}"');
    return e;
  }

  /// Where the tokens of [src] stand. (Comments aren't any.)
  static Iterable<(int, int)> tokens(Src src) =>
      DartParser._(src, 0, src.text.length)._tokens.where((t) => t.type != _T.end).map((t) => (t.start, t.end));

  // --- tokens --------------------------------------------------------------------------------------------------------

  static const _ops = [
    '...?', '>>>=', '<<=', '>>=', '...', '??=', '?..', '=>', '==', '!=', '<=', '&&', '||', '??', '?.', '..', '+=', '-=',
    '*=', '~/=', '/=', '%=', '&=', '|=', '^=', '++', '--', '~/', '<<',
  ];

  void _scan(int from, int to) {
    final s = src.text;
    var p = from;
    while (true) {
      p = Analyzer.skipWsAndComments(s, p);
      if (p >= to) break;
      final c = s.codeUnitAt(p);
      final ch = s[p];
      if (_identStart(c)) {
        if (ch == 'r' && p + 1 < to && (s[p + 1] == "'" || s[p + 1] == '"')) {
          final end = Analyzer.skipString(s, p + 1);
          _tokens.add(_Token(_T.string, p, end, s.substring(p, end)));
          p = end;
          continue;
        }
        var e = p + 1;
        while (e < to && _identPart(s.codeUnitAt(e))) {
          e++;
        }
        _tokens.add(_Token(_T.ident, p, e, s.substring(p, e)));
        p = e;
        continue;
      }
      if (c >= 48 && c <= 57 || ch == '.' && p + 1 < to && _digit(s.codeUnitAt(p + 1))) {
        final m = RegExp(r'0[xX][0-9a-fA-F_]+|(?:\d[\d_]*)?(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?').matchAsPrefix(s, p)!;
        _tokens.add(_Token(_T.number, p, m.end, m[0]!));
        p = m.end;
        continue;
      }
      if (ch == "'" || ch == '"') {
        final end = Analyzer.skipString(s, p);
        _tokens.add(_Token(_T.string, p, end, s.substring(p, end)));
        p = end;
        continue;
      }
      var op = ch;
      for (final o in _ops) {
        if (s.startsWith(o, p)) {
          op = o;
          break;
        }
      }
      // (`>=` ends no type arguments here: `List<int>= x` isn't written)
      if (ch == '>' && p + 1 < to && s[p + 1] == '=' && (p + 2 >= to || s[p + 2] != '=')) op = '>=';
      _tokens.add(_Token(_T.op, p, p + op.length, op));
      p += op.length;
    }
    _tokens.add(_Token(_T.end, to, to, ''));
  }

  static bool _digit(int c) => c >= 48 && c <= 57;
  static bool _identStart(int c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36;
  static bool _identPart(int c) => _identStart(c) || _digit(c);

  _Token get _tok => _tokens[_i];
  _T get _type => _tok.type;
  String get _text => _tok.text;
  _Token _peek([int n = 1]) => _tokens[_i + n < _tokens.length ? _i + n : _tokens.length - 1];
  int get _last => _i == 0 ? _tok.start : _tokens[_i - 1].end;

  bool _is(String op) => _text == op && (_type == _T.op || _type == _T.ident);
  bool _take(String op) {
    if (!_is(op)) return false;
    _i++;
    return true;
  }

  void _need(String op) {
    if (!_take(op)) _fail(_type == _T.end ? 'Expected "$op" at the end' : 'Expected "$op" before "$_text"');
  }

  Never _fail(String message) => throw DartSyntaxException(message, src.lineOf(_tok.start));

  String _name() {
    if (_type != _T.ident) _fail('Expected a name before "$_text"');
    return _tokens[_i++].text;
  }

  // --- types ---------------------------------------------------------------------------------------------------------

  /// Skips a type at the current token; false (and nowhere) when there is none.
  bool _typeHere() {
    final from = _i;
    if (_is('(')) {
      // A record type
      if (!_skipBalanced('(', ')')) return false;
      _take('?');
    } else {
      if (_type != _T.ident || _keywords.contains(_text)) return false;
      _i++;
      while (_is('.') && _peek().type == _T.ident) {
        _i += 2;
      }
      if (_is('<') && !_typeArgs()) {
        _i = from;
        return false;
      }
      _take('?');
    }
    while (_is('Function') && (_peek().text == '(' || _peek().text == '<')) {
      _i++;
      if (_is('<')) _typeArgs();
      if (!_skipBalanced('(', ')')) {
        _i = from;
        return false;
      }
      _take('?');
    }
    return true;
  }

  /// The type of an `is` or `as`: a `?` after it can also be that of a ?:
  String _testedType() {
    final at = _tok.start;
    if (!_typeHere()) _fail('Expected a type before "$_text"');
    if (_tokens[_i - 1].text == '?' &&
        (_type != _T.op || !const {')', ',', ';', ']', '}', '&&', '||', '?', ':', '==', '!=', '??', '>'}.contains(_text)) &&
        _type != _T.end) {
      _i--;
    }
    return src.text.substring(at, _last);
  }

  bool _typeArgs() {
    final from = _i;
    if (!_take('<')) return false;
    while (true) {
      if (!_typeHere()) {
        _i = from;
        return false;
      }
      if (_take(',')) continue;
      if (_take('>')) return true;
      _i = from;
      return false;
    }
  }

  bool _skipBalanced(String open, String close) {
    final from = _i;
    var depth = 0;
    while (_type != _T.end) {
      if (_is(open)) depth++;
      if (_is(close)) {
        depth--;
        if (depth == 0) {
          _i++;
          return true;
        }
      }
      _i++;
    }
    _i = from;
    return false;
  }

  static const _keywords = {
    'if', 'else', 'for', 'while', 'do', 'switch', 'case', 'default', 'return', 'break', 'continue', 'try', 'catch',
    'finally', 'throw', 'new', 'const', 'final', 'var', 'in', 'is', 'as', 'await', 'null', 'true', 'false', 'this',
    'super', 'assert', 'rethrow', 'when', 'yield',
  };

  // --- statements ----------------------------------------------------------------------------------------------------

  void _into(List<Stmt> out) {
    if (_take(';')) return;
    out.add(_stmt());
  }

  List<Stmt> _block() {
    _need('{');
    final out = <Stmt>[];
    while (!_is('}')) {
      if (_type == _T.end) _fail('Expected "}" at the end');
      _into(out);
    }
    _i++;
    return out;
  }

  /// The body of an if or a loop.
  List<Stmt> _branch() {
    if (_is('{')) return _block();
    if (_take(';')) return const [];
    return [_stmt()..braceless = true];
  }

  void _semicolon() {
    if (!_take(';') && _type != _T.end && !_is('}')) _fail('Expected ";" before "$_text"');
  }

  Stmt _stmt() {
    final from = _tok.start;
    if (_is('{')) return Block(src, from, 0, _block())..end = _last;
    if (_type == _T.ident) {
      switch (_text) {
        case 'if':
          return _if(from);
        case 'return':
          _i++;
          final value = _is(';') || _is('}') || _type == _T.end ? null : _expr();
          _semicolon();
          return Return(src, from, _last, value);
        case 'for':
        case 'while':
        case 'do':
          return _loop(from);
        case 'await':
          if (_peek().text == 'for') _fail('"await for" can\'t be used here');
        case 'switch':
          if (_peek().text == '(') return _switch(from);
        case 'try':
          if (_peek().text == '{') return _try(from);
        case 'break':
        case 'continue':
          final word = _tokens[_i++].text;
          final label = _type == _T.ident;
          if (label) _i++;
          _semicolon();
          return Jump(src, from, _last, word, word == 'break' && !label);
        case 'rethrow':
          _i++;
          _semicolon();
          return ExprStmt(src, from, _last, Throw(src, from, _last, Lit(src, from, _last, null)));
        case 'assert':
          if (_peek().text == '(') {
            _i++;
            _skipBalanced('(', ')');
            _semicolon();
            return Block(src, from, _last, const []);
          }
      }
      final decl = _declaration(from);
      if (decl != null) return decl;
    }
    final e = _expr();
    _semicolon();
    return ExprStmt(src, from, _last, e);
  }

  Stmt? _declaration(int from) {
    final at = _i;
    final modifiers = <String>{};
    // (`late` is a name too)
    while (const {'final', 'var', 'const'}.contains(_text) || _is('late') && _peek().type == _T.ident) {
      modifiers.add(_text);
      _i++;
    }
    // final (a, b) = ...
    if (modifiers.isNotEmpty && _is('(')) {
      final open = _i;
      if (_skipBalanced('(', ')') && _is('=')) {
        _i = open + 1;
        final names = <String>[];
        while (!_is(')')) {
          if (_is(':')) {
            // (`:name` is a named field called name)
            _i++;
          } else if (_peek().text == ':') {
            _i += 2;
          }
          if (_type == _T.ident && (_peek().text == ',' || _peek().text == ')')) {
            names.add(_tokens[_i++].text);
          } else {
            _fail('This pattern can\'t be followed: take the fields one by one');
          }
          if (!_take(',')) break;
        }
        _need(')');
        _need('=');
        final init = _expr();
        _semicolon();
        return RecordDecl(src, from, _last, names, init);
      }
      _i = open;
    }
    var typed = false;
    if (!(_type == _T.ident && (_peek().text == '=' || _peek().text == ';' || _peek().text == ',') && modifiers.isNotEmpty)) {
      typed = _typeHere();
      if (!typed && modifiers.isEmpty) {
        _i = at;
        return null;
      }
    }
    if (typed && modifiers.isEmpty && _is('(') && _i == at + 1) {
      // name(params) { ... }: a function without a type, or a call
      final name = _tokens[at].text;
      final open = _i;
      if (_skipBalanced('(', ')') && (_is('{') || _is('=>') || _is('async'))) {
        _i = open;
        return _function(from, name);
      }
      _i = at;
      return null;
    }
    if (_type != _T.ident || _keywords.contains(_text)) {
      if (modifiers.isNotEmpty) _fail('Expected a name before "$_text"');
      _i = at;
      return null;
    }
    final nameAt = _tok.start;
    final name = _name();
    if (modifiers.isEmpty && (_is('(') || _is('<'))) {
      if (_is('<')) _typeArgs();
      if (_is('(')) return _function(from, name);
    }
    if (!(_is('=') || _is(';') || _is(',') || _type == _T.end) || modifiers.isEmpty && !typed) {
      _i = at;
      return null;
    }
    final vars = <(String, Expr?)>[];
    var n = name;
    while (true) {
      vars.add((n, _take('=') ? _expr() : null));
      if (!_take(',')) break;
      n = _name();
    }
    _semicolon();
    return VarDecl(src, from, _last, src.text.substring(from, nameAt).trim(), vars);
  }

  Stmt _function(int from, String name) {
    final at = _tok.start;
    final fn = _lambdaRest(at, _params());
    if (fn.expr != null) _semicolon();
    return FnDecl(src, from, _last, name, fn);
  }

  Stmt _if(int from) {
    _need('if');
    _need('(');
    final cond = _expr();
    if (_is('case')) _fail('"if (x case ...)" can\'t be followed here: write the comparison');
    _need(')');
    final then = _branch();
    List<Stmt>? orElse;
    if (_take('else')) orElse = _branch();
    return If(src, from, _last, cond, then, orElse);
  }

  Stmt _loop(int from) {
    final kind = _name();
    if (kind == 'do') {
      final body = _branch();
      _need('while');
      _need('(');
      final cond = _expr();
      _need(')');
      _semicolon();
      return Loop(src, from, _last, kind, body, cond: cond);
    }
    _need('(');
    if (kind == 'while') {
      final cond = _expr();
      _need(')');
      return Loop(src, from, 0, kind, _branch(), cond: cond)..end = _last;
    }
    // for (final x in xs)
    final at = _i;
    var declares = false;
    while (_is('final') || _is('var')) {
      _i++;
      declares = true;
    }
    if (!(_type == _T.ident && _peek().text == 'in') && _typeHere()) declares = true;
    if (_type == _T.ident && _peek().text == 'in') {
      final name = _name();
      _i++;
      final iterable = _expr();
      _need(')');
      return Loop(src, from, 0, kind, _branch(), name: name, declares: declares, iterable: iterable)..end = _last;
    }
    _i = at;
    final init = _take(';') ? null : _stmt();
    final cond = _is(';') ? null : _expr();
    _need(';');
    final steps = <Expr>[];
    while (!_is(')')) {
      steps.add(_expr());
      if (!_take(',')) break;
    }
    _need(')');
    return Loop(src, from, 0, kind, _branch(), init: init, cond: cond, steps: steps)..end = _last;
  }

  Stmt _switch(int from) {
    _need('switch');
    _need('(');
    final subject = _expr();
    _need(')');
    _need('{');
    final cases = <Case>[];
    while (!_take('}')) {
      final patterns = <Pattern_>[];
      Expr? guard;
      var isDefault = false;
      while (_is('case') || _is('default')) {
        if (_take('default')) {
          isDefault = true;
        } else {
          _i++;
          patterns.add(_pattern());
          if (_take('when')) guard = _expr();
        }
        _need(':');
        if (guard != null) break;
      }
      if (patterns.isEmpty && !isDefault) _fail('Expected "case" before "$_text"');
      final body = <Stmt>[];
      while (!_is('case') && !_is('default') && !_is('}')) {
        if (_type == _T.end) _fail('Expected "}" at the end');
        _into(body);
      }
      cases.add(Case(isDefault ? [...patterns, const Pattern_.any()] : patterns, guard, null, body));
    }
    return Switch(src, from, _last, subject, cases);
  }

  Stmt _try(int from) {
    _need('try');
    final body = _block();
    final catches = <(List<String>, List<Stmt>)>[];
    while (_is('on') || _is('catch')) {
      if (_take('on')) _typeHere();
      final names = <String>[];
      if (_take('catch')) {
        _need('(');
        while (!_is(')')) {
          names.add(_name());
          if (!_take(',')) break;
        }
        _need(')');
      }
      catches.add((names, _block()));
    }
    final finallyBody = _take('finally') ? _block() : null;
    return Try(src, from, _last, body, catches, finallyBody);
  }

  // --- patterns ------------------------------------------------------------------------------------------------------

  Pattern_ _pattern() {
    var left = _patternAnd();
    while (_take('||')) {
      left = Pattern_.join('||', left, _patternAnd());
    }
    return left;
  }

  Pattern_ _patternAnd() {
    var left = _patternOne();
    while (_take('&&')) {
      left = Pattern_.join('&&', left, _patternOne());
    }
    return left;
  }

  Pattern_ _patternOne() {
    if (_is('_') && _peek().text != '.') {
      _i++;
      return const Pattern_.any();
    }
    for (final op in const ['==', '!=', '<=', '>=', '<', '>']) {
      if (_take(op)) return Pattern_.compare(op, _binary(8));
    }
    final at = _i;
    _take('const');
    if (_type == _T.number || _type == _T.string || _is('-') || _is('null') || _is('true') || _is('false')) {
      return Pattern_.compare('==', _unary());
    }
    if (_type == _T.ident && !_keywords.contains(_text)) {
      final from = _tok.start;
      Expr e = Ident(src, from, _tok.end, _name());
      while (_is('.') && _peek().type == _T.ident) {
        _i++;
        final name = _name();
        e = Prop(src, from, _last, e, name, false);
      }
      if (!_is('(') && _type != _T.ident) return Pattern_.compare('==', e);
    }
    // Takes the value apart: skipped up to where it ends
    _i = at;
    var depth = 0;
    while (_type != _T.end) {
      if (depth == 0 && (_is(':') || _is('=>') || _is('when') || _is('||') || _is('&&'))) break;
      if (_is('(') || _is('[') || _is('{')) depth++;
      if (_is(')') || _is(']') || _is('}')) depth--;
      _i++;
    }
    return const Pattern_.binding();
  }

  // --- expressions ---------------------------------------------------------------------------------------------------

  static const _assigns = {'=', '+=', '-=', '*=', '/=', '~/=', '%=', '??=', '&=', '|=', '^=', '<<=', '>>=', '>>>='};

  Expr _expr() {
    final from = _tok.start;
    if (_is('throw')) {
      _i++;
      return Throw(src, from, 0, _expr())..end = _last;
    }
    var e = _ternary();
    if (_type == _T.op && _assigns.contains(_text)) {
      final op = _tokens[_i++].text;
      final value = _expr();
      return Assign(src, from, _last, e, op, value);
    }
    if (_is('..') || _is('?..')) {
      final sections = <Expr>[];
      while (_is('..') || _is('?..')) {
        final at = _tok.start;
        _i++;
        Expr s = Cascaded(src, at, at);
        if (_is('[')) {
          s = _postfixOn(s, at);
        } else {
          final name = _name();
          s = _postfixOn(Prop(src, at, _last, s, name, false), at);
        }
        if (_type == _T.op && _assigns.contains(_text)) {
          final op = _tokens[_i++].text;
          s = Assign(src, at, 0, s, op, _ternary())..end = _last;
        }
        sections.add(s);
      }
      e = Cascade(src, from, _last, e, sections);
    }
    return e;
  }

  Expr _ternary() {
    final from = _tok.start;
    final cond = _binary(0);
    if (!_is('?')) return cond;
    _i++;
    final then = _exprNoCascade();
    _need(':');
    final orElse = _exprNoCascade();
    return Ternary(src, from, _last, cond, then, orElse);
  }

  Expr _exprNoCascade() {
    final from = _tok.start;
    if (_is('throw')) return _expr();
    final e = _ternary();
    if (_type == _T.op && _assigns.contains(_text)) {
      final op = _tokens[_i++].text;
      return Assign(src, from, 0, e, op, _exprNoCascade())..end = _last;
    }
    return e;
  }

  static const _levels = [
    {'??'},
    {'||'},
    {'&&'},
    {'==', '!='},
    {'<', '>', '<=', '>=', 'is', 'as'},
    {'|'},
    {'^'},
    {'&'},
    {'<<', '>>', '>>>'},
    {'+', '-'},
    {'*', '/', '~/', '%'},
  ];

  Expr _binary(int level) {
    if (level == _levels.length) return _unary();
    final from = _tok.start;
    var left = _binary(level + 1);
    while (true) {
      var op = _text;
      var width = 1;
      if (_type == _T.op && op == '>' && _peek().text == '>' && _peek().start == _tok.end) {
        final three = _peek(2).text == '>' && _peek(2).start == _peek().end;
        op = three ? '>>>' : '>>';
        width = three ? 3 : 2;
      }
      if (_type != _T.op && op != 'is' && op != 'as' || !_levels[level].contains(op) || _type == _T.string) return left;
      _i += width;
      if (op == 'is') {
        final negated = _take('!');
        final type = _testedType();
        left = IsTest(src, from, _last, left, type, negated);
      } else if (op == 'as') {
        final type = _testedType();
        left = Wrapped(src, from, _last, left, type);
      } else {
        final right = _binary(level + 1);
        left = Bin(src, from, _last, op, left, right);
      }
    }
  }

  Expr _unary() {
    final from = _tok.start;
    if (_type == _T.op && (_is('!') || _is('-') || _is('~'))) {
      final op = _tokens[_i++].text;
      final value = _unary();
      if (op == '-' && value is Lit && value.value is num) return Lit(src, from, _last, -(value.value as num));
      return Unary(src, from, _last, op, value);
    }
    if (_is('++') || _is('--')) {
      final op = _tokens[_i++].text;
      return Step(src, from, 0, _unary(), op, true)..end = _last;
    }
    if (_is('await')) {
      _i++;
      return Await(src, from, 0, _unary())..end = _last;
    }
    return _postfixOn(_primary(), from);
  }

  Expr _postfixOn(Expr e, int from) {
    while (true) {
      if (_is('.') || _is('?.')) {
        final nullAware = _is('?.');
        _i++;
        final name = _name();
        e = Prop(src, from, _last, e, name, nullAware);
      } else if (_is('[') || _is('?') && _peek().text == '[' && _peek().start == _tok.end) {
        final at = _i;
        final nullAware = _take('?');
        _need('[');
        final Expr key;
        try {
          key = _expr();
          _need(']');
          if (nullAware && _is(':')) throw const DartSyntaxException('', 0); // (`c ?[a] : b`)
        } on DartSyntaxException {
          if (!nullAware) rethrow;
          _i = at;
          return e;
        }
        e = Index(src, from, _last, e, key, nullAware);
      } else if (_is('(')) {
        final args = _args();
        e = Call(src, from, _last, e, args);
      } else if (_is('<') && (e is Ident || e is Prop)) {
        // foo<int>(...)
        final at = _i;
        if (_typeArgs() && _is('(')) {
          final args = _args();
          e = Call(src, from, _last, e, args);
        } else if (_is('.')) {
          // Map<String, int>.from(...)
        } else {
          _i = at;
          return e;
        }
      } else if (_is('!') && _peek().text != '=' ) {
        _i++;
        e = Wrapped(src, from, _last, e);
      } else if (_is('++') || _is('--')) {
        final op = _tokens[_i++].text;
        e = Step(src, from, _last, e, op, false);
      } else {
        return e;
      }
    }
  }

  List<Arg> _args() {
    _need('(');
    final out = <Arg>[];
    while (!_is(')')) {
      String? name;
      if (_type == _T.ident && _peek().text == ':' && _peek().type == _T.op) {
        name = _text;
        _i += 2;
      }
      out.add(Arg(name, _expr()));
      if (!_take(',')) break;
    }
    _need(')');
    return out;
  }

  /// Whether the `(` here is that of a function: (a, b) => ..., (a) { ... }
  bool _lambdaHere() {
    final at = _i;
    final found = _skipBalanced('(', ')') && (_is('=>') || _is('{') || _is('async'));
    _i = at;
    return found;
  }

  List<LambdaParam> _params() {
    _need('(');
    final out = <LambdaParam>[];
    var close = ')';
    while (!_is(')')) {
      if (_take('{')) close = '}';
      if (_take('[')) close = ']';
      while (_is('required') || _is('final') || _is('covariant') || _is('var')) {
        _i++;
      }
      final at = _i;
      var type = '';
      if (_typeHere() && _type == _T.ident) {
        type = src.text.substring(_tokens[at].start, _last);
      } else {
        _i = at;
      }
      final name = _name();
      final value = _take('=') ? _expr() : null;
      out.add(LambdaParam(name, value, close == '}', type));
      if (!_take(',')) {
        if (close != ')') _need(close);
        break;
      }
      if (close != ')' && _take(close)) break;
    }
    _need(')');
    return out;
  }

  Lambda _lambdaRest(int from, List<LambdaParam> params) {
    if (_take('async')) _take('*');
    if (_take('=>')) {
      final e = _expr();
      return Lambda(src, from, _last, params, e, null);
    }
    final body = _block();
    return Lambda(src, from, _last, params, null, body);
  }

  Expr _primary() {
    final t = _tok;
    final from = t.start;
    switch (t.type) {
      case _T.number:
        _i++;
        final n = num.tryParse(t.text.replaceAll('_', ''));
        if (n == null) _fail('"${t.text}" is not a number');
        return Lit(src, from, t.end, n);
      case _T.string:
        return _strings();
      case _T.end:
        _fail('Unexpected end of the code');
      case _T.ident:
        switch (t.text) {
          case 'null':
          case 'true':
          case 'false':
            _i++;
            return Lit(src, from, t.end, t.text == 'null' ? null : t.text == 'true');
          case 'new':
          case 'const':
            _i++;
            return _postfixOn(_primary(), from);
          case 'switch':
            return _switchExpr(from);
          case '__lyn_jsx__':
            _i += 2;
            final id = int.parse(_text);
            _i++;
            _need(')');
            return Jsx(src, from, _last, id);
        }
        if (_peek().text == '=>' && _peek().type == _T.op && !_inCase) {
          _i++;
          return _lambdaRest(from, [LambdaParam(t.text, null, false)]);
        }
        if (_keywords.contains(t.text) && t.text != 'this' && t.text != 'when') _fail('Unexpected "${t.text}"');
        _i++;
        return Ident(src, from, t.end, t.text);
      case _T.op:
        break;
    }
    if (_is('(')) {
      if (_lambdaHere()) return _lambdaRest(from, _params());
      _i++;
      final wasCase = _inCase;
      _inCase = false;
      final items = <Expr>[];
      var record = false;
      while (!_is(')')) {
        if (_type == _T.ident && _peek().text == ':') {
          record = true;
          _i += 2;
        }
        items.add(_expr());
        if (!_take(',')) break;
        record = true;
      }
      _need(')');
      _inCase = wasCase;
      if (record || items.isEmpty) return RecordLit(src, from, _last, items);
      return Wrapped(src, from, _last, items.first);
    }
    if (_is('<')) {
      final at = _i;
      if (_typeArgs() && (_is('[') || _is('{'))) {
        final typed = src.text.substring(_tokens[at].start, _last);
        return _collection(from, map: _topComma(typed));
      }
      _i = at;
      _fail('Unexpected "<"');
    }
    if (_is('[') || _is('{')) return _collection(from);
    _fail('Unexpected "${t.text}"');
  }

  /// Whether `<K, V>` has two arguments (and not `<Map<K, V>>`).
  static bool _topComma(String args) {
    var depth = 0;
    for (final ch in args.split('')) {
      if (ch == '<' || ch == '(') depth++;
      if (ch == '>' || ch == ')') depth--;
      if (ch == ',' && depth == 1) return true;
    }
    return false;
  }

  bool _inCase = false;

  Expr _collection(int from, {bool? map}) {
    final wasCase = _inCase;
    _inCase = false;
    final close = _is('[') ? ']' : '}';
    _i++;
    final items = <Expr>[];
    while (!_is(close)) {
      items.add(_item());
      if (!_take(',')) break;
    }
    _need(close);
    _inCase = wasCase;
    if (close == ']') return ListLit(src, from, _last, items);
    bool keyed(Expr e) =>
        e is KeyValue || e is IfItem && keyed(e.then) || e is ForItem && keyed(e.item) || e is Spread && map != false;
    if (items.isEmpty ? map != false : items.any((e) => e is! Spread && keyed(e)) || items.every((e) => e is Spread) && map != false) {
      return MapLit(src, from, _last, items);
    }
    return ListLit(src, from, _last, items, isSet: true);
  }

  Expr _item() {
    final from = _tok.start;
    if (_take('...') || _take('...?')) return Spread(src, from, 0, _expr())..end = _last;
    if (_is('if') && _peek().text == '(') {
      _i += 2;
      final cond = _expr();
      _need(')');
      final then = _item();
      final orElse = _take('else') ? _item() : null;
      return IfItem(src, from, _last, cond, then, orElse);
    }
    if (_is('for') && _peek().text == '(') {
      _i += 2;
      while (_is('final') || _is('var')) {
        _i++;
      }
      if (!(_type == _T.ident && _peek().text == 'in')) _typeHere();
      final name = _name();
      if (!_take('in')) _fail('Only "for (final x in list)" can be used inside a list here');
      final iterable = _expr();
      _need(')');
      return ForItem(src, from, 0, name, iterable, _item())..end = _last;
    }
    final e = _expr();
    if (_take(':')) {
      final value = _expr();
      return KeyValue(src, from, _last, e, value);
    }
    return e;
  }

  Expr _switchExpr(int from) {
    _need('switch');
    _need('(');
    final subject = _expr();
    _need(')');
    _need('{');
    final cases = <Case>[];
    while (!_is('}')) {
      final p = _pattern();
      Expr? guard;
      if (_take('when')) {
        _inCase = true;
        guard = _expr();
        _inCase = false;
      }
      _need('=>');
      cases.add(Case([p], guard, _expr(), const []));
      if (!_take(',')) break;
    }
    _need('}');
    return SwitchExpr(src, from, _last, subject, cases);
  }

  // --- strings -------------------------------------------------------------------------------------------------------

  Expr _strings() {
    final from = _tok.start;
    final parts = <Object>[];
    void add(Object part) {
      if (part is String && parts.isNotEmpty && parts.last is String) {
        parts[parts.length - 1] = '${parts.last}$part';
      } else {
        parts.add(part);
      }
    }

    while (_type == _T.string) {
      _string(_tok, add);
      _i++;
    }
    if (parts.isEmpty) return Lit(src, from, _last, '');
    if (parts.length == 1 && parts.first is String) return Lit(src, from, _last, parts.first);
    return Str(src, from, _last, parts);
  }

  void _string(_Token t, void Function(Object) add) {
    final s = src.text;
    var p = t.start;
    final raw = s[p] == 'r';
    if (raw) p++;
    final quote = s[p];
    final triple = t.end - p >= 6 && s.startsWith(quote * 3, p);
    final end = t.end - (triple ? 3 : 1);
    p += triple ? 3 : 1;
    if (raw) {
      add(s.substring(p, end));
      return;
    }
    // (a newline right after ''' is not part of the string)
    if (triple && p < end && s[p] == '\n') p++;
    final buf = StringBuffer();
    while (p < end) {
      final ch = s[p];
      if (ch == r'\' && p + 1 < end) {
        final next = s[p + 1];
        p += 2;
        switch (next) {
          case 'n':
            buf.write('\n');
          case 't':
            buf.write('\t');
          case 'r':
            buf.write('\r');
          case 'b':
            buf.write('\b');
          case 'f':
            buf.write('\f');
          case 'v':
            buf.write('\v');
          case 'x':
            buf.writeCharCode(int.parse(s.substring(p, p + 2), radix: 16));
            p += 2;
          case 'u':
            final braced = s[p] == '{';
            final close = braced ? s.indexOf('}', p) : p + 4;
            buf.writeCharCode(int.parse(s.substring(braced ? p + 1 : p, close), radix: 16));
            p = braced ? close + 1 : close;
          default:
            buf.write(next);
        }
        continue;
      }
      if (ch == r'$' && p + 1 < end) {
        if (s[p + 1] == '{') {
          final close = Analyzer.findMatchingBrace(s, p + 1);
          if (buf.isNotEmpty) add(buf.toString());
          buf.clear();
          final inner = DartParser._(src, p + 2, close);
          add(inner._expr());
          if (inner._type != _T.end) inner._fail('Unexpected "${inner._text}"');
          p = close + 1;
          continue;
        }
        if (_identStart(s.codeUnitAt(p + 1)) && s[p + 1] != r'$') {
          var e = p + 2;
          while (e < end && _identPart(s.codeUnitAt(e)) && s[e] != r'$') {
            e++;
          }
          if (buf.isNotEmpty) add(buf.toString());
          buf.clear();
          add(Ident(src, p + 1, e, s.substring(p + 1, e)));
          p = e;
          continue;
        }
      }
      buf.write(ch);
      p++;
    }
    if (buf.isNotEmpty) add(buf.toString());
  }
}
