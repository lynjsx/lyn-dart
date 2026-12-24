/// Commands that need the app itself: its database, jobs, tasks and migrations. `lynd` runs them in the app's worker, and a
/// built app can run them with its own arguments.
library;

import 'dart:async';
import 'dart:convert';
import '../core/error_log.dart';
import '../db/schema.dart';
import '../dev/mask.dart';
import '../dev/task_runs.dart';
import '../http/app.dart';
import '../live/live.dart';
import '../queue/queue.dart';
import '../schedule/schedule.dart';

/// Runs one command, such as `['queue:work', '--watch']`, and completes with its exit status.
Future<int> runAppTask(LynApp app, List<String> args, {required void Function(String line) out, required void Function(String line) err}) async {
  final status = await _run(app, args, out: out, err: err);
  await Live.flush(); // (the process ends now)
  return status;
}

Future<int> _run(LynApp app, List<String> args, {required void Function(String line) out, required void Function(String line) err}) async {
  if (args.isEmpty) {
    err('Name a command: ${appTasks.join(', ')}');
    return 1;
  }
  final rest = args.sublist(1);
  String? option(String name) {
    for (var i = 0; i < rest.length; i++) {
      if (rest[i] == name && i + 1 < rest.length) return rest[i + 1];
      if (rest[i].startsWith('$name=')) return rest[i].substring(name.length + 1);
    }
    return null;
  }

  const pretty = JsonEncoder.withIndent('  ');
  try {
    switch (args.first) {
      case 'queue:work':
        LynQueue.stop(); // (the bootstrap file may have started it)
        final queue = option('--queue');
        if (!rest.contains('--watch')) {
          out('Processed ${await LynQueue.work(queue: queue)} job(s).');
          return 0;
        }
        out('Working on the queue. Stop with Ctrl+C.');
        for (var isFirst = true;; isFirst = false) {
          var n = 0;
          try {
            n = await LynQueue.work(queue: queue);
          } catch (e, st) {
            // A database that is away for a moment doesn't end the worker; one that was never there does
            if (isFirst) rethrow;
            ErrorLog.report('The queue', e, st);
          }
          if (n > 0) out('Processed $n job(s).');
          if (n == 0) await Future<void>.delayed(const Duration(seconds: 1));
        }
      case 'queue:status':
        out(pretty.convert(LynQueue.stats()));
      case 'queue:failed':
        final failed = LynQueue.failed();
        out(failed.isEmpty ? 'No failed jobs.' : pretty.convert(failed));
      case 'queue:retry':
        if (rest.isEmpty || rest.first.startsWith('--')) {
          err('Usage: queue:retry <job id>');
          return 1;
        }
        final found = LynQueue.retry(rest.first);
        found ? out('${rest.first} waits to run again.') : err('There is no failed job ${rest.first}.');
        return found ? 0 : 1;
      case 'schedule:list':
        for (final t in LynSchedule.list()) {
          out('${t.expression.padRight(16)} ${t.name}${t.problem == null ? '' : '  (never: ${t.problem})'}');
        }
        if (LynSchedule.list().isEmpty) out('No scheduled tasks.');
      case 'schedule:run':
        LynSchedule.stop(); // (the bootstrap file may have started it)
        final one = await TaskRuns.child(args);
        if (one != null) return one ? 0 : 1;
        final ran = await LynSchedule.runDue();
        out('Ran ${ran.length} task(s)${ran.isEmpty ? '' : ': ${ran.join(', ')}'}');
        return LynSchedule.lastErrors.isEmpty ? 0 : 1;
      case 'schedule:work':
        LynSchedule.stop(); // (the bootstrap file may have started it)
        out('Running the scheduled tasks at their minutes. Stop with Ctrl+C.');
        while (true) {
          final now = DateTime.now();
          await Future<void>.delayed(Duration(seconds: 60 - now.second, milliseconds: 20 - now.millisecond));
          // Side by side: a long task doesn't make the next minute late
          unawaited(LynSchedule.runDue().then((ran) {
            if (ran.isNotEmpty) out('Ran ${ran.join(', ')}');
          }));
        }
      case 'migrate':
        final ran = Migrator(app.migrations).run();
        out(ran.isEmpty ? 'Nothing to migrate.' : ran.map((n) => 'Migrated $n').join('\n'));
      case 'migrate:rollback':
        final undone = Migrator(app.migrations).rollback();
        out(undone.isEmpty ? 'Nothing to roll back.' : undone.map((n) => 'Rolled back $n').join('\n'));
      case 'migrate:status':
        for (final m in Migrator(app.migrations).status()) {
          out('${m['applied'] == true ? 'applied' : 'pending'}  ${m['name']}');
        }
        if (app.migrations.isEmpty) out('No migrations.');
      default:
        err('Unknown command "${args.first}". There are: ${appTasks.join(', ')}');
        return 1;
    }
    return 0;
  } catch (e) {
    err(Mask.secrets('${args.first} failed: $e'));
    return 1;
  }
}

const appTasks = {
  'queue:work', 'queue:status', 'queue:failed', 'queue:retry', 'schedule:list', 'schedule:run', 'schedule:work', //
  'migrate', 'migrate:status', 'migrate:rollback',
};
