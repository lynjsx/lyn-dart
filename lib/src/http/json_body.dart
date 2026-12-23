/// The JSON object that a call of Studio or the Admin Console sends. A field of the wrong type is refused by its name, and
/// never turned into another one: "yes" switches nothing on, and "7x" isn't the id 7.
library;

import 'dart:convert';
import '../core/errors.dart';
import '../core/json_util.dart';
import 'request.dart';

class JsonBody {
  final Map<String, dynamic> _fields;

  const JsonBody(this._fields);

  /// An empty body has no fields. Invalid JSON, a list or a plain value is refused with 400.
  factory JsonBody.of(LynRequest request) {
    final text = request.body.trim();
    if (text.isEmpty) return const JsonBody({});
    try {
      final decoded = LynJson.decode(text);
      if (decoded is Map<String, dynamic>) return JsonBody(decoded);
    } on FormatException {
      // the same answer
    }
    throw const RpcError('Send a JSON object', 400);
  }

  bool has(String key) => _fields[key] != null;

  Object? operator [](String key) => _fields[key];

  /// Text (or a number, as text); '' when it is missing or null.
  String text(String key) => switch (_fields[key]) {
        null => '',
        final String s => s,
        final num n => '$n',
        _ => throw RpcError('"$key" must be text', 422),
      };

  /// An id as it was sent, a whole number or text. Null when it is missing, null or ''.
  Object? id([String key = 'id']) => switch (_fields[key]) {
        null => null,
        final int n => n,
        final String s => s.trim().isEmpty ? null : s,
        _ => throw RpcError('"$key" must be an id: a whole number or text', 422),
      };

  /// The id of a row whose ids count up from 1. Null when it is missing, null, '' or 0.
  int? rowId([String key = 'id']) {
    final value = id(key);
    if (value == null || value == 0) return null;
    final number = value is int ? value : _whole(value as String);
    return number != null && number > 0 ? number : throw RpcError('"$key" must be a whole number, 1 or more', 422);
  }

  int number(String key, int fallback, int min, int max) {
    final value = _fields[key] ?? fallback;
    final number = value is int ? value : (value is String ? _whole(value) : null);
    if (number == null) throw RpcError('"$key" must be a whole number', 422);
    return number.clamp(min, max);
  }

  /// On for true alone: a field that switches something on must not do so by its type (1, "yes").
  bool flag(String key) => switch (_fields[key]) {
        null || false => false,
        true => true,
        _ => throw RpcError('"$key" must be true or false', 422),
      };

  /// A list of texts or whole numbers, as text; empty when it is missing or null.
  List<String> texts(String key) {
    final list = _fields[key] ?? const <Object>[];
    if (list is! List) throw RpcError('"$key" must be a list', 422);
    return [
      for (final v in list)
        if (v is String || v is int) '$v' else throw RpcError('"$key" must hold only texts and whole numbers', 422),
    ];
  }

  /// A list of row ids (see [rowId]).
  List<int> rowIds(String key) =>
      [for (final v in texts(key)) JsonBody({key: v}).rowId(key) ?? (throw RpcError('"$key" must hold ids', 422))];

  static int? _whole(String text) => RegExp(r'^-?[0-9]{1,19}$').hasMatch(text.trim()) ? int.tryParse(text.trim()) : null;
}

/// A value of the database as a page can show it: bytes as a text that says so, and a whole number that JavaScript would
/// round (past 2^53) as text.
Object? jsonCell(Object? value) => switch (value) {
      null || bool() || String() => value,
      int() => value.abs() > 9007199254740991 ? '$value' : value,
      double() => value.isFinite ? value : '$value',
      List<int>() => 'binary, ${value.length} bytes: 0x'
          '${value.take(32).map((b) => b.toRadixString(16).padLeft(2, '0')).join()}${value.length > 32 ? '...' : ''}',
      DateTime() => value.toIso8601String(),
      _ => jsonDecode(LynJson.encode(value)),
    };

Map<String, dynamic> jsonRow(Map<String, dynamic> row) => {for (final e in row.entries) e.key: jsonCell(e.value)};

/// [value] for an answer of Studio or the Admin Console, all the way down: as [jsonCell] has whole numbers past 2^53, and
/// numbers that JSON has none for as text.
Object? jsonSafe(Object? value) => switch (value) {
      Map() => {for (final e in value.entries) '${e.key}': jsonSafe(e.value)},
      Iterable() => [for (final v in value) jsonSafe(v)],
      num() => jsonCell(value),
      _ => value,
    };
