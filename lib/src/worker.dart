/// The isolate that runs a compiled app for `lynd serve`: its inside ([runLynWorker], called by the generated `lyn_worker.dart`)
/// and the side of the process that holds the port ([WorkerHost]). Responses may stream, and requests run side by side.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'auth/session.dart';
import 'cli/app_tasks.dart';
import 'config/env.dart';
import 'core/error_log.dart';
import 'dev/activity_store.dart';
import 'dev/error_page.dart';
import 'dev/task_runs.dart';
import 'http/app.dart';
import 'http/request.dart';
import 'http/response.dart';
import 'runtime/browser_runtime.dart';
import 'schedule/schedule.dart';
import 'service/mesh.dart';

Future<void> runLynWorker(List<String> args, SendPort replyTo, LynApp Function(LynConfig) build) async {
  final options = jsonDecode(args[0]) as Map<String, dynamic>;
  if (options['distDir'] is String && (options['distDir'] as String).isNotEmpty) {
    BrowserRuntime.setDistDir(options['distDir'] as String);
  }
  (options['env'] as Map<String, dynamic>? ?? const {}).forEach((k, v) => Env.set(k, '$v'));
  final config = LynConfig.load(
    options['root'] as String,
    dev: options['dev'] as bool?,
    admin: options['admin'] as bool?,
    studio: options['studio'] as bool?,
  );
  if (options['service'] is String) Mesh.setSelfName(options['service'] as String);
  if (options['replayDir'] is String) ServiceAuth.preventReplay(FileReplayStore(options['replayDir'] as String));
  // Signed in people stay so when the app is compiled again
  if (config.dev) Session.useDirectory('${config.cacheDir}/sessions');
  final activity = options['activityDir'] as String? ?? config.cacheDir;
  ActivityStore.keepIn(activity);
  LynSchedule.defaultLockDirectory = '$activity/schedule';
  final program = options['program'] as List?;
  if (program != null) {
    // This is the dev server
    TaskRuns.program = program.cast<String>();
    TaskRuns.environment = {for (final MapEntry(:key, :value) in (options['env'] as Map<String, dynamic>? ?? const {}).entries) key: '$value'};
    if (config.studio) {
      ActivityStore(activity)..renew()..pruneMails();
      TaskRuns.tidy(activity);
    }
  }
  final app = build(config);
  final inbox = ReceivePort();
  replyTo.send(inbox.sendPort);
  await for (final msg in inbox) {
    if (msg is! Map) continue;
    if (msg['op'] == 'http') unawaited(_answer(app, msg));
    if (msg['op'] == 'task') {
      final reply = msg['reply'] as SendPort;
      unawaited(runAppTask(
        app,
        (msg['args'] as List).cast<String>(),
        out: (line) => reply.send(['out', line]),
        err: (line) => reply.send(['err', line]),
      ).then(reply.send));
    }
  }
}

Future<void> _answer(LynApp app, Map<dynamic, dynamic> msg) async {
  final reply = msg['reply'] as SendPort;
  try {
    final res = await app.handle(LynRequest(
      method: msg['method'] as String,
      rawUri: msg['rawUri'] as String,
      headers: Map<String, String>.from(msg['headers'] as Map),
      rawBody: msg['body'] as Uint8List,
      remoteAddr: msg['remoteAddr'] as String,
      isSecure: msg['isSecure'] as bool,
    ));
    final stream = res.stream;
    final stop = stream == null ? null : ReceivePort();
    reply.send({
      'status': res.status,
      'headers': res.headers,
      'setCookies': res.setCookies,
      'bodyBytes': res.bodyBytes,
      'stop': stop?.sendPort,
    });
    if (stream == null) return;
    final chunks = stream.listen(
      (chunk) => reply.send(Uint8List.fromList(chunk)),
      onError: (Object e) => ErrorLog.report('A streamed response', e),
      onDone: () {
        reply.send(null);
        stop!.close();
      },
    );
    stop!.listen((_) {
      chunks.cancel();
      stop.close();
    });
  } catch (e, st) {
    ErrorLog.report('${msg['method']} ${ErrorLog.clean(Uri.tryParse('${msg['rawUri']}')?.path ?? '')}', e, st);
    reply.send({'error': '$e', 'stack': '$st'});
  }
}

class WorkerHost {
  final Isolate _isolate;
  final SendPort _port;
  final ReceivePort _errors;
  final ReceivePort _exit;
  final Set<StreamController<List<int>>> _streams = {};
  final Set<ReceivePort> _waiting = {};
  final bool _dev;
  bool _gone = false;

  WorkerHost._(this._isolate, this._port, this._errors, this._exit, this._dev);

  /// Starts [entry]. Fails when it doesn't compile, and when the app's bootstrap throws.
  static Future<WorkerHost> start(Uri entry, {required Uri packageConfig, required Map<String, dynamic> options}) async {
    final ready = ReceivePort();
    final errors = ReceivePort();
    final exit = ReceivePort();
    try {
      final isolate = await Isolate.spawnUri(
        entry,
        [jsonEncode(options)],
        ready.sendPort,
        packageConfig: packageConfig,
        errorsAreFatal: false,
        onError: errors.sendPort,
        onExit: exit.sendPort,
      );
      final first = Completer<Object?>();
      void settle(Object? value) => first.isCompleted ? null : first.complete(value);
      WorkerHost? host;
      ready.listen(settle);
      exit.listen((_) {
        settle(const ['The app stopped while it was starting.', '']);
        host?._ended();
      });
      errors.listen((error) {
        if (!first.isCompleted) return settle(error);
        // An uncaught error of a timer or a future nobody awaited: the app goes on
        ErrorLog.report('Uncaught', '${(error as List)[0]}', StackTrace.fromString('${error[1]}'));
      });
      final value = await first.future;
      ready.close();
      if (value is SendPort) return host = WorkerHost._(isolate, value, errors, exit, options['dev'] == true);
      isolate.kill(priority: Isolate.immediate);
      throw WorkerStartException('${(value as List)[0]}', StackTrace.fromString('${value[1]}'));
    } catch (_) {
      ready.close();
      errors.close();
      exit.close();
      rethrow;
    }
  }

  bool get isGone => _gone;

  Future<LynResponse> handle(LynRequest req) async {
    final reply = ReceivePort();
    _waiting.add(reply);
    _port.send({
      'op': 'http',
      'reply': reply.sendPort,
      'method': req.method,
      'rawUri': req.rawUri,
      'headers': req.headers,
      'body': req.rawBody,
      'remoteAddr': req.remoteAddr,
      'isSecure': req.isSecure,
    });
    final messages = StreamIterator<dynamic>(reply);
    final res = await messages.moveNext() ? messages.current as Map : const {'error': 'The app was stopped'};
    if (res['error'] != null) {
      _close(reply);
      return DevErrorPage.render(StateError('${res['error']}'), StackTrace.fromString('${res['stack'] ?? ''}'), dev: _dev, request: req);
    }
    final stop = res['stop'] as SendPort?;
    if (stop == null) _close(reply);
    return LynResponse(
      status: res['status'] as int,
      headers: Map<String, String>.from(res['headers'] as Map),
      setCookies: (res['setCookies'] as List).cast<String>(),
      bodyBytes: res['bodyBytes'] as Uint8List,
      stream: stop == null ? null : _stream(messages, reply, stop),
    );
  }

  /// Runs a command in the app: see [runAppTask].
  Future<int> task(List<String> args, {required void Function(String) out, required void Function(String) err}) async {
    final reply = ReceivePort();
    _waiting.add(reply);
    _port.send({'op': 'task', 'reply': reply.sendPort, 'args': args});
    await for (final msg in reply) {
      if (msg is int) {
        _close(reply);
        return msg;
      }
      final line = (msg as List)[1] as String;
      msg[0] == 'out' ? out(line) : err(line);
    }
    return 1;
  }

  Stream<List<int>> _stream(StreamIterator<dynamic> messages, ReceivePort reply, SendPort stop) {
    late final StreamController<List<int>> out;
    out = StreamController<List<int>>(
      onListen: () async {
        while (await messages.moveNext() && messages.current != null && !out.isClosed) {
          out.add(messages.current as Uint8List);
        }
        _close(reply);
        _streams.remove(out);
        unawaited(out.close());
      },
      onCancel: () {
        stop.send(null);
        _close(reply);
        _streams.remove(out);
      },
    );
    _streams.add(out);
    return out.stream;
  }

  void _close(ReceivePort reply) {
    reply.close();
    _waiting.remove(reply);
  }

  void _ended() {
    _gone = true;
    for (final r in _waiting.toList()) {
      _close(r);
    }
    _errors.close();
    _exit.close();
  }

  /// Ends this worker: streams at once (browsers connect again, to the next one), requests in progress get [grace] to finish.
  Future<void> retire({Duration grace = Duration.zero}) async {
    for (final s in _streams.toList()) {
      unawaited(s.close());
    }
    final deadline = DateTime.now().add(grace);
    while (_waiting.length > _streams.length && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    _isolate.kill(priority: Isolate.immediate);
    _ended();
  }
}

class WorkerStartException implements Exception {
  final String message;
  final StackTrace stack;
  const WorkerStartException(this.message, this.stack);

  @override
  String toString() => message;
}
