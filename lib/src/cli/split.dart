/// `lynd serve --split`: the services of an app, each in processes of its own next to the web app. They end with it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class SplitServices {
  final Map<String, List<String>> addresses;
  final List<Process> _processes;

  SplitServices._(this.addresses, this._processes);

  /// Starts [replicas] processes of every service and completes when all of them answer.
  static Future<SplitServices> start({
    required Iterable<String> services,
    required int replicas,
    required String dir,
    required String key,
    required void Function(String) out,
    required void Function(String) err,
  }) async {
    final nodes = [for (final s in services) for (var i = 1; i <= replicas; i++) (s, replicas == 1 ? s : '$s $i')];
    // Held all at once, so each gets another one. A node that finds its port taken after all says so and ends
    final held = [for (final _ in nodes) await ServerSocket.bind(InternetAddress.loopbackIPv4, 0)];
    final ports = [for (final s in held) s.port];
    for (final s in held) {
      await s.close();
    }
    final addresses = <String, List<String>>{};
    for (final (i, (service, _)) in nodes.indexed) {
      addresses.putIfAbsent(service, () => []).add('http://127.0.0.1:${ports[i]}');
    }
    final processes = <Process>[];
    final split = SplitServices._(addresses, processes);
    final ready = <Future<void>>[];
    try {
      for (final (i, (service, label)) in nodes.indexed) {
        final p = await Process.start(_program.first, [
          ..._program.skip(1),
          'serve', '--dir', dir, '--port', '${ports[i]}', '--service', service, '--node', '$i', //
        ], environment: {
          'INTERNAL_SERVICE_KEY': key,
          'LYN_SPLIT_SERVICES': jsonEncode(addresses),
        });
        processes.add(p);
        final up = Completer<void>();
        ready.add(up.future);
        up.future.ignore();
        final here = 'http://127.0.0.1:${ports[i]}';
        Stream<String> lines(Stream<List<int>> s) => s.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter());
        lines(p.stdout).listen((line) {
          if (up.isCompleted) return out('[$label] $line');
          if (line.endsWith('running at $here')) up.complete();
        });
        lines(p.stderr).listen((line) => err('[$label] $line'));
        unawaited(p.exitCode.then((code) {
          if (!up.isCompleted) {
            up.completeError(StateError('The service $label did not start.'));
          } else if (!split._stopped) {
            err('[$label] The service has stopped (status $code). Its functions answer 503 until you start again.');
          }
        }));
      }
      await Future.wait(ready).timeout(const Duration(minutes: 2), onTimeout: () => throw StateError('The services take too long to start.'));
      return split;
    } catch (_) {
      split.stop();
      rethrow;
    }
  }

  bool _stopped = false;

  void stop() {
    _stopped = true;
    for (final p in _processes) {
      p.kill();
    }
  }

  /// In a node: ends the process when the web app is gone, however that ended. Its end of this pipe closes then.
  static void endWithParent() {
    stdin.listen((_) {}, onDone: () => exit(0), onError: (_) => exit(0));
  }

  /// This command again: the Dart VM with the script, or the compiled program.
  static List<String> get _program {
    final script = Platform.script.toFilePath();
    return RegExp(r'\.(dart|snapshot|dill|jit)$').hasMatch(script)
        ? [Platform.resolvedExecutable, ...Platform.executableArguments, script]
        : [Platform.resolvedExecutable];
  }
}
