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
import 'package:lyn_dart/src/dev/port_info.dart';
import 'harness.dart';

const _annotations = {'Route', 'Auth', 'RateLimit', 'Service', 'Middleware', 'Permission', 'Admin', 'AdminField'};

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
        final texts = {
          for (final guide in guides)
            guide.uri.pathSegments.last.replaceAll(RegExp(r'\.(md|txt)$'), '').replaceAll('-', '_').toLowerCase(): guide.readAsStringSync(),
          ..._consoleSamples(),
        };
        for (final MapEntry(key: name, value: text) in texts.entries) {
          // (the compiler leaves out annotations it doesn't know, so a sample with one compiles and does something else)
          for (final m in RegExp(r'''(?<![\w.'"])@([A-Z]\w+)\(''').allMatches(text)) {
            if (!_annotations.contains(m[1])) problems.add('$name: there is no @${m[1]}');
          }
          final projects = _projectsOf(text);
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

/// The samples of the admin console's own pages, as guides.
Map<String, String> _consoleSamples() {
  String block(String code) => '```dart\n$code\n```\n';
  final snippet = {
    'name': 'Users & "Team"', 'nameJson': jsonEncode('Users & "Team"'), 'iconJson': '"users"', 'descriptionJson': jsonEncode("Who's here"), //
    'order': '10', 'nextOrder': '20', 'slug': 'users-team', 'slugIdent': 'users_team',
  }.entries.fold(PortInfo.adminText['groupSnippet']!, (text, e) => text.replaceAll('{${e.key}}', e.value));
  final cut = snippet.indexOf('// Add another');
  return {
    'console_empty': block('// ui/api/empty.lynd\n${PortInfo.adminText['emptyCode']}'),
    'console_group': block(snippet.substring(0, cut).replaceFirst(RegExp('^.*\n'), '')) + block('// ui/api/group.lynd\n${snippet.substring(cut)}'),
    for (final s in PortInfo.adminDocs()['sections'] as List)
      'console_${s['id']}': [
        for (final m in RegExp('<pre>(.*?)</pre>', dotAll: true).allMatches(s['html'] as String))
          block(m[1]!.replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&#x27;', "'").replaceAll('&amp;', '&')),
      ].join(),
  };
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
  }));
  project.files.forEach((path, code) {
    // (the project has to load: its bootstrap file is there before it is written again below)
    if (path.endsWith('.lynd') || path == 'app/boot.dart') _write('$dir/$path', code);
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
    if (path.startsWith('app/') && path != 'app/boot.dart') libs.add("import '$path';");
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
