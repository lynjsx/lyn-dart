/// Dev Error Page mapped back to exact `.lynd` source lines (off in production — H-02).
library;

import 'dart:io';
import '../config/env.dart';
import '../core/errors.dart';
import '../http/response.dart';
import '../runtime/html.dart';
import '../runtime/source_map.dart';

class DevErrorPage {
  static LynResponse render(Object error, StackTrace stack, {bool dev = false}) {
    // H-02: Never render stack traces or source code in production!
    if (!dev || Env.isProduction()) {
      return LynResponse.html(
        '<!doctype html><html><head><title>Internal Server Error</title></head>'
        '<body><h1>500 Internal Server Error</h1><p>Something went wrong.</p></body></html>',
        status: 500,
      );
    }

    String file = '';
    int line = 0;
    int col = 0;
    String title = error.runtimeType.toString();
    String msg = error.toString();

    if (error is DartErrors && error.errors.isNotEmpty) {
      final first = error.errors.first;
      file = first.file;
      line = first.line;
      title = 'CompileError';
      msg = first.message;
    } else if (error is CompileError) {
      file = error.file;
      line = error.line;
      col = error.column;
      title = 'CompileError';
      msg = error.message;
    } else {
      final mapped = LynSourceMap.mapStackTrace(stack);
      if (mapped != null) {
        file = mapped.sourceFile;
        line = mapped.line;
      }
    }

    final excerpt = _readExcerpt(file, line);
    final html = '''<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Lyn error</title>
  <style>
    body{margin:0;background:#111318;color:#e5e7eb;font:14px/1.6 ui-monospace,SFMono-Regular,Menlo,monospace}
    header{background:#1c1917;border-bottom:3px solid #ef4444;padding:20px 28px}
    h1{margin:0 0 6px;color:#fca5a5;font-size:18px}
    .loc{color:#94a3b8;font-size:13px}
    main{padding:24px 28px;max-width:1080px}
    pre{background:#181b22;border:1px solid #2b3040;border-radius:8px;padding:16px;overflow:auto;color:#f1f5f9}
    .hl{background:rgba(239,68,68,.22);display:block;color:#fecaca}
  </style>
</head>
<body>
  <header>
    <h1>${Html.escape(title)}: ${Html.escape(msg)}</h1>
    ${file.isNotEmpty ? '<div class="loc">${Html.escape(file)}${line > 0 ? ':$line${col > 0 ? ':$col' : ''}' : ''}</div>' : ''}
  </header>
  <main>
    <pre>${Html.escape(error is CompileError || error is DartErrors ? error.toString() : '$title: $msg')}</pre>
    ${excerpt.isNotEmpty ? '<h3>Source (.lynd)</h3><pre>$excerpt</pre>' : ''}
    ${'$stack'.isEmpty ? '' : '<h3>Stack Trace</h3><pre>${Html.escape(stack.toString())}</pre>'}
  </main>
</body>
</html>''';

    return LynResponse.html(html, status: 500);
  }

  static String _readExcerpt(String file, int focusLine) {
    if (file.isEmpty || focusLine <= 0) return '';
    final f = File(file);
    if (!f.existsSync()) return '';
    final lines = f.readAsLinesSync();
    final start = (focusLine - 5).clamp(1, lines.length);
    final end = (focusLine + 5).clamp(1, lines.length);
    final sb = StringBuffer();
    for (var l = start; l <= end; l++) {
      final numStr = l.toString().padLeft(4);
      final row = '$numStr | ${Html.escape(lines[l - 1])}';
      if (l == focusLine) {
        sb.write('<span class="hl">&gt;$row</span>');
      } else {
        sb.writeln(' $row');
      }
    }
    return sb.toString();
  }
}
