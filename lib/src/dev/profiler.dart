/// What the last requests did, for Lyn Studio: the handler, parameters, headers, user, queries and answer of each. In the
/// memory of the dev server only, and without secrets: see [Redactor].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../db/db.dart';
import '../http/request.dart';
import '../http/response.dart';
import 'mask.dart';
import 'redactor.dart';

/// What the parts of the app that handle a request say about it.
class _Notes {
  final List<QueryEvent> queries = [];
  int queryCount = 0;
  double sqlMs = 0;
  Map<String, dynamic>? user;
  bool impersonating = false;
  Map<String, dynamic>? route;
  Map<String, String> params = const {};
  Map<String, dynamic> context = const {};
  String? error;
}

class Profiler {
  static const int maxEntries = 80;
  static const int maxQueries = 50;

  /// The longest body that is read as what it is. Of a longer one only the start is kept.
  static const int _maxBody = 64 * 1024;
  static const int _cutBody = 4096;
  static const int _cutPreview = 512;

  static final Object _zoneKey = Object(); // (requests run side by side)
  static bool _hooked = false;

  final List<Map<String, dynamic>> _entries = [];
  int _seq = 0;

  /// The names of a server function's parameters: its arguments are sent by position. Null when there is no such function.
  List<String>? Function(String function)? parameterNames;

  /// See [Redactor.routeParams].
  Map<String, String>? Function(String path)? routeParams;

  static _Notes? get _notes => Zone.current[_zoneKey] as _Notes?;

  static double _round(double ms) => double.parse(ms.toStringAsFixed(2));

  /// The page, endpoint or function that answers the current request.
  static void noteRoute(String kind, String? pattern, String handler, [Map<String, String> params = const {}]) => _notes
    ?..route = {'kind': kind, if (pattern != null) 'pattern': pattern, 'handler': handler}
    ..params = params;

  static void noteUser(dynamic user, {bool impersonating = false}) {
    final notes = _notes;
    if (notes == null || user is! Map) return;
    notes
      ..user = {for (final k in const ['id', 'name', 'email', 'role']) if (user[k] != null) k: user[k]}
      ..impersonating = impersonating;
  }

  static void noteContext(Map<String, dynamic> Function() values) => _notes?.context = values();

  /// An exception that the visitor isn't told about.
  static void noteError(Object error) => _notes?.error = '$error';

  static void _attachDbHook() {
    if (_hooked) return;
    _hooked = true;
    Db.onQueryEvent((event) {
      final notes = _notes;
      if (notes == null) return;
      notes
        ..queryCount += 1
        ..sqlMs += event.durationMs;
      if (notes.queries.length < maxQueries) notes.queries.add(event);
    });
  }

  /// Answers [request] with [handle], and keeps what happened.
  Future<LynResponse> record(LynRequest request, Future<LynResponse> Function() handle) async {
    _attachDbHook();
    final notes = _Notes();
    final started = DateTime.now();
    final watch = Stopwatch()..start();
    final res = await runZoned(handle, zoneValues: {_zoneKey: notes});
    watch.stop();
    try {
      _entries.insert(0, _entry(request, res, notes, started, watch.elapsedMicroseconds / 1000));
      if (_entries.length > maxEntries) _entries.removeLast();
    } catch (e) {
      stderr.writeln('The profiler could not keep a request: $e'); // (it is answered all the same)
    }
    return res;
  }

  Map<String, dynamic> _entry(LynRequest request, LynResponse res, _Notes notes, DateTime started, double ms) {
    final hide = Redactor(routeParams: routeParams);
    // All secrets first: an earlier part of the entry may repeat a later one's
    hide
      ..collect(request.query)
      ..collect(notes.params);
    final parsed = _parsed(request);
    hide.collect(parsed);
    final isRpc = parsed is Map && (parsed['fn'] is String || parsed['batch'] is List);
    if (isRpc) _collectArguments(parsed, hide);
    final body = parsed == null ? _text(request, hide) : (isRpc ? hide.value(_hideArguments(parsed)) : hide.value(parsed));
    final params = {for (final e in notes.params.entries) e.key: Redactor.isSecret(e.key) ? Redactor.mask : hide.value(e.value)};
    return {
      'id': 'req_${++_seq}',
      'time': started.toLocal().toIso8601String().substring(11, 19),
      'timestamp': started.millisecondsSinceEpoch / 1000,
      'method': request.method,
      'uri': hide.url(request.rawUri),
      'path': hide.url(request.path),
      'ip': request.clientIp,
      'status': res.status,
      'durationMs': _round(ms),
      'memoryMb': _round(ProcessInfo.currentRss / 1048576),
      'route': notes.route == null ? null : {...notes.route!, 'params': params},
      'params': {'query': hide.value(request.query), 'route': params, 'body': body, 'rpc': isRpc ? body : null},
      'headers': hide.headers(request.headers),
      'context': {
        'user': hide.value(notes.user),
        'isImpersonating': notes.impersonating,
        'values': hide.value(notes.context),
      },
      'response': {
        'status': res.status,
        'size': res.bodyBytes.length,
        'headers': hide.headers({...res.headers, if (res.setCookies.isNotEmpty) 'Set-Cookie': ''}),
        'preview': _preview(res, hide),
      },
      'queryCount': notes.queryCount,
      'totalSqlMs': _round(notes.sqlMs),
      'queries': [
        for (final q in notes.queries)
          if (hide.query(q.sql, q.bindings) case (:final sql, :final bindings))
            {'connection': q.connection, 'sql': sql, 'bindings': bindings, 'durationMs': _round(q.durationMs), 'rows': q.rows, 'time': q.time},
      ],
      'error': notes.error == null ? null : Mask.message(hide.text(notes.error!)),
    };
  }

  static Object? _decoded(String text) {
    try {
      final value = jsonDecode(text);
      return value is Map || value is List ? value : null;
    } on FormatException {
      return null;
    }
  }

  /// The fields of a body: a form's, or JSON's. Null when it has none, or can't be read.
  static Object? _parsed(LynRequest request) {
    if (request.bodyBytes.isEmpty) return null;
    if (request.isMultipart) {
      try {
        return {...request.formFields, if (request.files.isNotEmpty) 'files': request.files.keys.toList()};
      } on Exception {
        return null;
      }
    }
    if (request.bodyBytes.length > _maxBody) return null;
    final text = request.body.trimLeft();
    if (request.isJson || text.startsWith('{') || text.startsWith('[')) return _decoded(text);
    return request.formFields.isEmpty ? null : request.formFields;
  }

  /// What can't be read by its fields, as text.
  static String? _text(LynRequest request, Redactor hide) {
    final length = request.bodyBytes.length;
    if (length == 0) return null;
    final start = utf8.decode(length > _cutBody ? request.bodyBytes.sublist(0, _cutBody) : request.bodyBytes, allowMalformed: true);
    return '${hide.text(start)}${length > _cutBody ? '… (truncated)' : ''}';
  }

  Iterable<(Map<dynamic, dynamic>, List<String>?)> _calls(Map<dynamic, dynamic> body) sync* {
    for (final call in body['batch'] is List ? body['batch'] as List : [body]) {
      if (call is Map && call['args'] is List) yield (call, parameterNames?.call('${call['fn']}'));
    }
  }

  /// Whether the argument at [i] is a secret. One of a function that isn't known may be.
  static bool _isSecretArgument(List<String>? names, int i, Object? value) =>
      names == null ? value is String : i < names.length && Redactor.isSecret(names[i]);

  void _collectArguments(Map<dynamic, dynamic> body, Redactor hide) {
    for (final (call, names) in _calls(body)) {
      for (final (i, value) in (call['args'] as List).indexed) {
        if (names != null && _isSecretArgument(names, i, value)) hide.remember(value);
      }
    }
  }

  Map<dynamic, dynamic> _hideArguments(Map<dynamic, dynamic> body) {
    final copy = jsonDecode(jsonEncode(body)) as Map<String, dynamic>;
    for (final (call, names) in _calls(copy)) {
      final args = call['args'] as List;
      for (var i = 0; i < args.length; i++) {
        if (_isSecretArgument(names, i, args[i])) args[i] = Redactor.mask;
      }
    }
    return copy;
  }

  static Object? _preview(LynResponse res, Redactor hide) {
    final type = (res.header('content-type') ?? '').toLowerCase();
    if (res.stream != null || res.bodyBytes.isEmpty || !(type.startsWith('text/') || type.contains('json') || type.contains('xml'))) return null;
    if (type.contains('json') && res.bodyBytes.length <= _maxBody) {
      final value = _decoded(res.body);
      hide.collect(value);
      if (value != null) return hide.value(value);
    }
    // (hidden before it is cut, which could leave half a secret)
    return Redactor.cut(hide.text(utf8.decode(res.bodyBytes.take(_maxBody).toList(), allowMalformed: true)), _cutPreview);
  }

  List<Map<String, dynamic>> entries() => List.unmodifiable(_entries);

  void clear() => _entries.clear();
}
