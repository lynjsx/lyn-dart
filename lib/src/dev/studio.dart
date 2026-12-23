/// Hardened Lyn Studio (`/_lyn/studio`) dev dashboard (H-01, H-02, findings #1, #2, #3):
/// - Refused in production (H-02)
/// - Loopback-only unless an explicit guard returns `true` (H-13)
/// - Host header DNS-rebinding check (`localhost`, `*.localhost`, IP, `LYN_STUDIO_HOSTS`, `allowedHosts`)
/// - `Sec-Fetch-Site: cross-site` & foreign `Origin` refused on ALL endpoints including GET reads & HMR (H-01)
/// - Mutations & remote UI calls require `X-Lyn-Studio: 1` + same-origin; remote demo iframe requires `Sec-Fetch-Site: same-origin` (#1)
library;

import 'dart:async';
import 'dart:io';
import '../auth/auth.dart';
import '../auth/permissions.dart';
import '../compiler/analyzer.dart';
import '../cli/crud.dart';
import '../config/env.dart';
import '../core/json_util.dart';
import '../core/resources.dart';
import '../db/db.dart';
import '../db/schema.dart';
import '../http/middleware.dart';
import '../http/request.dart';
import '../http/response.dart';
import '../http/router.dart';
import '../project.dart';
import '../queue/queue.dart';
import '../runtime/server_registry.dart';
import '../service/mesh.dart';
import '../ui/uikit.dart';
import '../version.dart';
import 'profiler.dart';

typedef StudioGuard = bool Function(LynRequest request);
typedef DiagnosticsProvider = List<Map<String, dynamic>> Function();

class LynStudio {
  static const String prefix = '/_lyn/studio';
  static const String headerName = 'X-Lyn-Studio';
  static const String hostsEnv = 'LYN_STUDIO_HOSTS';

  final LynConfig config;
  final LynRouter router;
  final ServerRegistry rpcRegistry;
  final Profiler profiler;
  final Migrator? migrator;
  final StudioGuard? guard;
  final List<String> allowedHosts;
  final List<String> Function()? globalMiddlewareNames;
  final DiagnosticsProvider? diagnosticsProvider;
  final List<Map<String, dynamic>> Function()? impersonationUsersProvider;

  /// How many components the app has, and how many of them are interactive.
  final (int, int) Function()? componentCounts;

  LynStudio({
    required this.config,
    required this.router,
    required this.rpcRegistry,
    required this.profiler,
    this.migrator,
    this.guard,
    this.allowedHosts = const [],
    this.globalMiddlewareNames,
    this.diagnosticsProvider,
    this.impersonationUsersProvider,
    this.componentCounts,
  }) {
    if (Env.isProduction()) {
      throw StateError('Lyn Studio cannot be enabled in production (H-02)');
    }
  }

  bool handles(String path) => path == prefix || path.startsWith('$prefix/');

  /// Shared request refusal check for BOTH Studio (GET + POST) and `/_lyn/hmr` (H-01 & finding #2).
  LynResponse? refuseRequest(LynRequest request) {
    final hErr = hostError(request);
    if (hErr != null) return hErr;
    if (guard == null && !request.isLocal(hosts: _allowedHostNames())) {
      return LynResponse.json(
        {'error': 'Lyn Studio is restricted to localhost unless an explicit guard is configured'},
        status: 403,
      );
    }

    final sfs = request.header('sec-fetch-site')?.trim().toLowerCase();
    if (sfs == 'cross-site') {
      return LynResponse.json(
        {'error': 'Lyn dev tools do not answer cross-site requests. Open the URL directly.'},
        status: 403,
      );
    }
    return crossOriginError(request);
  }

  LynResponse? hostError(LynRequest request) {
    final allowed = _allowedHostNames();
    if (guard != null && allowed.isEmpty) return null;

    final raw = request.header('host');
    if (raw == null || raw.trim().isEmpty) return null;

    final name = _hostName(raw);
    if (name != null && allowed.contains(name)) return null;
    if (name != null &&
        guard == null &&
        LynRequest.isLocalHostName(name)) {
      return null;
    }

    final shown = name ?? raw.trim();
    return LynResponse.json(
      {
        'error':
            "Lyn Studio doesn't answer to host '$shown' (DNS rebinding protection). Add $hostsEnv=$shown to .env to allow it.",
      },
      status: 403,
    );
  }

  static LynResponse? crossOriginError(LynRequest request) {
    final origin = request.header('origin')?.trim();
    if (origin == null || origin.isEmpty) return null;
    if (origin == 'null') {
      return LynResponse.json(
        {'error': 'Cross-origin requests (Origin: null) to Lyn Studio are forbidden'},
        status: 403,
      );
    }
    final parsed = Uri.tryParse(origin);
    final reqHost = request.header('host')?.trim().toLowerCase() ?? '';
    if (parsed == null || !parsed.hasAuthority || reqHost.isEmpty) {
      return LynResponse.json(
        {'error': 'Cross-origin requests to Lyn Studio are not allowed'},
        status: 403,
      );
    }
    final originHp = _normalizeHostPort(parsed.host, parsed.port, parsed.scheme);
    final reqHp = _normalizeRawHost(reqHost, parsed.scheme);
    if (originHp != reqHp) {
      return LynResponse.json(
        {'error': 'Cross-origin requests to Lyn Studio are not allowed'},
        status: 403,
      );
    }
    return null;
  }

  Future<LynResponse> handle(LynRequest request) async {
    final refused = refuseRequest(request);
    if (refused != null) return refused;

    if (guard != null && guard!(request) != true) {
      return LynResponse.json({'error': 'Forbidden'}, status: 403);
    }

    final sub = request.path.substring(prefix.length);
    if (sub.isEmpty || sub == '/') {
      return LynResponse.html(
        _loadStudioHtml(),
        headers: const {
          'Cache-Control': 'no-store',
          'X-Content-Type-Options': 'nosniff',
          'X-Frame-Options': 'DENY',
          'Referrer-Policy': 'no-referrer',
        },
      );
    }

    if (sub.startsWith('/api/')) {
      return _handleApi(sub.substring(5), request);
    }
    return LynResponse.text('Not Found', status: 404);
  }

  Future<LynResponse> _handleApi(String action, LynRequest request) async {
    try {
      switch (action) {
        case 'overview':
          return LynResponse.json(_overview());
        case 'routes':
          return LynResponse.json(_routes());
        case 'graph':
          // Components, props, what renders what, and the contexts each component reads or writes
          return LynResponse.json(LynProject(config).graph());
        case 'services':
          return LynResponse.json(_services());
        case 'middlewares':
          return LynResponse.json(_middlewares());
        case 'impersonation':
          return LynResponse.json(_impersonation());
        case 'impersonation/start':
          return await _requireMutation(request, () => _apiImpersonateStart(request));
        case 'impersonation/stop':
          return await _requireMutation(request, () {
            Auth.isImpersonating ? Auth.stopImpersonating() : Auth.logout();
            return LynResponse.json({'ok': true, 'user': Auth.user()});
          });
        case 'env/reveal':
          // A secret's full value: a POST from Studio's own page only, so no other site can read it
          return await _requireMutation(request, () => _apiEnvReveal(request));
        case 'db/tables':
          return LynResponse.json(_tables());
        case 'db/rows':
          return _apiDbRows(request);
        case 'db/query':
          return await _requireMutation(request, () => _apiDbQuery(request));
        case 'migrations':
          return LynResponse.json({
            'directory': config.migrationsDir,
            'migrations': [
              if (Db.hasConnection)
                for (final m in migrator?.status() ?? const <Map<String, dynamic>>[])
                  {
                    'migration': m['name'],
                    'status': m['applied'] == true ? 'ran' : 'pending',
                    'batch': m['batch'],
                    'ran_at': m['applied_at'],
                  },
            ],
          });
        case 'migrations/run':
          return await _requireMutation(request, () => LynResponse.json({'ok': true, 'ran': migrator?.run() ?? const []}));
        case 'migrations/rollback':
          return await _requireMutation(request, () => LynResponse.json({'ok': true, 'rolledBack': migrator?.rollback() ?? const []}));
        case 'queue':
          return LynResponse.json(_queue());
        case 'queue/work':
          return await _requireMutation(request, () async => LynResponse.json({'ok': true, 'processed': await LynQueue.work()}));
        case 'queue/retry':
          return await _requireMutation(request, () => LynResponse.json({'ok': true, 'retried': _eachJob(request, LynQueue.retry)}));
        case 'queue/forget':
          return await _requireMutation(request, () => LynResponse.json({'ok': true, 'removed': _eachJob(request, LynQueue.forget)}));
        case 'profiler':
          return LynResponse.json({'entries': profiler.entries()});
        case 'profiler/clear':
          return await _requireMutation(request, () {
            profiler.clear();
            return LynResponse.json({'ok': true});
          });
        case 'ui/catalog':
          return LynResponse.json(_uiCatalog());
        case 'ui/remote':
        case 'ui/remote/preview':
          return await _requireStudioCall(request, () {
            return LynResponse.json({
              'ok': true,
              'components': UiKit.catalog.map((c) => c.toMap()).toList(),
            });
          });
        case 'ui/remote/demo':
          return await _requireSameOriginFrame(request, () {
            return LynResponse.html('<!doctype html><html><body><p>Component preview ready.</p></body></html>');
          });
        case 'ui/add':
          return await _requireMutation(request, () {
            final body = request.jsonMap();
            final path = UiKit.addToProject('${body['name'] ?? ''}', config.root, overwrite: body['force'] == true);
            return LynResponse.json({'ok': true, 'path': _relative(path)});
          });
        case 'ui/crud':
          return await _requireMutation(request, () => LynResponse.json(_crud(request.jsonMap())));
        case 'ui/export':
          return await _requireMutation(request, () {
            final body = request.jsonMap();
            final file = '${body['file'] ?? ''}';
            if (!_components().contains(file)) throw ArgumentError('There is no component file "$file" in this app');
            return LynResponse.json({
              'ok': true,
              'bundle': {
                ...UiKit.exportBundle('${config.root}/$file'),
                for (final k in const ['version', 'author', 'description'])
                  if ('${body[k] ?? ''}'.trim().isNotEmpty) k: '${body[k]}'.trim(),
                if ('${body['name'] ?? ''}'.trim().isNotEmpty) 'name': '${body['name']}'.trim(),
              },
            });
          });
        case 'ui/install':
          return await _requireMutation(request, () {
            final body = request.jsonMap();
            final raw = body['bundle'] ?? body;
            final bundle = raw is String ? LynJson.decodeObject(raw) : Map<String, dynamic>.from(raw as Map);
            final name = '${bundle['name']}'.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
            if (body['force'] != true && File('${config.uiDir}/components/$name.lynd').existsSync()) {
              throw ArgumentError('ui/components/$name.lynd exists. Choose to overwrite it.');
            }
            return LynResponse.json({'ok': true, 'path': _relative(UiKit.installBundle(bundle, config.root))});
          });
        case 'diagnostics':
          final found = diagnosticsProvider?.call();
          if (found != null) return LynResponse.json({'ok': found.isEmpty, 'files': 0, 'problems': found});
          final report = LynProject(config).compileAll(writeToCache: false);
          return LynResponse.json({
            'ok': report.ok,
            'files': report.fileCount,
            'problems': [
              for (final d in report.diagnostics) {...d, 'file': _relative('${d['file']}')},
            ],
          });
        default:
          return LynResponse.json({'error': 'Unknown studio endpoint'}, status: 404);
      }
    } on ArgumentError catch (e) {
      return LynResponse.json({'ok': false, 'error': '${e.message}'}, status: 400);
    } catch (e) {
      return LynResponse.json({'ok': false, 'error': '$e'}, status: 500);
    }
  }

  Future<LynResponse> _requireMutation(
    LynRequest request,
    FutureOr<LynResponse> Function() fn,
  ) async {
    if (request.method != 'POST') {
      return LynResponse.json(
        {'error': 'Method Not Allowed'},
        status: 405,
        headers: {'Allow': 'POST'},
      );
    }
    return _requireStudioCall(request, fn);
  }

  Future<LynResponse> _requireStudioCall(
    LynRequest request,
    FutureOr<LynResponse> Function() fn,
  ) async {
    if (request.header(headerName) != '1') {
      return LynResponse.json({'error': 'Missing $headerName header'}, status: 403);
    }
    final site = request.header('sec-fetch-site')?.trim().toLowerCase();
    if (site != null && site.isNotEmpty && site != 'same-origin' && site != 'none') {
      return LynResponse.json(
        {'error': 'Cross-site requests to Lyn Studio are not allowed'},
        status: 403,
      );
    }
    final err = crossOriginError(request);
    if (err != null) return err;
    return await fn();
  }

  Future<LynResponse> _requireSameOriginFrame(
    LynRequest request,
    FutureOr<LynResponse> Function() fn,
  ) async {
    if (request.header('sec-fetch-site')?.trim().toLowerCase() != 'same-origin') {
      return LynResponse.text(
        'Lyn Studio only shows this page inside Studio itself (requires Sec-Fetch-Site: same-origin).',
        status: 403,
      );
    }
    final err = crossOriginError(request);
    if (err != null) return err;
    return await fn();
  }

  String _relative(String path) => path.startsWith('${config.root}/') ? path.substring(config.root.length + 1) : path;

  Map<String, dynamic> _overview() {
    final (components, interactive) = componentCounts?.call() ?? (0, 0);
    final entries = profiler.entries();
    return {
      'framework': 'lyn-dart',
      'version': lynVersion,
      'runtime': 'Dart ${Platform.version.split(' ').first}',
      'root': config.root,
      'navigation': config.navigation,
      'filesCount': _components(all: true).length,
      'componentsCount': components,
      'interactiveComponentsCount': interactive,
      'staticComponentsCount': components - interactive,
      'pagesCount': router.pages.length,
      'endpointsCount': router.endpoints.length,
      'serverFunctionsCount': rpcRegistry.all.length,
      'permissionsCount': Permissions.defined.length,
      'dbConnected': Db.hasConnection,
      'dbDriver': Db.hasConnection ? Db.connection().dialect : null,
      'tablesCount': Db.hasConnection ? Schema.tables().length : 0,
      'recentRequests': entries.length,
      'recentErrors': entries.where((e) => (e['status'] as int) >= 500 || e['error'] != null).length,
      'env': Env.partlyMasked(),
    };
  }

  static List<String> _guards({
    Iterable<AuthAnn> auth = const [],
    Iterable<PermissionAnn> permissions = const [],
    Iterable<RateLimitAnn> rateLimits = const [],
    Iterable<LynMiddleware> middlewares = const [],
    AdminAnn? admin,
    ServiceAnn? service,
  }) =>
      [
        for (final a in auth) a.ability == null ? '@Auth()' : "@Auth('${a.ability}')",
        for (final p in permissions) if (p.enforce) "@Permission('${p.key}')",
        for (final r in rateLimits) '@RateLimit(${r.max} in ${r.perSeconds}s${r.by == null ? '' : ", by ${r.by}"})',
        for (final m in middlewares) '@Middleware(${m.runtimeType})',
        if (admin != null) '@Admin',
        if (service != null) "@Service('${service.name}')",
      ];

  static List<String> _pageGuards(PageRoute p) => _guards(
      auth: [...p.layoutAuth, if (p.auth != null) p.auth!], permissions: p.permissions, rateLimits: p.rateLimits, middlewares: p.middlewares);
  static List<String> _endpointGuards(EndpointRoute e) => _guards(
      auth: [if (e.auth != null) e.auth!], permissions: e.permissions, rateLimits: e.rateLimits, middlewares: e.middlewares, admin: e.admin);
  static List<String> _functionGuards(ServerFunctionEntry f) => _guards(
      auth: [if (f.auth != null) f.auth!], permissions: f.permissions, rateLimits: f.rateLimits, middlewares: f.middlewares,
      admin: f.admin, service: f.service);

  Map<String, dynamic> _routes() => {
        'pages': [
          for (final p in router.pages) {'path': p.pattern, 'component': p.componentName, 'attributes': _pageGuards(p)},
        ],
        'endpoints': [
          for (final e in router.endpoints)
            {'method': e.methods.join(', '), 'path': e.pattern, 'function': e.name, 'attributes': _endpointGuards(e)},
        ],
        'serverFunctions': [
          for (final f in rpcRegistry.all.values)
            {
              'function': f.name,
              'params': [for (final p in f.params) {'name': p.name, 'type': p.type, 'default': p.defaultExpr}],
              'attributes': _functionGuards(f),
            },
        ],
      };

  Map<String, dynamic> _middlewares() {
    // What lets nobody in, or not everybody: a limit on how often isn't that
    bool closed(List<String> guards) => guards.any((g) => g.startsWith('@Auth') || g.startsWith('@Permission') || g == '@Admin');
    Map<String, dynamic> row(String kind, String method, String target, String symbol, List<String> guards) =>
        {'kind': kind, 'method': method, 'target': target, 'symbol': symbol, 'middlewares': guards, 'protected': closed(guards)};
    return {
      'global': globalMiddlewareNames?.call() ?? const ['SecurityHeaders'],
      'builtin': const [
        {'name': '@Auth', 'usage': "@Auth('orders.refund')", 'description': 'Someone must be signed in, and have the ability if one is named.'},
        {'name': '@Permission', 'usage': "@Permission('orders.view')", 'description': 'The user must have the permission.'},
        {'name': '@RateLimit', 'usage': '@RateLimit(max: 30, perSeconds: 60)', 'description': 'Counts calls for each visitor, or by an argument.'},
        {'name': '@Middleware', 'usage': '@Middleware(MyMiddleware)', 'description': 'Runs a class of yours around the request.'},
        {'name': 'SecurityHeaders', 'usage': 'app.use(const SecurityHeaders(overrides: {...}))', 'description': 'Response headers. On by default.'},
        {'name': 'Cors', 'usage': "app.use(const Cors(origins: ['https://app.example.com']))", 'description': 'Lets other sites call the app.'},
      ],
      'routes': [
        for (final p in router.pages) row('page', 'GET', p.pattern, p.componentName, _pageGuards(p)),
        for (final e in router.endpoints) row('endpoint', e.methods.join(', '), e.pattern, '${e.name}()', _endpointGuards(e)),
        for (final f in rpcRegistry.all.values) row('rpc', 'RPC', '${f.name}()', '/_lyn/rpc', _functionGuards(f)),
      ],
    };
  }

  Map<String, dynamic> _services() => {
        'self': Mesh.selfName(),
        'services': [
          for (final MapEntry(key: name, value: urls) in Mesh.services().entries)
            for (final url in urls)
              {
                'name': name,
                'url': url,
                'prefixes': [for (final f in rpcRegistry.all.values) if (f.service?.name == name) '${f.name}()'],
                'timeoutSeconds': 15,
                'retries': urls.length - 1,
                'signed': ServiceAuth.hmacSecret() != null || (Env.get('LYN_SERVICE_SIGNING_KEY') ?? '').isNotEmpty,
              },
        ],
      };

  static const _accountFields = ['id', 'name', 'email', 'role'];

  /// Who can be acted as: what the app offers, or the rows of a `users` table, without anything else that is in them.
  List<Map<String, dynamic>> _accounts() {
    final offered = impersonationUsersProvider?.call();
    if (offered != null) return offered;
    if (!Db.hasConnection || !Schema.hasTable('users')) return const [];
    final columns = Schema.columns('users').map((c) => '${c['name']}').toSet().intersection(_accountFields.toSet()).toList();
    return columns.contains('id') ? Db.table('users').select(columns).orderBy('id').limit(100).get() : const [];
  }

  Map<String, dynamic> _impersonation() {
    final user = Auth.user();
    return {
      'isImpersonating': Auth.isImpersonating,
      'currentUser': user is Map ? {for (final k in _accountFields) if (user[k] != null) k: user[k]} : null,
      'accounts': _accounts(),
    };
  }

  LynResponse _apiImpersonateStart(LynRequest request) {
    final body = request.jsonMap();
    Map<String, dynamic>? target;
    if (body['user'] is Map) {
      target = Map<String, dynamic>.from(body['user'] as Map);
    } else {
      final id = '${body['id'] ?? ''}'.trim();
      final email = '${body['email'] ?? ''}'.trim().toLowerCase();
      target = _accounts()
          .where((a) => (id.isNotEmpty && '${a['id']}' == id) || (email.isNotEmpty && '${a['email']}'.toLowerCase() == email))
          .firstOrNull;
      // (whole, as the app would have it after a sign-in, but for the password)
      if (target != null && impersonationUsersProvider == null) {
        target = Db.table('users').where('id', target['id']).first()?..remove('password')..remove('password_hash');
      }
    }
    if (target == null) throw ArgumentError('There is no such account');
    Auth.impersonate(target);
    return LynResponse.json({'ok': true, 'user': target});
  }

  Map<String, dynamic> _tables() {
    if (!Db.hasConnection) return const {'connected': false, 'tables': <Object>[]};
    return {
      'connected': true,
      'driver': Db.connection().dialect,
      'tables': [
        for (final t in Schema.tables())
          {
            'name': t,
            'rows': Db.table(t).count(),
            'columns': [for (final c in Schema.columns(t)) {'name': c['name'], 'type': c['type']}],
          },
      ],
    };
  }

  Map<String, dynamic> _queue() {
    final all = LynQueue.stats();
    final jobs = (all['jobs'] as List).cast<Map<String, dynamic>>();
    final now = DateTime.now().millisecondsSinceEpoch;
    final waiting = jobs.where((j) => j['status'] == 'pending').toList();
    final delayed = waiting.where((j) => (j['availableAt'] as int) > now).length;
    return {
      'stats': {
        'pending': (all['pending'] as int) - delayed,
        'delayed': delayed,
        'reserved': all['running'],
        'failed': all['failed'],
        'completed': all['completed'],
      },
      'jobs': [
        for (final j in jobs)
          if (j['status'] == 'pending' || j['status'] == 'running')
            {
              for (final k in const ['id', 'queue', 'name', 'priority', 'attempts', 'maxAttempts', 'payload']) k: j[k],
              'reservedAt': j['status'] == 'running' ? now ~/ 1000 : null,
              'availableAt': (j['availableAt'] as int) ~/ 1000,
              'lastError': j['error'],
            },
      ],
      'progress': [
        for (final j in jobs)
          {for (final k in const ['queue', 'name', 'status', 'progress', 'message', 'result']) k: j[k], 'jobId': j['id']},
      ],
      'failed': [
        for (final j in LynQueue.failed())
          {'id': j['id'], 'queue': j['queue'], 'name': j['name'], 'attempts': j['attempts'], 'error': j['error'], 'payload': j['payload']},
      ],
    };
  }

  /// Does [act] to the failed job that the request names, or to all of them, and gives how many there were.
  static int _eachJob(LynRequest request, bool Function(String id) act) {
    final body = request.bodyBytes.isEmpty ? const <String, dynamic>{} : request.jsonMap();
    final ids = body['all'] == true ? [for (final j in LynQueue.failed()) j['id'] as String] : ['${body['id'] ?? ''}'];
    return ids.where(act).length;
  }

  /// The app's .lynd files, as paths in its folder: those that could be shared, or [all].
  List<String> _components({bool all = false}) {
    final ui = Directory(config.uiDir);
    if (!ui.existsSync()) return const [];
    final pages = config.pagesDir;
    return [
      for (final f in ui.listSync(recursive: true, followLinks: false).whereType<File>())
        if (f.path.endsWith('.lynd') && (all || pages == null || !f.path.startsWith('$pages/'))) _relative(f.path),
    ]..sort();
  }

  Map<String, dynamic> _uiCatalog() => {
        'componentsDir': '${_relative(config.uiDir)}/components',
        'catalog': [
          for (final c in UiKit.catalog)
            {
              'name': c.name,
              'description': c.summary,
              'tags': [c.category.toLowerCase()],
              'installed': File('${config.uiDir}/components/${c.name}.lynd').existsSync(),
            },
        ],
        'files': _components(),
        'tables': Db.hasConnection ? Schema.tables().where((t) => !t.startsWith('_lyn_')).toList() : const <String>[],
      };

  Map<String, dynamic> _crud(Map<String, dynamic> body) {
    final name = '${body['model'] ?? body['resource'] ?? ''}'.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    if (name.isEmpty) throw ArgumentError('Name a model or a table');
    final given = body['fields'];
    var fields = [
      for (final f in given is List ? given : '${given ?? ''}'.split(RegExp('[, ]'))) '$f'.trim(),
    ].where((f) => f.isNotEmpty).toList();
    final exists = Db.hasConnection && Schema.hasTable(name);
    var needed = const <String>[];
    if (fields.isEmpty && exists) {
      const own = {'id', 'created_at', 'updated_at', 'deleted_at'};
      final columns = Schema.columns(name).where((c) => !own.contains(c['name'])).toList();
      final (leftOut, shown) = (columns.where((c) => Crud.isKeptOff('${c['name']}')), columns.where((c) => !Crud.isKeptOff('${c['name']}')));
      if (shown.isEmpty && leftOut.isNotEmpty) {
        throw ArgumentError('The columns of "$name" hold secrets or rights by their names (${leftOut.map((c) => c['name']).join(', ')}): name the ones that the page shows');
      }
      fields = [for (final c in shown) _crudField(c)];
      needed = [for (final c in leftOut) if (c['notnull'] == 1 && c['dflt_value'] == null) '${c['name']}'.replaceAll(RegExp(r'\W'), '_')];
    }
    final made = Crud(name, fields, auth: body['auth'] == true, table: exists ? name : null, needed: needed);
    final files = made.write(config, overwrite: body['force'] == true, migration: !exists);
    return {
      'ok': true,
      'path': _relative(files.first),
      'route': '/${made.table}',
      if (files.length > 1) 'migration': '${_relative(files[1])} (run lynd migrate)',
    };
  }

  /// A column of the database as `lynd make:crud` takes it.
  static String _crudField(Map<String, dynamic> column) {
    final type = '${column['type']}'.toUpperCase();
    final kind = type.contains('INT')
        ? 'int'
        : type.contains('REAL') || type.contains('FLOA') || type.contains('DOUB') || type.contains('NUMERIC')
            ? 'float'
            : type == 'TEXT'
                ? 'text'
                : 'string';
    return '${column['name']}:$kind${column['notnull'] == 0 ? '?' : ''}';
  }

  LynResponse _apiDbRows(LynRequest request) {
    if (!Db.hasConnection) return LynResponse.json({'error': 'No DB connected'}, status: 400);
    final table = request.query['table'] ?? '';
    final limit = (int.tryParse(request.query['limit'] ?? '50') ?? 50).clamp(1, 500);
    final offset = (int.tryParse(request.query['offset'] ?? '0') ?? 0).clamp(0, 1 << 31);
    if (!Schema.hasTable(table)) return LynResponse.json({'error': 'There is no table "$table"'}, status: 404);
    return LynResponse.json({
      'table': table,
      'columns': Schema.columns(table),
      'items': [
        // (bytes aren't JSON)
        for (final row in Db.table(table).limit(limit).offset(offset).get())
          {for (final e in row.entries) e.key: e.value is List ? '(${(e.value as List).length} bytes)' : e.value},
      ],
      'total': Db.table(table).count(),
    });
  }

  LynResponse _apiEnvReveal(LynRequest request) {
    final key = request.jsonMap()['key'];
    final value = key is String && key.isNotEmpty ? Env.loaded(key) : null;
    if (value == null) return LynResponse.json({'error': 'Unknown .env variable'}, status: 404);
    return LynResponse.json({'key': key, 'value': value});
  }

  LynResponse _apiDbQuery(LynRequest request) {
    if (!Db.hasConnection) return LynResponse.json({'error': 'No DB connected'}, status: 400);
    final body = request.jsonMap();
    final sql = (body['sql']?.toString() ?? '').trim();
    final allowWrite = body['allowWrite'] == true;
    if (sql.isEmpty) return LynResponse.json({'error': 'SQL is required'}, status: 400);
    final isRead = RegExp(r'^(SELECT|PRAGMA|EXPLAIN|WITH)\b', caseSensitive: false).hasMatch(sql);
    if (!isRead && !allowWrite) {
      return LynResponse.json(
        {'error': 'Write SQL requires allowWrite: true'},
        status: 403,
      );
    }
    if (isRead) {
      final rows = Db.select(sql);
      return LynResponse.json({'ok': true, 'rows': rows, 'count': rows.length});
    }
    final affected = Db.execute(sql);
    return LynResponse.json({'ok': true, 'affected': affected});
  }

  List<String> _allowedHostNames() {
    final out = <String>{...allowedHosts.map((h) => h.trim().toLowerCase())};
    final raw = Env.get(hostsEnv) ?? '';
    for (final h in raw.split(',')) {
      final clean = h.trim().toLowerCase();
      if (clean.isNotEmpty) out.add(clean);
    }
    return out.toList();
  }

  static String? _hostName(String raw) {
    final s = raw.trim().toLowerCase();
    if (s.isEmpty) return null;
    if (s.startsWith('[')) {
      final close = s.indexOf(']');
      return close > 1 ? s.substring(1, close) : null;
    }
    final colon = s.indexOf(':');
    return colon > 0 ? s.substring(0, colon) : s;
  }

  static String _normalizeHostPort(String host, int port, String scheme) {
    final h = host.toLowerCase();
    final isDef = (scheme == 'https' && port == 443) || (scheme == 'http' && port == 80) || port == 0;
    return isDef ? h : '$h:$port';
  }

  static String _normalizeRawHost(String rawHost, String scheme) {
    final lower = rawHost.toLowerCase();
    final colon = lower.lastIndexOf(':');
    if (colon > 0 && !lower.startsWith('[')) {
      final h = lower.substring(0, colon);
      final p = int.tryParse(lower.substring(colon + 1)) ?? 0;
      return _normalizeHostPort(h, p, scheme);
    }
    return lower;
  }

  static String _loadStudioHtml() {
    final page = Resources.page('dev/resources/studio.html', const {'__LYN_STUDIO__': prefix});
    // The component graph view is one file shared by every Lyn port
    final graph = Resources.read('dev/resources/studio-graph.js');
    if (graph == null) return page;
    final end = page.lastIndexOf('</body>');
    return end < 0 ? page : '${page.substring(0, end)}<script>\n$graph</script>\n${page.substring(end)}';
  }
}
