/// `lynd <command> [dir]`: the app's folder as an argument, and what is said when it isn't one.
library;

import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/cli.dart';
import 'harness.dart';

Future<(int, String, String)> _run(List<String> args) async {
  final out = StringBuffer();
  final err = StringBuffer();
  final code = await LynCli.run(args, out: out, err: err);
  return (code, out.toString(), err.toString());
}

void registerCliTests() {
  group('CLI', () {
    test('check, list, build and split:plan take the folder of the app, before or after options', () async {
      const app = 'examples/site';
      final (checked, checkOut, _) = await _run(['check', app]);
      expect(checked, 0);
      expectContains(checkOut, 'Checked 8 .lynd file(s)');
      final (listed, listOut, _) = await _run(['list', app]);
      expect(listed, 0);
      expectContains(listOut, 'HomePage');
      final (built, buildOut, _) = await _run(['build', app]);
      expect(built, 0);
      expectContains(buildOut, 'Built 8 .lynd file(s)');
      expect((await _run(['split:plan', '--replicas', '2', app])).$1, 0);
      expect((await _run(['list', '--dir', app])).$1, 0);
    });

    test('a folder without lyn.json is refused with what to do, never a null check error', () async {
      final tmp = Directory.systemTemp.createTempSync('lyn_cli_');
      try {
        for (final cmd in ['serve', 'check', 'list', 'build', 'split:plan']) {
          final (code, _, err) = await _run([cmd, tmp.path]);
          expect(code, 1, cmd);
          expectContains(err, 'There is no lyn.json in ${tmp.path} or above: ');
          expectNotContains(err, 'Null check');
          final (missing, _, missingErr) = await _run([cmd, '${tmp.path}/nope']);
          expect(missing, 1, cmd);
          expectContains(missingErr, 'There is no folder');
        }
        // Without a folder: the current one (here the repository itself, which is not an app)
        final (code, _, err) = await _run(['serve', '--port', '8755']);
        expect(code, 1);
        expectContains(err, 'lynd new my-app makes an app');
      } finally {
        tmp.deleteSync(recursive: true);
      }
    });

    test('serve examples/site from the repository root answers', () async {
      final port = await freePort();
      final proc = await Process.start('bin/lynd', ['serve', 'examples/site', '--port', '$port']);
      final client = HttpClient();
      try {
        int? status;
        for (var i = 0; i < 450 && status == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          try {
            final res = await (await client.getUrl(Uri.parse('http://127.0.0.1:$port/'))).close();
            status = res.statusCode;
            await res.drain<void>();
          } on SocketException {
            // not listening yet
          }
        }
        expect(status, 200);
      } finally {
        client.close(force: true);
        proc.kill();
        await proc.exitCode;
      }
    });

    test('the browser runtime is cached for good only under its own version', () async {
      final tmp = Directory.systemTemp.createTempSync('lyn_assets_');
      try {
        final app = LynApp(LynConfig(
          root: tmp.path,
          uiDir: '${tmp.path}/ui',
          cacheDir: '${tmp.path}/.lyn-cache',
          publicDir: '${tmp.path}/public',
          storageDir: '${tmp.path}/storage',
          migrationsDir: '${tmp.path}/migrations',
        ));
        Future<String?> cacheControl(String query) async {
          final res = await app.handle(LynRequest(method: 'GET', rawUri: '/_lyn/assets/lyn.js$query'));
          expect(res.status, 200);
          return res.headers['Cache-Control'];
        }

        expect(await cacheControl('?v=${BrowserRuntime.version()}'), 'public, max-age=31536000, immutable');
        expect(await cacheControl('?v=0123456789'), 'no-cache');
        expect(await cacheControl(''), 'no-cache');
      } finally {
        tmp.deleteSync(recursive: true);
      }
    });
  });
}
