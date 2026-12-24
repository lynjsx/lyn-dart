/// `lynd serve`, for the tests that need the real command.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'harness.dart';

/// `lynd serve` in a process of its own.
class Served {
  final Process process;
  final int port;
  final StringBuffer output = StringBuffer();
  final HttpClient client = HttpClient();
  Served._(this.process, this.port);

  static Future<Served> start(Directory dir, int port, {List<String> args = const [], Map<String, String> env = const {}}) async {
    final served = Served._(
      await Process.start('bin/lynd', ['serve', '--dir', dir.path, '--port', '$port', ...args], environment: env),
      port,
    );
    served.process.stdout.transform(utf8.decoder).listen(served.output.write);
    served.process.stderr.transform(utf8.decoder).listen(served.output.write);
    return served;
  }

  Future<void> until(String text, {int seconds = 20}) async {
    for (var i = 0; i < seconds * 20; i++) {
      if ('$output'.contains(text)) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw TestFailure('never saw "$text" in:\n$output');
  }

  Future<HttpClientResponse> open(String path, [Map<String, String> headers = const {}]) async {
    final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
    headers.forEach(req.headers.set);
    return req.close();
  }

  Future<(int, String)> get(String path, [Map<String, String> headers = const {}]) async {
    final res = await open(path, headers);
    return (res.statusCode, await utf8.decodeStream(res));
  }

  /// What the server answers to exactly these lines, sent from [from]: a status and all that came. A client that writes
  /// headers itself would correct some of them.
  Future<(int, String)> raw(List<String> lines, {String host = '127.0.0.1', List<int> body = const []}) async {
    final socket = await Socket.connect(host, port);
    try {
      socket.add(latin1.encode('${[...lines, 'Connection: close', if (body.isNotEmpty) 'Content-Length: ${body.length}'].join('\r\n')}\r\n\r\n'));
      socket.add(body);
      final answer = await socket.cast<List<int>>().transform(const Utf8Decoder(allowMalformed: true)).join().timeout(const Duration(seconds: 20));
      return (int.parse(RegExp(r'^HTTP/1\.1 (\d+)').firstMatch(answer)?[1] ?? '0'), answer);
    } finally {
      socket.destroy();
    }
  }

  Future<void> stop() async {
    client.close(force: true);
    process.kill();
    await process.exitCode;
  }
}
