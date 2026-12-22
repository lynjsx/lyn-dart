/// `lynd lsp` reports what the Dart analyzer says about the code a `.lynd` file compiles to, at the file's own lines.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/src/lsp/host_check.dart';
import 'package:lyn_dart/src/lsp/lsp_server.dart';
import 'harness.dart';

const _page = '''LynNode Index() {
  final name = 'Ana';
  final text = greeting(name);
  return <p>{text}</p>;
}
''';

const _helpers = '''String greeting(String who) {
  return 'Hello, ' + who;
}
''';

/// An app with a page that calls a function of another file.
Directory _app() {
  final dir = Directory.systemTemp.createTempSync('lynd_lsp_app_');
  File('${dir.path}/lyn.json').writeAsStringSync('{}');
  Directory('${dir.path}/ui/pages').createSync(recursive: true);
  Directory('${dir.path}/ui/lib').createSync(recursive: true);
  File('${dir.path}/ui/pages/Index.lynd').writeAsStringSync(_page);
  File('${dir.path}/ui/lib/helpers.lynd').writeAsStringSync(_helpers);
  return dir;
}

void registerLspHostCheckTests() {
  group('LSP: the Dart analyzer on the generated code', () {
    test('an undefined name and a trailing + are errors at their lines; the clean page and other files have none', () async {
      final app = _app();
      final check = HostCheck();
      try {
        final page = '${app.path}/ui/pages/Index.lynd';
        expect(await check.diagnostics(page, _page), <dynamic>[], 'clean page (it calls a function of another file)');

        final undefined = await check.diagnostics(page, _page.replaceFirst('greeting(name)', 'greeting(nosuchvar)'));
        expect(undefined.length, 1, '$undefined');
        expect((undefined.single['range'] as Map)['start'], {'line': 2, 'character': 24});
        expect(undefined.single['severity'], 1);
        expectContains(undefined.single['message'].toString(), "Undefined name 'nosuchvar'");

        final plus = await check.diagnostics(page, _page.replaceFirst("'Ana';", "'Ana' +;"));
        expectTrue(plus.isNotEmpty, 'a trailing + is reported');
        for (final d in plus) {
          expect(((d['range'] as Map)['start'] as Map)['line'], 1, '$plus');
          expect(d['severity'], 1);
        }

        final helpers = '${app.path}/ui/lib/helpers.lynd';
        expect(await check.diagnostics(helpers, _helpers), <dynamic>[]);
        final typo = await check.diagnostics(helpers, _helpers.replaceFirst('+ who', '+ whom'));
        expect(typo.map((d) => ((d['range'] as Map)['start'] as Map)['line']).toList(), [1], '$typo');
      } finally {
        check.dispose();
        app.deleteSync(recursive: true);
      }
    });

    test('a file outside an app is checked alone, and a file Lyn rejects gets no analyzer findings', () async {
      final dir = Directory.systemTemp.createTempSync('lynd_lsp_single_');
      final check = HostCheck();
      try {
        final path = '${dir.path}/Card.lynd';
        const card = 'LynNode Card({String title = \'\'}) {\n  final upper = title.toUpperCase();\n  return <h2>{upper}</h2>;\n}\n';
        expect(await check.diagnostics(path, card), <dynamic>[]);
        final bad = await check.diagnostics(path, card.replaceFirst('title.toUpperCase()', 'titel.toUpperCase()'));
        expect(bad.map((d) => ((d['range'] as Map)['start'] as Map)['line']).toList(), [1], '$bad');
        expect(await check.diagnostics(path, 'LynNode Bad( {\n'), <dynamic>[]);
      } finally {
        check.dispose();
        dir.deleteSync(recursive: true);
      }
    });

    test('the example apps and the UI kit components have no analyzer findings', () async {
      final check = HostCheck();
      try {
        for (final root in ['examples', 'lib/src/ui/components']) {
          for (final f in Directory(root).listSync(recursive: true).whereType<File>()) {
            if (!f.path.endsWith('.lynd') || f.path.contains('.lyn-cache')) continue;
            final found = await check.diagnostics(f.absolute.path, f.readAsStringSync());
            expect(found, <dynamic>[], f.path);
          }
        }
      } finally {
        check.dispose();
      }
    });

    test('without dart the server reports only Lyn\'s own findings, and says so once', () async {
      final logged = <String>[];
      final check = HostCheck(dart: '/no/such/dart', log: logged.add);
      final app = _app();
      try {
        final page = '${app.path}/ui/pages/Index.lynd';
        expect(await check.diagnostics(page, _page.replaceFirst('name)', 'nosuchvar)')), <dynamic>[]);
        expect(await check.diagnostics(page, _page.replaceFirst('name)', 'nosuchvar)')), <dynamic>[]);
        expectTrue(check.disabled);
        expect(logged.length, 1, '$logged');
      } finally {
        check.dispose();
        app.deleteSync(recursive: true);
      }
    });

    test('the server publishes the analyzer\'s findings after Lyn\'s, for the text the editor sent', () async {
      final app = _app();
      final sent = <Map<String, dynamic>>[];
      final lsp = LspServer(send: sent.add, debounce: const Duration(milliseconds: 10));
      try {
        final uri = Uri.file('${app.path}/ui/pages/Index.lynd').toString();
        final first = lsp.handleMessage({
          'jsonrpc': '2.0',
          'method': 'textDocument/didOpen',
          'params': {
            'textDocument': {'uri': uri, 'version': 1, 'text': _page.replaceFirst('greeting(name)', 'greeting(nosuchvar)')},
          },
        });
        expect((first?['params'] as Map)['diagnostics'], <dynamic>[], "Lyn's compiler finds nothing");
        await lsp.whenIdle();
        expect(sent.length, 1, '$sent');
        final diags = (sent.single['params'] as Map)['diagnostics'] as List;
        expect(diags.length, 1, '$diags');
        expect((((diags.single as Map)['range'] as Map)['start'] as Map)['line'], 2);

        lsp.handleMessage({
          'jsonrpc': '2.0',
          'method': 'textDocument/didChange',
          'params': {
            'textDocument': {'uri': uri, 'version': 2},
            'contentChanges': [
              {'text': _page},
            ],
          },
        });
        await lsp.whenIdle();
        expect((sent.last['params'] as Map)['diagnostics'], <dynamic>[], 'fixed');
      } finally {
        lsp.hostCheck.dispose();
        app.deleteSync(recursive: true);
      }
    });

    test('the analyzer\'s lines: infos, other files, lines Lyn wrote and repeats are left out; \| is a |', () {
      final dir = Directory.systemTemp.createTempSync('lynd_lsp_map_');
      try {
        final module = '${dir.path}/Page.dart';
        File(module).writeAsStringSync('// made by Lyn\n    final n = nosuch;\n    final s = other + 1;\n    x();\n');
        const source = 'LynNode Page() {\n  final n = nosuch;\n  final s = other + 1;\n  y(); x();\n}\n';
        // generated line -> .lynd line (0: Lyn's own)
        final lineMap = [0, 0, 2, 3, 4];
        String line(String severity, int genLine, int col, int len, String message, {String? file}) =>
            '$severity|COMPILE_TIME_ERROR|CODE_$genLine|${file ?? module}|$genLine|$col|$len|$message';
        final out = [
          line('ERROR', 2, 15, 6, "Undefined name 'nosuch'."),
          line('ERROR', 2, 15, 6, "Undefined name 'nosuch'."), // (twice)
          line('WARNING', 3, 15, 5, r'a \| b'),
          line('INFO', 3, 5, 1, 'a lint'),
          line('ERROR', 1, 1, 2, 'in what Lyn wrote'),
          line('ERROR', 9, 1, 2, 'past the end'),
          line('ERROR', 2, 1, 2, 'in another file', file: '${dir.path}/Other.dart'),
          line('ERROR', 4, 5, 1, 'x is found in the line'),
          line('ERROR', 4, 30, 3, 'a column past the line'),
          'not|enough|fields',
          '',
        ].join('\n');
        final found = HostCheck.mapFindings(out, module, lineMap, source);
        expect(found.map((d) => [(d['range'] as Map)['start'], (d['range'] as Map)['end'], d['severity'], d['message']]).toList(), [
          [{'line': 1, 'character': 12}, {'line': 1, 'character': 18}, 1, "Undefined name 'nosuch'."],
          [{'line': 2, 'character': 12}, {'line': 2, 'character': 17}, 2, 'a | b'],
          [{'line': 3, 'character': 7}, {'line': 3, 'character': 8}, 1, 'x is found in the line'],
          [{'line': 3, 'character': 2}, {'line': 3, 'character': 11}, 1, 'a column past the line'],
        ]);
        expect(found.first['source'], 'dart');
        expect(found.first['code'], 'code_2');
        // (without the generated file: the whole line)
        File(module).deleteSync();
        final whole = HostCheck.mapFindings(line('ERROR', 2, 15, 6, 'x'), module, lineMap, source);
        expect((whole.single['range'] as Map)['start'], {'line': 1, 'character': 2});
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('text in any script, Windows line ends and a long page give the place the editor counts', () async {
      final app = _app();
      final check = HostCheck();
      try {
        final page = '${app.path}/ui/pages/Index.lynd';
        // (editors count UTF-16 units: the thumb is two)
        final accents = _page.replaceFirst("final text = greeting(name);", "final text = greeting('Zoë — 👍') + nosuchvar;");
        final found = await check.diagnostics(page, accents);
        expect(found.length, 1, '$found');
        final at = "  final text = greeting('Zoë — 👍') + ".length;
        expect((found.single['range'] as Map)['start'], {'line': 2, 'character': at});
        expect((found.single['range'] as Map)['end'], {'line': 2, 'character': at + 'nosuchvar'.length});

        final crlf = await check.diagnostics(page, _page.replaceFirst('greeting(name)', 'greeting(nosuchvar)').replaceAll('\n', '\r\n'));
        expect(crlf.map((d) => (d['range'] as Map)['start']).toList(), [
          {'line': 2, 'character': 24},
        ], '$crlf');
        expect(await check.diagnostics(page, _page.replaceAll('\n', '\r\n')), <dynamic>[]);

        final filler = [for (var i = 0; i < 4000; i++) "  print('line $i');\n"].join();
        final long = _page.replaceFirst('  final text', '$filler  final text').replaceFirst('greeting(name)', 'greeting(nosuchvar)');
        final far = await check.diagnostics(page, long);
        final lines = far.map((d) => ((d['range'] as Map)['start'] as Map)['line']).toList();
        expect(lines.length == 1 ? lines : lines.take(3).toList(), [4002]);
      } finally {
        check.dispose();
        app.deleteSync(recursive: true);
      }
    });

    test('an app\'s own packages are used, a broken package list or lyn.json gives nothing more', () async {
      final app = _app();
      final check = HostCheck();
      try {
        final page = '${app.path}/ui/pages/Index.lynd';
        final undefined = _page.replaceFirst('greeting(name)', 'greeting(nosuchvar)');
        final tool = Directory('${app.path}/.dart_tool')..createSync();
        final config = File('${tool.path}/package_config.json');
        config.writeAsStringSync(jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': 'lyn_dart',
              'rootUri': Directory.current.absolute.uri.toString(),
              'packageUri': 'lib/',
              'languageVersion': '3.5',
            },
          ],
        }));
        expect(await check.diagnostics(page, _page), <dynamic>[]);
        expect((await check.diagnostics(page, undefined)).length, 1);
        // (it names lyn_dart, but isn't JSON: the package of this Lyn is used)
        config.writeAsStringSync('{"lyn_dart"');
        expect((await check.diagnostics(page, undefined)).length, 1);
        // Lyn reports a lyn.json it can't read
        File('${app.path}/lyn.json').writeAsStringSync('{');
        expect(await check.diagnostics(page, undefined), <dynamic>[]);
      } finally {
        check.dispose();
        app.deleteSync(recursive: true);
      }
    });

    test('an analyzer that takes too long is stopped, and says so', () async {
      if (Platform.isWindows) return; // (the stand-in is a shell script)
      final dir = Directory.systemTemp.createTempSync('lynd_lsp_slow_');
      final logged = <String>[];
      final slow = File('${dir.path}/dart')..writeAsStringSync('#!/bin/sh\nexec sleep 30\n');
      Process.runSync('chmod', ['+x', slow.path]);
      final check = HostCheck(dart: slow.path, timeout: const Duration(milliseconds: 500), log: logged.add);
      final app = _app();
      try {
        final page = '${app.path}/ui/pages/Index.lynd';
        final sw = Stopwatch()..start();
        expect(await check.diagnostics(page, _page), <dynamic>[]);
        expectTrue(sw.elapsed < const Duration(seconds: 10), '${sw.elapsed}');
        expect(logged.length, 1, '$logged');
        expectContains(logged.single, 'took longer than');
        expectFalse(check.disabled, 'the next check runs again');
      } finally {
        check.dispose();
        app.deleteSync(recursive: true);
        dir.deleteSync(recursive: true);
      }
    });

    test('a result for an older text is dropped, close clears the file, and Lyn\'s error replaces the analyzer\'s', () async {
      final fake = _FakeCheck();
      final sent = <Map<String, dynamic>>[];
      final lsp = LspServer(send: sent.add, hostCheck: fake, debounce: const Duration(milliseconds: 10));
      const uri = 'file:///app/ui/pages/Index.lynd';
      List<dynamic> diags(Map<String, dynamic>? m) => (m?['params'] as Map)['diagnostics'] as List;

      lsp.handleMessage(_open(uri, 'one'));
      await fake.started.first;
      // a newer text while the first one is checked: the first result isn't published
      lsp.handleMessage(_change(uri, 'two'));
      fake.finish('one');
      await fake.started.first;
      fake.finish('two');
      await lsp.whenIdle();
      expect(sent.map(diags).toList(), [
        [_diag('two')],
      ]);
      expect(fake.checked, ['one', 'two']);

      // the analyzer's findings stay until it has looked at the next text
      final next = lsp.handleMessage(_change(uri, 'three'));
      expect(diags(next), [_diag('two')]);
      await fake.started.first;
      // closed while it is checked: nothing for it, and nothing shown
      final closed = lsp.handleMessage({
        'jsonrpc': '2.0',
        'method': 'textDocument/didClose',
        'params': {
          'textDocument': {'uri': uri},
        },
      });
      expect(diags(closed), <dynamic>[]);
      fake.finish('three');
      await lsp.whenIdle();
      expect(sent.length, 1, '$sent');

      // Lyn's own error at once, and no analyzer (nor the findings it had)
      final broken = lsp.handleMessage(_open(uri, 'LynNode Index() {\n  return <p>x</b>;\n}\n'));
      expect(diags(broken).length, 1);
      expect((diags(broken).single as Map)['source'] != 'dart', true);
      await lsp.whenIdle();
      expect(fake.checked, ['one', 'two', 'three']);

      // saved: checked at once, with the text it was sent or the one it has
      lsp.handleMessage(_open(uri, 'four'));
      await fake.started.first;
      fake.finish('four');
      await lsp.whenIdle();
      lsp.handleMessage({
        'jsonrpc': '2.0',
        'method': 'textDocument/didSave',
        'params': {
          'textDocument': {'uri': uri},
          'text': 'five',
        },
      });
      await fake.started.first;
      fake.finish('five');
      lsp.handleMessage({
        'jsonrpc': '2.0',
        'method': 'textDocument/didSave',
        'params': {
          'textDocument': {'uri': uri},
        },
      });
      await fake.started.first;
      fake.finish('five');
      await lsp.whenIdle();
      expect(fake.checked, ['one', 'two', 'three', 'four', 'five', 'five']);
      // (a save of a file it doesn't have, or without a file)
      expect(
          lsp.handleMessage({
            'jsonrpc': '2.0',
            'method': 'textDocument/didSave',
            'params': {
              'textDocument': {'uri': 'file:///other.lynd'},
            },
          }),
          null);
      expect(lsp.handleMessage({'jsonrpc': '2.0', 'method': 'textDocument/didSave', 'params': {}}), null);

      // a check that fails gives no findings, and the server goes on
      fake.fail = true;
      lsp.handleMessage(_change(uri, 'six'));
      await fake.started.first;
      fake.finish('six');
      await lsp.whenIdle();
      expect(diags(sent.last), <dynamic>[]);

      // a file that isn't on disk (untitled:) isn't checked, nor is anything without send
      final checks = fake.checked.length;
      lsp.handleMessage(_open('untitled:Untitled-1', 'seven'));
      final quiet = LspServer(hostCheck: fake);
      quiet.handleMessage(_open(uri, 'eight'));
      await lsp.whenIdle();
      await quiet.whenIdle();
      expect(fake.checked.length, checks);
      lsp.handleMessage({'jsonrpc': '2.0', 'method': 'exit'});
      expectTrue(fake.disposed);
    });

    test('symbols, definitions, hover on a browser helper, and a method it doesn\'t know', () {
      final lsp = LspServer();
      const uri = 'file:///tmp/symbols.lynd';
      const text = 'String shout(String s) {\n  return s;\n}\n\nLynNode Card() {\n  final t = upper(shout(\'x\'));\n  return <p>{t}</p>;\n}\n';
      lsp.handleMessage(_open(uri, text));
      Map<String, dynamic>? ask(String method, [Map<String, dynamic>? position]) => lsp.handleMessage({
            'jsonrpc': '2.0',
            'id': 9,
            'method': method,
            'params': {
              'textDocument': {'uri': uri},
              if (position != null) 'position': position,
            },
          });
      final symbols = (ask('textDocument/documentSymbol')?['result'] as List).map((s) => [(s as Map)['name'], ((s['range'] as Map)['start'] as Map)['line']]).toList();
      expect(symbols, [
        ['Card', 4],
        ['shout', 0],
      ]);
      final toShout = ask('textDocument/definition', {'line': 5, 'character': 20})?['result'] as Map?;
      expect(((toShout?['range'] as Map)['start'] as Map)['line'], 0, '$toShout');
      final toCard = ask('textDocument/definition', {'line': 4, 'character': 10})?['result'] as Map?;
      expect(((toCard?['range'] as Map)['start'] as Map)['line'], 4, '$toCard');
      expect(ask('textDocument/definition', {'line': 6, 'character': 2})?['result'], null);
      final helper = ask('textDocument/hover', {'line': 5, 'character': 13})?['result'] as Map?;
      expectContains('$helper', 'Dart-in-the-browser helper');
      expect((ask('textDocument/rename')?['error'] as Map)['code'], -32601);
      expect(lsp.handleMessage({'jsonrpc': '2.0', 'method': 'textDocument/somethingElse'}), null);
    });

    test('over stdin and stdout: bytes counted as sent, and what was sent last is still checked at the end', () async {
      final app = _app();
      final out = BytesBuilder();
      final page = '${app.path}/ui/pages/Index.lynd';
      final uri = Uri.file(page).toString();
      String frame(Map<String, dynamic> m) {
        final body = utf8.encode(jsonEncode(m));
        return 'Content-Length: ${body.length}\r\n\r\n${utf8.decode(body)}';
      }

      final input = utf8.encode([
        frame({'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {}}),
        // (a header without a length is skipped)
        'X-Nothing: 1\r\n\r\n',
        frame({
          'jsonrpc': '2.0',
          'method': 'textDocument/didOpen',
          'params': {
            'textDocument': {'uri': uri, 'text': _page.replaceFirst("'Ana'", "'Zoë — 👍'").replaceFirst('greeting(name)', 'greeting(nosuchvar)')},
          },
        }),
        frame({'jsonrpc': '2.0', 'id': 2, 'method': 'shutdown'}),
      ].join());
      final lsp = LspServer(debounce: const Duration(milliseconds: 10));
      try {
        await IOOverrides.runZoned(
          () async {
            // (in two parts, cut inside a character)
            await lsp.serveStdio();
            await lsp.whenIdle();
          },
          stdin: () => _FakeStdin([input.sublist(0, 300), input.sublist(300)]),
          stdout: () => _FakeStdout(out),
        );
        final messages = _frames(out.takeBytes());
        expect(messages.where((m) => m['id'] != null).map((m) => m['id']).toList(), [1, 2]);
        final published = messages.where((m) => m['method'] == 'textDocument/publishDiagnostics').toList();
        expect(published.length, 2, '$published');
        expect((published.first['params'] as Map)['diagnostics'], <dynamic>[]);
        final last = (published.last['params'] as Map)['diagnostics'] as List;
        expectContains('$last', "Undefined name 'nosuchvar'");
      } finally {
        lsp.hostCheck.dispose();
        app.deleteSync(recursive: true);
      }
    });
  });
}

Map<String, dynamic> _open(String uri, String text) => {
      'jsonrpc': '2.0',
      'method': 'textDocument/didOpen',
      'params': {
        'textDocument': {'uri': uri, 'version': 1, 'text': text},
      },
    };

Map<String, dynamic> _change(String uri, String text) => {
      'jsonrpc': '2.0',
      'method': 'textDocument/didChange',
      'params': {
        'textDocument': {'uri': uri},
        'contentChanges': [
          {'text': text},
        ],
      },
    };

Map<String, dynamic> _diag(String text) => {'source': 'dart', 'message': text};

/// A stand-in for the analyzer: each check waits until the test finishes it. (The texts are words that Lyn's compiler
/// accepts as a file.)
class _FakeCheck extends HostCheck {
  final _started = StreamController<String>.broadcast();
  final _waiting = <String, Completer<void>>{};
  final checked = <String>[];
  bool fail = false;
  bool disposed = false;

  _FakeCheck() : super(log: (_) {});

  Stream<String> get started => _started.stream;

  void finish(String text) => _waiting.remove(text)!.complete();

  @override
  Future<List<Map<String, dynamic>>> diagnostics(String path, String text) async {
    checked.add(text);
    final done = _waiting[text] = Completer<void>();
    _started.add(text);
    await done.future;
    if (fail) throw StateError('the analyzer broke');
    return [_diag(text)];
  }

  @override
  void dispose() => disposed = true;
}

class _FakeStdin extends Stream<List<int>> implements Stdin {
  final List<List<int>> chunks;
  _FakeStdin(this.chunks);

  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      Stream<List<int>>.fromIterable(chunks).listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeStdout implements Stdout {
  final BytesBuilder out;
  _FakeStdout(this.out);

  @override
  void write(Object? object) => out.add(utf8.encode('$object'));

  @override
  void add(List<int> data) => out.add(data);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The messages in what the server wrote, each read with the number of bytes it says.
List<Map<String, dynamic>> _frames(List<int> bytes) {
  final messages = <Map<String, dynamic>>[];
  var i = 0;
  while (i < bytes.length) {
    final head = ascii.decode(bytes.sublist(i, i + 40).takeWhile((b) => b != 13).toList());
    final length = int.parse(head.split(':').last.trim());
    final start = i + head.length + 4;
    messages.add(jsonDecode(utf8.decode(bytes.sublist(start, start + length))) as Map<String, dynamic>);
    i = start + length;
  }
  return messages;
}
