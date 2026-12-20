/// Loads prebuilt runtime/dist/*.js & dart.json and emits minimal tree-shaken script tags
/// for interactive .lynd islands (0 bytes on static pages).
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

class BrowserRuntime {
  static const List<String> moduleOrder = [
    'blocks',
    'components',
    'context',
    'server',
    'live',
    'call',
    'nav',
    'hmr',
  ];

  static String? _distDir;
  static Map<String, dynamic>? _manifest;
  static Map<String, dynamic>? _dartSpec;
  static final Map<String, String> _assetCache = {};

  static void setDistDir(String? dir) {
    _distDir = dir;
    _manifest = null;
    _dartSpec = null;
    _assetCache.clear();
  }

  static String? resolveDistDir() {
    if (_distDir != null && Directory(_distDir!).existsSync()) {
      return _distDir;
    }
    final candidates = <String>[
      '${Directory.current.path}${Platform.pathSeparator}runtime${Platform.pathSeparator}dist',
    ];
    final home = Platform.environment['LYN_DART_HOME'];
    if (home != null && home.trim().isNotEmpty) {
      candidates.add('$home${Platform.pathSeparator}runtime${Platform.pathSeparator}dist');
    }
    // Next to the package, for a program that imports it (a test of an app). A compiled one has no packages
    try {
      final lib = Isolate.resolvePackageUriSync(Uri.parse('package:lyn_dart/lyn_dart.dart'));
      if (lib != null) candidates.add(File.fromUri(lib.resolve('../runtime/dist')).path);
    } on UnsupportedError {
      // compiled
    }
    // Walk up from current script and package root
    for (final start in [
      File.fromUri(Platform.script).parent.path,
      Directory.current.path,
    ]) {
      var cur = Directory(start);
      for (var i = 0; i < 7; i++) {
        candidates.add(
          '${cur.path}${Platform.pathSeparator}runtime${Platform.pathSeparator}dist',
        );
        final parent = cur.parent;
        if (parent.path == cur.path) break;
        cur = parent;
      }
    }
    for (final c in candidates) {
      // (another language's Lyn has a lyn.js of its own)
      if (['lyn.js', 'dart.json'].every((f) => File('$c${Platform.pathSeparator}$f').existsSync())) {
        _distDir = c;
        return c;
      }
    }
    return null;
  }

  static String? _loadDistFile(String fileName) {
    final dir = resolveDistDir();
    if (dir == null) return null;
    final f = File('$dir${Platform.pathSeparator}$fileName');
    if (!f.existsSync()) return null;
    return f.readAsStringSync();
  }

  static Map<String, dynamic> manifest() {
    if (_manifest == null) {
      final raw = _loadDistFile('manifest.json');
      if (raw != null) {
        final decoded = jsonDecode(raw);
        _manifest = decoded is Map<String, dynamic>
            ? decoded
            : {'version': 'dev'};
      } else {
        _manifest = {'version': 'dev'};
      }
    }
    return _manifest!;
  }

  static String version() => manifest()['version']?.toString() ?? 'dev';

  static String assetJs(String name) {
    final clean = name.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    if (clean.isEmpty) return '';
    return _assetCache.putIfAbsent(clean, () => _loadDistFile('$clean.js') ?? '');
  }

  /// Tree-shakes `__pe.dart.*` helpers from `runtime/dist/dart.json` to ship only
  /// the exact Dart helpers and internal utility functions used by the page.
  static String emitDartHelpers(Iterable<String>? usedDart) {
    if (usedDart == null) return '';
    final initial = usedDart.toList();
    if (initial.isEmpty) return '';

    if (_dartSpec == null) {
      final raw = _loadDistFile('dart.json');
      _dartSpec = raw != null
          ? (jsonDecode(raw) as Map<String, dynamic>)
          : <String, dynamic>{};
    }

    final funcs = (_dartSpec!['functions'] as Map<String, dynamic>?) ?? const {};
    final helpers = (_dartSpec!['helpers'] as Map<String, dynamic>?) ?? const {};
    final needs = (_dartSpec!['needs'] as Map<String, dynamic>?) ?? const {};

    final needFn = SplayTreeSet<String>();
    final needHelper = SplayTreeSet<String>();
    final queue = Queue<String>.from(initial);

    while (queue.isNotEmpty) {
      final fn = queue.removeFirst();
      if (!funcs.containsKey(fn) || !needFn.add(fn)) continue;
      final deps = needs[fn];
      if (deps is List) {
        for (final d in deps) {
          if (d == null) continue;
          final ds = d.toString();
          if (helpers.containsKey(ds)) {
            needHelper.add(ds);
          } else if (funcs.containsKey(ds) && !needFn.contains(ds)) {
            queue.add(ds);
          }
        }
      }
    }
    if (needFn.isEmpty) return '';

    final hq = Queue<String>.from(needHelper);
    final seenH = <String>{};
    while (hq.isNotEmpty) {
      final h = hq.removeFirst();
      if (!seenH.add(h)) continue;
      final deps = needs[h];
      if (deps is List) {
        for (final d in deps) {
          if (d == null) continue;
          final ds = d.toString();
          if (helpers.containsKey(ds) && !seenH.contains(ds)) {
            needHelper.add(ds);
            hq.add(ds);
          }
        }
      }
    }

    final hCode = StringBuffer();
    for (final h in needHelper) {
      hCode.writeln(helpers[h]);
    }
    final fCodes = [for (final f in needFn) funcs[f]?.toString() ?? ''];

    return '__pe.dart=Object.assign(__pe.dart||{},(({php,global})=>{'
        '${hCode}const dart={${fCodes.join(',')}};return dart;'
        '})({php:__pe.php,global:window}));\n';
  }

  static String escapeScriptBody(String js) => js.replaceAllMapped(
        RegExp(r'</(script)', caseSensitive: false),
        (m) => '<\\/${m.group(1)}',
      );

  /// [js] once the page has its modules. Navigation brings a page's components into a document that may lack them: then
  /// they are loaded first. A file that doesn't load (a newer version is live) reloads the page, once a minute at most.
  static String _whenLoaded(List<String> modules, String base, String version, String js) =>
      '((names, run) => { const loading = window.__lynLoading = window.__lynLoading || {}; '
      'const first = document.querySelector("script[data-lyn-runtime]"); '
      'const waits = names.map((name) => { const src = ${jsonEncode('$base/')} + name + ".js?v=$version"; '
      'return loading[name] || (document.querySelector(\'script[src="\' + src + \'"]\') ? null : loading[name] = new Promise((ok, no) => { '
      'const s = document.createElement("script"); s.src = src; s.async = false; if (first && first.nonce) s.nonce = first.nonce; '
      's.onload = () => { delete loading[name]; ok(); }; s.onerror = no; document.head.appendChild(s); })); }).filter(Boolean); '
      'if (waits.length) Promise.all(waits).then(run, () => { let last = 0; '
      'try { last = +sessionStorage.getItem("lyn-reload") || 0; sessionStorage.setItem("lyn-reload", Date.now()); } catch (_) { last = Date.now(); } '
      'if (Date.now() - last > 60000) window.location.reload(); else console.error("[Lyn] The browser files of this page did not load:", names.join(", ")); }); else run(); '
      '})(${jsonEncode(modules)}, () => {\n$js});\n';

  /// Emits minimal `<script>` tags (or empty string on static pages without SPA/dev).
  static String runtimeTags({
    Iterable<String>? modules,
    Iterable<String>? usedDart,
    String compJs = '',
    List<String> mappedJs = const [],
    String assetBase = '/_lyn/assets',
    bool dev = false,
    bool spa = false,
    bool hasIslands = false,
    String? nonce,
  }) {
    if (!hasIslands && !spa && !dev && compJs.isEmpty && mappedJs.isEmpty) return '';

    final baseUrl = assetBase.endsWith('/')
        ? assetBase.substring(0, assetBase.length - 1)
        : assetBase;
    final v = version();
    final nonceAttr = nonce != null && nonce.isNotEmpty ? ' nonce="$nonce"' : '';
    final sb = StringBuffer();

    sb.writeln(
      '<script src="$baseUrl/lyn.js?v=$v" data-lyn-runtime$nonceAttr></script>',
    );

    final mods = <String>{...?modules};
    if (spa || dev) mods.add('nav');
    if (dev) mods.add('hmr');

    for (final m in moduleOrder) {
      if (mods.contains(m)) {
        sb.writeln('<script src="$baseUrl/$m.js?v=$v"$nonceAttr></script>');
      }
    }

    final dartBundle = emitDartHelpers(usedDart);
    final needed = [for (final m in moduleOrder) if (mods.contains(m) && m != 'nav' && m != 'hmr') m];
    final wait = spa && needed.isNotEmpty;
    final combined = '$dartBundle${wait && (compJs.isNotEmpty || mappedJs.isEmpty) ? _whenLoaded(needed, baseUrl, v, compJs) : compJs}';
    if (combined.trim().isNotEmpty) {
      sb.writeln(
        '<script data-lyn-components$nonceAttr>\n${escapeScriptBody(combined)}</script>',
      );
    }
    // Components with a source map are scripts of their own, whose lines count from the tag on
    for (final js in mappedJs) {
      final end = js.lastIndexOf('\n//# sourceURL=');
      final script = wait && end > 0
          ? '${_whenLoaded(needed, baseUrl, v, '').replaceFirst(RegExp(r'\n\}\);\n$'), '')}${js.substring(0, end)}\n});${js.substring(end)}'
          : js;
      sb.writeln('<script data-lyn-components$nonceAttr>${escapeScriptBody(script)}</script>');
    }
    return sb.toString();
  }
}
