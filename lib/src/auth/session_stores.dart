/// Where sessions are kept for several processes: the database, or Redis.
library;

import 'dart:async';
import 'dart:convert';
import '../cache/redis.dart';
import '../core/error_log.dart';
import '../db/db.dart';
import '../db/schema.dart';

/// A place for sessions that every process of the app reaches. [key] is a hash of the id in the visitor's cookie: who reads
/// the store can't use a session. A session whose time is over is as good as gone.
abstract interface class SessionStore {
  Future<Map<String, dynamic>?> load(String key);
  Future<void> create(String key, Map<String, dynamic> data, int ttlSeconds);

  /// Changes a session that is there, and gives it as it is now; null when it is gone. It never brings one back that a
  /// sign-out deleted meanwhile.
  Future<Map<String, dynamic>?> change(String key, void Function(Map<String, dynamic> data) change, int ttlSeconds);
  Future<void> delete(String key);
}

/// In the table `_lyn_sessions` of the app's database.
class DatabaseSessions implements SessionStore {
  final String? connName;
  static int _writes = 0;

  /// The [DbConnection.opening] that has the table.
  Object? _ready;

  DatabaseSessions({this.connName}) {
    try {
      _db;
    } catch (e, st) {
      ErrorLog.report('The table of the sessions (it is made once the database answers)', e, st);
    }
  }

  DbConnection get _db {
    final db = Db.connection(connName);
    if (identical(_ready, db.opening)) return db;
    Schema.create('_lyn_sessions', (t) {
      t.string('id', 64).unique();
      t.text('data');
      t.bigInteger('expires_at').index();
    }, connName: connName);
    if (!db.isInTransaction) _ready = db.opening;
    return db;
  }

  static int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  @override
  Future<Map<String, dynamic>?> load(String key) async => loadNow(key);

  /// [load] without waiting: a request reads its session when something asks for it.
  Map<String, dynamic>? loadNow(String key) {
    final rows = _db.select('SELECT data FROM _lyn_sessions WHERE id = ? AND expires_at > ?', [key, _now]);
    return rows.isEmpty ? null : jsonDecode(rows.first['data'] as String) as Map<String, dynamic>;
  }

  @override
  Future<void> create(String key, Map<String, dynamic> data, int ttlSeconds) async {
    await _db.whenIdle();
    if (++_writes % 100 == 0) _db.execute('DELETE FROM _lyn_sessions WHERE expires_at <= ?', [_now]);
    _db.execute('INSERT INTO _lyn_sessions (id, data, expires_at) VALUES (?, ?, ?)', [key, jsonEncode(data), _now + ttlSeconds]);
  }

  @override
  Future<Map<String, dynamic>?> change(String key, void Function(Map<String, dynamic> data) change, int ttlSeconds) async {
    await _db.whenIdle();
    // The write lock first: what another process changes is read here, not overwritten
    return _db.transaction(() {
      final rows = _db.select('SELECT data FROM _lyn_sessions WHERE id = ? AND expires_at > ?', [key, _now]);
      if (rows.isEmpty) return null;
      final data = jsonDecode(rows.first['data'] as String) as Map<String, dynamic>;
      change(data);
      _db.execute('UPDATE _lyn_sessions SET data = ?, expires_at = ? WHERE id = ?', [jsonEncode(data), _now + ttlSeconds, key]);
      return data;
    }, immediate: true);
  }

  @override
  Future<void> delete(String key) async {
    await _db.whenIdle();
    _db.execute('DELETE FROM _lyn_sessions WHERE id = ?', [key]);
  }
}

/// In Redis, which removes them when their time is over.
class RedisSessions implements SessionStore {
  final RedisRespClient redis;
  final String prefix;

  RedisSessions(this.redis, {this.prefix = 'lyn:session:'});

  @override
  Future<Map<String, dynamic>?> load(String key) async {
    final text = await redis.command(['GET', '$prefix$key']);
    return text == null ? null : jsonDecode(text as String) as Map<String, dynamic>;
  }

  @override
  Future<void> create(String key, Map<String, dynamic> data, int ttlSeconds) =>
      redis.command(['SET', '$prefix$key', jsonEncode(data), 'EX', '$ttlSeconds']);

  @override
  Future<Map<String, dynamic>?> change(String key, void Function(Map<String, dynamic> data) change, int ttlSeconds) async {
    while (true) {
      final before = await redis.command(['GET', '$prefix$key']) as String?;
      if (before == null) return null;
      final data = jsonDecode(before) as Map<String, dynamic>;
      change(data);
      final kept = await redis.command(['EVAL', replaceScript, '1', '$prefix$key', before, jsonEncode(data), '$ttlSeconds']);
      if (kept == 1) return data;
      // Another request was faster, or a sign-out: again, with what is there now
    }
  }

  /// Writes only over the value that was read. Two requests at once would undo one another otherwise.
  static const replaceScript = """
if redis.call('GET', KEYS[1]) ~= ARGV[1] then return 0 end
redis.call('SET', KEYS[1], ARGV[2], 'EX', ARGV[3])
return 1
""";

  @override
  Future<void> delete(String key) => redis.command(['DEL', '$prefix$key']);
}
