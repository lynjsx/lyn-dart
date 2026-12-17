/// Compiles Dart reactive expressions, string interpolations (`$x`, `${expr}`), lambdas,
/// statements, event handlers, and inline JSX into minimal ES2020 JavaScript backed by
/// tree-shaken `__pe.dart.*` helpers and prototype-pollution-safe `__pe.php.at/setKey` (H-26).
library;

import '../core/json_util.dart';
import 'analyzer.dart';
import 'jsx_ast.dart';

class UnsupportedCodeException implements Exception {
  final String message;
  final String needle;
  const UnsupportedCodeException(this.message, this.needle);

  @override
  String toString() => message;
}

class HandlerOut {
  final String code;
  final bool isAsync;
  const HandlerOut(this.code, this.isAsync);
}

class DartToJs {
  static const Set<String> dartFuncs = {
    'truthy', 'str', 'num', 'toInt', 'toDouble', 'intDiv', 'ceilDiv',
    'eq', 'ne', 'get', 'size', 'len', 'isEmpty', 'isNotEmpty',
    'upper', 'lower', 'trim', 'trimLeft', 'trimRight', 'padLeft', 'padRight',
    'contains', 'startsWith', 'endsWith', 'indexOf', 'replace', 'substring',
    'join', 'split', 'map', 'filter', 'where', 'find', 'firstWhere',
    'any', 'every', 'all', 'count', 'fold', 'sort', 'sortBy', 'reverse',
    'concat', 'keys', 'values', 'min', 'max', 'clamp', 'sum', 'abs',
    'round', 'floor', 'ceil', 'formatNumber', 'fmt', 'range', 'slice', 'unique',
    'flatten', 'chunk', 'dict', 'withKey', 'without', 'fieldErrors',
    'zIndex', 'zIndexNext', 'zIndexRelease', 'is_allowed', 'isAllowed',
  };

  static const Set<String> _callSlots = {
    'data', 'status', 'error', 'loading', 'progress',
  };

  static const Map<String, String> _htmlEntities = {
    'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'",
    'nbsp': '\u00A0', 'rarr': '\u2192', 'larr': '\u2190',
    'times': '\u00D7', 'mdash': '\u2014', 'ndash': '\u2013',
    'hellip': '\u2026', 'middot': '\u00B7',
  };

  static const Set<String> _unsafeKeys = {
    '__proto__', 'constructor', 'prototype', 'toString', 'valueOf',
    'hasOwnProperty', '__defineGetter__', '__defineSetter__',
  };

  final List<JsxNode> _jsxNodes;
  final Set<String> _stateVars;
  final Map<String, String> _derivedVars;
  final Set<String> _propVars;
  final Map<String, int> _callVars;
  final Map<String, (int, String)> _destructuredCallVars; // varName -> (callIdx, slot)
  final Set<String> _serverFns;
  final Map<String, LocalHelperFn> _localFns;

  final Set<String> _locals = {};
  final Set<String> _derivedActive = {};
  final Set<String> usedDart = {};
  final Set<String> usedModules = {};
  bool _needsAsync = false;

  DartToJs({
    required List<JsxNode> jsxNodes,
    required Set<String> stateVars,
    required Map<String, String> derivedVars,
    required Set<String> propVars,
    required Map<String, int> callVars,
    Map<String, (int, String)> destructuredCallVars = const {},
    required Set<String> serverFns,
    Map<String, LocalHelperFn> localFns = const {},
  })  : _jsxNodes = jsxNodes,
        _stateVars = stateVars,
        _derivedVars = derivedVars,
        _propVars = propVars,
        _callVars = callVars,
        _destructuredCallVars = destructuredCallVars,
        _serverFns = serverFns,
        _localFns = localFns;

  HandlerOut emitHandler(String? rawCode, String defaultParam) {
    final code = (rawCode ?? '').trim();
    final prevAsync = _needsAsync;
    _needsAsync = false;

    var paramName = defaultParam;
    var bodyRaw = code;

    // Support:
    //  1) () => expr   or (e) => expr   or (e) => { ... }
    //  2) () { ... }   or (e) { ... }
    //  3) e => expr    or e => { ... }
    //  4) localHelperName (reference to component local function)
    final parsedLambda = _parseDartLambda(code);
    if (parsedLambda != null) {
      if (parsedLambda.$1.isNotEmpty) {
        paramName = parsedLambda.$1.first;
      }
      bodyRaw = parsedLambda.$2;
    } else if (_localFns.containsKey(code)) {
      bodyRaw = '$code()';
    }

    final savedLocals = Set<String>.from(_locals);
    _locals.add(paramName);

    String bodyJs;
    if (bodyRaw.startsWith('{') && bodyRaw.endsWith('}')) {
      bodyJs = emitBlockBody(
        bodyRaw.substring(1, bodyRaw.length - 1),
        returnLast: defaultParam == 'el',
      );
    } else {
      final exprJs = emitExpr(bodyRaw);
      bodyJs = defaultParam == 'el' ? 'return $exprJs;' : '$exprJs;';
    }

    _locals
      ..clear()
      ..addAll(savedLocals);

    final wasAsync = _needsAsync;
    _needsAsync = prevAsync || wasAsync;
    final prefix = wasAsync ? 'async ' : '';
    return HandlerOut('$prefix(s, p, $paramName) => { $bodyJs }', wasAsync);
  }

  String emitBlockBody(String raw, {bool returnLast = false}) {
    final stmts = Analyzer.splitTopStatements(raw);
    if (stmts.isEmpty) return '';
    final out = <String>[];
    for (var i = 0; i < stmts.length; i++) {
      final s = emitStmt(stmts[i], asReturn: returnLast && i == stmts.length - 1);
      if (s.isNotEmpty) out.add(s);
    }
    return out.join(' ');
  }

  String emitStmt(String raw, {bool asReturn = false}) {
    var st = raw.trim();
    if (st.endsWith(';')) st = st.substring(0, st.length - 1).trim();
    if (st.isEmpty) return '';

    if (st == 'return') return 'return;';
    if (st.startsWith('return ') || st.startsWith('return(')) {
      return 'return ${emitExpr(st.substring(6).trim())};';
    }
    if (st.startsWith('throw ')) {
      return 'throw ${emitExpr(st.substring(6).trim())};';
    }
    if (st.startsWith('if') &&
        st.length > 2 &&
        st.substring(2).trimLeft().startsWith('(')) {
      return _emitIfChain(st, asReturn);
    }
    if (st.startsWith('try') &&
        st.length > 3 &&
        st.substring(3).trimLeft().startsWith('{')) {
      return _emitTryCatch(st);
    }
    if (st.startsWith('for') &&
        st.length > 3 &&
        st.substring(3).trimLeft().startsWith('(')) {
      return _emitForLoop(st);
    }
    if (st.startsWith('while') &&
        st.length > 5 &&
        st.substring(5).trimLeft().startsWith('(')) {
      final open = st.indexOf('(');
      final (cond, after) = Analyzer.readParens(st, open);
      final rest = st.substring(after).trim();
      final body = rest.startsWith('{') && rest.endsWith('}')
          ? emitBlockBody(rest.substring(1, rest.length - 1))
          : emitStmt(rest);
      return 'while (${emitExpr(cond)}) { $body }';
    }

    // Local variable declaration inside handler: final/var/Type x = expr
    final declMatch = RegExp(
      r'^(?:final|var|(?:String|int|double|num|bool|dynamic|Object|Dict|List<[^>]+>|Map<[^>]+>)\??)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([\s\S]+)$',
    ).firstMatch(st);
    if (declMatch != null) {
      final name = declMatch.group(1)!;
      final rhs = emitExpr(declMatch.group(2)!.trim());
      _locals.add(name);
      return 'let $name = $rhs;';
    }

    final exprJs = emitExpr(st);
    return asReturn ? 'return $exprJs;' : '$exprJs;';
  }

  String _emitIfChain(String st, bool asReturn) {
    final open = st.indexOf('(');
    final (cond, afterCond) = Analyzer.readParens(st, open);
    var p = Analyzer.skipWsAndComments(st, afterCond);
    String thenJs;
    int afterThen;
    if (p < st.length && st[p] == '{') {
      final close = Analyzer.findMatchingBrace(st, p);
      thenJs = emitBlockBody(st.substring(p + 1, close), returnLast: asReturn);
      afterThen = close + 1;
    } else {
      final elseIdx = _findTopKeyword(st, p, 'else');
      final bodyStr = elseIdx >= 0 ? st.substring(p, elseIdx) : st.substring(p);
      thenJs = emitStmt(bodyStr, asReturn: asReturn);
      afterThen = elseIdx >= 0 ? elseIdx : st.length;
    }

    var out = 'if (${emitExpr(cond)}) { $thenJs }';
    p = Analyzer.skipWsAndComments(st, afterThen);
    if (st.startsWith('else', p) &&
        (p + 4 >= st.length || !_isIdentChar(st.codeUnitAt(p + 4)))) {
      p = Analyzer.skipWsAndComments(st, p + 4);
      final rest = st.substring(p).trim();
      if (rest.startsWith('if') && rest.substring(2).trimLeft().startsWith('(')) {
        out += ' else ${_emitIfChain(rest, asReturn)}';
      } else if (rest.startsWith('{') && rest.endsWith('}')) {
        out += ' else { ${emitBlockBody(rest.substring(1, rest.length - 1), returnLast: asReturn)} }';
      } else {
        out += ' else { ${emitStmt(rest, asReturn: asReturn)} }';
      }
    }
    return out;
  }

  String _emitTryCatch(String st) {
    final open = st.indexOf('{');
    final close = Analyzer.findMatchingBrace(st, open);
    final tryBody = emitBlockBody(st.substring(open + 1, close));
    var p = Analyzer.skipWsAndComments(st, close + 1);
    var out = 'try { $tryBody }';

    // Handle `on SomeType catch (e)` or `catch (e)`
    if (st.startsWith('on ', p)) {
      final catchIdx = st.indexOf('catch', p);
      if (catchIdx >= 0) p = catchIdx;
    }
    if (st.startsWith('catch', p)) {
      p += 5;
      p = Analyzer.skipWsAndComments(st, p);
      var errVar = '__err';
      if (p < st.length && st[p] == '(') {
        final (params, afterP) = Analyzer.readParens(st, p);
        final first = params.split(',').first.trim();
        if (first.isNotEmpty) errVar = first;
        p = Analyzer.skipWsAndComments(st, afterP);
      }
      if (p < st.length && st[p] == '{') {
        final cClose = Analyzer.findMatchingBrace(st, p);
        final saved = Set<String>.from(_locals);
        _locals.add(errVar);
        final catchBody = emitBlockBody(st.substring(p + 1, cClose));
        _locals
          ..clear()
          ..addAll(saved);
        out += ' catch ($errVar) { $catchBody }';
        p = Analyzer.skipWsAndComments(st, cClose + 1);
      }
    }
    if (st.startsWith('finally', p)) {
      final fOpen = st.indexOf('{', p);
      if (fOpen >= 0) {
        final fClose = Analyzer.findMatchingBrace(st, fOpen);
        final finBody = emitBlockBody(st.substring(fOpen + 1, fClose));
        out += ' finally { $finBody }';
      }
    }
    return out;
  }

  String _emitForLoop(String st) {
    final open = st.indexOf('(');
    final (head, afterHead) = Analyzer.readParens(st, open);
    final rest = st.substring(afterHead).trim();
    final saved = Set<String>.from(_locals);

    // for-in: `for (final item in items)` or `for (var item in items)`
    final forIn = RegExp(
      r'^(?:final|var|[A-Za-z_][A-Za-z0-9_.<>?]*)\s+([A-Za-z_][A-Za-z0-9_]*)\s+in\s+([\s\S]+)$',
    ).firstMatch(head.trim());
    String out;
    if (forIn != null) {
      final v = forIn.group(1)!;
      final iter = emitExpr(forIn.group(2)!.trim());
      _locals.add(v);
      final body = rest.startsWith('{') && rest.endsWith('}')
          ? emitBlockBody(rest.substring(1, rest.length - 1))
          : emitStmt(rest);
      out = 'for (const $v of ($iter || [])) { $body }';
    } else {
      final parts = head.split(';');
      final init = parts.isNotEmpty ? emitStmt(parts[0]).replaceAll(RegExp(r';$'), '') : '';
      final cond = parts.length > 1 ? emitExpr(parts[1].trim()) : '';
      final step = parts.length > 2 ? emitExpr(parts[2].trim()) : '';
      final body = rest.startsWith('{') && rest.endsWith('}')
          ? emitBlockBody(rest.substring(1, rest.length - 1))
          : emitStmt(rest);
      out = 'for ($init; $cond; $step) { $body }';
    }
    _locals
      ..clear()
      ..addAll(saved);
    return out;
  }

  // ---- Expressions ----

  String emitExpr(String raw) {
    var expr = raw.trim();
    if (expr.isEmpty) return 'null';

    // Unwrap balanced outer parentheses if they wrap the whole expr
    while (expr.startsWith('(') &&
        expr.endsWith(')') &&
        _parensWrapWhole(expr)) {
      expr = expr.substring(1, expr.length - 1).trim();
    }

    // Whole JSX placeholder
    final jsxWhole = RegExp(r'^__lyn_jsx__\((\d+)\)$').firstMatch(expr);
    if (jsxWhole != null) {
      usedModules.add('blocks');
      return _emitJsxVNode(_jsxNodes[int.parse(jsxWhole.group(1)!)]);
    }

    // Literals
    if (expr == 'null' || expr == 'true' || expr == 'false') return expr;
    if (RegExp(r'^-?\d+(?:\.\d+)?$').hasMatch(expr)) return expr;

    // Dart string literal (with $var / ${expr} interpolation support!)
    if (_isSingleStringLiteral(expr)) {
      return _emitDartString(expr);
    }

    // Inline lambda expression: `(x) => ...` or `(x, i) => ...` or `() => ...`
    final lambda = _parseDartLambda(expr);
    if (lambda != null) {
      final (params, bodyRaw) = lambda;
      final saved = Set<String>.from(_locals);
      _locals.addAll(params);
      final bodyJs = bodyRaw.startsWith('{') && bodyRaw.endsWith('}')
          ? '{ ${emitBlockBody(bodyRaw.substring(1, bodyRaw.length - 1))} }'
          : '(${emitExpr(bodyRaw)})';
      _locals
        ..clear()
        ..addAll(saved);
      return '(${params.join(', ')}) => $bodyJs';
    }

    // List literal `[...]` (strip optional `<Type>` prefix and `const`)
    var cleanLit = expr;
    if (cleanLit.startsWith('const ')) cleanLit = cleanLit.substring(6).trim();
    final typedList = RegExp(r'^<[^>]+>\s*\[([\s\S]*)\]$').firstMatch(cleanLit);
    if (typedList != null) {
      final items = Analyzer.splitArgs(typedList.group(1)!).map(emitExpr).join(', ');
      return '[$items]';
    }
    if (cleanLit.startsWith('[') &&
        cleanLit.endsWith(']') &&
        _bracketsWrapWhole(cleanLit, '[', ']')) {
      final inner = cleanLit.substring(1, cleanLit.length - 1).trim();
      if (inner.isEmpty) return '[]';
      final items = Analyzer.splitArgs(inner).map((it) {
        final t = it.trim();
        if (t.startsWith('...')) return '...${emitExpr(t.substring(3))}';
        return emitExpr(t);
      }).join(', ');
      return '[$items]';
    }

    // Map literal `{k: v, ...}` (strip optional `<K, V>` prefix)
    final typedMap = RegExp(r'^<[^>]+>\s*\{([\s\S]*)\}$').firstMatch(cleanLit);
    if (typedMap != null) {
      return _emitMapLiteral(typedMap.group(1)!);
    }
    if (cleanLit.startsWith('{') &&
        cleanLit.endsWith('}') &&
        _bracketsWrapWhole(cleanLit, '{', '}')) {
      return _emitMapLiteral(cleanLit.substring(1, cleanLit.length - 1));
    }

    // Assignment: `x = y`, `x += y`, `x -= y`, `x *= y`, `x ??= y`, `a[k] = v`
    final assign = _findTopAssignment(expr);
    if (assign != null) {
      final (lhsRaw, op, rhsRaw) = assign;
      final rhs = emitExpr(rhsRaw);
      // Safe prototype-pollution-guarded indexed write: `a[k] = v`
      final idxMatch = RegExp(r'^(.+)\[([^\]]+)\]$').firstMatch(lhsRaw.trim());
      if (idxMatch != null && op == '=') {
        final obj = emitExpr(idxMatch.group(1)!.trim());
        final key = emitExpr(idxMatch.group(2)!.trim());
        return '(__pe.php.setKey($obj, $key, $rhs), $rhs)';
      }
      final lhs = emitExpr(lhsRaw);
      if (op == '??=') return '($lhs = $lhs ?? $rhs)';
      return '($lhs $op $rhs)';
    }

    // Ternary `cond ? a : b`
    final ternary = _splitTopTernary(expr);
    if (ternary != null) {
      final (c, t, f) = ternary;
      return '(${emitExpr(c)} ? ${emitExpr(t)} : ${emitExpr(f)})';
    }

    // Binary operators in precedence order (lowest to highest)
    for (final ops in const [
      ['??'],
      ['||'],
      ['&&'],
      ['==', '!='],
      ['<=', '>=', '<', '>'],
      ['+', '-'],
      ['~/', '*', '/', '%'],
    ]) {
      final split = _splitTopBinary(expr, ops);
      if (split != null) {
        final (leftRaw, op, rightRaw) = split;
        final l = emitExpr(leftRaw);
        final r = emitExpr(rightRaw);
        if (op == '~/') {
          usedDart.add('intDiv');
          return '__pe.dart.intDiv($l, $r)';
        }
        if (op == '==') return '($l === $r)';
        if (op == '!=') return '($l !== $r)';
        return '($l $op $r)';
      }
    }

    // Postfix `x++` / `x--`
    if ((expr.endsWith('++') || expr.endsWith('--')) && expr.length > 2) {
      final op = expr.substring(expr.length - 2);
      final target = emitExpr(expr.substring(0, expr.length - 2));
      return '($target$op)';
    }

    // Unary `!x`, `-x`, `+x`, `await x`
    if (expr.startsWith('!') && !expr.startsWith('!=')) {
      return '(!${emitExpr(expr.substring(1))})';
    }
    if (expr.startsWith('-') && !expr.startsWith('--')) {
      return '(-${emitExpr(expr.substring(1))})';
    }
    if (expr.startsWith('await ')) {
      _needsAsync = true;
      return '(await ${emitExpr(expr.substring(6))})';
    }

    // Strip Dart type cast `expr as Type` and null assertion `expr!`
    final asIdx = _findTopKeyword(expr, 0, 'as');
    if (asIdx > 0) {
      return emitExpr(expr.substring(0, asIdx).trim());
    }
    if (expr.endsWith('!') && !expr.endsWith('!=') && expr.length > 1) {
      return emitExpr(expr.substring(0, expr.length - 1).trim());
    }

    // `Page.path`
    if (expr == 'Page.path') {
      usedModules.add('nav');
      return '(window.location.pathname)';
    }

    // `Page.redirect(url, external: ...)` (H-09: sameOrigin: true unless external: true!)
    final pageRedir = RegExp(
      r'^Page\.(redirect|redirectLocal)\s*\(([\s\S]*)\)$',
    ).firstMatch(expr);
    if (pageRedir != null) {
      usedModules.add('nav');
      final args = Analyzer.splitArgs(pageRedir.group(2)!);
      final url = args.isNotEmpty ? emitExpr(args[0]) : "''";
      String? extExpr;
      if (pageRedir.group(1) == 'redirect') {
        for (var i = 1; i < args.length; i++) {
          final a = args[i].trim();
          if (a.startsWith('external:')) {
            extExpr = emitExpr(a.substring('external:'.length));
          }
        }
      }
      final sameOrigin = extExpr == null ? 'true' : '!($extExpr)';
      return '__lyn.navigate($url, { replace: true, sameOrigin: $sameOrigin })';
    }

    // `Page.title(val)` / `Page.head(html)` inside handler
    final pageTitle = RegExp(r'^Page\.title\s*\(([\s\S]*)\)$').firstMatch(expr);
    if (pageTitle != null) {
      usedDart.add('str');
      return '(document.title = __pe.dart.str(${emitExpr(pageTitle.group(1)!)}))';
    }
    final pageHead = RegExp(r'^Page\.head\s*\(([\s\S]*)\)$').firstMatch(expr);
    if (pageHead != null) {
      return '__lyn.head(${emitExpr(pageHead.group(1)!)})';
    }

    // `navigate(url, shallow: true, replace: true, reload: true, title: ...)`
    final navMatch = RegExp(r'^navigate\s*\(([\s\S]*)\)$').firstMatch(expr);
    if (navMatch != null) {
      usedModules.add('nav');
      final args = Analyzer.splitArgs(navMatch.group(1)!);
      final url = args.isNotEmpty ? emitExpr(args[0]) : "'/'";
      if (args.length == 1) return '__lyn.navigate($url)';
      final opts = <String>[];
      for (var i = 1; i < args.length; i++) {
        final a = args[i].trim();
        final nm = RegExp(r'^([a-zA-Z_]\w*)\s*:\s*([\s\S]+)$').firstMatch(a);
        if (nm != null) {
          opts.add('${nm.group(1)}: ${emitExpr(nm.group(2)!)}');
        } else {
          return '__lyn.navigate($url, ${emitExpr(a)})';
        }
      }
      return '__lyn.navigate($url, { ${opts.join(', ')} })';
    }

    // `callObj.run(...)` or destructured `run(...)`
    final callRunMethod = RegExp(r'^([A-Za-z_]\w*)\.run\s*\(([\s\S]*)\)$').firstMatch(expr);
    if (callRunMethod != null && _callVars.containsKey(callRunMethod.group(1))) {
      usedModules.add('call');
      final idx = _callVars[callRunMethod.group(1)]!;
      final rawArgs = callRunMethod.group(2)!.trim();
      final jsArgs = rawArgs.isEmpty
          ? ''
          : ', ${Analyzer.splitArgs(rawArgs).map(emitExpr).join(', ')}';
      return 's.__call($idx$jsArgs)';
    }

    // `callObj.data|status|error|loading|progress`
    final callSlot = RegExp(r'^([A-Za-z_]\w*)\.([a-z]+)$').firstMatch(expr);
    if (callSlot != null &&
        _callVars.containsKey(callSlot.group(1)) &&
        _callSlots.contains(callSlot.group(2))) {
      return 's.${callSlot.group(1)}_${callSlot.group(2)}';
    }

    // Strip Dart type cast `expr as Type` before JS translation
    final castTarget = _stripTopAsCast(expr);
    if (castTarget != null) {
      return emitExpr(castTarget);
    }

    // Destructured `run(...)` call
    final fnCall = _matchTopCall(expr);
    if (fnCall != null) {
      final (callee, argsRaw) = fnCall;
      final argsList = argsRaw.trim().isEmpty
          ? <String>[]
          : Analyzer.splitArgs(argsRaw);

      // Destructured call() runner
      if (_destructuredCallVars.containsKey(callee) &&
          _destructuredCallVars[callee]!.$2 == 'run') {
        usedModules.add('call');
        final idx = _destructuredCallVars[callee]!.$1;
        final jsArgs = argsList.isEmpty
            ? ''
            : ', ${argsList.map(emitExpr).join(', ')}';
        return 's.__call($idx$jsArgs)';
      }

      // Component local helper function
      if (_localFns.containsKey(callee)) {
        final lf = _localFns[callee]!;
        final saved = Set<String>.from(_locals);
        final bindings = <String>[];
        for (var i = 0; i < lf.params.length; i++) {
          final pname = lf.params[i].name;
          final aval = i < argsList.length
              ? emitExpr(argsList[i])
              : (lf.params[i].defaultExpr != null
                  ? emitExpr(lf.params[i].defaultExpr!)
                  : 'null');
          bindings.add('let $pname = $aval;');
          _locals.add(pname);
        }
        final bodyJs = emitBlockBody(lf.body);
        _locals
          ..clear()
          ..addAll(saved);
        return '(() => { ${bindings.join(' ')} $bodyJs })()';
      }

      // Server RPC function call -> automatic `await __lyn.callServer(name, [args])`!
      if (_serverFns.contains(callee)) {
        usedModules.add('server');
        _needsAsync = true;
        final jsArgs = argsList.map(emitExpr).join(', ');
        return '(await __lyn.callServer(${LynJson.quote(callee)}, [$jsArgs]))';
      }

      // Dart-in-the-browser stdlib helper -> `__pe.dart.<fn>(...)`
      if (dartFuncs.contains(callee)) {
        usedDart.add(callee);
        final jsArgs = argsList.map(emitExpr).join(', ');
        return '__pe.dart.$callee($jsArgs)';
      }

      // Standard Dart Math / global browser functions (`int.parse`, `double.parse`, `Math.*`, `fetch`, etc.)
      if (callee == 'urlencode' || callee == 'Uri.encodeComponent' || callee == 'Uri.encodeQueryComponent') {
        return 'encodeURIComponent(String(${argsList.isEmpty ? "''" : emitExpr(argsList.first)} ?? ""))';
      }
      if (callee == 'int.parse' || callee == 'int.tryParse') {
        usedDart.add('toInt');
        return '__pe.dart.toInt(${argsList.isEmpty ? '0' : emitExpr(argsList.first)})';
      }
      if (callee == 'double.parse' || callee == 'double.tryParse') {
        usedDart.add('toDouble');
        return '__pe.dart.toDouble(${argsList.isEmpty ? '0' : emitExpr(argsList.first)})';
      }

      // Method call on receiver: `obj.method(args)`
      final dotIdx = _findLastTopDot(callee);
      if (dotIdx > 0) {
        final recvRaw = callee.substring(0, dotIdx);
        final method = callee.substring(dotIdx + 1);
        final recv = emitExpr(recvRaw);
        final jsArgs = argsList.map(emitExpr).join(', ');
        return _emitMethodCall(recv, method, jsArgs, argsList);
      }

      // Plain JS/browser call (e.g. `setTimeout`, `clearTimeout`, `fetch`, `console.log`, `confirm`, `alert`)
      final jsArgs = argsList.map(emitExpr).join(', ');
      return '$callee($jsArgs)';
    }

    // Indexed access `obj[key]` -> prototype-pollution-safe `__pe.php.at(obj, key, true)` (H-26!)
    final indexExpr = _splitTopIndex(expr);
    if (indexExpr != null) {
      final (objRaw, keyRaw) = indexExpr;
      final obj = emitExpr(objRaw);
      final key = emitExpr(keyRaw);
      return '__pe.php.at($obj, $key, true)';
    }

    // Property access `obj.prop` or null-aware `obj?.prop`
    final propSplit = _splitLastTopProperty(expr);
    if (propSplit != null) {
      final (recvRaw, op, prop) = propSplit;
      final recv = emitExpr(recvRaw);
      if (prop == 'isEmpty') {
        usedDart.add('isEmpty');
        return '__pe.dart.isEmpty($recv)';
      }
      if (prop == 'isNotEmpty') {
        usedDart.add('isNotEmpty');
        return '__pe.dart.isNotEmpty($recv)';
      }
      if (prop == 'message' && _locals.contains(recvRaw)) {
        return '($recv?.message ?? String($recv))';
      }
      if (_unsafeKeys.contains(prop) && !_isBrowserGlobal(recvRaw)) {
        return '__pe.php.at($recv, ${LynJson.quote(prop)}, true)';
      }
      return '$recv$op$prop';
    }

    // Identifier resolution
    if (RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$').hasMatch(expr)) {
      if (_locals.contains(expr)) return expr;
      if (_destructuredCallVars.containsKey(expr)) {
        final (idx, slot) = _destructuredCallVars[expr]!;
        if (slot == 'run') {
          usedModules.add('call');
          return '(...__a) => s.__call($idx, ...__a)';
        }
        return 's.$expr';
      }
      if (_stateVars.contains(expr)) return 's.$expr';
      if (_derivedVars.containsKey(expr)) {
        if (_derivedActive.add(expr)) {
          try {
            return '(${emitExpr(_derivedVars[expr]!)})';
          } finally {
            _derivedActive.remove(expr);
          }
        }
        return 's.$expr';
      }
      if (_propVars.contains(expr)) return 'p.$expr';
      return expr;
    }

    return expr;
  }

  String _emitMethodCall(
    String recv,
    String method,
    String jsArgs,
    List<String> rawArgs,
  ) {
    switch (method) {
      case 'toLowerCase':
        return 'String($recv ?? "").toLowerCase()';
      case 'toUpperCase':
        return 'String($recv ?? "").toUpperCase()';
      case 'trim':
        return 'String($recv ?? "").trim()';
      case 'toString':
        return 'String($recv ?? "")';
      case 'toStringAsFixed':
        return 'Number($recv ?? 0).toFixed(${jsArgs.isEmpty ? '0' : jsArgs})';
      case 'contains':
        usedDart.add('contains');
        return '__pe.dart.contains($recv, ${jsArgs.isEmpty ? '""' : jsArgs})';
      case 'where':
        usedDart.add('filter');
        return '__pe.dart.filter($recv, $jsArgs)';
      case 'toList':
        return 'Array.from($recv || [])';
      case 'add':
        return '($recv.push($jsArgs))';
      case 'remove':
        return '((__i) => __i >= 0 ? $recv.splice(__i, 1) : null)($recv.indexOf($jsArgs))';
      case 'containsKey':
        return 'Object.prototype.hasOwnProperty.call($recv || {}, $jsArgs)';
      case 'padLeft':
        return 'String($recv ?? "").padStart($jsArgs)';
      case 'padRight':
        return 'String($recv ?? "").padEnd($jsArgs)';
      case 'replaceAll':
        usedDart.add('replace');
        return '__pe.dart.replace($recv, $jsArgs)';
      default:
        return '$recv.$method($jsArgs)';
    }
  }

  String _emitMapLiteral(String inner) {
    final trimmed = inner.trim();
    if (trimmed.isEmpty) return '({})';
    final entries = Analyzer.splitArgs(trimmed);
    final parts = <String>[];
    for (final e in entries) {
      final t = e.trim();
      if (t.startsWith('...')) {
        parts.add('...(${emitExpr(t.substring(3))})');
        continue;
      }
      final colon = Analyzer.findTopChar(t, ':');
      if (colon <= 0) continue;
      final kRaw = t.substring(0, colon).trim();
      final vRaw = t.substring(colon + 1).trim();
      final kJs = emitExpr(kRaw);
      final vJs = emitExpr(vRaw);
      parts.add('[$kJs]: $vJs');
    }
    return '({ ${parts.join(', ')} })';
  }

  // ---- Inline JSX -> __pe.h / __pe.frag ----

  String _emitJsxVNode(JsxNode node) {
    if (node is JsxText) {
      return LynJson.quote(_decodeEntities(node.text));
    }
    if (node is JsxExpr) {
      return emitExpr(node.code);
    }
    final el = node as JsxElement;
    if (el.isFragment) {
      final kids = el.children.map(_emitJsxVNode).join(', ');
      return '__pe.frag($kids)';
    }

    // RBAC permission="..." attribute gating (never leaked to DOM!)
    final permAttr = el.attr('permission');
    String buildEl() {
      final attrsParts = <String>[];
      for (final a in el.attrs) {
        if (a.name == 'permission') continue; // Stripped from DOM!
        if (a.isEvent && a.isExpr) {
          final h = emitHandler(a.value, a.name == 'onMount' ? 'el' : 'e');
          attrsParts.add('${LynJson.quote(a.name)}: ${h.code}');
        } else if (a.isBoolShorthand) {
          attrsParts.add('${LynJson.quote(a.name)}: true');
        } else if (a.isExpr) {
          attrsParts.add('${LynJson.quote(a.name)}: ${emitExpr(a.value ?? 'null')}');
        } else {
          attrsParts.add('${LynJson.quote(a.name)}: ${LynJson.quote(_decodeEntities(a.value ?? ''))}');
        }
      }
      final attrsJs = attrsParts.isEmpty ? 'null' : '{ ${attrsParts.join(', ')} }';
      final kids = el.children.map(_emitJsxVNode).toList();
      final args = [LynJson.quote(el.tag), attrsJs, ...kids];
      return '__pe.h(${args.join(', ')})';
    }

    final elJs = buildEl();
    if (permAttr != null && permAttr.value != null) {
      usedDart.add('isAllowed');
      final permExpr = permAttr.isExpr
          ? emitExpr(permAttr.value!)
          : LynJson.quote(permAttr.value!);
      return '(__pe.dart.isAllowed($permExpr) ? $elJs : null)';
    }
    return elJs;
  }

  // ---- Dart string interpolation compiler (`"Hi $name, ${a + b}"`) ----

  String _emitDartString(String lit) {
    var raw = false;
    var s = lit;
    if (s.startsWith('r')) {
      raw = true;
      s = s.substring(1);
    }
    final quote = s[0];
    final isTriple = s.length >= 6 &&
        s.startsWith(quote * 3) &&
        s.endsWith(quote * 3);
    final inner = isTriple
        ? s.substring(3, s.length - 3)
        : s.substring(1, s.length - 1);

    if (raw || !inner.contains(r'$')) {
      final unescaped = raw ? inner : _unescapeDartString(inner);
      return LynJson.quote(unescaped);
    }

    // Parse interpolations `$ident` and `${expr}` into JS template or concatenation
    final parts = <String>[];
    final buf = StringBuffer();
    var i = 0;

    void flush() {
      if (buf.isNotEmpty) {
        parts.add(LynJson.quote(buf.toString()));
        buf.clear();
      }
    }

    while (i < inner.length) {
      final ch = inner[i];
      if (ch == '\\' && i + 1 < inner.length) {
        final next = inner[i + 1];
        switch (next) {
          case 'n':
            buf.write('\n');
          case 'r':
            buf.write('\r');
          case 't':
            buf.write('\t');
          case r'$':
            buf.write(r'$');
          case '\\':
            buf.write('\\');
          case "'":
            buf.write("'");
          case '"':
            buf.write('"');
          default:
            buf.write(next);
        }
        i += 2;
        continue;
      }
      if (ch == r'$') {
        if (i + 1 < inner.length && inner[i + 1] == '{') {
          flush();
          var p = i + 2;
          var depth = 1;
          while (p < inner.length && depth > 0) {
            if (inner[p] == "'" || inner[p] == '"') {
              p = Analyzer.skipString(inner, p);
              continue;
            }
            if (inner[p] == '{') depth++;
            else if (inner[p] == '}') depth--;
            p++;
          }
          final interpExpr = inner.substring(i + 2, p - 1);
          usedDart.add('str');
          parts.add('__pe.dart.str(${emitExpr(interpExpr)})');
          i = p;
          continue;
        }
        if (i + 1 < inner.length && _isIdentStart(inner.codeUnitAt(i + 1))) {
          flush();
          var p = i + 1;
          while (p < inner.length && _isIdentChar(inner.codeUnitAt(p))) {
            p++;
          }
          final ident = inner.substring(i + 1, p);
          usedDart.add('str');
          parts.add('__pe.dart.str(${emitExpr(ident)})');
          i = p;
          continue;
        }
      }
      buf.write(ch);
      i++;
    }
    flush();
    if (parts.isEmpty) return '""';
    if (parts.length == 1) return parts.first;
    return '(${parts.join(' + ')})';
  }

  // ---- Structural helpers ----

  static (List<String>, String)? _parseDartLambda(String code) {
    final t = code.trim();
    // Form 1: `(params) => body` or `(params) { body }` or `async (params) ...`
    var s = t;
    if (s.startsWith('async ')) s = s.substring(6).trim();
    if (s.startsWith('(')) {
      final (paramsRaw, after) = Analyzer.readParens(s, 0);
      var p = Analyzer.skipWsAndComments(s, after);
      if (s.startsWith('async', p) &&
          (p + 5 >= s.length || !_isIdentChar(s.codeUnitAt(p + 5)))) {
        p = Analyzer.skipWsAndComments(s, p + 5);
      }
      if (p + 1 < s.length && s[p] == '=' && s[p + 1] == '>') {
        final body = s.substring(p + 2).trim();
        return (_extractLambdaParams(paramsRaw), body);
      }
      if (p < s.length && s[p] == '{' && _bracketsWrapWhole(s.substring(p), '{', '}')) {
        return (_extractLambdaParams(paramsRaw), s.substring(p).trim());
      }
    }
    // Form 2: `e => expr` or `e => { ... }`
    final m = RegExp(r'^([A-Za-z_][A-Za-z0-9_]*)\s*=>\s*([\s\S]+)$').firstMatch(s);
    if (m != null) {
      return ([m.group(1)!], m.group(2)!.trim());
    }
    return null;
  }

  static List<String> _extractLambdaParams(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return const [];
    return Analyzer.splitArgs(t).map((p) {
      final parts = p.trim().split(RegExp(r'\s+'));
      return parts.last;
    }).toList();
  }

  static bool _isSingleStringLiteral(String s) {
    var p = 0;
    if (s.startsWith('r') && s.length >= 3 && (s[1] == "'" || s[1] == '"')) {
      p = 1;
    }
    if (p >= s.length || (s[p] != "'" && s[p] != '"')) return false;
    return Analyzer.skipString(s, p) == s.length;
  }

  static String _unescapeDartString(String s) {
    final sb = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (s[i] == '\\' && i + 1 < s.length) {
        switch (s[i + 1]) {
          case 'n':
            sb.write('\n');
          case 'r':
            sb.write('\r');
          case 't':
            sb.write('\t');
          case r'$':
            sb.write(r'$');
          case '\\':
            sb.write('\\');
          case "'":
            sb.write("'");
          case '"':
            sb.write('"');
          default:
            sb.write(s[i + 1]);
        }
        i++;
      } else {
        sb.write(s[i]);
      }
    }
    return sb.toString();
  }

  static bool _parensWrapWhole(String s) => _bracketsWrapWhole(s, '(', ')');

  static bool _bracketsWrapWhole(String s, String open, String close) {
    if (!s.startsWith(open) || !s.endsWith(close)) return false;
    var depth = 0;
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'" || ch == '"') {
        i = Analyzer.skipString(s, i) - 1;
        continue;
      }
      if (ch == open) depth++;
      else if (ch == close) {
        depth--;
        if (depth == 0 && i < s.length - 1) return false;
      }
    }
    return depth == 0;
  }

  static (String, String, String)? _findTopAssignment(String s) {
    var paren = 0;
    var bracket = 0;
    var brace = 0;
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'" || ch == '"') {
        i = Analyzer.skipString(s, i) - 1;
        continue;
      }
      if (ch == '(') paren++;
      else if (ch == ')') paren--;
      else if (ch == '[') bracket++;
      else if (ch == ']') bracket--;
      else if (ch == '{') brace++;
      else if (ch == '}') brace--;
      else if (paren == 0 && bracket == 0 && brace == 0) {
        for (final op in const ['??=', '+=', '-=', '*=', '/=']) {
          if (s.startsWith(op, i)) {
            return (s.substring(0, i).trim(), op, s.substring(i + op.length).trim());
          }
        }
        if (ch == '=' &&
            (i == 0 || !const {'=', '!', '<', '>'}.contains(s[i - 1])) &&
            (i + 1 >= s.length || (s[i + 1] != '=' && s[i + 1] != '>'))) {
          return (s.substring(0, i).trim(), '=', s.substring(i + 1).trim());
        }
      }
    }
    return null;
  }

  static (String, String, String)? _splitTopTernary(String s) {
    var paren = 0;
    var bracket = 0;
    var brace = 0;
    var qPos = -1;
    var ternaryDepth = 0;
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'" || ch == '"') {
        i = Analyzer.skipString(s, i) - 1;
        continue;
      }
      if (ch == '(') paren++;
      else if (ch == ')') paren--;
      else if (ch == '[') bracket++;
      else if (ch == ']') bracket--;
      else if (ch == '{') brace++;
      else if (ch == '}') brace--;
      else if (paren == 0 && bracket == 0 && brace == 0) {
        if (ch == '?' &&
            (i + 1 >= s.length || (s[i + 1] != '?' && s[i + 1] != '.')) &&
            (i == 0 || s[i - 1] != '?')) {
          if (qPos < 0) {
            qPos = i;
          } else {
            ternaryDepth++;
          }
        } else if (ch == ':' && qPos >= 0) {
          if (ternaryDepth == 0) {
            return (
              s.substring(0, qPos).trim(),
              s.substring(qPos + 1, i).trim(),
              s.substring(i + 1).trim(),
            );
          }
          ternaryDepth--;
        }
      }
    }
    return null;
  }

  static (String, String, String)? _splitTopBinary(String s, List<String> ops) {
    var paren = 0;
    var bracket = 0;
    var brace = 0;
    (int, String)? lastHit;
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'" || ch == '"') {
        i = Analyzer.skipString(s, i) - 1;
        continue;
      }
      if (ch == '(') paren++;
      else if (ch == ')') paren--;
      else if (ch == '[') bracket++;
      else if (ch == ']') bracket--;
      else if (ch == '{') brace++;
      else if (ch == '}') brace--;
      else if (paren == 0 && bracket == 0 && brace == 0) {
        for (final op in ops) {
          if (!s.startsWith(op, i)) continue;
          // Avoid matching part of a longer operator
          if (op == '+' && (s.startsWith('++', i) || s.startsWith('+=', i))) continue;
          if (op == '-' && (s.startsWith('--', i) || s.startsWith('-=', i))) continue;
          if (op == '<' && s.startsWith('<=', i)) continue;
          if (op == '>' && (s.startsWith('>=', i) || (i > 0 && s[i - 1] == '='))) continue;
          if (op == '/' && (s.startsWith('/=', i) || (i > 0 && s[i - 1] == '~'))) continue;
          if (op == '*' && s.startsWith('*=', i)) continue;
          if (op == '??' && s.startsWith('??=', i)) continue;
          // Unary +/- check
          if ((op == '+' || op == '-') && i == 0) continue;
          if (op == '+' || op == '-') {
            final before = s.substring(0, i).trimRight();
            if (before.isEmpty ||
                const {'(', '[', '{', ',', ':', '?', '=', '+', '-', '*', '/', '%', '&', '|', '!'}.contains(before[before.length - 1])) {
              continue;
            }
          }
          lastHit = (i, op);
          i += op.length - 1;
          break;
        }
      }
    }
    if (lastHit == null) return null;
    final (idx, op) = lastHit;
    return (s.substring(0, idx).trim(), op, s.substring(idx + op.length).trim());
  }

  static String? _stripTopAsCast(String s) {
    var paren = 0;
    var bracket = 0;
    var brace = 0;
    for (var i = 0; i < s.length - 3; i++) {
      final ch = s[i];
      if (ch == "'" || ch == '"') {
        i = Analyzer.skipString(s, i) - 1;
        continue;
      }
      if (ch == '(') paren++;
      else if (ch == ')') paren--;
      else if (ch == '[') bracket++;
      else if (ch == ']') bracket--;
      else if (ch == '{') brace++;
      else if (ch == '}') brace--;
      else if (paren == 0 && bracket == 0 && brace == 0 && s.startsWith(' as ', i)) {
        final rhs = s.substring(i + 4).trim();
        if (RegExp(r'^[A-Za-z_][A-Za-z0-9_.<>?,\s]*$').hasMatch(rhs)) {
          return s.substring(0, i).trim();
        }
      }
    }
    return null;
  }

  static (String, String)? _matchTopCall(String s) {
    if (!s.endsWith(')')) return null;
    var depth = 0;
    var open = -1;
    for (var i = s.length - 1; i >= 0; i--) {
      final ch = s[i];
      if (ch == "'" || ch == '"') {
        // Walk backwards cautiously? Better: scan forwards to find matching open paren for final ')'
        open = _findMatchingOpenParenForEnd(s);
        break;
      }
      if (ch == ')') depth++;
      else if (ch == '(') {
        depth--;
        if (depth == 0) {
          open = i;
          break;
        }
      }
    }
    if (open <= 0) return null;
    final callee = s.substring(0, open).trim();
    if (callee.isEmpty) return null;
    if (const {'if', 'for', 'while', 'switch', 'catch', 'return'}.contains(callee)) {
      return null;
    }
    // Callee must have NO top-level whitespace or binary operators outside balanced ()/[]
    var p = 0;
    var b = 0;
    for (var i = 0; i < callee.length; i++) {
      final ch = callee[i];
      if (ch == "'" || ch == '"') {
        i = Analyzer.skipString(callee, i) - 1;
        continue;
      }
      if (ch == '(') p++;
      else if (ch == ')') p--;
      else if (ch == '[') b++;
      else if (ch == ']') b--;
      else if (p == 0 && b == 0) {
        if (!RegExp(r'[A-Za-z0-9_$.?]').hasMatch(ch)) {
          return null;
        }
      }
    }
    if (p != 0 || b != 0) return null;
    return (callee, s.substring(open + 1, s.length - 1));
  }

  static int _findMatchingOpenParenForEnd(String s) {
    final stack = <int>[];
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'" || ch == '"') {
        i = Analyzer.skipString(s, i) - 1;
        continue;
      }
      if (ch == '(') {
        stack.add(i);
      } else if (ch == ')') {
        if (stack.isEmpty) return -1;
        final open = stack.removeLast();
        if (i == s.length - 1) return open;
      }
    }
    return -1;
  }

  static (String, String)? _splitTopIndex(String s) {
    if (!s.endsWith(']')) return null;
    var depth = 0;
    var open = -1;
    for (var i = s.length - 1; i >= 0; i--) {
      if (s[i] == ']') depth++;
      else if (s[i] == '[') {
        depth--;
        if (depth == 0) {
          open = i;
          break;
        }
      }
    }
    if (open <= 0) return null;
    return (s.substring(0, open).trim(), s.substring(open + 1, s.length - 1).trim());
  }

  static (String, String, String)? _splitLastTopProperty(String s) {
    final idx = _findLastTopDot(s);
    if (idx <= 0 || idx >= s.length - 1) return null;
    final isNullAware = s[idx - 1] == '?';
    final recv = s.substring(0, isNullAware ? idx - 1 : idx).trim();
    final prop = s.substring(idx + 1).trim();
    if (!RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$').hasMatch(prop)) return null;
    return (recv, isNullAware ? '?.' : '.', prop);
  }

  static int _findLastTopDot(String s) {
    var paren = 0;
    var bracket = 0;
    var brace = 0;
    var last = -1;
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'" || ch == '"') {
        i = Analyzer.skipString(s, i) - 1;
        continue;
      }
      if (ch == '(') paren++;
      else if (ch == ')') paren--;
      else if (ch == '[') bracket++;
      else if (ch == ']') bracket--;
      else if (ch == '{') brace++;
      else if (ch == '}') brace--;
      else if (ch == '.' &&
          paren == 0 &&
          bracket == 0 &&
          brace == 0 &&
          !(i + 1 < s.length && s[i + 1] == '.')) {
        last = i;
      }
    }
    return last;
  }

  static int _findTopKeyword(String s, int from, String kw) {
    var paren = 0;
    var bracket = 0;
    var brace = 0;
    for (var i = from; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'" || ch == '"') {
        i = Analyzer.skipString(s, i) - 1;
        continue;
      }
      if (ch == '(') paren++;
      else if (ch == ')') paren--;
      else if (ch == '[') bracket++;
      else if (ch == ']') bracket--;
      else if (ch == '{') brace++;
      else if (ch == '}') brace--;
      else if (paren == 0 &&
          bracket == 0 &&
          brace == 0 &&
          s.startsWith(kw, i) &&
          (i == 0 || !_isIdentChar(s.codeUnitAt(i - 1))) &&
          (i + kw.length >= s.length || !_isIdentChar(s.codeUnitAt(i + kw.length)))) {
        return i;
      }
    }
    return -1;
  }

  static String _decodeEntities(String s) => s.replaceAllMapped(
        RegExp(r'&([a-zA-Z]+|#\d+|#x[0-9a-fA-F]+);'),
        (m) {
          final key = m.group(1)!;
          if (_htmlEntities.containsKey(key)) return _htmlEntities[key]!;
          if (key.startsWith('#x')) {
            final code = int.tryParse(key.substring(2), radix: 16);
            if (code != null) return String.fromCharCode(code);
          } else if (key.startsWith('#')) {
            final code = int.tryParse(key.substring(1));
            if (code != null) return String.fromCharCode(code);
          }
          return m.group(0)!;
        },
      );

  static bool _isBrowserGlobal(String recv) => const {
        'window', 'document', 'console', 'navigator', 'location', 'history',
        'localStorage', 'sessionStorage', 'Math', 'JSON', 'Date', 'e', 'el',
      }.contains(recv);

  static bool _isIdentStart(int c) =>
      (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;

  static bool _isIdentChar(int c) =>
      _isIdentStart(c) || (c >= 48 && c <= 57);
}
