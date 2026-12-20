/// Debug in VS Code (docs/editors.md): source maps of browser code, `lynd serve --reuse`, and the .vscode files of `lynd new`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/cli.dart';
import 'harness.dart';

// Every `n = <number>` in browser code gives its own line
const _source = r'''
String hidden(String a) => 'HIDDEN' + a;

LynNode Home() {
  var n = state(0);
  final note = 'SERVERONLY' + hidden('x');
  String level = state('low');
  void save(int k) {
    // SECRETNOTE
    n = 9;
    if (k > 1) { n = 10; }
  }
  void arrow() =>
      n = 13;
  if (n > 2) level = 'high';
  return (
    <div title={level}>
      <button id="a" onClick={(e) {
        // COMMENT
        if (n > 1)
          n = 20;
        else {
          n = 22;
        }
        for (final i in [1, 2])
          n = 25;
        final f = () {
          n = 27;
        };
        switch (n) {
          case 1:
            n = 31;
          default:
            n = 33;
        }
        f(); save(2); arrow();
      }}>{n}</button>
      <button id="b" onClick={() => n = 37} onInput={arrow}>{n}</button>
      {n > 0 ? <b onClick={() { n = 38; }}>{note}</b> : null}
    </div>
  );
}
''';
const _file = '/app/ui/li st[id].lynd';

String _debug(String source, {String name = 'Home'}) =>
    FileCompiler.withSourceMaps(FileCompiler.compileSource(source, file: _file), source)[name]!;

Map<String, dynamic> _mapOf(String js) {
  final data = RegExp(r'//# sourceMappingURL=data:application/json;charset=utf-8;base64,(\S+)\n$').firstMatch(js)![1]!;
  return jsonDecode(utf8.decode(base64Decode(data))) as Map<String, dynamic>;
}

/// The generated lines of each source line; both count from 1.
Map<int, List<int>> _lines(String js) {
  final out = <int, List<int>>{};
  var src = 0;
  for (final (i, line) in (_mapOf(js)['mappings'] as String).split(';').indexed) {
    if (line.isEmpty) continue;
    final fields = _vlq(line);
    expect([fields.length, fields[0], fields[1], fields[3]], [4, 0, 0, 0], 'one place per line');
    src += fields[2];
    (out[src + 1] ??= []).add(i + 1);
  }
  return out;
}

List<int> _vlq(String s) {
  final out = <int>[];
  var shift = 0, v = 0;
  for (final c in s.split('')) {
    final d = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'.indexOf(c);
    v |= (d & 31) << shift;
    shift += 5;
    if (d & 32 != 0) continue;
    out.add(v & 1 == 1 ? -(v >> 1) : v >> 1);
    shift = v = 0;
  }
  return out;
}

Future<(int, String)> _lynd(List<String> args) async {
  final out = StringBuffer();
  final code = await LynCli.run(args, out: out, err: out);
  return (code, out.toString());
}

Future<int> _freePort() async {
  final s = await ServerSocket.bind('127.0.0.1', 0);
  final port = s.port;
  await s.close();
  return port;
}

void registerDebugTests() {
  group('Debugging', () {
    test('each statement of a handler or local function has a line of its own, which maps to its source line', () {
      final plain = FileCompiler.compileSource(_source, file: _file).jsComponents['Home']!;
      expectNotContains(plain, 'sourceMappingURL');
      final js = _debug(_source);
      expectContains(js, '\n//# sourceURL=lyn:///li_st[id].lynd.Home.js\n');
      final at = _lines(js), gen = js.split('\n');
      for (final line in const [9, 10, 13, 20, 22, 25, 27, 31, 33, 37, 38]) {
        expectTrue(at.containsKey(line), 'line $line is not in the map');
        expectTrue(at[line]!.any((g) => gen[g - 1].contains('(s.n = $line)')), 'line $line: ${at[line]!.map((g) => gen[g - 1])}');
      }
      for (final g in at.values.expand((x) => x)) {
        for (final load in const ['register(', 'texts:', 'attrs:', 'blocks:', 'event:', '__pe.h(']) {
          expectNotContains(gen[g - 1], load, 'runs at page load too');
        }
      }
      String tight(String s) => s.replaceAll(RegExp(r'\s'), '');
      expect(tight(js.substring(0, js.indexOf('//# sourceURL'))), tight(plain));
    });

    test('the map names the file on disk, and has the code of handlers and local functions only', () {
      final map = _mapOf(_debug(_source));
      expect(map['sources'], ['file:///app/ui/li%20st%5Bid%5D.lynd']);
      final content = (map['sourcesContent'] as List).single as String;
      final shown = content.split('\n'), source = _source.split('\n');
      expect(shown.length, source.length);
      expect(shown[8], source[8]);
      expect(shown[19], source[19]);
      for (final word in const ['HIDDEN', 'SERVERONLY', 'SECRETNOTE', 'COMMENT', 'hidden', 'level', 'note']) {
        expectNotContains(content, word);
      }
    });

    test('every component of the examples that has handlers has a map, whose lines have code', () {
      var n = 0;
      for (final example in const ['coop', 'kanban', 'roster', 'site']) {
        final files = Directory('examples/$example/ui').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.lynd')).toList();
        final fns = {for (final f in files) ...Analyzer(f.readAsStringSync(), f.path).analyze().functions.map((x) => x.name)};
        for (final f in files) {
          final source = f.readAsStringSync(), lines = source.split('\n');
          final cf = FileCompiler.compileSource(source, file: f.path, extraServerFns: fns);
          final debug = FileCompiler.withSourceMaps(cf, source, extraServerFns: fns);
          cf.jsComponents.forEach((name, js) {
            if (!js.contains('events: [')) return;
            n++;
            expectTrue(debug.containsKey(name), '${f.path}: <$name> has no source map');
            for (final line in _lines(debug[name]!).keys) {
              expectTrue(RegExp(r'\w').hasMatch(lines[line - 1]) && !lines[line - 1].trimLeft().startsWith('//'), '${f.path}:$line has no code');
            }
          });
        }
      }
      expectTrue(n > 20, 'components with handlers: $n');
    });

    test('only lynd serve in development sends them, only to a browser on this computer, and the code runs', () async {
      final tmp = Directory.systemTemp.createTempSync('lyn_debug_');
      final projects = <LynProject>[];
      try {
        Directory('${tmp.path}/ui/pages').createSync(recursive: true);
        File('${tmp.path}/lyn.json').writeAsStringSync('{}');
        File('${tmp.path}/ui/pages/index.lynd').writeAsStringSync(_source);
        Future<LynProject> start({required bool dev, required bool maps}) async {
          final p = LynProject(LynConfig.load(tmp.path, dev: dev, studio: dev))..sourceMaps = maps;
          projects.add(p);
          final report = p.compileAll();
          if (!report.ok) throw TestFailure('${report.diagnostics}');
          await p.startWorker();
          return p;
        }

        Future<LynResponse> get(LynProject p, String path, [Map<String, String> headers = const {}]) =>
            p.handle(LynRequest(method: 'GET', rawUri: path, headers: headers, remoteAddr: '127.0.0.1'));

        final dev = await start(dev: true, maps: true);
        final page = (await get(dev, '/')).body;
        expectContains(page, 'sourceMappingURL=');
        // The first line of the script is that of the tag
        expectTrue(RegExp(r'<script data-lyn-components( nonce="[^"]*")?>\(\(names, run\)').hasMatch(page), 'the script with a map waits for its modules');
        for (final headers in const [
          {'x-forwarded-for': '8.8.8.8'},
          {'host': 'evil.example'},
        ]) {
          final other = (await get(dev, '/', headers)).body;
          expectNotContains(other, 'sourceMappingURL=');
          expectContains(other, '__lyn.register("Home"');
        }
        final id = (await get(dev, '/_lyn/hmr')).headers['X-Lyn-Project'];
        expect(id, LynProject.projectId(tmp.path));
        expectTrue(RegExp(r'^[0-9a-f]{16}$').hasMatch(id!));
        expectFalse((await get(dev, '/_lyn/hmr', const {'x-forwarded-for': '8.8.8.8'})).headers.containsKey('X-Lyn-Project'));

        final ran = await BrowserSession(runtimeDistDir: BrowserRuntime.resolveDistDir()!).runScript(
          html: page,
          scriptBody: "const t = (id) => document.querySelector(id).textContent; document.querySelector('#a').click(); await flush(); const a = t('#a'); "
              "document.querySelector('#b').click(); await flush(); return { a, b: t('#b') };",
        );
        expect(ran.consoleErrors, []);
        expect([ran.data['a'], ran.data['b']], ['13', '37']);

        // Without them the page is what it always was; production never has any, also when asked for
        final plain = await start(dev: false, maps: false), asked = await start(dev: false, maps: true);
        String script(String html) => RegExp(r'<script data-lyn-components.*?</script>', dotAll: true).firstMatch(html)![0]!;
        final (a, b) = ((await get(plain, '/')).body, (await get(asked, '/')).body);
        expect(script(a), script(b));
        expectNotContains(b, 'sourceMappingURL=');
        expectNotContains(File('${asked.lastBundlePath}').readAsStringSync(), 'debugJs');
        expectContains(script(a), FileCompiler.compileSource(_source, file: _file).jsComponents['Home']!);
        expectFalse((await get(plain, '/_lyn/hmr')).headers.containsKey('X-Lyn-Project'));
      } finally {
        for (final p in projects) {
          p.dispose();
        }
        tmp.deleteSync(recursive: true);
      }
    });

    test('lynd new writes launch.json, tasks.json and settings.json, which fit together and lynd serve', () async {
      final tmp = Directory.systemTemp.createTempSync('lyn_vscode_');
      Process? first;
      ServerSocket? stranger;
      try {
        final app = '${tmp.path}/app', other = '${tmp.path}/other';
        expect((await _lynd(['new', app])).$1, 0);
        expect((await _lynd(['new', other])).$1, 0);
        String text(String name) => File('$app/.vscode/$name').readAsStringSync();
        Map<String, dynamic> read(String name) => jsonDecode(text(name)) as Map<String, dynamic>;
        expect(read('settings.json')['debug.allowBreakpointsEverywhere'], true);
        final tasks = {for (final t in read('tasks.json')['tasks'] as List) (t as Map)['label']: t};
        final configs = (read('launch.json')['configurations'] as List).cast<Map<String, dynamic>>();
        expect(configs.map((c) => c['name']).toList(), ['Lyn: browser only']);
        expect(configs.single['url'], 'http://127.0.0.1:8080');
        final task = tasks[configs.single['preLaunchTask']] as Map;
        expect(task['command'], 'lynd serve --reuse');
        final matcher = task['problemMatcher'] as Map;
        RegExp((matcher['pattern'] as Map)['regexp'] as String);
        final ready = RegExp((matcher['background'] as Map)['endsPattern'] as String);

        // The files in docs/editors.md are these
        final docs = File('docs/editors.md').readAsStringSync();
        for (final name in const ['launch.json', 'tasks.json', 'settings.json']) {
          expectContains(docs, '```json\n${text(name).trim()}\n```', '$name in the docs');
        }

        // What serve really prints: a taken port ends no wait
        stranger = await ServerSocket.bind('127.0.0.1', 0);
        unawaited(stranger.forEach((s) => s.destroy()));
        for (final reuse in const [<String>[], ['--reuse']]) {
          final (code, out) = await _lynd(['serve', app, '--port', '${stranger.port}', ...reuse]);
          expect(code, 1);
          expectContains(out, "Can't listen on 127.0.0.1:${stranger.port}");
          expectContains(out, 'Choose another port with --port.');
          expectFalse(ready.hasMatch(out), out);
        }

        final port = await _freePort();
        first = await Process.start('bin/lynd', ['serve', app, '--reuse', '--port', '$port']);
        unawaited(first.stderr.drain<void>());
        final lines = first.stdout.transform(utf8.decoder).transform(const LineSplitter()).asBroadcastStream();
        final head = await lines.firstWhere((l) => l.startsWith('Lyn Dart')).timeout(const Duration(seconds: 60));
        expectTrue(ready.hasMatch(head), head);
        expectContains(head, 'running at http://127.0.0.1:$port');
        final (code, out) = await _lynd(['serve', app, '--reuse', '--port', '$port']);
        expect(code, 0, out);
        expectTrue(ready.hasMatch(out) && out.contains('already running at http://127.0.0.1:$port'), out);
        expect((await _lynd(['serve', app, '--port', '$port'])).$1, 1);
        final (no, why) = await _lynd(['serve', other, '--reuse', '--port', '$port']);
        expect(no, 1);
        expectContains(why, "Can't listen on 127.0.0.1:$port");
      } finally {
        first?.kill();
        await first?.exitCode;
        await stranger?.close();
        tmp.deleteSync(recursive: true);
      }
    });
  });
}
