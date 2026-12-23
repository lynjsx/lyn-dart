/// Zero-dependency pure-Dart test harness for lyn-dart.
library;

import 'dart:async';
import 'dart:io';

class _TestEntry {
  final String name;
  final FutureOr<void> Function() body;
  const _TestEntry(this.name, this.body);
}

final List<_TestEntry> _queue = [];
String _groupPrefix = '';

void group(String name, void Function() define) {
  final prev = _groupPrefix;
  _groupPrefix = prev.isEmpty ? name : '$prev > $name';
  try {
    define();
  } finally {
    _groupPrefix = prev;
  }
}

void test(String name, FutureOr<void> Function() body) {
  final full = _groupPrefix.isEmpty ? name : '$_groupPrefix :: $name';
  _queue.add(_TestEntry(full, body));
}

void expect(dynamic actual, dynamic expected, [String? reason]) {
  if (!_deepEquals(actual, expected)) {
    throw TestFailure(
      '${reason != null ? '$reason — ' : ''}expected <$expected>, got <$actual>',
    );
  }
}

void expectTrue(bool cond, [String? reason]) {
  if (!cond) {
    throw TestFailure(reason ?? 'Expected condition to be true');
  }
}

void expectFalse(bool cond, [String? reason]) {
  if (cond) {
    throw TestFailure(reason ?? 'Expected condition to be false');
  }
}

void expectContains(String haystack, String needle, [String? reason]) {
  if (!haystack.contains(needle)) {
    throw TestFailure(
      '${reason != null ? '$reason — ' : ''}expected string to contain <$needle>, got:\n${haystack.length > 400 ? '${haystack.substring(0, 400)}...' : haystack}',
    );
  }
}

void expectNotContains(String haystack, String needle, [String? reason]) {
  if (haystack.contains(needle)) {
    throw TestFailure(
      '${reason != null ? '$reason — ' : ''}expected string NOT to contain <$needle>',
    );
  }
}

T expectThrows<T>(void Function() fn, [String? reason]) {
  try {
    fn();
  } catch (e) {
    if (e is T) return e as T;
    throw TestFailure(
      '${reason != null ? '$reason — ' : ''}expected exception of type $T, got ${e.runtimeType}: $e',
    );
  }
  throw TestFailure('${reason != null ? '$reason — ' : ''}expected $T to be thrown, but nothing was thrown');
}

Future<T> expectThrowsAsync<T>(Future<dynamic> Function() fn, [String? reason]) async {
  try {
    await fn();
  } catch (e) {
    if (e is T) return e as T;
    throw TestFailure(
      '${reason != null ? '$reason — ' : ''}expected async exception of type $T, got ${e.runtimeType}: $e',
    );
  }
  throw TestFailure('${reason != null ? '$reason — ' : ''}expected $T to be thrown, but nothing was thrown');
}

bool _deepEquals(dynamic a, dynamic b) {
  if (identical(a, b) || a == b) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Set && b is Set) return a.length == b.length && a.containsAll(b);
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !_deepEquals(a[k], b[k])) return false;
    }
    return true;
  }
  return false;
}

class TestFailure implements Exception {
  final String message;
  const TestFailure(this.message);
  @override
  String toString() => message;
}

/// A port that nothing listens on now. (Other test suites on the same computer may take any fixed one.)
Future<int> freePort() async {
  final socket = await ServerSocket.bind('127.0.0.1', 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<(int passed, int failed)> runRegisteredTests() async {
  var passed = 0;
  var failed = 0;
  // TEST_NAME='Admin' dart run test/run_all.dart runs those with this in their name
  final only = Platform.environment['TEST_NAME'] ?? '';
  final entries = _queue.where((t) => only.split('|').any(t.name.contains)).toList();
  _queue.clear();

  // The tests' temporary folder: what one leaves in it, because it failed in the middle, goes when all have run
  final temp = Directory.systemTemp.createTempSync('lyn_tests_');
  try {
    await IOOverrides.runZoned(() async {
      for (final t in entries) {
        try {
          await t.body();
          passed++;
        } catch (e, st) {
          failed++;
          print('  ✗ FAIL: ${t.name}');
          print('    $e');
          final frames = st.toString().split('\n').take(4).join('\n    ');
          print('    $frames');
        }
      }
    }, getSystemTempDirectory: () => temp);
  } finally {
    try {
      temp.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print('The temporary folder of the tests is still there: $e'); // (a program that is just ending writes to it)
    }
  }
  return (passed, failed);
}
