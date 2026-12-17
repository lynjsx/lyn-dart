/// Boolean formulas as binary decision diagrams: equal formulas are the same number.
///
/// The compiler writes with them when a component comes somewhere: over what the server decides (decisions, conditions
/// that read no state) and what only the browser knows (conditions on state). [server] leaves the second out.
library;

/// More ways through a component than the compiler can tell apart.
class TooManyWays implements Exception {
  const TooManyWays();
}

class Bdd {
  static const no = 0;
  static const yes = 1;
  static const _limit = 200000;

  final List<int> _var = [1 << 30, 1 << 30];
  final List<int> _high = [no, yes];
  final List<int> _low = [no, yes];
  final Map<(int, int, int), int> _nodes = {};
  final Map<(int, int), int> _ands = {};
  final Map<int, int> _nots = {};
  final Map<int, int> _server = {};
  final Map<(int, int), int> _moved = {};

  /// Whether the server decides a variable.
  final List<bool> _decided = [];

  /// For a condition on state: the same one at another moment. (variable, moment) => variable
  final Map<(int, int), int> _later = {};

  int newVariable({required bool decided}) {
    _decided.add(decided);
    return _decided.length - 1;
  }

  int variable(int v) => _node(v, yes, no);

  int varOf(int f) => _var[f];
  int highOf(int f) => _high[f];
  int lowOf(int f) => _low[f];

  int _node(int v, int h, int l) {
    if (h == l) return h;
    return _nodes.putIfAbsent((v, h, l), () {
      if (_var.length >= _limit) throw const TooManyWays();
      _var.add(v);
      _high.add(h);
      _low.add(l);
      return _var.length - 1;
    });
  }

  int not(int f) {
    if (f <= yes) return f == yes ? no : yes;
    return _nots[f] ??= _node(_var[f], not(_high[f]), not(_low[f]));
  }

  int and(int f, int g) {
    if (f == no || g == no) return no;
    if (f == yes || f == g) return g;
    if (g == yes) return f;
    if (f > g) return and(g, f);
    final known = _ands[(f, g)];
    if (known != null) return known;
    final v = _var[f] < _var[g] ? _var[f] : _var[g];
    final h = and(_var[f] == v ? _high[f] : f, _var[g] == v ? _high[g] : g);
    final l = and(_var[f] == v ? _low[f] : f, _var[g] == v ? _low[g] : g);
    return _ands[(f, g)] = _node(v, h, l);
  }

  int or(int f, int g) => not(and(not(f), not(g)));
  int choose(int c, int a, int b) => or(and(c, a), and(not(c), b));

  /// What the server must have decided for f to be true in some state.
  int server(int f) {
    if (f <= yes) return f;
    final known = _server[f];
    if (known != null) return known;
    final h = server(_high[f]);
    final l = server(_low[f]);
    return _server[f] = _decided[_var[f]] ? choose(variable(_var[f]), h, l) : or(h, l);
  }

  /// f with the state of another [moment]: what state said before says nothing about it then.
  int at(int moment, int f) {
    if (f <= yes || moment == 0) return f;
    final known = _moved[(moment, f)];
    if (known != null) return known;
    final v = _var[f];
    final w = _decided[v] ? v : _later[(v, moment)] ??= newVariable(decided: false);
    return _moved[(moment, f)] = choose(variable(w), at(moment, _high[f]), at(moment, _low[f]));
  }

  /// A formula that is f wherever [known] holds, with less in it.
  int given(int f, int known) {
    if (f <= yes || known <= yes) return f;
    final v = _var[f] < _var[known] ? _var[f] : _var[known];
    final fh = _var[f] == v ? _high[f] : f;
    final fl = _var[f] == v ? _low[f] : f;
    final kh = _var[known] == v ? _high[known] : known;
    final kl = _var[known] == v ? _low[known] : known;
    if (kh == no) return given(fl, kl);
    if (kl == no) return given(fh, kh);
    if (_var[f] != v) return given(f, or(kh, kl));
    return _node(v, given(fh, kh), given(fl, kl));
  }

  /// The variables in f.
  Set<int> variables(int f) {
    final out = <int>{};
    final seen = <int>{};
    void walk(int g) {
      if (g <= yes || !seen.add(g)) return;
      out.add(_var[g]);
      walk(_high[g]);
      walk(_low[g]);
    }

    walk(f);
    return out;
  }
}
