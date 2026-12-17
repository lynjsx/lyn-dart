/// Writes the JavaScript of what the browser computes again: expressions, handlers and markup, backed by tree-shaken
/// `__pe.dart.*` helpers and the prototype-pollution-safe `__pe.php.at`/`setKey` (H-26).
///
/// With every read it notes what the page must bring ([Needs]), and the formula of when some state leads there. So what
/// is sent is what the JavaScript reads, and nothing else.
library;

import '../core/json_util.dart';
import 'bdd.dart';
import 'dart_ast.dart';
import 'flow.dart';
import 'jsx_ast.dart';

/// What browser code reads from the server, each with the formula of when it does.
class Needs {
  /// A local, or one field of it (null: all of it).
  final Map<(Val, String?), int> values = {};
  final Map<Decision, int> decisions = {};

  /// Locals read by code that runs later, with what they held when it was written.
  final List<(String, Bind, int)> later = [];

  void value(Bdd bdd, Val v, String? field, int when) => values[(v, field)] = bdd.or(values[(v, field)] ?? Bdd.no, when);
  void decision(Bdd bdd, Decision d, int when) => decisions[d] = bdd.or(decisions[d] ?? Bdd.no, when);

  /// Adds what [other] needs, if the code that needs it runs at [moment] and only when [when].
  void add(Bdd bdd, Needs other, int when, int moment) {
    other.values.forEach((k, f) => value(bdd, k.$1, k.$2, bdd.and(when, bdd.at(moment, f))));
    other.decisions.forEach((d, f) => decision(bdd, d, bdd.and(when, bdd.at(moment, f))));
    later.addAll(other.later);
  }
}

/// A function being written.
class _Fn {
  /// It runs while the browser renders: it can't wait for the server.
  final bool render;
  bool awaits = false;

  /// The names its code gives another value.
  final Set<String> assigned;
  _Fn(this.render, this.assigned);
}

/// Where code stands.
class At {
  Scope scope;

  /// When code comes here.
  int reach;
  final _Fn _fn;

  /// Functions of a handler that wait for the server.
  final Set<String> _async;
  At._(this.scope, this.reach, this._fn, this._async);
  At copy({int? reach}) => At._(scope, reach ?? this.reach, _fn, _async);
}

class _Piece {
  final String name;
  String js = '';
  final Needs needs = Needs();
  bool hoisted = false;
  _Piece(this.name);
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

  static const Set<String> _reserved = {
    's', 'p', 'arguments', 'class', 'debugger', 'default', 'delete', 'enum', 'eval', 'export', 'extends', 'function',
    'implements', 'import', 'instanceof', 'interface', 'let', 'package', 'private', 'protected', 'public', 'static',
    'super', 'this', 'typeof', 'var', 'void', 'with', 'yield', 'await', 'async', 'new', 'in', 'window', 'document',
  };

  final Flow flow;
  final Bdd _bdd;
  final Set<String> usedDart = {};
  final Set<String> usedModules = {};

  /// The component is rendered again when the page's address changes.
  bool usedPath = false;
  Needs needs = Needs();

  final Map<Val, String> _keys = Map.identity();
  final Set<String> _keyNames = {};
  final Map<Val, _Piece> _derived = Map.identity();
  final Map<Val, _Piece> _fns = Map.identity();
  final Map<Val, bool> _isAsync = Map.identity();
  final List<String> _definitions = [];
  final Set<String> _names = {};

  DartToJs(this.flow) : _bdd = flow.bdd;

  /// The functions and values that several places share.
  String get definitions => _definitions.join();

  At at(Scope scope, int reach) => At._(scope, reach, _Fn(true, const {}), {});

  /// The name of a local in the island's props.
  String keyOf(Val v) => _keys[v] ??= () {
        var name = v.name;
        for (var i = 2; !_keyNames.add(name); i++) {
          name = '${v.name}__$i';
        }
        return name;
      }();

  String _fresh(String name) {
    var out = '\$$name';
    for (var i = 2; !_names.add(out); i++) {
      out = '\$$name$i';
    }
    return out;
  }

  static String _local(String name) => _reserved.contains(name) ? '$name\$' : name;

  Never _error(String message, Node e) => throw flow.error(message, e.line);

  void _needValue(Val v, String? field, At a) {
    if (a.reach != Bdd.no) needs.value(_bdd, v, field, a.reach);
  }

  /// [write], for code that is only reached when [when].
  String _in(At a, int when, String Function(At) write) {
    final b = a.copy(reach: _bdd.and(a.reach, when));
    final out = write(b);
    if (b.scope.moment != a.scope.moment) a.scope = a.scope.at(b.scope.moment);
    return out;
  }

  /// Handlers run while other things happen: after this, the state may be another.
  void _changed(At a) {
    if (a.scope.handler) a.scope = a.scope.at(flow.newMoment());
  }

  int _truth(Expr e, At a) =>
      flow.truth(e, a.scope.handler && !Flow.pure(e) ? a.scope.at(flow.newMoment()) : a.scope);

  // --- conditions ----------------------------------------------------------------------------------------------------

  /// A condition. The server decides the parts of it that read no state: of those the browser gets the answer.
  String cond(Expr e, At a) {
    e = Flow.bare(e);
    if (e is Lit) return _lit(e.value);
    if (flow.decidable(e, a.scope)) {
      if (e is Ident) return expr(e, a);
      if (e is Call && (e.function == 'isAllowed' || e.function == 'is_allowed') && e.args.every((x) => Flow.bare(x.value) is Lit)) {
        usedDart.add('isAllowed');
        return '__pe.dart.isAllowed(${e.args.map((x) => expr(x.value, a)).join(', ')})';
      }
      final d = flow.decision(e, a.scope);
      if (a.reach != Bdd.no) needs.decision(_bdd, d, a.reach);
      if (a.scope.handler) _readLater(e, a.scope);
      return 'p.${d.name}';
    }
    final name = flow.tooLate(e, a.scope);
    if (name != null && a.reach != Bdd.no) {
      _error('This condition reads "$name", which is set where a return that depends on state may keep the server from coming. '
          'Set it before that return', e);
    }
    switch (e) {
      case Unary(op: '!'):
        return '(!${cond(e.value, a)})';
      case Bin(op: '&&' || '||'):
        final t = _truth(e.left, a);
        final l = cond(e.left, a);
        final r = _in(a, e.op == '&&' ? t : _bdd.not(t), (b) => cond((e as Bin).right, b));
        return '($l ${e.op} $r)';
      case Bin(op: '&' || '|'):
        return '(${cond(e.left, a)} ${e.op * 2} ${cond(e.right, a)})';
      case Bin(op: '^'):
        return '(${cond(e.left, a)} !== ${cond(e.right, a)})';
      case Ternary() || SwitchExpr():
        final t = Flow.choice(e);
        if (t is Ternary) return _ternary(t.cond, a, (b) => cond(t.then, b), (b) => cond(t.orElse, b));
        return _expr(e, a);
      default:
        return _expr(e, a);
    }
  }

  String _ternary(Expr c, At a, String Function(At) then, String Function(At) orElse) {
    final t = _truth(c, a);
    final test = cond(c, a);
    return '($test ? ${_in(a, t, then)} : ${_in(a, _bdd.not(t), orElse)})';
  }

  /// Notes the locals [e] reads, for code that runs later.
  void _readLater(Node e, Scope s) {
    if (e is Ident && !s.bound.containsKey(e.name)) {
      final bind = s.env[e.name];
      if (bind != null) needs.later.add((e.name, bind, e.line));
    }
    for (final k in e.kids) {
      _readLater(k, s);
    }
  }

  // --- expressions ---------------------------------------------------------------------------------------------------

  static String _lit(Object? v) => v is String
      ? LynJson.quote(v)
      : v is double && v == v.roundToDouble() && v.abs() < 1e15
          ? '${v.toInt()}'
          : '$v';

  String _dart(String helper, List<String> args) {
    usedDart.add(helper);
    return '__pe.dart.$helper(${args.join(', ')})';
  }

  String expr(Expr e, At a) {
    if (e is Unary && e.op == '!' || e is Bin && (e.op == '&&' || e.op == '||')) return cond(e, a);
    if (e is Bin && const {'&', '|', '^'}.contains(e.op) && flow.boolean(e, a.scope)) return cond(e, a);
    return _expr(e, a);
  }

  String _expr(Expr e, At a) {
    switch (e) {
      case Lit(:final value):
        return _lit(value);
      case Str(:final parts):
        return '(${[
          if (parts.first is! String) '""',
          for (final p in parts) p is String ? LynJson.quote(p) : _dart('str', [expr(p as Expr, a)]),
        ].join(' + ')})';
      case Ident():
        return _ident(e, a);
      case Wrapped(:final value):
        return expr(value, a);
      case Prop():
        return _prop(e, a);
      case Index(:final target, :final key):
        final k = Flow.bare(key);
        if (k is Lit && k.value is String) {
          final field = _field(target, k.value as String, a);
          if (field != null) return '__pe.php.at($field, ${_lit(k.value)}, true)';
        }
        return '__pe.php.at(${expr(target, a)}, ${expr(key, a)}, true)';
      case Call():
        return _call(e, a);
      case Unary(:final op, :final value):
        return '($op${expr(value, a)})';
      case Bin():
        return _bin(e, a);
      case Ternary(:final cond, :final then, :final orElse):
        return _ternary(cond, a, (b) => expr(then, b), (b) => expr(orElse, b));
      case SwitchExpr():
        final t = e.asTernary;
        if (t == null) _error('This switch takes its value apart, which the browser can\'t do: compare with constants, or use ?:', e);
        return expr(t, a);
      case IsTest():
        return _isTest(e, a);
      case Assign():
        return _assign(e, a);
      case Step():
        final t = _target(e.target, a);
        _changed(a);
        return e.prefix ? '(${e.op}$t)' : '($t${e.op})';
      case Await():
        final v = expr(e.value, a);
        if (v.startsWith('(await ')) return v;
        _wait(e, a);
        return '(await $v)';
      case Throw():
        return '(() => { throw ${_thrown(e.value, a)}; })()';
      case Lambda():
        return lambda(e, a);
      case ListLit():
        return '[${e.items.map((i) => _item(i, a)).join(', ')}]';
      case MapLit():
        return e.items.isEmpty ? '({})' : '({ ${e.items.map((i) => _entry(i, a)).join(', ')} })';
      case KeyValue() || IfItem() || ForItem() || Spread():
        return _item(e, a);
      case RecordLit():
        _error('A record can\'t be used in the browser: use a list or a map', e);
      case Cascade():
        final b = a.copy()..scope = a.scope.binding(const {});
        final target = expr(e.target, a);
        _cascades.add(_fresh('c'));
        final sections = e.sections.map((x) => '${expr(x, b)};').join(' ');
        return '((${_cascades.last}) => { $sections return ${_cascades.removeLast()}; })($target)';
      case Cascaded():
        return _cascades.last;
      case Jsx():
        usedModules.add('blocks');
        return vnode(flow.jsx[e.id], a);
    }
  }

  final List<String> _cascades = [];

  String _item(Expr e, At a) {
    switch (e) {
      case Spread():
        return '...(${expr(e.value, a)} || [])';
      case IfItem():
        return '...${_ternary(e.cond, a, (b) => '[${_item(e.then, b)}]', (b) => e.orElse == null ? '[]' : '[${_item(e.orElse!, b)}]')}';
      case ForItem():
        final b = a.copy()..scope = a.scope.binding({e.name: null});
        return '...Array.from(${expr(e.iterable, a)} || []).flatMap((${_local(e.name)}) => [${_item(e.item, b)}])';
      default:
        return expr(e, a);
    }
  }

  String _entry(Expr e, At a) {
    switch (e) {
      case KeyValue():
        return '[${expr(e.key, a)}]: ${expr(e.value, a)}';
      case Spread():
        return '...(${expr(e.value, a)})';
      case IfItem():
        return '...${_ternary(e.cond, a, (b) => '({ ${_entry(e.then, b)} })', (b) => e.orElse == null ? '({})' : '({ ${_entry(e.orElse!, b)} })')}';
      case ForItem():
        final b = a.copy()..scope = a.scope.binding({e.name: null});
        return '...Object.assign({}, ...Array.from(${expr(e.iterable, a)} || []).map((${_local(e.name)}) => ({ ${_entry(e.item, b)} })))';
      default:
        _error('Expected a key and a value', e);
    }
  }

  String _bin(Bin e, At a) {
    final op = e.op;
    if (op == '??') {
      final l = expr(e.left, a);
      return '($l ?? ${expr(e.right, a)})';
    }
    final l = expr(e.left, a), r = expr(e.right, a);
    switch (op) {
      case '==' || '!=':
        final nothing = Flow.bare(e.left) is Lit && l == 'null' || Flow.bare(e.right) is Lit && r == 'null';
        return nothing ? '($l $op $r)' : '($l $op= $r)';
      case '~/':
        return _dart('intDiv', [l, r]);
      default:
        return '($l $op $r)';
    }
  }

  String _isTest(IsTest e, At a) {
    final v = expr(e.value, a);
    final base = e.type.replaceAll('?', '').split('<').first;
    final js = switch (base) {
      'String' => '(typeof $v === "string")',
      'num' || 'double' => '(typeof $v === "number")',
      'int' => 'Number.isInteger($v)',
      'bool' => '(typeof $v === "boolean")',
      'List' || 'Iterable' => 'Array.isArray($v)',
      'Map' || 'Dict' => '(((v) => v !== null && typeof v === "object" && !Array.isArray(v))($v))',
      _ => _error('The browser doesn\'t know the type ${e.type}', e),
    };
    return e.negated ? '(!$js)' : js;
  }

  // --- names ---------------------------------------------------------------------------------------------------------

  String _ident(Ident e, At a) {
    final name = e.name;
    if (a.scope.bound.containsKey(name)) return _local(name);
    final bind = a.scope.env[name];
    if (bind == null) {
      if (flow.serverFns.contains(name)) return '((...a) => ${_rpc(e, '...a', a)})';
      return name;
    }
    if (a.scope.handler) needs.later.add((name, bind, e.line));
    return _val(bind.val, e, a);
  }

  /// The value of a local of the component.
  String value(Val v, Node e, At a) => _val(v, e, a);

  String _val(Val v, Node e, At a) {
    switch (v.kind) {
      case VK.state:
        return 's.${v.name}';
      case VK.call:
        _error('"${v.name}" is the handle of call(): read ${v.name}.data, .status, .error, .loading or .progress', e);
      case VK.run:
        usedModules.add('call');
        return '((...a) => s.__call(${v.index}, ...a))';
      case VK.unset:
        return 'null';
      case VK.server:
        if (v.constant != null && !v.mutated) return _lit(v.constant!.value);
        _needValue(v, null, a);
        return 'p.${keyOf(v)}';
      case VK.fn:
        return '((...a) => ${_callFn(v, '...a', e, a)})';
      case VK.lost:
        if (a.reach == Bdd.no) return 'null';
        throw flow.error(
            '"${v.name}" ${v.why}${v.why.contains('record') ? '' : ', so the browser can\'t compute it again when the state changes. Give it its value with one expression, or with "=" in if/else'}',
            v.line);
      case VK.leaf:
      case VK.cond:
        return _derivedJs(v, a);
    }
  }

  String _derivedJs(Val v, At a) {
    var d = _derived[v];
    if (d == null) {
      final outer = needs;
      d = _Piece(_fresh(v.name.replaceAll(RegExp(r'[^\w$]'), '')));
      needs = d.needs;
      try {
        final b = at(v.kind == VK.leaf ? v.scope : v.test!.scope, Bdd.yes);
        if (v.kind == VK.leaf) {
          d.js = '(${expr(v.expr!, b)})';
        } else {
          final t = v.test!.truth;
          final test = cond(v.test!.expr, b);
          final then = _val(v.then!, v.test!.expr, b.copy(reach: _bdd.and(t, v.thenEnds)));
          final orElse = _val(v.orElse!, v.test!.expr, b.copy(reach: _bdd.and(_bdd.not(t), v.elseEnds)));
          d.js = '($test ? $then : $orElse)';
        }
      } finally {
        needs = outer;
      }
      if (d.js.length > 120) {
        d.hoisted = true;
        _definitions.add('const ${d.name} = (s, p) => ${d.js}; ');
      }
      _derived[v] = d;
    }
    needs.add(_bdd, d.needs, a.reach, a.scope.moment);
    return d.hoisted ? '${d.name}(s, p)' : d.js;
  }

  /// [target] as what a field is read from, when only that field of it is sent.
  String? _field(Expr target, String name, At a) {
    final t = Flow.bare(target);
    if (t is! Ident || a.scope.bound.containsKey(t.name)) return null;
    final bind = a.scope.env[t.name];
    if (bind == null || bind.val.kind != VK.server || bind.val.mutated) return null;
    if (a.scope.handler) needs.later.add((t.name, bind, t.line));
    _needValue(bind.val, name, a);
    return 'p.${keyOf(bind.val)}';
  }

  String _prop(Prop e, At a) {
    final t = Flow.bare(e.target);
    if (t is Ident && !a.scope.bound.containsKey(t.name)) {
      if (t.name == 'Page' && e.name == 'path') {
        usedModules.add('nav');
        usedPath = true;
        return '(window.location.pathname)';
      }
      if (t.name == 'LynNode' && e.name == 'empty') return 'null';
      final v = a.scope.env[t.name]?.val;
      if (v != null && v.kind == VK.call) {
        if (_callSlots.contains(e.name)) return 's.${v.name}_${e.name}';
        if (e.name == 'run') {
          usedModules.add('call');
          return '((...a) => s.__call(${v.index}, ...a))';
        }
      }
    }
    final recv = expr(e.target, a);
    switch (e.name) {
      case 'isEmpty' || 'isNotEmpty':
        return _dart(e.name, [recv]);
      case 'first':
        return '__pe.php.at($recv, 0, true)';
      case 'last':
        return '((v) => v[v.length - 1])($recv || [])';
      case 'message' when t is Ident && a.scope.bound.containsKey(t.name):
        return '($recv?.message ?? String($recv))';
    }
    final browser = t is Ident && (Flow.browserGlobals.contains(t.name) || t.name == 'e' || t.name == 'el');
    if (_unsafeKeys.contains(e.name) && !browser) return '__pe.php.at($recv, ${LynJson.quote(e.name)}, true)';
    return '$recv${e.nullAware ? '?.' : '.'}${e.name}';
  }

  // --- assignments ---------------------------------------------------------------------------------------------------

  /// What is on the left of an assignment.
  String _target(Expr e, At a) {
    e = Flow.bare(e);
    if (e is Ident && !a.scope.bound.containsKey(e.name)) {
      final v = a.scope.env[e.name]?.val;
      if (v != null && v.kind != VK.state && v.kind != VK.server && v.kind != VK.unset) {
        _error(
            v.kind == VK.fn || v.kind == VK.run || v.kind == VK.call
                ? '"${e.name}" can\'t get another value in the browser'
                : '"${e.name}" is computed from state, so a handler can\'t set it: set the state it comes from',
            e);
      }
      if (v != null && v.kind == VK.unset) _error('"${e.name}" is set by a handler, so it has to be state: var ${e.name} = state(...)', e);
    }
    return expr(e, a);
  }

  String _assign(Assign e, At a) {
    final target = Flow.bare(e.target);
    if (target is Index) {
      final obj = expr(target.target, a);
      final key = expr(target.key, a);
      var value = expr(e.value, a);
      if (e.op != '=') value = _combined('__pe.php.at($obj, $key, true)', e, value, a);
      _changed(a);
      return '(__pe.php.setKey($obj, $key, $value), $value)';
    }
    final value = expr(e.value, a);
    final t = _target(target, a);
    final js = const {'=', '+=', '-=', '*=', '/=', '%='}.contains(e.op) ? '($t ${e.op} $value)' : '($t = ${_combined(t, e, value, a)})';
    _changed(a);
    return js;
  }

  String _combined(String old, Assign e, String value, At a) {
    final op = e.op.substring(0, e.op.length - 1);
    if (op == '~/') return _dart('intDiv', [old, value]);
    if ((op == '&' || op == '|') && flow.boolean(e.value, a.scope)) return '($old ${op * 2} $value)';
    return '($old $op $value)';
  }

  String _thrown(Expr e, At a) {
    final b = Flow.bare(e);
    if (b is Call && b.function != null && RegExp(r'(Exception|Error)$').hasMatch(b.function!) && a.scope.env[b.function] == null) {
      return 'new Error(${b.args.isEmpty ? '' : expr(b.args.first.value, a)})';
    }
    return expr(e, a);
  }

  // --- calls ---------------------------------------------------------------------------------------------------------

  void _wait(Node e, At a) {
    if (a._fn.render) {
      _error('This code runs in the browser whenever the state changes, so it can\'t wait for the server: call it in a handler', e);
    }
    a._fn.awaits = true;
  }

  String _rpc(Node e, String args, At a) {
    final name = e is Ident ? e.name : (e as Call).function!;
    if (a._fn.render) {
      if (a.reach == Bdd.no) return 'null';
      _error(
          '$name() runs on the server, and this is computed in the browser when the state changes. Keep its result in a local '
          'before any if or return that depends on state, or call it in a handler and keep the result in state',
          e);
    }
    usedModules.add('server');
    a._fn.awaits = true;
    _changed(a);
    return '(await __lyn.callServer(${LynJson.quote(name)}, [$args]))';
  }

  /// Whether a function of the component waits for the server.
  bool isAsync(Val v) {
    final known = _isAsync[v];
    if (known != null) return known;
    _isAsync[v] = false;
    final fn = v.expr as Lambda;
    bool waits(Node e, Set<String> bound) {
      if (e is Await) return true;
      if (e is Lambda) return false;
      if (e is Call && e.function != null && !bound.contains(e.function)) {
        final b = v.env[e.function]?.val;
        if (b == null && flow.serverFns.contains(e.function)) return true;
        if (b != null && b.kind == VK.fn && b != v && isAsync(b)) return true;
      }
      return e.kids.any((k) => waits(k, bound));
    }

    final bound = {...fn.params.map((x) => x.name)};
    return _isAsync[v] = (fn.expr != null ? <Node>[fn.expr!] : fn.body!).any((k) => waits(k, bound));
  }

  String _callFn(Val v, String args, Node e, At a) {
    if (a.reach == Bdd.no) return 'null';
    var d = _fns[v];
    if (d == null) {
      d = _fns[v] = _Piece(_fresh(v.name));
      final fn = v.expr as Lambda;
      final outer = needs;
      needs = d.needs;
      final b = At._(Scope(v.env, before: v.scope.before).inHandler(flow.newMoment()), Bdd.yes, _Fn(false, _assignedIn(fn)), {});
      try {
        final (params, body) = _function(fn, b);
        d.js = '${b._fn.awaits ? 'async ' : ''}(${['s', 'p', ...params].join(', ')}) => $body';
      } finally {
        needs = outer;
      }
      _definitions.add('const ${d.name} = ${d.js}; ');
    }
    if (d.js.isNotEmpty) needs.add(_bdd, d.needs, _bdd.server(a.reach), 0);
    final call = '${d.name}(${['s', 'p', if (args.isNotEmpty) args].join(', ')})';
    _changed(a);
    if (!isAsync(v)) return call;
    if (a._fn.render) _error('${v.name}() waits for the server, so it can\'t be called where the browser renders: call it in a handler', e);
    a._fn.awaits = true;
    return '(await $call)';
  }

  /// The arguments for a function of the component, in the order of its parameters.
  String _argsFor(Lambda fn, Call e, At a) {
    final named = fn.params.where((x) => x.named).map((x) => x.name).toList();
    if (named.isEmpty) return e.args.map((x) => expr(x.value, a)).join(', ');
    final out = <String>[];
    final given = {for (final x in e.args) if (x.name != null) x.name!: x.value};
    final plain = e.args.where((x) => x.name == null).toList();
    var i = 0;
    for (final x in fn.params) {
      final v = x.named ? given[x.name] : i < plain.length ? plain[i++].value : null;
      out.add(v == null ? 'undefined' : expr(v, a));
    }
    return out.join(', ');
  }

  /// Functions that call what they are given before they return.
  static const _now = {
    'map', 'where', 'any', 'every', 'firstWhere', 'lastWhere', 'forEach', 'fold', 'reduce', 'sort', 'expand', 'filter',
    'find', 'indexWhere', 'removeWhere', 'retainWhere', 'takeWhile', 'skipWhile', 'flatMap', 'some',
  };

  String _args(List<Arg> args, At a, {bool now = false}) => args.map((x) {
        final v = Flow.bare(x.value);
        return v is Lambda ? lambda(v, a, now: now) : expr(x.value, a);
      }).join(', ');

  String _call(Call e, At a) {
    final callee = Flow.bare(e.callee);
    if (callee is Ident) {
      final f = callee.name;
      if (a.scope.bound.containsKey(f)) {
        final js = '${_local(f)}(${_args(e.args, a)})';
        _changed(a);
        if (!a._async.contains(f)) return js;
        a._fn.awaits = true;
        return '(await $js)';
      }
      final bind = a.scope.env[f];
      if (bind != null) {
        final v = bind.val;
        switch (v.kind) {
          case VK.fn:
            final args = _argsFor(v.expr as Lambda, e, a);
            return _callFn(v, args, e, a);
          case VK.run:
            usedModules.add('call');
            final args = e.args.map((x) => ', ${expr(x.value, a)}').join();
            _changed(a);
            return 's.__call(${v.index}$args)';
          case VK.server:
            _error('"$f" is a function the server has, so the browser can\'t call it', e);
          default:
            return '(${_val(v, e, a)})(${_args(e.args, a)})';
        }
      }
      return _global(f, e, a);
    }
    if (callee is Prop) {
      final t = Flow.bare(callee.target);
      final owner = t is Ident && !a.scope.bound.containsKey(t.name) ? t.name : null;
      final v = owner == null ? null : a.scope.env[owner]?.val;
      if (v != null && v.kind == VK.call && callee.name == 'run') {
        usedModules.add('call');
        final args = e.args.map((x) => ', ${expr(x.value, a)}').join();
        _changed(a);
        return 's.__call(${v.index}$args)';
      }
      if (v == null && owner != null) {
        final js = _static(owner, callee.name, e, a);
        if (js != null) return js;
      }
      return _method(expr(callee.target, a), callee, e, a);
    }
    final js = '(${expr(e.callee, a)})(${_args(e.args, a)})';
    _changed(a);
    return js;
  }

  /// A function that is none of the component's.
  String _global(String f, Call e, At a) {
    if (flow.serverFns.contains(f)) {
      if (e.args.any((x) => x.name != null)) _error('$f() is called on the server from here: give its arguments without names', e);
      final args = e.args.map((x) => expr(x.value, a)).join(', ');
      return _rpc(e, args, a);
    }
    if (dartFuncs.contains(f)) {
      if (f == 'get' && e.args.length >= 2) {
        final k = Flow.bare(e.args[1].value);
        if (k is Lit && k.value is String) {
          final field = _field(e.args.first.value, k.value as String, a);
          if (field != null) {
            return _dart('get', [field, _lit(k.value), for (final x in e.args.skip(2)) expr(x.value, a)]);
          }
        }
      }
      return _dart(f, e.args.map((x) {
        final v = Flow.bare(x.value);
        return v is Lambda ? lambda(v, a, now: true) : expr(x.value, a);
      }).toList());
    }
    switch (f) {
      case 'urlencode':
        return 'encodeURIComponent(String(${e.args.isEmpty ? "''" : expr(e.args.first.value, a)} ?? ""))';
      case 'navigate':
        usedModules.add('nav');
        final url = e.args.isEmpty ? "'/'" : expr(e.args.first.value, a);
        final rest = e.args.skip(1).toList();
        _changed(a);
        if (rest.isEmpty) return '__lyn.navigate($url)';
        if (rest.first.name == null) return '__lyn.navigate($url, ${expr(rest.first.value, a)})';
        return '__lyn.navigate($url, { ${rest.map((x) => '${x.name}: ${expr(x.value, a)}').join(', ')} })';
      case 'print':
        return 'console.log(${_args(e.args, a)})';
      case 'LynNode':
        _error('LynNode(...) can\'t be made in the browser: write the markup, or html={...}', e);
    }
    if (RegExp(r'(Exception|Error)$').hasMatch(f)) return _thrown(e, a);
    final js = '$f(${_args(e.args, a)})';
    _changed(a);
    return js;
  }

  /// owner.name(...) for a name that is not a local: Page.title(...), int.parse(...)
  String? _static(String owner, String name, Call e, At a) {
    String first([String none = "''"]) => e.args.isEmpty ? none : expr(e.args.first.value, a);
    switch ('$owner.$name') {
      case 'Uri.encodeComponent' || 'Uri.encodeQueryComponent':
        return 'encodeURIComponent(String(${first()} ?? ""))';
      case 'int.parse' || 'int.tryParse':
        return _dart('toInt', [first('0')]);
      case 'double.parse' || 'double.tryParse' || 'num.parse' || 'num.tryParse':
        return _dart('toDouble', [first('0')]);
      case 'Page.redirect' || 'Page.redirectLocal':
        usedModules.add('nav');
        final external = e.args.where((x) => x.name == 'external' && name == 'redirect').firstOrNull;
        // (H-09: only this site, unless the code says otherwise)
        final sameOrigin = external == null ? 'true' : '!(${expr(external.value, a)})';
        return '__lyn.navigate(${first()}, { replace: true, sameOrigin: $sameOrigin })';
      case 'Page.title':
        return '(document.title = ${_dart('str', [first()])})';
      case 'Page.head':
        return '__lyn.head(${first()})';
      case 'DateTime.now' || 'LynNode.raw':
        _error('$owner.$name() can\'t be used in the browser${owner == 'DateTime' ? ': compute the time on the server, or use Date.now()' : ': write the markup, or html={...}'}', e);
    }
    return null;
  }

  String _method(String recv, Prop callee, Call e, At a) {
    final method = callee.name;
    final args = _args(e.args, a, now: _now.contains(method));
    if (Flow.mutators.contains(method) || !Flow.pure(e)) _changed(a);
    final dot = callee.nullAware ? '?.' : '.';
    switch (method) {
      case 'toLowerCase' || 'toUpperCase' || 'trim':
        return 'String($recv ?? "").$method()';
      case 'toString':
        return 'String($recv ?? "")';
      case 'toStringAsFixed':
        return 'Number($recv ?? 0).toFixed(${args.isEmpty ? '0' : args})';
      case 'contains':
        return _dart('contains', [recv, args.isEmpty ? '""' : args]);
      case 'where':
        return _dart('filter', [recv, args]);
      case 'toList':
        return 'Array.from($recv || [])';
      case 'add':
        return '($recv.push($args))';
      case 'remove':
        return '((i) => i >= 0 ? $recv.splice(i, 1) : null)($recv.indexOf($args))';
      case 'containsKey':
        return 'Object.prototype.hasOwnProperty.call($recv || {}, $args)';
      case 'padLeft':
        return 'String($recv ?? "").padStart($args)';
      case 'padRight':
        return 'String($recv ?? "").padEnd($args)';
      case 'replaceAll':
        return _dart('replace', [recv, args]);
      case 'any':
        return '$recv${dot}some($args)';
      default:
        return '$recv$dot$method($args)';
    }
  }

  // --- functions -----------------------------------------------------------------------------------------------------

  Set<String> _assignedIn(Node e) {
    final out = <String>{};
    void walk(Node n) {
      if (n is Assign) {
        final t = Flow.bare(n.target);
        if (t is Ident) out.add(t.name);
      }
      if (n is Step) {
        final t = Flow.bare(n.target);
        if (t is Ident) out.add(t.name);
      }
      n.kids.forEach(walk);
    }

    walk(e);
    return out;
  }

  /// The parameters and the body of [fn], written at [b] (whose function it is).
  (List<String>, String) _function(Lambda fn, At b, {bool returnLast = false}) {
    final params = <String>[];
    for (final x in fn.params) {
      params.add(x.defaultValue == null ? _local(x.name) : '${_local(x.name)} = ${expr(x.defaultValue!, b)}');
    }
    b.scope = b.scope.binding({for (final x in fn.params) x.name: null});
    if (fn.expr != null) {
      final e = fn.expr!;
      return (params, b._fn.render || e is! Assign ? '(${expr(e, b)})' : '{ ${expr(e, b)}; }');
    }
    return (params, '{ ${statements(fn.body!, b, returnLast: returnLast)} }');
  }

  String lambda(Lambda fn, At a, {bool now = false}) {
    final b = At._(a.scope, a.reach, _Fn(a._fn.render, _assignedIn(fn)), {...a._async});
    if (a.scope.handler && !now) {
      // It may run later
      b
        ..scope = a.scope.at(flow.newMoment())
        ..reach = _bdd.server(a.reach);
    }
    final (params, body) = _function(fn, b);
    return '${b._fn.awaits ? 'async ' : ''}(${params.join(', ')}) => $body';
  }

  /// The handler of an event: `(s, p, e) => { ... }`.
  String handler(Expr code, At a, {bool mount = false}) {
    final b = At._(a.scope.inHandler(flow.newMoment()), _bdd.server(a.reach), _Fn(false, _assignedIn(code)), {});
    final e = Flow.bare(code);
    final param = mount ? 'el' : 'e';
    if (e is Lambda) {
      final own = e.params.isEmpty ? param : _local(e.params.first.name);
      final (_, body) = _function(e, b, returnLast: mount);
      final js = body.startsWith('{') ? body : mount ? '{ return $body; }' : '{ $body; }';
      return '${b._fn.awaits ? 'async ' : ''}(s, p, $own) => $js';
    }
    if (e is Ident && !b.scope.bound.containsKey(e.name)) {
      final v = b.scope.env[e.name]?.val;
      if (v != null && (v.kind == VK.fn || v.kind == VK.run)) {
        final takes = v.kind == VK.fn && (v.expr as Lambda).params.isNotEmpty;
        final call = v.kind == VK.run ? 's.__call(${v.index})' : _callFn(v, takes ? param : '', e, b);
        if (v.kind == VK.run) usedModules.add('call');
        return '${b._fn.awaits ? 'async ' : ''}(s, p, $param) => { ${mount ? 'return ' : ''}$call; }';
      }
      if (v == null && flow.serverFns.contains(e.name)) return 'async (s, p, $param) => { ${_rpc(e, '', b)}; }';
    }
    if (e is Prop && e.name == 'run' && e.target is Ident && b.scope.env[(e.target as Ident).name]?.val.kind == VK.call) {
      usedModules.add('call');
      return '(s, p, $param) => { s.__call(${b.scope.env[(e.target as Ident).name]!.val.index}); }';
    }
    b.scope = b.scope.binding({param: null});
    final js = expr(code, b);
    return '${b._fn.awaits ? 'async ' : ''}(s, p, $param) => { ${mount ? 'return ' : ''}$js; }';
  }

  /// The function of a call(): `async (s, p, ...args) => ...`
  String callback(Expr code, At a) {
    final b = At._(a.scope.inHandler(flow.newMoment()), _bdd.server(a.reach), _Fn(false, _assignedIn(code)), {});
    final e = Flow.bare(code);
    if (e is Lambda) {
      final (params, body) = _function(e, b);
      return 'async (${['s', 'p', ...params].join(', ')}) => $body';
    }
    if (e is Ident) {
      final v = b.scope.env[e.name]?.val;
      if (v != null && v.kind == VK.fn) return 'async (s, p, ...a) => ${_callFn(v, '...a', e, b)}';
    }
    return 'async (s, p, ...a) => (${expr(code, b)})(...a)';
  }

  // --- statements ----------------------------------------------------------------------------------------------------

  String statements(List<Stmt> list, At a, {bool returnLast = false}) {
    final out = <String>[];
    for (var i = 0; i < list.length; i++) {
      final js = _statement(list[i], a, returnLast && i == list.length - 1);
      if (js.isNotEmpty) out.add(js);
    }
    return out.join(' ');
  }

  String _statement(Stmt s, At a, bool returned) {
    switch (s) {
      case VarDecl():
        final out = <String>[];
        for (final (name, init) in s.vars) {
          int? known;
          var js = 'null';
          if (init != null) {
            final e = Flow.bare(init);
            if (!a._fn.assigned.contains(name) && flow.boolean(init, a.scope)) known = _truth(init, a);
            js = expr(init, a);
            if (e is Lambda && js.startsWith('async ')) a._async.add(name);
          }
          a.scope = a.scope.binding({name: known});
          out.add('let ${_local(name)} = $js;');
        }
        return out.join(' ');
      case RecordDecl():
        _error('A record can\'t be taken apart in the browser: use a list or a map', s);
      case FnDecl():
        a.scope = a.scope.binding({s.name: null});
        final js = lambda(s.fn, a);
        if (js.startsWith('async ')) a._async.add(s.name);
        return 'const ${_local(s.name)} = $js;';
      case ExprStmt():
        final e = Flow.bare(s.expr);
        if (e is Throw) {
          final js = 'throw ${_thrown(e.value, a)};';
          a.reach = Bdd.no;
          return js;
        }
        final js = expr(s.expr, a);
        return returned ? 'return $js;' : '$js;';
      case Return():
        final js = s.value == null ? 'return;' : 'return ${expr(s.value!, a)};';
        a.reach = Bdd.no;
        return js;
      case If():
        return _ifJs(s.cond, a, (b) => statements(s.then, b, returnLast: returned),
            s.orElse == null ? null : (b) => statements(s.orElse!, b, returnLast: returned));
      case Block():
        return '{ ${_inside(a, (b) => statements(s.body, b, returnLast: returned))} }';
      case Switch():
        var subject = s.subject;
        var first = '';
        if (!Flow.pure(subject)) {
          final name = _fresh('w');
          first = 'let $name = ${expr(subject, a)}; ';
          a.scope = a.scope.binding({name: null});
          subject = Ident(subject.src, subject.start, subject.end, name)..made = name;
        }
        final ifs = identical(subject, s.subject) ? flow.casesOf(s) : s.asIfs(subject);
        if (ifs == null) {
          _error('This switch can\'t run in the browser: compare with constants, and end its cases without break or continue inside', s);
        }
        return '$first${statements(ifs, a, returnLast: returned)}';
      case Loop():
        return _loop(s, a);
      case Try():
        final body = _inside(a, (b) => statements(s.body, b));
        _changed(a);
        final out = StringBuffer('try { $body }');
        for (final (names, list) in s.catches.take(1)) {
          final name = names.isEmpty ? 'err' : _local(names.first);
          out.write(' catch ($name) { ${_inside(a, (b) {
            b.scope = b.scope.binding({for (final n in names) n: null});
            return statements(list, b);
          })} }');
        }
        if (s.finallyBody != null) out.write(' finally { ${_inside(a, (b) => statements(s.finallyBody!, b))} }');
        _changed(a);
        return out.toString();
      case Jump():
        return '${s.word};';
    }
  }

  /// Code in a scope of its own, that surely runs (or may have) when [a] does.
  String _inside(At a, String Function(At) write) {
    final b = a.copy();
    final out = write(b);
    if (b.scope.moment != a.scope.moment) a.scope = a.scope.at(b.scope.moment);
    return out;
  }

  String _ifJs(Expr c, At a, String Function(At) then, String Function(At)? orElse) {
    final t = _truth(c, a);
    final test = cond(c, a);
    final yes = a.copy(reach: _bdd.and(a.reach, t));
    final no = a.copy(reach: _bdd.and(a.reach, _bdd.not(t)));
    final moment = a.scope.moment;
    final thenJs = then(yes);
    final elseJs = orElse == null ? '' : orElse(no);
    a.reach = _bdd.or(yes.reach, no.reach);
    if (yes.scope.moment != moment || no.scope.moment != moment) _changed(a);
    return 'if ($test) { $thenJs }${elseJs.isEmpty ? '' : ' else { $elseJs }'}';
  }

  String _loop(Loop s, At a) {
    _changed(a);
    final b = a.copy();
    final String out;
    String body() => statements(s.body, b);
    if (s.iterable != null) {
      final iterable = expr(s.iterable!, a);
      final name = s.name!;
      b.scope = b.scope.binding({name: null});
      out = 'for (${s.declares ? 'const ' : ''}${_local(name)} of ($iterable || [])) { ${body()} }';
    } else if (s.kind == 'for') {
      final init = s.init == null ? '' : _statement(s.init!, b, false).replaceAll(RegExp(r';$'), '');
      _changed(b);
      final test = s.cond == null ? '' : cond(s.cond!, b);
      final steps = s.steps.map((e) => expr(e, b)).join(', ');
      out = 'for ($init; $test; $steps) { ${body()} }';
    } else {
      final test = cond(s.cond!, b);
      _changed(b);
      out = s.kind == 'do' ? 'do { ${body()} } while ($test);' : 'while ($test) { ${body()} }';
    }
    _changed(a);
    return out;
  }

  // --- the body of the component, as far as the browser runs it ------------------------------------------------------

  /// The statements of the body, with [returned] for the returns and [other] for what else matters; '' for the rest.
  /// [seen] is called when the code of a place is written.
  String bodyOf(List<Stmt> list, String Function(Return, Info) returned, String Function(Stmt, Info) other) {
    final out = <String>[];
    for (final s in list) {
      final inf = flow.info[s];
      if (inf == null) continue;
      String branch(List<Stmt>? b) => b == null ? '' : bodyOf(b, returned, other);
      switch (s) {
        case Return():
          out.add(returned(s, inf));
        case If():
          final then = branch(s.then), orElse = branch(s.orElse);
          if (then.isEmpty && orElse.isEmpty) break;
          final test = cond(s.cond, at(inf.test!.scope, inf.reach));
          out.add(then.isEmpty ? 'if (!$test) { $orElse }' : 'if ($test) { $then }${orElse.isEmpty ? '' : ' else { $orElse }'}');
        case Block():
          out.add(branch(s.body));
        case Switch():
          out.add(branch(flow.ifsOf(s)));
        default:
          out.add(other(s, inf));
      }
    }
    return out.where((x) => x.isNotEmpty).join(' ');
  }

  // --- markup --------------------------------------------------------------------------------------------------------

  String vnode(JsxNode node, At a) {
    if (node is JsxText) return LynJson.quote(_decodeEntities(node.text));
    if (node is JsxExpr) return expr(flow.code(node), a);
    final el = node as JsxElement;
    if (el.isFragment) return '__pe.frag(${el.children.map((c) => vnode(c, a)).join(', ')})';
    if (el.isComponent) {
      throw flow.error(
          '<${el.tag}> stands in markup the browser renders again when the state changes, and only the server renders '
          'components. Put it outside what depends on state (for example always there, inside an element whose hidden={...} does)',
          el.line);
    }
    String build(At b) {
      final attrs = <String>[];
      for (final x in el.attrs) {
        if (x.name == 'permission') continue; // Never in the page
        final name = LynJson.quote(x.name);
        if (x.isEvent && x.isExpr) {
          attrs.add('$name: ${handler(flow.code(x), b, mount: x.name == 'onMount')}');
        } else if (x.isBoolShorthand) {
          attrs.add('$name: true');
        } else if (x.isExpr) {
          attrs.add('$name: ${expr(flow.code(x), b)}');
        } else {
          attrs.add('$name: ${LynJson.quote(_decodeEntities(x.value ?? ''))}');
        }
      }
      return '__pe.h(${[
        LynJson.quote(el.tag),
        attrs.isEmpty ? 'null' : '{ ${attrs.join(', ')} }',
        ...el.children.map((c) => vnode(c, b)),
      ].join(', ')})';
    }

    final permission = el.attr('permission');
    if (permission == null) return build(a);
    final e = flow.permission(permission);
    return '(${cond(e, a)} ? ${_in(a, _truth(e, a), build)} : null)';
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

}
