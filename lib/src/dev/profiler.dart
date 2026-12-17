/// Request & SQL Query Profiler backing Lyn Studio (`/_lyn/studio`).
library;

import '../db/db.dart';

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
        'durationMs': double.parse(durationMs.toStringAsFixed(2)),
      };
}

class ProfiledRequest {
  final String id;
  final String method;
  final String path;
  final int status;
  final double durationMs;
  final DateTime timestamp;
  final List<ProfiledQuery> queries;

  const ProfiledRequest({
    required this.id,
    required this.method,
    required this.path,
    required this.status,
    required this.durationMs,
    required this.timestamp,
    this.queries = const [],
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'method': method,
        'path': path,
        'status': status,
        'durationMs': double.parse(durationMs.toStringAsFixed(2)),
        'timestamp': timestamp.toIso8601String(),
        'queryCount': queries.length,
        'queries': queries.map((q) => q.toMap()).toList(),
      };
}

class Profiler {
  static const int maxEntries = 200;

  final List<ProfiledRequest> _entries = [];
  List<ProfiledQuery>? _activeQueries;
  int _seq = 0;
  bool _hooked = false;

  void attachDbHook() {
    if (_hooked) return;
    _hooked = true;
    Db.onQuery((sql, bindings, ms) {
      _activeQueries?.add(ProfiledQuery(
        sql: sql,
        bindings: bindings.map((b) => b.toString()).toList(),
        durationMs: ms,
      ));
    });
  }

  List<ProfiledQuery> startCapture() {
    attachDbHook();
    final list = <ProfiledQuery>[];
    _activeQueries = list;
    return list;
  }

  void finishCapture({
    required String method,
    required String path,
    required int status,
    required double durationMs,
    required List<ProfiledQuery> queries,
  }) {
    _activeQueries = null;
    _entries.insert(
      0,
      ProfiledRequest(
        id: 'req_${++_seq}',
        method: method,
        path: path,
        status: status,
        durationMs: durationMs,
        timestamp: DateTime.now().toUtc(),
        queries: queries,
      ),
    );
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
  }

  List<Map<String, dynamic>> entries() => _entries.map((e) => e.toMap()).toList();

  void clear() => _entries.clear();
}
