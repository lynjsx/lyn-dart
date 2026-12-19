/// Scheduled Cron Runner with 5-field CronExpression parser and overlap locking.
library;

import 'dart:async';
import 'dart:io';
import '../core/crypto.dart';
import '../core/error_log.dart';
import '../queue/queue.dart';

class CronExpression {
  final String expression;
  final List<String> _fields;

  CronExpression(String raw)
      : expression = _expandMacro(raw.trim()),
        _fields = _expandMacro(raw.trim()).split(RegExp(r'\s+')) {
    if (_fields.length != 5) {
      throw ArgumentError('Cron expression must have 5 fields: "$raw"');
    }
  }

  static String _expandMacro(String s) {
    switch (s) {
      case '@yearly':
      case '@annually':
        return '0 0 1 1 *';
      case '@monthly':
        return '0 0 1 * *';
      case '@weekly':
        return '0 0 * * 0';
      case '@daily':
      case '@midnight':
        return '0 0 * * *';
      case '@hourly':
        return '0 * * * *';
      default:
        return s;
    }
  }

  bool isDue(DateTime dt) {
    final u = dt;
    final dow = u.weekday == DateTime.sunday ? 0 : u.weekday;
    return _matchField(_fields[0], u.minute, 0, 59) &&
        _matchField(_fields[1], u.hour, 0, 23) &&
        _matchField(_fields[2], u.day, 1, 31) &&
        _matchField(_fields[3], u.month, 1, 12) &&
        _matchField(_fields[4], dow, 0, 7, allowSevenAsZero: true);
  }

  static bool _matchField(
    String field,
    int value,
    int min,
    int max, {
    bool allowSevenAsZero = false,
  }) {
    for (final rawPart in field.split(',')) {
      final part = rawPart.trim();
      if (part == '*') return true;
      var range = part;
      var step = 1;
      if (part.contains('/')) {
        final sp = part.split('/');
        range = sp[0];
        step = int.tryParse(sp[1]) ?? 1;
        if (step <= 0) step = 1;
      }
      int start = min;
      int end = max;
      if (range != '*') {
        if (range.contains('-')) {
          final rp = range.split('-');
          start = int.parse(rp[0]);
          end = int.parse(rp[1]);
        } else {
          start = int.parse(range);
          end = part.contains('/') ? max : start;
        }
      }
      for (var v = start; v <= end; v += step) {
        final norm = allowSevenAsZero && v == 7 ? 0 : v;
        if (norm == value) return true;
      }
    }
    return false;
  }
}

class ScheduledTask {
  final String name;
  final CronExpression cron;
  final FutureOr<void> Function() action;
  final bool withoutOverlapping;
  DateTime? lastRun;

  ScheduledTask({
    required this.name,
    required String expression,
    required this.action,
    this.withoutOverlapping = false,
  }) : cron = CronExpression(expression);

  Map<String, dynamic> toMap() => {
        'name': name,
        'expression': cron.expression,
        'withoutOverlapping': withoutOverlapping,
        'lastRun': lastRun?.toIso8601String(),
      };
}

class LynSchedule {
  static final List<ScheduledTask> _tasks = [];
  static final Set<String> _running = {};
  static final Map<String, RandomAccessFile> _locks = {};
  static String? _lockDir;

  static void setLockDirectory(String? dir) {
    _lockDir = dir;
    if (dir != null) {
      final d = Directory(dir);
      if (!d.existsSync()) d.createSync(recursive: true);
    }
  }

  static ScheduledTask call(
    String name,
    String cronExpression,
    FutureOr<void> Function() action, {
    bool withoutOverlapping = false,
  }) {
    final t = ScheduledTask(
      name: name,
      expression: cronExpression,
      action: action,
      withoutOverlapping: withoutOverlapping,
    );
    _tasks.add(t);
    return t;
  }

  static ScheduledTask job(
    String jobName,
    String cronExpression, {
    Map<String, dynamic> payload = const {},
    String queue = 'default',
    bool withoutOverlapping = false,
  }) =>
      call(
        'job:$jobName',
        cronExpression,
        () => LynQueue.dispatch(jobName, payload, queue: queue),
        withoutOverlapping: withoutOverlapping,
      );

  static ScheduledTask command(
    String executable,
    List<String> args,
    String cronExpression, {
    bool withoutOverlapping = true,
  }) =>
      call(
        'cmd:$executable ${args.join(' ')}',
        cronExpression,
        () async {
          await Process.run(executable, args);
        },
        withoutOverlapping: withoutOverlapping,
      );

  static List<ScheduledTask> list() => List.unmodifiable(_tasks);

  /// What the tasks of the last [runDue] that failed threw, by name.
  static final Map<String, Object> lastErrors = {};

  static Timer? _clock;

  /// Runs due tasks in this process, at the start of every minute, until [stop].
  static void start() {
    stop();
    final now = DateTime.now();
    _clock = Timer(Duration(seconds: 60 - now.second, milliseconds: 20 - now.millisecond), () async {
      start();
      await runDue();
    });
  }

  static void stop() {
    _clock?.cancel();
    _clock = null;
  }

  /// Runs the tasks whose minute it is, and completes with the names of those that succeeded. See [lastErrors].
  static Future<List<String>> runDue([DateTime? now]) async {
    final dt = now ?? DateTime.now();
    final ran = <String>[];
    lastErrors.clear();
    for (final task in _tasks.toList()) {
      if (!task.cron.isDue(dt)) continue;
      if (task.withoutOverlapping && !_acquireLock(task.name)) continue;
      try {
        await task.action();
        task.lastRun = dt;
        ran.add(task.name);
      } catch (e, st) {
        // One that fails doesn't keep the others from running
        lastErrors[task.name] = e;
        ErrorLog.report('Scheduled task ${task.name}', e, st);
      } finally {
        if (task.withoutOverlapping) _releaseLock(task.name);
      }
    }
    return ran;
  }

  static bool _acquireLock(String name) {
    if (_running.contains(name)) return false;
    if (_lockDir != null) {
      final f = File('$_lockDir${Platform.pathSeparator}${sha256Hex(name)}.lock');
      // The system ends the lock with the process, so one that was killed doesn't stop the task for good
      final open = f.openSync(mode: FileMode.append);
      try {
        open.lockSync(FileLock.exclusive);
      } on FileSystemException {
        open.closeSync();
        return false;
      }
      _locks[name] = open;
    }
    _running.add(name);
    return true;
  }

  static void _releaseLock(String name) {
    _running.remove(name);
    _locks.remove(name)?.closeSync();
  }

  static void reset() {
    _tasks.clear();
    _running.clear();
    stop();
  }
}
