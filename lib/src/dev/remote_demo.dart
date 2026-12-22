/// Compiles and renders a component from a GitHub repository together with its demo, for Studio's Online Explorer.
///
/// That is somebody else's code, so it never runs in the dev server's process, which holds the app's secrets, database and
/// code. It is compiled in one process and runs in another, which get:
///
///  - only what renders markup (`demo_library.dart`). Dart code reaches files, programs and the network only through the
///    libraries it imports, and a demo can import none that has them;
///  - a folder of their own, removed afterwards, and only the environment variables in [_environment]: nothing from
///    `.env`, no keys, no tokens;
///  - no way to write a file while the demo runs, and on macOS the system's own sandbox: no network, no programs, only its
///    folder and Dart's own files;
///  - a limit on time, output and memory; the whole process group is stopped when it goes over;
///  - one run at a time per demo.
///
/// This is not a container: the process runs as the same user. So Studio asks before it runs code from a repository other
/// than the default one, and the browser gets the result in a sandboxed frame ([headers], and the page's
/// `<iframe sandbox="allow-scripts">`) with no access to Studio or the app.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder;
import '../core/crypto.dart';
import '../project.dart';
import '../runtime/browser_runtime.dart';
import 'process_group.dart';

class RemoteDemoException implements Exception {
  final String message;
  const RemoteDemoException(this.message);
  @override
  String toString() => message;
}

class RemoteDemo {
  /// The headers of whatever a demo answers: an origin of its own, also when the URL is opened by itself.
  static const Map<String, String> headers = {
    'Cache-Control': 'no-store',
    'Content-Security-Policy': "sandbox allow-scripts; frame-ancestors 'self'; form-action 'none'; base-uri 'none'",
    'Referrer-Policy': 'no-referrer',
    'X-Content-Type-Options': 'nosniff',
    'X-Frame-Options': 'SAMEORIGIN',
  };

  /// What the processes get from this one's environment, besides a HOME and TMPDIR of their own.
  static const List<String> _environment = ['LANG', 'LC_ALL', 'TZ', 'SystemRoot', 'LD_LIBRARY_PATH'];
  static const String _macSandbox = '/usr/bin/sandbox-exec';

  /// Demos that run in this process now.
  static final Set<String> _running = {};

  /// How long a demo may run, and how long it may take to compile it.
  final Duration limit;
  final Duration buildLimit;
  final int maxBytes;
  final int memoryMb;

  const RemoteDemo({
    this.limit = const Duration(seconds: 10),
    this.buildLimit = const Duration(seconds: 60),
    this.maxBytes = 5000000,
    this.memoryMb = 256,
  });

  /// The HTML page of a demo. [demo] declares a component named Demo. [lockDir]: a folder of the app, for the lock that
  /// keeps two servers from running the same demo.
  Future<String> render(String component, String demo, String title, {required String lockDir}) async {
    final id = sha256Hex('$component\u0000$demo').substring(0, 16);
    if (!_running.add(id)) throw const RemoteDemoException(_busy);
    RandomAccessFile? lock;
    Directory? dir;
    try {
      Directory(lockDir).createSync(recursive: true);
      try {
        lock = File('$lockDir/demo-${id.substring(0, 2)}.lock').openSync(mode: FileMode.append)..lockSync();
      } on FileSystemException {
        throw const RemoteDemoException(_busy);
      }
      // (a folder that only this user can open; with its real path, which the sandbox goes by)
      dir = Directory(Directory.systemTemp.createTempSync('lyn-demo-').resolveSymbolicLinksSync());
      Directory('${dir.path}/tmp').createSync();
      File('${dir.path}/demo.lynd').writeAsStringSync('${component.trim()}\n\n${demo.trim()}\n'.replaceAll('\r\n', '\n'));
      final dist = BrowserRuntime.resolveDistDir();
      if (dist == null) throw const RemoteDemoException('The browser scripts (runtime/dist of lyn-dart) are missing');
      Directory('${dir.path}/dist').createSync();
      for (final f in Directory(dist).listSync().whereType<File>()) {
        f.copySync('${dir.path}/dist/${f.uri.pathSegments.last}');
      }
      final root = LynProject.lynDartPackageRoot();
      await _run([dartProgram(), '$root/lib/src/dev/demo_build.dart', dir.path, root], dir.path, buildLimit, 'could not be compiled');
      return await _run(_command(dir.path, title), dir.path, limit, "doesn't work");
    } finally {
      dir?.deleteSync(recursive: true);
      lock?.closeSync();
      _running.remove(id);
    }
  }

  static const _busy = 'This demo is still running. Try again in a moment.';

  List<String> _command(String dir, String title) {
    final dart = File(dartProgram()).existsSync() ? File(dartProgram()).resolveSymbolicLinksSync() : dartProgram();
    final program = [dart, '--old_gen_heap_size=$memoryMb', '$dir/demo.dill', '$dir/dist', title];
    if (Platform.isWindows) return program;
    // No file can grow (output goes through a pipe), and there is none to leave behind when it crashes
    final limited = ['/bin/sh', '-c', r'ulimit -f 0; ulimit -c 0; exec "$@"', 'sh'];
    if (!Platform.isMacOS || !File(_macSandbox).existsSync()) return [...limited, ...program];
    String quote(String path) => '"${path.replaceAllMapped(RegExp(r'["\\]'), (m) => '\\${m[0]}')}"';
    final sdk = File(dart).parent.parent.path;
    final folders = ['/System', '/usr', '/Library/Apple', '/private/etc/localtime', '/private/var/db/timezone', '/dev', sdk, dir];
    return [
      ...limited, _macSandbox, '-p', '''
(version 1)
(allow default)
(deny network*)
(deny process-fork)
(deny process-exec*)
(allow process-exec* (subpath ${quote('$sdk/bin')}))
(deny file-write*)
(allow file-write* (literal "/dev/null") (subpath ${quote(dir)}))
(deny file-read-data)
(allow file-read-data (literal "/") ${folders.map((f) => '(subpath ${quote(f)})').join(' ')})
(deny file-map-executable (subpath ${quote(dir)}))
''', ...program, //
    ];
  }

  Future<String> _run(List<String> command, String dir, Duration limit, String failed) async {
    final temp = '$dir/tmp';
    final process = await Process.start(command.first, command.sublist(1), workingDirectory: dir, includeParentEnvironment: false, environment: {
      for (final name in _environment)
        if (Platform.environment[name] != null) name: Platform.environment[name]!,
      'HOME': dir, 'TMPDIR': temp, 'TMP': temp, 'TEMP': temp, //
    });
    unawaited(process.stdin.close().catchError((_) {}));
    final over = Completer<String>();
    void stop(String why) => over.isCompleted ? null : over.complete(why);
    final out = BytesBuilder(copy: false), err = BytesBuilder(copy: false);
    StreamSubscription<List<int>> read(Stream<List<int>> from, BytesBuilder to, Completer<void> ended) => from.listen((bytes) {
          if (out.length + err.length + bytes.length > maxBytes) return stop('printed more than $maxBytes bytes');
          to.add(bytes);
        }, onDone: ended.complete);
    final outEnd = Completer<void>(), errEnd = Completer<void>();
    final pipes = [read(process.stdout, out, outEnd), read(process.stderr, err, errEnd)];
    final timer = Timer(limit, () => stop('took longer than ${limit.inMilliseconds / 1000} seconds'));
    final Object ended;
    try {
      ended = await Future.any<Object>([process.exitCode, over.future]);
      if (ended is String) throw RemoteDemoException('The demo was stopped: it $ended');
      // What it said last. (Something it left behind may hold the pipe open)
      await Future.wait([outEnd.future, errEnd.future]).timeout(const Duration(seconds: 1), onTimeout: () => const []);
    } finally {
      timer.cancel();
      ProcessGroup.kill(process.pid);
      for (final pipe in pipes) {
        unawaited(pipe.cancel());
      }
    }
    String text(BytesBuilder bytes) => utf8.decode(bytes.takeBytes(), allowMalformed: true);
    if (ended == 0) return text(out);
    final why = text(err).trim().replaceAll(dir, '');
    final said = why.isEmpty ? 'its process ended with ${ended as int < 0 ? 'signal ${-ended}' : 'code $ended'}' : why;
    throw RemoteDemoException('The demo $failed: ${said.length > 4000 ? said.substring(0, 4000) : said}');
  }

  /// The `dart` program that belongs to this one.
  static String dartProgram() {
    final beside = '${File(Platform.resolvedExecutable).parent.path}/dart${Platform.isWindows ? '.exe' : ''}';
    if (File(beside).existsSync()) return beside;
    // (the processes get no PATH)
    for (final folder in (Platform.environment['PATH'] ?? '').split(Platform.isWindows ? ';' : ':')) {
      final program = File('$folder/dart${Platform.isWindows ? '.exe' : ''}');
      if (folder.isNotEmpty && program.existsSync()) return program.resolveSymbolicLinksSync();
    }
    throw const RemoteDemoException('The dart program was not found: a demo is compiled with it');
  }
}
