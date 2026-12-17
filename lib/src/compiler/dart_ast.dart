/// The Dart of a component's body, its handlers and the `{...}` of its markup, as a syntax tree. What the compiler
/// doesn't need to understand (types, patterns that take a value apart) is kept as text.
library;

/// A piece of source: the component's body, or the code of one `{...}`.
class Src {
  final String text;

  /// The line of the .lynd file [text] starts at.
  final int line;

  /// What the generated Dart has instead of, before and after parts of [text].
  final List<(int, int, String)> _edits = [];

  Src(this.text, this.line);

  int lineOf(int offset) {
    var l = line;
    for (var i = 0; i < offset && i < text.length; i++) {
      if (text.codeUnitAt(i) == 10) l++;
    }
    return l;
  }

  void replace(int from, int to, String code) => _edits.add((from, to, code));
  void insert(int at, String code) => _edits.add((at, at, code));
  bool get edited => _edits.isNotEmpty;

  /// [text] from [from] to [to] with its edits. Those at one place stand in the order they were made.
  String render([int from = 0, int? to]) {
    final end = to ?? text.length;
    final order = List.generate(_edits.length, (i) => i)
      ..sort((a, b) {
        final c = _edits[a].$1.compareTo(_edits[b].$1);
        return c != 0 ? c : a.compareTo(b);
      });
    final out = StringBuffer();
    var at = from;
    for (final i in order) {
      final (a, b, code) = _edits[i];
      if (a < from || b > end || a < at) continue;
      out
        ..write(text.substring(at, a))
        ..write(code);
      at = b;
    }
    out.write(text.substring(at, end));
    return out.toString();
  }
}

sealed class Node {
  final Src src;
  final int start;
  int end;
  Node(this.src, this.start, this.end);

  /// The code of a node the compiler made, which stands nowhere in the source (the test of a `case`).
  String? made;

  String get text => made ?? src.text.substring(start, end);
  int get line => src.lineOf(start);

  /// The code directly inside, in the order it is written.
  List<Node> get kids;
}

// --- expressions -----------------------------------------------------------------------------------------------------

sealed class Expr extends Node {
  Expr(super.src, super.start, super.end);
}

/// null, true, false, a number or a string without `$`: [value] is it.
class Lit extends Expr {
  final Object? value;
  Lit(super.src, super.start, super.end, this.value);
  @override
  List<Node> get kids => const [];
}

/// A string with interpolations: its [parts] are a String or an Expr each.
class Str extends Expr {
  final List<Object> parts;
  Str(super.src, super.start, super.end, this.parts);
  @override
  List<Node> get kids => parts.whereType<Expr>().toList();
}

class Ident extends Expr {
  final String name;
  Ident(super.src, super.start, super.end, this.name);
  @override
  List<Node> get kids => const [];
}

class Prop extends Expr {
  final Expr target;
  final String name;
  final bool nullAware;
  Prop(super.src, super.start, super.end, this.target, this.name, this.nullAware);
  @override
  List<Node> get kids => [target];
}

class Index extends Expr {
  final Expr target;
  final Expr key;
  final bool nullAware;
  Index(super.src, super.start, super.end, this.target, this.key, this.nullAware);
  @override
  List<Node> get kids => [target, key];
}

class Arg {
  final String? name;
  final Expr value;
  const Arg(this.name, this.value);
}

class Call extends Expr {
  final Expr callee;
  final List<Arg> args;
  Call(super.src, super.start, super.end, this.callee, this.args);
  @override
  List<Node> get kids => [callee, ...args.map((a) => a.value)];

  /// `foo` for foo(...)
  String? get function => callee is Ident ? (callee as Ident).name : null;

  /// `Page.title` for Page.title(...)
  String? get dotted {
    final c = callee;
    return c is Prop && c.target is Ident ? '${(c.target as Ident).name}.${c.name}' : null;
  }
}

class Unary extends Expr {
  final String op;
  final Expr value;
  Unary(super.src, super.start, super.end, this.op, this.value);
  @override
  List<Node> get kids => [value];
}

/// x++, x--, ++x and --x
class Step extends Expr {
  final Expr target;
  final String op;
  final bool prefix;
  Step(super.src, super.start, super.end, this.target, this.op, this.prefix);
  @override
  List<Node> get kids => [target];
}

class Bin extends Expr {
  final String op;
  final Expr left;
  final Expr right;
  Bin(super.src, super.start, super.end, this.op, this.left, this.right);
  @override
  List<Node> get kids => [left, right];
}

/// cond ? then : orElse
class Ternary extends Expr {
  final Expr cond;
  final Expr then;
  final Expr orElse;
  Ternary(super.src, super.start, super.end, this.cond, this.then, this.orElse);
  @override
  List<Node> get kids => [cond, then, orElse];
}

class Assign extends Expr {
  final Expr target;
  final String op;
  final Expr value;
  Assign(super.src, super.start, super.end, this.target, this.op, this.value);
  @override
  List<Node> get kids => [target, value];
}

class IsTest extends Expr {
  final Expr value;
  final String type;
  final bool negated;
  IsTest(super.src, super.start, super.end, this.value, this.type, this.negated);
  @override
  List<Node> get kids => [value];
}

/// `x as T`, `x!` and `(x)`: the browser needs only x.
class Wrapped extends Expr {
  final Expr value;

  /// The T of `x as T`
  final String? type;
  Wrapped(super.src, super.start, super.end, this.value, [this.type]);
  @override
  List<Node> get kids => [value];
}

class Await extends Expr {
  final Expr value;
  Await(super.src, super.start, super.end, this.value);
  @override
  List<Node> get kids => [value];
}

class Throw extends Expr {
  final Expr value;
  Throw(super.src, super.start, super.end, this.value);
  @override
  List<Node> get kids => [value];
}

class LambdaParam {
  final String name;
  final Expr? defaultValue;
  final bool named;

  /// '' when it isn't said
  final String type;
  const LambdaParam(this.name, this.defaultValue, this.named, [this.type = '']);
}

class Lambda extends Expr {
  final List<LambdaParam> params;
  final Expr? expr;
  final List<Stmt>? body;
  Lambda(super.src, super.start, super.end, this.params, this.expr, this.body);
  @override
  List<Node> get kids => [
        for (final p in params)
          if (p.defaultValue != null) p.defaultValue!,
        if (expr != null) expr!,
        ...?body,
      ];
}

class ListLit extends Expr {
  final List<Expr> items;
  final bool isSet;
  ListLit(super.src, super.start, super.end, this.items, {this.isSet = false});
  @override
  List<Node> get kids => items;
}

class MapLit extends Expr {
  final List<Expr> items; // MapEntry, Spread, IfItem or ForItem
  MapLit(super.src, super.start, super.end, this.items);
  @override
  List<Node> get kids => items;
}

/// key: value in a map
class KeyValue extends Expr {
  final Expr key;
  final Expr value;
  KeyValue(super.src, super.start, super.end, this.key, this.value);
  @override
  List<Node> get kids => [key, value];
}

class Spread extends Expr {
  final Expr value;
  Spread(super.src, super.start, super.end, this.value);
  @override
  List<Node> get kids => [value];
}

/// `if (c) a else b` in a list or map
class IfItem extends Expr {
  final Expr cond;
  final Expr then;
  final Expr? orElse;
  IfItem(super.src, super.start, super.end, this.cond, this.then, this.orElse);
  @override
  List<Node> get kids => [cond, then, if (orElse != null) orElse!];
}

/// `for (final x in xs) item` in a list or map
class ForItem extends Expr {
  final String name;
  final Expr iterable;
  final Expr item;
  ForItem(super.src, super.start, super.end, this.name, this.iterable, this.item);
  @override
  List<Node> get kids => [iterable, item];
}

/// (a, b)
class RecordLit extends Expr {
  final List<Expr> items;
  RecordLit(super.src, super.start, super.end, this.items);
  @override
  List<Node> get kids => items;
}

/// target..add(x)..y = z: the sections are written on a [Cascaded] target.
class Cascade extends Expr {
  final Expr target;
  final List<Expr> sections;
  Cascade(super.src, super.start, super.end, this.target, this.sections);
  @override
  List<Node> get kids => [target, ...sections];
}

/// What a section of a cascade is called on.
class Cascaded extends Expr {
  Cascaded(super.src, super.start, super.end);
  @override
  List<Node> get kids => const [];
}

class SwitchExpr extends Expr {
  final Expr subject;
  final List<Case> cases;

  /// The same as ?: (null: a pattern takes the value apart)
  late final Expr? asTernary = _chain(this);
  SwitchExpr(super.src, super.start, super.end, this.subject, this.cases);
  @override
  List<Node> get kids => [subject, for (final c in cases) ...c.kids];

  static Expr? _chain(SwitchExpr s) {
    Expr? out;
    for (final c in s.cases.reversed) {
      final test = c.test(s.subject);
      if (test == null) return null;
      final value = c.value!;
      if (test is Lit && test.value == true || out == null) {
        // (Dart wants every value covered: the last case is taken when no other is)
        out = value;
      } else {
        out = Ternary(value.src, value.start, value.end, test, value, out)
          ..made = '((${test.text}) ? ${value.text} : ${out.text})';
      }
    }
    return out;
  }
}

/// Markup: the number of its node.
class Jsx extends Expr {
  final int id;
  Jsx(super.src, super.start, super.end, this.id);
  @override
  List<Node> get kids => const [];
}

// --- patterns --------------------------------------------------------------------------------------------------------

class Case {
  final List<Pattern_> patterns; // of `case a: case b:`; empty: default
  final Expr? guard;
  final Expr? value; // of a switch expression
  final List<Stmt> body; // of a switch statement
  Case(this.patterns, this.guard, this.value, this.body);

  List<Node> get kids => [
        for (final p in patterns) ...p.exprs,
        if (guard != null) guard!,
        if (value != null) value!,
        ...body,
      ];

  /// The condition under which this case is taken when those before it aren't; null when a pattern binds names.
  Expr? test(Expr subject) {
    Expr? out;
    for (final p in patterns) {
      final t = p.test(subject);
      if (t == null) return null;
      out = out == null ? t : _join('||', out, t);
    }
    out ??= Lit(subject.src, subject.start, subject.end, true);
    if (patterns.length > 1 || patterns.isNotEmpty) {
      if (patterns.any((p) => p.any)) out = Lit(subject.src, subject.start, subject.end, true);
    }
    final g = guard;
    if (g == null) return out;
    return out is Lit ? g : _join('&&', out, g);
  }

  static Expr _join(String op, Expr l, Expr r) =>
      Bin(r.src, r.start, r.end, op, l, r)..made = '(${l.text}) $op (${r.text})';
}

/// A constant, `> 3`, `a || b`, `a && b`, or `_`; anything else has no [test].
class Pattern_ {
  final bool any;
  final String? op; // '==', '<', ..., '||', '&&'
  final Expr? value;
  final Pattern_? left;
  final Pattern_? right;
  final bool bindsNames;
  const Pattern_.any()
      : any = true,
        op = null,
        value = null,
        left = null,
        right = null,
        bindsNames = false;
  const Pattern_.compare(String this.op, Expr this.value)
      : any = false,
        left = null,
        right = null,
        bindsNames = false;
  const Pattern_.join(String this.op, Pattern_ this.left, Pattern_ this.right)
      : any = false,
        value = null,
        bindsNames = false;
  const Pattern_.binding()
      : any = false,
        op = null,
        value = null,
        left = null,
        right = null,
        bindsNames = true;

  List<Expr> get exprs => [...?left?.exprs, if (value != null) value!, ...?right?.exprs];

  Expr? test(Expr subject) {
    if (any) return Lit(subject.src, subject.start, subject.end, true);
    if (bindsNames) return null;
    if (value != null) {
      return Bin(value!.src, value!.start, value!.end, op!, subject, value!)
        ..made = '(${subject.text}) $op ${value!.text}';
    }
    final l = left!.test(subject);
    final r = right!.test(subject);
    if (l == null || r == null) return null;
    if (left!.any || right!.any) {
      if (op == '||') return Lit(subject.src, subject.start, subject.end, true);
      return left!.any ? r : l;
    }
    return Case._join(op!, l, r);
  }
}

// --- statements ------------------------------------------------------------------------------------------------------

sealed class Stmt extends Node {
  Stmt(super.src, super.start, super.end);

  /// The whole body of an if, else or loop, without braces.
  bool braceless = false;

  List<Expr> get exprs;
  List<Stmt> get stmts;
  @override
  List<Node> get kids => [...exprs, ...stmts];
}

/// `final a = 1;`, `int a = 1, b;`
class VarDecl extends Stmt {
  final String type; // 'final', 'var', 'String', 'late final int', ...
  final List<(String, Expr?)> vars;
  VarDecl(super.src, super.start, super.end, this.type, this.vars);
  @override
  List<Expr> get exprs => [
        for (final v in vars)
          if (v.$2 != null) v.$2!
      ];
  @override
  List<Stmt> get stmts => const [];
}

/// `final (a, b, _) = x;`
class RecordDecl extends Stmt {
  final List<String> names; // '' or '_': not kept
  final Expr init;
  RecordDecl(super.src, super.start, super.end, this.names, this.init);
  @override
  List<Expr> get exprs => [init];
  @override
  List<Stmt> get stmts => const [];
}

class FnDecl extends Stmt {
  final String name;
  final Lambda fn;
  FnDecl(super.src, super.start, super.end, this.name, this.fn);
  @override
  List<Expr> get exprs => [fn];
  @override
  List<Stmt> get stmts => const [];
}

class ExprStmt extends Stmt {
  final Expr expr;
  ExprStmt(super.src, super.start, super.end, this.expr);
  @override
  List<Expr> get exprs => [expr];
  @override
  List<Stmt> get stmts => const [];
}

class Return extends Stmt {
  final Expr? value;
  Return(super.src, super.start, super.end, this.value);
  @override
  List<Expr> get exprs => [if (value != null) value!];
  @override
  List<Stmt> get stmts => const [];
}

class If extends Stmt {
  final Expr cond;
  final List<Stmt> then;
  final List<Stmt>? orElse;

  /// Made from a switch: the cases are not statements of their own in the source.
  final bool ofSwitch;
  If(super.src, super.start, super.end, this.cond, this.then, this.orElse, {this.ofSwitch = false});
  @override
  List<Expr> get exprs => [cond];
  @override
  List<Stmt> get stmts => [...then, ...?orElse];
}

class Block extends Stmt {
  final List<Stmt> body;
  Block(super.src, super.start, super.end, this.body);
  @override
  List<Expr> get exprs => const [];
  @override
  List<Stmt> get stmts => body;
}

class Switch extends Stmt {
  final Expr subject;
  final List<Case> cases;
  Switch(super.src, super.start, super.end, this.subject, this.cases);
  @override
  List<Expr> get exprs => [
        subject,
        for (final c in cases) ...[for (final p in c.patterns) ...p.exprs, if (c.guard != null) c.guard!]
      ];
  @override
  List<Stmt> get stmts => [for (final c in cases) ...c.body];

  /// The same as an if/else chain; null when a pattern takes the value apart or a `break` or `continue` stands inside
  /// another statement.
  List<Stmt>? asIfs(Expr subject) {
    bool leaves(Stmt s) => s is Jump || s is! Loop && s is! Switch && s.stmts.any(leaves);
    List<Stmt>? chain;
    for (final c in cases.reversed) {
      final test = c.test(subject);
      if (test == null) return null;
      final body = List<Stmt>.of(c.body);
      if (body.isNotEmpty && body.last is Jump && (body.last as Jump).plainBreak) body.removeLast();
      if (body.any(leaves)) return null;
      if (test is Lit && test.value == true) {
        chain = body;
      } else {
        // (without braces there is nothing of a case's own to keep together: its body is)
        chain = [If(src, start, end, test, body, chain, ofSwitch: true)];
      }
    }
    return chain ?? const [];
  }
}

/// for, while and do
class Loop extends Stmt {
  final String kind;

  /// `for (final [name] in [iterable])`
  final String? name;
  final bool declares;
  final Expr? iterable;

  /// `for (init; cond; steps)`
  final Stmt? init;
  final Expr? cond;
  final List<Expr> steps;
  final List<Stmt> body;
  Loop(super.src, super.start, super.end, this.kind, this.body,
      {this.name, this.declares = true, this.iterable, this.init, this.cond, this.steps = const []});
  @override
  List<Expr> get exprs => [if (iterable != null) iterable!, if (cond != null) cond!, ...steps];
  @override
  List<Stmt> get stmts => [if (init != null) init!, ...body];
}

class Try extends Stmt {
  final List<Stmt> body;
  final List<(List<String>, List<Stmt>)> catches;
  final List<Stmt>? finallyBody;
  Try(super.src, super.start, super.end, this.body, this.catches, this.finallyBody);
  @override
  List<Expr> get exprs => const [];
  @override
  List<Stmt> get stmts => [...body, for (final c in catches) ...c.$2, ...?finallyBody];
}

/// break and continue
class Jump extends Stmt {
  final String word;
  final bool plainBreak;
  Jump(super.src, super.start, super.end, this.word, this.plainBreak);
  @override
  List<Expr> get exprs => const [];
  @override
  List<Stmt> get stmts => const [];
}
