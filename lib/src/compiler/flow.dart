/// Follows a component's body: which value each local has where it is read, and when each `return` is reached.
///
/// The body is ordinary Dart and runs once, on the server. The browser runs none of it: when state changes, it computes
/// again only what depends on it. [Flow] says what that is. Going through the statements it keeps, for every local,
/// what it holds there ([Val]): something the server computed, an expression the browser computes again, or one of two
/// values, as a condition says ([VK.cond]).
///
/// A condition that reads no state is decided by the server ([Decision]): the browser gets its answer, not what it
/// reads. With each statement and value stands a formula ([Bdd]) over those answers and over the conditions on state.
/// What code for the browser reads is sent when some state leads there; a branch the server ruled out sends nothing.
library;

import '../core/errors.dart';
import 'analyzer.dart';
import 'bdd.dart';
import 'dart_ast.dart';
import 'dart_parser.dart';
import 'dart_to_js.dart';
import 'jsx_ast.dart';

enum VK {
  /// A parameter of the component, a variable of the file, or what the server computed: sent when browser code reads it.
  server,

  /// state(), context(), live(), and the data, status, ... of a call()
  state,

  /// The handle of `final x = call(...)`
  call,

  /// What runs a call(): the `run` of `final (data, status, error, loading, run) = call(...)`
  run,

  /// An expression the browser computes: it depends on state, or the server may not have come there.
  leaf,

  /// One of two values.
  cond,

  /// A function written in the component.
  fn,

  /// Changed in a way that can't be followed: an error when the browser needs it.
  lost,

  /// Declared without a value.
  unset,
}

/// A name in scope: which declaration it is, and what it holds.
class Bind {
  final int decl;
  final Val val;
  const Bind(this.decl, this.val);
}

typedef Env = Map<String, Bind>;

class Val {
  final int id;
  final VK kind;
  final String name;

  /// When it was made: what state may keep the server from reaching can't use what is made later.
  final int seq;
  final int line;
  Expr? expr;
  Env env = const {};

  /// Where [expr] stands.
  Scope scope = const Scope({});

  /// Depends on state.
  bool reactive = false;

  /// Made where state may keep the server from coming.
  bool late = false;
  bool markup = false;
  bool events = false;

  /// true, false and nothing else.
  bool boolean = false;

  /// Its type, as far as it is known: int, double, String, List, Map, ...
  String? type;

  /// A handler changes it: the browser has its own.
  bool mutated = false;

  // cond
  Test? test;
  Val? then;
  Val? orElse;

  /// The formulas under which each branch comes to its end, so to the code that reads this.
  int thenEnds = Bdd.yes;
  int elseEnds = Bdd.yes;

  // lost
  String why = '';

  // call, run
  int index = 0;

  // server: where its value is kept for the page
  /// Parameters and variables of the file: their name is in scope everywhere.
  bool everywhere = false;

  /// Its value, when the code says it: true, false, null or a number.
  Lit? constant;

  /// `__v3 = name;` after this statement
  Stmt? after;

  /// `(__v3 = ...)` around this expression
  Expr? around;

  Val(this.id, this.kind, this.name, this.seq, this.line);

  /// Whether the browser computes it.
  bool get derived => kind != VK.server && kind != VK.unset;
}

/// A condition as it was asked.
class Test {
  final Expr expr;
  final Scope scope;
  final int truth;
  final bool state;
  const Test(this.expr, this.scope, this.truth, this.state);
}

/// A condition that reads no state: the server decides it.
class Decision {
  final int variable;
  final Expr expr;
  bool used = false;

  /// Asked although the component may not come to it: it can fail, and then has no answer.
  bool forced = false;
  Decision(this.variable, this.expr);
  String get name => '__c$variable';
}

/// Where code stands: what its names are.
class Scope {
  final Env env;

  /// Names the code binds itself (parameters, the locals of a handler), each with the formula of when it is true, if known.
  final Map<String, int?> bound;

  /// Event handlers run later, when the state may be another.
  final bool handler;

  /// The moment whose state conditions ask about: see [Bdd.at]. 0: while rendering.
  final int moment;

  /// Set where state may keep the server from coming: conditions are decided when the server is at this point.
  final int? before;

  /// The types of [bound] names, as far as they are known.
  final Map<String, String?> types;

  const Scope(this.env, {this.bound = const {}, this.types = const {}, this.handler = false, this.moment = 0, this.before});

  Scope binding(Map<String, int?> names, [Map<String, String?> types = const {}]) => Scope(env,
      bound: {...bound, ...names},
      types: {...this.types, for (final name in names.keys) name: types[name]},
      handler: handler,
      moment: moment,
      before: before);
  Scope at(int moment) => Scope(env, bound: bound, types: types, handler: handler, moment: moment, before: before);
  Scope inHandler(int moment) => Scope(env, bound: bound, types: types, handler: true, moment: moment, before: before);
}

/// What the walk found out about a statement.
class Info {
  final Stmt stmt;
  final List<Stmt> list;
  final int index;
  late Env env;
  late Env after;
  late int reach;
  bool late_ = false;
  int? before;

  /// The statement whose place the conditions asked here are decided at.
  Stmt? anchor;
  Test? test;

  /// Has a return that state may choose.
  bool choosesReturn = false;
  /// Whether the end of the branches of an if is never reached.
  bool thenLeaves = false;
  bool elseLeaves = false;

  /// Whether what comes after it is never reached.
  bool leaves = false;
  Info(this.stmt, this.list, this.index);

  Scope get scope => Scope(env, before: before);
}

class Returned {
  final Return stmt;
  final Info info;

  /// The browser chooses between this return and others, or renders it itself.
  bool get chosen => info.late_;
  Returned(this.stmt, this.info);
}

/// Page.title(), Page.head() or Page.redirect() in the body.
class PageCall {
  final String kind;
  final Expr value;
  final Info info;
  final bool reactive;
  Val? kept;
  PageCall(this.kind, this.value, this.info, this.reactive);
}

class Reads {
  bool reactive = false;
  bool late = false;
  bool markup = false;
  bool events = false;
  bool path = false;
  bool get derived => reactive || late || markup;
}

class _Ctx {
  Env env;
  bool late;
  int? before;
  Stmt? anchor;
  int reach;
  bool inCompound;
  String compound;
  _Ctx(this.env, this.late, this.before, this.anchor, this.reach, this.inCompound, this.compound);
  _Ctx copy() => _Ctx(env, late, before, anchor, reach, inCompound, compound);
}

class Flow {
  final CompDef comp;
  final List<JsxNode> jsx;
  final String file;
  final Set<String> serverFns;
  final Bdd bdd = Bdd();
  late final Src src = Src(comp.body, comp.bodyLine);
  late final List<Stmt> body;

  final Map<Stmt, Info> info = Map.identity();
  final List<Returned> returns = [];
  final List<PageCall> pages = [];
  final List<Decision> decisions = [];

  /// The calls of call() and live(), and context()s, in order: (name, statement)
  final List<Val> callVals = [];
  final Set<String> _mutated = {};
  final Map<Expr, Decision> _decisionOf = Map.identity();
  final Map<String, Decision> _decisionFor = {};
  final Map<String, int> _atoms = {};
  final Map<Val, Map<Object?, int>> _valTruths = Map.identity();
  final Map<Object, Expr> _codes = Map.identity();
  final Map<Switch, List<Stmt>?> _switches = Map.identity();
  int _ids = 0;
  int _seq = 0;
  int _moments = 0;
  bool hasEvents = false;

  Flow(this.comp, this.jsx, this.file, this.serverFns, Iterable<String> fileVars) {
    body = _parsed(src.line, () => DartParser.statements(src));
    _findMutated();
    final env = <String, Bind>{};
    for (final name in fileVars) {
      env[name] = Bind(++_ids, _val(VK.server, name, 0)..everywhere = true);
    }
    for (final p in comp.params) {
      env[p.name] = Bind(
          ++_ids,
          _val(VK.server, p.name, 0)
            ..everywhere = true
            ..boolean = p.type == 'bool'
            ..type = typeName(p.type)
            ..mutated = _mutated.contains(p.name));
    }
    final ctx = _Ctx(env, false, null, null, Bdd.yes, false, '');
    _walk(body, ctx);
  }

  int newMoment() => ++_moments;

  CompileError error(String message, int line) => CompileError('$message (in <${comp.name}>)', file, line, 1);

  T _parsed<T>(int line, T Function() parse) {
    try {
      return parse();
    } on DartSyntaxException catch (e) {
      throw error(e.message, e.line);
    } on FormatException catch (e) {
      throw error(e.message, line);
    } on RangeError {
      throw error('This code ends in the middle of something', line);
    }
  }

  /// The code of a `{...}`: a JsxExpr, or a JsxAttr with an expression.
  Expr code(Object owner) => _codes[owner] ??= owner is JsxExpr
      ? _parse(owner.code, owner.line)
      : owner is JsxAttr
          ? _parse(owner.value ?? 'null', owner.line)
          : throw ArgumentError.value(owner);

  Expr _parse(String text, int line) => _parsed(line, () {
        final src = Src(text, line);
        if (text.trimLeft().startsWith('{')) {
          // onClick={{ n = n + 1; }}
          try {
            return DartParser.expression(src);
          } on DartSyntaxException {
            return Lambda(src, 0, text.length, const [], null,
                DartParser.statements(src).expand((s) => s is Block ? s.body : [s]).toList());
          }
        }
        return DartParser.expression(src);
      });

  /// The condition of `permission="..."`: the same as isAllowed(...).
  Expr permission(JsxAttr attr) => _permissions[attr] ??= () {
        final line = attr.line;
        if (attr.isExpr) return _parse('isAllowed(${attr.value})', line);
        return _parse("isAllowed(r'''${attr.value}''')", line);
      }();
  final Map<JsxAttr, Expr> _permissions = Map.identity();

  Val _val(VK kind, String name, int line) => Val(++_ids, kind, name, ++_seq, line);

  // --- what code reads -----------------------------------------------------------------------------------------------

  /// The codes of an element: (attribute or null, its code)
  Iterable<(JsxAttr?, Expr)> codesOf(JsxNode node) sync* {
    if (node is JsxExpr) {
      yield (null, code(node));
    } else if (node is JsxElement) {
      for (final a in node.attrs) {
        if (a.name == 'permission') {
          yield (a, permission(a));
        } else if (a.isExpr) {
          yield (a, code(a));
        }
      }
      for (final c in node.children) {
        yield* codesOf(c);
      }
    }
  }

  Reads reads(Node e, Env env, [Set<String> bound = const {}]) {
    final out = Reads();
    _reads(e, env, bound, out);
    return out;
  }

  void _reads(Node e, Env env, Set<String> bound, Reads out) {
    switch (e) {
      case Ident():
        if (bound.contains(e.name)) return;
        final v = env[e.name]?.val;
        if (v == null) return;
        if (v.reactive) out.reactive = true;
        if (v.late) out.late = true;
        if (v.markup) out.markup = true;
        if (v.events) out.events = true;
      case Prop():
        final t = e.target;
        if (t is Ident && t.name == 'Page' && e.name == 'path') {
          out
            ..reactive = true
            ..path = true;
          return;
        }
        _reads(t, env, bound, out);
      case Lambda():
        final inner = {...bound, ...e.params.map((p) => p.name)};
        if (e.body != null) inner.addAll(_declared(e.body!));
        for (final k in e.kids) {
          _reads(k, env, inner, out);
        }
      case ForItem():
        _reads(e.iterable, env, bound, out);
        _reads(e.item, env, {...bound, e.name}, out);
      case Jsx():
        out.markup = true;
        void walk(JsxNode n) {
          if (n is JsxElement && n.attrs.any((a) => a.isEvent && a.isExpr)) out.events = true;
          if (n is JsxElement) {
            for (final a in n.attrs) {
              if (a.isExpr && !a.isEvent) _reads(code(a), env, bound, out);
            }
            n.children.forEach(walk);
          } else if (n is JsxExpr) {
            _reads(code(n), env, bound, out);
          }
        }
        walk(jsx[e.id]);
      default:
        for (final k in e.kids) {
          _reads(k, env, bound, out);
        }
    }
  }

  /// The names statements declare, at any depth (in one function).
  static Set<String> _declared(List<Stmt> stmts) {
    final out = <String>{};
    void walk(Stmt s) {
      if (s is VarDecl) out.addAll(s.vars.map((v) => v.$1));
      if (s is RecordDecl) out.addAll(s.names);
      if (s is FnDecl) out.add(s.name);
      if (s is Loop && s.name != null) out.add(s.name!);
      if (s is Try) {
        for (final c in s.catches) {
          out.addAll(c.$1);
        }
      }
      s.stmts.forEach(walk);
    }

    stmts.forEach(walk);
    return out;
  }

  static const mutators = {
    'add', 'addAll', 'insert', 'insertAll', 'remove', 'removeAt', 'removeLast', 'removeWhere', 'removeRange',
    'retainWhere', 'clear', 'sort', 'shuffle', 'addEntries', 'putIfAbsent', 'update', 'updateAll', 'fillRange',
    'setAll', 'setRange', 'replaceRange', 'addFirst', 'addLast', 'removeFirst', 'write', 'writeln', 'push', 'splice',
  };

  /// `rows` for rows[0].tags
  static Ident? rootOf(Expr e) {
    while (true) {
      switch (e) {
        case Ident():
          return e;
        case Prop(:final target):
          e = target;
        case Index(:final target):
          e = target;
        case Wrapped(:final value):
          e = value;
        case Cascade(:final target):
          e = target;
        default:
          return null;
      }
    }
  }

  /// Every local that [e] changes: (its name, whether it gets another value, what it depends on)
  void _changes(Node e, Set<String> bound, void Function(Ident root, bool assigned, Node by) found) {
    if (e is Lambda) {
      bound = {...bound, ...e.params.map((p) => p.name), if (e.body != null) ..._declared(e.body!)};
    }
    void report(Expr target, Node by) {
      final root = rootOf(target);
      if (root != null && !bound.contains(root.name)) found(root, bare(target) is Ident, by);
    }

    if (e is Assign) report(e.target, e);
    if (e is Step) report(e.target, e);
    if (e is Call && e.callee is Prop && mutators.contains((e.callee as Prop).name)) {
      final t = (e.callee as Prop).target;
      final root = rootOf(t);
      if (root != null && !bound.contains(root.name)) found(root, false, e);
    }
    if (e is Cascade) {
      for (final s in e.sections) {
        if (s is Assign || s is Call && s.callee is Prop && mutators.contains((s.callee as Prop).name)) {
          final root = rootOf(e.target);
          if (root != null && !bound.contains(root.name)) found(root, false, e);
        }
      }
    }
    for (final k in e.kids) {
      _changes(k, bound, found);
    }
  }

  /// The locals handlers change. (Over all declarations of a name: it only keeps the server from deciding.)
  void _findMutated() {
    void inCode(Node e) => _changes(e, const {}, (root, _, __) => _mutated.add(root.name));
    late final void Function(Node) walk;
    void inJsx(JsxNode n) {
      if (n is JsxExpr) walk(code(n));
      if (n is! JsxElement) return;
      for (final a in n.attrs) {
        if (!a.isExpr) continue;
        if (a.isEvent) {
          hasEvents = true;
          inCode(code(a));
        }
        walk(code(a));
      }
      n.children.forEach(inJsx);
    }

    walk = (Node e) {
      if (e is FnDecl) inCode(e.fn);
      if (e is VarDecl) {
        for (final (_, init) in e.vars) {
          if (init != null && bare(init) is Lambda) inCode(init);
        }
      }
      if (e is Call && e.function == 'call' && e.args.isNotEmpty) inCode(e.args.first.value);
      if (e is Jsx) inJsx(jsx[e.id]);
      e.kids.forEach(walk);
    };

    body.forEach(walk);
  }

  // --- the walk ------------------------------------------------------------------------------------------------------

  /// Goes through a list of statements; whether its end is never reached.
  bool _walk(List<Stmt> list, _Ctx c) {
    for (var i = 0; i < list.length; i++) {
      final s = list[i];
      final inf = info[s] = Info(s, list, i)
        ..env = c.env
        ..reach = c.reach
        ..late_ = c.late
        ..before = c.before
        ..anchor = c.anchor;
      final ended = _one(s, inf, c);
      inf
        ..after = c.env
        ..leaves = ended;
      if (ended) {
        c.reach = Bdd.no;
        return true;
      }
      if (inf.choosesReturn && !c.late) {
        c.late = true;
        c.before = _startSeq[s];
        c.anchor = s;
      }
    }
    return false;
  }

  final Map<Stmt, int> _startSeq = Map.identity();

  void _set(_Ctx c, String name, Val v, {bool declare = false}) {
    final old = c.env[name];
    c.env = {...c.env, name: Bind(declare || old == null ? ++_ids : old.decl, v)};
  }

  bool _one(Stmt s, Info inf, _Ctx c) {
    _startSeq[s] = ++_seq;
    switch (s) {
      case VarDecl():
        for (final (name, init) in s.vars) {
          _declare(s, name, s.type, init, inf, c);
        }
        return false;
      case RecordDecl():
        return _record(s, inf, c);
      case FnDecl():
        final v = _function(s.name, s.fn, c, s.line);
        _set(c, s.name, v, declare: true);
        v.env = c.env;
        _functionReads(v);
        return false;
      case Return():
        returns.add(Returned(s, inf));
        final chosen = _chosen(s.value, c);
        if (c.inCompound && (c.late || chosen)) throw _returnIn(c.compound, s.line);
        if (c.late) {
          for (final i in _stack) {
            i.choosesReturn = true;
          }
        } else if (chosen) {
          inf
            ..late_ = true
            ..before = _startSeq[s]
            ..anchor = s;
        }
        return true;
      case ExprStmt():
        return _expression(s, inf, c);
      case If():
        return _if(s, inf, c);
      case Block():
        final inner = c.copy();
        _stack.add(inf);
        final ended = _walk(s.body, inner);
        _stack.removeLast();
        c
          ..env = _leave(c.env, inner.env)
          ..reach = inner.reach;
        return ended;
      case Switch():
        final ifs = _switches[s] = s.asIfs(_subject(s, inf, c));
        if (ifs != null) {
          final inner = c.copy();
          _stack.add(inf);
          final ended = _walk(ifs, inner);
          _stack.removeLast();
          c
            ..env = _leave(c.env, inner.env)
            ..reach = inner.reach;
          return ended;
        }
        return _compound(s, 'switch', inf, c);
      case Loop():
        return _compound(s, 'loop', inf, c);
      case Try():
        return _compound(s, 'try', inf, c);
      case Jump():
        return false;
    }
  }

  /// The cases of a switch of the body as if/else; null when they can't be.
  List<Stmt>? ifsOf(Switch s) => _switches[s];

  /// The same for a switch in a handler.
  List<Stmt>? casesOf(Switch s) => _switches.putIfAbsent(s, () => s.asIfs(s.subject));

  /// The subject of a switch: what it calls runs once.
  Expr _subject(Switch s, Info inf, _Ctx c) {
    if (pure(s.subject) || c.late || reads(s.subject, c.env).derived) return s.subject;
    final v = _val(VK.server, '__switch${++_ids}', s.line)..everywhere = true;
    subjects[s] = v.name;
    c.env = {...c.env, v.name: Bind(++_ids, v)};
    inf.env = c.env;
    return Ident(s.subject.src, s.subject.start, s.subject.end, v.name)..made = v.name;
  }

  /// The variables that hold what a switch is on.
  final Map<Switch, String> subjects = Map.identity();

  final List<Info> _stack = [];

  CompileError _returnIn(String compound, int line) => error(
      'This return stands in a ${compound == 'loop' ? 'loop' : '"$compound"'}, where what state decides can\'t be followed. '
      'Find the value first (in a local, or with a method such as firstWhere), then return after the $compound',
      line);

  /// Whether the browser has to render what is returned: `return c ? <a/> : <b/>`, or markup held in a local.
  bool _chosen(Expr? value, _Ctx c) {
    if (value == null || bare(value) is Jsx) return false;
    final r = reads(value, c.env);
    return r.reactive || r.late || r.events;
  }

  /// [e] as a ?:, if it chooses between two values.
  static Expr choice(Expr e) {
    final b = bare(e);
    if (b is SwitchExpr && b.asTernary != null) return bare(b.asTernary!);
    return b;
  }

  /// [e] without its parentheses.
  static Expr bare(Expr e) {
    while (e is Wrapped && (e.type == null || e.type == 'bool')) {
      e = e.value;
    }
    return e;
  }

  // --- declarations

  static const _hooks = {'state', 'context', 'live', 'call'};

  Call? _hook(Expr? init) {
    final e = init == null ? null : bare(init);
    return e is Call && _hooks.contains(e.function) ? e : null;
  }

  Call? hookOf(Stmt s) => s is VarDecl && s.vars.length == 1
      ? _hook(s.vars.first.$2)
      : s is RecordDecl
          ? _hook(s.init)
          : null;

  void _checkHook(Call h, Stmt s, Info inf, _Ctx c) {
    final kind = h.function;
    if (!identical(inf.list, body)) {
      throw error('$kind() can only stand at the top of a component\'s body, not inside an if, a loop or a block', s.line);
    }
    if (c.late) {
      throw error(
          '$kind() stands after a return that depends on state, so the page may not have it. Move it above that return',
          s.line);
    }
    if (s is VarDecl && s.vars.length != 1) throw error('Declare each $kind() in a statement of its own', s.line);
  }

  void _declare(Stmt s, String name, String type, Expr? init, Info inf, _Ctx c) {
    final h = _hook(init);
    if (h != null && !c.env.containsKey(h.function)) {
      _checkHook(h, s, inf, c);
      final call = h.function == 'call';
      final v = _val(call ? VK.call : VK.state, name, s.line)..reactive = true;
      if (h.function == 'state') {
        v.boolean = type.split(' ').last == 'bool' || h.args.isNotEmpty && boolean(h.args.first.value, Scope(c.env));
      }
      v.type = h.function == 'call' ? null : typeName(type) ?? _hookType(h, c);
      if (call) {
        v.index = callVals.length;
        callVals.add(v);
      }
      _set(c, name, v, declare: true);
      return;
    }
    if (init == null) {
      _set(c, name, _val(VK.unset, name, s.line), declare: true);
      return;
    }
    if (bare(init) is! Lambda) _otherChanges([init], s, c);
    final v = _value(name, init, c, s.line, s, whole: true);
    if (v.name == name) v.type = typeName(type) ?? v.type;
    if (type.split(' ').last == 'bool' && v.kind == VK.server && v.name == name) v.boolean = true;
    _set(c, name, v, declare: true);
  }

  String? _hookType(Call h, _Ctx c) {
    // state<double>(...)
    final generic = RegExp(r'^\w+\s*<(.*)>\s*\(', dotAll: true).firstMatch(h.text.substring(0, h.text.indexOf('(') + 1));
    if (generic != null) return typeName(generic[1]!);
    final init = h.args.where((a) => a.name == null).lastOrNull?.value;
    return init == null ? null : typeOf(init, Scope(c.env));
  }

  /// `List` for `final List<String>?`; null when nothing is said.
  static String? typeName(String declared) {
    final words = declared.replaceAll(RegExp(r'<.*>', dotAll: true), '').split(RegExp(r'\s+'));
    final name = words.last.replaceAll('?', '');
    if (const {'', 'final', 'var', 'late', 'const', 'dynamic', 'num', 'Object', 'required'}.contains(name)) return null;
    return name == 'Dict' ? 'Map' : name;
  }

  static const _typesOfCalls = {
    'toDouble': 'double', 'sum': 'double', 'toInt': 'int', 'intDiv': 'int', 'ceilDiv': 'int', 'floor': 'int',
    'ceil': 'int', 'size': 'int', 'len': 'int', 'count': 'int', 'indexOf': 'int', 'str': 'String', 'upper': 'String', 'lower': 'String',
    'trim': 'String', 'join': 'String', 'fmt': 'String', 'formatNumber': 'String', 'replace': 'String', 'substring': 'String',
    'padLeft': 'String', 'padRight': 'String', 'urlencode': 'String', 'split': 'List', 'map': 'List', 'filter': 'List', 'where': 'List',
    'sort': 'List', 'sortBy': 'List', 'keys': 'List', 'values': 'List', 'range': 'List', 'slice': 'List', 'unique': 'List',
    'flatten': 'List', 'chunk': 'List', 'concat': 'List', 'without': 'List', 'dict': 'Map', 'withKey': 'Map', 'round': 'double',
  };
  static const _typesOfMethods = {
    'toString': 'String', 'toStringAsFixed': 'String', 'toUpperCase': 'String', 'toLowerCase': 'String', 'trim': 'String',
    'substring': 'String', 'replaceAll': 'String', 'replaceFirst': 'String', 'padLeft': 'String', 'padRight': 'String', 'join': 'String',
    'toDouble': 'double', 'roundToDouble': 'double', 'floorToDouble': 'double', 'toInt': 'int', 'round': 'int', 'floor': 'int',
    'ceil': 'int', 'truncate': 'int', 'compareTo': 'int', 'indexOf': 'int', 'indexWhere': 'int', 'codeUnitAt': 'int', 'toList': 'List',
    'where': 'List', 'split': 'List', 'take': 'List', 'skip': 'List', 'sublist': 'List', 'expand': 'List', 'toSet': 'List',
  };

  /// The type of [e], as far as the code says it.
  String? typeOf(Expr e, Scope s) {
    switch (e) {
      case Lit(:final value):
        return value is int ? 'int' : value is double ? 'double' : value is String ? 'String' : value is bool ? 'bool' : null;
      case Str():
        return 'String';
      case ListLit():
        return 'List';
      case MapLit():
        return 'Map';
      case Wrapped(:final type, :final value):
        return type == null ? typeOf(value, s) : typeName(type);
      case Unary(op: '-', :final value):
        return typeOf(value, s);
      case Ternary(:final then, :final orElse):
        final t = typeOf(then, s);
        return t == typeOf(orElse, s) ? t : null;
      case Assign(:final value):
        return typeOf(value, s);
      case Bin(:final op, :final left, :final right):
        if (op == '/') return 'double';
        if (op == '~/') return 'int';
        final l = typeOf(left, s), r = typeOf(right, s);
        if (op == '??') return l == r ? l : null;
        if (op == '*' && l == 'String' || op == '+' && l == 'String') return 'String';
        if (const {'+', '-', '*', '%'}.contains(op)) {
          if (l == 'double' || r == 'double') return 'double';
          if (l == 'int' && r == 'int') return 'int';
        }
        return boolean(e, s) ? 'bool' : null;
      case Ident(:final name):
        return s.bound.containsKey(name) ? s.types[name] : s.env[name]?.val.type;
      case Prop(:final name):
        return name == 'length' ? 'int' : name == 'keys' || name == 'values' || name == 'reversed' ? 'List' : null;
      case Call():
        final f = e.function;
        if (f != null) return s.env[f] == null && !s.bound.containsKey(f) ? _typesOfCalls[f] : null;
        final c = e.callee;
        if (c is! Prop) return null;
        if (e.dotted == 'int.parse' || e.dotted == 'int.tryParse') return 'int';
        if (e.dotted == 'double.parse' || e.dotted == 'double.tryParse') return 'double';
        final t = typeOf(c.target, s);
        if (c.name == 'abs') return t;
        if (c.name == 'map') return t == 'List' ? 'List' : null;
        return _typesOfMethods[c.name];
      default:
        return null;
    }
  }

  bool _record(RecordDecl s, Info inf, _Ctx c) {
    final h = _hook(s.init);
    if (h != null && h.function == 'call' && !c.env.containsKey('call')) {
      _checkHook(h, s, inf, c);
      const slots = ['data', 'status', 'error', 'loading', 'run', 'progress'];
      final index = callVals.length;
      Val? first;
      for (var i = 0; i < s.names.length && i < slots.length; i++) {
        final name = s.names[i];
        if (name.isEmpty || name == '_') continue;
        final v = _val(slots[i] == 'run' ? VK.run : VK.state, name, s.line)
          ..reactive = true
          ..index = index
          ..boolean = slots[i] == 'loading';
        first ??= v;
        _set(c, name, v, declare: true);
      }
      callVals.add(first ?? (_val(VK.call, '', s.line)..index = index));
      return false;
    }
    _otherChanges([s.init], s, c);
    final derived = c.late || reads(s.init, c.env).derived;
    for (final name in s.names) {
      if (name.isEmpty || name == '_') continue;
      final v = derived
          ? (_val(VK.lost, name, s.line)
            ..reactive = true
            ..why = 'comes out of a record that depends on state. Take its fields one by one: final $name = x.\$1')
          : (_val(VK.server, name, s.line)..after = s);
      _set(c, name, v..mutated = _mutated.contains(name), declare: true);
    }
    return false;
  }

  Val _function(String name, Lambda fn, _Ctx c, int line) => _val(VK.fn, name, line)
    ..expr = fn
    ..env = c.env
    ..scope = Scope(c.env, before: c.before);

  void _functionReads(Val v) {
    final r = reads(v.expr!, {...v.env}..remove(v.name));
    var changes = false;
    _changes(v.expr!, const {}, (root, _, __) => changes = true);
    v
      ..reactive = r.reactive || changes
      ..late = r.late;
  }

  /// What [e] is as a value. [whole]: it is all that the statement gives [name].
  Val _value(String name, Expr e, _Ctx c, int line, Stmt s, {bool whole = false, bool late = false}) {
    late = late || c.late;
    final b = choice(e);
    if (b is Ident) {
      final v = c.env[b.name]?.val;
      if (v != null && v.kind != VK.state && !(whole && v.kind == VK.server)) return v;
    }
    if (b is Lambda) {
      final v = _function(name, b, c, line);
      _functionReads(v);
      return v;
    }
    final r = reads(e, c.env);
    if (b is Ternary && (r.derived || late)) {
      final test = _test(b.cond, Scope(c.env, before: c.before));
      final v = _val(VK.cond, name, line)
        ..test = test
        ..then = _value(name, b.then, c, line, s, late: late || test.state)
        ..orElse = _value(name, b.orElse, c, line, s, late: late || test.state);
      return _joined(v);
    }
    if (r.derived || late) {
      return _val(VK.leaf, name, line)
        ..expr = e
        ..env = c.env
        ..scope = Scope(c.env, before: late ? c.before ?? _startSeq[s] : null)
        ..reactive = r.reactive
        ..late = late || r.late
        ..type = typeOf(e, Scope(c.env))
        ..markup = r.markup
        ..events = r.events
        ..boolean = boolean(e, Scope(c.env));
    }
    if (!whole && _plain(e)) {
      // A side of a ?: that is only literals and locals: the browser can write it itself
      return _val(VK.leaf, name, line)
        ..expr = e
        ..env = c.env
        ..scope = Scope(c.env)
        ..type = typeOf(e, Scope(c.env))
        ..boolean = boolean(e, Scope(c.env));
    }
    final v = _val(VK.server, name, line)
      ..type = typeOf(e, Scope(c.env))
      ..boolean = boolean(e, Scope(c.env))
      ..mutated = _mutated.contains(name);
    if (whole) {
      final lit = bare(e);
      if (lit is Lit && lit.value is! String) v.constant = lit;
      v.after = s;
    } else {
      v.around = e;
    }
    return v;
  }

  static bool _plain(Expr e) =>
      e is Lit || e is Ident || (e is Str || e is ListLit || e is MapLit || e is KeyValue || e is Wrapped) && e.kids.every((k) => _plain(k as Expr));

  Val _joined(Val v) {
    final a = v.then!, b = v.orElse!;
    return v
      ..type = a.type == b.type ? a.type : null
      ..reactive = v.test!.state || a.reactive || b.reactive
      ..markup = a.markup || b.markup
      ..events = a.events || b.events
      ..boolean = a.boolean && b.boolean;
  }

  Test _test(Expr e, Scope scope) {
    final r = reads(e, scope.env);
    return Test(e, scope, truth(e, scope), r.reactive);
  }

  // --- statements that are an expression

  bool _expression(ExprStmt s, Info inf, _Ctx c) {
    final e = bare(s.expr);
    if (e is Throw) return true;
    if (e is Call) {
      final page = e.dotted;
      if (page == 'Page.redirect' || page == 'Page.redirectLocal') {
        _page('redirect', e, s, inf, c);
        return true;
      }
      if (page == 'Page.notFound') return true;
      if ((page == 'Page.title' || page == 'Page.head') && e.args.isNotEmpty) {
        _page(page == 'Page.title' ? 'title' : 'head', e, s, inf, c);
        return false;
      }
    }
    if (e is Assign && bare(e.target) is Ident || e is Step && bare(e.target) is Ident) {
      final target = bare(e is Assign ? e.target : (e as Step).target) as Ident;
      final bind = c.env[target.name];
      if (bind == null || bind.val.everywhere && !comp.params.any((p) => p.name == target.name)) return false;
      final old = bind.val;
      final Expr value;
      if (e is Assign) {
        value = e.op == '='
            ? e.value
            : Bin(e.src, e.start, e.end, e.op.substring(0, e.op.length - 1), target, e.value)
          ..made = e.op == '=' ? null : '(${target.text} ${e.op.substring(0, e.op.length - 1)} (${e.value.text}))';
      } else {
        final op = (e as Step).op[0];
        value = Bin(e.src, e.start, e.end, op, target, Lit(e.src, e.start, e.end, 1))..made = '(${target.text} $op 1)';
      }
      if (!identical(value, e is Assign ? e.value : null)) combined[s] = value;
      if (old.kind == VK.state) {
        if (c.late || reads(value, c.env).reactive) {
          throw error(
              '"${target.name}" is state: the body runs once, on the server, and can only set it from what doesn\'t depend '
              'on state. Set it in a handler, or compute the value in another local',
              s.line);
        }
        stateSets.add((s, target.name));
        return false;
      }
      if (old.kind == VK.call || old.kind == VK.run || old.kind == VK.fn) {
        _set(c, target.name, _lost(target.name, s.line, 'gets another value'));
        return false;
      }
      if (e is Assign && bare(e.value) is! Lambda) _otherChanges([e.value], s, c);
      _set(c, target.name, _value(target.name, value, c, s.line, s, whole: true));
      return false;
    }
    if (_callsPage(e) && (c.late || reads(e, c.env).reactive)) {
      throw error('Page.title(), head() and redirect() that depend on state stand in a statement of their own, or in an if', s.line);
    }
    _otherChanges([e], s, c);
    return false;
  }

  static bool _callsPage(Node e) =>
      e is Call && const {'Page.title', 'Page.head', 'Page.redirect', 'Page.redirectLocal'}.contains(e.dotted) ||
      e is! Lambda && e.kids.any(_callsPage);

  /// What `x += 1` and `x++` give x, as an expression.
  final Map<Stmt, Expr> combined = Map.identity();

  /// Statements of the body that set state: (statement, name)
  final List<(Stmt, String)> stateSets = [];

  Val _lost(String name, int line, String what) => _val(VK.lost, name, line)
    ..reactive = true
    ..why = what;

  void _page(String kind, Call e, Stmt s, Info inf, _Ctx c) {
    if (e.args.isEmpty) return;
    final value = e.args.first.value;
    final r = reads(value, c.env);
    if (c.inCompound) {
      if (c.late || r.reactive) {
        throw error(
            'Page.$kind() stands in a ${c.compound == 'loop' ? 'loop' : '"${c.compound}"'} and depends on state, which can\'t '
            'be followed. Compute its value first, then call Page.$kind() after the ${c.compound}',
            s.line);
      }
      return;
    }
    if (kind != 'redirect' && r.markup && (c.late || r.reactive)) {
      throw error('Page.$kind() that depends on state takes text, not markup', s.line);
    }
    final p = PageCall(kind, value, inf, c.late || r.reactive);
    if (!p.reactive && !_plain(value)) {
      // Computed by the server: kept, for when another call of the same kind depends on state
      p.kept = _val(VK.server, 'page$kind', s.line)..around = value;
    }
    pages.add(p);
  }

  /// What a statement changes otherwise: rows.add(x), m['k'] = v, items.forEach((i) { total += i; })
  void _otherChanges(List<Expr> exprs, Stmt s, _Ctx c) {
    for (final e in exprs) {
      _changes(e, const {}, (root, assigned, by) {
        final old = c.env[root.name]?.val;
        if (old == null || old.everywhere && !comp.params.any((p) => p.name == root.name)) return;
        if (old.kind == VK.state) {
          if (c.late || reads(by, c.env).reactive && assigned) {
            throw error('"${root.name}" is state: change it in a handler', s.line);
          }
          if (assigned) stateSets.add((s, root.name));
          return;
        }
        if (c.late || old.derived || reads(by, {...c.env}..remove(root.name)).derived) {
          _set(c, root.name,
              _lost(root.name, s.line, assigned ? 'gets its value inside an expression' : 'is changed here, with what depends on state,'));
        } else if (assigned) {
          _set(c, root.name, _val(VK.server, root.name, s.line)
            ..after = s
            ..mutated = old.mutated);
        }
      });
    }
  }

  // --- if

  bool _if(If s, Info inf, _Ctx c) {
    final scope = Scope(c.env, before: c.before);
    final test = inf.test = _test(s.cond, scope);
    _stack.add(inf);
    final t = c.copy();
    final e = c.copy();
    if (test.state && !c.late) {
      t
        ..late = true
        ..before = _startSeq[s]
        ..anchor = s;
      e
        ..late = true
        ..before = _startSeq[s]
        ..anchor = s;
    }
    final yes = test.truth;
    t.reach = bdd.and(c.reach, yes);
    e.reach = bdd.and(c.reach, bdd.not(yes));
    final thenIn = t.reach, elseIn = e.reach;
    final thenEnded = _walk(s.then, t);
    final elseEnded = s.orElse != null && _walk(s.orElse!, e);
    _stack.removeLast();
    inf
      ..thenLeaves = thenEnded
      ..elseLeaves = elseEnded;
    c.reach = bdd.or(t.reach, e.reach);
    if (thenEnded && elseEnded) return true;
    if (thenEnded) {
      c.env = _leave(c.env, e.env);
      return false;
    }
    if (elseEnded) {
      c.env = _leave(c.env, t.env);
      return false;
    }
    final merged = {...c.env};
    for (final name in c.env.keys) {
      final outer = c.env[name]!;
      Val of(Env env) => env[name]!.decl == outer.decl ? env[name]!.val : outer.val;
      final a = of(t.env), b = of(e.env);
      if (identical(a, b)) {
        merged[name] = Bind(outer.decl, a);
        continue;
      }
      final Val v;
      if (!test.state && !c.late && !inf.choosesReturn && !a.derived && !b.derived) {
        v = _val(VK.server, name, s.line)
          ..after = s
          ..type = a.type == b.type ? a.type : null
          ..boolean = a.boolean && b.boolean
          ..mutated = a.mutated || b.mutated;
      } else if (a.kind == VK.fn || b.kind == VK.fn || a.kind == VK.run || b.kind == VK.run) {
        v = _lost(name, s.line, 'is a function chosen by an if');
      } else {
        v = _joined(_val(VK.cond, name, s.line)
          ..test = test
          ..then = a
          ..orElse = b
          ..thenEnds = bdd.given(t.reach, thenIn)
          ..elseEnds = bdd.given(e.reach, elseIn));
      }
      merged[name] = Bind(outer.decl, v);
    }
    c.env = merged;
    return false;
  }

  /// The locals after a block, as it left those from outside it.
  static Env _leave(Env outer, Env inner) => {
        for (final MapEntry(key: name, value: bind) in outer.entries)
          name: inner[name]!.decl == bind.decl ? inner[name]! : bind,
      };

  // --- loops, try, and a switch whose patterns take its value apart

  bool _compound(Stmt s, String kind, Info inf, _Ctx c) {
    // What it changes, and whether state has a part in it
    final changed = <String, bool>{};
    final assigned = <String>{};
    final tainted = <String>{};
    bool taint(Node e) {
      if (reads(e, c.env).derived) return true;
      var found = false;
      void walk(Node n) {
        if (n is Ident && tainted.contains(n.name)) found = true;
        n.kids.forEach(walk);
      }

      walk(e);
      return found;
    }

    void visit(Stmt st, bool ctl) {
      for (final e in st.exprs) {
        if (st is VarDecl && bare(e) is Lambda) continue;
        _changes(e, const {}, (root, isAssigned, by) {
          final t = ctl || taint(by);
          changed[root.name] = (changed[root.name] ?? false) || t;
          if (isAssigned) assigned.add(root.name);
          if (t) tainted.add(root.name);
        });
      }
      if (st is VarDecl) {
        for (final (name, init) in st.vars) {
          if (init != null && taint(init)) tainted.add(name);
        }
      }
      if (st is RecordDecl && taint(st.init)) tainted.addAll(st.names);
      final inner = ctl || (st is If || st is Loop || st is Switch) && st.exprs.any(taint);
      if (st is Loop && st.name != null) {
        if (st.iterable != null && taint(st.iterable!)) tainted.add(st.name!);
        if (!st.declares) {
          changed[st.name!] = inner;
          assigned.add(st.name!);
        }
      }
      for (final k in st.stmts) {
        visit(k, inner);
      }
    }

    visit(s, c.late);
    visit(s, c.late);
    final decidedByState = c.late || s is! Try && s.exprs.any(taint);

    // Inside: for the returns and what calls Page
    final inner = c.copy()
      ..inCompound = true
      ..compound = kind
      ..late = decidedByState;
    Env loose() {
      final env = {...c.env};
      changed.forEach((name, t) {
        final old = env[name];
        if (old == null || old.val.kind == VK.state) return;
        env[name] = Bind(old.decl, t || old.val.derived ? _lost(name, s.line, 'is changed in a $kind') : _val(VK.server, name, s.line));
      });
      return env;
    }

    void branch(List<Stmt> list, Iterable<String> names) {
      final ctx = inner.copy()..env = loose();
      for (final n in names) {
        _set(ctx, n, tainted.contains(n) ? _lost(n, s.line, 'stands for what a $kind goes through') : _val(VK.server, n, s.line),
            declare: true);
      }
      _walk(list, ctx);
    }

    if (_returnsIn(s) || _pagesIn(s)) {
      _stack.add(inf);
      switch (s) {
        case Loop():
          branch([if (s.init != null) s.init!, ...s.body], [if (s.name != null) s.name!]);
        case Try():
          branch(s.body, const []);
          for (final (names, list) in s.catches) {
            branch(list, names);
          }
          if (s.finallyBody != null) branch(s.finallyBody!, const []);
        case Switch():
          for (final k in s.cases) {
            branch(k.body, const []);
          }
        default:
          break;
      }
      _stack.removeLast();
    }
    changed.forEach((name, t) {
      final old = c.env[name]?.val;
      if (old == null || old.everywhere && !comp.params.any((p) => p.name == name)) return;
      if (old.kind == VK.state) {
        if (!assigned.contains(name)) return;
        if (t || c.late) throw error('"$name" is state: change it in a handler', s.line);
        stateSets.add((s, name));
      } else if (t || old.derived) {
        _set(c, name, _lost(name, s.line, 'is changed in a $kind'));
      } else if (assigned.contains(name)) {
        _set(c, name, _val(VK.server, name, s.line)
          ..after = s
          ..mutated = old.mutated);
      }
    });
    return false;
  }

  static bool _returnsIn(Stmt s) => s is Return || s.stmts.any(_returnsIn);
  static bool _pagesIn(Stmt s) {
    bool inExpr(Expr e) => e is Call && (e.dotted?.startsWith('Page.') ?? false);
    return s is ExprStmt && inExpr(bare(s.expr)) || s.stmts.any(_pagesIn);
  }

  // --- conditions ----------------------------------------------------------------------------------------------------

  static const _pureMethods = {
    'contains', 'containsKey', 'startsWith', 'endsWith', 'toLowerCase', 'toUpperCase', 'trim', 'trimLeft', 'trimRight',
    'toString', 'indexOf', 'split', 'join', 'substring', 'replaceAll', 'padLeft', 'padRight', 'toInt', 'toDouble', 'round',
    'floor', 'ceil', 'abs', 'toStringAsFixed', 'compareTo', 'any', 'every', 'where', 'map', 'toList', 'firstWhere',
    'elementAt', 'take', 'skip',
  };

  /// Whether evaluating it twice gives the same and changes nothing.
  static bool pure(Node e) {
    if (e is Assign || e is Step || e is Await || e is Throw || e is Cascade || e is Jsx) return false;
    if (e is Call) {
      final c = e.callee;
      final known = c is Ident
          ? DartToJs.dartFuncs.contains(c.name) && c.name != 'zIndexNext' && c.name != 'zIndexRelease'
          : c is Prop && (_pureMethods.contains(c.name) && !(c.target is Ident && _upper((c.target as Ident).name)));
      if (!known) return false;
      return (c is Prop ? pure(c.target) : true) && e.args.every((a) => pure(a.value));
    }
    return e.kids.every(pure);
  }

  static bool _upper(String name) => name.codeUnitAt(0) >= 65 && name.codeUnitAt(0) <= 90;

  static const browserGlobals = {
    'window', 'document', 'console', 'navigator', 'location', 'history', 'localStorage', 'sessionStorage', 'Math', 'JSON',
    'Date', 'event', 'screen', 'performance', 'crypto', 'matchMedia', 'innerWidth', 'innerHeight', 'confirm', 'prompt',
    'alert', 'fetch', 'setTimeout', 'setInterval', 'clearTimeout', 'clearInterval', 'requestAnimationFrame',
    'encodeURIComponent', 'decodeURIComponent',
  };

  /// Whether the server can decide or compute [e]: it reads no state and nothing only the browser has.
  bool decidable(Expr e, Scope s) => _decidable(e, s, const {}) == _D.yes;

  /// Whether [e] would be decidable if what it reads had been computed earlier.
  String? tooLate(Expr e, Scope s) => _decidable(e, s, const {}) == _D.tooLate ? _tooLate : null;
  String? _tooLate;

  _D _decidable(Node e, Scope s, Set<String> inner) {
    _D all(Iterable<Node> nodes, [Set<String>? bound]) {
      var out = _D.yes;
      for (final n in nodes) {
        final d = _decidable(n, s, bound ?? inner);
        if (d == _D.no) return d;
        if (d == _D.tooLate) out = d;
      }
      return out;
    }

    switch (e) {
      case Assign() || Step() || Await() || Throw() || Jsx() || Cascade():
        return _D.no;
      case Ident():
        if (inner.contains(e.name)) return _D.yes;
        if (s.bound.containsKey(e.name)) return _D.no;
        final v = s.env[e.name]?.val;
        if (v == null) return s.handler || browserGlobals.contains(e.name) ? _D.no : _D.yes;
        if (v.kind == VK.unset) return _D.yes;
        if (v.kind == VK.fn) return v.reactive || v.late || s.handler ? _D.no : _D.yes;
        if (v.kind != VK.server || v.mutated) return _D.no;
        if (s.before != null && v.seq > s.before!) {
          _tooLate = e.name;
          return _D.tooLate;
        }
        return _D.yes;
      case Prop():
        if (e.target is Ident && (e.target as Ident).name == 'Page' && e.name == 'path') return _D.no;
        return _decidable(e.target, s, inner);
      case Call():
        final f = e.function;
        if (f != null && !inner.contains(f) && !s.bound.containsKey(f) && s.env[f] == null) {
          if (!DartToJs.dartFuncs.contains(f) && (s.handler || browserGlobals.contains(f))) return _D.no;
          return all(e.args.map((a) => a.value));
        }
        return all(e.kids);
      case Lambda():
        return all(e.kids, {...inner, ...e.params.map((p) => p.name), if (e.body != null) ..._declared(e.body!)});
      case ForItem():
        final d = _decidable(e.iterable, s, inner);
        return d == _D.no ? d : all([e.iterable, e.item], {...inner, e.name});
      default:
        return all(e.kids);
    }
  }

  static const _comparisons = {'==', '!=', '<', '>', '<=', '>='};
  static const _booleanCalls = {
    'contains', 'containsKey', 'startsWith', 'endsWith', 'isAllowed', 'is_allowed', 'truthy', 'isEmpty', 'isNotEmpty',
    'eq', 'ne', 'any', 'every', 'all',
  };

  /// Whether [e] is surely true or false, and not null.
  bool boolean(Expr e, Scope s) {
    switch (e) {
      case Lit(:final value):
        return value is bool;
      case Wrapped():
        return e.type == 'bool' || e.type == null && boolean(e.value, s);
      case Unary(:final op):
        return op == '!';
      case IsTest():
        return true;
      case Bin(:final op, :final left, :final right):
        if (_comparisons.contains(op) || op == '&&' || op == '||') return true;
        if (op == '??') return boolean(right, s);
        // (both are, or the code doesn't compile)
        return const {'&', '|', '^'}.contains(op) && (boolean(left, s) || boolean(right, s));
      case Ternary(:final then, :final orElse):
        return boolean(then, s) && boolean(orElse, s);
      case SwitchExpr(:final asTernary):
        return asTernary != null && boolean(asTernary, s);
      case Prop(:final name, :final nullAware):
        return (name == 'isEmpty' || name == 'isNotEmpty') && !nullAware;
      case Call(:final callee):
        return callee is Ident
            ? _booleanCalls.contains(callee.name) && s.env[callee.name] == null
            : callee is Prop && !callee.nullAware && _booleanCalls.contains(callee.name);
      case Ident(:final name):
        return s.bound.containsKey(name) ? s.bound[name] != null : s.env[name]?.val.boolean ?? false;
      default:
        return false;
    }
  }

  /// When [e] is true.
  int truth(Expr e, Scope s) => _equals(e, true, s);

  Decision? decisionOf(Expr e) => _decisionOf[e];

  /// The server's answer to [e], which is [decidable].
  Decision decision(Expr e, Scope s) => _decisionOf[e] ??= () {
        final b = bare(e);
        if (b is Ident && s.env[b.name] != null && !s.bound.containsKey(b.name)) return _valDecision(s.env[b.name]!.val);
        final key = _simple(e) ? _key(e, s) : null;
        Decision make() {
          final d = Decision(bdd.newVariable(decided: true), e);
          decisions.add(d);
          return d;
        }

        return key == null ? make() : _decisionFor.putIfAbsent(key, make);
      }();

  Decision byVariable(int v) => decisions.firstWhere((d) => d.variable == v);

  /// Only locals and literals: asked again, it has the same answer, also when objects changed in between.
  static bool _simple(Expr e) => e is Lit || e is Ident || (e is Bin || e is Unary || e is Wrapped) && e.kids.every((k) => _simple(k as Expr));

  int _atom(String? key, Scope s) {
    if (key == null) return bdd.variable(bdd.newVariable(decided: false));
    return bdd.at(s.moment, bdd.variable(_atoms[key] ??= bdd.newVariable(decided: false)));
  }

  int _equals(Expr e, Object? c, Scope s) {
    e = bare(e);
    if (e is Lit) return e.value == c ? Bdd.yes : Bdd.no;
    if (e is Ident && !s.bound.containsKey(e.name)) {
      final v = s.env[e.name]?.val;
      if (v != null && v.kind == VK.unset) return c == null ? Bdd.yes : Bdd.no;
      if (v?.constant != null && !v!.mutated) return v.constant!.value == c ? Bdd.yes : Bdd.no;
    }
    if (decidable(e, s)) {
      if (c == true) return bdd.variable(decision(e, s).variable);
      if (boolean(e, s)) return c == false ? bdd.not(bdd.variable(decision(e, s).variable)) : Bdd.no;
      return _atom(null, s);
    }
    final ch = choice(e);
    if (ch is Ternary) return bdd.choose(truth(ch.cond, s), _equals(ch.then, c, s), _equals(ch.orElse, c, s));
    if (e is Ident) {
      if (s.bound.containsKey(e.name)) {
        final known = s.bound[e.name];
        if (known == null || c is! bool) return known != null && c == null ? Bdd.no : _atom(null, s);
        return c ? known : bdd.not(known);
      }
      final v = s.env[e.name]?.val;
      if (v != null) return bdd.at(s.moment, _valEquals(v, c));
    }
    if (e is Bin && e.op == '??') {
      return bdd.choose(_equals(e.left, null, s), _equals(e.right, c, s), _equals(e.left, c, s));
    }
    if (boolean(e, s)) {
      if (c is! bool) return Bdd.no;
      final t = _trueWhen(e, s);
      return c ? t : bdd.not(t);
    }
    return _is(_key(e, s), c, s);
  }

  /// Whether what [key] names is c. It is one of true, false and null at most.
  int _is(String? key, Object? c, Scope s) {
    if (key == null) return _atom(null, s);
    if (c == true) return _atom('$key is true', s);
    if (c == false) return bdd.and(bdd.not(_atom('$key is true', s)), _atom('$key is false', s));
    if (c == null) {
      return bdd.and(bdd.and(bdd.not(_atom('$key is true', s)), bdd.not(_atom('$key is false', s))), _atom('$key is null', s));
    }
    return _atom('$key == ${_literal(c)}', s);
  }

  int _valEquals(Val v, Object? c) {
    final known = _valTruths[v] ??= {};
    final at = known[c];
    if (at != null) return at;
    final int out;
    switch (v.kind) {
      case VK.leaf:
        out = _equals(v.expr!, c, v.scope);
      case VK.cond:
        out = bdd.choose(v.test!.truth, _valEquals(v.then!, c), _valEquals(v.orElse!, c));
      case VK.unset:
        out = c == null ? Bdd.yes : Bdd.no;
      case VK.server when v.constant != null && !v.mutated:
        out = v.constant!.value == c ? Bdd.yes : Bdd.no;
      case VK.server when !v.mutated:
        final d = _valDecision(v);
        if (c == true) {
          out = bdd.variable(d.variable);
        } else if (v.boolean) {
          out = c == false ? bdd.not(bdd.variable(d.variable)) : Bdd.no;
        } else {
          out = _atom('v${v.id} is $c', const Scope({}));
        }
      default:
        if (v.boolean) {
          final t = _atom('v${v.id}', const Scope({}));
          out = c == true ? t : c == false ? bdd.not(t) : Bdd.no;
        } else {
          out = _is('v${v.id}', c, const Scope({}));
        }
    }
    return known[c] = out;
  }

  /// Decisions that are the value of a local: made where it gets it.
  final Map<Decision, Val> valDecisions = Map.identity();

  Decision _valDecision(Val v) => _decisionFor.putIfAbsent('v${v.id}', () {
        final d = Decision(bdd.newVariable(decided: true), Ident(src, 0, 0, v.name)..made = v.name);
        decisions.add(d);
        valDecisions[d] = v;
        return d;
      });

  static const _mirrored = {'<': '>', '>': '<', '<=': '>=', '>=': '<=', '==': '==', '!=': '!='};

  int _trueWhen(Expr e, Scope s) {
    switch (e) {
      case Unary(op: '!'):
        return bdd.not(truth(e.value, s));
      case Bin(op: '&&' || '&'):
        return bdd.and(truth(e.left, s), truth(e.right, s));
      case Bin(op: '||' || '|'):
        return bdd.or(truth(e.left, s), truth(e.right, s));
      case Bin(op: '^'):
        final l = truth(e.left, s), r = truth(e.right, s);
        return bdd.choose(l, bdd.not(r), r);
      case Bin():
        var left = bare(e.left), right = bare(e.right);
        var op = e.op;
        if (left is Lit && right is! Lit) {
          (left, right) = (right, left);
          op = _mirrored[op]!;
        }
        if (op == '!=') return bdd.not(_compared('==', left, right, s));
        if (right is Lit && right.value is num) {
          // (what isn't > 3 is <= 3)
          if (op == '<=') return bdd.not(_compared('>', left, right, s));
          if (op == '>=') return bdd.not(_compared('<', left, right, s));
        }
        return _compared(op, left, right, s);
      case Prop(name: 'isEmpty'):
        return _empty(e.target, s);
      case Prop(name: 'isNotEmpty'):
        return bdd.not(_empty(e.target, s));
      case Call(function: 'isEmpty') when e.args.length == 1:
        return _empty(e.args.first.value, s);
      case Call(function: 'isNotEmpty') when e.args.length == 1:
        return bdd.not(_empty(e.args.first.value, s));
      default:
        return _atom(_key(e, s), s);
    }
  }

  int _empty(Expr e, Scope s) {
    final k = _key(e, s);
    return _atom(k == null ? null : '$k is empty', s);
  }

  int _compared(String op, Expr left, Expr right, Scope s) {
    if (right is Lit) {
      final n = right.value;
      final counted = _counted(left, s);
      if (counted != null && n is num) {
        if (op == '==' && n == 0 || op == '<' && n == 1) return _empty(counted, s);
        if (op == '>' && n == 0) return bdd.not(_empty(counted, s));
        if (op == '<' && n <= 0) return Bdd.no;
      }
      if (op == '==') return _equals(left, n, s);
    } else if (op == '==' && boolean(left, s) && boolean(right, s)) {
      final l = truth(left, s), r = truth(right, s);
      return bdd.choose(l, r, bdd.not(r));
    }
    final a = _key(left, s), b = _key(right, s);
    return _atom(a == null || b == null ? null : '$a $op $b', s);
  }

  /// x for x.length, size(x) and len(x)
  Expr? _counted(Expr e, Scope s) {
    if (e is Prop && e.name == 'length' && !e.nullAware) return e.target;
    if (e is Call && (e.function == 'size' || e.function == 'len') && s.env[e.function] == null && e.args.length == 1) {
      return e.args.first.value;
    }
    return null;
  }

  static String _literal(Object? v) =>
      v is String ? "'${v.replaceAll('\\', '\\\\').replaceAll("'", "\\'")}'" : v is num && v == v.roundToDouble() ? '${v.toInt()}' : '$v';

  /// A name for the value of [e], the same for the same value; null when it may be another each time.
  String? _key(Expr e, Scope s) {
    e = bare(e);
    String? join(String head, Iterable<Node> kids) {
      final out = StringBuffer('($head');
      for (final k in kids) {
        final x = _key(k as Expr, s);
        if (x == null) return null;
        out.write(' $x');
      }
      return (out..write(')')).toString();
    }

    switch (e) {
      case Lit(:final value):
        return _literal(value);
      case Ident(:final name):
        if (s.bound.containsKey(name)) return null;
        final v = s.env[name]?.val;
        if (v == null) return browserGlobals.contains(name) ? null : 'g:$name';
        if (v.kind == VK.leaf) return _key(v.expr!, v.scope);
        return 'v${v.id}';
      case Prop():
        if (e.target is Ident && (e.target as Ident).name == 'Page' && e.name == 'path') return 'path';
        return join('.${e.name}', [e.target]);
      case Index():
        return join('[]', [e.target, e.key]);
      case Unary(:final op):
        return join(op, e.kids);
      case Bin(:final op):
        return join(op, e.kids);
      case Str():
        return join('str', [for (final p in e.parts) p is Expr ? p : Lit(e.src, e.start, e.end, p)]);
      case IsTest():
        return join('is${e.negated ? '!' : ''} ${e.type}', e.kids);
      case Wrapped():
        return _key(e.value, s);
      case Ternary():
        return join('?', e.kids);
      case Call() when pure(e):
        final c = e.callee;
        if (c is Ident && (s.env[c.name] != null || s.bound.containsKey(c.name))) return null;
        return c is Ident
            ? join('${c.name}()', e.args.map((a) => a.value))
            : join('.${(c as Prop).name}()', [c.target, ...e.args.map((a) => a.value)]);
      default:
        return null;
    }
  }
}

enum _D { yes, no, tooLate }
