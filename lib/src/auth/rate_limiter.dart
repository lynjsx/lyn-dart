/// Bounded in-memory and 0700 file-backed RateLimiter (H-14, finding #7).
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import '../core/crypto.dart';
import '../core/errors.dart';

class RateLimitResult {
  final bool allowed;
  final int remaining;
  final int retryAfterSeconds;

  const RateLimitResult({
    required this.allowed,
    required this.remaining,
    required this.retryAfterSeconds,
  });
}

class _Bucket {
  int count;
  int resetAtMs;
  _Bucket(this.count, this.resetAtMs);
}

class RateLimiter {
  static const int maxMemoryBuckets = 10000; // H-14: bounded memory store

  static String? _directory;
  static final LinkedHashMap<String, _Bucket> _memory = LinkedHashMap();

  /// Switches RateLimiter to file-backed buckets under [dir] (created 0700 — H-14).
  static void useDirectory(String? dir) {
    if (dir == null || dir.trim().isEmpty) {
      _directory = null;
      return;
    }
    final d = Directory(dir);
    if (!d.existsSync()) {
      d.createSync(recursive: true);
      _chmod0700(d.path);
    }
    _directory = d.absolute.path;
  }

  static String? get directory => _directory;

  static int get memoryBucketCount => _memory.length;

  static void reset() {
    _memory.clear();
    _directory = null;
  }

  static void clearMemory() => _memory.clear();

  /// Checks and increments bucket [key] allowing at most [maxAttempts] per [decaySeconds].
  static RateLimitResult hit(
    String key, {
    int maxAttempts = 60,
    int decaySeconds = 60,
  }) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final windowMs = decaySeconds * 1000;

    if (_directory != null) {
      return _hitFile(key, maxAttempts, windowMs, nowMs);
    }
    return _hitMemory(key, maxAttempts, windowMs, nowMs);
  }

  /// How many seconds [key] is held up for, without counting this as an attempt. 0 when it may.
  static int waitFor(String key, {required int max}) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final (count, resetAt) = _directory == null
        ? switch (_memory[key]) { final b? => (b.count, b.resetAtMs), null => (0, 0) }
        : _readFile(_fileOf(key), nowMs);
    return count < max || resetAt <= nowMs ? 0 : ((resetAt - nowMs) / 1000).ceil();
  }

  /// Forgets the attempts of [key].
  static void clear(String key) {
    _memory.remove(key);
    if (_directory == null) return;
    final file = _fileOf(key);
    if (file.existsSync()) file.deleteSync();
  }

  static void enforce(
    String key, {
    int max = 60,
    int perSeconds = 60,
  }) {
    final res = hit(key, maxAttempts: max, decaySeconds: perSeconds);
    if (!res.allowed) {
      throw RpcError(
        'Too Many Requests. Retry after ${res.retryAfterSeconds}s.',
        429,
        {'retryAfter': res.retryAfterSeconds},
      );
    }
  }

  static RateLimitResult _hitMemory(
    String key,
    int maxAttempts,
    int windowMs,
    int nowMs,
  ) {
    final existing = _memory[key];
    if (existing != null && existing.resetAtMs > nowMs) {
      // Refresh LRU order
      _memory.remove(key);
      _memory[key] = existing;
      if (existing.count >= maxAttempts) {
        final retry = ((existing.resetAtMs - nowMs) / 1000).ceil().clamp(1, 3600);
        return RateLimitResult(allowed: false, remaining: 0, retryAfterSeconds: retry);
      }
      existing.count++;
      return RateLimitResult(
        allowed: true,
        remaining: (maxAttempts - existing.count).clamp(0, maxAttempts),
        retryAfterSeconds: 0,
      );
    }

    // Evict expired first, then oldest if at capacity (H-14)
    if (_memory.length >= maxMemoryBuckets) {
      final expired = <String>[];
      _memory.forEach((k, b) {
        if (b.resetAtMs <= nowMs) expired.add(k);
      });
      for (final k in expired) {
        _memory.remove(k);
      }
      while (_memory.length >= maxMemoryBuckets && _memory.isNotEmpty) {
        _memory.remove(_memory.keys.first);
      }
    }

    _memory[key] = _Bucket(1, nowMs + windowMs);
    return RateLimitResult(
      allowed: true,
      remaining: (maxAttempts - 1).clamp(0, maxAttempts),
      retryAfterSeconds: 0,
    );
  }

  static RateLimitResult _hitFile(
    String key,
    int maxAttempts,
    int windowMs,
    int nowMs,
  ) {
    final file = _fileOf(key);
    var (count, resetAt) = _readFile(file, nowMs);
    if (resetAt <= nowMs) resetAt = nowMs + windowMs;

    if (count >= maxAttempts) {
      final retry = ((resetAt - nowMs) / 1000).ceil().clamp(1, 3600);
      return RateLimitResult(allowed: false, remaining: 0, retryAfterSeconds: retry);
    }

    count++;
    final tmp = File('${file.path}.tmp.${randomHex(4)}');
    tmp.writeAsStringSync(jsonEncode({'count': count, 'resetAt': resetAt}), flush: true);
    tmp.renameSync(file.path);

    return RateLimitResult(
      allowed: true,
      remaining: (maxAttempts - count).clamp(0, maxAttempts),
      retryAfterSeconds: 0,
    );
  }

  static File _fileOf(String key) => File('$_directory${Platform.pathSeparator}${sha256Hex(key)}.json');

  /// The count of the window that [file] has open, and its end; (0, 0) when none is.
  static (int, int) _readFile(File file, int nowMs) {
    try {
      final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final resetAt = (decoded['resetAt'] as num?)?.toInt() ?? 0;
      if (resetAt > nowMs) return ((decoded['count'] as num?)?.toInt() ?? 0, resetAt);
    } catch (_) {
      // none, or one that was cut off
    }
    return (0, 0);
  }

  static void _chmod0700(String path) {
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['700', path]);
      } catch (_) {}
    }
  }
}
