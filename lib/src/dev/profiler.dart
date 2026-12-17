/// Request & SQL Query Profiler backing Lyn Studio (`/_lyn/studio`).
library;

import 'dart:async';
import 'dart:convert';
import '../config/env.dart';
import '../db/db.dart';
import '../http/request.dart';
import '../http/response.dart';

class ProfiledQuery {
  final String sql;
  final List<String> bindings;
  final double durationMs;

  const ProfiledQuery({
    required this.sql,
    required this.bindings,
    required this.durationMs,
  });

  Map<String, dynamic> toMap() => {
        'sql': sql,
        'bindings': bindings,
        'durationMs': Profiler._ms(durationMs),
      };
}

/// What the parts of the app that handle a request say about it.
class _Notes {
  final List<ProfiledQuery> queries = [];
  Map<String, dynamic>? user;
  bool impersonating = false;
  Map<String, String> route = const {};
  Map<String, String> params = const {};
  String? error;
}

class Profiler {
  static const int maxEntries = 200;
  static const int _previewLength = 2000;
  static final Object _zoneKey = Object(); // (requests run side by side)
  static bool _hooked = false;

  final List<Map<String, dynamic>> _entries = [];
  int _seq = 0;

  static _Notes? get _notes => Zone.current[_zoneKey] as _Notes?;

  static double _ms(double ms) => double.parse(ms.toStringAsFixed(2));

  /// The page, endpoint or function that answers the current request.
  static void noteRoute(String kind, String pattern, String handler, [Map<String, String> params = const {}]) => _notes
    ?..route = {'kind': kind, 'pattern': pattern, 'handler': handler}
    ..params = params;

  static void noteUser(dynamic user, {bool impersonating = false}) {
    final notes = _notes;
    if (notes == null || user is! Map) return;
    notes
      ..user = {for (final k in const ['id', 'name', 'email', 'role']) if (user[k] != null) k: user[k]}
      ..impersonating = impersonating;
  }

  /// An exception that the visitor isn't told about.
  static void noteError(Object error) => _notes?.error = '$error';

  static void _attachDbHook() {
    if (_hooked) return;
    _hooked = true;
    Db.onQuery((sql, bindings, ms) {
      _notes?.queries.add(ProfiledQuery(sql: sql, bindings: bindings.map((b) => '$b').toList(), durationMs: ms));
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
    final type = res.header('content-type') ?? '';
    final readable = res.stream == null && (type.startsWith('text/') || type.contains('json'));
    _entries.insert(0, {
      'id': 'req_${++_seq}',
      'method': request.method,
      'uri': _maskedUri(request),
      'path': request.path,
      'status': res.status,
      'durationMs': _ms(watch.elapsedMicroseconds / 1000),
      'time': started.toLocal().toIso8601String().substring(11, 19),
      'timestamp': started.toUtc().toIso8601String(),
      'error': notes.error,
      'ip': request.clientIp,
      'route': notes.route,
      'context': {'user': notes.user, 'isImpersonating': notes.impersonating},
      'params': {'route': notes.params, 'query': _masked(request.query), 'body': _body(request)},
      'headers': _headers(request.headers),
      'response': {
        'headers': _headers(res.headers),
        'size': res.bodyBytes.length,
        'preview': readable ? _cut(res.body) : null,
      },
      'queryCount': notes.queries.length,
      'totalSqlMs': _ms(notes.queries.fold(0.0, (sum, q) => sum + q.durationMs)),
      'queries': notes.queries.map((q) => q.toMap()).toList(),
    });
    if (_entries.length > maxEntries) _entries.removeLast();
    return res;
  }

  static String _cut(String s) => s.length > _previewLength ? '${s.substring(0, _previewLength)}…' : s;

  static Object? _body(LynRequest request) {
    if (request.bodyBytes.isEmpty) return null;
    if (request.isMultipart) return {..._masked(request.formFields) as Map, 'files': request.files.keys.toList()};
    if (!request.isJson) return request.formFields.isEmpty ? _cut(request.body) : _masked(request.formFields);
    try {
      return _masked(jsonDecode(request.body));
    } on FormatException {
      return _cut(request.body);
    }
  }

  static Object? _masked(Object? value) => switch (value) {
        Map() => {for (final e in value.entries) '${e.key}': Env.isSecretName('${e.key}') ? '••••••' : _masked(e.value)},
        List() => value.map(_masked).toList(),
        _ => value,
      };

  static String _maskedUri(LynRequest request) {
    if (!request.query.keys.any(Env.isSecretName)) return request.rawUri;
    final query = _masked(request.query) as Map;
    return '${request.path}?${query.entries.map((e) => '${e.key}=${e.value}').join('&')}';
  }

  static Map<String, String> _headers(Map<String, String> headers) => {
        for (final e in headers.entries)
          e.key: const {'cookie', 'set-cookie', 'authorization', 'x-csrf-token'}.contains(e.key.toLowerCase()) ? '••••••' : e.value,
      };

  List<Map<String, dynamic>> entries() => List.unmodifiable(_entries);

  void clear() => _entries.clear();
}
