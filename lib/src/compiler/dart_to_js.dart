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

/// How much of a value is read.
enum Part {
  /// All of it
  whole,

  /// How many items it has
  size,

  /// Whether it is null
  nothing,
}

/// What is read: a local, or a place inside it. [path] has the names of fields, and [each] for the items of a list.
class Read {
  static const each = '\u0000';

  /// A [Val], or the parameter of a function ([_Param])
  final Object root;
  final List<String> path;
  final Part part;
  const Read(this.root, this.path, this.part);
  @override
  bool operator ==(Object other) =>
      other is Read && identical(other.root, root) && other.part == part && other.path.join('\u0001') == path.join('\u0001');
  @override
  int get hashCode => Object.hash(identityHashCode(root), part, path.join('\u0001'));
}

/// Where a value comes from, when code comes to it with [reach]: it is sent as far as it is read.
class From {
  final Object root;
  final List<String> path;
  final int reach;
  const From(this.root, this.path, this.reach);
  From field(String name) => From(root, [...path, name], reach);
}

/// A parameter of one of the component's functions: what is read of it is read of what it is called with.
class _Param {
  final int index;
  _Param(this.index);
}

/// What browser code reads from the server, each with the formula of when it does.
class Needs {
  final Map<Read, int> values = {};
  final Map<Decision, int> decisions = {};

  /// Locals read by code that runs later, with what they held when it was written.
  final List<(String, Bind, int)> later = [];

  void value(Bdd bdd, Read read, int when) => values[read] = bdd.or(values[read] ?? Bdd.no, when);
  void decision(Bdd bdd, Decision d, int when) => decisions[d] = bdd.or(decisions[d] ?? Bdd.no, when);

  /// Adds what [other] needs, if the code that needs it runs at [moment] and only when [when].
  void add(Bdd bdd, Needs other, int when, int moment) {
    other.values.forEach((read, f) {
      if (read.root is! _Param) value(bdd, read, bdd.and(when, bdd.at(moment, f)));
    });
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

  /// Where the values of names come from that the code binds itself.
  Map<String, List<From>> _from = const {};

  /// The functions a handler declares itself.
  Map<String, Lambda> _own = const {};
  At._(this.scope, this.reach, this._fn, this._async);
  At copy({int? reach}) => At._(scope, reach ?? this.reach, _fn, _async)
    .._from = _from
    .._own = _own;

  void bind(Map<String, int?> names, [Map<String, List<From>> from = const {}, Map<String, String?> types = const {}]) {
    scope = scope.binding(names, types);
    _own = {..._own}..removeWhere((name, _) => names.containsKey(name));
    _from = {..._from}
      ..removeWhere((name, _) => names.containsKey(name))
      ..addAll(from);
  }
}

/// JavaScript, and where its value comes from, if it is one the server sent.
class _Out {
  final String js;
  final List<From> from;
  const _Out(this.js, [this.from = const []]);
}

class _Piece {
  final String name;
  String js = '';
  List<From> from = const [];
  bool written = false;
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

  void _read(List<From> from, Part part, At a) {
    for (final f in from) {
      final when = _bdd.and(f.reach, a.reach);
      if (when != Bdd.no) needs.value(_bdd, Read(f.root, f.path, part), when);
    }
  }

  /// [out], all of which is used.
  String _all(_Out out, At a) {
    _read(out.from, Part.whole, a);
    return out.js;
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
    return _all(out(e, a), a);
  }

  /// [e], whose value the page shows or makes text of. A double always has its fraction, as in Dart: 5.0
  String shown(Expr e, At a) {
    final js = expr(e, a);
    return flow.typeOf(e, a.scope) == 'double' ? _dart('x_double', [js]) : js;
  }

  /// [e] between tags. What may be a map is shown as Dart writes it: {a: 1}
  String content(Expr e, At a) {
    final js = shown(e, a);
    return _mayBeMap(e, a.scope) ? _dart('x_shown', [js]) : js;
  }

  /// Whether [e] can give a map, or a list with one, as far as the code says it.
  bool _mayBeMap(Expr e, Scope s) {
    final type = flow.typeOf(e, s);
    if (const {'String', 'int', 'double', 'num', 'bool', 'LynNode'}.contains(type)) return false;
    switch (e) {
      case Lit() || Str() || Jsx():
        return false;
      case Wrapped(:final value):
        return _mayBeMap(value, s);
      case Ternary(:final then, :final orElse):
        return _mayBeMap(then, s) || _mayBeMap(orElse, s);
      case Bin(op: '??' || '+', :final left, :final right):
        return _mayBeMap(left, s) || _mayBeMap(right, s);
      case Bin():
        return false;
      case ListLit(:final items):
        return items.any((i) => _mayBeMap(i, s));
      case IfItem(:final then, :final orElse):
        return _mayBeMap(then, s) || orElse != null && _mayBeMap(orElse, s);
      case ForItem(:final item):
        return _mayBeMap(item, s);
      // rows.map((r) => <li>…</li>).toList(), and the same as a function
      case Call(callee: Prop(name: 'toList', :final target), args: []):
        return _mayBeMap(target, s);
      case Call(:final callee, :final args) when args.isNotEmpty && (callee is Prop && callee.name == 'map' || callee is Ident && callee.name == 'map'):
        final f = Flow.bare(args.last.value);
        return !(f is Lambda && f.expr != null && Flow.bare(f.expr!) is Jsx);
      default:
        return true;
    }
  }

  /// [e], of which the caller says what it reads.
  _Out out(Expr e, At a) {
    switch (e) {
      case Wrapped(:final value):
        return out(value, a);
      case Ident():
        return _ident(e, a);
      case Prop():
        return _prop(e, a);
      case Index(:final target, :final key):
        final t = out(target, a);
        final k = Flow.bare(key);
        final name = k is Lit && k.value is String ? k.value as String : Read.each;
        return _Out('__pe.php.at(${t.js}, ${expr(key, a)}, true)', [for (final f in t.from) f.field(name)]);
      case Call():
        return _call(e, a);
      case Ternary(:final cond, :final then, :final orElse):
        final from = <From>[];
        _Out side(Expr x, At b) {
          final o = flow.boolean(x, b.scope) ? _Out(expr(x, b)) : out(x, b);
          from.addAll(o.from);
          return o;
        }
        final js = _ternary(cond, a, (b) => side(then, b).js, (b) => side(orElse, b).js);
        return _Out(js, from);
      case SwitchExpr():
        final t = e.asTernary;
        if (t == null) _error('This switch takes its value apart, which the browser can\'t do: compare with constants, or use ?:', e);
        return out(t, a);
      case Bin(op: '??', :final left, :final right):
        final l = out(left, a), r = out(right, a);
        return _Out('(${l.js} ?? ${r.js})', [...l.from, ...r.from]);
      default:
        return _Out(_expr(e, a));
    }
  }

  String _expr(Expr e, At a) {
    switch (e) {
      case Lit(:final value):
        return _lit(value);
      case Str(:final parts):
        return '(${[
          if (parts.first is! String) '""',
          for (final p in parts) p is String ? LynJson.quote(p) : _text(p as Expr, a),
        ].join(' + ')})';
      case Unary(:final op, :final value):
        return '($op${expr(value, a)})';
      case Bin():
        return _bin(e, a);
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
        if (v.startsWith('(await ') && v.endsWith(')')) return v;
        _wait(e, a);
        return '(await $v)';
      case Throw():
        return '(() => { throw ${_thrown(e.value, a)}; })()';
      case Lambda():
        return lambda(e, a);
      case ListLit():
        final list = '[${e.items.map((i) => _item(i, a)).join(', ')}]';
        return e.isSet ? 'Array.from(new Set($list))' : list;
      case MapLit():
        return e.items.isEmpty ? '({})' : '({ ${e.items.map((i) => _entry(i, a)).join(', ')} })';
      case KeyValue() || IfItem() || ForItem() || Spread():
        return _item(e, a);
      case RecordLit():
        return '[${e.items.map((i) => expr(i, a)).join(', ')}]';
      case Cascade():
        final b = a.copy();
        final target = expr(e.target, a);
        _cascades.add(_fresh('c'));
        final sections = e.sections.map((x) => '${expr(x, b)};').join(' ');
        return '((${_cascades.last}) => { $sections return ${_cascades.removeLast()}; })($target)';
      case Cascaded():
        return _cascades.last;
      case Jsx():
        usedModules.add('blocks');
        return vnode(flow.jsx[e.id], a);
      case Wrapped() || Ident() || Prop() || Index() || Call() || Ternary() || SwitchExpr():
        return _all(out(e, a), a);
    }
  }

  /// [e] as part of a string.
  String _text(Expr e, At a) {
    final type = flow.typeOf(e, a.scope);
    final js = expr(e, a);
    if (type == 'String' || type == 'int') return 'String($js)';
    return type == 'double' ? 'String(${_dart('x_double', [js])})' : _dart('x_text', [js]);
  }

  final List<String> _cascades = [];

  String _item(Expr e, At a) {
    switch (e) {
      case Spread():
        return '...(${expr(e.value, a)} || [])';
      case IfItem():
        return '...${_ternary(e.cond, a, (b) => '[${_item(e.then, b)}]', (b) => e.orElse == null ? '[]' : '[${_item(e.orElse!, b)}]')}';
      case ForItem():
        final list = out(e.iterable, a);
        _read(list.from, Part.size, a);
        final b = a.copy()..bind({e.name: null}, {e.name: [for (final f in list.from) f.field(Read.each)]});
        return '...Array.from(${list.js} || []).flatMap((${_local(e.name)}) => [${_item(e.item, b)}])';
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
        final b = a.copy()..bind({e.name: null});
        return '...Object.assign({}, ...Array.from(${expr(e.iterable, a)} || []).map((${_local(e.name)}) => ({ ${_entry(e.item, b)} })))';
      default:
        _error('Expected a key and a value', e);
    }
  }

  String _bin(Bin e, At a) {
    final op = e.op;
    if (op == '==' || op == '!=') {
      // (whether a value is there says nothing else of it)
      for (final (x, other) in [(e.left, e.right), (e.right, e.left)]) {
        final o = Flow.bare(other);
        if (o is! Lit || o.value != null) continue;
        final v = out(x, a);
        _read(v.from, Part.nothing, a);
        return '(${v.js} $op null)';
      }
    }
    if (op == '*' && flow.typeOf(e.left, a.scope) == 'String') return '${expr(e.left, a)}.repeat(${expr(e.right, a)})';
    final l = expr(e.left, a), r = expr(e.right, a);
    switch (op) {
      case '==' || '!=':
        return '($l $op= $r)';
      case '%':
        return _dart('x_mod', [l, r]);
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

  _Out _ident(Ident e, At a) {
    final name = e.name;
    if (a.scope.bound.containsKey(name)) return _Out(_local(name), a._from[name] ?? const []);
    final bind = a.scope.env[name];
    if (bind == null) {
      if (flow.serverFns.contains(name)) return _Out('((...a) => ${_rpc(e, '...a', a)})');
      return _Out(name == 'math' ? 'Math' : name);
    }
    if (a.scope.handler) needs.later.add((name, bind, e.line));
    return _val(bind.val, e, a);
  }

  /// The value of a local of the component.
  String value(Val v, Node e, At a) => _all(_val(v, e, a), a);

  _Out _val(Val v, Node e, At a) {
    switch (v.kind) {
      case VK.state:
        return _Out('s.${v.name}');
      case VK.call:
        _error('"${v.name}" is the handle of call(): read ${v.name}.data, .status, .error, .loading or .progress', e);
      case VK.run:
        usedModules.add('call');
        return _Out('((...a) => s.__call(${v.index}, ...a))');
      case VK.unset:
        return const _Out('null');
      case VK.server:
        if (v.constant != null && !v.mutated) return _Out(_lit(v.constant!.value));
        final from = [From(v, const [], a.reach)];
        if (v.mutated) _read(from, Part.whole, a);
        return _Out('p.${keyOf(v)}', v.mutated ? const [] : from);
      case VK.fn:
        return _Out('((...a) => ${_callFn(v, '...a', null, e, a)})');
      case VK.lost:
        if (a.reach == Bdd.no) return const _Out('null');
        throw flow.error(
            '"${v.name}" ${v.why}${v.why.contains('record') ? '' : ', so the browser can\'t compute it again when the state changes. Give it its value with one expression, or with "=" in if/else'}',
            v.line);
      case VK.leaf:
      case VK.cond:
        return _derivedOut(v, a);
    }
  }

  _Out _derivedOut(Val v, At a) {
    var d = _derived[v];
    if (d == null) {
      final outer = needs;
      d = _Piece(_fresh(v.name.replaceAll(RegExp(r'[^\w$]'), '')));
      needs = d.needs;
      try {
        final b = at(v.kind == VK.leaf ? v.scope : v.test!.scope, Bdd.yes);
        if (v.kind == VK.leaf) {
          final o = v.boolean ? _Out(cond(v.expr!, b)) : out(v.expr!, b);
          d
            ..js = '(${o.js})'
            ..from = o.from;
        } else {
          final t = v.test!.truth;
          final test = cond(v.test!.expr, b);
          final _Out then = _val(v.then!, v.test!.expr, b.copy(reach: _bdd.and(t, v.thenEnds)));
          final _Out orElse = _val(v.orElse!, v.test!.expr, b.copy(reach: _bdd.and(_bdd.not(t), v.elseEnds)));
          d
            ..js = '($test ? ${then.js} : ${orElse.js})'
            ..from = [...then.from, ...orElse.from];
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
    return _Out(d.hoisted ? '${d.name}(s, p)' : d.js,
        [for (final f in d.from) From(f.root, f.path, _bdd.and(a.reach, _bdd.at(a.scope.moment, f.reach)))]);
  }

  _Out _prop(Prop e, At a) {
    final t = Flow.bare(e.target);
    if (t is Ident && !a.scope.bound.containsKey(t.name)) {
      if (t.name == 'Page' && e.name == 'path') {
        usedModules.add('nav');
        usedPath = true;
        return const _Out('(window.location.pathname)');
      }
      if (t.name == 'LynNode' && e.name == 'empty') return const _Out('null');
      final v = a.scope.env[t.name]?.val;
      if (v == null && t.name == 'math') {
        return _Out(const {'pi': 'Math.PI', 'e': 'Math.E', 'sqrt2': 'Math.SQRT2', 'ln2': 'Math.LN2', 'ln10': 'Math.LN10'}[e.name] ?? 'Math.${e.name}');
      }
      if (v != null && v.kind == VK.call) {
        if (_callSlots.contains(e.name)) return _Out('s.${v.name}_${e.name}');
        if (e.name == 'run') {
          usedModules.add('call');
          return _Out('((...a) => s.__call(${v.index}, ...a))');
        }
      }
    }
    final recv = out(e.target, a);
    final js = recv.js;
    final type = flow.typeOf(e.target, a.scope);
    final dot = e.nullAware ? '?.' : '.';
    final items = [for (final f in recv.from) f.field(Read.each)];
    _Out sized(String js) {
      _read(recv.from, Part.size, a);
      return _Out(js);
    }

    switch (e.name) {
      case 'length':
        if (type == 'List' || type == 'String' || _ofBrowser(t, a) || e.nullAware) return sized('$js${dot}length');
        return sized(_dart('size', [js]));
      case 'isEmpty' || 'isNotEmpty':
        return sized(_dart(e.name, [js]));
      case 'first' || 'single':
        return _Out(_dart('x_first', [js]), items);
      case 'last':
        return _Out(_dart('x_first', [js, 'true']), items);
      case 'reversed':
        return _Out('$js.slice().reverse()', recv.from);
      case 'message' when t is Ident && a.scope.bound.containsKey(t.name):
        return _Out('($js?.message ?? String($js))');
    }
    final all = _all(recv, a);
    switch (e.name) {
      case 'keys':
        return _Out('Object.keys($all)');
      case 'values':
        return _Out('Object.values($all)');
      case 'entries':
        return _Out(_dart('x_entries', [all]));
      case 'isEven':
        return _Out('($all % 2 === 0)');
      case 'isOdd':
        return _Out('($all % 2 !== 0)');
      case 'isNegative':
        return _Out('($all < 0)');
      case 'isNaN' || 'isFinite':
        return _Out('Number.${e.name}($all)');
      case 'sign':
        return _Out('Math.sign($all)');
      case 'hashCode' || 'runtimeType' || 'codeUnits' || 'runes' || 'iterator':
        _error('.${e.name} can\'t be used in the browser', e);
    }
    if (RegExp(r'^\$\d+$').hasMatch(e.name)) return _Out('$all[${int.parse(e.name.substring(1)) - 1}]');
    if (_unsafeKeys.contains(e.name) && !_ofBrowser(t, a)) return _Out('__pe.php.at($all, ${LynJson.quote(e.name)}, true)');
    return _Out('$all$dot${e.name}');
  }

  /// Whether [e] is something of the browser's: window.x, e.target.files
  bool _ofBrowser(Expr e, At a) {
    final root = Flow.rootOf(e)?.name;
    return root != null && a.scope.env[root] == null && (Flow.browserGlobals.contains(root) || root == 'e' || root == 'el');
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
    final js = const {'=', '+=', '-=', '*=', '/='}.contains(e.op) ? '($t ${e.op} $value)' : '($t = ${_combined(t, e, value, a)})';
    _changed(a);
    return js;
  }

  String _combined(String old, Assign e, String value, At a) {
    final op = e.op.substring(0, e.op.length - 1);
    if (op == '~/') return _dart('intDiv', [old, value]);
    if (op == '%') return _dart('x_mod', [old, value]);
    if ((op == '&' || op == '|') && flow.boolean(e.value, a.scope)) return '($old ${op * 2} $value)';
    return '($old $op $value)';
  }

  String _thrown(Expr e, At a) {
    final b = Flow.bare(e);
    if (b is Call && b.function != null && RegExp(r'(Exception|Error)$').hasMatch(b.function!) && a.scope.env[b.function] == null) {
      final name = const {'StateError': 'Bad state', 'ArgumentError': 'Invalid argument(s)'}[b.function] ?? b.function!;
      return 'Object.assign(new Error(${b.args.isEmpty ? '' : expr(b.args.first.value, a)}), { name: "$name" })';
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

  /// [args] as JavaScript; [given] what they are, when it is known which parameter each is for.
  String _callFn(Val v, String args, List<_Out?>? given, Node e, At a) {
    if (a.reach == Bdd.no) return 'null';
    var d = _fns[v];
    final fn = v.expr as Lambda;
    if (d == null) {
      d = _fns[v] = _Piece(_fresh(v.name));
      final outer = needs;
      needs = d.needs;
      final b = At._(Scope(v.env, before: v.scope.before).inHandler(flow.newMoment()), Bdd.yes, _Fn(false, _assignedIn(fn)), {});
      try {
        final (params, body) = _function(fn, b, from: {
          for (final (i, x) in fn.params.indexed)
            if (!b._fn.assigned.contains(x.name)) x.name: [From(_Param(i), const [], Bdd.yes)],
        });
        d.js = '${b._fn.awaits ? 'async ' : ''}(${['s', 'p', ...params].join(', ')}) => $body';
      } finally {
        needs = outer;
      }
      d.written = true;
      _definitions.add('const ${d.name} = ${d.js}; ');
    }
    final when = _bdd.server(a.reach);
    if (d.written) needs.add(_bdd, d.needs, when, 0);
    for (final (i, x) in (given ?? const <_Out?>[]).indexed) {
      if (x == null || x.from.isEmpty) continue;
      if (!d.written || _assignedIn(fn).contains(fn.params[i].name)) {
        _read(x.from, Part.whole, a);
        continue;
      }
      d.needs.values.forEach((read, f) {
        final root = read.root;
        if (root is! _Param || root.index != i) return;
        for (final from in x.from) {
          final at = _bdd.and(_bdd.and(from.reach, a.reach), f);
          if (at != Bdd.no) needs.value(_bdd, Read(from.root, [...from.path, ...read.path], read.part), at);
        }
      });
    }
    final call = '${d.name}(${['s', 'p', if (args.isNotEmpty) args].join(', ')})';
    _changed(a);
    if (!isAsync(v)) return call;
    if (a._fn.render) _error('${v.name}() waits for the server, so it can\'t be called where the browser renders: call it in a handler', e);
    a._fn.awaits = true;
    return '(await $call)';
  }

  /// The arguments for a function of the component, in the order of its parameters.
  List<_Out?> _argsFor(Lambda fn, Call e, At a) {
    final given = {for (final x in e.args) if (x.name != null) x.name!: x.value};
    final plain = e.args.where((x) => x.name == null).toList();
    var i = 0;
    return [
      for (final x in fn.params)
        if (x.named ? given[x.name] : i < plain.length ? plain[i++].value : null case final v?)
          flow.boolean(v, a.scope) ? _Out(expr(v, a)) : out(v, a)
        else
          null,
    ];
  }

  /// Functions that call what they are given before they return, and which of its parameters is an item.
  static const _items = {
    'map': [0], 'where': [0], 'any': [0], 'every': [0], 'firstWhere': [0], 'lastWhere': [0], 'singleWhere': [0], 'forEach': [0],
    'fold': [1], 'reduce': [0, 1], 'sort': [0, 1], 'expand': [0], 'indexWhere': [0], 'lastIndexWhere': [0], 'removeWhere': [0],
    'retainWhere': [0], 'takeWhile': [0], 'skipWhile': [0], 'filter': [0], 'find': [0], 'all': [0], 'count': [0], 'sum': [0],
    'putIfAbsent': <int>[], 'update': <int>[], 'flatMap': [0], 'some': [0], 'findIndex': [0],
  };

  /// The arguments of a function that isn't the component's: a function among them gets items of [from].
  /// Named arguments of [named], a function of the browser, are its options: fetch(url, method: 'POST').
  List<String> _args(List<Arg> args, At a, {List<int>? items, List<From> from = const [], String? named}) {
    if (named != null && args.any((x) => x.name != null)) {
      return [
        ..._args([for (final x in args) if (x.name == null) x], a),
        '{ ${args.where((x) => x.name != null).map((x) => '${x.name}: ${expr(x.value, a)}').join(', ')} }',
      ];
    }
    final each = [for (final f in from) f.field(Read.each)];
    return args.indexed.map((arg) {
      final (place, x) = arg;
      final v = Flow.bare(x.value);
      if (v is! Lambda) {
        // (fold() has what it starts with before its function)
        final called = items != null && items.isNotEmpty && place == (items.first == 1 ? 1 : 0);
        if (called && v is Ident && a.scope.env[v.name]?.val.kind == VK.fn && !a.scope.bound.containsKey(v.name)) {
          final fn = a.scope.env[v.name]!.val;
          final params = [for (var i = 0; i < (fn.expr as Lambda).params.length; i++) 'a$i'];
          final call = _callFn(fn, params.join(', '), [for (final (i, p) in params.indexed) _Out(p, items.contains(i) ? each : const [])], x.value, a);
          return '(${params.join(', ')}) => $call';
        }
        if (called) _read(from, Part.whole, a);
        return expr(x.value, a);
      }
      // (of a map, a function gets the key and the value)
      final item = items == null ? const <int>[] : items.length == 1 && items.first == 0 && v.params.length == 2 ? const [1] : items;
      return lambda(v, a, now: items != null, from: {
        for (final i in item)
          if (i < v.params.length) v.params[i].name: each,
      });
    }).toList();
  }

  _Out _call(Call e, At a) {
    final callee = Flow.bare(e.callee);
    if (callee is Ident) {
      final f = callee.name;
      if (a.scope.bound.containsKey(f)) {
        final own = a._own[f];
        final args = own == null ? _args(e.args, a, named: f) : [for (final x in _argsFor(own, e, a)) x == null ? 'undefined' : _all(x, a)];
        final js = '${_local(f)}(${args.join(', ')})';
        _changed(a);
        if (!a._async.contains(f)) return _Out(js);
        a._fn.awaits = true;
        return _Out('(await $js)');
      }
      final bind = a.scope.env[f];
      if (bind != null) {
        final v = bind.val;
        switch (v.kind) {
          case VK.fn:
            if (a.scope.handler) needs.later.add((f, bind, e.line));
            final args = _argsFor(v.expr as Lambda, e, a);
            while (args.isNotEmpty && args.last == null) {
              args.removeLast();
            }
            return _Out(_callFn(v, args.map((x) => x?.js ?? 'undefined').join(', '), args, e, a));
          case VK.run:
            usedModules.add('call');
            final args = e.args.map((x) => ', ${expr(x.value, a)}').join();
            _changed(a);
            return _Out('s.__call(${v.index}$args)');
          case VK.server:
            _error('"$f" is a function the server has, so the browser can\'t call it', e);
          default:
            return _Out('(${value(v, e, a)})(${_args(e.args, a).join(', ')})');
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
        return _Out('s.__call(${v.index}$args)');
      }
      if (v == null && owner != null) {
        final js = _static(owner, callee.name, e, a);
        if (js != null) return _Out(js);
      }
      return _method(callee, e, a);
    }
    final js = '(${expr(e.callee, a)})(${_args(e.args, a).join(', ')})';
    _changed(a);
    return _Out(js);
  }

  /// A function that is none of the component's.
  _Out _global(String f, Call e, At a) {
    if (flow.serverFns.contains(f)) {
      return _Out(_rpc(e, _serverArgs(f, e, a), a));
    }
    if (dartFuncs.contains(f)) return _helper(f, e, a);
    switch (f) {
      case 'urlencode':
        return _Out('encodeURIComponent(String(${e.args.isEmpty ? "''" : expr(e.args.first.value, a)} ?? "")).replace(/%20/g, "+")');
      case 'navigate':
        usedModules.add('nav');
        final url = e.args.isEmpty ? "'/'" : expr(e.args.first.value, a);
        final rest = e.args.skip(1).toList();
        _changed(a);
        if (rest.isEmpty) return _Out('__lyn.navigate($url)');
        if (rest.first.name == null) return _Out('__lyn.navigate($url, ${expr(rest.first.value, a)})');
        return _Out('__lyn.navigate($url, { ${rest.map((x) => '${x.name}: ${expr(x.value, a)}').join(', ')} })');
      case 'print':
        return _Out('console.log(${_args(e.args, a).join(', ')})');
      case 'identical':
        return _Out('Object.is(${_args(e.args, a).join(', ')})');
      case 'jsonEncode':
        return _Out('JSON.stringify(${_args(e.args.take(1).toList(), a).join(', ')})');
      case 'jsonDecode':
        return _Out('JSON.parse(${_args(e.args.take(1).toList(), a).join(', ')})');
      case 'MapEntry' when e.args.length == 2:
        return _Out('({ key: ${expr(e.args.first.value, a)}, value: ${expr(e.args.last.value, a)} })');
      case 'RegExp' when e.args.isNotEmpty:
        bool? option(String name) {
          final o = e.args.where((x) => x.name == name).firstOrNull;
          final v = o == null ? null : Flow.bare(o.value);
          if (o != null && v is! Lit) _error('$name of a RegExp is true or false here', e);
          return (v as Lit?)?.value as bool?;
        }
        final flags = '${option('caseSensitive') == false ? 'i' : ''}${option('multiLine') == true ? 'm' : ''}'
            '${option('dotAll') == true ? 's' : ''}${option('unicode') == true ? 'u' : ''}';
        return _Out('new RegExp(${expr(e.args.first.value, a)}${flags.isEmpty ? '' : ', "$flags"'})');
      case 'LynNode':
        _error('LynNode(...) can\'t be made in the browser: write the markup, or html={...}', e);
      case 'Timer' || 'Duration':
        _error('$f can\'t be used in the browser: use setTimeout(() { ... }, milliseconds)', e);
    }
    if (RegExp(r'(Exception|Error)$').hasMatch(f)) return _Out(_thrown(e, a));
    if (!Flow.browserGlobals.contains(f) && RegExp(r'^[A-Z]').hasMatch(f)) {
      _error('$f(...) can\'t be made in the browser: it only has lists, maps, text, numbers and what the page itself offers', e);
    }
    final js = '$f(${_args(e.args, a, named: f).join(', ')})';
    _changed(a);
    return _Out(js);
  }

  /// The arguments of a server function, by position, as it is called with.
  String _serverArgs(String f, Call e, At a) {
    if (e.args.every((x) => x.name == null)) return e.args.map((x) => expr(x.value, a)).join(', ');
    _error('$f() is called on the server from here, where names of arguments are lost: give them by position, '
        'and declare its parameters without { }', e);
  }

  /// A helper of the standard library both sides have.
  _Out _helper(String f, Call e, At a) {
    final args = e.args;
    if (args.isEmpty) return _Out(_dart(f, const []));
    final first = args.first.value;
    final rest = args.skip(1).toList();
    String others([List<int>? items, List<From> from = const []]) =>
        _args(rest, a, items: items, from: from).map((x) => ', $x').join();
    _Out give(String js, [List<From> from = const []]) {
      usedDart.add(f);
      return _Out('__pe.dart.$f($js)', from);
    }

    switch (f) {
      case 'get' when args.length >= 2:
        final t = out(first, a);
        final k = Flow.bare(args[1].value);
        final name = k is Lit && k.value is String ? k.value as String : Read.each;
        return give('${t.js}${others()}', [for (final x in t.from) x.field(name)]);
      case 'size' || 'len' || 'isEmpty' || 'isNotEmpty':
        final t = out(first, a);
        _read(t.from, Part.size, a);
        return give(t.js);
      case 'count' || 'any' when args.length == 1:
        final t = out(first, a);
        _read(t.from, Part.size, a);
        return give(t.js);
      case 'where' || 'filter' || 'map' || 'find' || 'firstWhere' || 'any' || 'every' || 'all' || 'count' || 'fold' || 'sort' || 'sum'
          when args.length >= 2:
        final t = out(first, a);
        _read(t.from, Part.size, a);
        final js = '${t.js}${others(_items[f], t.from)}';
        return give(js, switch (f) {
          'where' || 'filter' || 'sort' => t.from,
          'find' || 'firstWhere' => [for (final x in t.from) x.field(Read.each)],
          _ => const [],
        });
      case 'sortBy' when args.length >= 2:
        final t = out(first, a);
        final k = Flow.bare(args[1].value);
        _read([for (final x in t.from) x.field(Read.each).field(k is Lit && k.value is String ? k.value as String : Read.each)], Part.whole, a);
        return give('${t.js}${others()}', t.from);
      case 'slice' || 'reverse':
        final t = out(first, a);
        _read(t.from, Part.size, a);
        return give('${t.js}${others()}', t.from);
      case 'str' when args.length == 1:
        return flow.typeOf(first, a.scope) == 'double' ? _Out('String(${shown(first, a)})') : give(expr(first, a));
      default:
        return give([for (final x in args) ..._args([x], a, items: _items[f])].join(', '));
    }
  }

  /// owner.name(...) for a name that is not a local: Page.title(...), int.parse(...)
  String? _static(String owner, String name, Call e, At a) {
    String first([String none = "''"]) => e.args.isEmpty ? none : expr(e.args.first.value, a);
    switch ('$owner.$name') {
      case 'Uri.encodeComponent':
        return 'encodeURIComponent(String(${first()} ?? ""))';
      case 'Uri.encodeQueryComponent':
        return _global('urlencode', e, a).js;
      case 'int.parse' || 'int.tryParse' || 'double.parse' || 'double.tryParse' || 'num.parse' || 'num.tryParse':
        return _dart('x_parse', [first(), owner == 'int' ? '"int"' : '"double"', if (name == 'tryParse') 'true']);
      case 'List.from' || 'List.of' || 'Set.from' || 'Set.of' || 'Map.from' || 'Map.of':
        if (owner == 'Map') return '({ ...${first()} })';
        return owner == 'Set' ? 'Array.from(new Set(${first()}))' : 'Array.from(${first()})';
      case 'List.generate' when e.args.length == 2:
        return 'Array.from({ length: ${first()} }, (_, i) => (${_args([e.args[1]], a, items: const []).single})(i))';
      case 'List.filled' when e.args.length >= 2:
        return 'new Array(${first()}).fill(${expr(e.args[1].value, a)})';
      case 'math.max' || 'math.min' || 'math.pow' || 'math.sqrt' || 'math.sin' || 'math.cos' || 'math.tan' || 'math.log' || 'math.exp' || 'math.atan2':
        return 'Math.$name(${_args(e.args, a).join(', ')})';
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
      case 'DateTime.now' || 'DateTime.parse' || 'LynNode.raw':
        _error('$owner.$name() can\'t be used in the browser${owner == 'DateTime' ? ': compute the time on the server, or use Date.now()' : ': write the markup, or html={...}'}', e);
    }
    return null;
  }

  static const _sameItems = {'where', 'toList', 'take', 'skip', 'sublist', 'toSet', 'takeWhile', 'skipWhile', 'cast'};
  static const _oneItem = {'firstWhere', 'lastWhere', 'singleWhere', 'elementAt'};

  /// Methods that Dart has and JavaScript hasn't, or has with another meaning.
  static const _unknown = {
    'whereType', 'followedBy', 'lastWhereOrNull', 'noSuchMethod', 'asyncMap', 'shuffle', 'fillRange', 'setRange', 'setAll',
    'replaceRange', 'getRange', 'splitMapJoin', 'replaceAllMapped', 'replaceFirstMapped', 'toRadixString', 'toStringAsPrecision',
    'remainder', 'gcd', 'modPow', 'toUtc', 'toLocal', 'difference', 'isAfter', 'isBefore', 'then', 'whenComplete', 'lookup', 'union',
    'intersection',
  };

  _Out _method(Prop callee, Call e, At a) {
    final method = callee.name;
    final recv = out(callee.target, a);
    final items = _items[method];
    final named = {for (final x in e.args) if (x.name != null) x.name!: x.value};
    if (items == null && !_sameItems.contains(method) && !_oneItem.contains(method)) {
      if (method == 'containsKey' && e.args.length == 1) {
        final k = Flow.bare(e.args.first.value);
        if (k is Lit && k.value is String) {
          _read([for (final f in recv.from) f.field(k.value as String)], Part.nothing, a);
        } else {
          _read(recv.from, Part.size, a);
        }
      } else {
        _read(recv.from, Part.whole, a);
      }
    } else {
      _read(recv.from, Part.size, a);
    }
    final browser = _ofBrowser(callee.target, a);
    final args = browser
        ? _args(e.args, a, named: method)
        : _args([for (final x in e.args) if (x.name == null || x.name == 'orElse') x], a, items: items, from: recv.from);
    final first = args.isEmpty ? '' : args.first;
    final all = args.join(', ');
    if (Flow.mutators.contains(method) || !Flow.pure(e)) _changed(a);
    final dot = callee.nullAware ? '?.' : '.';
    final js = recv.js;
    final type = flow.typeOf(callee.target, a.scope);
    final from = _sameItems.contains(method)
        ? recv.from
        : _oneItem.contains(method)
            ? [for (final f in recv.from) f.field(Read.each)]
            : const <From>[];
    _Out give(String js) => _Out(js, from);
    if (browser) return give('$js$dot$method($all)');
    if (callee.nullAware) {
      // x?.method(): of nothing, nothing
      final inner = a.copy()..bind({r'$v': null}, {r'$v': recv.from});
      final plain = Call(e.src, e.start, e.end, Prop(callee.src, callee.start, callee.end, Ident(e.src, e.start, e.start, r'$v'), method, false), e.args);
      final o = _method(plain.callee as Prop, plain, inner);
      return _Out('((\$v) => \$v == null ? null : ${o.js})($js)', o.from);
    }
    switch (method) {
      case 'toLowerCase' || 'toUpperCase' || 'trim':
        return give('String($js ?? "").$method()');
      case 'trimLeft':
        return give('$js.trimStart()');
      case 'trimRight':
        return give('$js.trimEnd()');
      case 'toString':
        return give(_text(callee.target, a));
      case 'toStringAsFixed':
        return give('Number($js ?? 0).toFixed(${args.isEmpty ? '0' : all})');
      case 'contains':
        return give(_dart('x_has', [js, args.isEmpty ? '""' : all]));
      case 'where':
        return give('$js.filter($all)');
      case 'map' || 'forEach':
        return give(type == 'List' && method == 'map' ? '$js.map($all)' : _dart(method == 'map' ? 'x_map' : 'x_each', [js, all]));
      case 'toList' || 'cast':
        return give('Array.from($js || [])');
      case 'toSet':
        return give('Array.from(new Set($js))');
      case 'add':
        return give('($js.push($all))');
      case 'addAll':
        return give(_dart('x_addAll', [js, all]));
      case 'insert':
        return give('$js.splice($first, 0, ${args.skip(1).join(', ')})');
      case 'insertAll':
        return give('$js.splice($first, 0, ...${args.skip(1).join(', ')})');
      case 'remove':
        return give(_dart('x_remove', [js, all]));
      case 'removeAt':
        return give('$js.splice($all, 1)[0]');
      case 'removeLast':
        return give('$js.pop()');
      case 'removeWhere':
        return give(_dart('x_removeWhere', [js, all]));
      case 'retainWhere':
        return give(_dart('x_removeWhere', [js, all, 'true']));
      case 'clear':
        return give(_dart('x_clear', [js]));
      case 'sort':
        return give(_dart('x_sort', [js, if (args.isNotEmpty) all]));
      case 'putIfAbsent':
        return give(_dart('x_putIfAbsent', [js, all]));
      case 'containsKey':
        return give('Object.prototype.hasOwnProperty.call($js || {}, $all)');
      case 'containsValue':
        return give('Object.values($js).includes($all)');
      case 'padLeft':
        return give('String($js ?? "").padStart($all)');
      case 'padRight':
        return give('String($js ?? "").padEnd($all)');
      case 'replaceAll':
        return give(_dart('x_replace', [js, all]));
      case 'replaceFirst':
        return give(_dart('x_replace', [js, all, 'true']));
      case 'any':
        return give('$js.some($all)');
      case 'firstWhere' || 'singleWhere' || 'lastWhere':
        final orElse = named['orElse'] == null ? 'null' : args.last;
        return give(_dart('x_firstWhere', [js, first, if (method == 'lastWhere') ...[orElse, 'true'] else if (named['orElse'] != null) orElse]));
      case 'indexWhere':
        return give('$js.findIndex($all)');
      case 'lastIndexWhere':
        return give('$js.findLastIndex($all)');
      case 'elementAt':
        return give('__pe.php.at($js, $all, true)');
      case 'take':
        return give('$js.slice(0, $all)');
      case 'skip' || 'sublist':
        return give('$js.slice($all)');
      case 'takeWhile' || 'skipWhile':
        final keep = method == 'takeWhile' ? 'slice(0, i < 0 ? v.length : i)' : 'slice(i < 0 ? v.length : i)';
        return give('((v, f) => { const i = v.findIndex((x) => !f(x)); return v.$keep; })($js, $all)');
      case 'expand':
        return give('$js.flatMap((x) => ($all)(x))');
      case 'fold':
        return give('$js.reduce((a, b) => (${args.last})(a, b), $first)');
      case 'reduce':
        return give('$js.reduce((a, b) => ($all)(a, b))');
      case 'join':
        return give(_dart('x_join', [js, if (args.isNotEmpty) all]));
      case 'asMap':
        return give(js);
      case 'codeUnitAt':
        return give('$js.charCodeAt($all)');
      case 'compareTo':
        return give(_dart('x_compare', [js, all]));
      case 'clamp':
        return give('Math.min(Math.max($js, $first), ${args.last})');
      case 'abs' || 'floor' || 'ceil':
        return give('Math.$method($js)');
      case 'round' || 'roundToDouble':
        return give(_dart('x_round', [js]));
      case 'toInt' || 'truncate':
        return give('Math.trunc($js)');
      case 'toDouble':
        return give(js);
      case 'floorToDouble':
        return give('Math.floor($js)');
      case 'ceilToDouble':
        return give('Math.ceil($js)');
      case 'hasMatch':
        return give('$js.test($all)');
      case 'firstMatch':
        return give('$js.exec($all)');
      case 'group':
        return give('$js[$all]');
    }
    if (_unknown.contains(method)) _error('.$method() can\'t be used in the browser', e);
    return give('$js.$method($all)');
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
  (List<String>, String) _function(Lambda fn, At b, {bool returnLast = false, Map<String, List<From>> from = const {}}) {
    final params = <String>[];
    for (final x in fn.params) {
      params.add(x.defaultValue == null ? _local(x.name) : '${_local(x.name)} = ${expr(x.defaultValue!, b)}');
    }
    b.bind({for (final x in fn.params) x.name: null}, from, {for (final x in fn.params) x.name: Flow.typeName(x.type)});
    if (fn.expr != null) {
      final e = fn.expr!;
      return (params, b._fn.render || e is! Assign ? '(${expr(e, b)})' : '{ ${expr(e, b)}; }');
    }
    return (params, '{ ${statements(fn.body!, b, returnLast: returnLast)} }');
  }

  String lambda(Lambda fn, At a, {bool now = false, Map<String, List<From>> from = const {}}) {
    final b = At._(a.scope, a.reach, _Fn(a._fn.render, _assignedIn(fn)), {...a._async})
      .._from = a._from
      .._own = a._own;
    if (a.scope.handler && !now) {
      // It may run later
      b
        ..scope = a.scope.at(flow.newMoment())
        ..reach = _bdd.server(a.reach);
    }
    final (params, body) = _function(fn, b, from: {
      for (final MapEntry(:key, :value) in from.entries)
        if (!b._fn.assigned.contains(key)) key: value,
    });
    return '${b._fn.awaits ? 'async ' : ''}(${params.join(', ')}) => $body';
  }

  /// The handler of an event: `(s, p, e) => { ... }`.
  String handler(Expr code, At a, {bool mount = false}) {
    final b = At._(a.scope.inHandler(flow.newMoment()), _bdd.server(a.reach), _Fn(false, _assignedIn(code)), {}).._from = a._from;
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
        final call = v.kind == VK.run ? 's.__call(${v.index})' : _callFn(v, takes ? param : '', null, e, b);
        if (v.kind == VK.run) usedModules.add('call');
        return '${b._fn.awaits ? 'async ' : ''}(s, p, $param) => { ${mount ? 'return ' : ''}$call; }';
      }
      if (v == null && flow.serverFns.contains(e.name)) return 'async (s, p, $param) => { ${_rpc(e, '', b)}; }';
    }
    if (e is Prop && e.name == 'run' && e.target is Ident && b.scope.env[(e.target as Ident).name]?.val.kind == VK.call) {
      usedModules.add('call');
      return '(s, p, $param) => { s.__call(${b.scope.env[(e.target as Ident).name]!.val.index}); }';
    }
    b.bind({param: null});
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
      if (v != null && v.kind == VK.fn) return 'async (s, p, ...a) => ${_callFn(v, '...a', null, e, b)}';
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
          var from = const <From>[];
          if (init != null) {
            final e = Flow.bare(init);
            if (!a._fn.assigned.contains(name) && flow.boolean(init, a.scope)) known = _truth(init, a);
            final o = e is Lambda || flow.boolean(init, a.scope) || a._fn.assigned.contains(name) ? _Out(expr(init, a)) : this.out(init, a);
            js = o.js;
            from = o.from;
            if (e is Lambda && js.startsWith('async ')) a._async.add(name);
          }
          final type = Flow.typeName(s.type) ?? (init == null ? null : flow.typeOf(init, a.scope));
          a.bind({name: known}, {name: from}, {name: type});
          if (init != null && !a._fn.assigned.contains(name) && Flow.bare(init) is Lambda) a._own = {...a._own, name: Flow.bare(init) as Lambda};
          out.add('let ${_local(name)} = $js;');
        }
        return out.join(' ');
      case RecordDecl():
        final js = expr(s.init, a);
        a.bind({for (final n in s.names) n: null});
        return 'let [${s.names.map((n) => n == '_' ? '' : _local(n)).join(', ')}] = $js;';
      case FnDecl():
        a.bind({s.name: null});
        a._own = {...a._own, s.name: s.fn};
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
          a.bind({name: null});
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
            b.bind({for (final n in names) n: null});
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
      final list = this.out(s.iterable!, a);
      _read(list.from, Part.size, a);
      final name = s.name!;
      final fixed = s.declares && !a._fn.assigned.contains(name);
      if (s.declares) b.bind({name: null}, {if (fixed) name: [for (final f in list.from) f.field(Read.each)]});
      if (!fixed) _read(list.from, Part.whole, a);
      out = 'for (${s.declares ? 'let ' : ''}${_local(name)} of (${list.js} || [])) { ${body()} }';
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
    if (node is JsxExpr) return content(flow.code(node), a);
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
          attrs.add('$name: ${shown(flow.code(x), b)}');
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
    final e = flow.condition(permission);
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
