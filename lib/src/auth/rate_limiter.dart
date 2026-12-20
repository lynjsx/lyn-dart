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
  int maxAttempts;
  _Bucket(this.count, this.resetAtMs, this.maxAttempts);
  bool blockedAt(int nowMs) => resetAtMs > nowMs && count >= maxAttempts;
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

    // Evict expired first, then oldest UNBLOCKED if at capacity (H-14, V-13).
    if (_memory.length >= maxMemoryBuckets) {
      final expired = <String>[];
      _memory.forEach((k, b) {
        if (b.resetAtMs <= nowMs) expired.add(k);
      });
      for (final k in expired) {
        _memory.remove(k);
      }
      // V-13: never evict a currently-blocked bucket — otherwise an attacker
      // could spray maxMemoryBuckets distinct keys to evict a victim's lockout
      // and reset its counter. Evict oldest-inserted UNBLOCKED buckets only.
      while (_memory.length >= maxMemoryBuckets) {
        String? victim;
        for (final e in _memory.entries) {
          if (!e.value.blockedAt(nowMs)) {
            victim = e.key;
            break;
          }
        }
        if (victim == null) break; // table is all-blocked; fall through
        _memory.remove(victim);
      }
      // If the table is still full (every bucket is actively blocked), fail
      // closed rather than evicting a block to admit this new request.
      if (_memory.length >= maxMemoryBuckets) {
        return RateLimitResult(allowed: false, remaining: 0, retryAfterSeconds: 1);
      }
    }

    _memory[key] = _Bucket(1, nowMs + windowMs, maxAttempts);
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
    final hash = sha256Hex(key);
    final file = File('$_directory${Platform.pathSeparator}$hash.json');
    var count = 0;
    var resetAt = nowMs + windowMs;

    if (file.existsSync()) {
      try {
        final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final r = (decoded['resetAt'] as num?)?.toInt() ?? 0;
        if (r > nowMs) {
          count = (decoded['count'] as num?)?.toInt() ?? 0;
          resetAt = r;
        }
      } catch (_) {}
    }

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

  static void _chmod0700(String path) {
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['700', path]);
      } catch (_) {}
    }
  }
}
