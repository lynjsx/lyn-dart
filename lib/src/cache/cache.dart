/// Zero-dependency Cache layer: MemoryCacheStore, FileCacheStore, and pure-Dart TCP RESP2 RedisCacheStore.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../core/crypto.dart';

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
    if (!d.existsSync()) d.createSync(recursive: true);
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

/// Pure-Dart length-prefixed RESP2 TCP Redis client (zero dependencies, CRLF-safe — H-08).
class RedisRespClient {
  final String host;
  final int port;
  final String? password;
  final int dbIndex;

  const RedisRespClient({
    this.host = '127.0.0.1',
    this.port = 6379,
    this.password,
    this.dbIndex = 0,
  });

  static List<int> encodeCommand(List<String> args) {
    final sb = StringBuffer('*${args.length}\r\n');
    for (final a in args) {
      final bytes = utf8.encode(a);
      sb.write('\$${bytes.length}\r\n');
      sb.write(a);
      sb.write('\r\n');
    }
    return utf8.encode(sb.toString());
  }

  Future<dynamic> command(List<String> args, {Duration timeout = const Duration(seconds: 5)}) async {
    final socket = await Socket.connect(host, port, timeout: timeout);
    try {
      final reader = _RespReader(socket);
      if (password != null && password!.isNotEmpty) {
        socket.add(encodeCommand(['AUTH', password!]));
        await socket.flush();
        await reader.readValue().timeout(timeout);
      }
      if (dbIndex > 0) {
        socket.add(encodeCommand(['SELECT', dbIndex.toString()]));
        await socket.flush();
        await reader.readValue().timeout(timeout);
      }
      socket.add(encodeCommand(args));
      await socket.flush();
      return await reader.readValue().timeout(timeout);
    } finally {
      await socket.close();
    }
  }
}

class _RespReader {
  final StreamIterator<List<int>> _it;
  final List<int> _buf = [];
  int _pos = 0;

  _RespReader(Stream<List<int>> stream) : _it = StreamIterator(stream);

  Future<int> _readByte() async {
    while (_pos >= _buf.length) {
      _buf.clear();
      _pos = 0;
      if (!await _it.moveNext()) {
        throw const SocketException('Unexpected EOF from Redis');
      }
      _buf.addAll(_it.current);
    }
    return _buf[_pos++];
  }

  Future<String> _readLine() async {
    final bytes = <int>[];
    while (true) {
      final b = await _readByte();
      if (b == 13) {
        final next = await _readByte();
        if (next == 10) break;
        bytes.add(b);
        bytes.add(next);
      } else {
        bytes.add(b);
      }
    }
    return utf8.decode(bytes);
  }

  Future<dynamic> readValue() async {
    final prefix = String.fromCharCode(await _readByte());
    final line = await _readLine();
    switch (prefix) {
      case '+':
        return line;
      case '-':
        throw StateError('Redis error: $line');
      case ':':
        return int.parse(line);
      case r'$':
        final len = int.parse(line);
        if (len < 0) return null;
        final data = <int>[];
        for (var i = 0; i < len; i++) {
          data.add(await _readByte());
        }
        await _readByte(); // \r
        await _readByte(); // \n
        return utf8.decode(data);
      case '*':
        final count = int.parse(line);
        if (count < 0) return null;
        final out = <dynamic>[];
        for (var i = 0; i < count; i++) {
          out.add(await readValue());
        }
        return out;
      default:
        throw FormatException('Unexpected RESP prefix "$prefix"');
    }
  }
}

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
  Future<void> flush() async => await client.command(['FLUSHDB']);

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
