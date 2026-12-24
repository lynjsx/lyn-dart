/// Run now, the scheduler's own runs and what is known of both. The task runs in a process of its own, as with `lynd serve`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/core/private_files.dart';
import 'package:lyn_dart/src/dev/activity_store.dart';
import 'package:lyn_dart/src/dev/task_runs.dart';
import 'harness.dart';
import 'served.dart';
import 'studio_fixture.dart';

/// Has a file locked for 0.2 s.
void _holdForAMoment((String, SendPort) what) {
  final held = PrivateFiles.lock(what.$1);
  what.$2.send(held.isHeld);
  sleep(const Duration(milliseconds: 200));
  held.release();
}

/// The tasks of the app, as the process that runs one of them has them. Each run adds a line to `<name>.txt`.
const _boot = r'''
import 'dart:async';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';

late String root;
void ran(String name) => File('$root/$name.txt').writeAsStringSync('ran\n', mode: FileMode.append, flush: true);

void bootstrap(LynApp app) {
  root = app.config.root;
  LynSchedule.call('tidy', '* * * * *', () {
    print('from the task');
    ran('tidy');
  });
  LynSchedule.call('tidy', '0 3 * * *', () => ran('second'));
  LynSchedule.call('throws', '0 3 * * *', () => throw StateError('no connection to mysql://app:S3cr/et@1@db.example/shop'));
  LynSchedule.call('says nothing', '0 3 * * *', () => throw '');
  LynSchedule.call('exits', '@daily', () => exit(3));
  LynSchedule.call('killed', '0 3 * * *', () async {
    if (File('$root/killed.txt').existsSync()) return;
    ran('killed');
    final left = await Process.start('/bin/sleep', ['60']);
    File('$root/left').writeAsStringSync('${left.pid}');
    Process.killPid(pid, ProcessSignal.sigkill);
    await Completer<void>().future;
  }, withoutOverlapping: true);
  LynSchedule.call('who', '0 3 * * *', () => File('$root/who').writeAsStringSync('${Auth.user()}'));
  LynSchedule.call('slow </b>', '0 3 * * *', () async {
    ran('slow');
    // (without its folder too: a test run that was stopped leaves no process behind)
    while (Directory(root).existsSync() && !File('$root/go').existsSync()) await Future<void>.delayed(const Duration(milliseconds: 20));
  }, withoutOverlapping: true);
  LynSchedule.call('odd', 'not a cron', () => ran('odd'));
  LynSchedule.call('never', '0 0 31 2 *', () => ran('never'));
  LynSchedule.call('clears', '0 3 * * *', () => Directory('$root/.lyn-cache').deleteSync(recursive: true));
}
''';

const _tasks = [
  ('tidy', '* * * * *'), ('tidy', '0 3 * * *'), ('throws', '0 3 * * *'), ('says nothing', '0 3 * * *'), ('exits', '@daily'), //
  ('killed', '0 3 * * *'), ('who', '0 3 * * *'), ('slow </b>', '0 3 * * *'), ('odd', 'not a cron'), ('never', '0 0 31 2 *'),
  ('clears', '0 3 * * *'),
];

/// The same tasks as Studio's process knows them, which never runs one.
void _register(LynApp app) {
  for (final (name, expression) in _tasks) {
    LynSchedule.call(name, expression, () => throw StateError('$name ran in the wrong process'));
  }
}

Future<void> _app(Future<void> Function(StudioApp app) body, {String boot = _boot}) => withStudio(
      (app) async {
        try {
          await body(app);
        } finally {
          app.write('go', ''); // a task that still waits ends
        }
      },
      database: false,
      config: const {'bootstrap': 'app/boot.dart'},
      files: {'app/boot.dart': boot, 'ui/pages/index.lynd': 'LynNode Home() => (<p>hi</p>);'},
      setUp: _register,
    );

Future<Map<String, dynamic>> _run(StudioApp app, String id) => app.post('schedules/run', {'id': id});

Future<Map<String, dynamic>> _task(StudioApp app, String id) async =>
    ((await app.get('schedules'))['tasks'] as List).cast<Map<String, dynamic>>().firstWhere((t) => t['id'] == id);

int _lines(StudioApp app, String file) => File(app.path(file)).existsSync() ? app.read(file).trim().split('\n').length : 0;

Future<void> _until(FutureOr<bool> Function() isSo, String what) async {
  for (final watch = Stopwatch()..start(); !await isSo();) {
    if (watch.elapsed > const Duration(seconds: 60)) throw TestFailure('Never: $what');
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
}

void registerStudioRunsTests() {
  group('Studio: Run now', () {
    test('What each task did, which one of two with a name ran, and that a second click doesn\'t run it twice', () => _app((app) async {
          final before = await _task(app, '0:tidy');
          expect([before['running'], before['lastRun'], before['problem'], before['description'], before['timezone']], [false, null, null, null, null]);
          final (both, second) = await ((_run(app, '0:tidy'), _run(app, '0:tidy')).wait, _run(app, '1:tidy')).wait;
          expect({both.$1['status'], both.$2['status']}, {'ran', 'skipped'});
          expect([both.$1, both.$2].firstWhere((r) => r['status'] == 'skipped'),
              {'ok': false, 'status': 'skipped', 'durationMs': null, 'error': 'Not run: it is still running'});
          expect([_lines(app, 'tidy.txt'), _lines(app, 'second.txt'), second['ok'], second['error']], [1, 1, true, null]);
          expectTrue(second['durationMs'] is num);
          final after = await _task(app, '0:tidy');
          expect([after['running'], after['lastRun']['status'], after['lastRun']['error']], [false, 'ran', null]);

          final (throws, silent, exits) = await (_run(app, '2:throws'), _run(app, '3:says nothing'), _run(app, '4:exits')).wait;
          expect([throws['ok'], throws['status'], throws['error']], [false, 'failed', 'no connection to mysql://••••••••@db.example/shop']);
          expect([silent['status'], silent['error']], ['failed', 'The task failed']);
          expect([exits['status'], exits['error'], exits['durationMs']], ['failed', 'The task ended its process (exit code 3)', null]);
          expect((await _task(app, '2:throws'))['lastRun']['error'], 'no connection to mysql://••••••••@db.example/shop');
          expect((await _task(app, '4:exits'))['lastRun'],
              {'startedAt': (await _task(app, '4:exits'))['lastRun']['startedAt'], 'status': 'failed', 'durationMs': null, 'error': "The task's process ended before it finished"});

          final (who, odd, never) = await (_run(app, '6:who'), _run(app, '8:odd'), _run(app, '9:never')).wait;
          expect([who['status'], odd['status'], never['status']], ['ran', 'ran', 'ran']);
          expect(app.read('who'), 'null');
          final bad = await _task(app, '8:odd');
          expect([bad['expression'], bad['nextRun'], bad['problem']], ['not a cron', null, 'Cron expression must have 5 fields: "not a cron"']);
          final feb = await _task(app, '9:never');
          expect([feb['nextRun'], feb['problem']], [null, null]);

          for (final (id, status, why) in [('', 400, 'An id is required'), ('9:tidy', 404, 'No task has this id'), ('tidy', 404, 'No task has this id')]) {
            expect(await app.refused('schedules/run', {'id': id}, status), why);
          }
          expect(Directory(app.path('.lyn-cache/studio/now')).listSync().where((f) => !f.path.endsWith('.lock')).length, 0, 'files of the runs');
        }));

    if (!Platform.isWindows) {
      test('A task whose process is killed can run again, though a program that it started goes on', () => _app((app) async {
            final killed = await _run(app, '5:killed');
            final left = int.parse(app.read('left'));
            try {
              expect([killed['status'], killed['error']], ['failed', 'The task ended its process (signal 9)']);
              final task = await _task(app, '5:killed');
              expect([task['running'], task['lastRun']['error']], [false, "The task's process ended before it finished"]);
              expect((await _run(app, '5:killed'))['status'], 'ran');
              expectTrue(Process.killPid(left), 'the program goes on');
            } finally {
              Process.killPid(left);
            }
          }));
    }

    test('The task\'s own process: it answers when the lock is free again, so that the next click runs it', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_now_');
      try {
        final others = <String>[];
        Future<(bool?, Object?)> run(String name, String id) async {
          File('${dir.path}/$name.wait').writeAsStringSync('');
          final ok = await TaskRuns.child(['schedule:run', '--studio=${dir.path}/$name', '--task=$id']);
          return (ok, jsonDecode(File('${dir.path}/$name.done').readAsStringSync()));
        }

        LynSchedule.call('a', '* * * * *', () async => others.add('${(await run('inner', '0:a')).$2}'));
        LynSchedule.call('bad', '* * * * *', () => throw StateError('no'));
        for (final name in ['first', 'second']) {
          final (ok, answer) = await run(name, '0:a');
          expect([ok, (answer as Map)['status'], answer['error']], [true, 'ran', null], name);
        }
        expect(others, List.filled(2, '{status: skipped, durationMs: null, error: Not run: it is still running}'));
        for (final name in ['third', 'fourth']) {
          expect(await run(name, '1:bad').then((r) => [r.$1, (r.$2 as Map)['status']]), [false, 'failed'], name);
        }
        expect(await TaskRuns.child(['schedule:run']), null);
      } finally {
        LynSchedule.reset();
        dir.deleteSync(recursive: true);
      }
    });

    test('Studio stops waiting before the app has even started: the task runs, once, and isn\'t started again meanwhile', () => _app((app) async {
          TaskRuns.wait = const Duration(milliseconds: 50);
          expect(await _run(app, '7:slow </b>'), {'ok': true, 'status': 'running', 'durationMs': null, 'error': null});
          expect(_lines(app, 'slow.txt'), 0);
          expect((await _run(app, '7:slow </b>'))['status'], 'skipped');
          await _until(() => _lines(app, 'slow.txt') == 1, 'the task started');
          expect((await _task(app, '7:slow </b>'))['running'], true);
          // Another server of the app doesn't know that this one started it
          TaskRuns.wait = const Duration(seconds: 60);
          final other = await _again(app.dir);
          expect([other.status, other.error], ['skipped', 'Not run: it is still running']);
          app.write('go', '');
          await _until(() async => (await _task(app, '7:slow </b>'))['running'] == false, 'the task ended');
          expect([_lines(app, 'slow.txt'), (await _task(app, '7:slow </b>'))['lastRun']['status']], [1, 'ran']);
          await _until(() async => (await _run(app, '7:slow </b>'))['status'] == 'ran', 'it may run again');
          expect(_lines(app, 'slow.txt'), 2);
          expect(Directory(app.path('.lyn-cache/studio/now')).listSync().where((f) => !f.path.endsWith('.lock')).length, 0, 'files of the runs');
        }));

    test('A task that clears the cache folder: how it ended is gone with it, and that is no error of Studio', () => _app((app) async {
          for (var i = 0; i < 2; i++) {
            expect(await _run(app, '10:clears'), {'ok': false, 'status': 'failed', 'durationMs': null, 'error': 'The task ended its process (exit code 0)'});
          }
          expect((await _task(app, '10:clears'))['running'], false);
          expect((await _run(app, '0:tidy'))['status'], 'ran');
        }));

    test('An app that doesn\'t start, one that doesn\'t know the task, a command that isn\'t there, no lyn.json, a folder that can\'t be written to', () async {
      await _app(boot: "import 'package:lyn_dart/lyn_dart.dart';\nvoid bootstrap(LynApp app) => throw StateError('redis://:S3cr/et@1@cache.example is down');", (app) async {
        final broken = await _run(app, '0:tidy');
        expect(broken['status'], 'failed');
        expectContains(broken['error'] as String, 'The app doesn\'t start, so the task didn\'t run: ');
        expectContains(broken['error'] as String, 'redis://••••••••@cache.example is down');
        app.write('app/boot.dart', "import 'package:lyn_dart/lyn_dart.dart';\nvoid bootstrap(LynApp app) {}");
        expectContains((await _run(app, '0:tidy'))['error'] as String, "doesn't know this task");
        TaskRuns.program = ['/nowhere/lynd'];
        final missing = await _run(app, '0:tidy');
        expect(missing['status'], 'failed');
        TaskRuns.program = null;
        File(app.path('lyn.json')).deleteSync();
        expectContains((await _run(app, '0:tidy'))['error'] as String, 'needs a lyn.json: there is none in ');
        final now = Directory(app.path('.lyn-cache/studio/now'))..deleteSync(recursive: true);
        File(now.path).writeAsStringSync('');
        expectContains((await _run(app, '0:tidy'))['error'] as String, "can't be written to, so the task didn't run");
      });
    });
  });

  group('Studio: runs of the scheduler', () {
    Future<void> tasks(Future<void> Function(StudioApp app, ActivityStore store) body, void Function() register) => withStudio((app) async {
          final store = ActivityStore(app.path('.lyn-cache'))..renew();
          ActivityStore.keepIn(app.path('.lyn-cache'));
          await body(app, store);
        }, database: false, setUp: (_) => register());

    test('One bad task doesn\'t keep the others from running, and what is known of each is kept for the next server', () async {
      final ran = <String>[];
      await tasks((app, store) async {
        await LynSchedule.runDue(DateTime(2026, 12, 23, 3, 0));
        expect(ran, ['good', 'again']);
        expect(LynSchedule.lastErrors.keys.toSet(), {'odd', 'bad'});
        final list = ((await app.get('schedules'))['tasks'] as List).cast<Map<String, dynamic>>();
        expect([for (final t in list) (t['lastRun'] as Map?)?['status']], [null, 'failed', 'ran', null, 'ran']);
        expect(list[1]['lastRun']['error'], 'password=••••••••, no');
        expect(ActivityStore(app.path('.lyn-cache')).runs().length, 3);
      }, () {
        LynSchedule.call('odd', '61 * * * *', () => ran.add('odd'));
        LynSchedule.call('bad', '0 3 * * *', () => throw Exception('password=hunter2, no'));
        LynSchedule.call('good', '0 3 * * *', () => ran.add('good'));
        LynSchedule.call('later', '0 4 * * *', () => ran.add('later'));
        LynSchedule.call('again', '0 3 * * *', () => ran.add('again'));
      });
    });

    test('The last run stays with its task when others are added, moved or taken away', () async {
      await tasks((app, store) async {
        await LynSchedule.runNow(LynSchedule.list().first);
        LynSchedule.reset();
        LynSchedule.call('new', '* * * * *', () {});
        LynSchedule.call('a', '* * * * *', () {});
        LynSchedule.call('a', '* * * * *', () {});
        final list = ((await app.get('schedules'))['tasks'] as List).cast<Map<String, dynamic>>();
        expect([for (final t in list) (t['lastRun'] as Map?)?['status']], [null, 'ran', null]);
        LynSchedule.reset();
        LynSchedule.call('new', '* * * * *', () {});
        await LynSchedule.runNow(LynSchedule.list().first);
        expect(store.runs().length, 1, 'the one of the task that is gone is forgotten');
      }, () => LynSchedule.call('a', '* * * * *', () {}));
    });

    test('What is written in the files by others is no reason to fail', () => tasks((app, store) async {
          await LynSchedule.runNow(LynSchedule.list().first);
          final key = ActivityStore.taskKeys(['a']).single;
          for (final text in ['', 'no', '[]', '{"$key": 1}', '{"$key": {"at": "x", "status": "ran", "durationMs": null, "error": null}}', '{"$key": {"at": "1700000000000000-ab", "status": "odd", "durationMs": 1, "error": null}}']) {
            app.write('.lyn-cache/studio/schedule.json', text);
            expect((await _task(app, '0:a'))['lastRun'], null, text);
          }
          // A mark that nobody holds is of a process that is gone, an empty one is about to be locked, others aren't ours
          app.write('.lyn-cache/studio/runs/1700000000000000-0000000a-$key.run', '1');
          app.write('.lyn-cache/studio/runs/1800000000000000-0000000a-$key.run', '');
          app.write('.lyn-cache/studio/runs/notes.run', '1');
          expect((await _task(app, '0:a'))['lastRun'],
              {'startedAt': 1700000000, 'status': 'failed', 'durationMs': null, 'error': "The task's process ended before it finished"});
          File(app.path('.lyn-cache/studio/schedule.json')).deleteSync();
          await LynSchedule.runNow(LynSchedule.list().first);
          expect((await _task(app, '0:a'))['lastRun']['status'], 'ran');
          expectFalse(File(app.path('.lyn-cache/studio/runs/1700000000000000-0000000a-$key.run')).existsSync());
        }, () => LynSchedule.call('a', '* * * * *', () {})));

    test('A run that ends while another process has the list for a moment is noted all the same', () => tasks((app, store) async {
          final path = app.path('.lyn-cache/studio/schedule.lock'), key = ActivityStore.taskKeys(['a']).single;
          final run = store.runStarted(key);
          final messages = ReceivePort();
          await Isolate.spawn(_holdForAMoment, (path, messages.sendPort));
          expect(await messages.first, true, 'it is locked');
          store.runEnded(run, durationMs: 1, tasks: [key]);
          expect(store.runs()[key]?.last?['status'], 'ran');
        }, () => LynSchedule.call('a', '* * * * *', () {})));

    test('A folder that can\'t be used costs the task nothing', () => tasks((app, store) async {
          app.write('.lyn-cache/studio/runs', 'a file');
          expect((await LynSchedule.runNow(LynSchedule.list().first)).status, 'ran');
          File(app.path('.lyn-cache/studio/runs')).deleteSync();
          final held = PrivateFiles.lock(app.path('.lyn-cache/studio/schedule.lock'));
          final watch = Stopwatch()..start();
          expect((await LynSchedule.runNow(LynSchedule.list().first)).status, 'ran');
          expectTrue(watch.elapsedMilliseconds < 5000, 'it isn\'t held up');
          held.release();
          Directory(app.path('.lyn-cache/studio')).deleteSync(recursive: true);
          app.write('.lyn-cache/studio', 'a file');
          expect((await LynSchedule.runNow(LynSchedule.list().first)).status, 'ran');
          final task = await _task(app, '0:a');
          expect([task['running'], task['lastRun']], [null, null], 'it can\'t be known');
        }, () => LynSchedule.call('a', '* * * * *', () {})));
  });

  group('Scheduler', () {
    test('Expressions: every part is read when it is registered, and the next time is one at which it is due', () {
      final from = DateTime(2026, 12, 23, 10, 30, 20);
      for (final (text, next) in [
        ('* * * * *', DateTime(2026, 12, 23, 10, 31)), ('30 10 * * *', DateTime(2026, 12, 24, 10, 30)), ('@hourly', DateTime(2026, 12, 23, 11)), //
        ('0 0 29 2 *', DateTime(2028, 2, 29)), ('0 12 * * 7', DateTime(2026, 12, 27, 12)), ('0 12 * * 0', DateTime(2026, 12, 27, 12)), //
        ('*/20 8-9,23 * * *', DateTime(2026, 12, 23, 23)), ('5/25 * * * *', DateTime(2026, 12, 23, 10, 55)), ('@yearly', DateTime(2027)), //
        ('@monthly', DateTime(2027)), ('@weekly', DateTime(2026, 12, 27)), ('@midnight', DateTime(2026, 12, 24)), ('0 0 31 2 *', null), ('0 0 31 4,6,9,11 *', null),
      ]) {
        final cron = CronExpression(text);
        expect(cron.next(from), next, text);
        if (next != null) expectTrue(cron.isDue(next), text);
      }
      expect(CronExpression('0 0 29 2 *').next(DateTime.utc(2025, 3)), DateTime.utc(2028, 2, 29));
      for (final text in ['', 'not a cron', '60 * * * *', '* 24 * * *', '* * 0 * *', '* * * 13 *', '* * * * 8', '*/0 * * * *', '5-3 * * * *', '1,,2 * * * *', 'x * * * *', '-1 * * * *', '@often', '* * * * * *']) {
        expectTrue(CronExpression.problemOf(text) != null, text);
        expectThrows<ArgumentError>(() => CronExpression(text), text);
      }
    });

    test('A command that ends with another status than 0 has failed, with what it said', () async {
      if (Platform.isWindows) return;
      try {
        final bad = LynSchedule.command('/bin/sh', ['-c', 'echo sorry >&2; exit 4'], '* * * * *');
        final result = await LynSchedule.runNow(bad);
        expect([result.status, '${result.error}'], ['failed', 'Bad state: /bin/sh ended with status 4: sorry']);
        expect((await LynSchedule.runNow(LynSchedule.command('/bin/sh', ['-c', 'exit 0'], '* * * * *'))).status, 'ran');
      } finally {
        LynSchedule.reset();
      }
    });

    test('A task that may not overlap: once at a time in this process and another; a folder that can\'t be used is a failure when the app chose it', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_locks_');
      try {
        var runs = 0;
        final go = Completer<void>();
        final task = LynSchedule.call('one', '* * * * *', () {
          runs++;
          return go.future;
        }, withoutOverlapping: true);
        LynSchedule.setLockDirectory('${dir.path}/locks');
        final first = LynSchedule.runNow(task);
        expect((await LynSchedule.runNow(task)).status, 'skipped');
        expectTrue(await _isBusy('${dir.path}/locks'), 'other processes see it');
        go.complete();
        expect([(await first).status, runs], ['ran', 1]);
        expectFalse(await _isBusy('${dir.path}/locks'));
        expect((await LynSchedule.runNow(task)).status, 'ran');
        Directory('${dir.path}/locks').deleteSync(recursive: true);
        File('${dir.path}/locks').writeAsStringSync('');
        final failed = await LynSchedule.runNow(task);
        expect([failed.status, runs], ['failed', 2]);
        expectContains('${failed.error}', "The lock of the task can't be made in");
        LynSchedule.setLockDirectory(null);
        LynSchedule.defaultLockDirectory = '${dir.path}/locks'; // (nobody chose that one)
        expect((await LynSchedule.runNow(task)).status, 'ran');
      } finally {
        LynSchedule.setLockDirectory(null);
        LynSchedule.reset();
        dir.deleteSync(recursive: true);
      }
    });

    test('the next run is the first minute at which it is due, also in the nights when the clocks change', () async {
      for (final (zone, nights) in [
        ('Europe/Berlin', ['2026-03-28 23:00', '2026-10-24 23:00']), ('America/New_York', ['2026-03-07 23:00', '2026-10-31 23:00']), //
        ('Australia/Lord_Howe', ['2026-04-04 23:00', '2026-10-03 23:00']), ('America/Santiago', ['2026-04-04 21:00', '2026-09-05 22:00']), ('Asia/Singapore', ['2026-05-01 23:00']),
        ('America/Havana', ['2026-03-07 22:00', '2026-10-31 23:00']),
      ]) {
        final res = await Process.run(Platform.resolvedExecutable, ['test/next_run.dart', ...nights], environment: {'TZ': zone});
        expect('${res.stdout}${res.stderr}'.trim(), '${nights.length * 9 * 22} compared', zone);
      }
      final watch = Stopwatch()..start();
      expect(CronExpression('0 0 31 2 *').next(DateTime.utc(2026)), null);
      expect(CronExpression('0 0 29 2 *').next(DateTime.utc(2026)), DateTime.utc(2028, 2, 29));
      expect(CronExpression('* * * * *').next(DateTime.utc(2026, 1, 1, 0, 0)), DateTime.utc(2026, 1, 1, 0, 1), 'after, not at');
      expectTrue(watch.elapsedMilliseconds < 1000);
    });

    test('who sees that a run has ended can start the next one: the lock goes first', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_order_');
      try {
        ActivityStore('${dir.path}/c').renew();
        ActivityStore.keepIn('${dir.path}/c');
        LynSchedule.setLockDirectory('${dir.path}/l');
        for (final (status, work) in [('ran', () {}), ('failed', () => throw StateError('no'))]) {
          LynSchedule.reset();
          final task = LynSchedule.call('report', '@daily', work, withoutOverlapping: true);
          final states = <(bool, bool)>{};
          var watching = true;
          bool isFree() {
            final lock = PrivateFiles.lock(Directory('${dir.path}/l').listSync().single.path, create: false)..release();
            return lock.isHeld;
          }

          // (its end is noted by moving a file into its place)
          final result = await IOOverrides.runZoned(() => LynSchedule.runNow(task), createFile: (path) {
            final file = Zone.root.run(() => File(path));
            if (watching && path.endsWith('schedule.json')) {
              watching = false;
              states.add((ActivityStore('${dir.path}/c').runs().values.single.running, isFree()));
            }
            return file;
          });
          expect([result.status, states], [status, {(true, true)}]);
          expect(ActivityStore('${dir.path}/c').runs().values.single.last?['status'], status);
        }
      } finally {
        ActivityStore.keepIn(null);
        LynSchedule.setLockDirectory(null);
        LynSchedule.reset();
        dir.deleteSync(recursive: true);
      }
    });

    test('an answer that nobody waits for any more is not left behind', () {
      final dir = Directory.systemTemp.createTempSync('lyn_answer_');
      try {
        final wait = File('${dir.path}/r.wait')..writeAsStringSync('');
        var looked = 0;
        const result = (status: 'ran', durationMs: 1.0, error: null);
        // Studio stops waiting between the two looks of the task's process
        IOOverrides.runZoned(() => TaskRuns.answer('${dir.path}/r', result), createFile: (path) {
          if (path.endsWith('.wait') && ++looked == 2) Zone.root.run(wait.deleteSync);
          return Zone.root.run(() => File(path));
        });
        expect([looked, dir.listSync().length], [2, 0]);
        TaskRuns.answer('${dir.path}/r', result);
        expect(dir.listSync(), const <Object>[]);
        wait.writeAsStringSync('');
        TaskRuns.answer('${dir.path}/r', result);
        expect(File('${dir.path}/r.done').existsSync(), true);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('a server that starts, and each run, tidies up first', () async {
      final ended = await Process.start(Platform.resolvedExecutable, ['--version']);
      await ended.exitCode;
      await _app((app) async {
        final stale = File(app.path('.lyn-cache/studio/now/${ended.pid}-a.done'))..createSync(recursive: true);
        expect((await _run(app, '0:tidy'))['status'], 'ran');
        expect(stale.existsSync(), false);
        final gen = Directory(app.path('.lyn-cache/gen/task${ended.pid}-1'))..createSync(recursive: true);
        stale.createSync(recursive: true);
        final served = await Served.start(Directory(app.dir), await freePort());
        try {
          await served.until('running at');
          await _until(() => !stale.existsSync() && !gen.existsSync(), 'the files are gone');
        } finally {
          await served.stop();
        }
        // An app that serves itself does it too
        stale.createSync(recursive: true);
        final server = await app.app.listen(port: 0);
        expect(stale.existsSync(), false);
        await server.close(force: true);
      });
    });

    test('what a server left that died goes when the next one starts; what one that runs has there stays', () async {
      final ended = await Process.start(Platform.resolvedExecutable, ['--version']);
      await ended.exitCode;
      final dir = Directory.systemTemp.createTempSync('lyn_left_');
      try {
        final (gone, here) = (ended.pid, pid);
        final temp = Directory.systemTemp.path;
        final now = '${dir.path}/studio/now';
        for (final file in ['$now/$gone-a.wait', '$now/$gone-a.done', '$now/$gone-b.task', '$now/$gone-c.task', '$now/$here-a.wait', '$now/x.lock', '$now/old.wait', '$now/new.wait']) {
          File(file)
            ..createSync(recursive: true)
            ..setLastModifiedSync(file.contains(RegExp('$gone-c|old')) ? DateTime.now().subtract(Duration(days: file.contains('old') ? 2 : 0, minutes: 2)) : DateTime.now());
        }
        for (final folder in ['${dir.path}/gen/task$gone-1', '${dir.path}/gen/task$here-1', '${dir.path}/gen/b1', '$temp/lyn-demo-$gone-x', '$temp/lyn-demo-$here-x', '$temp/other-$gone-x']) {
          File('$folder/tmp/a').createSync(recursive: true);
        }
        TaskRuns.tidy(dir.path);
        List<String> names(String folder) => [for (final e in Directory(folder).listSync()) e.path.split('/').last]..sort();
        expect(names(now), ['$gone-b.task', '$here-a.wait', 'new.wait', 'x.lock']..sort());
        expect(names('${dir.path}/gen'), ['b1', 'task$here-1']);
        expect([for (final n in names(temp)) if (n.contains(RegExp('-($gone|$here)-x'))) n], ['lyn-demo-$here-x', 'other-$gone-x']);
        Directory('$temp/lyn-demo-$here-x').deleteSync(recursive: true);
        Directory('$temp/other-$gone-x').deleteSync(recursive: true);
        TaskRuns.tidy('${dir.path}/none'); // (nothing there is nothing to do)
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}

/// Run now in another server of the same app.
Future<RunResult> _again(String dir) => Isolate.run(() {
      TaskRuns.wait = const Duration(seconds: 60);
      return TaskRuns.run(dir, '$dir/.lyn-cache', '7:slow </b>');
    });

/// Whether somebody holds a lock in this folder, asked from elsewhere.
Future<bool> _isBusy(String dir) => Isolate.run(() => Directory(dir).listSync().any((f) {
      final lock = PrivateFiles.lock(f.path, create: false)..release();
      return lock.isBusy;
    }));
