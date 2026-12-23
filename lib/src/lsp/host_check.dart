/// What the Dart analyzer says about the code a `.lynd` file compiles to, at the lines of the `.lynd` file: names that
/// aren't declared, syntax errors and type errors in the Dart the file is written in. The language server runs it after
/// Lyn's own compiler found nothing.
///
/// The file is compiled with the rest of its app (the text the editor has instead of what is on disk), the generated
/// modules are written to a folder of their own, and `dart analyze` checks the module of the file. Only what is at a line
/// of the user's code is kept: errors as errors, warnings as warnings, and no lints.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import '../compiler/file_compiler.dart';
import '../config/env.dart';
import '../project.dart';

class HostCheck {
  /// Where the generated code is checked. Made when first needed, deleted by [dispose].
  Directory? _work;

  /// Set when `dart` can't be run: then nothing more is checked (and that is logged once).
  bool disabled = false;

  /// How long one `dart analyze` may take.
  final Duration timeout;

  /// Where the server logs (stderr; the editor shows it in its output panel).
  final void Function(String) log;

  /// The `dart` program. By default the one that runs this, else the one on the PATH.
  final String dart;

  HostCheck({this.timeout = const Duration(seconds: 30), void Function(String)? log, String? dart})
      : log = log ?? stderr.writeln,
        dart = dart ?? _defaultDart;

  static String get _defaultDart {
    final beside = '${File(Platform.resolvedExecutable).parent.path}/dart${Platform.isWindows ? '.exe' : ''}';
    return File(beside).existsSync() ? beside : 'dart';
  }

  /// The analyzer's findings for the `.lynd` file at [path] whose text is [text], as LSP diagnostics. Empty when the file
  /// doesn't compile (Lyn's compiler reports that), or when the analyzer can't be run.
  Future<List<Map<String, dynamic>>> diagnostics(String path, String text) async {
    if (disabled) return const [];
    // (its real path: the analyzer names files by it, and on macOS the temporary folder is behind a link)
    final work = _work ??= Directory(Directory.systemTemp.createTempSync('lynd-lsp-').resolveSymbolicLinksSync());
    final root = findAppRoot(path);
    final dir = '${work.path}${Platform.pathSeparator}${root == null ? 'single' : 'app'}';
    final _Generated? gen;
    try {
      gen = await _inIsolate(path, text, root, dir);
    } catch (e) {
      return const []; // (Lyn's own compiler reports what is wrong)
    }
    if (gen == null) return const [];
    final String out;
    try {
      out = await _analyze(gen.module);
    } on ProcessException catch (e) {
      disabled = true;
      log('lynd lsp: the Dart analyzer could not be run ($dart: ${e.message}); only Lyn\'s own checks are made');
      return const [];
    } on TimeoutException {
      log('lynd lsp: dart analyze took longer than ${timeout.inSeconds}s for $path');
      return const [];
    }
    return mapFindings(out, gen.module, gen.lineMap, text);
  }

  static Future<_Generated?> _inIsolate(String path, String text, String? root, String dir) =>
      Isolate.run(() => _generate(path, text, root, dir));

  Future<String> _analyze(String module) async {
    final proc = await Process.start(dart, ['analyze', '--format=machine', module]);
    final out = StringBuffer();
    final done = [
      proc.stdout.transform(utf8.decoder).forEach(out.write),
      proc.stderr.transform(utf8.decoder).forEach(out.write),
    ];
    try {
      await proc.exitCode.timeout(timeout);
    } on TimeoutException {
      proc.kill(ProcessSignal.sigkill);
      rethrow;
    }
    await Future.wait(done);
    return out.toString();
  }

  /// Deletes the folder the generated code is checked in.
  void dispose() {
    try {
      _work?.deleteSync(recursive: true);
    } catch (_) {}
    _work = null;
  }

  /// The folder with the `lyn.json` of the app that [path] is in, if it is in one.
  static String? findAppRoot(String path) {
    var dir = File(path).absolute.parent;
    for (var i = 0; i < 12; i++) {
      if (File('${dir.path}${Platform.pathSeparator}lyn.json').existsSync()) return dir.path;
      if (dir.parent.path == dir.path) break;
      dir = dir.parent;
    }
    return null;
  }

  /// Turns `dart analyze --format=machine` output into diagnostics at lines of the `.lynd` file. A finding at a line of code
  /// that Lyn wrote itself (line 0 in [lineMap]) is not the user's, so it is left out; so are infos (lints).
  static List<Map<String, dynamic>> mapFindings(String output, String module, List<int> lineMap, String source) {
    final srcLines = source.split('\n');
    final genLines = File(module).existsSync() ? File(module).readAsLinesSync() : const <String>[];
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final raw in const LineSplitter().convert(output)) {
      final f = _fields(raw);
      if (f.length < 8) continue;
      final severity = switch (f[0]) { 'ERROR' => 1, 'WARNING' => 2, _ => 0 };
      if (severity == 0) continue;
      if (File(f[3]).absolute.path != File(module).absolute.path) continue;
      final genLine = int.tryParse(f[4]) ?? 0;
      final col = (int.tryParse(f[5]) ?? 1) - 1;
      final len = int.tryParse(f[6]) ?? 1;
      final srcLine = genLine > 0 && genLine < lineMap.length ? lineMap[genLine] : 0;
      if (srcLine <= 0 || srcLine > srcLines.length) continue;
      final message = f.sublist(7).join('|');
      final (start, end) = _columns(genLine <= genLines.length ? genLines[genLine - 1] : '', srcLines[srcLine - 1], col, len);
      if (!seen.add('$srcLine:$start:$message')) continue;
      out.add({
        'range': {
          'start': {'line': srcLine - 1, 'character': start},
          'end': {'line': srcLine - 1, 'character': end},
        },
        'severity': severity,
        'source': 'dart',
        'code': f[2].toLowerCase(),
        'message': message,
      });
    }
    return out;
  }

  /// The fields of a line of machine output: separated by `|`, with `\|` and `\\` in them for `|` and `\`.
  static List<String> _fields(String line) {
    final fields = <String>[];
    final cur = StringBuffer();
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      if (c == r'\' && i + 1 < line.length) {
        cur.write(line[++i]);
      } else if (c == '|') {
        fields.add(cur.toString());
        cur.clear();
      } else {
        cur.write(c);
      }
    }
    fields.add(cur.toString());
    return fields;
  }

  /// The columns in the `.lynd` line [src] of what is at [col] (with [len] characters) in the generated line [gen].
  static (int, int) _columns(String gen, String src, int col, int len) {
    final srcIndent = src.length - src.trimLeft().length;
    final genIndent = gen.length - gen.trimLeft().length;
    if (gen.trim() == src.trim() && col >= genIndent) {
      final s = col - genIndent + srcIndent;
      return (s, math.min(s + math.max(len, 1), src.trimRight().length + 1));
    }
    if (col >= 0 && col < gen.length) {
      final word = gen.substring(col, math.min(col + len, gen.length));
      if (word.trim().isNotEmpty) {
        final i = src.indexOf(word);
        if (i >= 0) return (i, i + word.length);
      }
    }
    return (srcIndent, math.max(src.trimRight().length, srcIndent + 1));
  }
}

class _Generated {
  final String module;
  final List<int> lineMap;
  const _Generated(this.module, this.lineMap);
}

/// Compiles [path] (with the text [text]) and the rest of its app at [root], or the file alone if it isn't in an app,
/// and writes the generated Dart into [dir]. Runs in an isolate of its own.
_Generated? _generate(String path, String text, String? root, String dir) {
  final gen = Directory('$dir${Platform.pathSeparator}gen');
  if (gen.existsSync()) gen.deleteSync(recursive: true);
  gen.createSync(recursive: true);

  final modules = <String, String>{};
  CompiledFile? mine;
  String? appPackages;
  // The app's Dart files are imported by their way from the folder that `lynd serve` compiles to
  Uri? from;
  if (root != null) {
    final project = LynProject(LynConfig.load(root));
    project.compileAll(writeToCache: false, sources: {path: text});
    for (final cf in project.compiledFiles.values) {
      modules['${cf.className}.dart'] = cf.dartCode;
    }
    mine = project.compiledFiles[path];
    from = Uri.directory('${project.config.cacheDir}/gen/b1');
    final own = File('$root${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}package_config.json');
    if (own.existsSync() && own.readAsStringSync().contains('"lyn_dart"')) appPackages = own.path;
  }
  if (mine == null) {
    try {
      mine = FileCompiler.compileSource(text, file: path, className: 'LynLspModule');
    } catch (_) {
      return null;
    }
    modules
      ..clear()
      ..['${mine.className}.dart'] = mine.dartCode;
  }
  final relative = RegExp(r"""^((?:import|export)\s+['"])(\.\.?/[^'"]+)""", multiLine: true);
  for (final e in modules.entries) {
    final code = from == null ? e.value : e.value.replaceAllMapped(relative, (m) => '${m[1]}${from!.resolve(m[2]!)}');
    File('${gen.path}/${e.key}').writeAsStringSync(code.replaceFirst('// __LYN_SHARED_IMPORT__', "import 'lyn_shared.dart';"));
  }
  File('${gen.path}/lyn_shared.dart').writeAsStringSync([
    '// ignore_for_file: unused_import',
    for (final name in modules.keys) "export '$name';",
  ].join('\n'));
  _writePackages(dir, appPackages);
  return _Generated('${gen.path}${Platform.pathSeparator}${mine.className}.dart', mine.lineMap);
}

/// `.dart_tool/package_config.json` in [dir]: the app's packages (with lyn_dart among them) if it has some, else lyn_dart.
void _writePackages(String dir, String? appPackages) {
  final tool = Directory('$dir${Platform.pathSeparator}.dart_tool')..createSync(recursive: true);
  Map<String, dynamic>? config;
  if (appPackages != null) {
    try {
      final decoded = jsonDecode(File(appPackages).readAsStringSync()) as Map<String, dynamic>;
      final base = Uri.file(appPackages);
      config = {
        ...decoded,
        'packages': [
          for (final p in (decoded['packages'] as List).cast<Map>())
            {...p, 'rootUri': base.resolve(p['rootUri'].toString()).toString()},
        ],
      };
    } catch (_) {
      config = null;
    }
  }
  config ??= {
    'configVersion': 2,
    'packages': [
      {
        'name': 'lyn_dart',
        'rootUri': Uri.directory(LynProject.lynDartPackageRoot()).toString(),
        'packageUri': 'lib/',
        'languageVersion': '3.5',
      },
    ],
  };
  File('${tool.path}${Platform.pathSeparator}package_config.json').writeAsStringSync(jsonEncode(config));
}
