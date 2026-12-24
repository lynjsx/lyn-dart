/// Full-featured `lynd` CLI matching phpeir's `lyn` CLI:
/// new, serve, check, build, compile, list, make, make:page, make:model, make:migration,
/// migrate, queue:*, schedule:*, ui:*, split:plan, service:keygen, lsp, version.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' hide HttpException;
import '../../lyn_dart.dart';
import '../compiler/source_file.dart';
import '../db/migration_files.dart';
import '../dev/mask.dart';
import '../dev/task_runs.dart';
import '../lsp/host_check.dart';
import 'command_line.dart';
import 'crud.dart';
import 'program.dart';
import 'scaffold.dart';
import 'split.dart';

/// There is no app in a folder.
class _NoApp implements Exception {
  final String dir;
  const _NoApp(this.dir);
}

class LynCli {
  static const String version = lynVersion;

  static Future<int> run(List<String> args, {StringSink? out, StringSink? err}) async {
    final stdoutSink = out ?? stdout;
    final stderrSink = err ?? stderr;

    if (args.isEmpty || args.first == '-h' || args.first == 'help' || args.first != 'lsp' && args.contains('--help')) {
      _printHelp(stdoutSink);
      return 0;
    }

    final cmd = args.first;
    final rest = args.sublist(1);
    final wrong = CommandOptions.problem(cmd, rest);
    if (wrong != null) {
      stderrSink.writeln(wrong);
      return 1;
    }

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
          return await _cmdCheck(rest, stdoutSink, stderrSink);
        case 'compile':
        case 'build':
          return await _cmdCompile(rest, stdoutSink, stderrSink);
        case 'list':
          return _cmdList(rest, stdoutSink, stderrSink);
        case 'clear':
          return _cmdClear(rest, stdoutSink, stderrSink);
        case 'dev':
        case 'serve':
          return await _cmdServe(rest, stdoutSink, stderrSink);
        case 'make':
        case 'make:component':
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
        case 'ui:add' when rest.contains('--all'):
          final dir = _appDir(cmd, rest, stderrSink);
          if (dir == null) return 1;
          final config = _config(dir, stderrSink);
          for (final c in UiKit.catalog) {
            final path = SourceFile.target(config.componentsDir, c.name, config.extension);
            final isThere = File(path).existsSync() && !rest.contains('--force');
            if (!isThere) UiKit.add(c.name, config.componentsDir, overwrite: true, extension: config.extension);
            stdoutSink.writeln('${isThere ? 'Kept what is there' : 'Installed UI component'} -> $path');
          }
          return 0;
        case 'ui:add':
          final (names, config) = _namesAndApp(cmd, rest, stderrSink, '<ComponentName>|--all [folder] [--force]');
          final path = UiKit.add(names.first, config.componentsDir, overwrite: rest.contains('--force'), extension: config.extension);
          stdoutSink.writeln('Installed UI component -> $path');
          return 0;
        case 'ui:crud':
          final (names, config) = _namesAndApp(cmd, rest, stderrSink, '<ResourceName> [field1,field2,...] [folder] [--force]', most: 2);
          final fields = names.length > 1 ? names[1].split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList() : const ['name', 'status'];
          final src = UiKit.generateCrudPage(names.first, fields);
          final outFile = File(_pageFile(config, _name(names.first)));
          if (!rest.contains('--force') && _exists(outFile, stderrSink)) return 1;
          _write(outFile, src);
          stdoutSink.writeln('Generated CRUD page -> ${outFile.path}');
          return 0;
        case 'ui:export':
          if (rest.isEmpty) {
            stderrSink.writeln('Usage: lynd ui:export <path/to/Component.lynd>');
            return 1;
          }
          stdoutSink.writeln(const JsonEncoder.withIndent('  ').convert(UiKit.exportBundle(rest.first, project: _projectOf(rest.first))));
          return 0;
        case 'ui:install':
          final (names, config) = _namesAndApp(cmd, rest, stderrSink, '<bundle.json> [folder] [--force]');
          final installed = UiKit.install(File(names.first).readAsStringSync(), config.componentsDir,
              overwrite: rest.contains('--force'), project: LynProject(config));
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
          stderrSink.writeln(CommandOptions.unknown(cmd));
          return 1;
      }
    } on _NoApp catch (e) {
      stderrSink.writeln(AppFolder.missing(e.dir));
      return 1;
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
    final extension = _opt(args, '--ext');
    final words = _positionals(args);
    final folder = words.firstOrNull;
    final options = args.where((a) => a.startsWith('--') && !a.startsWith('--ext=') && a != '--ext').map((a) => a.substring(2)).toSet();
    if (folder == null || folder.trim().isEmpty || words.length > 1 || options.length > 1) {
      if (words.length > 1) err.writeln('"${words[1]}" is one word too many: write a name with spaces in quotes.');
      if (options.length > 1) err.writeln('Choose one of --${options.join(', --')}.');
      err.writeln('Usage: lynd new <folder> [--minimal|--api|--saas] [--ext=ldart]');
      return 1;
    }
    final preset = options.firstOrNull ?? 'default';
    final problem = NewApp.problem(folder);
    if (problem != null) {
      err.writeln('$problem Name another one.');
      return 1;
    }
    NewApp.write(folder, preset, extension: extension == null ? null : SourceFile.checked(extension));
    out.writeln('Created "${NewApp.titleOf(folder)}" ($preset) in $folder');
    out.writeln(NewApp.nextSteps(folder, preset));
    return 0;
  }

  /// The app's configuration. What is wrong in lyn.json, or has another name now, is said once.
  static LynConfig _config(String dir, StringSink err, {bool? dev, bool? admin, bool? studio}) {
    final config = LynConfig.load(dir, dev: dev, admin: admin, studio: studio);
    if (config.renamed.isNotEmpty) err.writeln('lyn.json: ${config.renamed.join(', ')}');
    for (final problem in config.problems) {
      err.writeln('lyn.json: $problem');
    }
    return config;
  }

  static Future<int> _cmdCheck(List<String> args, StringSink out, StringSink err) async {
    final dir = _appDir('check', args, err);
    if (dir == null) return 1;
    final proj = LynProject(_config(dir, err));
    var report = proj.compileAll(writeToCache: true);
    if (report.ok) report = CheckReport(report.fileCount, await _annotationErrors(proj, err));
    if (report.ok && proj.config.problems.isEmpty) {
      out.writeln('✓ Checked ${report.fileCount} .lynd file(s) — 0 errors.');
      return 0;
    }
    for (final d in report.diagnostics) {
      err.writeln('${d['file']}:${d['line']}:${d['column']}: ${d['message']}');
    }
    err.writeln('Found ${report.diagnostics.length + proj.config.problems.length} error(s).');
    return 1;
  }

  /// The annotations that a file may have from an import, and hasn't: a guard with a misspelled name guards nothing.
  static Future<List<Map<String, dynamic>>> _annotationErrors(LynProject project, StringSink err) async {
    final found = <Map<String, dynamic>>[];
    if (project.importedAnnotations.isEmpty) return found;
    final check = HostCheck(log: err.writeln);
    try {
      for (final path in {for (final (path, _) in project.importedAnnotations) path}) {
        final errors = await check.diagnostics(path, File(path).readAsStringSync());
        for (final (_, a) in project.importedAnnotations.where((e) => e.$1 == path)) {
          for (final e in errors.where((e) => e['severity'] == 1 && e['range']['start']['line'] == a.line - 1).take(1)) {
            found.add(CompileError('${a.text}: ${e['message']}', path, a.line, 1).toDiagnostic());
          }
        }
      }
    } finally {
      check.dispose();
    }
    return found;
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
    final proj = LynProject(_config(dir, err));
    final report = proj.compileAll(writeToCache: true);
    if (!report.ok || proj.config.problems.isNotEmpty) {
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
      err.writeln('There are no .lynd files in ${proj.config.sourceDirs.join(', ')}.');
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
    out.writeln('Copy its folder to the server. The program needs, as variables or in an .env file next to it:');
    out.writeln('  APP_KEY               a secret of your own, such as ${randomHex(32)}');
    if (proj.config.admin) out.writeln('  LYN_ADMIN_PASSWORD    for the admin console, unless your code says who may open it');
    out.writeln('  PORT                  ${proj.config.port} without it');
    final migrations = Directory(proj.config.migrationsDir);
    final hasMigrations = migrations.existsSync() && migrations.listSync().any((f) => f.path.endsWith('.dart'));
    out.writeln('Start it there${hasMigrations ? ', after the migrations' : ''}:');
    if (hasMigrations) out.writeln('  ./server migrate');
    out.writeln('  ./server');
    if (proj.pages.any((p) => p.pattern == '/register')) out.writeln('No account is made in advance: the first one signs up at /register.');
    return 0;
  }

  static int _cmdClear(List<String> args, StringSink out, StringSink err) {
    final dir = _appDir('clear', args, err, only: true);
    if (dir == null) return 1;
    final config = _config(dir, err);
    final n = LynProject.clearBuilds(config.cacheDir);
    out.writeln(n == 0 ? 'Nothing to clear in ${config.cacheDir}.' : 'Cleared $n build${n == 1 ? '' : 's'} from ${config.cacheDir}. Sessions, caches and mails stay.');
    return 0;
  }

  static int _cmdList(List<String> args, StringSink out, StringSink err) {
    final dir = _appDir('list', args, err);
    if (dir == null) return 1;
    final proj = LynProject(_config(dir, err))..compileAll(writeToCache: false);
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
    final asked = _opt(args, '--port');
    if (asked != null && !RegExp(r'^\d{1,5}$').hasMatch(asked) || (int.tryParse(asked ?? '') ?? 0) > 65535) {
      err.writeln('--port takes a number from 0 to 65535 (0: any free one).');
      return 1;
    }
    final enableAdmin = args.contains('--admin');
    final svc = _opt(args, '--service');
    final node = _opt(args, '--node'); // (a process that --split started)
    if (args.contains('--split') && svc != null) {
      err.writeln('--split starts the services and the web app. Leave --service out.');
      return 1;
    }

    Env.load(dir); // (APP_ENV and the services' keys may be in the app's .env)
    if (svc != null && svc.isNotEmpty) {
      if (ServiceAuth.hmacSecret() == null && ServiceAuth.configuredPublicKeys().isEmpty) {
        err.writeln('WARNING: --service $svc started without INTERNAL_SERVICE_KEY or LYN_SERVICE_PUBLIC_KEYS; all RPC calls will be refused (finding #10).');
      }
    }

    if (Env.isProduction() && node == null) Env.warnWithoutKey(err.writeln);
    if (Env.unknownStage != null && node == null) err.writeln('[lyn] ${Env.unknownStage}.');
    var cfg = _config(dir, node == null ? err : StringBuffer(), dev: !Env.isProduction(), admin: enableAdmin ? true : null, studio: !Env.isProduction());
    final port = asked == null ? cfg.port : int.parse(asked);
    final shared = cfg.cacheDir;
    if (node != null) {
      SplitServices.endWithParent();
      cfg = cfg.copyWith(cacheDir: '$shared/split/$node'); // each compiles on its own
    }
    final project = LynProject(cfg)..serviceName = svc != null && svc.isNotEmpty ? svc : null;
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

    project
      ..program = [...thisProgram, 'schedule:run', '--dir=${Directory(dir).absolute.path}']
      ..activityDir = shared;
    try {
      await project.startWorker();
    } on DartErrors catch (e) {
      err.writeln(e);
      err.writeln('Found ${e.errors.length} error(s).');
      split?.stop();
      return 1;
    } on WorkerStartException catch (e) {
      split?.stop();
      err.writeln(Mask.secrets('The app failed while starting: $e\n${e.stack}'));
      return 1;
    }
    final HttpServer server;
    try {
      server = await HttpServer.bind(host, port);
    } on SocketException catch (e) {
      err.writeln("Can't listen on $host:$port: ${e.osError?.message ?? e.message}. Choose another port with --port.");
      project.dispose(); // its worker would keep the command alive
      split?.stop();
      return 1;
    }
    out.writeln('Lyn Dart dev server running at http://$host:${server.port}');
    split?.addresses.forEach((name, urls) => out.writeln('  Service $name: ${urls.join(', ')}'));
    if (cfg.studio && node == null) {
      out.writeln('  Lyn Studio:    http://$host:${server.port}/_lyn/studio');
    }
    if ((cfg.admin || cfg.dev) && node == null) {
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
                : err.writeln('${Mask.secrets('${project.failure}')}\n[HMR] The change has an error. The app before it goes on.');
          }
        } catch (e) {
          err.writeln('[HMR] $e');
        } finally {
          reloading = false;
        }
      });
    }

    Future<void> answer(HttpRequest httpReq) async {
      LynRequest? lynReq;
      try {
        lynReq = await LynRequest.fromHttpRequest(httpReq);
        final lynRes = await project.handle(lynReq);
        await lynRes.writeTo(httpReq.response);
      } on HttpException catch (e) {
        await LynResponse.json({'ok': false, 'error': e.message}, status: e.status).writeTo(httpReq.response);
      } catch (e, st) {
        ErrorLog.report('${httpReq.method} ${ErrorLog.clean(httpReq.uri.path)}', e, st);
        await DevErrorPage.render(e, st, dev: cfg.dev, request: lynReq).writeTo(httpReq.response);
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
  static Future<int> _cmdAppTask(List<String> given, StringSink out, StringSink err) async {
    final command = given.first;
    // `lynd migrate my-app` works on that app, not on the one of the folder it was typed in
    final job = command == 'queue:retry' ? _positionals(given.sublist(1)).take(1).toList() : const <String>[];
    final rest = given.sublist(1)..removeWhere(job.contains);
    final dir = _appDir(command, rest, err, only: true);
    if (dir == null) return 1;
    final args = TaskRuns.withTask([command, ...job, ...rest]);
    final project = LynProject(_config(dir, err, dev: false))..ownBuild();
    final report = project.compileAll();
    if (!report.ok) {
      for (final d in report.diagnostics) {
        err.writeln('${d['file']}:${d['line']}:${d['column']}: ${d['message']}');
      }
      final first = report.diagnostics.first;
      TaskRuns.appFailed(args, '${first['file']}:${first['line']}: ${first['message']}');
      return 1;
    }
    try {
      return await project.runTask(args, out: out.writeln, err: err.writeln);
    } on DartErrors catch (e) {
      err.writeln(e);
      TaskRuns.appFailed(args, e);
      return 1;
    } on WorkerStartException catch (e) {
      err.writeln(Mask.secrets('The app failed while starting: $e\n${e.stack}'));
      TaskRuns.appFailed(args, e);
      return 1;
    } finally {
      project
        ..dispose()
        ..removeBuild();
    }
  }

  static int _cmdSplitPlan(List<String> args, StringSink out, StringSink err) {
    final dir = _appDir('split:plan', args, err);
    if (dir == null) return 1;
    final replicas = int.tryParse(_opt(args, '--replicas') ?? '1') ?? 1;
    final proj = LynProject(_config(dir, err))..compileAll(writeToCache: false);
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
    final (names, config) = _namesAndApp('make', args, err, '<ComponentName> [folder]');
    final name = _name(names.first);
    final f = File(SourceFile.target(config.componentsDir, name, config.extension));
    if (_exists(f, err)) return 1;
    _write(f, '''LynNode $name({String title = '$name'}) {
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
    final (names, config) = _namesAndApp('make:page', args, err, '<name> [folder]');
    final raw = _name(names.first);
    final pascal = '${raw[0].toUpperCase()}${raw.substring(1)}Page';
    final f = File(_pageFile(config, raw));
    if (_exists(f, err)) return 1;
    _write(f, '''LynNode $pascal() {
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
    final given = _positionals(args);
    // (a folder could also be the name of a field)
    if (given.length > 1 && File('${given.last}/lyn.json').existsSync()) throw ArgumentError('"${given.last}" is the folder of an app: write --dir ${given.last}');
    if (given.isEmpty) {
      err.writeln('Usage: lynd make:crud <Name> [title price:float note:text? done:bool ...] [--public] [--virtual] [--force] [--dir DIR]');
      err.writeln('The fields can also be written --fields=title,price:float');
      err.writeln('Types: ${Crud.types.join(', ')}. A ? at the end: the field may be empty.');
      return 1;
    }
    final auth = !args.contains('--public'), virtual = args.contains('--virtual');
    if (!auth && args.contains('--auth')) throw ArgumentError('Choose one: --auth (whoever is signed in, as without it) or --public (everyone)');
    final fields = [...given.sublist(1), ...?_opt(args, '--fields')?.split(',').map((f) => f.trim()).where((f) => f.isNotEmpty)];
    final config = _here(args, err);
    final crud = _forTable(config, given.first, fields, auth: auth, virtual: virtual) ??
        Crud(given.first, fields, auth: auth, virtual: virtual, table: Crud.tableFor(given.first, config.migrationsDir));
    final pageIsThere = File(SourceFile.target(config.pagesDir ?? '${config.uiDir}/pages', crud.table, config.extension)).existsSync();
    final own = fields.isEmpty && !crud.exists && !pageIsThere ? MigrationFiles.making(config.migrationsDir, crud.table) : null;
    if (own != null) {
      throw ArgumentError('$own makes the table "${crud.table}", which the database doesn\'t have yet: run `${Shell.lynd()} migrate` first and the page gets its columns, or name the fields');
    }
    final files = crud.write(config, overwrite: args.contains('--force'));
    for (final path in files) {
      out.writeln('Created $path');
    }
    out.writeln(crud.nextSteps(config, files));
    return 0;
  }

  /// Without fields, for a table that is in the app's SQLite file: the page of its columns.
  static Crud? _forTable(LynConfig config, String name, List<String> fields, {required bool auth, required bool virtual}) {
    final file = config.databaseFile;
    if (fields.isNotEmpty || Db.hasConnection || file == null || !File(file).existsSync()) return null;
    try {
      Db.connect('sqlite:$file');
      final crud = Crud.of(name, fields, auth: auth, virtual: virtual);
      return crud.exists ? crud : null;
    } on ArgumentError {
      rethrow;
    } catch (_) {
      return null; // (a file that can't be read: `lynd migrate` says why)
    } finally {
      Db.disconnectAll();
    }
  }

  static int _cmdMakeModel(List<String> args, StringSink out, StringSink err) {
    final (names, config) = _namesAndApp('make:model', args, err, '<ModelName> [folder]');
    final name = _name(names.first);
    final table = Crud.tableFor(name, config.migrationsDir);
    final f = File('${config.root}/app/models/${name.toLowerCase()}.dart');
    if (_exists(f, err)) return 1;
    _write(f, '''import 'package:lyn_dart/lyn_dart.dart';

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
    final (names, config) = _namesAndApp('make:migration', args, err, '<name> [folder]');
    final name = _name(names.first);
    final id = MigrationFiles.next(config.migrationsDir, name);
    final f = File('${config.migrationsDir}/$id.dart');
    // `create_teas` and `create_teas_table` make the table teas, a name of one word that table
    final table = RegExp(r'^create_(\w+?)(?:_table)?$').firstMatch(name)?[1] ?? (name.contains('_') ? null : name);
    _write(f, '''import 'package:lyn_dart/lyn_dart.dart';

final migration = Migration(
  name: '$id',
  up: () {
${table == null ? "    // Schema.table('teas', (t) => t.string('origin').nullable());" : """    Schema.create('$table', (t) {
      t.id();
      t.string('name');
      t.timestamps();
    });"""}
  },
  down: () {
${table == null ? '    // What undoes it' : "    Schema.dropIfExists('$table');"}
  },
);
''');
    out.writeln('Created migration -> ${f.path}');
    out.writeln('Run it with `${Shell.lynd()} migrate`.');
    return 0;
  }

  /// The project that a file is in: the nearest folder above it with a lyn.json.
  static LynProject? _projectOf(String file) {
    for (var dir = File(file).absolute.parent; dir.parent.path != dir.path; dir = dir.parent) {
      if (File('${dir.path}/lyn.json').existsSync()) return LynProject(LynConfig.load(dir.path));
    }
    return null;
  }

  static LynConfig _here(List<String> args, StringSink err) {
    final dir = _opt(args, '--dir') ?? Directory.current.path;
    if (!Directory(dir).existsSync()) throw ArgumentError('There is no folder "$dir"');
    return _config(AppFolder.find(dir) ?? (throw _NoApp(dir)), err);
  }

  /// A name that becomes one in Dart code, and a file's.
  static String _name(String text) => RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,99}$').hasMatch(text)
      ? text
      : throw ArgumentError('"$text" can\'t be the name: use letters, digits and _, and start with a letter');

  static void _write(File file, String text) => file
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  /// Options that take the next argument as their value.
  static const _valueOptions = {'--dir', '--host', '--port', '--service', '--replicas', '--node', '--out', '--target-os', '--target-arch', '--queue', '--ext', '--fields'};

  /// The arguments that are neither options nor an option's value.
  static List<String> _positionals(List<String> args) => [
        for (final (i, arg) in args.indexed)
          if (!arg.startsWith('-') && (i == 0 || !_valueOptions.contains(args[i - 1]))) arg,
      ];

  static String? _positional(List<String> args) => _positionals(args).firstOrNull;

  static String _pageFile(LynConfig config, String name) => SourceFile.target(config.pagesDir ?? '${config.uiDir}/pages', name.toLowerCase(), config.extension);

  /// What `lynd make Card my-app` is about: the names, at most [most], and the app: a folder after them, `--dir`, or the
  /// current one. Throws when there is no name, or a word that is neither.
  static (List<String>, LynConfig) _namesAndApp(String command, List<String> args, StringSink err, String usage, {int most = 1}) {
    final words = _positionals(args);
    if (words.isEmpty) throw ArgumentError('Usage: lynd $command $usage');
    final names = words.take(most).toList();
    var folder = words.skip(most).toList();
    // (with two names, the second may be left out)
    if (folder.isEmpty && names.length > 1 && File('${names.last}/lyn.json').existsSync()) folder = [names.removeLast()];
    if (folder.isEmpty) return (names, _here(args, err));
    if (folder.length > 1 || _opt(args, '--dir') != null) throw ArgumentError('"${folder.last}" is one word too many. Usage: lynd $command $usage');
    if (!File('${folder.first}/lyn.json').existsSync()) throw ArgumentError('"${folder.first}" is not the folder of a Lyn app: there is no lyn.json in it');
    return (names, _config(folder.first, err));
  }

  /// The app's folder: `lynd serve my-app`, `--dir my-app`, or the current one. Null (and a message) when it isn't one.
  static String? _appDir(String command, List<String> args, StringSink err, {bool only = false}) {
    final words = _positionals(args);
    if (only && words.length > (_opt(args, '--dir') == null ? 1 : 0)) {
      err.writeln('"${words.last}" is one word too many. Usage: lynd $command [folder]');
      return null;
    }
    final given = _opt(args, '--dir') ?? words.firstOrNull;
    final dir = given ?? Directory.current.path;
    if (!Directory(dir).existsSync()) {
      err.writeln('There is no folder "$dir".');
      return null;
    }
    final app = AppFolder.find(dir);
    if (app == null) err.writeln(AppFolder.missing(dir));
    return app;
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
  new <folder> [--minimal|--api|--saas]  Make a new app; with --ext=ldart its files end in .ldart
  serve [dir] [--port N] (or dev)      Start dev server with Isolate HMR & Studio
        [--host 127.0.0.1] [--admin] [--service NAME]
        [--split [--replicas N]]       The same, with each @Service in processes of its own
  check [dir]                          Compile & type-check all .lynd files
  build [dir] (or compile)             Compile .lynd files to Dart + JS bundles
  build [dir] --exe [--out dist]       Make a folder to run on a server: program, scripts, public files
        [--target-os linux --target-arch x64]
  list [dir]                           List discovered pages, endpoints, RPCs & RBAC
  clear [dir]                          Delete what builds wrote into the cache folder
  make:component <Component>           Generate a .lynd component
  make:page <name>                     Generate a .lynd page
  make:crud <Name> [field:type ...]    Generate a page that lists, adds, changes and deletes rows, and its table
        [--fields=name,price:float]    The fields, written in one option
        [--public]                     Open to everyone. Without it, to who is signed in; the accounts to admins
        [--virtual] [--force]
  make:model <Model>                   Generate a model in app/models/
  make:migration <name>                Generate a database migration
  ui:list | ui:add <Name>|--all | ui:crud  Manage pre-built zero-JS UI Kit components
  ui:export | ui:install               Export / install portable component JSON bundles
  migrate [:status | :rollback]        Apply the migrations of the app, list them, or undo the last batch
  queue:work [--watch] [--queue NAME]  Run the jobs that are due; with --watch, go on until stopped
  queue:status | failed | retry <id>   Look after background jobs
  schedule:list | schedule:run         List scheduled tasks, or run those that are due now
  schedule:work                        Run them at their minutes, until stopped
  split:plan [--replicas N]            Print microservice --split topology plan
  service:keygen [name]                Generate Ed25519 signing/public key pair
  lsp                                  Start built-in LSP 3.17 stdio language server
  version, help                        Show lyn-dart's version, or this

Commands work in the app of the current folder, or in the one that is named: lynd check my-app, or --dir my-app.
''');
  }
}
