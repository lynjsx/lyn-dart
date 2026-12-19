/// test/fake-servers.cjs, running: a Redis and mail servers, with and without TLS. [ca] signed their certificate, which is
/// for localhost only.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';

class FakeServers {
  final Directory dir;
  final Process _process;
  final Map<String, dynamic> ports;
  FakeServers._(this.dir, this._process, this.ports);

  String get ca => '${dir.path}/ca.pem';
  int port(String name) => ports[name] as int;

  static Future<FakeServers> start() async {
    final dir = Directory.systemTemp.createTempSync('lyn-tls-');
    File('${dir.path}/ca.ext').writeAsStringSync('basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\n');
    File('${dir.path}/host.ext').writeAsStringSync('subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n');
    for (final args in [
      'req -newkey rsa:2048 -nodes -keyout ca.key -out ca.csr -subj /CN=lyn-test-ca',
      'x509 -req -in ca.csr -signkey ca.key -days 30 -sha256 -extfile ca.ext -out ca.pem',
      'req -newkey rsa:2048 -nodes -keyout key.pem -out host.csr -subj /CN=localhost',
      'x509 -req -in host.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 30 -sha256 -extfile host.ext -out cert.pem',
    ]) {
      final r = await Process.run('openssl', args.split(' '), workingDirectory: dir.path);
      if (r.exitCode != 0) throw StateError('openssl $args: ${r.stderr}');
    }
    final p = await Process.start('node', ['test/fake-servers.cjs', dir.path]);
    final line = await p.stdout.transform(utf8.decoder).transform(const LineSplitter()).first;
    return FakeServers._(dir, p, jsonDecode(line) as Map<String, dynamic>);
  }

  RedisRespClient redis() => RedisRespClient(port: port('redis'), password: 'secret');

  /// What the mail servers were told since the last time.
  Future<List<dynamic>> heard() async => await redis().command(['HEARD']) as List;

  void stop() {
    _process.kill();
    dir.deleteSync(recursive: true);
  }
}
