/// `lynd lsp` reports what the Dart analyzer says about the code a `.lynd` file compiles to, at the file's own lines.
library;

import 'dart:io';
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
  });
}
