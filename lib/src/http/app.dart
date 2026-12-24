/// Core Full-Stack HTTP Application (`LynApp`) uniting Pages, Layouts, Endpoints, RPC, Live,
/// Studio, Admin Console, HMR, Static Files (H-10), Default SecurityHeaders (H-05), and Middleware.
library;

import 'dart:async';
import 'dart:io';
import '../admin/admin_panel.dart';
import '../auth/auth.dart';
import '../auth/permissions.dart';
import '../auth/rate_limiter.dart';
import '../auth/session.dart';
import '../compiler/analyzer.dart';
import '../config/env.dart';
import '../core/context.dart';
import '../core/error_log.dart';
import '../core/errors.dart';
import '../core/page.dart';
import '../db/db.dart';
import '../db/schema.dart';
import '../dev/activity_store.dart';
import '../dev/task_runs.dart';
import '../dev/error_page.dart';
import '../dev/hmr.dart';
import '../dev/profiler.dart';
import '../dev/studio.dart';
import '../live/live.dart';
import '../mail/mail.dart';
import '../queue/queue.dart';
import '../runtime/argument_types.dart';
import '../runtime/browser_runtime.dart';
import '../runtime/component_context.dart';
import '../runtime/lyn_node.dart';
import '../runtime/server_registry.dart';
import '../runtime/zindex.dart';
import '../service/mesh.dart';
import 'middleware.dart';
import 'request.dart';
import 'response.dart';
import 'router.dart';
import 'security_headers.dart';

typedef LayoutRenderer = LynNode Function(LynNode children);

class LynApp {
  final LynConfig config;
  final LynRouter router = LynRouter();
  final ServerRegistry rpc = ServerRegistry();
  final Profiler profiler = Profiler();
  final List<LynMiddleware> _middlewares = [];

  /// What `lynd migrate` applies, in this order: those of the migrations folder, and those the bootstrap file adds.
  final List<Migration> migrations = [];
  final Map<String, PageHandler> _components = {};
  final Map<String, LayoutRenderer> _layouts = {};
  final Map<String, String> _componentJs = {};
  final Map<String, (AuthAnn?, List<PermissionAnn>)> _componentGuards = {};

  bool _securityHeadersEnabled = true;
  bool _hasCustomSecurityHeaders = false;
  LynStudio? _studio;
  AdminPanel? _admin;
  HmrManager? _hmr;
  HttpServer? _server;

  LynApp([LynConfig? config])
      : config = config ??
            LynConfig(
              root: Directory.current.path,
              uiDir: '${Directory.current.path}/ui',
              cacheDir: '${Directory.current.path}/.lyn-cache',
              publicDir: '${Directory.current.path}/public',
              storageDir: '${Directory.current.path}/storage',
              migrationsDir: '${Directory.current.path}/database/migrations',
            ) {
    // For code that connects no database itself: the one lyn.json names
    if (this.config.databaseFile != null) Db.useDefault(this.config.databaseFile);
    Mesh.configure(this.config.services);
    Permissions.wireHooks();
    Live.wireHooks();
    LynQueue.wireHooks();
    Mailer.registerJob();
  }

  /// Registers a global middleware (if it is [SecurityHeaders], replaces the default instance — H-05).
  LynApp use(LynMiddleware middleware) {
    if (middleware is SecurityHeaders) _hasCustomSecurityHeaders = true;
    _middlewares.add(middleware);
    return this;
  }

  /// Opts out of default [SecurityHeaders] (H-05).
  LynApp withoutSecurityHeaders() {
    _securityHeadersEnabled = false;
    return this;
  }

  /// Enables Hot Module Replacement (`/_lyn/hmr`). Refuses production (H-02).
  LynApp hot() {
    _hmr = HmrManager(uiDir: config.uiDir, publicDir: config.publicDir);
    return this;
  }

  /// Enables Lyn Studio (`/_lyn/studio`). Refuses production (H-02).
  LynApp studio({
    StudioGuard? guard,
    List<String> allowedHosts = const [],
    DiagnosticsProvider? diagnosticsProvider,
    List<Map<String, dynamic>> Function()? impersonationUsersProvider,
  }) {
    profiler
      ..parameterNames = ((name) => rpc.all[name]?.params.map((p) => p.name).toList())
      ..routeParams = router.paramsOf;
    _studio = LynStudio(
      config: config,
      router: router,
      rpcRegistry: rpc,
      profiler: profiler,
      migrator: Migrator(migrations), // (the bootstrap file may add some later)
      guard: guard,
      allowedHosts: allowedHosts,
      globalMiddlewareNames: () => [
        if (_securityHeadersEnabled && !_hasCustomSecurityHeaders) 'SecurityHeaders',
        ..._middlewares.map((m) => '${m.runtimeType}'),
      ],
      diagnosticsProvider: diagnosticsProvider,
      impersonationUsersProvider: impersonationUsersProvider,
    );
    return this;
  }

  /// Enables Application Admin Console (`/_lyn/admin`). Fail-closed in production (H-02).
  LynApp admin({
    String prefix = AdminPanel.defaultPrefix,
    String? title,
    AdminGuard? guard,
    String? ability,
    AdminAuthenticator? authenticate,
    bool builtInLogin = true,
    bool? requireLogin,
    bool autoDiscover = true,
    bool includeAll = false,
    bool allowLoopbackDev = false,
    List<String> allowedHosts = const [],
  }) {
    _admin = AdminPanel(
      router: router,
      rpcRegistry: rpc,
      prefix: prefix,
      title: title ?? '${config.name ?? 'Lyn'} Admin',
      guard: guard,
      ability: ability,
      authenticate: authenticate,
      builtInLogin: builtInLogin,
      requireLogin: requireLogin,
      autoDiscover: autoDiscover,
      includeAll: includeAll,
      allowLoopbackDev: allowLoopbackDev,
      allowedHosts: allowedHosts,
      studioUrl: () => _studio != null ? LynStudio.prefix : null,
      isDevelopment: () => config.dev || _hmr != null,
      devAccounts: () => _studio?.impersonationUsersProvider?.call(),
    );
    rpc.adminAccess = router.adminAccess = _admin!.access;
    return this;
  }

  void registerComponent(String name, PageHandler handler, {String js = '', AuthAnn? auth, List<PermissionAnn> permissions = const []}) {
    _components[name] = handler;
    if (auth != null || permissions.isNotEmpty) _componentGuards[name] = (auth, permissions);
    if (js.isNotEmpty) _componentJs[name] = js;
  }

  void registerLayout(String name, LayoutRenderer renderer) {
    _layouts[name] = renderer;
  }

  void registerPage(
    String pattern,
    String componentName,
    PageHandler handler, {
    List<ParamDef> params = const [],
    List<String> layouts = const [],
    String js = '',
    AuthAnn? auth,
    List<RateLimitAnn> rateLimits = const [],
    List<PermissionAnn> permissions = const [],
    List<LynMiddleware> middlewares = const [],
    List<AuthAnn> layoutAuth = const [],
  }) {
    // Its guards as a component are its own, without those of the layouts
    if (!_components.containsKey(componentName)) registerComponent(componentName, handler, js: js, auth: auth, permissions: permissions);
    router.addPage(
      pattern,
      componentName,
      handler,
      params: params,
      layouts: layouts,
      auth: auth,
      rateLimits: rateLimits,
      permissions: permissions,
      middlewares: middlewares,
      layoutAuth: layoutAuth,
    );
  }

  /// The page for URLs that nothing matches, and for `Page.notFound()`.
  void registerNotFoundPage(
    String componentName,
    PageHandler handler, {
    List<ParamDef> params = const [],
    List<String> layouts = const [],
    AuthAnn? auth,
    List<RateLimitAnn> rateLimits = const [],
    List<PermissionAnn> permissions = const [],
    List<LynMiddleware> middlewares = const [],
    List<AuthAnn> layoutAuth = const [],
  }) {
    router.notFoundPage = PageRoute(
      pattern: '/404',
      regex: RegExp(r'^/404$'),
      paramNames: const [],
      componentName: componentName,
      handler: handler,
      params: params,
      layouts: layouts,
      auth: auth,
      rateLimits: rateLimits,
      permissions: permissions,
      middlewares: middlewares,
      layoutAuth: layoutAuth,
    );
  }

  void registerEndpoint(
    String pattern,
    String name,
    EndpointHandler handler, {
    List<String> methods = const ['GET'],
    List<ParamDef> params = const [],
    AuthAnn? auth,
    List<RateLimitAnn> rateLimits = const [],
    List<PermissionAnn> permissions = const [],
    List<LynMiddleware> middlewares = const [],
    AdminAnn? admin,
    String docSummary = '',
    String file = '<dart>',
    int line = 1,
  }) {
    router.addEndpoint(
      pattern,
      name,
      handler,
      methods: methods,
      params: params,
      auth: auth,
      rateLimits: rateLimits,
      permissions: permissions,
      middlewares: middlewares,
      admin: admin,
      docSummary: docSummary,
      file: file,
      line: line,
    );
  }

  HmrManager? get hmr => _hmr;
  LynStudio? get studioInstance => _studio;
  AdminPanel? get adminInstance => _admin;

  /// Main HTTP request handler (used both by live `HttpServer` and offline `AppTester`).
  Future<LynResponse> handle(LynRequest request) async {
    const quiet = ['/_lyn/studio', '/_lyn/hmr', '/_lyn/assets/', '/_lyn/live', '/_lyn/health'];
    if (_studio == null || quiet.any(request.path.startsWith)) return _handle(request);
    return profiler.record(request, () => _handle(request));
  }

  Future<LynResponse> _handle(LynRequest request) async {
    try {
      // H-01: `/_lyn/hmr` and `/_lyn/studio` run BEFORE global middleware (so CORS never covers them!)
      if (_hmr != null && request.path == '/_lyn/hmr') {
        final studioGuard = _studio ??
            LynStudio(config: config, router: router, rpcRegistry: rpc, profiler: profiler);
        final refused = studioGuard.refuseRequest(request);
        if (refused != null) return refused;
        return _hmr!.handleRequest(request);
      }
      if (_studio != null && _studio!.handles(request.path)) {
        return await Session.withSession(
          request,
          () => Auth.withRequestAuth(request, () => _studio!.handle(request)),
        );
      }

      // Build effective middleware stack with default SecurityHeaders (H-05)
      final effectiveMiddlewares = <LynMiddleware>[
        if (_securityHeadersEnabled && !_hasCustomSecurityHeaders) const SecurityHeaders(),
        ..._middlewares,
      ];

      // A request that may write waits for the transactions that others have open
      await Db.whenIdle(reads: request.method == 'GET' || request.method == 'HEAD');

      final res = await Session.withSession(request, () {
        return Auth.withRequestAuth(request, () {
          return Context.runScoped(() {
            return ZIndex.runScoped(() {
              return Permissions.runScoped(() {
                return MiddlewarePipeline(effectiveMiddlewares).run(
                  request,
                  _dispatchCore,
                );
              });
            });
          });
        });
      });

      // What was made for one visitor isn't for a cache that others share, unless the app says so
      if (request.path == '/_lyn/rpc') return res.withHeaderIfAbsent('Cache-Control', 'no-store');
      final personal = res.setCookies.isNotEmpty || request.header('cookie') != null || request.header('authorization') != null;
      return personal ? res.withHeaderIfAbsent('Cache-Control', 'private, no-cache') : res;
    } catch (e, st) {
      Profiler.noteError(e);
      ErrorLog.report(_routeOf(request), e, st);
      return DevErrorPage.render(e, st, dev: config.dev, request: request);
    }
  }

  /// `GET /orders/{id}`: the route and not the URL, which may hold a token.
  String _routeOf(LynRequest request) {
    final route = router.matchEndpoint(request.path, request.method).$1?.route.pattern ?? router.matchPage(request.path)?.route.pattern;
    return '${request.method} ${route ?? ErrorLog.clean(request.path)}';
  }

  Future<LynResponse> _dispatchCore(LynRequest request) async {
    if (_studio == null) return _answer(request);
    Profiler.noteUser(Auth.user(), impersonating: Auth.isImpersonating);
    try {
      return await _answer(request);
    } finally {
      Profiler.noteContext(Context.snapshot);
    }
  }

  Future<LynResponse> _answer(LynRequest request) async {
    final path = request.path;

    // 0. Versionless health endpoint (H-04: never exposes Dart runtime version)
    if (path == '/_lyn/health') {
      if (request.method != 'GET' && request.method != 'HEAD') {
        return LynResponse.json(
          {'ok': false, 'error': 'Method Not Allowed'},
          status: 405,
          headers: {'Allow': 'GET, HEAD'},
        );
      }
      return LynResponse.json(
        {'ok': true, 'status': 'ok'},
        headers: const {'Cache-Control': 'no-store'},
      );
    }

    // 1. Browser runtime assets `/_lyn/assets/<name>.js`
    if (path.startsWith('/_lyn/assets/') && path.endsWith('.js')) {
      final name = path.substring('/_lyn/assets/'.length, path.length - 3);
      final js = BrowserRuntime.assetJs(name);
      if (js.isEmpty) return LynResponse.text('Asset Not Found', status: 404);
      // Kept for good only under this runtime's own version: a page from before or after an upgrade asks with another
      final current = request.query['v'] == BrowserRuntime.version();
      return LynResponse(
        status: 200,
        headers: {
          'Content-Type': 'application/javascript; charset=utf-8',
          'Cache-Control': current ? 'public, max-age=31536000, immutable' : 'no-cache',
          'X-Content-Type-Options': 'nosniff',
        },
        body: js,
      );
    }

    // 2. RPC endpoint `/_lyn/rpc`
    if (path == '/_lyn/rpc') {
      final res = await rpc.handleRpc(request);
      return res
          .withHeaderIfAbsent('Cache-Control', 'no-store')
          .withHeaderIfAbsent('X-Content-Type-Options', 'nosniff');
    }

    // 3. Realtime Live endpoint `/_lyn/live`
    if (path == '/_lyn/live') {
      return Live.handleRequest(request);
    }

    // 4. Application Admin Console `/_lyn/admin*`
    if (_admin != null && _admin!.handles(path)) {
      return _admin!.handle(request);
    }

    // 5. Static files under `public/` (H-10: realpath containment + dotfile hiding except `.well-known`)
    if (request.method == 'GET' || request.method == 'HEAD') {
      final staticRes = _tryServeStatic(path, request.method == 'HEAD');
      if (staticRes != null) return staticRes;
    }

    // 6. Canonical redirect for trailing slash, repeated slashes, or backslashes (findings #4 & #18)
    final canonical = LynRouter.canonicalRedirectPath(path);
    if (canonical != null) {
      final qs = request.rawUri.contains('?')
          ? request.rawUri.substring(request.rawUri.indexOf('?'))
          : '';
      return LynResponse.redirect('$canonical$qs', status: 308);
    }

    // 7. JSON / Multipart Endpoints
    final (epMatch, allowedMethods) = router.matchEndpoint(path, request.method);
    if (epMatch != null) {
      Profiler.noteRoute('endpoint', epMatch.route.pattern, epMatch.route.name, epMatch.params);
      return router.dispatchEndpoint(epMatch, request);
    }
    if (allowedMethods.isNotEmpty) {
      return LynResponse.json(
        {'ok': false, 'error': 'Method Not Allowed'},
        status: 405,
        headers: {'Allow': allowedMethods.join(', ')},
      );
    }

    // 8. Pages (GET / HEAD)
    if (request.method == 'GET' || request.method == 'HEAD') {
      final pageMatch = router.matchPage(path);
      if (pageMatch != null) {
        return _renderPageRoute(pageMatch.route, pageMatch.params, request);
      }
      if (router.notFoundPage != null) {
        return _renderPageRoute(router.notFoundPage!, const {}, request, defaultStatus: 404);
      }
    }

    return LynResponse.text('Not Found', status: 404);
  }

  /// Whether someone is signed in, with the ability that [auth] names.
  static bool _authorized(AuthAnn auth) =>
      Auth.check() && (auth.ability == null || auth.ability!.isEmpty || Auth.can(auth.ability!));

  static DateTime? _warned;

  /// What the page's scripts are told that the visitor may do. The page itself may need no database, so one that can't be
  /// reached is no reason not to show it: then it is nothing, with a warning a minute. ([Permissions.allowed] throws.)
  static List<String>? _permissionsForPage() {
    try {
      return Permissions.isActive ? Permissions.effectivePermissions() : null;
    } catch (e, st) {
      final now = DateTime.now();
      if (_warned == null || now.difference(_warned!) >= const Duration(minutes: 1)) {
        _warned = now;
        ErrorLog.report('Permissions for a page (it is shown without any)', e, st);
      }
      return const [];
    }
  }

  /// What a page behind `@Auth` answers to who isn't signed in: the way to `/login`, when the app has that page.
  LynResponse _signIn(PageRoute route) {
    final login = router.matchPage('/login')?.route;
    final isOpen = login != null && login != route && login.auth == null && login.layoutAuth.isEmpty;
    return isOpen ? LynResponse.redirect('/login', status: 302) : LynResponse.text('Unauthenticated', status: 401);
  }

  Future<LynResponse> _renderPageRoute(
    PageRoute route,
    Map<String, String> params,
    LynRequest request, {
    int defaultStatus = 200,
  }) async {
    Profiler.noteRoute('page', route.pattern, route.componentName, params);
    final req = request.withRouteParams(params);
    return MiddlewarePipeline(route.middlewares).run(req, (r) async {
      for (final auth in [...route.layoutAuth, if (route.auth != null) route.auth!]) {
        if (!Auth.check()) return _signIn(route);
        if (!_authorized(auth)) return LynResponse.text('Forbidden', status: 403);
      }
      for (final p in route.permissions) {
        if (p.enforce && !Permissions.allowed(p.key)) {
          return p.fallback.isNotEmpty
              ? LynResponse.html(p.fallback, status: 403)
              : LynResponse.text('Forbidden', status: 403);
        }
      }
      for (var i = 0; i < route.rateLimits.length; i++) {
        final rl = route.rateLimits[i];
        try {
          RateLimiter.enforce(
            'page:${route.pattern}:$i:${r.clientNetwork}',
            max: rl.max,
            perSeconds: rl.perSeconds,
          );
        } on RpcError catch (e) {
          return LynResponse.text(e.message, status: e.status, headers: e.responseHeaders);
        }
      }

      final renderSw = Stopwatch()..start();
      try {
        return await Page.runScoped(
          () async {
            Page.status(defaultStatus);
            final ctx = ComponentContext(
              defaultTitle: config.title,
              componentJsMap: _componentJs,
              mayRender: (name) {
                final (auth, permissions) = _componentGuards[name] ?? (null, const <PermissionAnn>[]);
                return (auth == null || _authorized(auth)) && permissions.every((p) => !p.enforce || Permissions.allowed(p.key));
              },
              componentLookup: (name, props) {
                final fn = _components[name];
                final auth = _componentGuards[name]?.$1;
                if (fn == null || (auth != null && !_authorized(auth))) return LynNode.empty;
                final out = fn(props, r);
                return out is LynNode ? out : LynNode.empty;
              },
            );
            final bodyNode = await ComponentContext.runScoped(ctx, () async {
              final mergedProps = PageArgs.bind(r, params, route.params, lenient: route == router.notFoundPage);
              var inner = await route.handler(mergedProps, r);
              // Layouts render after the page, and give a title only to one without
              final title = Page.current.titleValue;
              for (final layoutName in route.layouts.reversed) {
                final lay = _layouts[layoutName];
                if (lay != null) {
                  inner = lay(LynNode('<lyn-slot data-pe-slot="$layoutName">${inner.html}</lyn-slot>'));
                }
              }
              if (title.isNotEmpty) Page.current.titleValue = title;
              return inner;
            });

            final doc = ctx.renderDocument(
              bodyHtml: bodyNode.html,
              navigation: config.navigation,
              layouts: route.layouts,
              csrfToken: Session.csrfToken(),
              permissions: ctx.asksForPermissions(bodyNode.html) ? _permissionsForPage() : null,
              dev: _hmr != null && !Env.isProduction(),
            );

            renderSw.stop();
            final headers = <String, String>{
              ...Page.current.responseHeaders,
              'Server-Timing': 'lyn-render;dur=${(renderSw.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}',
            };
            return LynResponse.html(
              r.method == 'HEAD' ? '' : doc,
              status: Page.current.statusCode,
              headers: headers,
            );
          },
          path: r.path,
          query: r.query,
          params: params,
        );
      } on RedirectException catch (re) {
        return LynResponse.redirect(re.location, status: re.status, external: true);
      } on NotFoundException catch (nf) {
        if (router.notFoundPage != null && route != router.notFoundPage) {
          return _renderPageRoute(router.notFoundPage!, const {}, request, defaultStatus: 404);
        }
        return LynResponse.text(nf.message, status: 404);
      } on RpcError catch (e) {
        return LynResponse.text(e.message, status: e.status, headers: e.responseHeaders);
      } on HttpException catch (e) {
        return LynResponse.text(e.message, status: e.status, headers: e.headers);
      }
    });
  }

  /// Serves static files from `public/` with H-10 hardening:
  /// - Blocks any dotfile path segment EXCEPT `.well-known`
  /// - Verifies resolved canonical path stays inside `public/` (no traversal or escaping symlink)
  LynResponse? _tryServeStatic(String rawPath, bool headOnly) {
    if (rawPath == '/' || rawPath.contains('\u0000') || rawPath.contains('\\')) return null;

    final segments = rawPath.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    for (final seg in segments) {
      if (seg == '.' || seg == '..') return null;
      // H-10: hide all dotfiles (.env, .htaccess, .git, ...) except .well-known
      if (seg.startsWith('.') && seg != '.well-known') return null;
    }

    // The one look at the disk that every page and endpoint costs: a file in public/ goes before them, also a new one
    final path = '${config.publicDir}${Platform.pathSeparator}${segments.join(Platform.pathSeparator)}';
    if (FileSystemEntity.typeSync(path) != FileSystemEntityType.file) return null;
    final candidate = File(path);
    final realPub = Directory(config.publicDir).resolveSymbolicLinksSync();
    final resolved = candidate.resolveSymbolicLinksSync();
    if (!resolved.startsWith('$realPub${Platform.pathSeparator}')) return null;

    return LynResponse(
      status: 200,
      headers: {
        'Content-Type': _mimeFromExt(candidate.path),
        'Cache-Control': config.dev ? 'no-cache' : 'public, max-age=3600',
      },
      bodyBytes: headOnly ? null : candidate.readAsBytesSync(),
      body: headOnly ? '' : null,
    );
  }

  static String _mimeFromExt(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.css')) return 'text/css; charset=utf-8';
    if (lower.endsWith('.js') || lower.endsWith('.mjs')) return 'application/javascript; charset=utf-8';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.ico')) return 'image/x-icon';
    if (lower.endsWith('.json')) return 'application/json; charset=utf-8';
    if (lower.endsWith('.woff2')) return 'font/woff2';
    if (lower.endsWith('.txt')) return 'text/plain; charset=utf-8';
    return 'application/octet-stream';
  }

  /// Starts a live `dart:io` [HttpServer] listening on [host]:[port].
  Future<HttpServer> listen({String host = '127.0.0.1', int port = 8080}) async {
    final server = await HttpServer.bind(host, port);
    _server = server;
    if (_studio != null && ActivityStore.chosen == null) {
      // An app that starts itself, without `lynd serve`
      ActivityStore.keepIn(config.cacheDir);
      _studio!.activity.store
        ..renew()
        ..pruneMails();
      TaskRuns.tidy(config.cacheDir);
    }
    server.listen((httpReq) async {
      LynRequest? lynReq;
      try {
        lynReq = await LynRequest.fromHttpRequest(httpReq);
        final lynRes = await handle(lynReq);
        await lynRes.writeTo(httpReq.response);
      } on HttpException catch (e) {
        final res = LynResponse.json({'ok': false, 'error': e.message}, status: e.status);
        await res.writeTo(httpReq.response);
      } catch (e, st) {
        ErrorLog.report('${httpReq.method} ${ErrorLog.clean(httpReq.uri.path)}', e, st);
        final res = DevErrorPage.render(e, st, dev: config.dev, request: lynReq);
        await res.writeTo(httpReq.response);
      }
    });
    return server;
  }

  Future<void> close() async {
    _hmr?.dispose();
    await _server?.close(force: true);
    _server = null;
  }
}
