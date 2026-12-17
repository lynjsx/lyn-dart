/// Full-featured `lynd` CLI matching phpeir's `lyn` CLI:
/// new, serve, check, build, compile, list, make, make:page, make:model, make:migration,
/// migrate, queue:*, schedule:*, ui:*, split:plan, service:keygen, lsp, version.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../../lyn_dart.dart';

class LynCli {
  static const String version = '0.8.1';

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
          return _cmdCompile(rest, stdoutSink, stderrSink);
        case 'list':
          return _cmdList(rest, stdoutSink, stderrSink);
        case 'serve':
          return await _cmdServe(rest, stdoutSink, stderrSink);
        case 'make':
          return _cmdMakeComponent(rest, stdoutSink, stderrSink);
        case 'make:page':
          return _cmdMakePage(rest, stdoutSink, stderrSink);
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
            stderrSink.writeln('Usage: lynd ui:crud <ResourceName> [field1,field2,...] [--dir DIR]');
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
        case 'queue:work':
          final processed = await LynQueue.work(queue: _opt(rest, '--queue'));
          stdoutSink.writeln('Processed $processed job(s).');
          return 0;
        case 'queue:status':
          stdoutSink.writeln(const JsonEncoder.withIndent('  ').convert(LynQueue.stats()));
          return 0;
        case 'queue:failed':
          stdoutSink.writeln(const JsonEncoder.withIndent('  ').convert(LynQueue.failed()));
          return 0;
        case 'queue:retry':
          if (rest.isEmpty) {
            stderrSink.writeln('Usage: lynd queue:retry <jobId>');
            return 1;
          }
          final ok = LynQueue.retry(rest.first);
          stdoutSink.writeln(ok ? 'Retried ${rest.first}.' : 'Failed job not found.');
          return ok ? 0 : 1;
        case 'schedule:list':
          for (final t in LynSchedule.list()) {
            stdoutSink.writeln('  ${t.cron.expression.padRight(16)} ${t.name}');
          }
          return 0;
        case 'schedule:run':
          final ran = await LynSchedule.runDue();
          stdoutSink.writeln('Ran ${ran.length} scheduled task(s): ${ran.join(', ')}');
          return 0;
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

    final displayDir = name.startsWith('/') || name.startsWith('.') ? name : './$name';
    out.writeln('Created Lyn Dart ($preset) app in $displayDir');
    out.writeln('  cd $name && lynd serve');
    return 0;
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

  static int _cmdCompile(List<String> args, StringSink out, StringSink err) {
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
    out.writeln('Built ${report.fileCount} .lynd file(s) -> ${proj.lastBundlePath ?? '.lyn-cache/gen'}');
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

    if (svc != null && svc.isNotEmpty) {
      Mesh.setSelfName(svc);
      if (ServiceAuth.hmacSecret() == null && ServiceAuth.configuredPublicKeys().isEmpty) {
        err.writeln('WARNING: --service $svc started without INTERNAL_SERVICE_KEY or LYN_SERVICE_PUBLIC_KEYS; all RPC calls will be refused (finding #10).');
      }
    }

    final cfg = LynConfig.load(dir, dev: !Env.isProduction(), admin: enableAdmin ? true : null, studio: !Env.isProduction());
    final project = LynProject(cfg);
    final report = project.compileAll(writeToCache: true);
    if (!report.ok) {
      for (final d in report.diagnostics) {
        err.writeln('${d['file']}:${d['line']}:${d['column']}: ${d['message']}');
      }
      return 1;
    }

    await project.startWorker();
    final server = await HttpServer.bind(host, port);
    out.writeln('Lyn Dart dev server running at http://$host:$port');
    if (cfg.studio && !Env.isProduction()) {
      out.writeln('  Lyn Studio:    http://$host:$port/_lyn/studio');
    }
    if (cfg.admin) {
      out.writeln('  Admin Console: http://$host:$port/_lyn/admin');
    }

    // Background HMR watcher
    Timer? watcher;
    if (cfg.dev) {
      watcher = Timer.periodic(const Duration(milliseconds: 500), (_) async {
        try {
          if (await project.reloadIfChanged()) {
            out.writeln('[HMR] Recompiled and hot-swapped worker isolate.');
          }
        } catch (e) {
          err.writeln('[HMR] Compile error: $e');
        }
      });
    }

    await for (final httpReq in server) {
      try {
        final lynReq = await LynRequest.fromHttpRequest(httpReq);
        final lynRes = await project.handleInWorker(lynReq);
        await lynRes.writeTo(httpReq.response);
      } catch (e, st) {
        await DevErrorPage.render(e, st, dev: cfg.dev).writeTo(httpReq.response);
      }
    }
    watcher?.cancel();
    project.dispose();
    return 0;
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

  static int _cmdMakeComponent(List<String> args, StringSink out, StringSink err) {
    if (args.isEmpty) {
      err.writeln('Usage: lynd make <ComponentName> [--dir DIR]');
      return 1;
    }
    final name = args.first;
    final dir = _opt(args, '--dir') ?? Directory.current.path;
    final compDir = Directory('$dir/ui/components')..createSync(recursive: true);
    final f = File('${compDir.path}/$name.lynd');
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
    f.writeAsStringSync('''import 'package:lyn_dart/lyn_dart.dart';

class $name extends Model {
  $name([super.attrs, super.exists]);

  static final ModelDescriptor<$name> meta = ModelDescriptor<$name>(
    table: '$table',
    fillable: const ['name'],
    hydrate: (attrs, {bool exists = false}) => $name(attrs, exists),
  );

  @override
  ModelDescriptor<$name> get descriptor => meta;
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
  static const _valueOptions = {'--dir', '--host', '--port', '--service', '--replicas'};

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
        [--host 127.0.0.1] [--admin] [--service NAME]
  check [dir]                          Compile & type-check all .lynd files
  build [dir] | compile <file|dir>     Compile .lynd files to Dart + JS bundles
  list [dir]                           List discovered pages, endpoints, RPCs & RBAC
  make <Component>                     Generate a .lynd component
  make:page <name>                     Generate a .lynd page
  make:model <Model>                   Generate an ActiveRecord Model
  make:migration <name>                Generate a database migration
  ui:list | ui:add | ui:crud           Manage pre-built zero-JS UI Kit components
  ui:export | ui:install               Export / install portable component JSON bundles
  queue:work|status|failed|retry       Manage durable background job queues
  schedule:list | schedule:run         List or run due scheduled cron tasks
  split:plan [--replicas N]            Print microservice --split topology plan
  service:keygen [name]                Generate Ed25519 signing/public key pair
  lsp                                  Start built-in LSP 3.17 stdio language server
  version                              Show lyn-dart version
''');
  }
}
