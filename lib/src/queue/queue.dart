/// Durable Background Job Queue with live UI progress streaming (`jobProgress()`),
/// priority, delays, `uniqueKey` deduplication, exponential retries, and dead-letter recovery.
library;

import 'dart:async';
import 'dart:convert';
import '../core/crypto.dart';
import '../db/db.dart';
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

class _MemJob {
  final String id;
  final String name;
  final String queue;
  final Map<String, dynamic> payload;
  final int priority;
  final String? uniqueKey;
  final String? ownerId;
  int attempts;
  int maxAttempts;
  String status; // pending | running | completed | failed
  int availableAtMs;
  int progressPct = 0;
  String progressMsg = '';
  dynamic result;
  String? error;

  _MemJob({
    required this.id,
    required this.name,
    required this.queue,
    required this.payload,
    required this.priority,
    this.uniqueKey,
    this.ownerId,
    this.maxAttempts = 3,
    required this.availableAtMs,
  })  : attempts = 0,
        status = 'pending';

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
        'progress': progressPct,
        'message': progressMsg,
        'result': result,
        'error': error,
      };
}

class LynQueue {
  static const String jobsTable = '_lyn_jobs';
  static const String failedTable = '_lyn_failed_jobs';

  static final Map<String, JobHandler> _handlers = {};
  static final Map<String, _MemJob> _memJobs = {};
  static final Map<String, Map<String, dynamic>> _progressStore = {};
  static bool _tablesEnsured = false;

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
    if (!Db.hasConnection || _tablesEnsured) return;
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
      t.integer('progress').defaultValue(0);
      t.text('message').defaultValue('');
      t.text('result').nullable();
      t.text('error').nullable();
    });
    Schema.create(failedTable, (t) {
      t.id();
      t.string('job_id', 64).unique();
      t.string('queue', 64);
      t.string('name', 128);
      t.text('payload');
      t.text('error');
      t.timestamp('failed_at');
    });
    _tablesEnsured = true;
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
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final availMs = nowMs + (delaySeconds < 0 ? 0 : delaySeconds * 1000);

    // Deduplicate by uniqueKey while pending/running
    if (uniqueKey != null && uniqueKey.isNotEmpty) {
      for (final j in _memJobs.values) {
        if (j.uniqueKey == uniqueKey &&
            (j.status == 'pending' || j.status == 'running')) {
          return j.id;
        }
      }
      if (Db.hasConnection) {
        ensureTables();
        final existing = Db.table(jobsTable)
            .where('unique_key', uniqueKey)
            .whereIn('status', ['pending', 'running'])
            .first();
        if (existing != null) return existing['job_id'].toString();
      }
    }

    final id = 'job_${randomHex(10)}';
    final mj = _MemJob(
      id: id,
      name: name,
      queue: queue,
      payload: Map<String, dynamic>.from(payload),
      priority: priority,
      uniqueKey: uniqueKey,
      ownerId: ownerId,
      maxAttempts: maxAttempts,
      availableAtMs: availMs,
    );
    _memJobs[id] = mj;
    _progressStore[id] = {
      'id': id,
      'jobId': id,
      'name': name,
      'status': 'pending',
      'progress': 0,
      'message': 'Queued',
      'ownerId': ownerId,
      'result': null,
    };

    if (Db.hasConnection) {
      ensureTables();
      Db.table(jobsTable).insert({
        'job_id': id,
        'queue': queue,
        'name': name,
        'payload': jsonEncode(payload),
        'priority': priority,
        'unique_key': uniqueKey,
        'owner_id': ownerId,
        'status': 'pending',
        'attempts': 0,
        'max_attempts': maxAttempts,
        'available_at': availMs,
        'progress': 0,
        'message': 'Queued',
      });
    }
    return id;
  }

  static void updateProgress(
    String jobId,
    int percent, [
    String message = '',
    dynamic result,
  ]) {
    final pct = percent.clamp(0, 100);
    final mj = _memJobs[jobId];
    if (mj != null) {
      mj.progressPct = pct;
      mj.progressMsg = message;
      if (result != null) mj.result = result;
    }
    final state = {
      'id': jobId,
      'jobId': jobId,
      'name': mj?.name ?? _progressStore[jobId]?['name'] ?? 'job',
      'status': mj?.status ?? (pct >= 100 ? 'completed' : 'running'),
      'progress': pct,
      'message': message,
      'ownerId': mj?.ownerId ?? _progressStore[jobId]?['ownerId'],
      'result': result ?? _progressStore[jobId]?['result'],
    };
    _progressStore[jobId] = state;
    if (Db.hasConnection) {
      try {
        ensureTables();
        Db.table(jobsTable).where('job_id', jobId).update({
          'progress': pct,
          'message': message,
          if (result != null) 'result': jsonEncode(result),
        });
      } catch (_) {}
    }
    Live.publish('job:$jobId', state);
  }

  static Map<String, dynamic>? jobProgress(String jobId) {
    if (_progressStore.containsKey(jobId)) {
      return Map<String, dynamic>.from(_progressStore[jobId]!);
    }
    if (Db.hasConnection) {
      ensureTables();
      final row = Db.table(jobsTable).where('job_id', jobId).first();
      if (row != null) {
        return {
          'id': jobId,
          'status': row['status'],
          'progress': row['progress'],
          'message': row['message'],
          'ownerId': row['owner_id'],
          'result': row['result'] is String ? jsonDecode(row['result'] as String) : row['result'],
        };
      }
    }
    return null;
  }

  static bool isOwner(String jobId, dynamic userId) {
    if (userId == null) return false;
    final prog = jobProgress(jobId);
    if (prog == null) return false;
    return prog['ownerId']?.toString() == userId.toString();
  }

  static List<Map<String, dynamic>> recentProgress([int limit = 20]) {
    final list = _progressStore.values.map((m) => Map<String, dynamic>.from(m)).toList();
    return list.reversed.take(limit).toList();
  }

  /// Processes up to [maxJobs] due jobs on [queue] (or all queues if null).
  static Future<int> work({String? queue, int maxJobs = 50}) async {
    var processed = 0;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final due = _memJobs.values
        .where((j) =>
            j.status == 'pending' &&
            j.availableAtMs <= nowMs &&
            (queue == null || j.queue == queue))
        .toList()
      ..sort((a, b) => b.priority.compareTo(a.priority));

    for (final j in due) {
      if (processed >= maxJobs) break;
      final handler = _handlers[j.name];
      if (handler == null) continue;
      j.status = 'running';
      j.attempts++;
      if (Db.hasConnection) {
        try {
          ensureTables();
          Db.table(jobsTable).where('job_id', j.id).update({
            'status': 'running',
            'attempts': j.attempts,
          });
        } catch (_) {}
      }
      final ctx = JobContext(
        id: j.id,
        name: j.name,
        queue: j.queue,
        payload: j.payload,
        attempts: j.attempts,
        ownerId: j.ownerId,
      );
      try {
        final res = await handler(ctx);
        j.status = 'completed';
        j.progressPct = 100;
        if (res != null) j.result = res;
        final doneMsg = j.progressMsg.isNotEmpty ? j.progressMsg : 'Completed';
        updateProgress(j.id, 100, doneMsg, j.result);
        if (Db.hasConnection) {
          try {
            Db.table(jobsTable).where('job_id', j.id).update({
              'status': 'completed',
              'progress': 100,
              if (j.result != null) 'result': jsonEncode(j.result),
            });
          } catch (_) {}
        }
      } catch (e) {
        j.error = e.toString();
        if (j.attempts < j.maxAttempts) {
          final backoffSec = 1 << j.attempts;
          j.status = 'pending';
          j.availableAtMs = DateTime.now().millisecondsSinceEpoch + backoffSec * 1000;
          if (Db.hasConnection) {
            try {
              Db.table(jobsTable).where('job_id', j.id).update({
                'status': 'pending',
                'error': j.error,
                'available_at': j.availableAtMs,
              });
            } catch (_) {}
          }
        } else {
          j.status = 'failed';
          _progressStore[j.id] = {
            'id': j.id,
            'status': 'failed',
            'progress': j.progressPct,
            'message': j.error ?? 'Failed',
            'ownerId': j.ownerId,
          };
          if (Db.hasConnection) {
            try {
              Db.table(jobsTable).where('job_id', j.id).update({
                'status': 'failed',
                'error': j.error,
              });
              Db.table(failedTable).upsert({
                'job_id': j.id,
                'queue': j.queue,
                'name': j.name,
                'payload': jsonEncode(j.payload),
                'error': j.error ?? 'Failed',
                'failed_at': DateTime.now().toUtc().toIso8601String(),
              }, ['job_id']);
            } catch (_) {}
          }
        }
      }
      processed++;
    }
    return processed;
  }

  static Map<String, dynamic> stats() {
    var pending = 0;
    var running = 0;
    var completed = 0;
    var failed = 0;
    for (final j in _memJobs.values) {
      switch (j.status) {
        case 'pending':
          pending++;
        case 'running':
          running++;
        case 'completed':
          completed++;
        case 'failed':
          failed++;
      }
    }
    return {
      'pending': pending,
      'running': running,
      'completed': completed,
      'failed': failed,
      'total': _memJobs.length,
      'jobs': _memJobs.values.map((j) => j.toMap()).toList(),
    };
  }

  static List<Map<String, dynamic>> failed() => _memJobs.values
      .where((j) => j.status == 'failed')
      .map((j) => j.toMap())
      .toList();

  static bool retry(String jobId) {
    final j = _memJobs[jobId];
    if (j == null || j.status != 'failed') return false;
    j.status = 'pending';
    j.attempts = 0;
    j.error = null;
    j.availableAtMs = DateTime.now().millisecondsSinceEpoch;
    if (Db.hasConnection) {
      try {
        Db.table(jobsTable).where('job_id', jobId).update({
          'status': 'pending',
          'attempts': 0,
          'error': null,
          'available_at': j.availableAtMs,
        });
        Db.table(failedTable).where('job_id', jobId).delete();
      } catch (_) {}
    }
    return true;
  }

  static bool forget(String jobId) {
    final removed = _memJobs.remove(jobId) != null;
    _progressStore.remove(jobId);
    if (Db.hasConnection) {
      try {
        Db.table(jobsTable).where('job_id', jobId).delete();
        Db.table(failedTable).where('job_id', jobId).delete();
      } catch (_) {}
    }
    return removed;
  }

  static void reset() {
    _handlers.clear();
    _memJobs.clear();
    _progressStore.clear();
    _tablesEnsured = false;
  }
}
