/// Zero-dependency Cache layer: MemoryCacheStore, FileCacheStore, and pure-Dart TCP RESP2 RedisCacheStore.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../core/crypto.dart';
import 'redis.dart';

export 'redis.dart';

abstract class CacheStore {
  FutureOr<dynamic> get(String key);
  FutureOr<void> put(String key, dynamic value, {int ttlSeconds = 3600});
  FutureOr<bool> has(String key);
  FutureOr<void> forget(String key);
  FutureOr<void> flush();
  FutureOr<int> increment(String key, [int by = 1]);
  FutureOr<int> decrement(String key, [int by = 1]);
}

class _MemEntry {
  dynamic value;
  int expiresAtMs; // 0 = no expiry
  _MemEntry(this.value, this.expiresAtMs);
}

class MemoryCacheStore implements CacheStore {
  final Map<String, _MemEntry> _map = {};

  @override
  dynamic get(String key) {
    final e = _map[key];
    if (e == null) return null;
    if (e.expiresAtMs > 0 && DateTime.now().millisecondsSinceEpoch >= e.expiresAtMs) {
      _map.remove(key);
      return null;
    }
    return e.value;
  }

  @override
  void put(String key, dynamic value, {int ttlSeconds = 3600}) {
    final exp = ttlSeconds > 0
        ? DateTime.now().millisecondsSinceEpoch + ttlSeconds * 1000
        : 0;
    _map[key] = _MemEntry(value, exp);
  }

  @override
  bool has(String key) => get(key) != null;

  @override
  void forget(String key) => _map.remove(key);

  @override
  void flush() => _map.clear();

  @override
  int increment(String key, [int by = 1]) {
    final cur = (get(key) as num?)?.toInt() ?? 0;
    final next = cur + by;
    put(key, next, ttlSeconds: 0);
    return next;
  }

  @override
  int decrement(String key, [int by = 1]) => increment(key, -by);
}

class FileCacheStore implements CacheStore {
  final String directory;

  FileCacheStore(this.directory) {
    final d = Directory(directory);
    if (!d.existsSync()) {
      d.createSync(recursive: true);
      // V-20: cached entries may hold session/app data; keep the directory private.
      if (!Platform.isWindows) {
        try {
          Process.runSync('chmod', ['700', directory]);
        } catch (_) {}
      }
    }
  }

  File _fileFor(String key) =>
      File('$directory${Platform.pathSeparator}${sha256Hex(key)}.cache');

  @override
  dynamic get(String key) {
    final f = _fileFor(key);
    if (!f.existsSync()) return null;
    try {
      final decoded = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final exp = (decoded['exp'] as num?)?.toInt() ?? 0;
      if (exp > 0 && DateTime.now().millisecondsSinceEpoch >= exp) {
        f.deleteSync();
        return null;
      }
      return decoded['val'];
    } catch (_) {
      return null;
    }
  }

  @override
  void put(String key, dynamic value, {int ttlSeconds = 3600}) {
    final exp = ttlSeconds > 0
        ? DateTime.now().millisecondsSinceEpoch + ttlSeconds * 1000
        : 0;
    _fileFor(key).writeAsStringSync(
      jsonEncode({'exp': exp, 'val': value}),
      flush: true,
    );
  }

  @override
  bool has(String key) => get(key) != null;

  @override
  void forget(String key) {
    final f = _fileFor(key);
    if (f.existsSync()) f.deleteSync();
  }

  @override
  void flush() {
    final d = Directory(directory);
    if (!d.existsSync()) return;
    for (final e in d.listSync()) {
      if (e is File && e.path.endsWith('.cache')) {
        try {
          e.deleteSync();
        } catch (_) {}
      }
    }
  }

  @override
  int increment(String key, [int by = 1]) {
    final cur = (get(key) as num?)?.toInt() ?? 0;
    final next = cur + by;
    put(key, next, ttlSeconds: 0);
    return next;
  }

  @override
  int decrement(String key, [int by = 1]) => increment(key, -by);
}

/// Keeps values in Redis, as JSON, for several servers. `flush` removes the keys that start with [prefix], and no others.
class RedisCacheStore implements CacheStore {
  final RedisRespClient client;
  final String prefix;

  const RedisCacheStore(this.client, {this.prefix = 'lyn:'});

  String _k(String key) => '$prefix$key';

  @override
  Future<dynamic> get(String key) async {
    final raw = await client.command(['GET', _k(key)]);
    if (raw == null) return null;
    try {
      return jsonDecode(raw.toString());
    } catch (_) {
      return raw;
    }
  }

  @override
  Future<void> put(String key, dynamic value, {int ttlSeconds = 3600}) async {
    final encoded = jsonEncode(value);
    if (ttlSeconds > 0) {
      await client.command(['SET', _k(key), encoded, 'EX', ttlSeconds.toString()]);
    } else {
      await client.command(['SET', _k(key), encoded]);
    }
  }

  @override
  Future<bool> has(String key) async => (await client.command(['EXISTS', _k(key)])) == 1;

  @override
  Future<void> forget(String key) async => await client.command(['DEL', _k(key)]);

  @override
  Future<void> flush() async {
    if (prefix.isEmpty) throw StateError('A RedisCacheStore without a prefix would remove everything that is in Redis');
    final like = '${prefix.replaceAllMapped(RegExp(r'[\\*?\[\]]'), (m) => '\\${m[0]}')}*';
    var cursor = '0';
    do {
      final step = await client.command(['SCAN', cursor, 'MATCH', like, 'COUNT', '500']) as List;
      cursor = '${step[0]}';
      final keys = (step[1] as List).cast<String>();
      if (keys.isNotEmpty) await client.command(['DEL', ...keys]);
    } while (cursor != '0');
  }

  @override
  Future<int> increment(String key, [int by = 1]) async =>
      (await client.command(['INCRBY', _k(key), by.toString()]) as num).toInt();

  @override
  Future<int> decrement(String key, [int by = 1]) async =>
      (await client.command(['DECRBY', _k(key), by.toString()]) as num).toInt();
}

class LynCache {
  static CacheStore _store = MemoryCacheStore();

  static void use(CacheStore store) => _store = store;
  static CacheStore get store => _store;

  static Future<dynamic> get(String key) async => await _store.get(key);

  static Future<void> put(String key, dynamic value, {int ttlSeconds = 3600}) async =>
      await _store.put(key, value, ttlSeconds: ttlSeconds);

  static Future<T> remember<T>(
    String key,
    FutureOr<T> Function() compute, {
    int ttlSeconds = 3600,
  }) async {
    final existing = await _store.get(key);
    if (existing != null) return existing as T;
    final val = await compute();
    await _store.put(key, val, ttlSeconds: ttlSeconds);
    return val;
  }

  static Future<bool> has(String key) async => await _store.has(key);
  static Future<void> forget(String key) async => await _store.forget(key);
  static Future<void> flush() async => await _store.flush();
  static Future<int> increment(String key, [int by = 1]) async =>
      await _store.increment(key, by);
  static Future<int> decrement(String key, [int by = 1]) async =>
      await _store.decrement(key, by);

  static void reset() => _store = MemoryCacheStore();
}
