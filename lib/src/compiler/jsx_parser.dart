/// Parses JSX markup embedded inside Dart (.lynd) source code while preserving exact line numbers.
/// Enforces compile-time security rules (H-25 & finding #13):
///   - Rejects lowercase inline event expressions like `onclick={...}`
///   - Rejects `srcdoc={...}`
///   - Rejects `html={...}` combined with children
library;

import '../core/errors.dart';
import 'jsx_ast.dart';

class JsxParseResult {
  final String dartSource;
  final List<JsxNode> nodes;

  const JsxParseResult(this.dartSource, this.nodes);
}

class JsxParser {
  static const Set<String> _voidTags = {
    'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input',
    'link', 'meta', 'param', 'source', 'track', 'wbr',
  };

  static const Set<String> _exprKeywords = {
    'return', 'yield', 'throw', 'case', 'else', 'in', 'await',
  };

  final String _src;
  final String _file;
  final List<JsxNode> _nodes = [];
  int _pos = 0;
  int _depth = 0;
  static const int _maxDepth = 256; // V-24: bound nesting to avoid StackOverflow

  JsxParser(this._src, [this._file = '<eval>']);

  JsxParseResult parse() {
    final out = StringBuffer();
    var lastNonWs = '';
    var lastWord = '';

    while (_pos < _src.length) {
      final ch = _src[_pos];

      // Line comment
      if (ch == '/' && _peek(1) == '/') {
        final start = _pos;
        while (_pos < _src.length && _src[_pos] != '\n') {
          _pos++;
        }
        out.write(_src.substring(start, _pos));
        continue;
      }

      // Block comment
      if (ch == '/' && _peek(1) == '*') {
        final start = _pos;
        _pos += 2;
        var depth = 1;
        while (_pos < _src.length && depth > 0) {
          if (_src[_pos] == '/' && _peek(1) == '*') {
            depth++;
            _pos += 2;
          } else if (_src[_pos] == '*' && _peek(1) == '/') {
            depth--;
            _pos += 2;
          } else {
            _pos++;
          }
        }
        out.write(_src.substring(start, _pos));
        continue;
      }

      // Raw string literal r'...' / r"..." / r'''...''' / r"""..."""
      if (ch == 'r' && (_peek(1) == "'" || _peek(1) == '"') &&
          (_pos == 0 || !_isIdentChar(_src.codeUnitAt(_pos - 1)))) {
        final s = _readDartString(raw: true);
        out.write(s);
        lastNonWs = "'";
        lastWord = '';
        continue;
      }

      // Dart string literal
      if (ch == "'" || ch == '"') {
        final s = _readDartString(raw: false);
        out.write(s);
        lastNonWs = ch;
        lastWord = '';
        continue;
      }

      // Potential JSX start
      if (ch == '<' && _canStartJsx(lastNonWs, lastWord) && _looksLikeJsxStart(_pos)) {
        final startPos = _pos;
        final node = _parseElement();
        final id = _nodes.length;
        _nodes.add(node);
        // Preserve newline count so line numbers remain 1:1 with original .lynd source!
        final newlines = _countNewlines(_src, startPos, _pos);
        out.write('__lyn_jsx__($id)');
        for (var i = 0; i < newlines; i++) {
          out.write('\n');
        }
        lastNonWs = ')';
        lastWord = '';
        continue;
      }

      if (_isIdentStart(ch.codeUnitAt(0))) {
        final start = _pos;
        _pos++;
        while (_pos < _src.length && _isIdentChar(_src.codeUnitAt(_pos))) {
          _pos++;
        }
        final word = _src.substring(start, _pos);
        out.write(word);
        lastWord = word;
        lastNonWs = word[word.length - 1];
        continue;
      }

      out.write(ch);
      if (!_isWs(ch)) {
        if (ch == '>' && lastNonWs == '=') {
          lastNonWs = '=>';
        } else if (ch == '?' && lastNonWs == '?') {
          lastNonWs = '??';
        } else if (ch == '&' && lastNonWs == '&') {
          lastNonWs = '&&';
        } else if (ch == '|' && lastNonWs == '|') {
          lastNonWs = '||';
        } else {
          lastNonWs = ch;
        }
        lastWord = '';
      }
      _pos++;
    }

    return JsxParseResult(out.toString(), _nodes);
  }

  bool _canStartJsx(String lastNonWs, String lastWord) {
    if (lastNonWs.isEmpty) return true;
    if (_exprKeywords.contains(lastWord)) return true;
    if (lastWord.isNotEmpty) return false; // After identifier -> generic like List<int> or comparison a < b
    return lastNonWs == '(' ||
        lastNonWs == '[' ||
        lastNonWs == '{' ||
        lastNonWs == ',' ||
        lastNonWs == ':' ||
        lastNonWs == '?' ||
        lastNonWs == '=' ||
        lastNonWs == '=>' ||
        lastNonWs == '??' ||
        lastNonWs == '&&' ||
        lastNonWs == '||' ||
        lastNonWs == ';' ||
        lastNonWs == '!';
  }

  static const Set<String> _dartTypeNames = {
    'int', 'double', 'num', 'bool', 'String', 'dynamic', 'void', 'Object',
    'Never', 'Null', 'List', 'Map', 'Set', 'Iterable', 'Future', 'Stream',
    'DateTime', 'Duration', 'Uri', 'RegExp', 'Function', 'Dict',
  };

  bool _looksLikeJsxStart(int p) {
    if (p + 1 >= _src.length) return false;
    final next = _src[p + 1];
    // Fragment <>
    if (next == '>') return true;
    if (!_isTagStart(next.codeUnitAt(0))) return false;
    // Scan tag name
    var i = p + 1;
    while (i < _src.length && _isTagChar(_src.codeUnitAt(i))) {
      i++;
    }
    if (i >= _src.length) return false;
    final tagName = _src.substring(p + 1, i);
    final after = _src[i];
    // Valid JSX opening tag has whitespace, '>', or '/' immediately after tag name
    if (after == '/') return true;
    if (after == '>') {
      // Disambiguate Dart typed collection literals (`<String>[]`, `<int>{}`, `<MyType>[]`)
      if (_dartTypeNames.contains(tagName)) return false;
      var k = i + 1;
      while (k < _src.length && _isWs(_src[k])) {
        k++;
      }
      if (k < _src.length && _src[k] == '[') return false; // `<T>[...]` typed List literal
      // `<T>{}` (empty typed Set literal) immediately after `>`
      if (i + 1 < _src.length && _src[i + 1] == '{') {
        var m = i + 2;
        while (m < _src.length && _isWs(_src[m])) {
          m++;
        }
        if (m < _src.length && _src[m] == '}') return false;
      }
      return true;
    }
    if (!_isWs(after)) return false;
    // Distinguish `<div class=...>` or `<Card prop=... />` from `Type a` inside generics:
    // Skip whitespace and check if we see an attr name, '>', or '/>'
    while (i < _src.length && _isWs(_src[i])) {
      i++;
    }
    if (i >= _src.length) return false;
    final c = _src[i];
    return c == '>' || c == '/' || _isAttrStart(c.codeUnitAt(0));
  }

  JsxElement _parseElement() {
    final startPos = _pos;
    final loc = _locAt(startPos);
    if (++_depth > _maxDepth) {
      throw CompileError('JSX nesting too deep (max $_maxDepth)', _file, loc.$1, loc.$2);
    }
    try {
      return _parseElementInner(startPos, loc);
    } finally {
      _depth--;
    }
  }

  JsxElement _parseElementInner(int startPos, (int, int) loc) {
    _expect('<');

    // Fragment <>...</>
    if (_pos < _src.length && _src[_pos] == '>') {
      _pos++;
      final children = _parseChildren('');
      return JsxElement(
        tag: '',
        attrs: const [],
        children: children,
        selfClosing: false,
        line: loc.$1,
        col: loc.$2,
      );
    }

    final tagStart = _pos;
    while (_pos < _src.length && _isTagChar(_src.codeUnitAt(_pos))) {
      _pos++;
    }
    final tag = _src.substring(tagStart, _pos);
    if (tag.isEmpty) {
      throw CompileError('Expected JSX tag name', _file, loc.$1, loc.$2);
    }

    final attrs = <JsxAttr>[];
    var selfClosing = false;

    while (_pos < _src.length) {
      _skipWs();
      if (_pos >= _src.length) {
        throw CompileError('Unclosed JSX opening tag <$tag>', _file, loc.$1, loc.$2);
      }
      if (_src[_pos] == '/' && _peek(1) == '>') {
        selfClosing = true;
        _pos += 2;
        break;
      }
      if (_src[_pos] == '>') {
        _pos++;
        break;
      }
      attrs.add(_parseAttr(tag));
    }

    if (!selfClosing && _voidTags.contains(tag.toLowerCase())) {
      return JsxElement(
        tag: tag,
        attrs: attrs,
        children: const [],
        selfClosing: true,
        line: loc.$1,
        col: loc.$2,
      );
    }

    final children = selfClosing ? <JsxNode>[] : _parseChildren(tag);

    // Security check: html={...} cannot also have children
    final htmlAttr = attrs.where((a) => a.name == 'html').firstOrNull;
    if (htmlAttr != null &&
        children.any((c) => c is! JsxText || c.text.trim().isNotEmpty)) {
      throw CompileError(
        'Element <$tag> with html={...} cannot also have children',
        _file,
        htmlAttr.line,
        htmlAttr.col,
      );
    }

    return JsxElement(
      tag: tag,
      attrs: attrs,
      children: children,
      selfClosing: selfClosing,
      line: loc.$1,
      col: loc.$2,
    );
  }

  JsxAttr _parseAttr(String tag) {
    final startPos = _pos;
    final loc = _locAt(startPos);
    while (_pos < _src.length && _isAttrChar(_src.codeUnitAt(_pos))) {
      _pos++;
    }
    final name = _src.substring(startPos, _pos);
    if (name.isEmpty) {
      throw CompileError(
        'Expected attribute name in <$tag> near "${_snippet()}"',
        _file,
        loc.$1,
        loc.$2,
      );
    }

    _skipWs();
    if (_pos >= _src.length || _src[_pos] != '=') {
      _checkSecurityAttr(name, isExpr: false, loc: loc);
      return JsxAttr(
        name: name,
        value: 'true',
        isExpr: false,
        isBoolShorthand: true,
        line: loc.$1,
        col: loc.$2,
      );
    }

    _pos++; // consume '='
    _skipWs();
    if (_pos >= _src.length) {
      throw CompileError('Expected value for attribute $name', _file, loc.$1, loc.$2);
    }

    final ch = _src[_pos];
    if (ch == '"' || ch == "'") {
      final quote = ch;
      _pos++;
      final buf = StringBuffer();
      while (_pos < _src.length && _src[_pos] != quote) {
        if (_src[_pos] == '\\' && _pos + 1 < _src.length) {
          final next = _src[_pos + 1];
          if (next == quote || next == '\\') {
            buf.write(next);
            _pos += 2;
            continue;
          }
        }
        buf.write(_src[_pos]);
        _pos++;
      }
      if (_pos >= _src.length) {
        throw CompileError('Unterminated attribute string for $name', _file, loc.$1, loc.$2);
      }
      _pos++; // closing quote
      _checkSecurityAttr(name, isExpr: false, loc: loc);
      return JsxAttr(
        name: name,
        value: buf.toString(),
        isExpr: false,
        line: loc.$1,
        col: loc.$2,
      );
    }

    if (ch == '{') {
      final expr = _readBraceExpr();
      _checkSecurityAttr(name, isExpr: true, loc: loc);
      return JsxAttr(
        name: name,
        value: expr,
        isExpr: true,
        line: loc.$1,
        col: loc.$2,
      );
    }

    throw CompileError(
      'Attribute $name value must be quoted or wrapped in {...}',
      _file,
      loc.$1,
      loc.$2,
    );
  }

  /// Compile-time security rules (H-25 & finding #13).
  void _checkSecurityAttr(
    String name, {
    required bool isExpr,
    required (int, int) loc,
  }) {
    final lower = name.toLowerCase();
    // H-25: srcdoc={...} is a compile error (can inject same-origin HTML/script)
    if (lower == 'srcdoc' && isExpr) {
      throw CompileError(
        'Dynamic srcdoc={...} is forbidden for security (use a static literal or src).',
        _file,
        loc.$1,
        loc.$2,
      );
    }
    // Finding #13: lowercase on*={...} (like onclick={x}) is a compile error (use camelCase onClick={...})
    if (isExpr &&
        name.length > 2 &&
        lower.startsWith('on') &&
        !(name.startsWith('on') &&
            name.codeUnitAt(2) >= 65 &&
            name.codeUnitAt(2) <= 90)) {
      final suggested = 'on${name[2].toUpperCase()}${name.substring(3)}';
      throw CompileError(
        'Lowercase event attribute "$name={...}" is forbidden; use camelCase "$suggested={...}".',
        _file,
        loc.$1,
        loc.$2,
      );
    }
  }

  List<JsxNode> _parseChildren(String openTag) {
    final children = <JsxNode>[];
    final textBuf = StringBuffer();
    var textStart = _pos;

    void flushText() {
      if (textBuf.isEmpty) return;
      final raw = textBuf.toString();
      textBuf.clear();
      // Normalize whitespace around newlines the same way JSX does
      if (raw.trim().isEmpty && raw.contains('\n')) return;
      final loc = _locAt(textStart);
      children.add(JsxText(raw, line: loc.$1, col: loc.$2));
    }

    while (_pos < _src.length) {
      final ch = _src[_pos];

      // Closing tag </...>
      if (ch == '<' && _peek(1) == '/') {
        flushText();
        final closeLoc = _locAt(_pos);
        _pos += 2;
        final closeStart = _pos;
        while (_pos < _src.length && _isTagChar(_src.codeUnitAt(_pos))) {
          _pos++;
        }
        final closeTag = _src.substring(closeStart, _pos);
        _skipWs();
        if (_pos >= _src.length || _src[_pos] != '>') {
          throw CompileError(
            'Malformed closing tag </$closeTag>',
            _file,
            closeLoc.$1,
            closeLoc.$2,
          );
        }
        _pos++; // consume '>'
        if (closeTag != openTag) {
          final expected = openTag.isEmpty ? '</>' : '</$openTag>';
          final actual = closeTag.isEmpty ? '</>' : '</$closeTag>';
          throw CompileError(
            'Mismatched closing tag $actual (expected $expected)',
            _file,
            closeLoc.$1,
            closeLoc.$2,
          );
        }
        return children;
      }

      // HTML comment inside JSX <!-- ... -->
      if (ch == '<' &&
          _peek(1) == '!' &&
          _peek(2) == '-' &&
          _peek(3) == '-') {
        flushText();
        final endIdx = _src.indexOf('-->', _pos + 4);
        if (endIdx < 0) {
          final loc = _locAt(_pos);
          throw CompileError('Unterminated HTML comment', _file, loc.$1, loc.$2);
        }
        _pos = endIdx + 3;
        continue;
      }

      // Nested element or fragment
      if (ch == '<' && _looksLikeJsxStart(_pos)) {
        flushText();
        children.add(_parseElement());
        continue;
      }

      // Expression { ... }
      if (ch == '{') {
        flushText();
        final loc = _locAt(_pos);
        final expr = _readBraceExpr().trim();
        if (expr.isNotEmpty && !_isCommentOnly(expr)) {
          children.add(JsxExpr(expr, line: loc.$1, col: loc.$2));
        }
        continue;
      }

      if (textBuf.isEmpty) textStart = _pos;
      textBuf.write(ch);
      _pos++;
    }

    final expected = openTag.isEmpty ? '</>' : '</$openTag>';
    final loc = _locAt(_pos);
    throw CompileError('Unclosed JSX tag: expected $expected', _file, loc.$1, loc.$2);
  }

  /// Reads `{ ... }` balancing nested braces, Dart strings, comments, AND recursively parsing nested JSX!
  String _readBraceExpr() {
    final openLoc = _locAt(_pos);
    _expect('{');
    final out = StringBuffer();
    var depth = 1;
    var lastNonWs = '{';
    var lastWord = '';

    while (_pos < _src.length && depth > 0) {
      final ch = _src[_pos];

      if (ch == '/' && _peek(1) == '/') {
        final start = _pos;
        while (_pos < _src.length && _src[_pos] != '\n') {
          _pos++;
        }
        out.write(_src.substring(start, _pos));
        continue;
      }

      if (ch == '/' && _peek(1) == '*') {
        final start = _pos;
        _pos += 2;
        var cd = 1;
        while (_pos < _src.length && cd > 0) {
          if (_src[_pos] == '/' && _peek(1) == '*') {
            cd++;
            _pos += 2;
          } else if (_src[_pos] == '*' && _peek(1) == '/') {
            cd--;
            _pos += 2;
          } else {
            _pos++;
          }
        }
        out.write(_src.substring(start, _pos));
        continue;
      }

      if (ch == 'r' && (_peek(1) == "'" || _peek(1) == '"') &&
          (_pos == 0 || !_isIdentChar(_src.codeUnitAt(_pos - 1)))) {
        out.write(_readDartString(raw: true));
        lastNonWs = "'";
        lastWord = '';
        continue;
      }

      if (ch == "'" || ch == '"') {
        out.write(_readDartString(raw: false));
        lastNonWs = ch;
        lastWord = '';
        continue;
      }

      if (ch == '{') {
        depth++;
        out.write(ch);
        lastNonWs = '{';
        lastWord = '';
        _pos++;
        continue;
      }

      if (ch == '}') {
        depth--;
        if (depth == 0) {
          _pos++;
          return out.toString();
        }
        out.write(ch);
        lastNonWs = '}';
        lastWord = '';
        _pos++;
        continue;
      }

      // Nested JSX inside expression (e.g. `{cond ? <p>Yes</p> : null}` or `{map(items, (x) => <li>{x}</li>)}`)
      if (ch == '<' && _canStartJsx(lastNonWs, lastWord) && _looksLikeJsxStart(_pos)) {
        final node = _parseElement();
        final id = _nodes.length;
        _nodes.add(node);
        out.write('__lyn_jsx__($id)');
        lastNonWs = ')';
        lastWord = '';
        continue;
      }

      if (_isIdentStart(ch.codeUnitAt(0))) {
        final start = _pos;
        _pos++;
        while (_pos < _src.length && _isIdentChar(_src.codeUnitAt(_pos))) {
          _pos++;
        }
        final word = _src.substring(start, _pos);
        out.write(word);
        lastWord = word;
        lastNonWs = word[word.length - 1];
        continue;
      }

      out.write(ch);
      if (!_isWs(ch)) {
        if (ch == '>' && lastNonWs == '=') {
          lastNonWs = '=>';
        } else if (ch == '?' && lastNonWs == '?') {
          lastNonWs = '??';
        } else if (ch == '&' && lastNonWs == '&') {
          lastNonWs = '&&';
        } else if (ch == '|' && lastNonWs == '|') {
          lastNonWs = '||';
        } else {
          lastNonWs = ch;
        }
        lastWord = '';
      }
      _pos++;
    }

    throw CompileError('Unclosed JSX expression "{"', _file, openLoc.$1, openLoc.$2);
  }

  String _readDartString({required bool raw}) {
    final start = _pos;
    if (raw) _pos++; // skip 'r'
    final quote = _src[_pos];
    final isTriple = _peek(1) == quote && _peek(2) == quote;
    _pos += isTriple ? 3 : 1;

    while (_pos < _src.length) {
      if (isTriple) {
        if (_src[_pos] == quote && _peek(1) == quote && _peek(2) == quote) {
          _pos += 3;
          return _src.substring(start, _pos);
        }
      } else {
        if (_src[_pos] == quote) {
          _pos++;
          return _src.substring(start, _pos);
        }
      }

      if (!raw && _src[_pos] == '\\') {
        _pos += 2;
        continue;
      }

      // Handle `${ ... }` interpolation inside non-raw Dart strings
      if (!raw && _src[_pos] == r'$' && _peek(1) == '{') {
        _pos += 2;
        var interpDepth = 1;
        while (_pos < _src.length && interpDepth > 0) {
          final c = _src[_pos];
          if (c == "'" || c == '"') {
            _readDartString(raw: false);
          } else if (c == '{') {
            interpDepth++;
            _pos++;
          } else if (c == '}') {
            interpDepth--;
            _pos++;
          } else {
            _pos++;
          }
        }
        continue;
      }

      _pos++;
    }
    return _src.substring(start, _pos);
  }

  bool _isCommentOnly(String expr) {
    final cleaned = expr
        .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
        .replaceAll(RegExp(r'//[^\n]*'), '')
        .trim();
    return cleaned.isEmpty;
  }

  String _peek(int offset) =>
      _pos + offset < _src.length ? _src[_pos + offset] : '';

  void _expect(String ch) {
    if (_pos >= _src.length || _src[_pos] != ch) {
      final loc = _locAt(_pos);
      throw CompileError('Expected "$ch"', _file, loc.$1, loc.$2);
    }
    _pos++;
  }

  void _skipWs() {
    while (_pos < _src.length && _isWs(_src[_pos])) {
      _pos++;
    }
  }

  String _snippet() {
    final end = (_pos + 24).clamp(0, _src.length);
    return _src.substring(_pos, end).replaceAll('\n', ' ');
  }

  (int, int) _locAt(int offset) {
    var line = 1;
    var col = 1;
    final limit = offset.clamp(0, _src.length);
    for (var i = 0; i < limit; i++) {
      if (_src.codeUnitAt(i) == 10) {
        line++;
        col = 1;
      } else {
        col++;
      }
    }
    return (line, col);
  }

  static int _countNewlines(String s, int from, int to) {
    var n = 0;
    for (var i = from; i < to && i < s.length; i++) {
      if (s.codeUnitAt(i) == 10) n++;
    }
    return n;
  }

  static bool _isWs(String ch) =>
      ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r';

  static bool _isIdentStart(int c) =>
      (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36;

  static bool _isIdentChar(int c) =>
      _isIdentStart(c) || (c >= 48 && c <= 57);

  static bool _isTagStart(int c) =>
      (c >= 65 && c <= 90) || (c >= 97 && c <= 122);

  static bool _isTagChar(int c) =>
      _isTagStart(c) || (c >= 48 && c <= 57) || c == 45 || c == 95 || c == 46;

  static bool _isAttrStart(int c) =>
      (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;

  static bool _isAttrChar(int c) =>
      _isAttrStart(c) || (c >= 48 && c <= 57) || c == 45 || c == 58;
}
