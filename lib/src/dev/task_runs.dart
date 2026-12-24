/// Lyn Studio's Schedules page: the scheduled tasks with what is known of their runs, and Run now.
///
/// Run now starts `lynd schedule:run` for one task, a process of its own: the task runs as it does from the scheduler (nobody
/// is signed in, there is no request), one that calls `exit()` or crashes doesn't take the dev server along, and a long one
/// goes on when Studio has stopped waiting, or when the app was compiled again meanwhile.
///
/// What the two processes say to each other is in three files of the cache folder: `<run>.task` names the task, until the
/// process has read it (it can start more slowly than Studio waits); `<run>.wait` is there while Studio waits, and
/// `<run>.done` is how it ended.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import '../core/crypto.dart';
import '../core/errors.dart';
import '../core/json_util.dart';
import '../core/private_files.dart';
import '../schedule/schedule.dart';
import 'activity_store.dart';
import 'mask.dart';

/// What Run now answers. [status] is `ran`, `failed`, `skipped` or `running`.
typedef RunResult = ({String status, double? durationMs, String? error});

abstract final class TaskRuns {
  /// How long Studio waits for the end of a task.
  static Duration wait = const Duration(seconds: 30);

  /// The command that runs this app's tasks (`lynd schedule:run --dir=...`), and what its environment has besides this one's.
  /// `lynd serve` and a built app set it; without it, it is the `lynd` of this package, with the app's folder.
  static List<String>? program;
  static Map<String, String> environment = const {};

  static const String stillRunning = 'Not run: it is still running';

  /// The position and the name, so that the id of a task that was moved or renamed since finds nothing rather than another.
  static String id(int index, ScheduledTask task) => '$index:${task.name}';

  static ScheduledTask? find(String id) =>
      LynSchedule.list().indexed.where((t) => TaskRuns.id(t.$1, t.$2) == id).firstOrNull?.$2;

  /// The tasks, with the runs that [store] knows. Without one nobody noted them.
  static List<Map<String, dynamic>> list(ActivityStore? store) {
    final tasks = LynSchedule.list();
    final keys = ActivityStore.taskKeys([for (final t in tasks) t.name]);
    final runs = store?.runs();
    final now = DateTime.now();
    return [
      for (final (i, task) in tasks.indexed)
        {
          'id': id(i, task),
          'name': task.name,
          'description': null, // tasks have none here
          'expression': task.expression,
          'timezone': null, // the computer's local time
          'problem': task.problem == null ? null : Mask.message(task.problem!),
          'nextRun': switch (task.nextRun(now)) { null => null, final at => at.millisecondsSinceEpoch ~/ 1000 },
          'running': runs == null ? null : runs[keys[i]]?.running ?? false,
          'lastRun': runs?[keys[i]]?.last,
        },
    ];
  }

  static RunResult _failed(String error) => (status: 'failed', durationMs: null, error: error);

  /// The tasks whose process hasn't ended: a second one would find the first gone when the app takes longer to start than the
  /// task to run. (Behind this is the lock of [child], also for processes that this isolate didn't start.)
  static final Set<String> _started = {};

  /// Runs the task of [root]'s app and waits for its end, but not for ever.
  static Future<RunResult> run(String root, String cacheDir, String id) async {
    final task = '$root\n$id';
    if (!_started.add(task)) return (status: 'skipped', durationMs: null, error: stillRunning);
    try {
      return await _run(root, cacheDir, id, onEnd: () => _started.remove(task));
    } catch (_) {
      _started.remove(task);
      rethrow;
    }
  }

  static Future<RunResult> _run(String root, String cacheDir, String id, {required void Function() onEnd}) async {
    RunResult notStarted(String error) {
      onEnd();
      return _failed(error);
    }

    final dir = '$cacheDir/studio/now';
    if (!PrivateFiles.folder('$cacheDir/studio') || !PrivateFiles.folder(dir)) return notStarted('$dir can\'t be written to, so the task didn\'t run');
    tidy(cacheDir);
    final base = '$dir/$pid-${randomHex(12)}';
    final List<String> command;
    try {
      command = [...program ?? await _lynd(root), '--studio=$base'];
    } on StateError catch (e) {
      return notStarted(e.message);
    }
    if (!PrivateFiles.write('$base.wait', const []) || !PrivateFiles.write('$base.task', utf8.encode(LynJson.encode({'id': id})))) {
      return notStarted('$dir can\'t be written to, so the task didn\'t run');
    }
    final Process process;
    try {
      // What the task prints is for the server's log. It gets that itself, not through this isolate, which ends when the app
      // is compiled again. (Dart's own sockets and files aren't handed on)
      process = Platform.isWindows
          ? await Process.start(command.first, command.skip(1).toList(), environment: environment, mode: ProcessStartMode.inheritStdio)
          : await Process.start('/bin/sh', ['-c', r'exec "$@" </dev/null', 'sh', ...command], environment: environment, mode: ProcessStartMode.inheritStdio);
    } on ProcessException catch (e) {
      ['task', 'wait'].forEach((end) => PrivateFiles.delete('$base.$end'));
      return notStarted(Mask.message("${command.first} can't be started, so the task didn't run: ${e.message}"));
    }
    final ended = process.exitCode;
    // (one that ended without having read it won't any more)
    unawaited(ended.then((_) {
      PrivateFiles.delete('$base.task');
      onEnd();
    }));
    final code = await ended.then<int?>((code) => code).timeout(wait, onTimeout: () => null);
    PrivateFiles.delete('$base.wait');
    final done = _take('$base.done');
    if (done case {'status': final String status, 'durationMs': final num? ms, 'error': final String? error}) {
      return (status: status, durationMs: ms?.toDouble(), error: error);
    }
    if (code == null) return (status: 'running', durationMs: null, error: null);
    return _failed('The task ended its process (${code < 0 ? 'signal ${-code}' : 'exit code $code'})');
  }

  /// `lynd`, as this package has it, for an app that another program serves.
  static Future<List<String>> _lynd(String root) async {
    const why = 'Studio runs a task as `lynd schedule:run` does';
    if (!File('$root/lyn.json').existsSync()) throw StateError('$why, and that needs a lyn.json: there is none in $root');
    final library = await Isolate.resolvePackageUri(Uri.parse('package:lyn_dart/lyn_dart.dart'));
    final packages = await Isolate.packageConfig;
    final script = library == null || !library.isScheme('file') ? null : File.fromUri(library.resolve('../bin/lynd.dart'));
    if (script == null || !script.existsSync()) throw StateError('$why, and this program has no `lynd`: start the app with `lynd serve`');
    return [Platform.resolvedExecutable, if (packages != null) '--packages=${packages.toFilePath()}', script.path, 'schedule:run', '--dir=$root'];
  }

  static final _owner = RegExp(r'^(?:lyn-demo-|task)?(\d+)-');

  /// Removes what a server left that ended without tidying up: files of runs that nobody waits for, the compiled app of a task
  /// that called `exit()`, and component demos. A server does it when it starts, and before each run.
  static void tidy(String cacheDir) {
    void clean(String dir, {String start = ''}) {
      final List<FileSystemEntity> found;
      try {
        found = Directory(dir).listSync(followLinks: false);
      } on FileSystemException {
        return; // (there is none)
      }
      final now = DateTime.now();
      for (final e in found) {
        final name = e.path.split(RegExp(r'[/\\]')).last;
        if (!name.startsWith(start) || name.endsWith('.lock')) continue;
        final owner = int.tryParse(_owner.firstMatch(name)?[1] ?? '');
        final age = now.difference(FileStat.statSync(e.path).modified);
        // (what names a task is for a process that is starting; it reads the file first of all)
        final gone = owner != null && !PrivateFiles.isRunning(owner) && (!name.endsWith('.task') || age > const Duration(minutes: 1));
        if (!gone && (start.isNotEmpty || age < const Duration(days: 1))) continue;
        try {
          e.deleteSync(recursive: true);
        } on FileSystemException {
          // another process was faster, or the next one tries again
        }
      }
    }

    clean('$cacheDir/studio/now');
    clean('$cacheDir/gen', start: 'task');
    clean(Directory.systemTemp.path, start: 'lyn-demo-');
  }

  static Object? _take(String file) {
    try {
      final data = jsonDecode(File(file).readAsStringSync());
      PrivateFiles.delete(file);
      return data;
    } on FileSystemException {
      return null;
    }
  }

  // ---- In the process that runs the task ----

  /// The arguments of a command, with the task that this process is for when Studio started it. That is read before the app
  /// starts, which can take longer than Studio waits.
  static List<String> withTask(List<String> args) => switch (_base(args)) {
        null => args,
        final base => [...args, '--task=${switch (_take('$base.task')) { {'id': final String id} => id, _ => '' }}'],
      };

  static String? _base(List<String> args) => args.firstOrNull != 'schedule:run' ? null : _option(args, '--studio=');

  static String? _option(List<String> args, String start) => args.where((a) => a.startsWith(start)).firstOrNull?.substring(start.length);

  /// Runs the task that [withTask] added, after the app has registered it, and says how it ended: false when it failed. Null
  /// when the command isn't for one task.
  static Future<bool?> child(List<String> args) async {
    final base = _base(args);
    if (base == null) return null;
    final id = _option(args, '--task=') ?? '';
    final task = find(id);
    if (task == null) {
      answer(base, _failed('`lynd schedule:run` doesn\'t know this task: register it in the file that "bootstrap" in lyn.json names'));
      return false;
    }
    // One Run now of a task at a time, also of a task that may overlap: a second click is a mistake
    final lock = PrivateFiles.lock('${File(base).parent.path}/${sha256Hex(id)}.lock');
    if (!lock.isHeld) {
      answer(base, (status: 'skipped', durationMs: null, error: stillRunning));
      return true;
    }
    final result = await LynSchedule.runNow(task);
    lock.release();
    answer(base, (
      status: result.status,
      durationMs: result.durationMs == null ? null : double.parse(result.durationMs!.toStringAsFixed(2)),
      error: switch (result.status) { 'ran' => null, 'skipped' => stillRunning, _ => ActivityStore.reason(result.error) },
    ));
    return result.status != 'failed';
  }

  /// Says how it ended, if Studio still waits. (It takes the file `.wait` away before it looks for the last time, so either
  /// it finds the answer or this finds that nobody waits.)
  static void answer(String base, RunResult result) {
    if (!File('$base.wait').existsSync()) return;
    PrivateFiles.write('$base.done', utf8.encode(LynJson.encode({'status': result.status, 'durationMs': result.durationMs, 'error': result.error})));
    if (!File('$base.wait').existsSync()) PrivateFiles.delete('$base.done');
  }

  /// [answer] for an app that can't start, when Studio waits for one of its tasks.
  static void appFailed(List<String> args, Object why) {
    final base = _base(args);
    if (base != null) answer(base, _failed(Mask.message("The app doesn't start, so the task didn't run: $why")));
  }
}

/// The id of a task that `schedules/run` was given: 400 without one, 404 when no task has it.
String taskId(Object? id) {
  final text = '${id ?? ''}';
  if (text.isEmpty) throw const RpcError('An id is required', 400);
  if (TaskRuns.find(text) == null) throw const RpcError('No task has this id', 404);
  return text;
}
