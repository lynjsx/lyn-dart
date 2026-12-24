/// Compiles one component: its Dart for the server and its JavaScript for the browser, from what [Flow] found out.
///
/// The Dart is the body as it is written, with what the page needs added to it: the server's answers (`__c1`), the
/// values of locals that have another one later (`__v2`), and at each return the registration of the island with what
/// its JavaScript reads, each as far as the answers say a state can lead there.
library;

import 'dart:convert';

import '../core/errors.dart';
import '../core/json_util.dart';
import 'analyzer.dart';
import 'bdd.dart';
import 'dart_ast.dart';
import 'dart_emitter.dart';
import 'dart_to_js.dart';
import 'flow.dart';
import 'jsx_ast.dart';

class CompMeta {
  final bool interactive;
  final List<String> modules;
  final List<String> dartHelpers;
  final int jsBytes;

  const CompMeta({
    required this.interactive,
    this.modules = const [],
    this.dartHelpers = const [],
    this.jsBytes = 0,
  });
}

class CompiledComponent {
  /// Lines before the body
  final List<String> before;
  final String body;
  final String js;
  final CompMeta meta;

  /// Components with markup in them that this one keeps alive: (the component, the line of that markup)
  final List<(String, int)> aliveIn;
  const CompiledComponent(this.before, this.body,
      {this.js = '', this.meta = const CompMeta(interactive: false), this.aliveIn = const []});
}

/// A return the server chooses, or all those state chooses between: one island, with its own JavaScript.
class _Unit {
  final String name;
  final List<Returned> returns;
  final bool chosen;
  Needs needs = Needs();
  final List<String> events = [];
  final Map<String, String> texts = {};
  final List<String> attrs = [];
  final Map<String, String> blocks = {};
  bool alive = true;
  _Unit(this.name, this.returns, this.chosen);
}

/// What of a value is read: which parts of itself, and of its fields.
class _Shape {
  final Map<Part, int> parts = {};
  final Map<String, _Shape> fields = {};

  /// When anything of it is.
  int any(Bdd bdd) => [...parts.values, ...fields.values.map((f) => f.any(bdd))].fold(Bdd.no, bdd.or);

  /// What ComponentContext.project() is told, where it already holds that [known].
  String code(Bdd bdd, int known, String Function(int) guard) {
    int f(int x) => bdd.given(x, known);
    final whole = f(parts[Part.whole] ?? Bdd.no);
    if (whole == Bdd.yes) return 'true';
    final items = [
      if (parts[Part.size] case final s? when f(s) != Bdd.no) (f(s), 'ComponentContext.size: true'),
      for (final MapEntry(key: name, value: shape) in fields.entries)
        if (f(shape.any(bdd)) case final reached when reached != Bdd.no)
          (reached, '${name == Read.each ? 'ComponentContext.each' : LynJson.dartQuote(name)}: ${shape.code(bdd, bdd.and(known, reached), guard)}'),
    ];
    final out = '<String, Object>{${items.map((i) => i.$1 == Bdd.yes ? i.$2 : 'if (${guard(i.$1)}) ${i.$2}').join(', ')}}';
    return whole == Bdd.no ? out : '(${guard(whole)} ? true : $out)';
  }
}

class ComponentCompiler {
  final Analysis _analysis;
  final CompDef comp;
  final Set<String> _serverFns;
  final DartEmitter _dart;
  late Flow _flow;
  late DartToJs _js;

  // Numbers of what the browser finds again in the markup
  int _elements = 0;
  int _slots = 0;
  final Map<Object, int> _elementOf = Map.identity();
  final Map<JsxExpr, (String, int)> _slotOf = Map.identity();

  bool _titleBefore = false;
  final List<(String, int)> _aliveIn = [];

  final Set<Val> _kept = Set.identity();
  final Map<Stmt, StringBuffer> _before = Map.identity();
  final Map<Stmt, StringBuffer> _after = Map.identity();

  ComponentCompiler(this._analysis, this.comp, this._serverFns, this._dart);

  static final _fileVar = RegExp(r'^(?:late\s+)?(?:final|const|var|[A-Za-z_][\w.<>?, ]*)\s+(?:[A-Za-z_][\w.<>?, ]*\s+)?([A-Za-z_]\w*)\s*=');

  CompiledComponent compile() {
    final fileVars = [
      for (final d in _analysis.topDecls)
        if (_fileVar.firstMatch(d) case final m?) m[1]!,
    ];
    try {
      _flow = Flow(comp, _analysis.jsxNodes, _analysis.file, _serverFns, fileVars, guarded: _dart.guarded);
    } on CompileError {
      if (comp.isInteractive) rethrow;
      return CompiledComponent(const [], _dart.replaceStaticJsx(comp.body));
    } on TooManyWays {
      throw _tooMany();
    }
    _js = DartToJs(_flow);
    comp.isInteractive = _flow.hasEvents || _flow.info.keys.any((s) => _flow.hookOf(s) != null) || _readsPath();
    if (!comp.isInteractive) {
      for (final r in _flow.returns) {
        final v = r.stmt.value;
        if (v != null && _mayBeNull(v)) _flow.src.replace(v.start, v.end, _returned(v));
      }
      return CompiledComponent(const [], _dart.replaceStaticJsx(_flow.src.render()));
    }
    try {
      return _compile();
    } on TooManyWays {
      throw _tooMany();
    }
  }

  CompileError _tooMany() => CompileError(
      'There are too many conditions in <${comp.name}> to follow. Split it into smaller components', _analysis.file, comp.line, 1);

  /// (without state, what depends on it depends on the page's address)
  bool _readsPath() =>
      _flow.pages.any((p) => p.reactive) ||
      _flow.returns.any((r) => r.chosen || r.stmt.value != null && _flow.reads(r.stmt.value!, r.info.env).reactive);

  CompiledComponent _compile() {
    // What each return shows
    final units = <_Unit>[];
    for (final r in _flow.returns) {
      if (r.chosen && units.any((u) => u.chosen)) {
        units.firstWhere((u) => u.chosen).returns.add(r);
      } else {
        units.add(_Unit(units.isEmpty ? comp.name : '${comp.name}:${units.length + 1}', [r], r.chosen));
      }
    }
    if (units.isEmpty) throw _flow.error('This component returns nothing', comp.line);
    final js = StringBuffer();
    for (final u in units) {
      _js.needs = u.needs;
      final definition = _define(u);
      u.alive = definition.isNotEmpty || units.length == 1;
      if (u.alive) js.write('__lyn.register(${LynJson.quote(u.name)}, { $definition });\n');
    }

    // What the page brings for it
    final registrations = <Returned, String Function()>{
      for (final u in units)
        for (final r in u.returns) r: _registration(u, r),
    };
    _decide();
    final returns = {for (final u in units) for (final r in u.returns) r.stmt: (u, r)};
    _editExpressions();

    // The server's side
    final declared = <String>[
      for (final name in _flow.subjects.values) 'dynamic $name',
      for (final v in _kept) 'dynamic __v${v.id}',
      for (final d in _flow.decisions)
        if (d.used) 'bool? ${d.name}',
    ];
    final before = <String>[
      'final __ctx = ComponentContext.current;',
      "final __lynId = __ctx?.nextIslandId() ?? 'i1';",
      'final __lynState = <String, dynamic>{};',
      'final __lynLive = <String, dynamic>{};',
      'final __lynCapture = <String, dynamic>{};',
      if (_titleBefore) "__lynCapture['__title'] = ComponentContext.title;",
      for (final d in declared) '$d;',
      for (final d in _flow.decisions)
        if (d.used && (_flow.valDecisions[d]?.everywhere ?? false)) '${d.name} = (${d.expr.text} as dynamic) == true;',
    ];
    for (final s in _flow.body) {
      _edit(s, returns, registrations);
    }
    final body = _dart.replaceStaticJsx(_flow.src.render());

    final definitions = _js.definitions;
    var code = definitions.isEmpty ? js.toString() : '{ $definitions${js.toString().trimRight()} }\n';
    final forced = _flow.decisions.where((d) => d.forced).map((d) => d.variable).toSet();
    if (forced.isNotEmpty) {
      var asked = false;
      code = code.replaceAllMapped(RegExp(r'(?<![\w$.])p\.__c(\d+)\b'), (m) {
        if (!forced.contains(int.parse(m[1]!))) return m[0]!;
        asked = true;
        return r'$asked(' '${m[0]})';
      });
      if (asked) {
        code = '{ const \$asked = (v) => { if (v == null) throw new Error("A condition of <${comp.name}> failed on the server"); '
            'return v; }; ${code.trimRight()} }\n';
      }
    }
    return CompiledComponent(
      before,
      body,
      js: code,
      aliveIn: _aliveIn,
      meta: CompMeta(
        interactive: true,
        modules: _js.usedModules.toList()..sort(),
        dartHelpers: _js.usedDart.toList()..sort(),
        jsBytes: utf8.encode(code).length,
      ),
    );
  }

  // --- the browser's side --------------------------------------------------------------------------------------------

  /// The definition of an island: what __lyn.register() gets.
  String _define(_Unit u) {
    final parts = <String>[];
    final last = u.returns.last;
    bool earlier(Stmt s) => s.start < u.returns.first.stmt.start;

    final contexts = <String>[];
    final calls = <String>[];
    for (final s in _flow.body) {
      final h = _flow.hookOf(s);
      if (h == null || !earlier(s)) continue;
      final inf = _flow.info[s];
      if (inf == null) continue;
      switch (h.function) {
        case 'context':
          _js.usedModules.add('context');
          final key = Flow.bare(h.args.first.value);
          if (key is! Lit || key.value is! String) throw _flow.error("context() takes its key as text: context('cart')", s.line);
          contexts.add('${LynJson.quote((s as VarDecl).vars.first.$1)}: ${LynJson.quote(key.value as String)}');
        case 'live':
          _js.usedModules.addAll(const ['live', 'server']);
        case 'call':
          calls.add(_callJs(s, h, _js.at(inf.scope, inf.reach)));
      }
    }
    if (contexts.isNotEmpty) parts.add('context: { ${contexts.join(', ')} }');
    if (calls.isNotEmpty) {
      _js.usedModules.add('call');
      parts.add('calls: [ ${calls.join(', ')} ]');
    }

    if (u.chosen) {
      for (final r in u.returns) {
        _checkLater(u.needs, r.info.env);
      }
      final slot = _slots++;
      u.blocks['$slot'] = _chosenJs(u);
      for (final r in u.returns) {
        _elementOf[r.stmt] = slot;
      }
      _js.usedModules.add('blocks');
    } else {
      _bindReturn(u, last);
    }
    if (u.events.isNotEmpty) parts.add('events: [ ${u.events.join(', ')} ]');
    if (u.texts.isNotEmpty) parts.add('texts: { ${u.texts.entries.map((e) => '"${e.key}": ${e.value}').join(', ')} }');
    if (u.attrs.isNotEmpty) parts.add('attrs: [ ${u.attrs.join(', ')} ]');
    if (u.blocks.isNotEmpty) {
      _js.usedModules.add('blocks');
      parts.add('blocks: { ${u.blocks.entries.map((e) => '"${e.key}": ${e.value}').join(', ')} }');
    }
    final pages = _pageJs();
    if (pages.isNotEmpty) parts.add('page: [ ${pages.join(', ')} ]');
    if (_js.usedPath) parts.add('nav: true');
    return parts.join(', ');
  }

  String _callJs(Stmt s, Call h, At at) {
    final vars = <String>[];
    if (s is RecordDecl) {
      const slots = ['data', 'status', 'error', 'loading', 'run', 'progress'];
      for (var i = 0; i < s.names.length && i < slots.length; i++) {
        if (slots[i] == 'run' || s.names[i].isEmpty || s.names[i] == '_') continue;
        vars.add('${LynJson.quote(slots[i])}: ${LynJson.quote(s.names[i])}');
      }
    } else {
      final name = (s as VarDecl).vars.first.$1;
      for (final slot in const ['data', 'status', 'error', 'loading', 'progress']) {
        vars.add('"$slot": ${LynJson.quote('${name}_$slot')}');
      }
    }
    final fields = ['vars: { ${vars.join(', ')} }'];
    if (h.args.isEmpty) throw _flow.error('call() needs the URL or the function to call', s.line);
    final options = _options(h);
    final target = Flow.bare(h.args.first.value);
    final v = target is Ident ? at.scope.env[target.name]?.val : null;
    final callback = target is Lambda || v?.kind == VK.fn;
    if (callback) {
      fields.add('fn: ${_js.callback(h.args.first.value, at.copy())}');
    } else {
      fields.add('url: (s, p) => (${_js.expr(h.args.first.value, at.copy())})');
    }
    for (final name in callback ? const ['lazy'] : const ['method', 'body', 'headers', 'credentials', 'lazy']) {
      final o = options[name];
      if (o != null) fields.add('$name: (s, p) => (${_js.expr(o, at.copy())})');
    }
    return '{ ${fields.join(', ')} }';
  }

  /// The options of a call(): named arguments, a dict('method', 'POST') or a map.
  Map<String, Expr> _options(Call h) {
    final out = <String, Expr>{};
    for (final a in h.args.skip(1)) {
      final v = Flow.bare(a.value);
      if (a.name != null) {
        out[a.name!] = a.value;
      } else if (v is Call && v.function == 'dict') {
        for (var i = 0; i + 1 < v.args.length; i += 2) {
          final k = Flow.bare(v.args[i].value);
          if (k is Lit) out['${k.value}'] = v.args[i + 1].value;
        }
      } else if (v is MapLit) {
        for (final e in v.items.whereType<KeyValue>()) {
          final k = Flow.bare(e.key);
          if (k is Lit) out['${k.value}'] = e.value;
        }
      }
    }
    return out;
  }

  /// What the browser renders when state chooses the return: the body's conditions and returns.
  String _chosenJs(_Unit u) {
    final only = u.returns.length == 1 && identical(u.returns.first.info.list, _flow.body) && u.returns.first.info.anchor == u.returns.first.stmt;
    String returned(Returned r) {
      final at = _js.at(r.info.scope, r.info.reach);
      final needs = _js.needs;
      _js.needs = Needs();
      final js = r.stmt.value == null ? 'null' : _js.expr(r.stmt.value!, at);
      _checkLater(_js.needs, r.info.env);
      needs.add(_flow.bdd, _js.needs, Bdd.yes, 0);
      _js.needs = needs;
      return js;
    }

    if (only) return '(s, p) => (${returned(u.returns.first)})';
    final js = _js.bodyOf(_flow.body, (r, inf) {
      final found = u.returns.where((x) => identical(x.stmt, r)).firstOrNull;
      return found == null ? '' : 'return ${returned(found)};';
    }, (_, __) => '');
    return '(s, p) => { $js${js.endsWith('}') ? ' return null;' : ''} }';
  }

  /// Code that runs later sees what a local holds at the end, so what it was written with has to be that.
  void _checkLater(Needs needs, Env end) {
    for (final (name, bind, line) in needs.later) {
      final now = end[name];
      if (now != null && now.decl == bind.decl && !identical(now.val, bind.val)) {
        throw _flow.error(
            '"$name" gets another value after the handler that reads it here was written. Use another local for the second value', line);
      }
    }
  }

  List<String> _pageJs() {
    final out = <String>[];
    void add(String kind, String fn) {
      if (kind == 'redirect') _js.usedModules.add('nav');
      out.add('{ kind: "$kind", fn: $fn }');
    }

    String value(PageCall p) {
      final at = _js.at(p.info.scope, p.info.reach);
      return p.kept == null ? _js.expr(p.value, at) : _js.value(p.kept!, p.value, at);
    }

    bool first(PageCall p) =>
        identical(p.info.list, _flow.body) && !p.info.late_ && !_flow.returns.any((r) => r.stmt.start < p.info.stmt.start);

    final titles = _flow.pages.where((p) => p.kind == 'title').toList();
    if (titles.any((p) => p.reactive)) {
      if (titles.length == 1 && first(titles.first)) {
        add('title', '(s, p) => (${value(titles.first)})');
      } else {
        final js = _js.bodyOf(_flow.body, (_, __) => 'return t;', (s, _) {
          final p = titles.where((p) => identical(p.info.stmt, s)).firstOrNull;
          return p == null ? '' : 't = ${value(p)};';
        });
        // (the title from before this component: what the page has when none of these applies)
        _titleBefore = true;
        add('title', '(s, p) => { let t = p.__title; $js return t; }');
      }
    }
    for (final p in _flow.pages) {
      if (p.kind == 'title' || !p.reactive) continue;
      if (first(p)) {
        add(p.kind, '(s, p) => (${value(p)})');
      } else {
        final js = _js.bodyOf(_flow.body, (_, __) => 'return null;', (s, _) => identical(p.info.stmt, s) ? 'return ${value(p)};' : '');
        add(p.kind, '(s, p) => { $js return null; }');
      }
    }
    return out;
  }

  static final _lists = RegExp(r'\b(map|filter|where|range|slice|chunk|flatten)\s*\(');

  /// Whether what [e] gives can be more than text: a list, markup, or nothing.
  bool _isBlock(Expr e, Env env) {
    if (e.text.contains('?') || _lists.hasMatch(e.text)) return true;
    final b = Flow.bare(e);
    if (b is! Ident) return false;
    bool block(Val v) =>
        v.kind == VK.leaf && _isBlock(v.expr!, v.env) || v.kind == VK.cond && (v.markup || block(v.then!) || block(v.orElse!));
    final v = env[b.name]?.val;
    return v != null && block(v);
  }

  /// Finds what is alive in the markup of a return the server chooses.
  void _bindReturn(_Unit u, Returned r) {
    final value = r.stmt.value;
    if (value == null) return;
    final env = r.info.env;
    String? component;
    void alive(JsxNode n) {
      if (component != null) _aliveIn.add((component!, n.line));
    }

    void bind(JsxNode n, At at) {
      if (n is JsxExpr) {
        final e = _flow.code(n);
        final reads = _flow.reads(e, env);
        if (!reads.reactive && !reads.events && !reads.late) return;
        alive(n);
        final slot = _slots++;
        if (reads.markup || reads.events || _isBlock(e, env)) {
          u.blocks['$slot'] = '(s, p) => (${_js.content(e, at.copy())})';
          _slotOf[n] = ('b', slot);
        } else {
          u.texts['$slot'] = '(s, p) => (${_js.content(e, at.copy())})';
          _slotOf[n] = ('t', slot);
        }
        return;
      }
      if (n is! JsxElement) return;
      var inside = at;
      for (final c in n.conditions(_flow.guarded)) {
        inside = at.copy(reach: _flow.bdd.and(inside.reach, _flow.truth(_flow.condition(c), at.scope)));
      }
      if (!n.isComponent && !n.isFragment) {
        int element() {
          if (!_elementOf.containsKey(n)) alive(n);
          return _elementOf[n] ??= _elements++;
        }
        for (final a in n.attrs) {
          if (!a.isExpr || a.name == 'permission') continue;
          final e = _flow.code(a);
          if (a.isEvent) {
            final js = _js.handler(e, inside.copy(), mount: a.eventName == 'mount');
            u.events.add('{ el: ${element()}, event: ${LynJson.quote(a.eventName)}, fn: $js }');
          } else if (_flow.reads(e, env).reactive) {
            u.attrs.add('{ el: ${element()}, attr: ${LynJson.quote(a.name)}, fn: (s, p) => (${_js.shown(e, inside.copy())}) }');
          }
        }
      }
      final outer = component;
      if (n.isComponent) component = n.tag;
      for (final c in n.children) {
        bind(c, inside);
      }
      component = outer;
    }

    final at = _js.at(r.info.scope, r.info.reach);
    final e = Flow.bare(value);
    if (e is Jsx) bind(_flow.jsx[e.id], at);
    _checkLater(u.needs, env);
  }

  // --- what the page brings ------------------------------------------------------------------------------------------

  /// The registration of the island at [r]: written when all is known.
  String Function() _registration(_Unit u, Returned r) {
    if (!u.alive) return () => '';
    final bdd = _flow.bdd;
    final here = bdd.server(r.info.reach);
    final guards = <int, String>{};
    final lines = StringBuffer();
    final shared = StringBuffer();

    String guard(int f) {
      if (f == Bdd.yes) return 'true';
      if (f == Bdd.no) return 'false';
      return guards[f] ??= () {
        final d = _flow.byVariable(bdd.varOf(f))..used = true;
        final h = guard(bdd.highOf(f)), l = guard(bdd.lowOf(f));
        final code = h == 'true' && l == 'false'
            ? '${d.name} == true'
            : h == 'false' && l == 'true'
                ? '${d.name} == false'
                : 'ComponentContext.when(${d.name}, $h, $l)';
        if (code.length < 60) return code;
        final name = '__g${guards.length + 1}';
        shared.write('final $name = $code; ');
        return name;
      }();
    }

    int when(int f) => bdd.given(bdd.server(f), here);
    void add(int f, String code) => lines.write(f == Bdd.yes ? '$code ' : 'if (${guard(f)}) $code ');

    u.needs.decisions.forEach((d, f) {
      f = when(f);
      if (f == Bdd.no) return;
      d.used = true;
      add(f, '{ if (${d.name} != null) __lynCapture[${LynJson.quote(d.name)}] = ${d.name}; }');
    });
    final shapes = <Val, _Shape>{};
    u.needs.values.forEach((read, f) {
      f = when(f);
      final root = read.root;
      if (f == Bdd.no || root is! Val) return;
      var at = shapes[root] ??= _Shape();
      for (final name in read.path) {
        at = at.fields[name] ??= _Shape();
      }
      at.parts[read.part] = bdd.or(at.parts[read.part] ?? Bdd.no, f);
    });
    shapes.forEach((v, shape) {
      final value = _valueAt(v, r.info.env);
      final key = LynJson.quote(_js.keyOf(v));
      final any = shape.any(bdd);
      if (shape.parts[Part.whole] == any) {
        add(any, '__lynCapture[$key] = $value;');
        return;
      }
      final simple = shape.parts.isEmpty && shape.fields.entries.every((f) => f.key != Read.each && f.value.fields.isEmpty && f.value.parts[Part.whole] == any);
      final code = simple
          ? 'projectKeys($value, const [${shape.fields.keys.map(LynJson.quote).join(', ')}])'
          : 'project($value, ${shape.code(bdd, any, guard)})';
      add(any, '__lynCapture[$key] = ComponentContext.$code;');
    });

    // (values that are asked as a condition, and that only this place has)
    String decided() => [
          for (final MapEntry(key: d, value: v) in _flow.valDecisions.entries)
            if (d.used && !v.everywhere && v.after == null) '${d.name} = ${_valueAt(v, r.info.env, orNull: true)} == true; ',
        ].join();
    return () => '${decided()}$shared${lines}return ComponentContext.island(__out, id: __lynId, component: ${LynJson.quote(comp.name)}, '
        'state: __lynState, props: __lynCapture, '
        'live: __lynLive, modules: __metaModules(${LynJson.quote(comp.name)}), dartHelpers: __metaDart(${LynJson.quote(comp.name)}));';
  }

  /// What has the value of [v] where the locals are [env].
  String _valueAt(Val v, Env env, {bool orNull = false}) {
    if (v.everywhere) return v.name;
    for (final MapEntry(key: name, value: b) in env.entries) {
      if (identical(b.val, v)) return name;
    }
    if (v.after == null && v.around == null) {
      if (orNull) return 'null';
      throw _flow.error('"${v.name}" is only known inside the loop, switch or try it stands in: keep it in a local outside', v.line);
    }
    _kept.add(v);
    return '__v${v.id}';
  }

  // --- what the server decides ---------------------------------------------------------------------------------------

  /// Writes, at each statement, the conditions asked there that the page needs.
  void _decide() {
    for (final MapEntry(key: s, value: inf) in _flow.info.entries) {
      if (inf.late_ && !identical(inf.anchor, s) || s is If && s.ofSwitch) continue;
      final code = _ask(s, inf);
      if (code.isNotEmpty) (_before[s] ??= StringBuffer()).write(code);
    }
  }

  String _ask(Stmt s, Info inf) {
    var rest = '';
    if (inf.choosesReturn && !inf.late_) {
      // What comes after it: the server may have returned by then
      rest = _askList(inf.list.sublist(inf.index + 1));
      if (s is If) {
        if (inf.thenLeaves) rest = _when(s.cond, inf.scope, false, rest);
        if (inf.elseLeaves) rest = _when(s.cond, inf.scope, true, rest);
      }
    }
    // (in this order: what [rest] needs decided is found out first)
    return _askStmt(s) + rest;
  }

  String _askList(List<Stmt> list) {
    final out = StringBuffer();
    for (var i = 0; i < list.length; i++) {
      final s = list[i];
      final inf = _flow.info[s];
      if (inf == null) break;
      if (!inf.leaves && s is If && (inf.thenLeaves || inf.elseLeaves)) {
        final rest = _when(s.cond, inf.scope, inf.elseLeaves, _askList(list.sublist(i + 1)));
        out.write(_askStmt(s) + rest);
        break;
      }
      out.write(_askStmt(s));
      if (inf.leaves) break;
    }
    return out.toString();
  }

  /// The conditions a statement asks, and those inside it that have no place of their own.
  String _askStmt(Stmt s) {
    final inf = _flow.info[s]!;
    final scope = inf.scope;
    final forced = inf.late_ && !(s is Return && identical(inf.anchor, s));
    String inside(List<Stmt> list) => _askList([
          for (final k in list)
            if (_flow.info[k] case final i? when i.late_ && !identical(i.anchor, k) || k is If && k.ofSwitch) k,
        ]);
    switch (s) {
      case If():
        final then = _when(s.cond, scope, true, inside(s.then));
        final orElse = _when(s.cond, scope, false, inside(s.orElse ?? const []));
        return _askExpr(s.cond, scope, forced) + then + orElse;
      case Block():
        return inside(s.body);
      case Switch():
        final ifs = _flow.ifsOf(s);
        return ifs == null ? '' : inside(ifs);
      case Loop() || Try() || Jump():
        return '';
      case FnDecl():
        return _askExpr(s.fn, Scope(inf.after, before: inf.before).inHandler(0), true);
      case VarDecl():
        // (a function is called by handlers, where a server function is asked anew)
        return s.vars.map((v) => v.$2 == null ? '' : _askExpr(v.$2!, Flow.bare(v.$2!) is Lambda ? scope.inHandler(0) : scope, forced)).join();
      case RecordDecl() || ExprStmt() || Return():
        if (_flow.combined[s] case final value?) return _askExpr(value, scope, forced);
        return s.exprs.map((e) => _askExpr(e, scope, forced)).join();
    }
  }

  /// [code], for when the server's part of [cond] can come out as [outcome].
  String _when(Expr cond, Scope scope, bool outcome, String code) {
    if (code.isEmpty) return '';
    final test = _can(cond, scope, outcome);
    return test == 'true' ? code : 'if ($test) { $code} ';
  }

  /// A Dart condition that is true whenever [e] can come out as [outcome]: written with the code of [e], as Dart
  /// learns from `user != null` what user is then.
  String _can(Expr e, Scope scope, bool outcome) {
    final b = Flow.bare(e);
    if (_flow.decidable(b, scope)) {
      if (Flow.pure(b)) return outcome ? '(${b.text})' : '!(${b.text})';
      final d = _flow.decision(b, scope)..used = true;
      return '(${d.name} != ${!outcome})';
    }
    if (b is Unary && b.op == '!') return _can(b.value, scope, !outcome);
    if (b is Bin && (b.op == '&&' || b.op == '||')) {
      final l = _can(b.left, scope, outcome), r = _can(b.right, scope, outcome);
      if ((b.op == '&&') == outcome) return l == 'true' ? r : r == 'true' ? l : '($l && $r)';
      return l == 'true' || r == 'true' ? 'true' : '($l || $r)';
    }
    return 'true';
  }

  /// The answers to the conditions in [e], asked in its order. [forced]: the component may not come to it.
  String _askExpr(Node e, Scope scope, bool forced) {
    if (e is Expr) {
      final b = Flow.bare(e);
      if (!identical(b, e)) return _askExpr(b, scope, forced);
      final d = _flow.decisionOf(b);
      if (d != null && _flow.valDecisions.containsKey(d)) return '';
      if (d != null && d.used) {
        final ask = '${b.made == null ? DartEmitter.at(b.line) : ''}${d.name} = ${b.text};';
        // (a part of it can be asked by itself too)
        final parts = _askParts(b, scope, forced);
        if (!forced || _harmless(b)) return '$ask $parts';
        d.forced = true;
        return 'try { $ask } catch (_) {} $parts';
      }
    }
    return _askParts(e, scope, forced);
  }

  String _askParts(Node e, Scope scope, bool forced) {
    String all(Iterable<Node> nodes, Scope s, bool f) => nodes.map((n) => _askExpr(n, s, f)).join();
    bool open(Expr c) => !_flow.decidable(c, scope);
    switch (e) {
      case Bin(op: '&&' || '||'):
        final right = _when(e.left, scope, e.op == '&&', _askExpr(e.right, scope, forced || open(e.left)));
        return _askExpr(e.left, scope, forced) + right;
      case Ternary():
        final f = forced || open(e.cond);
        final then = _when(e.cond, scope, true, _askExpr(e.then, scope, f));
        final orElse = _when(e.cond, scope, false, _askExpr(e.orElse, scope, f));
        return _askExpr(e.cond, scope, forced) + then + orElse;
      case SwitchExpr() when e.asTernary != null:
        return _askExpr(e.asTernary!, scope, forced);
      case Lambda():
        return _askInFunction(e.expr != null ? [e.expr!] : e.body!, scope.binding({for (final p in e.params) p.name: null}));
      case Jsx():
        final out = StringBuffer();
        void walk(JsxNode n) {
          if (n is JsxExpr) out.write(_askExpr(_flow.code(n), scope, forced));
          if (n is! JsxElement) return;
          for (final c in n.conditions(_flow.guarded)) {
            out.write(_askExpr(_flow.condition(c), scope, forced));
          }
          for (final a in n.attrs) {
            if (a.isExpr && a.name != 'permission') {
              final c = _flow.code(a);
              out.write(a.isEvent ? _askInFunction([c], scope.inHandler(0)) : _askExpr(c, scope, forced));
            }
          }
          n.children.forEach(walk);
        }
        walk(_flow.jsx[e.id]);
        return out.toString();
      case Call() when e.function == 'call' || e.function == 'live':
        return e.args.map((a) => _askExpr(a.value, Flow.bare(a.value) is Lambda ? scope.inHandler(0) : scope, true)).join();
      default:
        return all(e.kids, scope, forced);
    }
  }

  /// The conditions in the code of a function, which may never run.
  String _askInFunction(List<Node> code, Scope scope) {
    final out = StringBuffer();
    for (final n in code) {
      if (n is If) {
        final then = _when(n.cond, scope, true, _askInFunction(n.then, scope));
        final orElse = _when(n.cond, scope, false, _askInFunction(n.orElse ?? const [], scope));
        out.write(_askExpr(n.cond, scope, true) + then + orElse);
      } else if (n is Switch && _flow.casesOf(n) != null) {
        out.write(_askInFunction(_flow.casesOf(n)!, scope));
      } else if (n is Stmt) {
        for (final e in n.exprs) {
          out.write(_askExpr(e, scope, true));
        }
        if (n is VarDecl) scope = scope.binding({for (final v in n.vars) v.$1: null});
        if (n is FnDecl) scope = scope.binding({n.name: null});
        out.write(_askInFunction(n.stmts, n is Loop && n.name != null ? scope.binding({n.name!: null}) : scope));
      } else {
        out.write(_askExpr(n, scope, true));
      }
    }
    return out.toString();
  }

  /// Can't fail, whatever the locals hold.
  static bool _harmless(Expr e) =>
      e is Lit ||
      e is Ident ||
      (e is Bin && const {'==', '!=', '&&', '||'}.contains(e.op) || e is Unary && e.op == '!' || e is Wrapped && e.type == null) &&
          e.kids.every((k) => _harmless(k as Expr));

  // --- the server's side ---------------------------------------------------------------------------------------------

  void _editExpressions() {
    // What calls something is asked once
    for (final d in _flow.decisions) {
      if (!d.used || d.expr.made != null || Flow.pure(d.expr)) continue;
      d.expr.src
        ..insert(d.expr.start, '(${d.name} ?? (')
        ..insert(d.expr.end, '))');
    }
    for (final v in _kept) {
      final e = v.around;
      if (e == null) continue;
      e.src
        ..insert(e.start, '(__v${v.id} = (')
        ..insert(e.end, '))');
    }
    for (final v in _kept) {
      if (v.after != null) (_after[v.after!] ??= StringBuffer()).write(' __v${v.id} = ${v.name};');
    }
    _flow.valDecisions.forEach((d, v) {
      if (d.used && !v.everywhere && v.after != null) {
        (_after[v.after!] ??= StringBuffer()).write(' ${d.name} = (${v.name} as dynamic) == true;');
      }
    });
    for (final (s, name) in _flow.stateSets) {
      (_after[s] ??= StringBuffer()).write(' __lynState[${LynJson.quote(name)}] = $name;');
    }
    _flow.subjects.forEach((s, name) {
      _before[s] = StringBuffer('$name = ${s.subject.text}; ${_before[s] ?? ''}');
      s.subject.src.replace(s.subject.start, s.subject.end, name);
    });
    // The code of the markup, as it is now
    late final void Function(Node) walk;
    void inJsx(JsxNode n) {
      void code(Object owner) {
        final e = _flow.code(owner);
        walk(e);
        if (e.src.edited) _dart.edited[owner] = e.src.render();
      }

      if (n is JsxExpr) code(n);
      if (n is! JsxElement) return;
      for (final a in n.attrs) {
        if (a.isExpr && a.name != 'permission') code(a);
      }
      n.children.forEach(inJsx);
    }

    walk = (Node e) {
      if (e is Jsx) inJsx(_flow.jsx[e.id]);
      e.kids.forEach(walk);
    };
    _flow.body.forEach(walk);
  }

  void _edit(Stmt s, Map<Return, (_Unit, Returned)> returns, Map<Returned, String Function()> registrations) {
    final src = _flow.src;
    var before = _before[s]?.toString() ?? '';
    var after = _after[s]?.toString() ?? '';
    final hook = _flow.hookOf(s);
    final replaced = hook != null && _flow.info.containsKey(s)
        ? '$before${DartEmitter.at(s.line)}${_hookDart(s, hook)}$after'
        : s is Return && returns.containsKey(s)
            ? '{ $before${_returnDart(returns[s]!.$1, returns[s]!.$2, registrations[returns[s]!.$2]!())} }'
            : null;
    if (replaced != null) {
      src.replace(s.start, s.end, '$replaced${DartEmitter.at(src.lineOf(s.end))}');
      return;
    }
    if (s.braceless && (before.isNotEmpty || after.isNotEmpty)) {
      before = '{ $before';
      after = '$after }';
    }
    if (before.isNotEmpty) src.insert(s.start, '$before${DartEmitter.at(s.line)}');
    for (final k in s.stmts) {
      _edit(k, returns, registrations);
    }
    if (after.isNotEmpty) src.insert(s.end, after);
  }

  /// state(), context(), live() and call(), on the server.
  String _hookDart(Stmt s, Call h) {
    final out = StringBuffer();
    String code(Expr e) => '${DartEmitter.at(e.line)}${_dart.replaceStaticJsx(e.src.render(e.start, e.end))}';
    void remember(String name) => out.write(' __lynState[${LynJson.quote(name)}] = $name;');
    if (s is RecordDecl) {
      final initial = _options(h)['initial'];
      const none = ["'idle'", 'null', 'false', '([dynamic _a, dynamic _b]) => null', '0'];
      for (var i = 0; i < s.names.length && i < 6; i++) {
        final name = s.names[i];
        if (name.isEmpty || name == '_') continue;
        out.write('dynamic $name = ${i == 0 ? (initial == null ? 'null' : code(initial)) : none[i - 1]};');
        if (i != 4) remember(name);
        out.write(' ');
      }
      return out.toString();
    }
    final d = s as VarDecl;
    final name = d.vars.first.$1;
    final words = d.type.split(RegExp(r'\s+')).where((w) => !const {'final', 'var', 'late', 'const'}.contains(w)).join(' ');
    final type = words.isEmpty ? 'var' : words;
    final args = h.args.where((a) => a.name == null).map((a) => a.value).toList();
    switch (h.function) {
      case 'state':
        out.write('$type $name = ${args.isEmpty ? 'null' : code(args.first)};');
        remember(name);
      case 'context':
        out.write('$type $name = Context.use(${code(args.first)}, ${args.length > 1 ? code(args[1]) : 'null'}, ${LynJson.quote(comp.name)});');
        remember(name);
      case 'live':
        final init = Flow.bare(args.last);
        final rpc = init is Call && init.function != null
            ? ", 'rpc': ${LynJson.quote(init.function!)}, 'args': ${init.args.isEmpty ? 'const []' : '[${init.args.map((a) => code(a.value)).join(', ')}]'}"
            : '';
        if (args.length >= 2) {
          out.write('$type $name = ${code(args[1])};');
          remember(name);
          out.write(" __lynLive[${LynJson.quote(name)}] = <String, dynamic>{'channel': ${code(args.first)}, 'cursor': Live.latestCursor()$rpc};");
        } else {
          out.write('final __live_$name = Live.trackReads(() => ${code(args.first)}); $type $name = __live_$name.\$1;');
          remember(name);
          out.write(' if (__live_$name.\$2.isNotEmpty) __lynLive[${LynJson.quote(name)}] = '
              "<String, dynamic>{'channels': __live_$name.\$2, 'cursor': Live.latestCursor()$rpc};");
        }
      case 'call':
        out.write('final $name = LynCallHandle();');
        for (final (slot, value) in const [('data', 'null'), ('status', "'idle'"), ('error', 'null'), ('loading', 'false'), ('progress', '0')]) {
          out.write(" __lynState['${name}_$slot'] = $value;");
        }
    }
    return out.toString();
  }

  String _returnDart(_Unit u, Returned r, String registration) {
    final value = r.stmt.value;
    final code = value == null ? 'LynNode.empty' : '${DartEmitter.at(value.line)}${value.src.render(value.start, value.end)}';
    if (!u.alive) return 'return ${value == null ? code : _returned(value)};';
    final String out;
    final e = value == null ? null : Flow.bare(value);
    if (u.chosen) {
      final slot = _elementOf[r.stmt]!;
      out = _wrapper(u, ["LynNode('<!--pe:b:$slot-->')", _dart.replaceStaticJsx(code), "LynNode('<!--/pe:b:$slot-->')"]);
    } else if (e is Jsx) {
      out = _bound(_flow.jsx[e.id], u, root: true);
    } else {
      out = _wrapper(u, [_dart.replaceStaticJsx(code)]);
    }
    return 'final __out = $out; $registration';
  }

  String _wrapper(_Unit u, List<String> children) =>
      "Html.element('div', <String, dynamic>{'style': 'display:contents', ${_mark(u)}}, [${children.join(', ')}])";

  String _mark(_Unit u) => "'data-pe-id': __lynId, 'data-pe-comp': ${LynJson.quote(u.name)}";

  /// Markup as the server renders it, marked where the browser finds it again.
  String _bound(JsxNode node, _Unit u, {bool root = false}) {
    if (node is JsxText) return _dart.textNode(node);
    if (node is JsxExpr) {
      final ssr = _dart.staticNode(node);
      final slot = _slotOf[node];
      if (slot == null) return ssr;
      final (kind, n) = slot;
      return "Html.fragment([LynNode('<!--pe:$kind:$n-->'), $ssr, LynNode('<!--/pe:$kind:$n-->')])";
    }
    final el = node as JsxElement;
    if (root && (el.isFragment || el.isComponent)) {
      return _wrapper(u, el.isFragment ? [for (final c in el.children) _bound(c, u)] : [_bound(el, u)]);
    }
    final children = el.children.map((c) => _bound(c, u));
    if (el.isFragment) return 'Html.fragment([${children.join(', ')}])';
    if (el.isComponent) return _dart.componentCall(el, (c) => _bound(c, u));
    final attrs = [
      if (root) _mark(u),
      for (final a in el.attrs)
        if (a.name != 'permission' && !(a.isEvent && a.isExpr)) _dart.attrEntry(a),
      if (_elementOf[el] case final id?) "'data-pe-e': '$id'",
    ];
    return _dart.ifAllowed(
        el, 'Html.element(${LynJson.quote(el.tag)}, <String, dynamic>{${attrs.join(', ')}}, [${children.join(', ')}])');
  }

  // --- null --------------------------------------------------------------------------------------------------------

  static bool _mayBeNull(Expr e) {
    final b = Flow.choice(e);
    return b is Lit && b.value == null || b is Ternary && (_mayBeNull(b.then) || _mayBeNull(b.orElse));
  }

  /// What a component returns, where `null` is nothing at all.
  static String _returned(Expr e) {
    final code = '${DartEmitter.at(e.line)}${e.src.render(e.start, e.end)}';
    if (!_mayBeNull(e)) return code;
    return Flow.bare(e) is Lit ? 'LynNode.empty' : 'Html.fragment([$code])';
  }
}
