/// `state()` variables that the component's body assigns: computed values, which [Flow] follows like any other local.
part of 'flow.dart';

/// What code of one kind (the body, what the browser runs, a local function) does with the component's locals.
class _Touched {
  /// Where a name gets another value: the line of the statement (in the body) or of the change.
  final Map<String, int> assigned = {};

  /// Names whose value is changed, also in place.
  final Set<String> changed = {};
  final Set<String> mentioned = {};
}

extension _ComputedState on Flow {
  /// The body with every state() variable that it assigns declared as a plain local, on the same lines; null when there
  /// is none. Changing such a variable in browser code too is an error.
  String? _computedAsLocals(Iterable<String> known) {
    if (known.contains('state')) return null;
    final candidates = <String, VarDecl>{
      for (final s in body)
        if (s is VarDecl && hookOf(s)?.function == 'state') s.vars.first.$1: s,
    };
    if (candidates.isEmpty) return null;

    final inBody = _Touched(), inBrowser = _Touched(), inMarkup = _Touched();
    final functions = <String, _Touched>{};

    late final void Function(Node, Set<String>, _Touched, {int? line}) visit;

    // The statements of one block: what it declares hides the component's locals from there on
    void block(List<Stmt> list, Set<String> bound, _Touched to) {
      bound = {...bound};
      for (final s in list) {
        visit(s, bound, to);
        if (identical(list, body)) continue;
        if (s is VarDecl) bound.addAll(s.vars.map((v) => v.$1));
        if (s is RecordDecl) bound.addAll(s.names);
        if (s is FnDecl) bound.add(s.name);
      }
    }

    void markup(JsxNode n, Set<String> bound, _Touched to) {
      if (n is JsxExpr) visit(code(n), bound, to);
      if (n is! JsxElement) return;
      for (final a in n.attrs) {
        if (a.isExpr) visit(code(a), bound, a.isEvent ? inBrowser : to);
      }
      for (final c in n.children) {
        markup(c, bound, to);
      }
    }

    visit = (Node e, Set<String> bound, _Touched to, {int? line}) {
      void found(Expr target, bool whole) {
        final root = Flow.rootOf(target);
        if (root == null || bound.contains(root.name)) return;
        to.changed.add(root.name);
        if (whole && Flow.bare(target) is Ident) to.assigned.putIfAbsent(root.name, () => line ?? e.line);
      }

      bool mutates(Node n) => n is Call && n.callee is Prop && Flow.mutators.contains((n.callee as Prop).name);

      switch (e) {
        case FnDecl():
          visit(e.fn, bound, identical(to, inBody) ? functions[e.name] ??= _Touched() : to);
          return;
        case VarDecl():
          for (final (name, init) in e.vars) {
            if (init == null) continue;
            final function = Flow.bare(init) is Lambda && identical(to, inBody);
            visit(init, bound, function ? functions[name] ??= _Touched() : to, line: e.line);
          }
          return;
        case If():
          visit(e.cond, bound, to, line: e.line);
          block(e.then, bound, to);
          block(e.orElse ?? const [], bound, to);
          return;
        case Block():
          block(e.body, bound, to);
          return;
        case Switch():
          for (final x in e.exprs) {
            visit(x, bound, to, line: e.line);
          }
          for (final c in e.cases) {
            block(c.body, bound, to);
          }
          return;
        case Loop():
          if (e.iterable != null) visit(e.iterable!, bound, to, line: e.line);
          final name = e.name;
          if (name != null && !e.declares && !bound.contains(name)) {
            to.changed.add(name);
            to.assigned.putIfAbsent(name, () => e.line);
          }
          final init = e.init;
          final inner = {...bound, if (name != null && e.declares) name, if (init != null) ...Flow._declared([init])};
          if (init != null) visit(init, inner, to);
          for (final x in [if (e.cond != null) e.cond!, ...e.steps]) {
            visit(x, inner, to, line: e.line);
          }
          block(e.body, inner, to);
          return;
        case Try():
          block(e.body, bound, to);
          for (final (names, list) in e.catches) {
            block(list, {...bound, ...names}, to);
          }
          block(e.finallyBody ?? const [], bound, to);
          return;
        case Stmt():
          for (final x in e.exprs) {
            visit(x, bound, to, line: e.line);
          }
          return;
        case Lambda():
          final inner = {...bound, ...e.params.map((p) => p.name)};
          if (e.body != null) {
            block(e.body!, inner, to);
          } else {
            for (final k in e.kids) {
              visit(k, inner, to, line: line);
            }
          }
          return;
        case ForItem():
          visit(e.iterable, bound, to, line: line);
          visit(e.item, {...bound, e.name}, to, line: line);
          return;
        case Jsx():
          markup(jsx[e.id], bound, identical(to, inBody) ? inMarkup : to);
          return;
        case Call() when e.function == 'call' && identical(to, inBody):
          // What call() is given runs in the browser
          for (final k in e.kids) {
            visit(k, bound, inBrowser);
          }
          return;
        case Ident():
          if (!bound.contains(e.name)) to.mentioned.add(e.name);
        case Assign():
          found(e.target, true);
        case Step():
          found(e.target, true);
        case Cascade():
          if (e.sections.any((s) => s is Assign || mutates(s))) found(e.target, false);
        default:
          if (mutates(e)) found(((e as Call).callee as Prop).target, false);
      }
      for (final k in e.kids) {
        visit(k, bound, to, line: line);
      }
    };

    block(body, const {}, inBody);

    final computed = candidates.keys.where(inBody.assigned.containsKey).toList();
    if (computed.isEmpty) return null;

    // The local functions that browser code calls are browser code
    final changed = {...inBrowser.changed};
    final seen = <String>{};
    final next = [...inBrowser.mentioned];
    while (next.isNotEmpty) {
      final name = next.removeLast();
      final f = functions[name];
      if (f == null || !seen.add(name)) continue;
      changed.addAll(f.changed);
      next.addAll(f.mentioned);
    }
    for (final name in computed) {
      if (!changed.contains(name)) continue;
      throw error(
          'state variable "$name" is computed in the component body and also changed in an event handler. Change it in one '
          'place: compute it in the body, or let handlers change it and compute a second variable from it',
          inBody.assigned[name]!);
    }

    final edits = Src(src.text, src.line);
    for (final name in computed) {
      final s = candidates[name]!;
      edits.replace(s.start, s.end, _localDart(s, name, hookOf(s)!));
    }
    return edits.render();
  }

  /// `double x = 1;` for `var x = state<double>(1);`, with as many lines.
  String _localDart(VarDecl s, String name, Call h) {
    final words = s.type.split(RegExp(r'\s+')).where((w) => !const {'', 'final', 'var', 'late', 'const'}.contains(w)).join(' ');
    final value = h.args.where((a) => a.name == null).firstOrNull?.value;
    var type = words;
    if (type.isEmpty) {
      type = RegExp(r'^\w+\s*<(.*)>$', dotAll: true).firstMatch(src.text.substring(h.start, _argumentsAt(h)).trim())?[1]?.trim() ?? '';
      type = type.replaceAll(RegExp(r'\s+'), ' ');
      if (value == null && type.isNotEmpty && type != 'dynamic' && !type.endsWith('?')) type = '$type?';
    }
    if (type.isEmpty) type = value == null || value is Lit && value.value == null ? 'dynamic' : 'var';
    String lines(int from, int to) => '\n' * '\n'.allMatches(src.text.substring(from, to)).length;
    if (value == null) return '$type $name = null;${lines(s.start, s.end)}';
    return '$type $name = ${lines(s.start, value.start)}${value.text}${lines(value.end, s.end)};';
  }

  /// Where the `(` of [h] stands: after its name and type arguments.
  int _argumentsAt(Call h) {
    var depth = 0;
    for (var i = h.start; i < h.end; i++) {
      final c = src.text[i];
      if (c == '<') depth++;
      if (c == '>') depth--;
      if (c == '(' && depth == 0) return i;
    }
    return h.end;
  }
}
