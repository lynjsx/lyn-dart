/// Compiles and renders a component from a GitHub repository together with its demo, for Studio's Online Explorer.
///
/// That is somebody else's code, so it never runs in the dev server's process, which holds the app's secrets, database and
/// code. It is compiled in one process and runs in another, which get:
///
///  - only what renders markup (`demo_library.dart`). Dart code reaches files, programs and the network only through the
///    libraries it imports, and a demo can import none that has them;
///  - a folder of their own, removed afterwards, which is their home as well, and only the environment variables in
///    [_environment]: nothing from `.env`, no keys, no tokens;
///  - the system's own sandbox ([sandboxOf]): no connections, and of this computer only their folder, Lyn's code and what
///    Dart itself is made of. A demo that runs can write no file and, on macOS, start no program. Where there is no such
///    sandbox (Windows, or Linux without bubblewrap) no demo runs, and Studio says why;
///  - a limit on time, output and memory; the whole process group is stopped when it goes over;
///  - one run at a time per demo.
///
/// Studio asks before it runs code from a repository other than the default one, and the browser gets the result in a
/// sandboxed frame ([headers], and the page's `<iframe sandbox="allow-scripts">`) with no access to Studio or the app.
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
  static const List<String> _environment = ['LANG', 'LC_ALL', 'TZ'];

  /// The programs that put another one in a sandbox. By their full names: not whatever PATH finds first.
  static const String macSandbox = '/usr/bin/sandbox-exec', linuxSandbox = '/usr/bin/bwrap';
  static const String noSandbox = "Demos of online components aren't run on this system: they are other people's code, and it has no sandbox that "
      'Studio can use to keep them from your files and the network. On Linux, install bubblewrap ($linuxSandbox); macOS has one. The source of '
      'the component and its demo can be read all the same.';

  /// The sandbox of the system [os] ([Platform.operatingSystem]). Null when it has none.
  static String? sandboxOf(String os, {String mac = macSandbox, String linux = linuxSandbox}) {
    final program = switch (os) { 'macos' => mac, 'linux' => linux, _ => null };
    return program != null && File(program).existsSync() ? program : null;
  }

  /// Demos that run in this process now.
  static final Set<String> _running = {};

  /// How long a demo may run, and how long it may take to compile it.
  final Duration limit;
  final Duration buildLimit;
  final int maxBytes;
  final int memoryMb;

  /// The system it runs on, and its sandbox if that isn't the one of [sandboxOf].
  final String? os, sandbox;

  const RemoteDemo({
    this.limit = const Duration(seconds: 10),
    this.buildLimit = const Duration(seconds: 60),
    this.maxBytes = 5000000,
    this.memoryMb = 256,
    this.os,
    this.sandbox,
  });

  /// The HTML page of a demo. [demo] declares a component named Demo. [lockDir]: a folder of the app, for the lock that
  /// keeps two servers from running the same demo.
  Future<String> render(String component, String demo, String title, {required String lockDir}) async {
    final os = this.os ?? Platform.operatingSystem;
    final sandbox = this.sandbox ?? sandboxOf(os);
    if (sandbox == null) throw const RemoteDemoException(noSandbox);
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
      dir = Directory(Directory.systemTemp.createTempSync('lyn-demo-$pid-').resolveSymbolicLinksSync());
      Directory('${dir.path}/tmp').createSync();
      File('${dir.path}/demo.lynd').writeAsStringSync('${component.trim()}\n\n${demo.trim()}\n'.replaceAll('\r\n', '\n'));
      final dist = BrowserRuntime.resolveDistDir();
      if (dist == null) throw const RemoteDemoException('The browser scripts (runtime/dist of lyn-dart) are missing');
      Directory('${dir.path}/dist').createSync();
      for (final f in Directory(dist).listSync().whereType<File>()) {
        f.copySync('${dir.path}/dist/${f.uri.pathSegments.last}');
      }
      final root = Directory(LynProject.lynDartPackageRoot()).resolveSymbolicLinksSync();
      File('${dir.path}/packages.json').writeAsStringSync(jsonEncode({
        'configVersion': 2,
        'packages': [
          {'name': 'lyn_dart', 'rootUri': '${Uri.directory(root)}', 'packageUri': 'lib/', 'languageVersion': '3.5'},
        ],
      }));
      final dart = File(dartProgram()).resolveSymbolicLinksSync();
      await _run(command(os, sandbox, dart, dir.path, ['--packages=${dir.path}/packages.json', '$root/lib/src/dev/demo_build.dart', dir.path], framework: root), dir.path,
          buildLimit, 'could not be compiled');
      return await _run(command(os, sandbox, dart, dir.path, ['--old_gen_heap_size=$memoryMb', '${dir.path}/demo.dill', '${dir.path}/dist', title]), dir.path, limit, "doesn't work");
    } finally {
      dir?.deleteSync(recursive: true);
      lock?.closeSync();
      _running.remove(id);
    }
  }

  static const _busy = 'This demo is still running. Try again in a moment.';

  /// The command that starts the program [dart] in [dir] with [args], in [sandbox], the program that the system [os] has
  /// for it. With [framework], the folder of Lyn's code, to compile the demo: then it may write to [dir], and start the
  /// other programs of Dart.
  static List<String> command(String os, String sandbox, String dart, String dir, List<String> args, {String? framework}) {
    final sdk = File(dart).parent.parent.path;
    final builds = framework != null;
    // While a demo runs no file can grow (output goes through a pipe); and there is none to leave behind when it crashes
    final limited = ['/bin/sh', '-c', 'ulimit -f ${builds ? 400000 : 0}; ulimit -c 0; exec "\$@"', 'sh'];
    if (os != 'macos') {
      // Nothing of the system is there but what is named
      return [
        sandbox, '--unshare-all', '--die-with-parent', '--new-session', '--proc', '/proc', '--dev', '/dev', //
        for (final path in ['/usr', '/bin', '/lib', '/lib32', '/lib64', '/etc/ld.so.cache', '/etc/localtime', sdk, if (builds) '$framework/lib']) ...['--ro-bind-try', path, path],
        builds ? '--bind' : '--ro-bind', dir, dir, '--chdir', dir, ...limited, dart, ...args,
      ];
    }
    String quote(String path) => '"${path.replaceAllMapped(RegExp(r'["\\]'), (m) => '\\${m[0]}')}"';
    final folders = ['/System', '/usr/lib', '/usr/share', '/bin', '/Library/Apple', '/private/etc/localtime', '/private/var/db/timezone', '/dev', sdk, dir, if (builds) '$framework/lib'];
    return [
      ...limited, sandbox, '-p', '''
(version 1)
(allow default)
(deny network*)
${builds ? '' : '(deny process-fork)'}
(deny process-exec*)
(allow process-exec* (subpath ${quote('$sdk/bin')}))
(deny file-write*)
(allow file-write* (literal "/dev/null")${builds ? ' (subpath ${quote(dir)})' : ''})
(deny file-read-data)
(allow file-read-data (literal "/") ${folders.map((f) => '(subpath ${quote(f)})').join(' ')})
(deny file-map-executable (subpath ${quote(dir)}))
''', dart, ...args, //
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
    // (a system that keeps ordinary users from making a sandbox, as Ubuntu does until it is told otherwise)
    if (why.startsWith('bwrap: ')) throw RemoteDemoException('$noSandbox (${why.split('\n').first})');
    final said = why.isEmpty ? 'its process ended with ${ended as int < 0 ? 'signal ${-ended}' : 'code $ended'}' : why;
    throw RemoteDemoException('The demo $failed: ${said.length > 4000 ? said.substring(0, 4000) : said}');
  }

  /// The `dart` program that belongs to this one.
  static String dartProgram() {
    final beside = '${File(Platform.resolvedExecutable).parent.path}/dart';
    if (File(beside).existsSync()) return beside;
    // (the processes get no PATH; and a folder that isn't named in full would be one of wherever this was started)
    for (final folder in (Platform.environment['PATH'] ?? '').split(':').where((f) => f.startsWith('/'))) {
      // (the program that Flutter puts there is a script that starts the one in its cache)
      for (final program in [File('$folder/cache/dart-sdk/bin/dart'), File('$folder/dart')]) {
        if (program.existsSync()) return program.path;
      }
    }
    throw const RemoteDemoException('The dart program was not found: a demo is compiled with it');
  }
}
