/// The shapes of docs/studio-api.md in lyn-php (its ```shapes blocks, in fixtures/studio-api-shapes.txt), and what an
/// answer has that isn't in them.
library;

import 'dart:io';

/// `name: type`; `name?` may be missing; `A|B`; `[T]`; `{<name>: T}` has any names; `"text"` is that text.
sealed class _Shape {
  List<String> problems(Object? value, String at);
}

class _Word extends _Shape {
  final String name;
  _Word(this.name);

  @override
  List<String> problems(Object? value, String at) {
    final fits = switch (name) {
      'string' => value is String,
      'number' => value is num,
      'bool' => value is bool,
      'null' => value == null,
      'true' => value == true,
      'any' => true,
      _ when name.startsWith('"') => value == name.substring(1, name.length - 1),
      _ => throw StateError('Unknown type $name'),
    };
    return fits ? const [] : ['$at: $value is no $name'];
  }
}

class _Either extends _Shape {
  final List<_Shape> options;
  _Either(this.options);

  @override
  List<String> problems(Object? value, String at) {
    final all = [for (final o in options) o.problems(value, at)];
    if (all.any((p) => p.isEmpty)) return const [];
    // (the one that comes nearest says it best)
    return all.reduce((a, b) => a.length <= b.length ? a : b);
  }
}

class _ListOf extends _Shape {
  final _Shape item;
  _ListOf(this.item);

  @override
  List<String> problems(Object? value, String at) => value is! List
      ? ['$at: $value is no list']
      : [for (final (i, v) in value.indexed) ...item.problems(v, '$at[$i]')];
}

class _ObjectOf extends _Shape {
  final Map<String, (_Shape, bool)> fields; // (with whether the field may be missing)
  final _Shape? others;
  _ObjectOf(this.fields, this.others);

  @override
  List<String> problems(Object? value, String at) {
    if (value is! Map) return ['$at: $value is no object'];
    return [
      for (final MapEntry(key: name, value: (shape, optional)) in fields.entries)
        if (value.containsKey(name)) ...shape.problems(value[name], '$at.$name') else if (!optional) '$at.$name is missing',
      for (final MapEntry(key: name, value: v) in value.entries)
        if (!fields.containsKey(name))
          if (others == null) '$at.$name isn\'t in the contract' else ...others!.problems(v, '$at.$name'),
    ];
  }
}

class Shapes {
  final List<String> _tokens;
  int _i = 0;
  final Map<String, _Shape> _all = {};

  Shapes._(String text) : _tokens = RegExp(r'"[^"]*"|<\w+>|[\w/]+|[={}\[\]:?,|]').allMatches(text).map((m) => m[0]!).toList() {
    while (_i < _tokens.length) {
      final name = _tokens[_i++];
      _take('=');
      _all[name] = _type();
    }
  }

  static final Shapes contract = Shapes._(File('test/fixtures/studio-api-shapes.txt').readAsStringSync());

  Iterable<String> get names => _all.keys;

  /// What is wrong with the [answer] of an action, or nothing.
  List<String> problems(String action, Object? answer) => (_all[action] ?? (throw StateError('No shape for $action'))).problems(answer, action);

  bool _has(String token) => _i < _tokens.length && _tokens[_i] == token;
  void _take(String token) => _has(token) ? _i++ : throw StateError('Expected $token before ${_tokens.skip(_i).take(5).join(' ')}');

  _Shape _type() {
    final options = [_one()];
    while (_has('|')) {
      _i++;
      options.add(_one());
    }
    return options.length == 1 ? options.single : _Either(options);
  }

  _Shape _one() {
    if (_has('[')) {
      _i++;
      final item = _type();
      _take(']');
      return _ListOf(item);
    }
    if (!_has('{')) return _Word(_tokens[_i++]);
    _i++;
    final fields = <String, (_Shape, bool)>{};
    _Shape? others;
    while (!_has('}')) {
      final name = _tokens[_i++];
      final optional = _has('?');
      if (optional) _i++;
      _take(':');
      final type = _type();
      name.startsWith('<') ? others = type : fields[name] = (type, optional);
      if (_has(',')) _i++;
    }
    _i++;
    return _ObjectOf(fields, others);
  }
}
