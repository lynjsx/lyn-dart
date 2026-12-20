/// Built-in LSP 3.17 Language Server (`lynd lsp`) over JSON-RPC 2.0 stdin/stdout:
/// - Live `.lynd` compiler & security diagnostics (`publishDiagnostics`)
/// - Context-aware completions (annotations, Lyn APIs, Dart-in-browser helpers, JSX tags)
/// - Hover documentation, Document Symbols, and Go-to-Definition
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../compiler/analyzer.dart';
import '../compiler/dart_to_js.dart';
import '../compiler/file_compiler.dart';
import '../core/errors.dart';
import '../version.dart';

class LspServer {
  final Map<String, String> _documents = {};
  final Map<String, Analysis> _analyses = {};
  bool _shutdownRequested = false;

  /// Pure request handler (easily unit-testable without stdio pipes!).
  Map<String, dynamic>? handleMessage(Map<String, dynamic> msg) {
    final id = msg['id'];
    final method = msg['method']?.toString() ?? '';
    final params = msg['params'] is Map
        ? Map<String, dynamic>.from(msg['params'] as Map)
        : <String, dynamic>{};

    switch (method) {
      case 'initialize':
        return _reply(id, {
          'capabilities': {
            'textDocumentSync': 1, // Full sync
            'completionProvider': {
              'triggerCharacters': ['@', '<', '.', '('],
            },
            'hoverProvider': true,
            'documentSymbolProvider': true,
            'definitionProvider': true,
          },
          'serverInfo': {'name': 'lyn-dart-lsp', 'version': lynVersion},
        });
      case 'initialized':
        return null;
      case 'shutdown':
        _shutdownRequested = true;
        return _reply(id, null);
      case 'exit':
        return null;
      case 'textDocument/didOpen':
        final td = params['textDocument'] as Map?;
        if (td != null) {
          final uri = td['uri'].toString();
          final text = td['text']?.toString() ?? '';
          _documents[uri] = text;
          return _publishDiagnostics(uri, text);
        }
        return null;
      case 'textDocument/didChange':
        final td = params['textDocument'] as Map?;
        final changes = params['contentChanges'] as List?;
        if (td != null && changes != null && changes.isNotEmpty) {
          final uri = td['uri'].toString();
          final text = (changes.last as Map)['text']?.toString() ?? '';
          _documents[uri] = text;
          return _publishDiagnostics(uri, text);
        }
        return null;
      case 'textDocument/didClose':
        final td = params['textDocument'] as Map?;
        if (td != null) {
          final uri = td['uri'].toString();
          _documents.remove(uri);
          _analyses.remove(uri);
        }
        return null;
      case 'textDocument/completion':
        return _reply(id, {'isIncomplete': false, 'items': _completions()});
      case 'textDocument/hover':
        return _reply(id, _hover(params));
      case 'textDocument/documentSymbol':
        return _reply(id, _documentSymbols(params));
      case 'textDocument/definition':
        return _reply(id, _definition(params));
      default:
        if (id != null) {
          return {
            'jsonrpc': '2.0',
            'id': id,
            'error': {'code': -32601, 'message': 'Method not found: $method'},
          };
        }
        return null;
    }
  }

  Map<String, dynamic> _publishDiagnostics(String uri, String text) {
    final diags = <Map<String, dynamic>>[];
    try {
      final cf = FileCompiler.compileSource(text, file: uri);
      _analyses[uri] = cf.analysis;
    } on CompileError catch (e) {
      final line = (e.line - 1).clamp(0, 1000000);
      final col = (e.column - 1).clamp(0, 1000000);
      diags.add({
        'range': {
          'start': {'line': line, 'character': col},
          'end': {'line': line, 'character': col + 1},
        },
        'severity': 1,
        'source': 'lyn-dart',
        'message': e.message,
      });
    } catch (e) {
      diags.add({
        'range': {
          'start': {'line': 0, 'character': 0},
          'end': {'line': 0, 'character': 1},
        },
        'severity': 1,
        'source': 'lyn-dart',
        'message': e.toString(),
      });
    }
    return {
      'jsonrpc': '2.0',
      'method': 'textDocument/publishDiagnostics',
      'params': {'uri': uri, 'diagnostics': diags},
    };
  }

  List<Map<String, dynamic>> _completions() => [
        // Reactive primitives
        {'label': 'state', 'kind': 3, 'detail': 'T state<T>(T initial)', 'documentation': 'Declares reactive component state.'},
        {'label': 'context', 'kind': 3, 'detail': 'T context<T>(String key, T fallback)', 'documentation': 'Shared reactive context across islands.'},
        {'label': 'live', 'kind': 3, 'detail': 'T live<T>(String channel, T initial)', 'documentation': 'Realtime subscription backed by SSE/Redis/Mercure.'},
        {'label': 'call', 'kind': 3, 'detail': 'call(urlOrFn, ...)', 'documentation': 'Reactive fetch/upload/Promise wrapper with progress & abort.'},
        {'label': 'navigate', 'kind': 3, 'detail': 'navigate(String url, {shallow, replace, reload})', 'documentation': 'SPA navigation helper.'},
        {'label': 'isAllowed', 'kind': 3, 'detail': 'bool isAllowed(String permission)', 'documentation': 'Checks Granular RBAC permission key.'},
        // Annotations
        {'label': '@Route', 'kind': 7, 'detail': "@Route('/path', methods: ['GET'])"},
        {'label': '@Auth', 'kind': 7, 'detail': "@Auth('ability')"},
        {'label': '@Permission', 'kind': 7, 'detail': "@Permission('key', label: '...')"},
        {'label': '@RateLimit', 'kind': 7, 'detail': '@RateLimit(max: 60, perSeconds: 60)'},
        {'label': '@Admin', 'kind': 7, 'detail': "@Admin(group: 'Ops', view: 'table')"},
        {'label': '@Service', 'kind': 7, 'detail': "@Service('billing')"},
        {'label': '@Middleware', 'kind': 7, 'detail': '@Middleware(MyMiddleware)'},
        // Dart-in-the-browser helpers
        for (final fn in DartToJs.dartFuncs)
          {'label': fn, 'kind': 3, 'detail': 'Dart-in-the-browser stdlib (__pe.dart.$fn)'},
      ];

  Map<String, dynamic>? _hover(Map<String, dynamic> params) {
    final uri = (params['textDocument'] as Map?)?['uri']?.toString();
    final pos = params['position'] as Map?;
    if (uri == null || pos == null) return null;
    final text = _documents[uri];
    if (text == null) return null;
    final word = _wordAt(text, (pos['line'] as num).toInt(), (pos['character'] as num).toInt());
    if (word.isEmpty) return null;

    const docs = {
      'state': '`state(initial)` — Reactive component state variable (synced to browser island).',
      'context': '`context(key, default)` — Shared reactive state across all islands on the page.',
      'live': '`live(channel, initial)` or `live(loader())` — Realtime SSE/Redis/Mercure subscription.',
      'call': '`call(urlOrFn, ...)` — Reactive async/upload wrapper exposing data, status, error, loading, progress, run.',
      'isAllowed': '`isAllowed(key)` — Evaluates Granular RBAC permission (SSR + browser parity).',
      'navigate': '`navigate(url, shallow: ..., reload: ...)` — SPA navigation & shallow URL updates.',
    };
    if (docs.containsKey(word)) {
      return {'contents': {'kind': 'markdown', 'value': docs[word]}};
    }
    if (DartToJs.dartFuncs.contains(word)) {
      return {'contents': {'kind': 'markdown', 'value': '`$word(...)` — Tree-shaken Dart-in-the-browser helper (`__pe.dart.$word`).'}};
    }
    return null;
  }

  List<Map<String, dynamic>> _documentSymbols(Map<String, dynamic> params) {
    final uri = (params['textDocument'] as Map?)?['uri']?.toString();
    if (uri == null) return const [];
    final analysis = _analyses[uri];
    if (analysis == null) return const [];
    final out = <Map<String, dynamic>>[];
    for (final c in analysis.components) {
      final line = (c.line - 1).clamp(0, 1000000);
      out.add({
        'name': c.name,
        'kind': 5, // Class / Component
        'range': {'start': {'line': line, 'character': 0}, 'end': {'line': line, 'character': c.name.length}},
        'selectionRange': {'start': {'line': line, 'character': 0}, 'end': {'line': line, 'character': c.name.length}},
      });
    }
    for (final f in analysis.functions) {
      final line = (f.line - 1).clamp(0, 1000000);
      out.add({
        'name': f.name,
        'kind': 12, // Function
        'range': {'start': {'line': line, 'character': 0}, 'end': {'line': line, 'character': f.name.length}},
        'selectionRange': {'start': {'line': line, 'character': 0}, 'end': {'line': line, 'character': f.name.length}},
      });
    }
    return out;
  }

  Map<String, dynamic>? _definition(Map<String, dynamic> params) {
    final uri = (params['textDocument'] as Map?)?['uri']?.toString();
    final pos = params['position'] as Map?;
    if (uri == null || pos == null) return null;
    final text = _documents[uri];
    final analysis = _analyses[uri];
    if (text == null || analysis == null) return null;
    final word = _wordAt(text, (pos['line'] as num).toInt(), (pos['character'] as num).toInt());
    for (final c in analysis.components) {
      if (c.name == word) {
        final l = (c.line - 1).clamp(0, 1000000);
        return {'uri': uri, 'range': {'start': {'line': l, 'character': 0}, 'end': {'line': l, 'character': word.length}}};
      }
    }
    for (final f in analysis.functions) {
      if (f.name == word) {
        final l = (f.line - 1).clamp(0, 1000000);
        return {'uri': uri, 'range': {'start': {'line': l, 'character': 0}, 'end': {'line': l, 'character': word.length}}};
      }
    }
    return null;
  }

  static String _wordAt(String text, int line, int ch) {
    final lines = text.split('\n');
    if (line < 0 || line >= lines.length) return '';
    final row = lines[line];
    if (ch < 0 || ch > row.length) return '';
    var start = ch;
    var end = ch;
    bool isWord(int c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95;
    while (start > 0 && isWord(row.codeUnitAt(start - 1))) {
      start--;
    }
    while (end < row.length && isWord(row.codeUnitAt(end))) {
      end++;
    }
    return row.substring(start, end);
  }

  static Map<String, dynamic> _reply(dynamic id, dynamic result) => {
        'jsonrpc': '2.0',
        'id': id,
        'result': result,
      };

  /// Starts the stdio JSON-RPC 2.0 loop for `lynd lsp`.
  Future<void> serveStdio() async {
    final buffer = <int>[];
    await for (final chunk in stdin) {
      buffer.addAll(chunk);
      while (true) {
        final headerEnd = _findHeaderEnd(buffer);
        if (headerEnd < 0) {
          // V-24: drop a runaway header with no terminator instead of buffering
          // without bound.
          if (buffer.length > 16 * 1024) buffer.clear();
          break;
        }
        final headerStr = ascii.decode(buffer.sublist(0, headerEnd));
        final lenMatch = RegExp(r'Content-Length:\s*(\d+)', caseSensitive: false).firstMatch(headerStr);
        if (lenMatch == null) {
          buffer.removeRange(0, headerEnd + 4);
          continue;
        }
        // V-24: reject an absent/oversized/overflowing Content-Length (cap 16 MB).
        final contentLen = int.tryParse(lenMatch.group(1)!) ?? -1;
        if (contentLen < 0 || contentLen > 16 * 1024 * 1024) {
          buffer.removeRange(0, headerEnd + 4);
          continue;
        }
        final totalNeeded = headerEnd + 4 + contentLen;
        if (buffer.length < totalNeeded) break;
        final bodyBytes = buffer.sublist(headerEnd + 4, totalNeeded);
        buffer.removeRange(0, totalNeeded);

        final decoded = jsonDecode(utf8.decode(bodyBytes));
        if (decoded is Map<String, dynamic>) {
          final resp = handleMessage(decoded);
          if (resp != null) _writeFramed(resp);
          if (decoded['method'] == 'exit') {
            exit(_shutdownRequested ? 0 : 1);
          }
        }
      }
    }
  }

  static int _findHeaderEnd(List<int> buf) {
    for (var i = 0; i + 3 < buf.length; i++) {
      if (buf[i] == 13 && buf[i + 1] == 10 && buf[i + 2] == 13 && buf[i + 3] == 10) {
        return i;
      }
    }
    return -1;
  }

  static void _writeFramed(Map<String, dynamic> payload) {
    final body = utf8.encode(jsonEncode(payload));
    stdout.write('Content-Length: ${body.length}\r\n\r\n');
    stdout.add(body);
  }
}
