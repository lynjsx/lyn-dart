/// Lyn Studio (`/_lyn/studio`), the page to look at and work on an app while it is developed.
///
/// The page is the same file in every Lyn port (`dev/ui/`); this answers its API, whose shapes and guards are those of
/// docs/studio-api.md in lyn-php. It is off in production, and without a guard only for whoever sits at this computer
/// ([LocalVisitor]). What changes something, and what fetches code, is only for calls of Studio's own page.
library;

import 'dart:async';
import 'dart:io' hide HttpException;
import '../auth/auth.dart';
import '../cache/cache.dart';
import '../cli/crud.dart';
import '../compiler/analyzer.dart';
import '../compiler/source_file.dart';
import '../config/env.dart';
import '../core/errors.dart';
import '../core/json_util.dart';
import '../core/resources.dart';
import '../db/db.dart';
import '../db/schema.dart';
import '../http/json_body.dart';
import '../http/local_visitor.dart';
import '../http/middleware.dart';
import '../http/request.dart';
import '../http/response.dart';
import '../http/router.dart';
import '../project.dart';
import '../queue/queue.dart';
import '../runtime/server_registry.dart';
import '../service/mesh.dart';
import '../ui/remote_registry.dart';
import '../ui/uikit.dart';
import 'activity_store.dart';
import 'mask.dart';
import 'port_info.dart';
import 'profiler.dart';
import 'remote_demo.dart';
import 'sql_guard.dart';
import 'studio_activity.dart';

typedef StudioGuard = bool Function(LynRequest request);
typedef DiagnosticsProvider = List<Map<String, dynamic>> Function();
typedef _Answer = FutureOr<Map<String, dynamic>> Function();

class LynStudio {
  static const String prefix = '/_lyn/studio';
  static const String headerName = 'X-Lyn-Studio';

  /// More host names that Studio answers to, with commas between them (in .env or the environment).
  static const String hostsEnv = 'LYN_STUDIO_HOSTS';

  static const Map<String, String> _noStore = {'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff'};

  final LynConfig config;
  final LynRouter router;
  final ServerRegistry rpcRegistry;
  final Profiler profiler;
  final Migrator? migrator;
  final StudioGuard? guard;

  /// Host names besides localhost, *.localhost and IP addresses. With a [guard]: the only ones, when there are any.
  final List<String> allowedHosts;
  final List<String> Function()? globalMiddlewareNames;
  final DiagnosticsProvider? diagnosticsProvider;
  final List<Map<String, dynamic>> Function()? impersonationUsersProvider;
  RemoteDemo remoteDemo;
  late final StudioActivity activity = StudioActivity(config.root, ActivityStore.chosen?.cacheDir ?? config.cacheDir);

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
    this.remoteDemo = const RemoteDemo(),
  }) {
    if (Env.isProduction()) {
      throw StateError('Lyn Studio cannot be enabled in production (H-02)');
    }
  }

  bool handles(String path) => path == prefix || path.startsWith('$prefix/');

  static LynResponse _refused(String error, [int status = 403, Map<String, String> headers = const {}]) =>
      LynResponse.json({'error': error}, status: status, headers: {..._noStore, ...headers});

  static LynResponse _json(Map<String, dynamic> data) => LynResponse.json(jsonSafe(data), headers: _noStore);

  // ---- Guards ----

  /// Why a request to Studio or hot reloading is refused, or null: first its Host, then what the browser says of the page
  /// that sent it, then who sent it.
  LynResponse? refuseRequest(LynRequest request) {
    final wrong = _hostError(request);
    if (wrong != null) return wrong;
    // (what a browser says about its own pages; "cross-site", or anything no browser sends, is refused)
    if (!const {'', 'same-origin', 'same-site', 'none'}.contains((request.header('sec-fetch-site') ?? '').trim().toLowerCase())) {
      return _refused('Lyn dev tools do not answer requests from other sites. Open the URL directly.');
    }
    final other = _crossOriginError(request);
    if (other != null) return other;
    if (guard != null) {
      // Only true lets a request in: a guard must not open Studio, which runs SQL, by returning whatever it found
      return guard!(request) == true ? null : _refused('Forbidden');
    }
    if (LocalVisitor.isLocal(request.remoteAddress, request.headers)) return null;
    return _refused('Lyn Studio is restricted to localhost unless an explicit guard is configured${LocalVisitor.reason(request.headers)}');
  }

  /// DNS rebinding: a page on attacker.example points its own name at 127.0.0.1, and its requests then come from this
  /// computer and are same-origin. Only the Host header gives it away, so Studio answers to names that can't be pointed
  /// elsewhere: localhost, *.localhost, IP addresses, and those the developer allowed.
  LynResponse? _hostError(LynRequest request) {
    final raw = request.header('host') ?? '';
    if (raw.trim().isEmpty) return null; // (every browser sends one)
    final name = LocalVisitor.hostName(raw);
    final allowed = {
      for (final h in [...allowedHosts, ...?Env.get(hostsEnv)?.split(','), ...?Platform.environment[hostsEnv]?.split(',')]) LocalVisitor.hostName(h),
    }..remove(null);
    if (name != null) {
      if (allowed.contains(name) || (guard != null && allowed.isEmpty)) return null;
      if (guard == null && (LocalVisitor.isLocalHost(raw) || InternetAddress.tryParse(name) != null)) return null;
    }
    final shown = name ?? raw.trim();
    return _refused("Lyn Studio doesn't answer to the host name '$shown': only to localhost, *.localhost, IP addresses and the names you allow, "
        "so that a page on another site can't reach it through DNS rebinding. To open Studio at this name, add $hostsEnv=$shown to .env "
        '(or pass allowedHosts to app.studio()).');
  }

  static LynResponse? _crossOriginError(LynRequest request) =>
      isOwnOrigin(request) ? null : _refused('Cross-origin requests to Lyn Studio are not allowed');

  /// Whether the page that sent this is of the host it asks, or nothing tells: no `Origin`, or `null`.
  static bool isOwnOrigin(LynRequest request) {
    final origin = (request.header('origin') ?? '').trim().toLowerCase();
    if (origin.isEmpty || origin == 'null') return true;
    final m = RegExp(r'^([a-z][a-z0-9+.-]*)://(\[[^\]]*\]|[^:/?#@\[\]]+)(?::(\d+))?$').firstMatch(origin);
    final port = m?[1] == 'https' ? '443' : '80';
    final host = (request.header('host') ?? '').trim().toLowerCase();
    return m != null && host.isNotEmpty && '${m[2]}:${m[3] ?? port}' == (RegExp(r':\d+$').hasMatch(host) ? host : '$host:$port');
  }

  Future<LynResponse> _requireMutation(LynRequest request, _Answer answer) async =>
      request.method == 'POST' ? _requireStudioCall(request, answer) : _refused('Method Not Allowed', 405, const {'Allow': 'POST'});

  /// A call of Studio's own page: with a header that another site can't add without asking first, which Studio never allows.
  Future<LynResponse> _requireStudioCall(LynRequest request, _Answer answer) async {
    if (request.header(headerName) != '1') return _refused('Missing $headerName header');
    final site = (request.header('sec-fetch-site') ?? '').trim().toLowerCase();
    if (!const {'', 'same-origin', 'none'}.contains(site)) return _refused('Cross-site requests to Lyn Studio are not allowed');
    return _json(await answer());
  }

  // ---- Answers ----

  Future<LynResponse> handle(LynRequest request) async {
    final refused = refuseRequest(request);
    if (refused != null) return refused;
    activity.store.renew(); // Studio is in use: mails and runs are kept for the next day
    final sub = request.path.substring(prefix.length);
    if (sub.isEmpty || sub == '/') {
      return LynResponse.html(pageHtml(), headers: const {..._noStore, 'X-Frame-Options': 'DENY', 'Referrer-Policy': 'no-referrer'});
    }
    if (!sub.startsWith('/api/')) return LynResponse.text('Not Found', status: 404);
    try {
      return await _api(sub.substring(5), request);
    } on RpcError catch (e) {
      return _refused(Mask.message(e.message), e.status); // what is wrong with the request
    } on HttpException catch (e) {
      return _refused(Mask.message(e.message), e.status, e.headers);
    } on ArgumentError catch (e) {
      return _refused(Mask.error(e), 400);
    } catch (e) {
      return _refused(Mask.error(e), 500);
    }
  }

  /// `dev/ui/studio.html`, with the graph's view in its one place.
  static String pageHtml() =>
      Resources.page('dev/ui/studio.html', {'__STUDIO_GRAPH_JS__': Resources.read('dev/ui/studio-graph.js') ?? ''});

  Future<LynResponse> _api(String action, LynRequest request) async {
    const json = _json;
    Future<LynResponse> mutation(Map<String, dynamic> Function(JsonBody body) act) => _requireMutation(request, () => act(JsonBody.of(request)));
    return switch (action) {
      'overview' => json(await _overview()),
      'routes' => json(_routes()),
      'graph' => json(LynProject(config).graph()),
      'services' => json(_services()),
      'middlewares' => json(_middlewares()),
      'impersonation' => json({..._signedIn(), 'accounts': _accounts()}),
      'impersonation/start' => mutation(_impersonate),
      'impersonation/stop' => mutation((_) {
          if (Auth.isImpersonating) Auth.stopImpersonating();
          return {'ok': true, ..._signedIn()};
        }),
      // A secret's full value: only for Studio's own page, so that no other site can read it
      'env/reveal' => mutation(_reveal),
      'db/connections' => json(_connections()),
      'db/tables' => json(_tables(_chosen(request.query['connection']))),
      'db/rows' => json(_rows(request.query, _chosen(request.query['connection']))),
      'db/query' => mutation((body) => _query(body, _chosen(body.text('connection')))),
      'migrations' => json(_migrationList(_chosen(request.query['connection']))),
      'migrations/run' => mutation((body) => _migrate(body, 'applied', (m) => m.run())),
      'migrations/rollback' => mutation((body) => _migrate(body, 'rolledBack', (m) => m.rollback())),
      'queue' => json(_queue()),
      'queue/work' => _requireMutation(request, () => _work(JsonBody.of(request))),
      'queue/retry' => mutation((body) => _failedJobs(body, 'retried', LynQueue.retry, withId: true)),
      'queue/forget' => mutation((body) => _failedJobs(body, 'removed', (id) => LynQueue.forget(id, failed: true))),
      // These answers hold what the app sent to people: only for Studio's own page
      'live' => _requireStudioCall(request, activity.live),
      'live/send' => _requireMutation(request, () => activity.send(JsonBody.of(request))),
      'schedules' => json(activity.schedules()),
      'schedules/run' => _requireMutation(request, () => activity.run(JsonBody.of(request))),
      'mail' when StudioActivity.keepsMail => _requireStudioCall(request, activity.mail),
      'mail/message' when StudioActivity.keepsMail => _requireStudioCall(request, () => activity.message(request.query['id'] ?? '')),
      'mail/clear' when StudioActivity.keepsMail => mutation((_) => activity.clearMail()),
      'cache' => json(await _cache()),
      'cache/forget' => _requireMutation(request, () async {
          final key = JsonBody.of(request).text('key');
          if (key.isEmpty) throw const RpcError('Missing key', 422);
          final had = await LynCache.has(key);
          await LynCache.forget(key);
          return {'ok': had};
        }),
      'cache/flush' => _requireMutation(request, () async {
          JsonBody.of(request);
          await LynCache.flush();
          return {'ok': true};
        }),
      'profiler' => json({'entries': profiler.entries()}),
      'profiler/clear' => mutation((_) {
          profiler.clear();
          return {'ok': true};
        }),
      'ui/catalog' => json(_catalog()),
      // These fetch code from GitHub, and the demo runs it: no <img> or <script> of another site may ask for them
      'ui/remote' => _requireStudioCall(request, () => _remote(request.query)),
      'ui/remote/preview' => _requireStudioCall(request, () => _preview(request.query)),
      'ui/remote/demo' => _demo(request),
      'ui/remote/install' => _requireMutation(request, () => _installRemote(JsonBody.of(request))),
      'ui/add' => mutation(_add),
      'ui/crud' => mutation(_crud),
      'ui/export' => mutation(_export),
      'ui/install' => mutation(_install),
      'diagnostics' => json(_diagnostics()),
      _ => _refused('Unknown studio endpoint', 404),
    };
  }

  static T _connected<T>(String? connection, T Function() act) =>
      connection != null || Db.hasConnection ? act() : throw const RpcError('Database is not connected', 400);

  String _relative(String path) => path.startsWith('${config.root}/') ? path.substring(config.root.length + 1) : path;

  // ---- Overview, routes ----

  LynProject? _project;
  String _stamp = '';
  Map<String, dynamic>? _lastCompile;

  /// The project as its files are now, compiled again (only to look at it) when one of them changed.
  LynProject _current() {
    final files = LynProject(config).discoverLyndFiles();
    final stamp = files.map((f) => '$f ${FileStat.statSync(f).modified.microsecondsSinceEpoch}').join('\n');
    final known = _project;
    if (known != null && stamp == _stamp) return known;
    final watch = Stopwatch()..start();
    final project = LynProject(config)..compileAll(writeToCache: false);
    final now = DateTime.now();
    _lastCompile = {
      'durationMs': _ms(watch),
      'compiledFiles': project.compiledFiles.length,
      'totalFiles': files.length,
      'time': now.toIso8601String().substring(11, 19),
      'timestamp': now.millisecondsSinceEpoch / 1000,
    };
    _stamp = stamp;
    return _project = project;
  }

  static double _ms(Stopwatch watch) => double.parse((watch.elapsedMicroseconds / 1000).toStringAsFixed(2));

  Future<Map<String, dynamic>> _overview() async {
    final watch = Stopwatch()..start();
    final project = _current();
    final refreshMs = _ms(watch);
    final compiled = project.compiledFiles.values;
    final components = compiled.fold(0, (n, f) => n + f.analysis.components.length);
    final interactive = compiled.fold(0, (n, f) => n + f.jsComponents.values.where((js) => js.isNotEmpty).length);
    final entries = profiler.entries();
    int? tables;
    try {
      tables = Db.hasConnection ? Schema.tables().length : null;
    } catch (_) {
      // a database that can't be reached: the rest is still worth showing, and its own pages say what is wrong with it
    }
    return {
      'root': config.root,
      'navigation': config.navigation,
      'filesCount': project.discoverLyndFiles().length,
      'componentsCount': components,
      'interactiveComponentsCount': interactive,
      'staticComponentsCount': components - interactive,
      'pagesCount': router.pages.length,
      'endpointsCount': router.endpoints.length,
      'serverFunctionsCount': rpcRegistry.all.length,
      'dbConnected': tables != null,
      'dbDriver': Db.hasConnection ? Db.connections[Db.defaultName] : null,
      'tablesCount': tables ?? 0,
      'recentRequests': entries.length,
      'recentErrors': entries.where((e) => (e['status'] as int) >= 500 || e['error'] != null).length,
      'lastCompile': _lastCompile,
      'refreshMs': refreshMs,
      'env': Env.partlyMasked(),
      'framework': PortInfo.framework(config),
      'features': [for (final f in PortInfo.studioFeatures) if (f != 'activity.mail' || StudioActivity.keepsMail) f],
      'text': PortInfo.studioText,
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
        for (final r in rateLimits) "@RateLimit(max: ${r.max}, perSeconds: ${r.perSeconds}${r.by == null ? '' : ", by: '${r.by}'"})",
        for (final m in middlewares) '@Middleware(${m.runtimeType})',
        if (admin != null) '@Admin()',
        if (service != null) "@Service('${service.name}')",
      ];

  static List<String> _pageGuards(PageRoute p) => _guards(
      auth: [...p.layoutAuth, if (p.auth != null) p.auth!], permissions: p.permissions, rateLimits: p.rateLimits, middlewares: p.middlewares);
  static List<String> endpointGuards(EndpointRoute e) => _guards(
      auth: [if (e.auth != null) e.auth!], permissions: e.permissions, rateLimits: e.rateLimits, middlewares: e.middlewares, admin: e.admin);
  static List<String> functionGuards(ServerFunctionEntry f) => _guards(
      auth: [if (f.auth != null) f.auth!], permissions: f.permissions, rateLimits: f.rateLimits, middlewares: f.middlewares, //
      admin: f.admin, service: f.service);

  static bool _isOptional(ParamDef p) => p.isNamed ? !p.isRequired : p.isOptionalPositional || p.defaultExpr != null || p.type.endsWith('?');

  static String _signature(ServerFunctionEntry f) {
    String one(ParamDef p) => '${p.isNamed && p.isRequired ? 'required ' : ''}${p.type} ${p.name}${p.defaultExpr == null ? '' : ' = ${p.defaultExpr}'}';
    String some(bool Function(ParamDef) which, String open, String close) {
      final found = f.params.where(which).map(one).join(', ');
      return found.isEmpty ? '' : '$open$found$close';
    }

    final groups = [
      some((p) => !p.isNamed && !p.isOptionalPositional, '', ''), some((p) => p.isOptionalPositional, '[', ']'), some((p) => p.isNamed, '{', '}'), //
    ];
    return '${f.name}(${groups.where((g) => g.isNotEmpty).join(', ')})';
  }

  Map<String, dynamic> _routes() {
    final layouts = {for (final p in _current().pages) p.pattern: [for (final (_, l) in p.layoutComps) l.name]};
    return {
      'pages': [
        for (final p in router.pages)
          {'method': 'GET', 'path': p.pattern, 'component': p.componentName, 'layouts': layouts[p.pattern] ?? p.layouts, 'attributes': _pageGuards(p)},
      ],
      'endpoints': [
        for (final e in router.endpoints)
          for (final method in e.methods)
            {
              'method': method,
              'path': e.pattern,
              'function': e.name,
              'attributes': endpointGuards(e),
              'params': [
                for (final p in e.params) {'name': p.name, 'type': p.type, 'optional': _isOptional(p), 'nullable': p.type.endsWith('?')},
              ],
            },
      ],
      'serverFunctions': [
        for (final f in rpcRegistry.all.values)
          {
            'function': f.name,
            'path': f.file,
            'line': f.line,
            'callers': f.callers,
            'signature': _signature(f),
            'attributes': functionGuards(f),
            'params': [for (final p in f.params) {'name': p.name, 'type': p.type, 'optional': _isOptional(p)}],
          },
      ],
    };
  }

  Map<String, dynamic> _middlewares() {
    // What lets nobody in, or not everybody: a limit on how often isn't that
    bool closed(List<String> guards) => guards.any((g) => g.startsWith('@Auth') || g.startsWith('@Permission') || g.startsWith('@Admin'));
    Map<String, dynamic> row(String kind, String method, String target, String symbol, List<String> guards) =>
        {'kind': kind, 'method': method, 'target': target, 'symbol': symbol, 'middlewares': guards, 'protected': closed(guards)};
    return {
      'global': globalMiddlewareNames?.call() ?? const <String>[],
      'builtin': const [
        {'name': 'SecurityHeaders', 'usage': "app.use(const SecurityHeaders(overrides: {'X-Frame-Options': 'DENY'}))", 'description': 'Response headers and a baseline CSP, with HSTS over HTTPS. On by default'},
        {'name': 'Cors', 'usage': "app.use(const Cors(origins: ['https://app.example.com']))", 'description': 'Lets the pages of other sites call the app, and answers their OPTIONS requests'},
        {'name': '@Auth', 'usage': "@Auth() or @Auth('orders.refund')", 'description': 'Someone must be signed in, and have the ability if one is named (401 or 403 otherwise)'},
        {'name': '@Permission', 'usage': "@Permission('orders.view')", 'description': 'The roles of the user must have the permission (403 otherwise)'},
        {'name': '@RateLimit', 'usage': '@RateLimit(max: 30, perSeconds: 60)', 'description': 'Counts the calls of each visitor: HTTP 429 with Retry-After above the limit'},
        {'name': '@Middleware', 'usage': '@Middleware(MyMiddleware)', 'description': 'Runs a class of yours around a page, an endpoint or a server function'},
      ],
      'routes': [
        for (final p in router.pages) row('page', 'GET', p.pattern, p.componentName, _pageGuards(p)),
        for (final e in router.endpoints)
          for (final method in e.methods) row('endpoint', method, e.pattern, e.name, endpointGuards(e)),
        for (final f in rpcRegistry.all.values) row('rpc', 'RPC', '${f.name}()', f.name, functionGuards(f)),
      ],
    };
  }

  Map<String, dynamic> _services() => {
        'self': Mesh.selfName() ?? 'gateway',
        'services': [
          for (final MapEntry(key: name, value: urls) in Mesh.services().entries)
            if (urls.isNotEmpty)
              {
                'name': name,
                'url': urls.first,
                'urls': urls,
                'replicas': urls.length,
                'prefixes': [for (final f in rpcRegistry.all.values) if (f.service?.name == name) '${f.name}()'],
                'timeoutSeconds': 15,
                'retries': urls.length - 1,
                'signed': ServiceAuth.hmacSecret() != null || (Env.get('LYN_SERVICE_SIGNING_KEY') ?? '').isNotEmpty,
              },
        ],
      };

  // ---- Accounts ----

  static const _accountFields = ['id', 'name', 'email', 'role'];

  static Map<String, dynamic>? _account(Object? user) => user is Map ? {for (final k in _accountFields) if (user[k] != null) k: jsonCell(user[k])} : null;

  Map<String, dynamic> _signedIn() => {
        'currentUser': _account(Auth.user()),
        'isImpersonating': Auth.isImpersonating,
        'impersonatorId': Auth.impersonatorId,
      };

  static bool get _hasUsers => Db.hasConnection && Schema.hasTable('users') && Schema.describe('users').any((c) => c.name == 'id');

  /// Who can be acted as: what the app offers, or the rows of a `users` table, without anything else that is in them.
  List<Map<String, dynamic>> _accounts() {
    final offered = impersonationUsersProvider?.call();
    if (offered != null) return [for (final a in offered.take(50)) if (a['id'] != null) _account(a)!];
    if (!_hasUsers) return const [];
    final columns = [for (final c in Schema.describe('users')) if (_accountFields.contains(c.name)) c.name];
    return Db.table('users').select(columns).orderBy('id').limit(50).get().map((a) => _account(a)!).toList();
  }

  Map<String, dynamic>? _find(Object? id, String email) {
    // (databases read 'abc' as 0 where ids are numbers: what they found must be it)
    bool same(Map<String, dynamic> a) => id != null ? '${a['id']}' == '$id' : '${a['email']}'.toLowerCase() == email.toLowerCase();
    final offered = impersonationUsersProvider?.call();
    if (offered != null) return offered.where(same).firstOrNull;
    if (!_hasUsers || (id == null && !Schema.describe('users').any((c) => c.name == 'email'))) return null;
    final found = id != null ? Db.table('users').where('id', id).get() : Db.table('users').where('email', email).get();
    // Whole, as the app would have it after a sign-in, but for the password
    return found.where(same).firstOrNull
      ?..remove('password')
      ..remove('password_hash');
  }

  Map<String, dynamic> _impersonate(JsonBody body) {
    final id = body.id();
    final email = body.text('email').trim();
    if (id == null && email.isEmpty) throw const RpcError('Specify an account id or email to impersonate', 400);
    // Nothing about the session changes before there is an account to change to
    final target = _find(id, email);
    if (target == null) throw RpcError("No account with the ${id != null ? "id '$id'" : "email '$email'"}", 404);
    Auth.impersonate(target);
    return {'ok': true, ..._signedIn()};
  }

  Map<String, dynamic> _reveal(JsonBody body) {
    final key = body.text('key');
    final value = key.isEmpty ? null : Env.loaded(key);
    if (value == null) throw const RpcError('Unknown .env variable', 404);
    return {'key': key, 'value': value};
  }

  // ---- Database ----

  /// The connection that a request chose, null for the app's default. Another one never stands in for one that isn't there.
  static String? _chosen(String? name) {
    if (name == null || name.isEmpty || (Db.hasConnection && name == Db.defaultName)) return null;
    return Db.connections.containsKey(name) ? name : throw RpcError('No connection is called "${Mask.cut(name, 100)}"', 404);
  }

  static Map<String, dynamic> _connections() => {
        'default': Db.hasConnection ? Db.defaultName : null,
        'connections': [for (final c in Db.connections.entries) {'name': c.key, 'driver': c.value}],
      };

  /// Any name a table can have, `order-items` or one with a quote in it: unlike the app's own, it comes from the database.
  static String _quoted(String name, String dialect) => switch (dialect) {
        'mysql' => '`${name.replaceAll('`', '``')}`',
        'sqlsrv' => '[${name.replaceAll(']', ']]')}]',
        _ => '"${name.replaceAll('"', '""')}"',
      };

  static int _count(DbConnection db, String table) =>
      (db.select('SELECT COUNT(*) AS n FROM ${_quoted(table, db.dialect)}').first['n'] as num).toInt();

  static Map<String, dynamic> _tables(String? connection) {
    if (connection == null && !Db.hasConnection) return const {'connected': false, 'tables': <Object>[]};
    final db = Db.connection(connection);
    return {
      'connected': true,
      'driver': db.dialect,
      'tables': [
        for (final t in Schema.tables(connName: connection))
          () {
            try {
              final columns = [for (final c in Schema.describe(t, connName: connection)) c.toMap()];
              // (another database than the app's own can have tables of billions: nothing is counted there)
              return {'name': t, 'rows': connection == null ? _count(db, t) : null, 'columns': columns};
            } catch (e) {
              // One that can't be read doesn't hide the others
              return {'name': t, 'rows': null, 'columns': const <Object>[], 'error': Mask.error(e)};
            }
          }(),
      ],
    };
  }

  static Map<String, dynamic> _rows(Map<String, String> query, String? connection) => _connected(connection, () {
        final db = Db.connection(connection);
        final table = query['table'] ?? '';
        if (table.isEmpty || !Schema.tables(connName: connection).contains(table)) throw const RpcError('Unknown table', 404);
        int number(String key, int fallback, int max) => (int.tryParse(query[key] ?? '') ?? fallback).clamp(1, max);
        final page = number('page', 1, 1 << 31);
        final perPage = number('perPage', 25, 100);
        final columns = Schema.describe(table, connName: connection);
        final name = _quoted(table, db.dialect);
        final keys = [for (final c in columns) if (c.primaryKey) _quoted(c.name, db.dialect)].join(', ');
        final from = (page - 1) * perPage;
        final rows = db.select(db.dialect == 'sqlsrv'
            ? 'SELECT * FROM $name ORDER BY ${keys.isEmpty ? '(SELECT NULL)' : keys} OFFSET $from ROWS FETCH NEXT $perPage ROWS ONLY'
            : 'SELECT * FROM $name${keys.isEmpty ? '' : ' ORDER BY $keys'} LIMIT $perPage OFFSET $from');
        final total = _count(db, table);
        final last = total == 0 ? 1 : (total / perPage).ceil();
        return {
          'items': rows.map(jsonRow).toList(),
          'total': total,
          'page': page,
          'perPage': perPage,
          'lastPage': last,
          'hasMore': page < last,
          'columns': [for (final c in columns) c.toMap()],
        };
      });

  static Map<String, dynamic> _query(JsonBody body, String? connection) => _connected(connection, () {
        final sql = body.text('sql').trim();
        final allowWrite = body.flag('allowWrite');
        if (sql.isEmpty) throw const RpcError('SQL query is required', 400);
        final db = Db.connection(connection);
        final problem = const {'sqlite', 'mysql', 'pgsql', 'sqlsrv'}.contains(db.dialect)
            ? SqlGuard.problem(sql, db.dialect)
            : 'this database has no read-only mode';
        if (problem != null && !allowWrite) {
          throw RpcError('Not run, because $problem. To run it anyway, enable "Allow write queries"', 403);
        }
        final watch = Stopwatch()..start();
        if (problem == null) {
          final (:rows, :count) = SqlGuard.read(sql, 200, connection);
          return {'type': 'select', 'rows': rows.map(jsonRow).toList(), 'count': count, 'durationMs': _ms(watch)};
        }
        final (affected, leftOpen) = db.executeTyped(sql, limit: SqlGuard.writeLimit);
        if (leftOpen) throw const RpcError("This began a transaction and didn't end it, so what it did since then was rolled back", 422);
        return {'type': 'statement', 'affected': affected, 'durationMs': _ms(watch)};
      });

  List<Map<String, dynamic>> _migrations([String? connection]) => [
        for (final m in Migrator(migrator?.migrations ?? const [], connName: connection).status())
          {
            'migration': m['name'],
            'status': m['applied'] == true ? 'ran' : 'pending',
            'batch': m['batch'],
            'ran_at': m['applied_at'] == null ? null : '${m['applied_at']}',
          },
      ];

  Map<String, dynamic> _migrationList(String? connection) {
    if (connection == null && !Db.hasConnection) return const {'connected': false, 'migrations': <Object>[]};
    return {
      'connected': true,
      'directory': config.migrationsDir,
      'runnable': connection == null,
      'migrations': _migrations(connection),
    };
  }

  /// A migration is code of the app, whose statements go to the default connection: on another one they would change that.
  Map<String, dynamic> _migrate(JsonBody body, String done, List<String> Function(Migrator migrator) act) {
    final connection = _chosen(body.text('connection'));
    if (connection != null) throw const RpcError("This app's migrations run on the default connection only", 422);
    return _connected(null, () => {'ok': true, done: act(migrator ?? Migrator(const [])), 'migrations': _migrations()});
  }

  // ---- Queue, cache ----

  Map<String, dynamic> _queue() {
    final ready = Db.hasConnection && Schema.hasTable(LynQueue.jobsTable);
    if (!ready) {
      return {
        'connected': Db.hasConnection,
        'initialized': false,
        'stats': Db.hasConnection ? const {'pending': 0, 'delayed': 0, 'reserved': 0, 'failed': 0, 'queues': <String, int>{}} : null,
        'jobs': const <Object>[],
        'failed': const <Object>[],
        'progress': const <Object>[],
      };
    }
    int seconds(Object? ms) => (ms as int) ~/ 1000;
    // (whole, unlike other messages; a job's error may repeat the address of what it couldn't reach)
    String? masked(Object? text) => text == null ? null : Mask.secrets('$text');
    return LynQueue.looking(() => {
          'connected': true,
          'initialized': true,
          'stats': LynQueue.totals(),
          'jobs': [
            for (final j in LynQueue.jobs(const ['running', 'pending'], 50))
              {
                for (final k in const ['id', 'queue', 'name', 'payload', 'attempts', 'maxAttempts', 'priority', 'uniqueKey']) k: j[k],
                'availableAt': seconds(j['availableAt']),
                'reservedAt': j['claimedAt'] == null ? null : seconds(j['claimedAt']),
                'reservedBy': null,
                'lastError': masked(j['error']),
                'createdAt': seconds(j['createdAt']),
              },
          ],
          'failed': [
            for (final j in LynQueue.failures(50))
              {
                for (final k in const ['id', 'queue', 'name', 'attempts']) k: j[k],
                'payload': LynJson.encode(j['payload']),
                'exception_class': j['exception'],
                'error_message': masked(j['error']) ?? '',
                'trace': masked(j['trace']),
                'failed_at': seconds(j['failedAt']),
              },
          ],
          'progress': [
            for (final j in LynQueue.jobs(null, 25))
              {
                'jobId': j['id'],
                for (final k in const ['queue', 'name', 'status', 'progress', 'result']) k: j[k],
                'message': masked(j['message']) ?? '',
                'error': masked(j['error']),
                'updatedAt': seconds(j['updatedAt']),
              },
          ],
        });
  }

  Future<Map<String, dynamic>> _work(JsonBody body) async {
    _connected(null, () => null);
    final queue = body.text('queue').trim();
    final processed = await LynQueue.work(queue: queue.isEmpty ? null : queue, maxJobs: body.number('maxJobs', 25, 1, 100));
    return {'ok': true, 'processed': processed, 'stats': LynQueue.totals()};
  }

  /// Does [act] to the failed job that the request names, or to all of them.
  Map<String, dynamic> _failedJobs(JsonBody body, String done, bool Function(String id) act, {bool withId = false}) => _connected(null, () {
        if (body.flag('all')) {
          var count = 0;
          for (final jobs = LynQueue.failures(1 << 30); jobs.isNotEmpty;) {
            if (act('${jobs.removeLast()['id']}')) count++;
          }
          return {'ok': true, done: count, 'stats': LynQueue.totals()};
        }
        final id = body.id();
        if (id == null) throw const RpcError('Specify a failed job id or all=true', 400);
        if (!act('$id')) throw RpcError('There is no failed job $id: it was retried or removed already', 404);
        return {'ok': true, done: 1, if (withId) 'jobId': id, 'stats': LynQueue.totals()};
      });

  /// The keys of the cache, not the values: those may be what one visitor saw.
  Future<Map<String, dynamic>> _cache() async {
    final store = LynCache.store;
    var entries = const <CacheKey>[];
    String? error;
    try {
      if (store case final CacheListing listing) entries = await listing.entries(200);
    } catch (e) {
      error = Mask.error(e);
    }
    return {
      'store': '${store.runtimeType}',
      'listed': store is CacheListing,
      'entries': [for (final e in entries) e.toMap()],
      'now': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      'error': error,
    };
  }

  // ---- Components ----

  /// (Dart files of an app have no namespaces, so components have none.)
  Map<String, dynamic> get _target => {'componentsDir': _relative(config.componentsDir), 'componentsNamespace': ''};

  bool _isInstalled(Object? name) => File(SourceFile.target(config.componentsDir, '$name')).existsSync();

  Map<String, dynamic> _catalog() => {
        ..._target,
        'catalog': [for (final c in UiKit.catalog) {...c.toMap(), 'installed': _isInstalled(c.name)}],
        'tables': _tableNames(),
        'files': LynProject(config).discoverLyndFiles().map(_relative).toList()..sort(),
      };

  static (String, String) _source(String? Function(String key) read) {
    String or(String key, String fallback) => switch ((read(key) ?? '').trim()) { '' => fallback, final given => given };
    return (or('repo', RemoteRegistry.defaultRepo), or('branch', RemoteRegistry.defaultBranch));
  }

  Future<Map<String, dynamic>> _remote(Map<String, String> query) async {
    final (repo, branch) = _source((k) => query[k]);
    final found = await RemoteRegistry.list(repo: repo, branch: branch, cacheDir: config.cacheDir, refresh: query['refresh'] == '1');
    return {
      ...found,
      'items': [for (final item in found['items'] as List) {...item as Map<String, dynamic>, 'installed': _isInstalled(item['name'])}],
      ..._target,
    };
  }

  /// (Only suggestions for a page of rows: components can be added with the database down)
  static List<String> _tableNames() {
    try {
      return Db.hasConnection ? Schema.tables().where((t) => !t.startsWith('_lyn_')).toList() : const [];
    } catch (_) {
      return const [];
    }
  }

  Future<Map<String, dynamic>> _preview(Map<String, String> query) {
    final file = (query['file'] ?? '').trim();
    if (file.isEmpty) throw const RpcError('File parameter is required', 400);
    final (repo, branch) = _source((k) => query[k]);
    return RemoteRegistry.preview(file, repo: repo, branch: branch);
  }

  /// A remote component and its demo as a page, for the sandboxed frame in Studio. A frame can't carry a header, so the
  /// browser has to say that Studio asked: a page that runs code isn't for whoever leaves that out.
  Future<LynResponse> _demo(LynRequest request) async {
    LynResponse text(String text, int status) => LynResponse.text(text, status: status, headers: RemoteDemo.headers);
    if ((request.header('sec-fetch-site') ?? '').trim().toLowerCase() != 'same-origin') {
      return text('Lyn Studio only shows this page inside Studio itself (it needs a browser that sends Sec-Fetch-Site: same-origin).', 403);
    }
    final file = (request.query['file'] ?? '').trim(), demo = (request.query['demo'] ?? '').trim();
    if (file.isEmpty || demo.isEmpty) return text('Both file and demo parameters are required', 400);
    final (repo, branch) = _source((k) => request.query[k]);
    try {
      final component = await RemoteRegistry.preview(file, repo: repo, branch: branch);
      final shown = await RemoteRegistry.preview(demo, repo: repo, branch: '${component['commit']}');
      final title = '${file.split('/').last.split('.').first} Demo';
      final html = await remoteDemo.render('${component['source']}', '${shown['source']}', title, lockDir: config.cacheDir);
      return LynResponse.html(html, headers: RemoteDemo.headers);
    } catch (e) {
      return text(Mask.error(e), 500);
    }
  }

  Future<Map<String, dynamic>> _installRemote(JsonBody body) async {
    final file = body.text('file').trim();
    final force = body.flag('force');
    // The commit that was looked at, not whatever the branch points to by now
    final commit = body.text('commit');
    final (repo, branch) = _source(body.text);
    if (file.isEmpty) throw const RpcError('Component file is required', 400);
    if (commit.isNotEmpty && !RegExp(r'^(?:[0-9a-f]{40}|[0-9a-f]{64})$').hasMatch(commit)) {
      throw const RpcError('"commit" must be a full commit id (40 or 64 hexadecimal digits)', 422);
    }
    final made = await RemoteRegistry.install(file, config, repo: repo, branch: branch, commit: commit.isEmpty ? null : commit, overwrite: force);
    return {'ok': true, 'path': _relative(made.path), 'namespace': '', 'commit': made.commit, 'sha256': made.sha256};
  }

  Map<String, dynamic> _add(JsonBody body) {
    final name = body.text('name').trim();
    final force = body.flag('force');
    if (name.isEmpty) throw const RpcError('Component name is required', 400);
    return {'ok': true, 'path': _relative(UiKit.add(name, config.componentsDir, overwrite: force, extension: config.extension)), 'namespace': ''};
  }

  Map<String, dynamic> _crud(JsonBody body) {
    final model = body.text('model').trim();
    final fields = body.text('fields').split(RegExp(r'[,\s]+')).where((f) => f.isNotEmpty).toList();
    final auth = body.flag('auth') || !body.has('auth'), virtual = body.flag('virtual'), force = body.flag('force');
    if (model.isEmpty) throw const RpcError('Model or table name is required', 400);
    // (the accounts are for admins, whatever the box says)
    var made = Crud.of(model, fields, auth: auth, virtual: virtual);
    if (made.table.toLowerCase() == 'users') made = Crud.of(model, fields, virtual: virtual);
    final files = made.write(config, overwrite: force);
    final page = _current().pages.where((p) => p.file == files.first).firstOrNull;
    return {
      'ok': true,
      'path': _relative(files.first),
      'component': '${made.name}Crud',
      'table': made.table,
      'route': page?.pattern,
      'mode': '${virtual ? 'VirtualList' : 'Paginated DataTable'}${switch (made.access) { CrudAccess.signedIn => '', CrudAccess.admins => ', for admins only', CrudAccess.everyone => ', which everyone can open and change: put @Auth() on it before others can reach the app' }}${files.length > 1 ? ', with the migration ${_relative(files[1])} to run' : ''}',
    };
  }

  Map<String, dynamic> _export(JsonBody body) {
    final file = body.text('file').trim().replaceFirst(RegExp(r'^[/\\]+'), '');
    final meta = {for (final k in const ['name', 'version', 'author', 'description']) if (body.text(k).trim() != '') k: body.text(k).trim()};
    if (file.isEmpty || file.contains('..') || file.contains('\u0000')) throw const RpcError('A source file of the project is required', 400);
    final project = LynProject(config);
    final path = '${config.root}/$file';
    if (!project.discoverLyndFiles().contains(path)) throw const RpcError('Only source files inside the source folders of the project can be exported', 404);
    return {'ok': true, 'bundle': UiKit.exportBundle(path, meta: meta, project: project)};
  }

  Map<String, dynamic> _install(JsonBody body) {
    final bundle = body.text('bundle').trim();
    final force = body.flag('force');
    if (bundle.isEmpty) throw const RpcError('Paste a .lyn-ui.json bundle to install', 400);
    final path = UiKit.install(bundle, config.componentsDir, overwrite: force, project: LynProject(config));
    return {'ok': true, 'path': _relative(path), 'namespace': ''};
  }

  Map<String, dynamic> _diagnostics() {
    final given = diagnosticsProvider?.call();
    final project = LynProject(config);
    final found = given ?? project.compileAll(writeToCache: false).diagnostics;
    final files = project.discoverLyndFiles().map(_relative).toList();
    final problems = [
      for (final d in found)
        {
          'message': '${d['message']}',
          'file': _relative('${d['file'] ?? ''}'),
          'line': d['line'] ?? 0,
          'column': d['column'] ?? 0,
          if (d['severity'] == 'warning') 'severity': 'warning',
        },
    ];
    int count(String file, bool warnings) => problems.where((p) => p['file'] == file && (p['severity'] == 'warning') == warnings).length;
    final checked = [
      for (final file in {...files, for (final p in problems) if (p['file'] != '') '${p['file']}'}) (file: file, errors: count(file, false), warnings: count(file, true)),
    ]..sort((a, b) => a.errors != b.errors ? b.errors - a.errors : (a.warnings != b.warnings ? b.warnings - a.warnings : a.file.compareTo(b.file)));
    return {
      'files': files.length,
      'checked': [for (final c in checked) {'file': c.file, 'errors': c.errors, 'warnings': c.warnings}],
      'problems': problems,
    };
  }
}
