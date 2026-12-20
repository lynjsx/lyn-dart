/// Full-featured `lynd` CLI matching phpeir's `lyn` CLI:
/// new, serve, check, build, compile, list, make, make:page, make:model, make:migration,
/// migrate, queue:*, schedule:*, ui:*, split:plan, service:keygen, lsp, version.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' hide HttpException;
import '../../lyn_dart.dart';
import 'crud.dart';
import 'split.dart';

class LynCli {
  static const String version = lynVersion;

  static Future<int> run(List<String> args, {StringSink? out, StringSink? err}) async {
    final stdoutSink = out ?? stdout;
    final stderrSink = err ?? stderr;

    if (args.isEmpty || args.first == '--help' || args.first == '-h' || args.first == 'help') {
      _printHelp(stdoutSink);
      return 0;
    }

    final cmd = args.first;
    final rest = args.sublist(1);

    try {
      switch (cmd) {
        case 'version':
        case '--version':
        case '-v':
          stdoutSink.writeln('lyn-dart $version (.lynd)');
          return 0;
        case 'new':
          return _cmdNew(rest, stdoutSink, stderrSink);
        case 'check':
          return _cmdCheck(rest, stdoutSink, stderrSink);
        case 'compile':
        case 'build':
          return await _cmdCompile(rest, stdoutSink, stderrSink);
        case 'list':
          return _cmdList(rest, stdoutSink, stderrSink);
        case 'serve':
          return await _cmdServe(rest, stdoutSink, stderrSink);
        case 'make':
          return _cmdMakeComponent(rest, stdoutSink, stderrSink);
        case 'make:page':
          return _cmdMakePage(rest, stdoutSink, stderrSink);
        case 'make:crud':
          return _cmdMakeCrud(rest, stdoutSink, stderrSink);
        case 'make:model':
          return _cmdMakeModel(rest, stdoutSink, stderrSink);
        case 'make:migration':
          return _cmdMakeMigration(rest, stdoutSink, stderrSink);
        case 'ui:list':
          for (final c in UiKit.catalog) {
            stdoutSink.writeln('  ${c.name.padRight(14)} [${c.category}] ${c.summary}');
          }
          return 0;
        case 'ui:add':
          if (rest.isEmpty) {
            stderrSink.writeln('Usage: lynd ui:add <ComponentName> [--dir DIR] [--force]');
            return 1;
          }
          final dir = _opt(rest, '--dir') ?? Directory.current.path;
          final path = UiKit.addToProject(rest.first, dir, overwrite: rest.contains('--force'));
          stdoutSink.writeln('Installed UI component -> $path');
          return 0;
        case 'ui:crud':
          if (rest.isEmpty) {
            stderrSink.writeln('Usage: lynd ui:crud <ResourceName> [field1,field2,...] [--dir DIR] [--force]');
            return 1;
          }
          final dir = _opt(rest, '--dir') ?? Directory.current.path;
          final fields = rest.length > 1 && !rest[1].startsWith('--')
              ? rest[1].split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList()
              : const ['name', 'status'];
          final src = UiKit.generateCrudPage(rest.first, fields);
          final outDir = Directory('$dir/ui/pages');
          if (!outDir.existsSync()) outDir.createSync(recursive: true);
          final outFile = File('${outDir.path}/${rest.first.toLowerCase()}.lynd');
          if (!rest.contains('--force') && _exists(outFile, stderrSink)) return 1;
          outFile.writeAsStringSync(src, flush: true);
          stdoutSink.writeln('Generated CRUD page -> ${outFile.path}');
          return 0;
        case 'ui:export':
          if (rest.isEmpty) {
            stderrSink.writeln('Usage: lynd ui:export <path/to/Component.lynd>');
            return 1;
          }
          stdoutSink.writeln(const JsonEncoder.withIndent('  ').convert(UiKit.exportBundle(rest.first)));
          return 0;
        case 'ui:install':
          if (rest.isEmpty) {
            stderrSink.writeln('Usage: lynd ui:install <bundle.json> [--dir DIR]');
            return 1;
          }
          final dir = _opt(rest, '--dir') ?? Directory.current.path;
          final installed = UiKit.installBundleJson(File(rest.first).readAsStringSync(), dir);
          stdoutSink.writeln('Installed bundle -> $installed');
          return 0;
        case final task when appTasks.contains(task):
          return await _cmdAppTask(args, stdoutSink, stderrSink);
        case 'split:plan':
          return _cmdSplitPlan(rest, stdoutSink, stderrSink);
        case 'service:keygen':
          final svcName = rest.isNotEmpty ? rest.first : 'gateway';
          final kp = Ed25519.generateKeyPair();
          stdoutSink.writeln('# Ed25519 Service Mesh Key Pair for "$svcName"');
          stdoutSink.writeln('LYN_SERVICE_SIGNING_KEY=${kp.seedBase64Url}');
          stdoutSink.writeln('LYN_SERVICE_PUBLIC_KEYS=$svcName:${kp.publicKeyBase64Url}');
          return 0;
        case 'lsp':
          await LspServer().serveStdio();
          return 0;
        default:
          stderrSink.writeln('Unknown command "$cmd". Run `lynd help` for usage.');
          return 1;
      }
    } on ArgumentError catch (e) {
      stderrSink.writeln('Error: ${e.message}');
      return 1;
    } on StateError catch (e) {
      stderrSink.writeln('Error: ${e.message}');
      return 1;
    } catch (e) {
      stderrSink.writeln('Error: $e');
      return 1;
    }
  }

  static int _cmdNew(List<String> args, StringSink out, StringSink err) {
    final pos = args.where((a) => !a.startsWith('--')).toList();
    if (pos.isEmpty) {
      err.writeln('Usage: lynd new <app-name> [--minimal|--api|--saas]');
      return 1;
    }
    final name = pos.first;
    final preset = args.contains('--api')
        ? 'api'
        : (args.contains('--minimal') ? 'minimal' : (args.contains('--saas') ? 'saas' : 'default'));
    final root = Directory(name);
    if (root.existsSync() && root.listSync().isNotEmpty) {
      err.writeln('Target directory "$name" already exists and is not empty.');
      return 1;
    }
    Directory('${root.path}/ui/pages').createSync(recursive: true);
    Directory('${root.path}/ui/components').createSync(recursive: true);
    Directory('${root.path}/public').createSync(recursive: true);

    final appKey = randomHex(32); // 64-char secret (>=32 bytes — H-03)
    File('${root.path}/.env').writeAsStringSync(
      'APP_ENV=local\nAPP_KEY=$appKey\n',
    );
    File('${root.path}/.env.example').writeAsStringSync(
      'APP_ENV=local\nAPP_KEY=\n',
    );
    File('${root.path}/lyn.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
      'title': name,
      'ui': 'ui',
      'pages': 'ui/pages',
      'cache': '.lyn-cache',
      'public': 'public',
      'navigation': 'spa',
      'admin': preset == 'saas' || preset == 'default',
    }));

    if (preset == 'api') {
      // H-04: Health endpoint NEVER exposes Dart runtime version!
      File('${root.path}/ui/pages/index.lynd').writeAsStringSync('''
@Route('/api/health', methods: ['GET'])
Dict health() {
  return dict('ok', true, 'status', 'healthy');
}

LynNode HomePage() {
  Page.title('$name API');
  return (
    <main style="max-width:720px;margin:40px auto;font-family:system-ui,sans-serif">
      <h1>$name API</h1>
      <p>GET <code>/api/health</code></p>
    </main>
  );
}
''');
    } else {
      File('${root.path}/ui/pages/index.lynd').writeAsStringSync('''
String greet(String name) {
  final clean = trim(name);
  return clean.isEmpty ? 'Hello from Dart!' : 'Hello, \$clean! (verified on server)';
}

LynNode HomePage() {
  Page.title('$name — Lyn Dart');
  var name = state('');
  var reply = state('');
  var count = state(0);

  return (
    <main style="max-width:720px;margin:48px auto;font-family:system-ui,sans-serif;padding:0 20px">
      <h1>$name</h1>
      <p>Reactive full-stack Dart app — zero JavaScript framework, zero bundler.</p>
      <div style="display:flex;gap:8px;margin:20px 0">
        <button onClick={() { count = max(0, count - 1); }}>−</button>
        <strong>{count}</strong>
        <button onClick={() { count = count + 1; }}>+</button>
      </div>
      <div style="display:flex;gap:8px">
        <input value={name} placeholder="Your name..." onInput={(e) { name = e.target.value; }} />
        <button onClick={() { reply = greet(name); }}>Greet on Server</button>
      </div>
      {truthy(reply) ? <p style="color:#059669"><strong>{reply}</strong></p> : null}
    </main>
  );
}
''');
    }

    _writeVsCode(Directory('${root.path}/.vscode'));

    final displayDir = name.startsWith('/') || name.startsWith('.') ? name : './$name';
    out.writeln('Created Lyn Dart ($preset) app in $displayDir');
    out.writeln('  cd $name && lynd serve');
    return 0;
  }

  /// Debugging in VS Code: docs/editors.md has the same files.
  static void _writeVsCode(Directory dir) {
    dir.createSync(recursive: true);
    File('${dir.path}/launch.json').writeAsStringSync(r'''
{
  "version": "0.2.0",
  "configurations": [
    {
      "name": "Lyn: browser only",
      "type": "chrome",
      "request": "launch",
      "url": "http://127.0.0.1:8080",
      "webRoot": "${workspaceFolder}",
      "preLaunchTask": "lynd serve",
      "skipFiles": ["**/_lyn/**"]
    }
  ]
}
''');
    File('${dir.path}/tasks.json').writeAsStringSync(r'''
{
  "version": "2.0.0",
  "tasks": [
    {
      "label": "lynd serve",
      "type": "shell",
      "command": "lynd serve --reuse",
      "options": { "cwd": "${workspaceFolder}" },
      "isBackground": true,
      "problemMatcher": {
        "owner": "lyn",
        "pattern": { "regexp": "^(__lyn_none__)(\\d+)(.*)$", "file": 1, "line": 2, "message": 3 },
        "background": {
          "activeOnStart": true,
          "beginsPattern": "^__lyn_none__$",
          "endsPattern": "^Lyn Dart dev server (already )?running at "
        }
      }
    }
  ]
}
''');
    File('${dir.path}/settings.json').writeAsStringSync('''
{
  "debug.allowBreakpointsEverywhere": true
}
''');
  }

  static int _cmdCheck(List<String> args, StringSink out, StringSink err) {
    final dir = _appDir('check', args, err);
    if (dir == null) return 1;
    final proj = LynProject(LynConfig.load(dir));
    final report = proj.compileAll(writeToCache: true);
    if (report.ok) {
      out.writeln('✓ Checked ${report.fileCount} .lynd file(s) — 0 errors.');
      return 0;
    }
    for (final d in report.diagnostics) {
      err.writeln('${d['file']}:${d['line']}:${d['column']}: ${d['message']}');
    }
    err.writeln('Found ${report.diagnostics.length} error(s).');
    return 1;
  }

  static Future<int> _cmdCompile(List<String> args, StringSink out, StringSink err) async {
    final target = _positional(args);
    if (target != null && FileSystemEntity.isFileSync(target)) {
      final cf = FileCompiler.compileFile(target);
      out.writeln('Compiled $target -> ${cf.className} (${cf.analysis.components.length} components, ${cf.analysis.functions.length} functions)');
      return 0;
    }
    final dir = _appDir('build', args, err);
    if (dir == null) return 1;
    final proj = LynProject(LynConfig.load(dir));
    final report = proj.compileAll(writeToCache: true);
    if (!report.ok) {
      for (final d in report.diagnostics) {
        err.writeln('${d['file']}:${d['line']}:${d['column']}: ${d['message']}');
      }
      return 1;
    }
    if (!args.contains('--exe')) {
      out.writeln('Built ${report.fileCount} .lynd file(s) -> ${proj.lastBundlePath ?? '.lyn-cache/gen'}');
      return 0;
    }
    if (proj.lastBundlePath == null) {
      err.writeln('There are no .lynd files in ${proj.config.uiDir}.');
      return 1;
    }
    final String program;
    try {
      program = await AppBuild.run(proj, _opt(args, '--out') ?? '${proj.config.root}/dist', targetOs: _opt(args, '--target-os'), targetArch: _opt(args, '--target-arch'));
    } on DartErrors catch (e) {
      err.writeln('$e\nFound ${e.errors.length} error(s).');
      return 1;
    }
    out.writeln('Built ${report.fileCount} .lynd file(s) -> $program');
    out.writeln('Copy its folder to the server and start the program there. It needs, as variables or in an .env file next to it:');
    out.writeln('  APP_KEY               a secret of your own, such as ${randomHex(32)}');
    if (proj.config.admin) out.writeln('  LYN_ADMIN_PASSWORD    for the admin console, unless your code says who may open it');
    out.writeln('  PORT                  8080 without it');
    return 0;
  }

  static int _cmdList(List<String> args, StringSink out, StringSink err) {
    final dir = _appDir('list', args, err);
    if (dir == null) return 1;
    final proj = LynProject(LynConfig.load(dir))..compileAll(writeToCache: false);
    out.writeln('Pages (${proj.pages.length}):');
    for (final p in proj.pages) {
      out.writeln('  ${p.pattern.padRight(28)} -> ${p.componentName}');
    }
    out.writeln('Endpoints (${proj.endpoints.length}):');
    for (final (_, fn) in proj.endpoints) {
      out.writeln('  ${fn.route!.methods.join(',').padRight(10)} ${fn.route!.path.padRight(24)} -> ${fn.name}()');
    }
    out.writeln('Server Functions / RPC (${proj.serverFunctions.length}):');
    for (final (_, fn) in proj.serverFunctions) {
      out.writeln('  ${fn.name}(${fn.params.map((p) => '${p.type} ${p.name}').join(', ')})');
    }
    if (proj.discoveredPermissions.isNotEmpty) {
      out.writeln('RBAC Permissions (${proj.discoveredPermissions.length}):');
      for (final k in proj.discoveredPermissions.toList()..sort()) {
        out.writeln('  - $k');
      }
    }
    return 0;
  }

  static Future<int> _cmdServe(List<String> args, StringSink out, StringSink err) async {
    final dir = _appDir('serve', args, err);
    if (dir == null) return 1;
    final host = _opt(args, '--host') ?? '127.0.0.1';
    final port = int.tryParse(_opt(args, '--port') ?? '8080') ?? 8080;
    final enableAdmin = args.contains('--admin');
    final svc = _opt(args, '--service');
    final node = _opt(args, '--node'); // (a process that --split started)
    if (args.contains('--split') && svc != null) {
      err.writeln('--split starts the services and the web app. Leave --service out.');
      return 1;
    }

    if (svc != null && svc.isNotEmpty) {
      if (ServiceAuth.hmacSecret() == null && ServiceAuth.configuredPublicKeys().isEmpty) {
        err.writeln('WARNING: --service $svc started without INTERNAL_SERVICE_KEY or LYN_SERVICE_PUBLIC_KEYS; all RPC calls will be refused (finding #10).');
      }
    }

    // Before the app is compiled and its services start: they would do so for nothing
    final HttpServer server;
    try {
      server = await HttpServer.bind(host, port);
    } on SocketException catch (e) {
      final url = 'http://${host == '0.0.0.0' ? '127.0.0.1' : host}:$port';
      if (args.contains('--reuse') && await _servesProject(url, dir)) {
        out.writeln('Lyn Dart dev server already running at $url');
        return 0;
      }
      err.writeln("Can't listen on $host:$port: ${e.osError?.message ?? e.message}. Choose another port with --port.");
      return 1;
    }
    try {
      return await _serve(server, dir, args, out, err, host: host, enableAdmin: enableAdmin, svc: svc, node: node);
    } finally {
      await server.close(force: true);
    }
  }

  /// Whether the server at [url] is the dev server of the project in [dir].
  static Future<bool> _servesProject(String url, String dir) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5)
      ..findProxy = (_) => 'DIRECT';
    try {
      final res = await (await client.getUrl(Uri.parse('$url/_lyn/hmr'))).close().timeout(const Duration(seconds: 5));
      return res.headers.value('X-Lyn-Project') == LynProject.projectId(dir);
    } on Exception {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  static Future<int> _serve(HttpServer server, String dir, List<String> args, StringSink out, StringSink err,
      {required String host, required bool enableAdmin, String? svc, String? node}) async {
    var cfg = LynConfig.load(dir, dev: !Env.isProduction(), admin: enableAdmin ? true : null, studio: !Env.isProduction());
    final shared = cfg.cacheDir;
    if (node != null) {
      SplitServices.endWithParent();
      cfg = cfg.copyWith(cacheDir: '$shared/split/$node'); // each compiles on its own
    }
    final project = LynProject(cfg)
      ..serviceName = svc != null && svc.isNotEmpty ? svc : null
      ..sourceMaps = cfg.dev;
    if (node != null) project.replayDir = '$shared/split/replay';
    final report = project.compileAll(writeToCache: true);
    if (!report.ok) {
      for (final d in report.diagnostics) {
        err.writeln('${d['file']}:${d['line']}:${d['column']}: ${d['message']}');
      }
      return 1;
    }

    SplitServices? split;
    if (args.contains('--split')) {
      final services = {for (final (_, fn) in project.serverFunctions) if (fn.service != null) fn.service!.name};
      if (services.isEmpty) {
        out.writeln('No function has @Service, so there is nothing to split.');
      } else {
        final replicas = int.tryParse(_opt(args, '--replicas') ?? '1') ?? 0;
        if (replicas < 1 || replicas > 64) {
          err.writeln('--replicas takes a number from 1 to 64.');
          return 1;
        }
        final key = ServiceAuth.hmacSecret() ?? randomHex(32);
        split = await SplitServices.start(
          services: services, replicas: replicas, dir: cfg.root, key: key, out: out.writeln, err: err.writeln, //
        );
        project.extraEnv = {'INTERNAL_SERVICE_KEY': key, 'LYN_SPLIT_SERVICES': jsonEncode(split.addresses)};
      }
    }

    try {
      await project.startWorker();
    } on DartErrors catch (e) {
      err.writeln(e);
      err.writeln('Found ${e.errors.length} error(s).');
      split?.stop();
      return 1;
    } on WorkerStartException catch (e) {
      split?.stop();
      err.writeln('The app failed while starting: $e\n${e.stack}');
      return 1;
    }
    out.writeln('Lyn Dart dev server running at http://$host:${server.port}');
    split?.addresses.forEach((name, urls) => out.writeln('  Service $name: ${urls.join(', ')}'));
    if (cfg.studio && node == null) {
      out.writeln('  Lyn Studio:    http://$host:${server.port}/_lyn/studio');
    }
    if (cfg.admin && node == null) {
      out.writeln('  Admin Console: http://$host:${server.port}/_lyn/admin');
    }

    // Background HMR watcher
    Timer? watcher;
    var reloading = false;
    if (cfg.dev) {
      watcher = Timer.periodic(const Duration(milliseconds: 500), (_) async {
        try {
          if (reloading) return;
          reloading = true;
          if (await project.reloadIfChanged()) {
            project.failure == null
                ? out.writeln('[HMR] The app was compiled again and now runs.')
                : err.writeln('${project.failure}\n[HMR] The change has an error. The app before it goes on.');
          }
        } catch (e) {
          err.writeln('[HMR] $e');
        } finally {
          reloading = false;
        }
      });
    }

    Future<void> answer(HttpRequest httpReq) async {
      try {
        final lynReq = await LynRequest.fromHttpRequest(httpReq);
        final lynRes = await project.handle(lynReq);
        await lynRes.writeTo(httpReq.response);
      } on HttpException catch (e) {
        await LynResponse.json({'ok': false, 'error': e.message}, status: e.status).writeTo(httpReq.response);
      } catch (e, st) {
        await DevErrorPage.render(e, st, dev: cfg.dev).writeTo(httpReq.response);
      }
    }

    // Side by side: one that waits for something doesn't hold up the others
    await for (final httpReq in server) {
      unawaited(answer(httpReq).catchError((Object e) => err.writeln('Could not answer ${httpReq.uri.path}: $e')));
    }
    watcher?.cancel();
    project.dispose();
    split?.stop();
    return 0;
  }

  /// Starts the app, without serving it, and runs the command in it.
  static Future<int> _cmdAppTask(List<String> args, StringSink out, StringSink err) async {
    final project = LynProject(LynConfig.load(_opt(args, '--dir') ?? Directory.current.path, dev: false));
    final report = project.compileAll();
    if (!report.ok) {
      for (final d in report.diagnostics) {
        err.writeln('${d['file']}:${d['line']}:${d['column']}: ${d['message']}');
      }
      return 1;
    }
    try {
      return await project.runTask(args, out: out.writeln, err: err.writeln);
    } on DartErrors catch (e) {
      err.writeln(e);
      return 1;
    } finally {
      project.dispose();
    }
  }

  static int _cmdSplitPlan(List<String> args, StringSink out, StringSink err) {
    final dir = _appDir('split:plan', args, err);
    if (dir == null) return 1;
    final replicas = int.tryParse(_opt(args, '--replicas') ?? '1') ?? 1;
    final proj = LynProject(LynConfig.load(dir))..compileAll(writeToCache: false);
    final byService = <String, List<String>>{};
    for (final (_, fn) in proj.serverFunctions) {
      if (fn.service != null) {
        byService.putIfAbsent(fn.service!.name, () => []).add(fn.name);
      }
    }
    final plan = <String, dynamic>{};
    var port = 9001;
    byService.forEach((svc, fns) {
      final urls = [for (var i = 0; i < replicas; i++) 'http://127.0.0.1:${port++}'];
      plan[svc] = {'functions': fns, 'replicas': replicas, 'endpoints': urls};
    });
    out.writeln(const JsonEncoder.withIndent('  ').convert(plan));
    return 0;
  }

  /// Nothing of yours is replaced.
  static bool _exists(File f, StringSink err) {
    if (FileSystemEntity.typeSync(f.path, followLinks: false) == FileSystemEntityType.notFound) return false;
    err.writeln('${f.path} exists already. Delete it first, or choose another name.');
    return true;
  }

  static int _cmdMakeComponent(List<String> args, StringSink out, StringSink err) {
    if (args.isEmpty) {
      err.writeln('Usage: lynd make <ComponentName> [--dir DIR]');
      return 1;
    }
    final name = args.first;
    final dir = _opt(args, '--dir') ?? Directory.current.path;
    final compDir = Directory('$dir/ui/components')..createSync(recursive: true);
    final f = File('${compDir.path}/$name.lynd');
    if (_exists(f, err)) return 1;
    f.writeAsStringSync('''LynNode $name({String title = '$name'}) {
  return (
    <section class="card">
      <h2>{title}</h2>
    </section>
  );
}
''');
    out.writeln('Created component -> ${f.path}');
    return 0;
  }

  static int _cmdMakePage(List<String> args, StringSink out, StringSink err) {
    if (args.isEmpty) {
      err.writeln('Usage: lynd make:page <name> [--dir DIR]');
      return 1;
    }
    final raw = args.first;
    final pascal = '${raw[0].toUpperCase()}${raw.substring(1)}Page';
    final dir = _opt(args, '--dir') ?? Directory.current.path;
    final pagesDir = Directory('$dir/ui/pages')..createSync(recursive: true);
    final f = File('${pagesDir.path}/${raw.toLowerCase()}.lynd');
    if (_exists(f, err)) return 1;
    f.writeAsStringSync('''LynNode $pascal() {
  Page.title('$pascal');
  return (
    <main>
      <h1>$pascal</h1>
    </main>
  );
}
''');
    out.writeln('Created page -> ${f.path}');
    return 0;
  }

  static int _cmdMakeCrud(List<String> args, StringSink out, StringSink err) {
    final given = <String>[];
    for (var i = 0; i < args.length; i++) {
      if (args[i] == '--dir') {
        i++;
      } else if (!args[i].startsWith('--')) {
        given.add(args[i]);
      }
    }
    if (given.isEmpty) {
      err.writeln('Usage: lynd make:crud <Name> [title price:float note:text? done:bool ...] [--auth] [--force] [--dir DIR]');
      err.writeln('Types: ${Crud.types.join(', ')}. A ? at the end: the field may be empty.');
      return 1;
    }
    final crud = Crud(given.first, given.sublist(1), auth: args.contains('--auth'));
    for (final path in crud.write(LynConfig.load(_opt(args, '--dir') ?? Directory.current.path), overwrite: args.contains('--force'))) {
      out.writeln('Created $path');
    }
    out.writeln('Make the table with `lynd migrate`, then open /${crud.table}.');
    if (!args.contains('--auth')) {
      out.writeln('Everyone who can open the app can change these rows. With --auth only those who signed in can.');
    }
    return 0;
  }

  static int _cmdMakeModel(List<String> args, StringSink out, StringSink err) {
    if (args.isEmpty) {
      err.writeln('Usage: lynd make:model <ModelName> [--dir DIR]');
      return 1;
    }
    final name = args.first;
    final table = '${name.toLowerCase()}s';
    final dir = _opt(args, '--dir') ?? Directory.current.path;
    final modelsDir = Directory('$dir/lib/models')..createSync(recursive: true);
    final f = File('${modelsDir.path}/${name.toLowerCase()}.dart');
    if (_exists(f, err)) return 1;
    f.writeAsStringSync('''import 'package:lyn_dart/lyn_dart.dart';

/// A row of `$table`: `Model.create($name.new, {'name': 'A'})`, `Model.find($name.new, 1)`,
/// `Model.query($name.new).where('name', 'A').get()`.
class $name extends Model {
  @override
  String get table => '$table';

  /// Columns that `Model.create` and `fill` may set.
  @override
  List<String> get fillable => const ['name'];

  @override
  bool get timestamps => true;
}
''');
    out.writeln('Created model -> ${f.path}');
    return 0;
  }

  static int _cmdMakeMigration(List<String> args, StringSink out, StringSink err) {
    if (args.isEmpty) {
      err.writeln('Usage: lynd make:migration <name> [--dir DIR]');
      return 1;
    }
    final name = args.first;
    final dir = _opt(args, '--dir') ?? Directory.current.path;
    final ts = DateTime.now().toUtc().millisecondsSinceEpoch;
    final migDir = Directory('$dir/migrations')..createSync(recursive: true);
    final f = File('${migDir.path}/${ts}_$name.dart');
    f.writeAsStringSync('''import 'package:lyn_dart/lyn_dart.dart';

final migration = Migration(
  name: '${ts}_$name',
  up: () {
    Schema.create('$name', (t) {
      t.id();
      t.string('name');
      t.timestamps();
    });
  },
  down: () {
    Schema.dropIfExists('$name');
  },
);
''');
    out.writeln('Created migration -> ${f.path}');
    return 0;
  }

  /// Options that take the next argument as their value.
  static const _valueOptions = {'--dir', '--host', '--port', '--service', '--replicas', '--node', '--out', '--target-os', '--target-arch'};

  /// The first argument that is neither an option nor an option's value.
  static String? _positional(List<String> args) {
    for (var i = 0; i < args.length; i++) {
      if (_valueOptions.contains(args[i])) {
        i++;
      } else if (!args[i].startsWith('-')) {
        return args[i];
      }
    }
    return null;
  }

  /// The app's folder: `lynd serve my-app`, `--dir my-app`, or the current one. Null (and a message) when it isn't one.
  static String? _appDir(String command, List<String> args, StringSink err) {
    final given = _opt(args, '--dir') ?? _positional(args);
    final dir = given ?? Directory.current.path;
    if (!Directory(dir).existsSync()) {
      err.writeln('There is no folder "$dir".');
      return null;
    }
    if (!File('$dir${Platform.pathSeparator}lyn.json').existsSync()) {
      err.writeln('There is no lyn.json in ${Directory(dir).absolute.path}, so this is not the folder of a Lyn app.');
      err.writeln(given == null
          ? 'Go to the folder that has one, or name it: lynd $command <folder>'
          : 'Name the folder that has one (`lynd new <name>` makes a new app).');
      return null;
    }
    return dir;
  }

  static String? _opt(List<String> args, String flag) {
    for (var i = 0; i < args.length; i++) {
      if (args[i] == flag && i + 1 < args.length) return args[i + 1];
      if (args[i].startsWith('$flag=')) return args[i].substring(flag.length + 1);
    }
    return null;
  }

  static void _printHelp(StringSink out) {
    out.writeln('''
lyn-dart $version — Full-Stack Reactive Dart Framework (.lynd)

Usage: lynd <command> [options]

Commands:
  new <name> [--minimal|--api|--saas]  Scaffold a new Lyn Dart project
  serve [dir] [--port 8080]            Start dev server with Isolate HMR & Studio
                                       (--reuse: fine if this project's already runs there)
        [--host 127.0.0.1] [--admin] [--service NAME]
        [--split [--replicas N]]       The same, with each @Service in processes of its own
  check [dir]                          Compile & type-check all .lynd files
  build [dir] | compile <file|dir>     Compile .lynd files to Dart + JS bundles
  build [dir] --exe [--out dist]       Make a folder to run on a server: program, scripts, public files
        [--target-os linux --target-arch x64]
  list [dir]                           List discovered pages, endpoints, RPCs & RBAC
  make <Component>                     Generate a .lynd component
  make:page <name>                     Generate a .lynd page
  make:crud <Name> [field:type ...]    Generate a page that lists, adds, changes and deletes rows, and its table
        [--auth] [--force]
  make:model <Model>                   Generate an ActiveRecord Model
  make:migration <name>                Generate a database migration
  ui:list | ui:add | ui:crud           Manage pre-built zero-JS UI Kit components
  ui:export | ui:install               Export / install portable component JSON bundles
  migrate [:status | :rollback]        Apply the migrations of the app, list them, or undo the last batch
  queue:work [--watch] [--queue NAME]  Run the jobs that are due; with --watch, go on until stopped
  queue:status | failed | retry <id>   Look after background jobs
  schedule:list | schedule:run         List scheduled tasks, or run those that are due now
  schedule:work                        Run them at their minutes, until stopped
  split:plan [--replicas N]            Print microservice --split topology plan
  service:keygen [name]                Generate Ed25519 signing/public key pair
  lsp                                  Start built-in LSP 3.17 stdio language server
  version                              Show lyn-dart version
''');
  }
}
