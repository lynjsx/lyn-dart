/// `lynd` for tool/coverage.sh: runs the command given, and writes the lines of lib/ that ran, in the form of the package
/// `coverage`, to a file in the folder LYN_COVERAGE_DIR. When it ends by itself or by SIGTERM: then also the lines of the
/// app's isolate that runs at that moment.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'package:lyn_dart/src/cli/cli.dart';

Future<void> main(List<String> args) async {
  final stop = ProcessSignal.sigterm.watch().listen((_) async {
    await _write();
    Process.killPid(pid, ProcessSignal.sigkill);
  });
  exitCode = await LynCli.run(args);
  await _write();
  await stop.cancel();
}

Future<void>? _written;
Future<void> _write() => _written ??= _report().timeout(const Duration(seconds: 20)).catchError((Object e) {
      stderr.writeln('coverage: the lines of this command are missing: $e');
    });

Future<void> _report() async {
  final uri = (await Service.controlWebServer(enable: true, silenceOutput: true)).serverUri!;
  final socket = await WebSocket.connect('${uri.replace(scheme: 'ws')}ws');
  final waiting = <String, Completer<Map<String, dynamic>>>{};
  socket.listen((message) {
    final answer = jsonDecode(message as String) as Map<String, dynamic>;
    waiting.remove(answer['id'])?.complete((answer['result'] as Map?)?.cast() ?? const {});
  });
  Future<Map<String, dynamic>> ask(String method, [Map<String, Object> params = const {}]) {
    final id = '${waiting.length}-$method-${params['isolateId']}';
    final answer = waiting[id] = Completer();
    socket.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params}));
    return answer.future;
  }

  final coverage = <Map<String, Object>>[];
  for (final isolate in ((await ask('getVM'))['isolates'] as List).cast<Map<String, dynamic>>()) {
    final report = await ask('getSourceReport', {
      'isolateId': isolate['id'] as String,
      'reports': ['Coverage'],
      'reportLines': true,
      'libraryFilters': ['package:lyn_dart/'],
    });
    final scripts = (report['scripts'] as List? ?? const []).cast<Map<String, dynamic>>();
    final lines = <String, Set<int>>{};
    for (final range in (report['ranges'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      final hits = ((range['coverage'] as Map?)?['hits'] as List?)?.cast<int>() ?? const [];
      (lines[scripts[range['scriptIndex'] as int]['uri'] as String] ??= {}).addAll(hits);
    }
    lines.forEach((source, hits) => coverage.add({
          'source': source,
          'hits': [for (final line in hits) ...[line, 1]],
        }));
  }
  await socket.close();
  await Service.controlWebServer(enable: false, silenceOutput: true);
  File('${Platform.environment['LYN_COVERAGE_DIR']}/lynd-$pid.json').writeAsStringSync(jsonEncode({'type': 'CodeCoverage', 'coverage': coverage}));
}
