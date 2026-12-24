# Jobs and Schedules

## Background jobs

A job runs after the answer has been sent, so the visitor doesn't wait. Register the jobs and run the queue in the bootstrap file:

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  LynQueue.register('export', (job) async {
    final year = job.payload['year'];
    job.progress(10, 'Reading $year');
    await Future.delayed(const Duration(seconds: 1));
    job.progress(80, 'Writing');
    await Future.delayed(const Duration(seconds: 1));
    return {'rows': 120};
  });
  Live.allow('job:*', (request) => true); // see "Who may watch"
  LynQueue.start();
}
```

```dart
// ui/pages/exports.lynd
String startExport(int year) => dispatch('export', {'year': year}, uniqueKey: 'export:$year');

LynNode Exports() {
  return (<button onClick={() { navigate('/exports/' + startExport(2026)); }}>Export 2026</button>);
}

@Route('/exports/{id}')
LynNode ExportStatus(String id) {
  var job = live('job:$id', jobProgress(id) ?? <String, dynamic>{});
  return (
    <main>
      <progress max="100" value={toInt(get(job, 'progress'))}></progress>
      <p>{get(job, 'status')}</p>
      <p>{get(job, 'message')}</p>
      <p>{get(job, 'status') == 'completed' ? 'Rows: ' + str(get(get(job, 'result'), 'rows')) : ''}</p>
    </main>
  );
}
```

`LynQueue.start()` looks for due jobs every second in the app's own process. `LynQueue.work()` runs those that are due now.

**With a database, jobs outlive the process.** They are rows in the table `_lyn_jobs`: one that waited when the app stopped runs after the next
start, and several processes can work on them, each job in one. A job that was running when its process stopped runs again after two minutes
(`LynQueue.leaseSeconds`), so write handlers that can run twice. Without a database jobs are kept in memory.

### In a process of their own

Heavy jobs are better run beside the web app. Leave `LynQueue.start()` out, and run in the app's folder:

```bash
lynd queue:work --watch          # goes on until you stop it; --queue mail for one queue only
lynd queue:work                  # runs what is due, then ends
# Processed 2 job(s).
```

`lynd queue:status` and `queue:failed` print the jobs as JSON, `queue:retry <id>` runs a failed one again. A
[built app](building-and-deploying.md#commands-in-the-binary) can do the same. A process leaves jobs that it has no handler for to the others.

### Dispatching

`dispatch(name, payload)` in `.lynd` files, `LynQueue.dispatch(name, payload)` elsewhere. It returns the job's id.

| Option | Meaning |
| --- | --- |
| `queue: 'mail'` | A named queue. `LynQueue.work(queue: 'mail')` runs only that one |
| `priority: 10` | Higher first |
| `delaySeconds: 60` | Not before then |
| `uniqueKey: 'export:2026'` | While such a job waits or runs, returns its id instead of adding another |
| `maxAttempts: 5`, `ownerId: '7'` | Only with `LynQueue.dispatch`. The default is 3 attempts |

The payload is a map of JSON values. `LynQueue.work(maxJobs: 50)` runs the jobs that are due, one after another, and returns how many. Dart
code shares one thread: a job that computes for seconds without `await` holds up every request.

### Failures

A job that throws is tried again after 2 seconds, then 4. After the last attempt its status is `failed`, which is written to the terminal and told
to the pages that watch it. `LynQueue.failed()` lists those, `LynQueue.retry(id)` runs one again, and `LynQueue.forget(id)` drops it.

The page gets `The job failed` as `message`, because the text of an exception can hold a path or SQL: that is in the terminal and in [Studio](studio.md). Throw
`RpcError('The file has no rows')` for a message that the visitor should see.

### Progress

`job.progress(percent, message)` stores the progress and sends it to the channel `job:<id>`. `jobProgress(id)` is a map with `status`
(`pending`, `running`, `completed`, `failed`), `progress`, `message`, `result` (what the handler returned, as JSON) and `ownerId`, or `null` for an
unknown job.

In `live('job:$id', jobProgress(id) ?? <String, dynamic>{})` keep the last part: without it the page tries to call `jobProgress` on the
server and fails.

### Who may watch

The example lets anyone who knows an id watch. Ids are random, but results may be private. Give the job an owner and check it:

```dart
LynQueue.registerJobGuard((jobId, ownerId) => ownerId != null && ownerId == '${Auth.user()?['id']}');
final id = LynQueue.dispatch('export', {'year': 2026}, ownerId: '${Auth.user()?['id']}');
print(id);
```

In the page, `LynQueue.isOwner(id, userId)` answers the same question.

## Schedules

```dart
// app/schedule.dart
import 'package:lyn_dart/lyn_dart.dart';

void startSchedule() {
  LynSchedule.call('prune-events', '0 * * * *', () => Live.prune(3600));
  LynSchedule.call('daily-report', '30 8 * * 1-5', () async {
    await Mailer.send(MailMessage()..from('a@example.com')..to('b@example.com')..subject('Report')..text('…'));
  }, withoutOverlapping: true);
  LynSchedule.job('export', '@daily', payload: {'year': 2026});
  LynSchedule.start();
}
```

Call `startSchedule()` from the bootstrap file. `LynSchedule.start()` runs the due tasks at the start of every minute in the app's own process.

Or leave it out, and run the tasks beside the web app:

```bash
lynd schedule:work               # goes on, and runs each task at its minute
lynd schedule:list               # shows the tasks
```

The system's cron can do it too:

```text
* * * * * cd /srv/shop && ./server schedule:run
```

| Expression | When |
| --- | --- |
| `*/15 * * * *` | Every 15 minutes |
| `30 8 * * 1-5` | 8:30 on weekdays |
| `0 0 1 * *` or `@monthly` | Midnight on the first of the month |
| `@hourly`, `@daily`, `@weekly`, `@yearly` | |

The fields are minute, hour, day of the month, month and weekday (0 and 7 are Sunday), with lists (`1,15`), ranges (`1-5`) and steps
(`*/10`). Names like `mon` aren't known. When both the day of the month and the weekday are given, both must match, unlike in cron. Times
are the server's local time.

Tasks of the same minute run one after another. One that throws doesn't keep the others from running: the error is written to the terminal and
kept in `LynSchedule.lastErrors`, and `lynd schedule:run` ends with status 1. `withoutOverlapping: true` skips a task that is still running. It
counts between the processes of one app on one machine: their locks are in `.lyn-cache/schedule`, or in the folder of
`LynSchedule.setLockDirectory('/srv/shop/locks')`. A process that was killed leaves no lock behind, and a lock that can't be opened fails the task instead
of running it.

An expression that can't be read fails its task each time the schedule runs, and no other: `lynd schedule:list` and [Studio](studio.md#schedules) say what is
wrong with it.

`LynSchedule.call(name, expression, function)` runs a function, `job(name, expression)` dispatches a job, and
`command('pg_dump', ['shop'], expression)` starts a program, and fails when that ends with another status than 0.

With several processes of the app, each one runs the schedule. Start it in one only: `lynd schedule:work`, once.

## Events inside the app

`LynEvents` lets one part of the app react to another:

```dart
LynEvents.on('order.paid', (order) => print('Send a receipt for ${order['id']}'));
await LynEvents.emit('order.paid', {'id': 7});
```

Listeners run in order, in the same request; an exception in one stops the rest. `once` listens for one event, `off` removes a listener.
