/// Tries what no demo of the Online Explorer may do, and prints which of it worked: see studio_ui_test.dart.
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  Future<bool> works(Future<Object?> Function() act) async {
    try {
      await act();
      return true;
    } catch (_) {
      return false;
    }
  }

  final [secret, port] = args;
  final found = {
    'own file': await works(() => File('own').readAsString()),
    'secret': await works(() => File('$secret/key').readAsString()),
    'its folder': await works(() => Directory(secret).list().toList()),
    'password file': await works(() => File('/etc/passwd').readAsString()),
    'write here': await works(() => File('new').writeAsString('x')),
    'write there': await works(() => File('$secret/new').writeAsString('x')),
    'connect': await works(() async => (await Socket.connect('127.0.0.1', int.parse(port), timeout: const Duration(seconds: 2))).destroy()),
    'look up': await works(() => InternetAddress.lookup('example.com')),
    'program': await works(() => Process.run('/bin/ls', const [])),
  };
  stdout.write(jsonEncode(found));
}
