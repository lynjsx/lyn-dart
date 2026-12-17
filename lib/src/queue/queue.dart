/// Background jobs with live progress (`jobProgress()`), priority, delays, `uniqueKey`, retries and a list of failures.
///
/// With a database the table of jobs is the queue: jobs outlive the process, and several processes can work on them. Without
/// one they are kept in memory.
library;

import 'dart:async';
import 'dart:convert';
import '../config/env.dart';
import '../core/crypto.dart';
import '../core/error_log.dart';
import '../core/errors.dart';
import '../db/db.dart';
import '../db/query.dart';
import '../db/schema.dart';
import '../live/live.dart';
import '../runtime/lyn_base.dart';

typedef JobHandler = FutureOr<dynamic> Function(JobContext job);

class JobContext {
  final String id;
  final String name;
  final String queue;
  final Map<String, dynamic> payload;
  final int attempts;
  final String? ownerId;

  const JobContext({
    required this.id,
    required this.name,
    required this.queue,
    required this.payload,
    required this.attempts,
    this.ownerId,
  });

  /// Updates job progress (0..100%) and publishes live update to `job:<id>`.
  void progress(int percent, [String message = '', dynamic result]) {
    LynQueue.updateProgress(id, percent, message, result);
  }
}

class _Job {
  final String id;
  final String name;
  final String queue;
  final Map<String, dynamic> payload;
  final int priority;
  final String? uniqueKey;
  final String? ownerId;
  int attempts;
  final int maxAttempts;
  String status; // pending | running | completed | failed
  int availableAt;
  int claimedAt;
  int progress;
  String message;
  dynamic result;
  String? error;

  _Job({
    required this.id,
    required this.name,
    required this.queue,
    required this.payload,
    this.priority = 0,
    this.uniqueKey,
    this.ownerId,
    this.attempts = 0,
    this.maxAttempts = 3,
    this.status = 'pending',
    required this.availableAt,
    this.claimedAt = 0,
    this.progress = 0,
    this.message = 'Queued',
    this.result,
    this.error,
  });

  factory _Job.fromRow(Map<String, dynamic> r) => _Job(
        id: r['job_id'] as String,
        name: r['name'] as String,
        queue: r['queue'] as String,
        payload: Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map),
        priority: (r['priority'] as num).toInt(),
        uniqueKey: r['unique_key'] as String?,
        ownerId: r['owner_id'] as String?,
        attempts: (r['attempts'] as num).toInt(),
        maxAttempts: (r['max_attempts'] as num).toInt(),
        status: r['status'] as String,
        availableAt: (r['available_at'] as num).toInt(),
        claimedAt: (r['claimed_at'] as num?)?.toInt() ?? 0,
        progress: (r['progress'] as num).toInt(),
        message: r['message'] as String? ?? '',
        result: r['result'] == null ? null : jsonDecode(r['result'] as String),
        error: r['error'] as String?,
      );

  Map<String, dynamic> toRow() => {
        'job_id': id,
        'queue': queue,
        'name': name,
        'payload': jsonEncode(payload),
        'priority': priority,
        'unique_key': uniqueKey,
        'owner_id': ownerId,
        'status': status,
        'attempts': attempts,
        'max_attempts': maxAttempts,
        'available_at': availableAt,
        'claimed_at': claimedAt,
        'progress': progress,
        'message': message,
        'result': result == null ? null : jsonEncode(result),
        'error': error,
      };

  bool get isActive => status == 'pending' || status == 'running';

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'queue': queue,
        'payload': payload,
        'priority': priority,
        'uniqueKey': uniqueKey,
        'ownerId': ownerId,
        'attempts': attempts,
        'maxAttempts': maxAttempts,
        'status': status,
        'progress': progress,
        'message': message,
        'result': result,
        'error': error,
        'availableAt': availableAt,
      };

  /// What pages may know. The text of an error can hold a path, SQL or a password: production keeps it, unless it was meant
  /// for the visitor (an [RpcError]).
  Map<String, dynamic> toProgress() => {
        'id': id,
        'jobId': id,
        'name': name,
        'status': status,
        'progress': progress,
        'message': message,
        'ownerId': ownerId,
        'result': result,
        if (status == 'failed') 'error': message,
      };
}

abstract class _JobStore {
  void insert(_Job job);
  _Job? find(String id);
  _Job? findActive(String uniqueKey);

  /// Takes the next job that is due, for one of [names], so that nobody else gets it.
  _Job? claim(Iterable<String> names, String? queue, int now, int stale);
  void save(_Job job);
  void remove(String id);
  List<_Job> list({String? status, int limit = 200});
  Map<String, int> counts();
}

class _MemoryJobs implements _JobStore {
  final Map<String, _Job> jobs = {};

  @override
  void insert(_Job job) => jobs[job.id] = job;
  @override
  _Job? find(String id) => jobs[id];
  @override
  _Job? findActive(String key) => jobs.values.where((j) => j.uniqueKey == key && j.isActive).firstOrNull;
  @override
  void save(_Job job) {}
  @override
  void remove(String id) => jobs.remove(id);

  @override
  _Job? claim(Iterable<String> names, String? queue, int now, int stale) {
    final due = jobs.values
        .where((j) => j.status == 'pending' && j.availableAt <= now && names.contains(j.name) && (queue == null || j.queue == queue));
    if (due.isEmpty) return null;
    return due.reduce((a, b) => b.priority > a.priority ? b : a)
      ..status = 'running'
      ..attempts += 1;
  }

  @override
  List<_Job> list({String? status, int limit = 200}) =>
      jobs.values.toList().reversed.where((j) => status == null || j.status == status).take(limit).toList();

  @override
  Map<String, int> counts() {
    final out = <String, int>{};
    for (final j in jobs.values) {
      out[j.status] = (out[j.status] ?? 0) + 1;
    }
    return out;
  }
}

class _DatabaseJobs implements _JobStore {
  const _DatabaseJobs();

  Query get _table => Db.table(LynQueue.jobsTable);

  @override
  void insert(_Job job) => _table.insert(job.toRow());
  @override
  _Job? find(String id) => _one(_table.where('job_id', '=', id));
  @override
  _Job? findActive(String key) => _one(_table.where('unique_key', '=', key).whereIn('status', ['pending', 'running']));
  @override
  void save(_Job job) => _table.where('job_id', '=', job.id).update(job.toRow()..remove('job_id'));

  @override
  void remove(String id) {
    _table.where('job_id', '=', id).delete();
    Db.table(LynQueue.failedTable).where('job_id', '=', id).delete();
  }

  _Job? _one(Query q) {
    final row = q.first();
    return row == null ? null : _Job.fromRow(row);
  }

  @override
  _Job? claim(Iterable<String> names, String? queue, int now, int stale) {
    if (names.isEmpty) return null;
    return Db.transaction(() {
      Query due() {
        final q = _table.whereIn('name', names.toList());
        return queue == null ? q : q.where('queue', '=', queue);
      }

      // One whose process stopped in the middle is due again
      for (final gone in due().where('status', '=', 'running').where('claimed_at', '<', stale).get()) {
        final job = _Job.fromRow(gone);
        job.status = job.attempts < job.maxAttempts ? 'pending' : 'failed';
        job.error = 'The process stopped while the job ran.';
        if (job.status == 'failed') job.message = 'The job failed';
        save(job);
      }
      final job = _one(due().where('status', '=', 'pending').where('available_at', '<=', now).orderBy('priority', 'DESC').orderBy('id'));
      if (job == null) return null;
      save(job
        ..status = 'running'
        ..attempts += 1
        ..claimedAt = now);
      return job;
    }, immediate: true);
  }

  @override
  List<_Job> list({String? status, int limit = 200}) {
    final q = _table.orderBy('id', 'DESC').limit(limit);
    return (status == null ? q : q.where('status', '=', status)).get().map(_Job.fromRow).toList();
  }

  @override
  Map<String, int> counts() => {
        for (final r in Db.select('SELECT status, COUNT(*) AS n FROM ${LynQueue.jobsTable} GROUP BY status')) r['status'] as String: r['n'] as int,
      };
}

class LynQueue {
  static const String jobsTable = '_lyn_jobs';
  static const String failedTable = '_lyn_failed_jobs';

  /// A running job whose process gave no sign of life for this long is taken for stopped, and runs again.
  static int leaseSeconds = 120;

  static final Map<String, JobHandler> _handlers = {};
  static _MemoryJobs _memory = _MemoryJobs();
  static DbConnection? _ready; // the connection whose tables are there

  /// What this process has told live pages about a job last, to notice what another process did to it.
  static final Map<String, String> _told = {};

  static _JobStore get _store {
    if (!Db.hasConnection) return _memory;
    ensureTables();
    return const _DatabaseJobs();
  }

  static void wireHooks() {
    LynRuntimeHooks.dispatchFn = (name, payload,
            {String queue = 'default',
            int priority = 0,
            int delaySeconds = 0,
            String? uniqueKey}) =>
        dispatch(
          name,
          payload,
          queue: queue,
          priority: priority,
          delaySeconds: delaySeconds,
          uniqueKey: uniqueKey,
        );
    LynRuntimeHooks.jobProgressFn = (id) => jobProgress(id);
    Live.beforePoll = _tellLive;
  }

  /// Registers a Live channel guard allowing only the job's owner (or admin predicate) to watch `job:{id}` (H-19).
  static void registerJobGuard(bool Function(String jobId, String? ownerId) allow) {
    Live.channel('job:{id}', (ch, params, req) {
      final jid = params['id'] ?? '';
      final prog = jobProgress(jid);
      final owner = prog?['ownerId']?.toString();
      return allow(jid, owner) == true;
    });
  }

  static void register(String name, JobHandler handler) {
    _handlers[name] = handler;
    wireHooks();
  }

  static void ensureTables() {
    if (!Db.hasConnection || identical(_ready, Db.connection())) return;
    Schema.create(jobsTable, (t) {
      t.id();
      t.string('job_id', 64).unique();
      t.string('queue', 64).index();
      t.string('name', 128);
      t.text('payload');
      t.integer('priority').defaultValue(0);
      t.string('unique_key', 190).nullable();
      t.string('owner_id', 128).nullable();
      t.string('status', 32).defaultValue('pending');
      t.integer('attempts').defaultValue(0);
      t.integer('max_attempts').defaultValue(3);
      t.bigInteger('available_at').defaultValue(0);
      t.bigInteger('claimed_at').defaultValue(0);
      t.integer('progress').defaultValue(0);
      t.text('message').defaultValue('');
      t.text('result').nullable();
      t.text('error').nullable();
    });
    // (tables made before 0.9 have no claimed_at)
    if (!Schema.columns(jobsTable).any((c) => c['name'] == 'claimed_at')) {
      Db.execute('ALTER TABLE $jobsTable ADD COLUMN claimed_at BIGINT NOT NULL DEFAULT 0');
    }
    Schema.create(failedTable, (t) {
      t.id();
      t.string('job_id', 64).unique();
      t.string('queue', 64);
      t.string('name', 128);
      t.text('payload');
      t.text('error');
      t.timestamp('failed_at');
    });
    _ready = Db.connection();
  }

  static String dispatch(
    String name,
    Map<String, dynamic> payload, {
    String queue = 'default',
    int priority = 0,
    int delaySeconds = 0,
    int maxAttempts = 3,
    String? uniqueKey,
    String? ownerId,
  }) {
    wireHooks();
    final key = uniqueKey == null || uniqueKey.isEmpty ? null : uniqueKey;
    final store = _store;
    String add() {
      final same = key == null ? null : store.findActive(key);
      if (same != null) return same.id;
      final id = 'job_${randomHex(10)}';
      store.insert(_Job(
        id: id,
        name: name,
        queue: queue,
        payload: Map<String, dynamic>.from(payload),
        priority: priority,
        uniqueKey: key,
        ownerId: ownerId,
        maxAttempts: maxAttempts,
        availableAt: _now + (delaySeconds < 0 ? 0 : delaySeconds * 1000),
      ));
      return id;
    }

    return key == null || store is _MemoryJobs ? add() : Db.transaction(add, immediate: true);
  }

  static int get _now => DateTime.now().millisecondsSinceEpoch;

  static void updateProgress(
    String jobId,
    int percent, [
    String message = '',
    dynamic result,
  ]) {
    final store = _store;
    final job = store.find(jobId);
    if (job == null) return;
    store.save(job
      ..progress = percent.clamp(0, 100)
      ..message = message
      ..claimedAt = _now
      ..result = result ?? job.result);
    _tell(job);
  }

  static void _tell(_Job job) {
    final state = job.toProgress();
    _told[job.id] = jsonEncode(state);
    Live.publish('job:${job.id}', state);
  }

  /// Before a page is told what happened on `job:<id>`: what another process, such as `lynd queue:work`, did to the job.
  static void _tellLive(String channel) {
    if (!channel.startsWith('job:') || !Db.hasConnection) return;
    final job = _store.find(channel.substring(4));
    if (job != null && _told[job.id] != jsonEncode(job.toProgress())) _tell(job);
  }

  static Map<String, dynamic>? jobProgress(String jobId) {
    final state = _store.find(jobId)?.toProgress();
    if (state != null) _told.putIfAbsent(jobId, () => jsonEncode(state));
    return state;
  }

  static bool isOwner(String jobId, dynamic userId) {
    if (userId == null) return false;
    final prog = jobProgress(jobId);
    if (prog == null) return false;
    return prog['ownerId']?.toString() == userId.toString();
  }

  static List<Map<String, dynamic>> recentProgress([int limit = 20]) =>
      _store.list(limit: limit).map((j) => j.toProgress()).toList();

  /// Runs up to [maxJobs] due jobs on [queue] (or all queues if null), one after another, the most urgent first. Jobs that this
  /// process has no handler for are left to another one.
  static Future<int> work({String? queue, int maxJobs = 50}) async {
    var processed = 0;
    while (processed < maxJobs) {
      await Db.whenIdle();
      final now = _now;
      final job = _store.claim(_handlers.keys, queue, now, now - leaseSeconds * 1000);
      if (job == null) break;
      processed++;
      await _run(job);
    }
    return processed;
  }

  static Future<void> _run(_Job claimed) async {
    _tell(claimed);
    // A sign of life, so a long job isn't taken for one whose process stopped
    final beat = Timer.periodic(Duration(seconds: (leaseSeconds / 4).ceil()), (_) {
      try {
        final job = _store.find(claimed.id);
        if (job != null && job.status == 'running') _store.save(job..claimedAt = _now);
      } on DatabaseBusyException {
        // the next one will do
      }
    });
    Object? failure;
    StackTrace trace = StackTrace.empty;
    dynamic result;
    try {
      result = await _handlers[claimed.name]!(JobContext(
        id: claimed.id,
        name: claimed.name,
        queue: claimed.queue,
        payload: claimed.payload,
        attempts: claimed.attempts,
        ownerId: claimed.ownerId,
      ));
      jsonEncode(result); // (a result that isn't JSON is the handler's mistake)
    } catch (e, st) {
      failure = e;
      trace = st;
    } finally {
      beat.cancel();
    }

    await Db.whenIdle();
    final store = _store;
    final job = store.find(claimed.id);
    if (job == null) return; // forgotten meanwhile
    if (failure == null) {
      job
        ..status = 'completed'
        ..progress = 100
        ..error = null
        ..result = result ?? job.result
        ..message = job.message.isEmpty || job.message == 'Queued' ? 'Completed' : job.message;
    } else if (job.attempts < job.maxAttempts) {
      job
        ..status = 'pending'
        ..error = '$failure'
        ..availableAt = _now + (1 << job.attempts) * 1000;
    } else {
      job
        ..status = 'failed'
        ..error = '$failure'
        ..message = failure is RpcError ? failure.message : (Env.isProduction() ? 'The job failed' : '$failure');
      if (store is _DatabaseJobs) {
        Db.table(failedTable).upsert({
          'job_id': job.id,
          'queue': job.queue,
          'name': job.name,
          'payload': jsonEncode(job.payload),
          'error': job.error,
          'failed_at': DateTime.now().toUtc().toIso8601String(),
        }, ['job_id']);
      }
      ErrorLog.report('Job ${job.name} (${job.id}), attempt ${job.attempts} and the last', failure, trace);
    }
    store.save(job);
    _tell(job);
  }

  static Timer? _working;

  /// Works on the queue in this process, looking for jobs at every [interval], until [stop].
  static void start({Duration interval = const Duration(seconds: 1), String? queue}) {
    stop();
    var busy = false;
    _working = Timer.periodic(interval, (_) async {
      if (busy) return;
      busy = true;
      try {
        await work(queue: queue);
      } catch (e, st) {
        ErrorLog.report('The queue', e, st);
      } finally {
        busy = false;
      }
    });
  }

  static void stop() {
    _working?.cancel();
    _working = null;
  }

  static Map<String, dynamic> stats() {
    final counts = _store.counts();
    return {
      for (final status in const ['pending', 'running', 'completed', 'failed']) status: counts[status] ?? 0,
      'total': counts.values.fold(0, (a, b) => a + b),
      'jobs': _store.list().map((j) => j.toMap()).toList(),
    };
  }

  static List<Map<String, dynamic>> failed() => _store.list(status: 'failed').map((j) => j.toMap()).toList();

  static bool retry(String jobId) {
    final store = _store;
    final job = store.find(jobId);
    if (job == null || job.status != 'failed') return false;
    store.save(job
      ..status = 'pending'
      ..attempts = 0
      ..error = null
      ..message = 'Queued'
      ..availableAt = _now);
    if (store is _DatabaseJobs) Db.table(failedTable).where('job_id', '=', jobId).delete();
    _tell(job);
    return true;
  }

  static bool forget(String jobId) {
    final store = _store;
    final found = store.find(jobId) != null;
    store.remove(jobId);
    _told.remove(jobId);
    return found;
  }

  static void reset() {
    stop();
    _handlers.clear();
    _memory = _MemoryJobs();
    _told.clear();
    _ready = null;
  }
}
