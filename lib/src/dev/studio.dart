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
import '../config/env.dart';
import '../db/db.dart';
import '../db/schema.dart';
import '../http/request.dart';
import '../http/response.dart';
import '../http/router.dart';
import '../queue/queue.dart';
import '../runtime/server_registry.dart';
import '../service/mesh.dart';
import '../ui/uikit.dart';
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
        (name == 'localhost' ||
            name.endsWith('.localhost') ||
            InternetAddress.tryParse(name) != null)) {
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

  static bool isLoopbackIp(String ip) {
    final clean = ip.trim().toLowerCase();
    return clean == '127.0.0.1' ||
        clean == '::1' ||
        clean == '::ffff:127.0.0.1' ||
        clean == 'localhost';
  }

  Future<LynResponse> handle(LynRequest request) async {
    final refused = refuseRequest(request);
    if (refused != null) return refused;

    if (guard != null) {
      if (guard!(request) != true) {
        return LynResponse.json({'error': 'Forbidden'}, status: 403);
      }
    } else if (!isLoopbackIp(request.remoteAddr)) {
      return LynResponse.json(
        {'error': 'Lyn Studio is restricted to localhost unless an explicit guard is configured'},
        status: 403,
      );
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
          return _apiOverview();
        case 'routes':
          return _apiRoutes();
        case 'services':
          return LynResponse.json({
            'self': Mesh.selfName(),
            'services': Mesh.services(),
          });
        case 'middlewares':
          return _apiMiddlewares();
        case 'impersonation':
          return _apiImpersonation();
        case 'impersonation/start':
          return await _requireMutation(request, () => _apiImpersonateStart(request));
        case 'impersonation/stop':
          return await _requireMutation(request, () {
            Auth.stopImpersonating();
            return LynResponse.json({'ok': true, 'user': Auth.user()});
          });
        case 'db/tables':
          return _apiDbTables();
        case 'db/rows':
          return _apiDbRows(request);
        case 'db/query':
          return await _requireMutation(request, () => _apiDbQuery(request));
        case 'migrations':
          return LynResponse.json({
            'migrations': migrator?.status() ?? const [],
          });
        case 'migrations/run':
          return await _requireMutation(request, () {
            final ran = migrator?.run() ?? const [];
            return LynResponse.json({'ok': true, 'ran': ran});
          });
        case 'migrations/rollback':
          return await _requireMutation(request, () {
            final rolled = migrator?.rollback() ?? const [];
            return LynResponse.json({'ok': true, 'rolledBack': rolled});
          });
        case 'queue':
          return LynResponse.json({
            ...LynQueue.stats(),
            'failedJobs': LynQueue.failed(),
          });
        case 'queue/work':
          return await _requireMutation(request, () async {
            final count = await LynQueue.work();
            return LynResponse.json({'ok': true, 'processed': count});
          });
        case 'queue/retry':
          return await _requireMutation(request, () {
            final body = request.jsonMap();
            final ok = LynQueue.retry(body['id']?.toString() ?? '');
            return LynResponse.json({'ok': ok});
          });
        case 'queue/forget':
          return await _requireMutation(request, () {
            final body = request.jsonMap();
            final ok = LynQueue.forget(body['id']?.toString() ?? '');
            return LynResponse.json({'ok': ok});
          });
        case 'profiler':
          return LynResponse.json({'entries': profiler.entries()});
        case 'profiler/clear':
          return await _requireMutation(request, () {
            profiler.clear();
            return LynResponse.json({'ok': true});
          });
        case 'ui/catalog':
          return LynResponse.json({
            'components': UiKit.catalog.map((c) => c.toMap()).toList(),
          });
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
            final path = UiKit.addToProject(
              body['name']?.toString() ?? '',
              config.root,
              overwrite: body['overwrite'] == true,
            );
            return LynResponse.json({'ok': true, 'path': path});
          });
        case 'ui/crud':
          return await _requireMutation(request, () {
            final body = request.jsonMap();
            final resName = body['resource']?.toString() ?? 'Item';
            final fields = (body['fields'] as List?)?.map((e) => e.toString()).toList() ?? const ['name'];
            final src = UiKit.generateCrudPage(resName, fields);
            return LynResponse.json({'ok': true, 'source': src});
          });
        case 'ui/export':
          return await _requireMutation(request, () {
            final body = request.jsonMap();
            final file = body['file']?.toString() ?? '';
            return LynResponse.json({'ok': true, 'bundle': UiKit.exportBundle(file)});
          });
        case 'ui/install':
        case 'ui/remote/install':
          return await _requireMutation(request, () {
            final body = request.jsonMap();
            final path = UiKit.installBundle(body, config.root);
            return LynResponse.json({'ok': true, 'path': path});
          });
        case 'diagnostics':
          final diags = diagnosticsProvider?.call() ?? const [];
          return LynResponse.json({'ok': diags.isEmpty, 'diagnostics': diags});
        default:
          return LynResponse.json({'error': 'Unknown studio endpoint'}, status: 404);
      }
    } catch (e) {
      return LynResponse.json({'error': e.toString()}, status: 500);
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

  LynResponse _apiOverview() => LynResponse.json({
        'framework': 'lyn-dart',
        'version': '0.8.1',
        'runtime': 'Dart ${Platform.version.split(' ').first}',
        'root': config.root,
        'navigation': config.navigation,
        'pages': router.pages.length,
        'endpoints': router.endpoints.length,
        'rpcs': rpcRegistry.all.length,
        'permissions': Permissions.defined.length,
        'dbConnected': Db.hasConnection,
        'env': Env.maskedMap(),
      });

  LynResponse _apiRoutes() => LynResponse.json({
        'pages': router.pages
            .map((p) => {
                  'pattern': p.pattern,
                  'component': p.componentName,
                  'file': p.file,
                  'auth': p.auth != null ? (p.auth!.ability ?? true) : false,
                })
            .toList(),
        'endpoints': router.endpoints
            .map((e) => {
                  'pattern': e.pattern,
                  'methods': e.methods,
                  'name': e.name,
                  'file': e.file,
                  'auth': e.auth != null ? (e.auth!.ability ?? true) : false,
                })
            .toList(),
        'rpcs': rpcRegistry.all.values
            .map((f) => {
                  'name': f.name,
                  'params': f.params
                      .map((p) => {'name': p.name, 'type': p.type, 'default': p.defaultExpr})
                      .toList(),
                  'service': f.service?.name,
                  'auth': f.auth != null ? (f.auth!.ability ?? true) : false,
                  'rateLimits': f.rateLimits
                      .map((r) => {'max': r.max, 'perSeconds': r.perSeconds, 'by': r.by})
                      .toList(),
                  'file': f.file,
                  'line': f.line,
                })
            .toList(),
      });

  LynResponse _apiMiddlewares() => LynResponse.json({
        'global': globalMiddlewareNames?.call() ?? const ['SecurityHeaders'],
        'routes': [
          ...router.endpoints.map((e) => {
                'target': '${e.methods.join(',')} ${e.pattern}',
                'auth': e.auth != null ? (e.auth!.ability ?? 'authenticated') : null,
                'permissions': e.permissions.map((p) => p.key).toList(),
                'rateLimits': e.rateLimits.length,
                'middlewares': e.middlewares.map((m) => m.runtimeType.toString()).toList(),
              }),
          ...rpcRegistry.all.values.map((f) => {
                'target': 'RPC ${f.name}()',
                'auth': f.auth != null ? (f.auth!.ability ?? 'authenticated') : null,
                'permissions': f.permissions.map((p) => p.key).toList(),
                'rateLimits': f.rateLimits.length,
                'middlewares': f.middlewares.map((m) => m.runtimeType.toString()).toList(),
              }),
        ],
      });

  LynResponse _apiImpersonation() => LynResponse.json({
        'active': Auth.isImpersonating,
        'user': Auth.user(),
        'original': Auth.originalUser(),
        'candidates': impersonationUsersProvider?.call() ?? const [],
      });

  LynResponse _apiImpersonateStart(LynRequest request) {
    final body = request.jsonMap();
    final target = body['user'] is Map
        ? Map<String, dynamic>.from(body['user'] as Map)
        : body;
    Auth.impersonate(target);
    return LynResponse.json({'ok': true, 'user': Auth.user()});
  }

  LynResponse _apiDbTables() {
    if (!Db.hasConnection) return LynResponse.json({'connected': false, 'tables': const []});
    return LynResponse.json({'connected': true, 'tables': Schema.tables()});
  }

  LynResponse _apiDbRows(LynRequest request) {
    if (!Db.hasConnection) return LynResponse.json({'error': 'No DB connected'}, status: 400);
    final table = request.query['table'] ?? '';
    final limit = (int.tryParse(request.query['limit'] ?? '50') ?? 50).clamp(1, 500);
    final offset = (int.tryParse(request.query['offset'] ?? '0') ?? 0).clamp(0, 100000);
    final rows = Db.table(table).limit(limit).offset(offset).get();
    final total = Db.table(table).count();
    return LynResponse.json({
      'table': table,
      'columns': Schema.columns(table),
      'rows': rows,
      'total': total,
    });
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
    for (final candidate in [
      '${Directory.current.path}/lib/src/dev/resources/studio.html',
      '${File.fromUri(Platform.script).parent.parent.path}/lib/src/dev/resources/studio.html',
    ]) {
      final f = File(candidate);
      if (f.existsSync()) return f.readAsStringSync();
    }
    return '<!doctype html><html><head><title>Lyn Studio</title></head><body><h1>Lyn Dart Studio</h1></body></html>';
  }
}
