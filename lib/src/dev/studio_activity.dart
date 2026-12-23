/// The Activity tab of Lyn Studio: what the app does when nobody looks at it. Events, scheduled tasks with Run now, and the
/// mails that it sent. Reading any of it makes and changes nothing of the app's.
library;

import '../config/env.dart';
import '../core/errors.dart';
import '../core/json_util.dart';
import '../core/private_files.dart';
import '../http/json_body.dart';
import '../live/live.dart';
import 'activity_store.dart';
import 'mask.dart';
import 'task_runs.dart';

class StudioActivity {
  final String root;
  final String cacheDir;

  StudioActivity(this.root, this.cacheDir);

  ActivityStore get store => ActivityStore(cacheDir);

  // ---- Live Hub ----

  static const int _payloadBytes = 64 * 1024;
  static const int _shownBytes = 8 * 1024;

  Future<Map<String, dynamic>> live() async {
    final transport = Live.transport;
    List<LiveEvent>? kept;
    String? error;
    try {
      kept = await Live.recent(1000);
    } catch (e) {
      error = Mask.error(e);
    }
    final followed = Live.followed;
    Map<String, dynamic> channel(String name) {
      final isPattern = Live.isPattern(name);
      final fits = isPattern ? Live.matcher(name) : (String c) => c == name;
      return {
        'name': name,
        'pattern': isPattern,
        'subscribers': [for (final f in followed.entries) if (fits(f.key)) f.value].fold(0, (a, b) => a + b),
      };
    }

    final newest = (kept ?? const <LiveEvent>[]).reversed;
    return {
      'transport': switch (transport) {
        null => 'memory',
        RedisLiveTransport() => 'redis',
        MercureLiveTransport() => 'mercure', // (it keeps none: those of this process are in memory too)
        _ => '${transport.runtimeType}'.replaceFirst(RegExp('<.*'), ''),
      },
      'scope': transport is RedisLiveTransport ? 'shared' : 'process',
      'history': 'all',
      'payloads': true,
      'error': error,
      'channels': {...Live.channels, for (final e in newest) e.channel, ...followed.keys}.take(200).map(channel).toList(),
      'events': kept == null
          ? null
          : [
              for (final e in newest.take(50))
                {
                  'id': e.id,
                  'channel': e.channel,
                  'event': null, // events have no names here
                  'payload': Mask.start(LynJson.encode(e.payload), _shownBytes).text,
                  'createdAt': e.at.millisecondsSinceEpoch ~/ 1000,
                },
            ],
    };
  }

  Future<Map<String, dynamic>> send(JsonBody body) async {
    final channel = body.text('channel').trim();
    final text = body.text('payload');
    if (channel.isEmpty) throw const RpcError('A channel is required', 400);
    if (Live.isPattern(channel)) throw RpcError('"${Mask.cut(channel, 100)}" stands for many channels: write the name of one', 422);
    if (Mask.start(text, _payloadBytes).isCut) throw const RpcError('"payload" is longer than 64 KiB', 422);
    await Live.publishNow(channel, _payload(text));
    return {'ok': true, 'registered': Live.isRegistered(channel)};
  }

  static Object? _payload(String text) {
    if (RegExp(r'^[ \t\r\n]*$').hasMatch(text)) return null;
    try {
      final value = LynJson.decode(text);
      LynJson.encode(value); // (1e400 is infinite, which can be read but not sent)
      return value;
    } catch (_) {
      throw const RpcError('"payload" isn\'t valid JSON', 422);
    }
  }

  // ---- Schedules ----

  Map<String, dynamic> schedules() => {'scope': 'shared', 'tasks': TaskRuns.list(PrivateFiles.folder(store.dir) ? store : null)};

  Future<Map<String, dynamic>> run(JsonBody body) async {
    final result = await TaskRuns.run(root, cacheDir, taskId(body.id()));
    return {
      'ok': result.status == 'ran' || result.status == 'running',
      'status': result.status,
      'durationMs': result.durationMs,
      'error': result.error,
    };
  }

  // ---- Sent Mail ----

  /// Whether mails are kept: never in production, where a second copy of them is something to steal.
  static bool get keepsMail => !Env.isProduction();

  Map<String, dynamic> mail() => {
        'scope': 'shared',
        'messages': [
          for (final MapEntry(key: id, value: m) in store.mails().entries)
            {'id': id, for (final k in const ['sentAt', 'to', 'recipients', 'subject', 'transport', 'status', 'error']) k: m[k]},
        ],
      };

  Map<String, dynamic> message(String id) {
    if (id.isEmpty) throw const RpcError('An id is required', 400);
    final m = store.mails()[id];
    if (m == null) throw const RpcError('This mail is no longer kept', 404);
    return {
      'id': id,
      for (final k in const [
        'sentAt', 'from', 'replyTo', 'to', 'cc', 'bcc', 'recipients', 'subject', 'transport', 'status', 'error', 'text', 'html', 'cut', 'headers', 'attachments', //
      ])
        k: m[k],
    };
  }

  Map<String, dynamic> clearMail() {
    store.clearMails();
    return {'ok': true};
  }
}
