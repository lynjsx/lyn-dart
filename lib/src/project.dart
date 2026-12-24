/// Project discovery, multi-file `.lynd` compilation, cross-file validation, static AOT bundle
/// generation (`lynd build`), and live Isolate-backed hot-reloadable execution (`lynd serve` & tests).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'auth/permissions.dart';
import 'compiler/analyzer.dart';
import 'compiler/file_compiler.dart';
import 'compiler/jsx_ast.dart';
import 'compiler/source_file.dart';
import 'config/env.dart';
import 'core/crypto.dart';
import 'core/errors.dart';
import 'core/file_stamp.dart';
import 'core/json_util.dart';
import 'dev/error_page.dart';
import 'dev/hmr.dart';
import 'dev/profiler.dart';
import 'dev/studio.dart';
import 'http/request.dart';
import 'http/response.dart';
import 'http/router.dart';
import 'runtime/browser_runtime.dart';
import 'runtime/server_registry.dart';
import 'runtime/source_map.dart';
import 'worker.dart';

class DiscoveredPage {
  final String pattern;
  final String componentName;
  final String className;
  final List<String> layouts;
  final String file;
  final bool isNotFound;
  final CompDef comp;

  /// The layouts' components (with the class they are in), outermost first: their guards hold for the page too.
  final List<(String, CompDef)> layoutComps;

  const DiscoveredPage({
    required this.pattern,
    required this.componentName,
    required this.className,
    required this.layouts,
    required this.file,
    required this.isNotFound,
    required this.comp,
    this.layoutComps = const [],
  });
}

class CheckReport {
  final int fileCount;
  final List<Map<String, dynamic>> diagnostics;
  bool get ok => diagnostics.isEmpty;

  const CheckReport(this.fileCount, this.diagnostics);
}

class LynProject {
  static int _buildSeq = 0;

  LynConfig config;
  final Map<String, CompiledFile> compiledFiles = {};
  final List<DiscoveredPage> pages = [];
  final Map<String, (String, CompDef)> components = {}; // compName -> (className, CompDef)
  final Map<String, (String, CompDef)> layouts = {}; // layoutKey -> (className, CompDef)
  final List<(String, FnDef)> endpoints = [];
  final List<(String, FnDef)> serverFunctions = [];
  final List<(String, FnDef)> adminFunctions = [];

  /// Those of [serverFunctions] that browser code calls. The others are there for a service node or the admin console.
  final Set<FnDef> _calledByBrowser = {};
  final Set<String> discoveredPermissions = {};

  String versionHash = '';

  /// The service this process is a node of (`lynd serve --service billing`): its worker then accepts signed calls only.
  String? serviceName;

  /// Variables that the app gets besides its own, such as where its services are (`lynd serve --split`).
  Map<String, String> extraEnv = const {};

  /// Where the nodes of one service remember used tokens together.
  String? replayDir;

  /// The command that runs one of the app's tasks, for Run now of Lyn Studio.
  List<String>? program;

  /// The cache folder where Lyn Studio looks for the app's mails and task runs, when it isn't this process's own.
  String? activityDir;
  String? lastBundlePath;

  /// How the folder of the generated code is named, before a number. A command that runs next to another one has a name of
  /// its own ([ownBuild]), as each removes what was in its folder.
  String _build = 'b';
  WorkerHost? _worker;

  LynProject(this.config);

  factory LynProject.fromDir(String dir, {bool? dev, bool? admin, bool? studio}) =>
      LynProject(LynConfig.load(dir, dev: dev, admin: admin, studio: studio))..compileAll();

  /// Where .lynd files are: the source folders, and the pages when they are elsewhere.
  Iterable<String> get _folders => {...config.sourceDirs, if (config.pagesDir != null) config.pagesDir!, config.componentsDir};

  bool _isSource(String path) =>
      SourceFile.isSource(path) && _folders.any((d) => path.startsWith('${Directory(d).absolute.path}${Platform.pathSeparator}'));

  List<String> discoverLyndFiles() {
    final files = <String>{
      for (final folder in _folders)
        if (Directory(folder).existsSync())
          for (final f in Directory(folder).listSync(recursive: true, followLinks: false))
            if (f is File && SourceFile.isSource(f.path)) f.absolute.path,
    };
    return files.toList()..sort();
  }

  /// Compiles all `.lynd` files into `.lyn-cache/gen/` and discovers pages, layouts, endpoints,
  /// RPCs, `@Admin` handlers, and RBAC Permission Objects. [sources] gives the text of files to use instead of what is on
  /// disk (the language server's open files); a file there that is in the ui folder but not yet on disk is compiled too.
  CheckReport compileAll({bool writeToCache = true, Map<String, String> sources = const {}}) {
    if (_running.isEmpty) _running = _sources();
    compiledFiles.clear();
    pages.clear();
    components.clear();
    layouts.clear();
    endpoints.clear();
    serverFunctions.clear();
    adminFunctions.clear();
    _calledByBrowser.clear();
    discoveredPermissions.clear();
    // Only looked at: what the running app has registered stays as it is
    if (writeToCache) LynSourceMap.clear();

    final paths = {
      ...discoverLyndFiles(),
      for (final p in sources.keys)
        if (_isSource(p)) p,
    }.toList()
      ..sort();
    final diags = <Map<String, dynamic>>[];
    // Without it an app would run without its sign-in and access rules
    final boot = config.bootstrap;
    if (boot != null && !File(boot).existsSync()) {
      diags.add(CompileError('There is no file ${_relPath(boot)}: "bootstrap" in lyn.json names it', '${config.root}${Platform.pathSeparator}lyn.json', 1, 1)
          .toDiagnostic());
    }
    final hashes = <String>[];
    final seq = ++_buildSeq;
    var fileIdx = 0;

    // Pass 1: discover all project-wide top-level function names so cross-file RPC calls compile cleanly
    final projectServerFns = <String>{};
    final guardedComponents = <String>{};
    final allRawSources = <String, String>{};
    for (final absPath in paths) {
      final src = sources[absPath] ?? File(absPath).readAsStringSync();
      allRawSources[absPath] = src;
      try {
        final pre = Analyzer(src, absPath).analyze();
        for (final fn in pre.functions) {
          if (!fn.isPrivate && !fn.name.startsWith('_') && fn.route == null) {
            projectServerFns.add(fn.name);
          }
        }
        guardedComponents.addAll(pre.components.where((c) => c.isGuarded).map((c) => c.name));
      } catch (_) {}
    }

    // Pass 2: compile every .lynd file with full project-wide server function awareness
    final calledAcrossProject = <String>{};
    for (final absPath in paths) {
      final cls = 'LynMod_${seq}_${++fileIdx}_${sha1Hex(absPath).substring(0, 8)}';
      try {
        final cf = FileCompiler.compileSource(
          allRawSources[absPath]!,
          file: absPath,
          className: cls,
          extraServerFns: projectServerFns,
          guardedComponents: guardedComponents,
        );
        compiledFiles[absPath] = cf;
        hashes.add(cf.hash);
        if (writeToCache) LynSourceMap.register('$cls.dart', absPath, _relPath(absPath), cf.lineMap);
        for (final js in cf.jsComponents.values) {
          for (final m in RegExp(r'(?:__lyn\.callServer|__pe\.server)\("([A-Za-z_][A-Za-z0-9_]*)"').allMatches(js)) {
            calledAcrossProject.add(m.group(1)!);
          }
        }
        // What a live() value asks for again after an event
        for (final m in RegExp(r''''cursor': Live\.latestCursor\(\), 'rpc': "([A-Za-z_][A-Za-z0-9_]*)"''').allMatches(cf.dartCode)) {
          calledAcrossProject.add(m.group(1)!);
        }

        // Register RBAC permissions discovered from JSX/annotations/isAllowed
        for (final key in cf.analysis.discoveredPermissions) {
          discoveredPermissions.add(key);
          if (writeToCache) Permissions.define(key, source: _relPath(absPath), sources: _usesOf(cf, key));
        }
        for (final comp in cf.analysis.components) {
          for (final pa in writeToCache ? comp.permissions : const <PermissionAnn>[]) {
            Permissions.define(
              pa.key,
              label: pa.label,
              category: pa.group,
              description: pa.description,
              source: _relPath(absPath),
              sources: const [],
            );
          }
          if (components.containsKey(comp.name)) {
            final first = compiledFiles.entries.firstWhere((e) => e.value.className == components[comp.name]!.$1);
            diags.add(CompileError(
              'Duplicate component name "${comp.name}"${first.key == absPath ? '' : ': ${_relPath(first.key)}:${components[comp.name]!.$2.line} declares it too'}',
              absPath,
              comp.line,
              1,
            ).toDiagnostic());
          }
          components[comp.name] = (cls, comp);
        }

        for (final fn in cf.analysis.functions) {
          for (final pa in writeToCache ? fn.permissions : const <PermissionAnn>[]) {
            Permissions.define(
              pa.key,
              label: pa.label,
              category: pa.group,
              description: pa.description,
              source: _relPath(absPath),
              sources: const [],
            );
          }
          if (fn.route != null) {
            endpoints.add((cls, fn));
          }
          if (fn.admin != null && fn.route == null) {
            adminFunctions.add((cls, fn));
          }
        }
      } on CompileError catch (e) {
        diags.add(e.toDiagnostic());
      } catch (e) {
        diags.add(CompileError(e.toString(), absPath, 1, 1).toDiagnostic());
      }
    }

    // Collect all RPC server functions (same-file, cross-file handler calls, @Service, or @Admin)
    for (final cf in compiledFiles.values) {
      for (final fn in cf.analysis.functions) {
        if (fn.route != null) continue;
        final called = fn.calledFromHandlers || calledAcrossProject.contains(fn.name);
        if (called) _calledByBrowser.add(fn);
        if (called || fn.service != null || fn.admin != null) serverFunctions.add((cf.className, fn));
      }
    }

    // The browser calls a function by its name alone
    final named = <String, (String, FnDef)>{};
    for (final entry in compiledFiles.entries) {
      for (final fn in entry.value.analysis.functions) {
        if (!serverFunctions.any((s) => identical(s.$2, fn))) continue;
        final first = named.putIfAbsent(fn.name, () => (entry.key, fn));
        if (identical(first.$2, fn)) continue;
        diags.add(CompileError(
          'There is a server function ${fn.name}() in ${_relPath(first.$1)}:${first.$2.line} too. Browsers call them by name, so give one another name',
          entry.key,
          fn.line,
          1,
        ).toDiagnostic());
      }
    }

    // Discover file-based layouts & pages under ui/pages/
    _discoverPagesAndLayouts();
    _checkPageFiles(diags);

    // Cross-file component reference check
    _checkComponentRefs(diags);
    _checkGuards(diags);
    _checkAnnotations(diags);

    versionHash = hashes.isEmpty ? 'empty' : sha1Hex(hashes.join(':')).substring(0, 12);

    if (writeToCache && diags.isEmpty && compiledFiles.isNotEmpty) {
      lastBundlePath = _writeGeneratedBundle(seq);
    }

    return CheckReport(paths.length, diags);
  }

  /// What would be wrong in the project if the file [path] had this [source], and isn't wrong now. Nothing is written.
  List<String> problemsWith(String path, String source) {
    String text(Map<String, dynamic> d) => '${_relPath('${d['file']}')}:${d['line']}: ${d['message']}';
    final before = LynProject(config);
    final known = {for (final d in before.compileAll(writeToCache: false).diagnostics) text(d)};
    final after = LynProject(config);
    final report = after.compileAll(writeToCache: false, sources: {path: source});
    final urls = {for (final p in before.pages) if (p.file != path) p.pattern: p.file};
    return [
      for (final d in report.diagnostics) if (!known.contains(text(d))) text(d),
      for (final p in after.pages)
        if (p.file == path && !p.isNotFound && urls.containsKey(p.pattern)) 'the URL ${p.pattern} is taken by ${_relPath(urls[p.pattern]!)}',
      if (!after.compiledFiles.containsKey(path) && report.diagnostics.isEmpty) '${_relPath(path)} is in none of the source folders',
    ];
  }

  /// Whether a .lynd file of the project has a component or function by this name.
  bool has(String name) {
    if (compiledFiles.isEmpty) compileAll(writeToCache: false);
    return compiledFiles.values.any((c) => c.analysis.components.any((x) => x.name == name) || c.analysis.functions.any((x) => x.name == name));
  }

  void _discoverPagesAndLayouts() => _findPagesAndLayouts(
        {for (final e in compiledFiles.entries) e.key: (e.value.className, e.value.analysis.components)},
        pages,
        layouts,
      );

  static bool _isLayout(String path) => SourceFile.nameOf(path).toLowerCase() == 'layout';
  static bool _isNotFound(String path) => const {'not_found', 'notfound', '404'}.contains(SourceFile.nameOf(path).toLowerCase());

  /// Two files of the pages folder for the same thing: which of them is shown would depend on the order they are found in.
  void _checkPageFiles(List<Map<String, dynamic>> diags) {
    final root = config.pagesDir;
    if (root == null) return;
    final absPages = Directory(root).absolute.path;
    final first = <String, String>{};
    for (final MapEntry(key: path, value: file) in compiledFiles.entries) {
      if (!path.startsWith('$absPages${Platform.pathSeparator}')) continue;
      final folder = _relPath(File(path).parent.path);
      final what = _isLayout(path)
          ? 'the layout of $folder'
          : _isNotFound(path)
              ? 'the page of $folder for an address that there isn\'t'
              : pages.any((p) => p.file == path && p.comp.route == null)
                  ? 'the page ${_filePathToRoutePattern(path, absPages)}'
                  : null;
      if (what == null || file.analysis.components.isEmpty) continue;
      final other = first.putIfAbsent(what, () => path);
      if (other != path) diags.add(CompileError('${_relPath(other)} is $what too: there can be one', path, 1, 1).toDiagnostic());
    }
  }

  /// The pages and layouts of [files] (path -> the class the file compiles to, and its components), into [pages] and [layouts].
  void _findPagesAndLayouts(
    Map<String, (String, List<CompDef>)> files,
    List<DiscoveredPage> pages,
    Map<String, (String, CompDef)> layouts,
  ) {
    final pagesRoot = config.pagesDir;
    if (pagesRoot == null || !Directory(pagesRoot).existsSync()) return;
    final absPages = Directory(pagesRoot).absolute.path;

    // 1. Discover layouts (`layout.lynd` or `Layout.lynd`)
    for (final MapEntry(key: path, value: (className, comps)) in files.entries) {
      if (!path.startsWith(absPages)) continue;
      if (_isLayout(path) && comps.isNotEmpty) {
        final dir = File(path).parent.absolute.path;
        final relDir = dir == absPages ? '' : dir.substring(absPages.length + 1).replaceAll('\\', '/');
        final layoutComp = comps.firstWhere(
          (c) => c.name.toLowerCase() == 'layout',
          orElse: () => comps.first,
        );
        layouts[relDir] = (className, layoutComp);
      }
    }

    // 2. Discover pages
    for (final MapEntry(key: path, value: (className, comps)) in files.entries) {
      final inPages = path.startsWith(absPages);
      if (inPages && _isLayout(path)) continue;
      final stemLower = SourceFile.nameOf(path).toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

      // Determine the single file-routed entry component for files in `ui/pages/`:
      // If a component name matches the file stem (e.g. `Index` in `Index.lynd`,
      // `Approvals` in `Approvals.lynd`), only that component claims the file route,
      // allowing helper components in the same file without duplicate route collisions.
      CompDef? fileRouteComp;
      if (inPages) {
        final unrouted = comps.where((c) => c.route == null).toList();
        if (unrouted.isNotEmpty) {
          fileRouteComp = unrouted.firstWhere(
            (c) => c.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '') == stemLower,
            orElse: () => comps.any((c) => c.route != null)
                ? unrouted.first // only used if not skipped below
                : unrouted.first,
          );
          // If the file already has an @Route component whose name matches the stem
          // (e.g. `@Route('/petty-cash') LynNode PettyCash()`), don't register a helper
          // component in the same file as a duplicate file-based route!
          final hasStemRouted = comps.any(
            (c) =>
                c.route != null &&
                c.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '') == stemLower,
          );
          if (hasStemRouted &&
              fileRouteComp.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '') != stemLower) {
            fileRouteComp = null;
          }
        }
      }

      for (final comp in comps) {
        if (comp.route == null && comp != fileRouteComp) continue;
        final isNotFound = inPages && comp == fileRouteComp && _isNotFound(path);
        final pattern = comp.route != null
            ? comp.route!.path
            : _filePathToRoutePattern(path, absPages);

        // Collect ancestor layouts from outermost to innermost
        final matchedLayouts = <String>[];
        if (inPages) {
          final dir = File(path).parent.absolute.path;
          final relDir = dir == absPages ? '' : dir.substring(absPages.length + 1).replaceAll('\\', '/');
          if (layouts.containsKey('')) matchedLayouts.add('');
          if (relDir.isNotEmpty) {
            final segs = relDir.split('/');
            var acc = '';
            for (final s in segs) {
              acc = acc.isEmpty ? s : '$acc/$s';
              if (layouts.containsKey(acc)) matchedLayouts.add(acc);
            }
          }
        }

        pages.add(DiscoveredPage(
          pattern: pattern,
          componentName: comp.name,
          className: className,
          layouts: matchedLayouts.map((k) => k.isEmpty ? 'RootLayout' : 'Layout_${k.replaceAll('/', '_')}').toList(),
          file: path,
          isNotFound: isNotFound,
          comp: comp,
          layoutComps: [for (final k in matchedLayouts) layouts[k]!],
        ));
      }
    }

    // Sort static routes before parameterized routes, catch-alls last
    pages.sort((a, b) => _routeSpecificity(b.pattern).compareTo(_routeSpecificity(a.pattern)));
  }

  /// The component graph Lyn Studio draws: every component with its props, the components it renders (and the props it
  /// passes them), the pages and layouts, and the contexts each component reads or writes: shared browser state
  /// (`context('key', ...)`) and request values on the server (`Context.get('key')`). It reads the files as the compiler's
  /// analyzer does, and changes nothing of this project: a file that can't be read is listed in `problems`.
  Map<String, dynamic> graph() {
    final files = <String, Analysis>{};
    final problems = <Map<String, dynamic>>[];
    for (final path in discoverLyndFiles()) {
      try {
        files[path] = Analyzer(File(path).readAsStringSync(), path).analyze();
      } on CompileError catch (e) {
        problems.add({'file': _relPath(path), 'line': e.line, 'message': e.message});
      } catch (e) {
        problems.add({'file': _relPath(path), 'line': 0, 'message': '$e'});
      }
    }

    final foundPages = <DiscoveredPage>[];
    final foundLayouts = <String, (String, CompDef)>{};
    _findPagesAndLayouts({for (final e in files.entries) e.key: ('', e.value.components)}, foundPages, foundLayouts);
    final routeOf = <CompDef, String>{};
    final layoutsOf = <CompDef, List<String>>{};
    for (final p in foundPages) {
      routeOf[p.comp] ??= p.pattern;
      layoutsOf[p.comp] ??= [for (final (_, l) in p.layoutComps) l.name];
    }
    final layoutComps = {for (final (_, l) in foundLayouts.values) l};
    final known = {for (final a in files.values) for (final c in a.components) c.name};

    final contexts = <String, Map<String, dynamic>>{};
    void useContext(String kind, String key, String who, String access, [String? defaultValue]) {
      final id = '$kind:$key';
      final c = contexts[id] ??= {'id': id, 'key': key, 'kind': kind, 'default': null, 'readers': <String>[], 'writers': <String>[]};
      c['default'] ??= defaultValue;
      final list = c[access == 'write' ? 'writers' : 'readers'] as List<String>;
      if (!list.contains(who)) list.add(who);
    }

    final components = <Map<String, dynamic>>[];
    for (final MapEntry(key: path, value: analysis) in files.entries) {
      final file = _relPath(path);
      final jsx = analysis.jsxNodes;
      // Request values on the server: any function can read or set them
      for (final fn in analysis.functions) {
        for (final (key, access) in _serverContextUses(fn.body)) {
          useContext('server', key, fn.name, access);
        }
      }
      for (final comp in analysis.components) {
        final renders = <Map<String, dynamic>>[];
        // The component's code with the code of its markup: handlers and expressions are in the markup
        final code = StringBuffer(comp.body);
        void walk(JsxNode node) {
          void nested(String text) {
            code.writeln(text);
            for (final m in RegExp(r'__lyn_jsx__\((\d+)\)').allMatches(text)) {
              walk(jsx[int.parse(m.group(1)!)]);
            }
          }

          if (node is JsxExpr) nested(node.code);
          if (node is! JsxElement) return;
          if (node.isComponent) {
            final hasChildren = node.children.any((c) => c is! JsxText || c.text.trim().isNotEmpty);
            renders.add({
              'component': known.contains(node.tag) ? node.tag : null,
              'tag': node.tag,
              'props': [...{for (final a in node.attrs) a.name, if (hasChildren) 'children'}],
              'line': node.line,
            });
          }
          for (final a in node.attrs) {
            if (a.isExpr && a.value != null) nested(a.value!);
          }
          node.children.forEach(walk);
        }

        for (final m in RegExp(r'__lyn_jsx__\((\d+)\)').allMatches(comp.body)) {
          walk(jsx[int.parse(m.group(1)!)]);
        }
        final text = '$code';

        final uses = <Map<String, dynamic>>[];
        for (final cv in comp.contextVars) {
          final key = Analyzer.unquote(cv.keyCode);
          final access = _writesVariable(text, cv.name) ? 'write' : 'read';
          useContext('client', key, comp.name, 'read', cv.defaultCode == 'null' ? null : cv.defaultCode);
          if (access == 'write') useContext('client', key, comp.name, 'write');
          uses.add({'id': 'client:$key', 'key': key, 'kind': 'client', 'access': access, 'variable': cv.name});
        }
        for (final (key, access) in _serverContextUses(text)) {
          useContext('server', key, comp.name, access);
          uses.add({'id': 'server:$key', 'key': key, 'kind': 'server', 'access': access});
        }

        components.add({
          'id': comp.name,
          'name': comp.name,
          'file': file,
          'line': comp.line,
          'kind': routeOf.containsKey(comp) ? 'page' : (layoutComps.contains(comp) ? 'layout' : 'component'),
          'route': routeOf[comp],
          'layouts': layoutsOf[comp] ?? const <String>[],
          'props': [
            for (final p in comp.params)
              {
                'name': p.name,
                'type': p.type,
                'required': p.isNamed ? p.isRequired : !p.isOptionalPositional,
                'default': p.defaultExpr,
              },
          ],
          'renders': renders,
          'contexts': uses,
        });
      }
    }

    // What the bootstrap file sets for every request
    final boot = config.bootstrap;
    if (boot != null && File(boot).existsSync()) {
      for (final (key, access) in _serverContextUses(File(boot).readAsStringSync())) {
        useContext('server', key, _relPath(boot), access);
      }
    }

    components.sort((a, b) {
      final byFile = (a['file'] as String).compareTo(b['file'] as String);
      return byFile != 0 ? byFile : (a['line'] as int).compareTo(b['line'] as int);
    });
    return {
      'components': components,
      'contexts': [for (final id in contexts.keys.toList()..sort()) contexts[id]],
      'problems': problems,
    };
  }

  /// Whether [code] assigns to [name] after declaring it (in a handler: `cart = [...cart, sku]`, `n++`, `total += 2`).
  static bool _writesVariable(String code, String name) {
    final v = RegExp.escape(name);
    final assign = RegExp('(?<![\\w\$.])$v(?:\\s*\\[[^\\]\\n]*\\])*\\s*(?:\\?\\?|~/|<<|>>>|>>|[-+*/%|&^])?=(?![=>])');
    if (assign.allMatches(code).length > 1) return true;
    return RegExp('(?<![\\w\$.])$v(?:\\s*\\[[^\\]\\n]*\\])*\\s*(?:\\+\\+|--)|(?:\\+\\+|--)\\s*$v\\b').hasMatch(code);
  }

  /// `(key, read|write)` for each `Context.get/set/define` with a literal key.
  static List<(String, String)> _serverContextUses(String code) {
    final out = <(String, String)>{};
    for (final m in RegExp(r'''\bContext\.(get|set|define)\(\s*(['"])([^'"]+)\2''').allMatches(code)) {
      out.add((m.group(3)!, m.group(1) == 'get' ? 'read' : 'write'));
    }
    return out.toList();
  }

  static int _routeSpecificity(String pattern) {
    if (pattern.contains('[...') || pattern.contains('{...')) return 0;
    if (pattern.contains('[') || pattern.contains('{')) return 10;
    return 100 + pattern.length;
  }

  static String _filePathToRoutePattern(String absFile, String absPagesRoot) {
    var rel = absFile.substring(absPagesRoot.length).replaceAll('\\', '/');
    if (rel.startsWith('/')) rel = rel.substring(1);
    if (SourceFile.isSource(rel)) rel = rel.substring(0, rel.lastIndexOf('.'));
    final segs = rel.split('/').map((s) {
      final lower = s.toLowerCase();
      if (lower == 'index') return '';
      if (s.startsWith('[') || s.startsWith('{')) return s;
      return lower;
    }).where((s) => s.isNotEmpty).toList();
    return segs.isEmpty ? '/' : '/${segs.join('/')}';
  }

  void _checkComponentRefs(List<Map<String, dynamic>> diags) {
    for (final entry in compiledFiles.entries) {
      final path = entry.key;
      final cf = entry.value;
      void walk(JsxNode n) {
        if (n is JsxElement) {
          if (n.isComponent && !components.containsKey(n.tag)) {
            diags.add(CompileError(
              'Unknown component <${n.tag} /> (no .lynd file of this app has it)',
              path,
              n.line,
              n.col,
            ).toDiagnostic());
          }
          for (final ch in n.children) {
            walk(ch);
          }
        }
      }

      for (final root in cf.analysis.jsxNodes) {
        walk(root);
      }
      for (final (tag, line) in cf.aliveIn) {
        if (components[tag]?.$2.isInteractive ?? false) {
          diags.add(CompileError(
            'This markup stands inside <$tag>, which has state or handlers of its own, so what it shows of the state here and '
            'its handlers would not work. Put it in a component of its own, with its state, and that one inside <$tag>',
            path,
            line,
            1,
          ).toDiagnostic());
        }
      }
    }
  }

  /// Annotations by names that no .lynd file declares, and that a Dart file they import may: (the .lynd file, the annotation).
  /// Dart's compiler knows; `lynd check` asks its analyzer.
  final List<(String, OtherAnn)> importedAnnotations = [];

  static const _dartsAnnotations = {'override', 'deprecated', 'Deprecated', 'pragma'};
  static final _declared = RegExp(r'^(?:(?:abstract|base|final|interface|sealed|mixin|late|const|var|enum|class|extension|typedef|type)\s+)*(?:[\w.<>?, ]+\s+)?([A-Za-z_$][\w$]*)\s*(?:[=<{;(]|$|extends|with|implements|on\s)');

  /// A misspelled one would be a guard that isn't there: `@Atuh()`.
  void _checkAnnotations(List<Map<String, dynamic>> diags) {
    importedAnnotations.clear();
    if (compiledFiles.values.every((c) => c.analysis.otherAnnotations.isEmpty)) return;
    final declared = {
      for (final c in compiledFiles.values)
        for (final d in c.analysis.topDecls)
          if (_declared.firstMatch(d) case final m?) m[1]!,
    };
    final exports = compiledFiles.values.any((c) => c.analysis.imports.any((i) => i.startsWith('export')));
    for (final MapEntry(key: path, value: file) in compiledFiles.entries) {
      final imports = exports || file.analysis.imports.any((i) => !RegExp(r"""['"](?:dart:(?:async|math)|package:lyn_dart/lyn_dart\.dart)['"]""").hasMatch(i));
      for (final a in file.analysis.otherAnnotations) {
        final name = a.name.split('.').first.trim();
        if (_dartsAnnotations.contains(a.name) || declared.contains(name)) continue;
        if (imports) {
          importedAnnotations.add((path, a));
          continue;
        }
        final meant = Analyzer.lynAnnotationLike(a.name);
        diags.add(CompileError('There is no annotation @${a.name}${meant == null ? '' : '. Did you mean @$meant?'}', path, a.line, 1).toDiagnostic());
      }
    }
  }

  /// A guard that could never run is an error: @RateLimit and @Middleware go around a request, not around a component in a page.
  void _checkGuards(List<Map<String, dynamic>> diags) {
    final routed = {for (final p in pages) ...[p.comp, for (final (_, l) in p.layoutComps) l], for (final (_, l) in layouts.values) l};
    for (final entry in compiledFiles.entries) {
      for (final comp in entry.value.analysis.components) {
        if (routed.contains(comp)) continue;
        for (final (name, used) in [('RateLimit', comp.rateLimits.isNotEmpty), ('Middleware', comp.middlewares.isNotEmpty)]) {
          if (!used) continue;
          diags.add(CompileError(
            '@$name works on pages, layouts, endpoints and server functions. <${comp.name} /> is a component inside a page: put it on the page.',
            entry.key,
            comp.line,
            1,
          ).toDiagnostic());
        }
      }
    }
  }

  static String _authCode(AuthAnn? a) =>
      a == null ? 'null' : 'AuthAnn(${a.ability != null ? LynJson.dartQuote(a.ability!) : ''})';

  static String _permissionsCode(Iterable<PermissionAnn> list) => 'const [${list.map((p) =>
      'PermissionAnn(key: ${LynJson.dartQuote(p.key)}, fallback: ${LynJson.dartQuote(p.fallback)}, enforce: ${p.enforce})').join(', ')}]';

  static String _rateLimitsCode(Iterable<RateLimitAnn> list) => 'const [${list.map((r) =>
      'RateLimitAnn(${r.max}, ${r.perSeconds}, ${r.by == null ? 'null' : LynJson.dartQuote(r.by!)})').join(', ')}]';

  /// `lyn_guards_<module>.dart`: the middleware of one .lynd file, with that file's imports, so its classes resolve as there.
  /// Returns the code that makes each owner's list, keyed by "<module>.<function or component>".
  Map<String, String> _writeMiddlewareFiles(Directory genDir, StringBuffer bundleImports) {
    final made = <String, String>{};
    for (final cf in compiledFiles.values) {
      final owners = {
        for (final f in cf.analysis.functions) if (f.middlewares.isNotEmpty) f.name: f.middlewares,
        for (final c in cf.analysis.components) if (c.middlewares.isNotEmpty) c.name: c.middlewares,
      };
      if (owners.isEmpty) continue;
      final sb = StringBuffer()
        ..writeln('// Middleware of ${cf.file}. Generated by lyn-dart.')
        ..writeln('// ignore_for_file: unused_import, prefer_const_constructors')
        ..writeln("import 'package:lyn_dart/lyn_dart.dart';")
        ..writeln("import 'lyn_shared.dart';");
      for (final imp in cf.analysis.imports) {
        if (imp.startsWith('import') && !imp.contains('package:lyn_dart/lyn_dart.dart')) sb.writeln(imp);
      }
      owners.forEach((name, list) {
        final items = list.expand((m) {
          var code = m.typeName.trim();
          if (code.startsWith('const ')) code = code.substring(6).trim();
          return code.startsWith('[') && code.endsWith(']')
              ? Analyzer.splitArgs(code.substring(1, code.length - 1))
              : [code];
        }).map((code) => RegExp(r'^[A-Za-z_][\w.]*$').hasMatch(code) ? '$code()' : code);
        sb.writeln('List<LynMiddleware> middlewareOf$name() => [${items.join(', ')}];');
        made['${cf.className}.$name'] = 'guards_${cf.className}.middlewareOf$name()';
      });
      final file = 'lyn_guards_${cf.className}.dart';
      File('${genDir.path}/$file').writeAsStringSync(sb.toString(), flush: true);
      bundleImports.writeln("import '$file' as guards_${cf.className};");
    }
    return made;
  }

  /// Builds into a folder that no other process uses, for a command that may run while others do; [removeBuild] removes it.
  void ownBuild() {
    _build = 'task$pid-';
    final gen = Directory('${config.cacheDir}/gen');
    if (!gen.existsSync()) return;
    // (those of commands that were killed)
    final old = DateTime.now().subtract(const Duration(days: 1));
    for (final dir in gen.listSync(followLinks: false).whereType<Directory>()) {
      final name = dir.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      if (RegExp(r'^task\d+-\d+$').hasMatch(name) && dir.statSync().modified.isBefore(old)) _remove(dir);
    }
  }

  /// Deletes the builds in the cache folder [cacheDir], and says how many there were: only folders of [_writeGeneratedBundle].
  static int clearBuilds(String cacheDir) {
    final split = Directory('$cacheDir/split');
    final caches = [cacheDir, if (split.existsSync()) for (final d in split.listSync(followLinks: false).whereType<Directory>()) d.path];
    var n = 0;
    for (final gen in caches.map((c) => Directory('$c/gen')).where((d) => d.existsSync())) {
      for (final dir in gen.listSync(followLinks: false).whereType<Directory>()) {
        final name = dir.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
        if (!RegExp(r'^(b\d+|task\d+-\d+)$').hasMatch(name) || !File('${dir.path}/lyn_bundle.dart').existsSync()) continue;
        _remove(dir);
        n++;
      }
    }
    return n;
  }

  void removeBuild() {
    if (lastBundlePath != null) _remove(File(lastBundlePath!).parent);
  }

  /// Whether a folder in `gen/` was written by [_writeGeneratedBundle]. The cache folder of lyn.json can have other things in
  /// it, and `"cache": "."` makes `gen/` one of the app's own folders: what Lyn didn't make isn't deleted.
  static bool _isBuild(Directory dir) =>
      !FileSystemEntity.isLinkSync(dir.path) && ['lyn_shared.dart', 'lyn_bundle.dart'].any((name) => File('${dir.path}/$name').existsSync());

  static void _remove(Directory dir) {
    if (!_isBuild(dir)) return;
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // (another one removed it)
    }
  }

  /// A file's address for a line `import '…'`. (Uri leaves an apostrophe in a folder's name as it is.)
  static String _importOf(String path) => Uri.file(path).toString().replaceAll("'", '%27');

  /// Writes compiled `.dart` modules + `lyn_bundle.dart` + `lyn_worker.dart` + `package_config.json`.
  String _writeGeneratedBundle(int buildId) {
    final genDir = Directory('${config.cacheDir}/gen/$_build$buildId');
    if (_isBuild(genDir)) genDir.deleteSync(recursive: true); // (of an earlier run)
    genDir.createSync(recursive: true);
    final outdated = Directory('${config.cacheDir}/gen/$_build${buildId - 3}');
    if (buildId > 3 && _isBuild(outdated)) outdated.deleteSync(recursive: true);

    final modFiles = <String>[];
    for (final cf in compiledFiles.values) {
      final fileName = '${cf.className}.dart';
      final code = cf.dartCode.replaceFirst(
        '// __LYN_SHARED_IMPORT__',
        "import 'lyn_shared.dart';",
      );
      File('${genDir.path}/$fileName').writeAsStringSync(code, flush: true);
      modFiles.add(fileName);
    }

    // Generate `lyn_shared.dart` re-exporting all compiled modules for cross-file .lynd symbol sharing
    final sharedSb = StringBuffer()
      ..writeln('// Generated shared exports barrel by lyn-dart.')
      ..writeln('// ignore_for_file: unused_import');
    for (final mf in modFiles) {
      sharedSb.writeln("export '$mf';");
    }
    File('${genDir.path}/lyn_shared.dart').writeAsStringSync(sharedSb.toString(), flush: true);

    // Generate `lyn_bundle.dart` exporting `LynApp buildLynApp(LynConfig cfg)`
    final sb = StringBuffer()
      ..writeln('// Generated project bundle by lyn-dart.')
      ..writeln('// ignore_for_file: unused_import, unused_local_variable')
      ..writeln("import 'dart:async';")
      ..writeln("import 'package:lyn_dart/lyn_dart.dart';");
    for (final mf in modFiles) {
      sb.writeln("import '$mf';");
    }
    final middlewareOf = _writeMiddlewareFiles(genDir, sb);
    String middlewares(Iterable<String> owners) => '[${owners.map((o) => middlewareOf[o]).nonNulls.map((m) => '...$m').join(', ')}]';
    if (config.bootstrap != null && File(config.bootstrap!).existsSync()) {
      final relBoot = _importOf(File(config.bootstrap!).absolute.path);
      sb.writeln("import '$relBoot' as app_bootstrap;");
    }
    final migrations = [
      if (Directory(config.migrationsDir).existsSync())
        for (final f in Directory(config.migrationsDir).listSync().whereType<File>())
          if (f.path.endsWith('.dart') && RegExp(r'\bmigration\s*=').hasMatch(f.readAsStringSync())) f.absolute.path,
    ]..sort();
    for (final (i, path) in migrations.indexed) {
      sb.writeln("import '${_importOf(path)}' as migration_$i;");
    }
    sb.writeln();
    sb.writeln('LynApp buildLynApp(LynConfig cfg) {');
    sb.writeln('  final app = LynApp(cfg);');
    for (var i = 0; i < migrations.length; i++) {
      sb.writeln('  app.migrations.add(migration_$i.migration);');
    }

    // The lines of the .lynd files, for error messages
    for (final cf in compiledFiles.values) {
      final path = _literal(_relPath(cf.file));
      sb.writeln("  LynSourceMap.register('${cf.className}.dart', '\${cfg.root}/' $path, $path, const [${cf.lineMap.join(',')}]);");
    }

    // Instantiate each compiled module class
    for (final cf in compiledFiles.values) {
      sb.writeln('  final m_${cf.className} = ${cf.className}();');
    }

    // Register permissions discovered in .lynd sources
    for (final cf in compiledFiles.values) {
      final source = _literal(_relPath(cf.file));
      for (final key in {...cf.analysis.discoveredPermissions, for (final u in cf.analysis.permissionUses) u.key}) {
        final uses = [
          for (final s in _usesOf(cf, key)) '{${[for (final e in s.entries) "'${e.key}': ${e.value is int ? e.value : _literal('${e.value}')}"].join(', ')}}', //
        ];
        sb.writeln('  Permissions.define(${_literal(key)}, source: $source, sources: const [${uses.join(', ')}]);');
      }
    }
    // What an annotation says about a key wins over a mere use of it in another file
    for (final cf in compiledFiles.values) {
      final source = _literal(_relPath(cf.file));
      for (final p in [
        for (final c in cf.analysis.components) ...c.permissions,
        for (final f in cf.analysis.functions) ...f.permissions,
      ]) {
        if ('${p.label}${p.group}${p.description}'.isEmpty) continue;
        sb.writeln('  Permissions.define(${_literal(p.key)}, label: ${_literal(p.label)}, category: ${_literal(p.group)}, description: ${_literal(p.description)}, source: $source, sources: const []);');
      }
    }

    // Register components & JS bundles
    for (final cf in compiledFiles.values) {
      for (final comp in cf.analysis.components) {
        final js = cf.jsComponents[comp.name] ?? '';
        sb.writeln(
          '  app.registerComponent(${LynJson.dartQuote(comp.name)}, (props, req) => m_${cf.className}.${comp.name}(props), js: ${LynJson.dartQuote(js)}, auth: ${_authCode(comp.auth)}, permissions: ${_permissionsCode(comp.permissions)});',
        );
      }
    }

    // Register layouts
    layouts.forEach((relKey, pair) {
      final layName = relKey.isEmpty ? 'RootLayout' : 'Layout_${relKey.replaceAll('/', '_')}';
      sb.writeln(
        "  app.registerLayout(${LynJson.quote(layName)}, (children) => m_${pair.$1}.${pair.$2.name}({'children': children}));",
      );
    });

    // Register pages & 404
    for (final p in pages) {
      final layList = p.layouts.map(LynJson.quote).join(', ');
      // A layout's guards hold for every page inside it, before any of it renders
      final layoutComps = [for (final (_, c) in p.layoutComps) c];
      final guards = [
        'params: ${_paramsCode(p.comp.params)}',
        'auth: ${_authCode(p.comp.auth)}',
        'layoutAuth: const [${layoutComps.where((c) => c.auth != null).map((c) => _authCode(c.auth)).join(', ')}]',
        'permissions: ${_permissionsCode([for (final c in layoutComps) ...c.permissions, ...p.comp.permissions])}',
        'rateLimits: ${_rateLimitsCode([for (final c in layoutComps) ...c.rateLimits, ...p.comp.rateLimits])}',
        'middlewares: ${middlewares([for (final (cls, c) in p.layoutComps) '$cls.${c.name}', '${p.className}.${p.componentName}'])}',
      ].join(', ');
      sb.writeln(p.isNotFound
          ? '  app.registerNotFoundPage(${LynJson.quote(p.componentName)}, (props, req) => m_${p.className}.${p.componentName}(props), layouts: const [$layList], $guards);'
          : '  app.registerPage(${LynJson.dartQuote(p.pattern)}, ${LynJson.quote(p.componentName)}, (props, req) => m_${p.className}.${p.componentName}(props), layouts: const [$layList], $guards);');
    }

    // Register RPC functions
    for (final (cls, fn) in serverFunctions) {
      final serviceOnly = fn.service != null && fn.admin == null && !_calledByBrowser.contains(fn);
      final callArgs = _emitCallDispatchArgs(fn.params);
      final svcCode = fn.service != null ? 'ServiceAnn(${LynJson.quote(fn.service!.name)})' : 'null';
      final admCode = fn.admin != null ? _emitAdminAnn(fn.admin!) : 'null';
      sb.writeln(
        '  app.rpc.registerFn(${LynJson.quote(fn.name)}, (args, named, req) => m_$cls.${fn.name}($callArgs), params: ${_paramsCode(fn.params)}, auth: ${_authCode(fn.auth)}, permissions: ${_permissionsCode(fn.permissions)}, rateLimits: ${_rateLimitsCode(fn.rateLimits)}, middlewares: ${middlewares(['$cls.${fn.name}'])}, service: $svcCode, ${serviceOnly ? 'serviceOnly: true, ' : ''}admin: $admCode, docSummary: ${LynJson.dartQuote(fn.docSummary)}, ${_placeCode(cls, fn)}, callers: ${_literal(callersOf(fn.name))});',
      );
    }

    // Register JSON / Multipart Endpoints
    for (final (cls, fn) in endpoints) {
      final methods = fn.route!.methods.map(LynJson.quote).join(', ');
      final admCode = fn.admin != null ? _emitAdminAnn(fn.admin!) : 'null';
      final epCall = fn.params.isEmpty
          ? 'm_$cls.${fn.name}()'
          : (fn.params.length == 1 && fn.params.first.type == 'LynRequest'
              ? 'm_$cls.${fn.name}(req)'
              : '(() { final a = EndpointArgs.bind(req, ${_paramsCode(fn.params)}); return m_$cls.${fn.name}(${_emitEndpointCallArgs(fn.params)}); })()');
      sb.writeln(
        '  app.registerEndpoint(${LynJson.quote(fn.route!.path)}, ${LynJson.quote(fn.name)}, (req) => $epCall, methods: const [$methods], params: ${_paramsCode(fn.params)}, auth: ${_authCode(fn.auth)}, permissions: ${_permissionsCode(fn.permissions)}, rateLimits: ${_rateLimitsCode(fn.rateLimits)}, middlewares: ${middlewares(['$cls.${fn.name}'])}, admin: $admCode, docSummary: ${LynJson.dartQuote(fn.docSummary)}, ${_placeCode(cls, fn)});',
      );
    }

    if (config.bootstrap != null && File(config.bootstrap!).existsSync()) {
      sb.writeln('  app_bootstrap.bootstrap(app);');
    }

    sb.writeln('  if (!cfg.dev) Session.useDefault();');
    sb.writeln('  if (cfg.dev) { app.hot(); if (cfg.studio) app.studio(); }');
    // While developing the console is there for whoever sits at this computer; on a server the app turns it on
    sb.writeln('  if ((cfg.admin || cfg.dev) && app.adminInstance == null) { app.admin(allowLoopbackDev: cfg.dev || !Env.isProduction()); }');
    sb.writeln('  return app;');
    sb.writeln('}');

    final bundlePath = '${genDir.path}/lyn_bundle.dart';
    File(bundlePath).writeAsStringSync(sb.toString(), flush: true);

    // Generate `lyn_worker.dart` entrypoint for Isolate.spawnUri hot reload
    const workerCode = '''
import 'dart:isolate';
import 'package:lyn_dart/lyn_dart.dart';
import 'lyn_bundle.dart';

Future<void> main(List<String> args, SendPort replyTo) => runLynWorker(args, replyTo, buildLynApp);
''';
    File('${genDir.path}/lyn_worker.dart').writeAsStringSync(workerCode, flush: true);
    _ensureCachePackageConfig();
    return bundlePath;
  }

  /// Where [fn] is written, for Studio and the admin console.
  String _placeCode(String className, FnDef fn) {
    final file = compiledFiles.values.firstWhere((c) => c.className == className).file;
    return 'file: ${_literal(_relPath(file))}, line: ${fn.line}';
  }

  /// The components whose browser code calls the server function [name].
  List<String> callersOf(String name) => [
        for (final cf in compiledFiles.values)
          for (final MapEntry(key: component, value: js) in cf.jsComponents.entries)
            if (js.contains('callServer("$name"') || js.contains('__pe.server("$name"')) component,
      ];

  String _emitCallDispatchArgs(List<ParamDef> params) {
    final parts = <String>[];
    var posIdx = 0;
    for (final p in params) {
      if (p.isNamed) {
        parts.add(
          "${p.name}: named.containsKey(${LynJson.quote(p.name)}) ? named[${LynJson.quote(p.name)}] : ${p.defaultExpr ?? 'null'}",
        );
      } else {
        final expr = 'args.length > $posIdx ? args[$posIdx] : ${p.defaultExpr ?? 'null'}';
        parts.add(expr);
        posIdx++;
      }
    }
    return parts.join(', ');
  }

  /// The arguments of an endpoint's call, out of `a`, what [EndpointArgs.bind] made of the request.
  String _emitEndpointCallArgs(List<ParamDef> params) => params.map((p) {
        final key = LynJson.dartQuote(p.name);
        final value = p.type == 'LynRequest'
            ? 'req'
            : p.defaultExpr == null
                ? 'a[$key]'
                : 'a.containsKey($key) ? a[$key] : ${p.defaultExpr}';
        return p.isNamed ? '${p.name}: $value' : value;
      }).join(', ');

  static String _paramsCode(Iterable<ParamDef> params) => 'const [${params.map((p) =>
      'ParamDef(type: ${LynJson.dartQuote(p.type)}, name: ${LynJson.dartQuote(p.name)}, defaultExpr: ${p.defaultExpr == null ? 'null' : LynJson.dartQuote(p.defaultExpr!)}, isNamed: ${p.isNamed}, isOptionalPositional: ${p.isOptionalPositional}, isRequired: ${p.isRequired})').join(', ')}]';

  String _emitAdminAnn(AdminAnn a) =>
      'AdminAnn(${a.toMap().entries.map((e) => '${e.key}: ${_literal(e.value)}').join(', ')})';

  /// [value], which the analyzer read from an annotation, as Dart code.
  static String _literal(Object? value) => switch (value) {
        String() => LynJson.dartQuote(value),
        List() => 'const [${value.map(_literal).join(', ')}]',
        Map() => 'const {${value.entries.map((e) => '${_literal(e.key)}: ${_literal(e.value)}').join(', ')}}',
        _ => '$value',
      };

  /// Writes `.lyn-cache/.dart_tool/package_config.json` resolving `package:lyn_dart` so ANY
  /// standalone `.lynd` directory compiles & runs in `Isolate.spawnUri` with zero extra setup!
  File _ensureCachePackageConfig() {
    final toolDir = Directory('${config.cacheDir}/.dart_tool');
    if (!toolDir.existsSync()) toolDir.createSync(recursive: true);
    final lynRoot = _findLynDartPackageRoot();
    final cfgFile = File('${toolDir.path}/package_config.json');
    final cfgJson = {
      'configVersion': 2,
      'packages': [
        {
          'name': 'lyn_dart',
          'rootUri': Uri.directory(lynRoot).toString(),
          'packageUri': 'lib/',
          'languageVersion': '3.5',
        },
      ],
    };
    final text = const JsonEncoder.withIndent('  ').convert(cfgJson);
    if (!cfgFile.existsSync() || cfgFile.readAsStringSync() != text) {
      // At once, for another process may be reading it
      File('${cfgFile.path}.$pid')
        ..writeAsStringSync(text, flush: true)
        ..renameSync(cfgFile.path);
    }
    return cfgFile;
  }

  /// The folder of the lyn_dart package that `package:lyn_dart` imports in generated code resolve to.
  static String lynDartPackageRoot() => _findLynDartPackageRoot();

  static String _findLynDartPackageRoot() {
    final home = Platform.environment['LYN_DART_HOME'];
    if (home != null && File('$home/lib/lyn_dart.dart').existsSync()) {
      return Directory(home).absolute.path;
    }
    try {
      // (also in the isolate that runs an app, whose script and folder are the app's)
      final library = Isolate.resolvePackageUriSync(Uri.parse('package:lyn_dart/lyn_dart.dart'));
      if (library != null && library.isScheme('file') && File.fromUri(library).existsSync()) return File.fromUri(library).parent.parent.path;
    } on UnsupportedError {
      // A compiled program has no packages
    }
    for (final start in [
      File.fromUri(Platform.script).parent.path,
      Directory.current.path,
    ]) {
      var cur = Directory(start).absolute;
      for (var i = 0; i < 7; i++) {
        if (File('${cur.path}/lib/lyn_dart.dart').existsSync()) return cur.path;
        final p = cur.parent;
        if (p.path == cur.path) break;
        cur = p;
      }
    }
    return Directory.current.absolute.path;
  }

  /// Spawns the compiled `.lynd` project in a Dart VM child Isolate for live execution & HMR!
  Future<void> startWorker() async {
    if (lastBundlePath == null) {
      final report = compileAll();
      if (!report.ok) {
        throw CompileError(
          report.diagnostics.first['message']?.toString() ?? 'Compile failed',
          report.diagnostics.first['file']?.toString() ?? '<project>',
          (report.diagnostics.first['line'] as int?) ?? 1,
          (report.diagnostics.first['column'] as int?) ?? 1,
        );
      }
    }
    if (lastBundlePath == null) {
      throw WorkerStartException('There are no .lynd files in ${config.sourceDirs.join(', ')}.', StackTrace.empty);
    }
    final workerUri = Uri.file(
      '${File(lastBundlePath!).parent.path}/lyn_worker.dart',
    );
    final pkgCfgUri = Uri.file('${config.cacheDir}/.dart_tool/package_config.json');
    final next = await _compiled(() => WorkerHost.start(workerUri, packageConfig: pkgCfgUri, options: {
      'root': config.root,
      'dev': config.dev,
      'admin': config.admin,
      'studio': config.studio,
      if (serviceName != null) 'service': serviceName,
      if (extraEnv.isNotEmpty) 'env': extraEnv,
      if (replayDir != null) 'replayDir': replayDir,
      if (program != null) 'program': program,
      if (activityDir != null) 'activityDir': activityDir,
      if (BrowserRuntime.resolveDistDir() != null) 'distDir': BrowserRuntime.resolveDistDir(),
    }));
    final old = _worker;
    _worker = next;
    if (old != null) unawaited(old.retire(grace: const Duration(seconds: 10)));
  }

  /// Turns the Dart compiler's errors, which name generated files, into errors at the lines of the app's own.
  static Future<T> _compiled<T>(Future<T> Function() start) async {
    try {
      return await start();
    } on IsolateSpawnException catch (e) {
      throw dartErrors(e.message.replaceFirst('Unable to spawn isolate: ', ''));
    }
  }

  static DartErrors dartErrors(String text) {
      final found = [
        for (final m in RegExp(r'^(?:file://)?(.+?):(\d+):(\d+): Error: (.*)$', multiLine: true).allMatches(text))
          _atSource(m.group(4)!, m.group(1)!, int.parse(m.group(2)!), int.parse(m.group(3)!)),
      ];
      return DartErrors(found.isEmpty ? [CompileError(text.trim(), '<project>')] : found);
  }

  static CompileError _atSource(String message, String file, int line, int column) {
    final entry = LynSourceMap.forFile(file);
    final source = entry?.sourceLine(line) ?? 0;
    return source > 0 ? CompileError(message, entry!.sourceFile, source, 1) : CompileError(message, file, line, column);
  }

  /// The files whose change makes another app: .lynd files, Dart code of the app, and its configuration.
  Map<String, String> _sources() {
    final files = [
      ...discoverLyndFiles().map(File.new),
      if (config.bootstrap != null) File(config.bootstrap!),
      for (final name in const ['lyn.json', '.env']) File('${config.root}${Platform.pathSeparator}$name'),
      for (final dir in [for (final name in const ['app', 'lib']) '${config.root}${Platform.pathSeparator}$name', config.migrationsDir])
        if (Directory(dir).existsSync())
          ...Directory(dir).listSync(recursive: true, followLinks: false).whereType<File>().where((f) => f.path.endsWith('.dart')),
    ];
    return {
      for (final f in files)
        if (f.existsSync()) f.absolute.path: FileStamp.of(f),
    };
  }

  /// What the running app is made of, or of what it couldn't be made.
  Map<String, String> _running = const {};

  /// Why the last change isn't running. Pages show it instead of the old app, until it is fixed.
  Object? failure;

  /// Compiles and starts the app again when one of its files changed. Completes with whether one did; see [failure].
  Future<bool> reloadIfChanged() async {
    final now = _sources();
    if (_running.isEmpty) _running = now;
    final changed = [
      for (final path in {...now.keys, ..._running.keys})
        if (now[path] != _running[path]) _relPath(path),
    ];
    if (changed.isEmpty) return false;
    _running = now;
    try {
      if (changed.contains('lyn.json')) {
        config = LynConfig.load(config.root, dev: config.dev, admin: config.admin ? true : null, studio: config.studio)
            .copyWith(cacheDir: config.cacheDir);
      }
      final report = compileAll();
      if (!report.ok) {
        throw DartErrors([
          for (final d in report.diagnostics)
            CompileError('${d['message']}', '${d['file']}', d['line'] as int, d['column'] as int),
        ]);
      }
      await startWorker();
      failure = null;
    } catch (e) {
      failure = e;
    }
    _hmr?.setCode(_codeVersion, changed);
    return true;
  }

  String get _codeVersion =>
      sha1Hex('${failure ?? ''}|${_running.entries.map((e) => '${e.key}:${e.value}').join('|')}').substring(0, 12);

  HmrManager? _hmr;

  /// Answers a request as `lynd serve` does: hot reloading's own URL and the error of the last change here, all else in the app.
  Future<LynResponse> handle(LynRequest req) async {
    if (config.dev && req.path == '/_lyn/hmr') {
      final tools = LynStudio(config: config, router: LynRouter(), rpcRegistry: ServerRegistry(), profiler: Profiler());
      final hmr = _hmr ??= HmrManager(uiDir: config.uiDir, publicDir: config.publicDir, codeVersion: _codeVersion);
      return tools.refuseRequest(req) ?? hmr.handleRequest(req);
    }
    if (failure != null && req.method == 'GET' && (req.header('accept') ?? '').contains('text/html') && !req.path.startsWith('/_lyn/')) {
      return DevErrorPage.render(failure!, StackTrace.empty, dev: config.dev, request: req);
    }
    return handleInWorker(req);
  }

  /// Forwards a [LynRequest] to the live compiled `.lynd` worker Isolate and returns its [LynResponse].
  Future<LynResponse> handleInWorker(LynRequest req) async {
    if (_worker == null || _worker!.isGone) await startWorker();
    return _worker!.handle(req);
  }

  /// Runs a command that needs the app, such as `queue:work`, in its worker.
  Future<int> runTask(List<String> args, {required void Function(String) out, required void Function(String) err}) async {
    if (_worker == null || _worker!.isGone) await startWorker();
    return _worker!.task(args, out: out, err: err);
  }

  void dispose() {
    _hmr?.dispose();
    _worker?.retire();
    _worker = null;
  }

  List<Map<String, dynamic>> _usesOf(CompiledFile file, String key) => [
        for (final u in file.analysis.permissionUses)
          if (u.key == key) {'kind': u.kind, 'tag': u.tag, 'component': u.component, 'file': _relPath(file.file), 'line': u.line},
      ];

  String _relPath(String abs) {
    if (abs.startsWith(config.root)) {
      final sub = abs.substring(config.root.length);
      return sub.startsWith('/') || sub.startsWith('\\') ? sub.substring(1) : sub;
    }
    return abs;
  }
}
