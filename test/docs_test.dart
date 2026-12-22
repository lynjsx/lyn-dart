/// Compiles every Dart code block of README.md, llms.txt and docs/*.md, so the guides can't drift from the framework.
///
/// - A block whose first line is `// some/path.lynd` or `// some/path.dart` is that file of a small project. The same
///   path again in a guide starts a new version of the project: the files so far, with that one replaced.
/// - Any other ```dart block is the body of an async function in a file that imports lyn_dart.
/// - A block after `<!-- no-check -->` is skipped (it shows something that doesn't work).
///
/// Each project goes through the .lynd compiler, all generated Dart through `dart analyze`, and all generated
/// JavaScript through `node --check`.
import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

void registerDocsTests() {
  group('Guides', () {
    test('the code blocks of README.md, llms.txt and docs/*.md compile', () {
      final root = Directory.current.absolute.path;
      final guides = [
        File('$root/README.md'),
        File('$root/llms.txt'),
        ...Directory('$root/docs').listSync().whereType<File>().where((f) => f.path.endsWith('.md')),
      ]..sort((a, b) => a.path.compareTo(b.path));

      final tmp = Directory(Directory.systemTemp.createTempSync('lyn_dart_docs_').resolveSymbolicLinksSync());
      final js = StringBuffer();
      final problems = <String>[];
      try {
        _write('${tmp.path}/.dart_tool/package_config.json', jsonEncode({
          'configVersion': 2,
          'packages': [
            {'name': 'lyn_dart', 'rootUri': Uri.directory(root).toString(), 'packageUri': 'lib/', 'languageVersion': '3.5'},
          ],
        }));
        for (final guide in guides) {
          final name = guide.uri.pathSegments.last.replaceAll(RegExp(r'\.(md|txt)$'), '').replaceAll('-', '_').toLowerCase();
          final projects = _projectsOf(guide.readAsStringSync());
          for (var i = 0; i < projects.length; i++) {
            if (projects[i].files.isEmpty && projects[i].fragments.isEmpty) continue;
            final dir = '${tmp.path}/$name$i';
            _buildProject(dir, projects[i], js, problems);
          }
        }
        if (problems.isEmpty) {
          final analyze = Process.runSync('dart', ['analyze', tmp.path]);
          problems.addAll(const LineSplitter()
              .convert('${analyze.stdout}')
              .where((l) => l.trimLeft().startsWith('error -')));
          _write('${tmp.path}/components.js', js.toString());
          final node = Process.runSync('node', ['--check', '${tmp.path}/components.js']);
          if (node.exitCode != 0) problems.add('generated JavaScript: ${node.stderr}');
        }
      } finally {
        if (Platform.environment['KEEP_DOCS_TMP'] == null) {
          tmp.deleteSync(recursive: true);
        } else {
          print('  kept ${tmp.path}');
        }
        LynSourceMap.clear();
        Permissions.reset();
      }
      expectTrue(problems.isEmpty, problems.join('\n    '));
    });

    test('links between the guides point to files and headings that exist', () {
      final problems = <String>[];
      final files = [
        File('README.md'),
        ...Directory('docs').listSync().whereType<File>().where((f) => f.path.endsWith('.md')),
      ];
      for (final file in files) {
        final text = file.readAsStringSync().replaceAll(RegExp(r'```[\s\S]*?```'), '');
        for (final m in RegExp(r'\]\(([^)\s]+)\)').allMatches(text)) {
          final target = m.group(1)!;
          if (target.contains('://') || target.startsWith('mailto:')) continue;
          final parts = target.split('#');
          final path = parts[0].isEmpty ? file.path : '${file.parent.path}/${parts[0]}';
          if (!File(path).existsSync() && !Directory(path).existsSync()) {
            problems.add('${file.path}: no file for $target');
          } else if (parts.length > 1 && !_anchors(File(path).readAsStringSync()).contains(parts[1])) {
            problems.add('${file.path}: no heading for $target');
          }
        }
      }
      expectTrue(problems.isEmpty, problems.join('\n    '));
    });
  });
}

typedef _Project = ({Map<String, String> files, List<String> fragments});

List<_Project> _projectsOf(String markdown) {
  final out = <_Project>[(files: {}, fragments: [])];
  for (final m in RegExp(r'(<!-- no-check -->\n)?^```dart\n([\s\S]*?)^```', multiLine: true).allMatches(markdown)) {
    if (m.group(1) != null) continue;
    final code = m.group(2)!;
    final path = RegExp(r'^// ([\w\[\]./-]+\.(?:lynd|dart))\s*$').firstMatch(code.split('\n').first)?.group(1);
    if (path == null) {
      out.last.fragments.add(code);
    } else if (out.last.files.containsKey(path)) {
      out.add((files: {...out.last.files, path: code}, fragments: []));
    } else {
      out.last.files[path] = code;
    }
  }
  return out;
}

void _buildProject(String dir, _Project project, StringBuffer js, List<String> problems) {
  _write('$dir/lyn.json', jsonEncode({
    'cache': 'lyn-cache', // (the analyzer skips folders whose names start with a dot)
    if (project.files.containsKey('bootstrap.dart')) 'bootstrap': 'bootstrap.dart',
  }));
  project.files.forEach((path, code) {
    // (the project has to load: its bootstrap file is there before it is written again below)
    if (path.endsWith('.lynd') || path == 'bootstrap.dart') _write('$dir/$path', code);
  });
  if (!project.files.keys.any((path) => path.endsWith('.lynd'))) {
    _write('$dir/ui/pages/index.lynd', 'LynNode Index() => (<p>Hello</p>);\n');
  }
  for (final builtIn in UiKit.catalog) {
    if (project.files.values.any((code) => code.contains('<${builtIn.name} '))) UiKit.addToProject(builtIn.name, dir);
  }
  final lyn = LynProject(LynConfig.load(dir));
  for (final d in lyn.compileAll().diagnostics) {
    problems.add('${d['file']}:${d['line']}:${d['column']}: ${d['message']}');
  }
  for (final file in lyn.compiledFiles.values) {
    file.jsComponents.values.forEach(js.writeln);
  }
  final bundle = lyn.lastBundlePath == null ? 'b1' : File(lyn.lastBundlePath!).parent.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
  final libs = <String>[];
  project.files.forEach((path, code) {
    if (!path.endsWith('.dart')) return;
    _write('$dir/$path', code.replaceAll('.lyn-cache/gen/b1/', 'lyn-cache/gen/$bundle/'));
    if (path.startsWith('lib/')) libs.add("import '$path';");
  });
  if (project.fragments.isNotEmpty) {
    _write('$dir/fragments.dart', [
      "import 'dart:async';", "import 'dart:convert';", "import 'dart:io' hide HttpException;", "import 'dart:typed_data';",
      "import 'package:lyn_dart/lyn_dart.dart';", ...libs,
      for (var i = 0; i < project.fragments.length; i++) 'Future<dynamic> fragment$i() async {\n${project.fragments[i]}}',
    ].join('\n'));
  }
}

void _write(String path, String content) => File(path)
  ..parent.createSync(recursive: true)
  ..writeAsStringSync(content);

/// The anchors GitHub gives a page's headings.
Set<String> _anchors(String markdown) => {
      for (final line in markdown.replaceAll(RegExp(r'```[\s\S]*?```'), '').split('\n'))
        if (line.startsWith('#'))
          line
              .replaceFirst(RegExp(r'^#+\s*'), '')
              .toLowerCase()
              .replaceAll(RegExp(r'[^\w\- ]'), '')
              .trim()
              .replaceAll(' ', '-'),
    };
