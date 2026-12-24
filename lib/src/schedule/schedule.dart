/// Scheduled Cron Runner with 5-field CronExpression parser and overlap locking.
library;

import 'dart:async';
import 'dart:io';
import '../core/crypto.dart';
import '../core/error_log.dart';
import '../core/private_files.dart';
import '../dev/activity_store.dart';
import '../queue/queue.dart';

class CronExpression {
  final String expression;
  final List<Set<int>> _fields;

  /// Throws an [ArgumentError] when [raw] can't be read: see [problemOf].
  factory CronExpression(String raw) {
    final problem = problemOf(raw);
    if (problem != null) throw ArgumentError(problem);
    final fields = _split(raw);
    return CronExpression._(_expandMacro(raw.trim()), [for (final (i, f) in fields.indexed) _values(f, _limits[i])!]);
  }

  CronExpression._(this.expression, this._fields);

  static const _limits = [
    (name: 'minute', min: 0, max: 59), (name: 'hour', min: 0, max: 23), (name: 'day of the month', min: 1, max: 31), //
    (name: 'month', min: 1, max: 12), (name: 'day of the week', min: 0, max: 7),
  ];

  static List<String> _split(String raw) => _expandMacro(raw.trim()).split(RegExp(r'\s+'));

  /// Why the scheduler can't tell when [raw] is due, or null.
  static String? problemOf(String raw) {
    final fields = _split(raw);
    if (fields.length != 5) return 'Cron expression must have 5 fields: "$raw"';
    for (final (i, field) in fields.indexed) {
      if (_values(field, _limits[i]) == null) return 'The ${_limits[i].name} "$field" of "$raw" can\'t be read';
    }
    return null;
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

  bool isDue(DateTime dt) => _isOnDay(dt) && _fields[1].contains(dt.hour) && _fields[0].contains(dt.minute);

  bool _isOnDay(DateTime dt) => _fields[2].contains(dt.day) && _fields[3].contains(dt.month) && _fields[4].contains(dt.weekday % 7);

  /// The first minute after [from] at which this is due, or null when there is none within four years.
  DateTime? next(DateTime from) {
    // By instants, so that an hour that the clocks repeat counts twice, and one that they leave out not at all
    var at = from.add(const Duration(minutes: 1)).subtract(Duration(seconds: from.second, milliseconds: from.millisecond, microseconds: from.microsecond));
    final end = at.add(const Duration(days: 4 * 366 + 1));
    while (at.isBefore(end)) {
      if (isDue(at)) return at;
      final toHour = 60 - at.minute;
      final steps = [if (!_isOnDay(at)) (23 - at.hour) * 60 + toHour, if (!_isOnDay(at) || !_fields[1].contains(at.hour)) toHour];
      // (never past a change of the clocks in one step)
      at = steps.map((minutes) => at.add(Duration(minutes: minutes))).firstWhere((later) => later.timeZoneOffset == at.timeZoneOffset,
          orElse: () => at.add(const Duration(minutes: 1)));
    }
    return null;
  }

  static final RegExp _part = RegExp(r'^(?:(\*)|(\d{1,2})(?:-(\d{1,2}))?)(?:/(\d{1,2}))?$');

  /// The values that a field stands for, or null when it can't be read. Sunday is 0, and 7 too.
  static Set<int>? _values(String field, ({String name, int min, int max}) limit) {
    final out = <int>{};
    for (final part in field.split(',')) {
      final m = _part.firstMatch(part);
      if (m == null) return null;
      final step = int.parse(m[4] ?? '1');
      final start = m[1] != null ? limit.min : int.parse(m[2]!);
      final end = m[3] != null ? int.parse(m[3]!) : (m[1] != null || m[4] != null ? limit.max : start);
      if (step == 0 || start < limit.min || end > limit.max || start > end) return null;
      for (var v = start; v <= end; v += step) {
        out.add(limit.max == 7 ? v % 7 : v);
      }
    }
    return out;
  }
}

class ScheduledTask {
  final String name;

  /// When it runs, as it was registered.
  final String expression;
  final FutureOr<void> Function() action;
  final bool withoutOverlapping;
  DateTime? lastRun;

  /// Why the scheduler can't run it: its expression can't be read. Else null.
  final String? problem;

  ScheduledTask({
    required this.name,
    required this.expression,
    required this.action,
    this.withoutOverlapping = false,
  }) : problem = CronExpression.problemOf(expression);

  /// Throws when the task has a [problem].
  late final CronExpression cron = CronExpression(expression);

  /// The next minute at which it is due, whether or not a scheduler runs. Null when that is never, or not in four years.
  DateTime? nextRun([DateTime? from]) => problem != null ? null : cron.next(from ?? DateTime.now());

  Map<String, dynamic> toMap() => {
        'name': name,
        'expression': expression,
        'withoutOverlapping': withoutOverlapping,
        'lastRun': lastRun?.toIso8601String(),
      };
}

class LynSchedule {
  static final List<ScheduledTask> _tasks = [];
  static final Set<String> _running = {};
  static final Map<String, HeldFile> _locks = {};
  static String? _lockDir;

  /// Where the locks are that keep a task from overlapping when the app names no folder: `lynd` and a built app set it. Null:
  /// they are in memory, for this process only.
  static String? defaultLockDirectory;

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
          final res = await Process.run(executable, args);
          if (res.exitCode != 0) throw StateError('$executable ended with status ${res.exitCode}: ${'${res.stderr}'.trim()}');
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

  /// Runs the tasks whose minute it is, and completes with the names of those that succeeded. See [lastErrors]. A task of
  /// which it can't tell whether it may run counts as failed; none of them keeps the others from running.
  static Future<List<String>> runDue([DateTime? now]) async {
    final dt = now ?? DateTime.now();
    final ran = <String>[];
    lastErrors.clear();
    for (final task in _tasks.toList()) {
      try {
        if (!task.cron.isDue(dt)) continue;
      } catch (e) {
        _failed(task, e);
        continue;
      }
      final result = await runNow(task, at: dt);
      if (result.status == 'ran') ran.add(task.name);
    }
    return ran;
  }

  static void _failed(ScheduledTask task, Object error, [StackTrace stack = StackTrace.empty]) {
    lastErrors[task.name] = error;
    ErrorLog.report('Scheduled task ${task.name}', error, stack);
  }

  /// Runs [task] once, whether or not it is due: `ran`, `failed` with the error, or `skipped` when it may not overlap and is
  /// running.
  static Future<({String status, double? durationMs, Object? error})> runNow(ScheduledTask task, {DateTime? at}) async {
    try {
      if (task.withoutOverlapping && !_acquireLock(task.name)) return (status: 'skipped', durationMs: null, error: null);
    } catch (e, st) {
      _failed(task, e, st); // (whether it is running can't be told)
      return (status: 'failed', durationMs: null, error: e);
    }
    final store = ActivityStore.keeping;
    final keys = ActivityStore.taskKeys([for (final t in _tasks) t.name]);
    final index = _tasks.indexWhere((t) => identical(t, task));
    final mark = index < 0 ? null : store?.runStarted(keys[index]);
    final watch = Stopwatch()..start();
    Object? error;
    try {
      await task.action();
      task.lastRun = at ?? DateTime.now();
    } catch (e, st) {
      error = e;
      _failed(task, e, st);
    }
    final ms = watch.elapsedMicroseconds / 1000;
    // (first the lock: who sees that the run has ended can start the next one)
    if (task.withoutOverlapping) _releaseLock(task.name);
    store?.runEnded(mark, durationMs: ms, error: error, tasks: keys);
    return (status: error == null ? 'ran' : 'failed', durationMs: ms, error: error);
  }

  static bool _acquireLock(String name) {
    if (_running.contains(name)) return false;
    final own = _lockDir;
    final dir = own ?? defaultLockDirectory;
    if (dir != null) {
      if (own == null) PrivateFiles.folder(dir);
      // The system ends the lock with the process, so one that was killed doesn't stop the task for good
      final lock = PrivateFiles.lock('$dir${Platform.pathSeparator}${sha256Hex(name)}.lock');
      if (lock.isBusy) return false;
      // (the folder the app chose has to work; without the other one the lock is in memory, as without a folder)
      if (lock.isMissing && own != null) throw StateError("The lock of the task can't be made in $own");
      if (lock.isHeld) _locks[name] = lock;
    }
    _running.add(name);
    return true;
  }

  static void _releaseLock(String name) {
    _running.remove(name);
    _locks.remove(name)?.release();
  }

  static void reset() {
    _tasks.clear();
    _running.clear();
    _locks.values.toList().forEach((lock) => lock.release());
    _locks.clear();
    defaultLockDirectory = null;
    stop();
  }
}
