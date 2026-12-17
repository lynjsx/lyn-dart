/// Application Admin Console (`/_lyn/admin`) with Granular RBAC & CSV Import/Export.
///
/// Security:
/// - Works in dev AND production; FAIL-CLOSED in production unless `guard`, `ability`,
///   `authenticate`, or `LYN_ADMIN_PASSWORD*` is configured (H-02)
/// - Built-in rate-limited Login with timing-safe dummy hash (H-15)
/// - Dev-only localhost Quick Admin Sign-In (`POST /api/dev-login` — disabled in production!)
/// - Every `/api/*` endpoint enforces `X-Lyn-Admin: 1` + same-origin / `Sec-Fetch-Site` checks (H-07)
/// - Auto-discovers `@Admin` endpoints, RPCs, and programmatic `AdminRegistry` items into
///   grouped tabbed workspaces supporting all 9 typed renderers (`table`, `stats`, `chart`, `log`,
///   `detail`, `form`, `import`, `action`, `custom`) + full Granular RBAC management.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../auth/auth.dart';
import '../auth/permissions.dart';
import '../auth/rate_limiter.dart';
import '../auth/session.dart';
import '../config/env.dart';
import '../core/crypto.dart';
import '../core/errors.dart';
import '../http/request.dart';
import '../http/response.dart';
import '../http/router.dart';
import '../runtime/server_registry.dart';
import 'admin_access.dart';
import 'admin_registry.dart';

typedef AdminGuard = bool Function(LynRequest request);
typedef AdminAuthenticator = FutureOr<Map<String, dynamic>?> Function(
  String username,
  String password,
  LynRequest request,
);

class AdminPanel {
  static const String defaultPrefix = '/_lyn/admin';
  static const String headerName = 'X-Lyn-Admin';
  static const String sessionKey = '_lyn_admin_auth';
  static const String hostsEnv = 'LYN_ADMIN_HOSTS';

  static String? _dummyHash;

  final String prefix;
  final String title;
  final LynRouter router;
  final ServerRegistry rpcRegistry;
  final AdminGuard? guard;
  final String? ability;
  final AdminAuthenticator? authenticate;
  final bool builtInLogin;
  final bool allowLoopbackDev;
  final List<String> allowedHosts;
  final String? studioUrl;

  AdminPanel({
    required this.router,
    required this.rpcRegistry,
    String prefix = defaultPrefix,
    this.title = 'Lyn Admin',
    this.guard,
    this.ability,
    this.authenticate,
    this.builtInLogin = true,
    this.allowLoopbackDev = false,
    this.allowedHosts = const [],
    this.studioUrl,
  }) : prefix = _normalizePrefix(prefix) {
    // H-02: Fail-closed in production without an explicit authentication/authorization mechanism
    if (Env.isProduction() &&
        guard == null &&
        (ability == null || ability!.isEmpty) &&
        authenticate == null &&
        !hasEnvCredentials()) {
      throw StateError(
        'Admin Console cannot be enabled in production without guard, ability, authenticate, or LYN_ADMIN_PASSWORD* (H-02)',
      );
    }
  }

  /// The console's rule for `@Admin` functions and endpoints called from elsewhere.
  AdminAccess get access => AdminAccess(
        console: (request) => _hostError(request)?.status ?? _checkAccess(request, true)?.status,
        hasAbility: _hasAbility,
      );

  static String _normalizePrefix(String raw) {
    final clean = '/${raw.replaceAll(RegExp(r'^/+|/+$'), '')}';
    return clean == '/' ? defaultPrefix : clean;
  }

  static bool hasEnvCredentials() {
    for (final k in const ['LYN_ADMIN_PASSWORD_HASH', 'LYN_ADMIN_PASSWORD']) {
      final v = Env.get(k);
      if (v != null && v.trim().isNotEmpty) return true;
    }
    return false;
  }

  bool handles(String path) => path == prefix || path.startsWith('$prefix/');

  Future<LynResponse> handle(LynRequest request) async {
    final sub = request.path.substring(prefix.length);
    final isApi = sub.startsWith('/api/');

    // Host allow-list check
    final hErr = _hostError(request);
    if (hErr != null) return _withAdminSecurityHeaders(hErr);

    if (allowLoopbackDev &&
        guard == null &&
        ability == null &&
        authenticate == null &&
        !hasEnvCredentials() &&
        !request.isLocal()) {
      return _withAdminSecurityHeaders(LynResponse.json(
        {'ok': false, 'error': 'Lyn Admin is restricted to localhost in dev mode'},
        status: 403,
      ));
    }

    // Login page & auth endpoints
    if (sub == '/login') {
      if (request.method != 'GET' && request.method != 'HEAD') {
        return _withAdminSecurityHeaders(LynResponse.json(
          {'error': 'Method Not Allowed'},
          status: 405,
          headers: {'Allow': 'GET, HEAD'},
        ));
      }
      return _withAdminSecurityHeaders(LynResponse.html(_renderLoginHtml(request)));
    }

    if (sub == '/api/login' || sub == '/api/dev-login' || sub == '/api/logout') {
      final callErr = _requireAdminCall(request);
      if (callErr != null) return _withAdminSecurityHeaders(callErr);
      if (sub == '/api/login') return _withAdminSecurityHeaders(await _apiLogin(request));
      if (sub == '/api/dev-login') return _withAdminSecurityHeaders(_apiDevLogin(request));
      return _withAdminSecurityHeaders(_apiLogout());
    }

    // Check access for main console & APIs
    final accessErr = _checkAccess(request, isApi);
    if (accessErr != null) return _withAdminSecurityHeaders(accessErr);

    if (sub.isEmpty || sub == '/') {
      return _withAdminSecurityHeaders(LynResponse.html(_renderAdminHtml()));
    }

    if (isApi) {
      final callErr = _requireAdminCall(request);
      if (callErr != null) return _withAdminSecurityHeaders(callErr);
      return _withAdminSecurityHeaders(await _handleApi(sub.substring(5), request));
    }

    return _withAdminSecurityHeaders(LynResponse.text('Not Found', status: 404));
  }

  LynResponse? _requireAdminCall(LynRequest request) {
    if (request.header(headerName) != '1') {
      return LynResponse.json({'ok': false, 'error': 'Missing $headerName header'}, status: 403);
    }
    if (request.isCrossSite()) {
      return LynResponse.json({'ok': false, 'error': 'Cross-site Admin API call forbidden'}, status: 403);
    }
    return null;
  }

  LynResponse? _checkAccess(LynRequest request, bool isApi) {
    if (guard != null) {
      if (guard!(request) == true) return null;
      return isApi
          ? LynResponse.json({'ok': false, 'error': 'Forbidden'}, status: 403)
          : LynResponse.html(_loadResource('forbidden.html'), status: 403);
    }

    final adminSession = Session.get(sessionKey);
    final user = Auth.user() ?? (adminSession is Map ? Map<String, dynamic>.from(adminSession) : null);

    if (ability != null && ability!.isNotEmpty) {
      if (user != null && Auth.can(ability!)) return null;
      if (adminSession is Map && adminSession['isSuperAdmin'] == true) return null;
      return _denyOrRedirectLogin(isApi, authenticated: user != null);
    }

    if (authenticate != null || hasEnvCredentials()) {
      if (adminSession is Map) return null;
      return _denyOrRedirectLogin(isApi, authenticated: false);
    }

    // Dev loopback mode
    if (allowLoopbackDev && !Env.isProduction() && request.isLocal()) {
      return null;
    }

    return _denyOrRedirectLogin(isApi, authenticated: user != null);
  }

  LynResponse _denyOrRedirectLogin(bool isApi, {required bool authenticated}) {
    if (isApi) {
      return LynResponse.json(
        {'ok': false, 'error': authenticated ? 'Forbidden' : 'Authentication required'},
        status: authenticated ? 403 : 401,
      );
    }
    if (!authenticated && builtInLogin) {
      return LynResponse.redirect('$prefix/login', status: 302);
    }
    return LynResponse.html(_loadResource('forbidden.html'), status: 403);
  }

  Future<LynResponse> _apiLogin(LynRequest request) async {
    if (request.method != 'POST') {
      return LynResponse.json({'ok': false, 'error': 'POST required'}, status: 405);
    }
    // Rate-limit admin login attempts (H-14)
    try {
      RateLimiter.enforce('admin:login:${request.clientIp}', max: 10, perSeconds: 60);
    } on RpcError catch (e) {
      return LynResponse.json({'ok': false, 'error': e.message}, status: 429);
    }

    final body = request.jsonMap();
    final username = (body['username'] ?? body['email'] ?? '').toString().trim();
    final password = (body['password'] ?? '').toString();

    if (authenticate != null) {
      final user = await authenticate!(username, password, request);
      if (user != null) {
        Session.regenerate();
        Session.set(sessionKey, {...user, 'username': username});
        return LynResponse.json({'ok': true, 'user': user});
      }
      return LynResponse.json({'ok': false, 'error': 'Invalid credentials'}, status: 401);
    }

    final envHash = Env.get('LYN_ADMIN_PASSWORD_HASH')?.trim();
    final envPlain = Env.get('LYN_ADMIN_PASSWORD')?.trim();
    final envUser = Env.get('LYN_ADMIN_USER')?.trim() ?? 'admin';

    bool ok = false;
    if (envHash != null && envHash.isNotEmpty) {
      final userOk = username.isEmpty || timingSafeEquals(username, envUser);
      final passOk = Auth.verifyPassword(password, envHash);
      ok = userOk && passOk;
    } else if (envPlain != null && envPlain.isNotEmpty) {
      final userOk = username.isEmpty || timingSafeEquals(username, envUser);
      final passOk = timingSafeEquals(password, envPlain);
      ok = userOk && passOk;
    } else {
      // Timing-safe dummy verification (H-15)
      _dummyHash ??= Auth.hashPassword('__lyn_admin_dummy__', iterations: 10000);
      Auth.verifyPassword(password, _dummyHash!);
    }

    if (!ok) {
      return LynResponse.json({'ok': false, 'error': 'Invalid credentials'}, status: 401);
    }

    Session.regenerate();
    final adminUser = {'id': 'admin', 'username': envUser, 'role': 'admin', 'isSuperAdmin': true};
    Session.set(sessionKey, adminUser);
    return LynResponse.json({'ok': true, 'user': adminUser});
  }

  LynResponse _apiDevLogin(LynRequest request) {
    // H-02: Localhost Quick Sign-In is STRICTLY disabled in production!
    if (Env.isProduction() || !allowLoopbackDev || !request.isLocal()) {
      return LynResponse.json(
        {'ok': false, 'error': 'Dev Quick Sign-In is disabled outside local dev mode'},
        status: 403,
      );
    }
    Session.regenerate();
    final devAdmin = {
      'id': 'dev-admin',
      'username': 'admin',
      'name': 'Local Dev Admin',
      'role': 'admin',
      'isSuperAdmin': true,
    };
    Session.set(sessionKey, devAdmin);
    return LynResponse.json({'ok': true, 'user': devAdmin});
  }

  LynResponse _apiLogout() {
    Session.remove(sessionKey);
    Session.invalidate();
    return LynResponse.json({'ok': true});
  }

  /// Auto-discovers all admin endpoints, RPCs, and programmatic `AdminRegistry` items.
  Map<String, dynamic> discover() {
    final items = <Map<String, dynamic>>[];
    final groupMap = <String, Map<String, dynamic>>{};

    AdminRegistry.groups.forEach((k, g) {
      groupMap[k] = g.toMap();
    });

    void ensureGroup(String name) {
      groupMap.putIfAbsent(name, () => AdminGroupDef(name: name).toMap());
    }

    // 1. Endpoints with @Admin
    for (final ep in router.endpoints) {
      final a = ep.admin;
      if (a == null || a.hidden) continue;
      ensureGroup(a.group);
      items.add({
        'id': 'ep:${ep.name}',
        'kind': 'endpoint',
        'name': ep.name,
        'pattern': ep.pattern,
        'methods': ep.methods,
        'group': a.group,
        'label': a.label.isNotEmpty ? a.label : ep.name,
        'view': a.view,
        'description': a.description.isNotEmpty ? a.description : ep.docSummary,
        'ability': a.ability,
        'icon': a.icon,
        'order': a.order,
        'confirm': a.confirm,
        'confirmMessage': a.confirmMessage,
        'columns': a.columns,
        'sampleHeaders': a.sampleHeaders,
        'submitLabel': a.submitLabel,
        'exportCsv': a.exportCsv,
        'doc': a.doc,
        'params': ep.params
            .map((p) => {
                  'name': p.name,
                  'type': p.type,
                  'default': p.defaultExpr,
                  ...?a.fields[p.name],
                })
            .toList(),
      });
    }

    // 2. RPC functions with @Admin
    for (final fn in rpcRegistry.all.values) {
      final a = fn.admin;
      if (a == null || a.hidden) continue;
      ensureGroup(a.group);
      items.add({
        'id': 'rpc:${fn.name}',
        'kind': 'rpc',
        'name': fn.name,
        'group': a.group,
        'label': a.label.isNotEmpty ? a.label : fn.name,
        'view': a.view,
        'description': a.description.isNotEmpty ? a.description : fn.docSummary,
        'ability': a.ability,
        'icon': a.icon,
        'order': a.order,
        'confirm': a.confirm,
        'confirmMessage': a.confirmMessage,
        'columns': a.columns,
        'sampleHeaders': a.sampleHeaders,
        'submitLabel': a.submitLabel,
        'exportCsv': a.exportCsv,
        'doc': a.doc,
        'params': fn.params
            .map((p) => {
                  'name': p.name,
                  'type': p.type,
                  'default': p.defaultExpr,
                  ...?a.fields[p.name],
                })
            .toList(),
      });
    }

    // 3. Programmatic AdminRegistry items
    for (final reg in AdminRegistry.items.values) {
      final a = reg.meta;
      if (a.hidden) continue;
      ensureGroup(a.group);
      items.add({
        'id': reg.id,
        'kind': 'registered',
        'name': reg.name,
        'group': a.group,
        'label': a.label.isNotEmpty ? a.label : reg.name,
        'view': a.view,
        'description': a.description,
        'ability': a.ability,
        'icon': a.icon,
        'order': a.order,
        'confirm': a.confirm,
        'confirmMessage': a.confirmMessage,
        'columns': a.columns,
        'sampleHeaders': a.sampleHeaders,
        'submitLabel': a.submitLabel,
        'exportCsv': a.exportCsv,
        'doc': a.doc,
        'params': reg.params
            .map((p) => {
                  'name': p.name,
                  'type': p.type,
                  'default': p.defaultExpr,
                  ...?a.fields[p.name],
                })
            .toList(),
      });
    }

    items.sort((a, b) => (a['order'] as int).compareTo(b['order'] as int));
    final groups = groupMap.values.toList()
      ..sort((a, b) => (a['order'] as int).compareTo(b['order'] as int));

    return {'groups': groups, 'items': items};
  }

  Future<LynResponse> _handleApi(String action, LynRequest request) async {
    switch (action) {
      case 'schema':
        final disc = discover();
        return LynResponse.json({
          'ok': true,
          'title': title,
          'prefix': prefix,
          'studioUrl': studioUrl,
          'user': Auth.user() ?? Session.get(sessionKey),
          'groups': disc['groups'],
          'items': disc['items'],
          'canManageRbac': true,
        });
      case 'invoke':
        return _apiInvoke(request);
      case 'export':
        return _apiExport(request);
      case 'rbac':
        return LynResponse.json({
          'ok': true,
          'permissions': Permissions.defined.values.map((p) => p.toMap()).toList(),
          'roles': Permissions.listRoles(),
          'groups': Permissions.listUserGroups(),
        });
      case 'rbac/permissions':
        return _apiRbacPermissions(request);
      case 'rbac/roles':
        return _apiRbacRoles(request);
      case 'rbac/groups':
        return _apiRbacGroups(request);
      case 'rbac/inspect':
        final body = request.method == 'POST' ? request.jsonMap() : request.query;
        final target = body['user'] ?? body['userId'] ?? body['id'] ?? '';
        return LynResponse.json({'ok': true, 'inspection': Permissions.inspectUser(target)});
      default:
        return LynResponse.json({'ok': false, 'error': 'Unknown Admin API "$action"'}, status: 404);
    }
  }

  Future<LynResponse> _apiInvoke(LynRequest request) async {
    final body = request.jsonMap();
    final id = body['id']?.toString() ?? '';
    final args = body['args'] is Map
        ? Map<String, dynamic>.from(body['args'] as Map)
        : <String, dynamic>{};

    // Parse CSV text into rows when provided for `import` views
    if (body['csv'] is String && (body['csv'] as String).trim().isNotEmpty) {
      args['rows'] = parseCsv(body['csv'] as String);
      args['csv'] = body['csv'];
    }

    try {
      // Programmatic registered handler
      final reg = AdminRegistry.items[id];
      if (reg != null) {
        if (reg.meta.ability.isNotEmpty && !_hasAbility(reg.meta.ability)) {
          return LynResponse.json({'ok': false, 'error': 'Forbidden'}, status: 403);
        }
        final res = await reg.handler(args, request);
        return LynResponse.json({'ok': true, 'data': res});
      }

      // RPC handler
      if (id.startsWith('rpc:')) {
        final fnName = id.substring(4);
        final fn = rpcRegistry.lookup(fnName);
        if (fn == null) {
          return LynResponse.json({'ok': false, 'error': 'RPC "$fnName" not found'}, status: 404);
        }
        if (fn.admin != null && fn.admin!.ability.isNotEmpty && !_hasAbility(fn.admin!.ability)) {
          return LynResponse.json({'ok': false, 'error': 'Forbidden'}, status: 403);
        }
        final rpcArgs = Map<String, dynamic>.from(args);
        if (body['csv'] is String && (body['csv'] as String).trim().isNotEmpty) {
          final paramNames = fn.params.map((p) => p.name).toSet();
          if (!paramNames.contains('csv')) rpcArgs.remove('csv');
          if (!paramNames.contains('rows') && paramNames.contains('csv')) {
            rpcArgs.remove('rows');
          }
        }
        final bound = ServerRegistry.bindAndCoerceArgs(fn.params, rpcArgs);
        final res = await fn.handler(bound.$1, bound.$2, request);
        return LynResponse.json({'ok': true, 'data': res});
      }

      // Endpoint handler
      if (id.startsWith('ep:')) {
        final epName = id.substring(3);
        final ep = router.endpoints.where((e) => e.name == epName).firstOrNull;
        if (ep == null) {
          return LynResponse.json({'ok': false, 'error': 'Endpoint "$epName" not found'}, status: 404);
        }
        if (ep.admin != null && ep.admin!.ability.isNotEmpty && !_hasAbility(ep.admin!.ability)) {
          return LynResponse.json({'ok': false, 'error': 'Forbidden'}, status: 403);
        }
        final subReq = LynRequest(
          method: ep.methods.first,
          rawUri: ep.pattern,
          headers: {'content-type': 'application/json', ...request.headers},
          rawBody: utf8.encode(jsonEncode(args)),
          remoteAddr: request.remoteAddr,
        );
        final res = await ep.handler(subReq);
        if (res is LynResponse) {
          return LynResponse.json({'ok': res.status < 400, 'data': jsonDecode(res.body)});
        }
        return LynResponse.json({'ok': true, 'data': res});
      }

      return LynResponse.json({'ok': false, 'error': 'Admin item "$id" not found'}, status: 404);
    } on ValidationError catch (e) {
      return LynResponse.json({'ok': false, 'error': e.message, 'errors': e.errors}, status: 422);
    } on RpcError catch (e) {
      return LynResponse.json({'ok': false, 'error': e.message}, status: e.status);
    } catch (e) {
      return LynResponse.json({'ok': false, 'error': e.toString()}, status: 500);
    }
  }

  Future<LynResponse> _apiExport(LynRequest request) async {
    final res = await _apiInvoke(request);
    if (res.status >= 400) return res;
    final decoded = jsonDecode(res.body) as Map<String, dynamic>;
    final data = decoded['data'];
    final rows = data is List
        ? data
        : (data is Map && data['rows'] is List ? data['rows'] as List : const []);
    final csv = toCsv(rows);
    return LynResponse(
      status: 200,
      headers: {
        'Content-Type': 'text/csv; charset=utf-8',
        'Content-Disposition': 'attachment; filename="export.csv"',
      },
      body: csv,
    );
  }

  LynResponse _apiRbacPermissions(LynRequest request) {
    final body = request.jsonMap();
    final key = body['key']?.toString() ?? '';
    Permissions.define(
      key,
      label: body['label']?.toString() ?? '',
      category: body['category']?.toString() ?? '',
      description: body['description']?.toString() ?? '',
      source: 'admin',
    );
    return LynResponse.json({
      'ok': true,
      'permissions': Permissions.defined.values.map((p) => p.toMap()).toList(),
    });
  }

  LynResponse _apiRbacRoles(LynRequest request) {
    final body = request.jsonMap();
    final op = (body['op'] ?? body['action'] ?? 'create').toString().toLowerCase();
    if (op == 'delete') {
      Permissions.deleteRole((body['id'] as num).toInt());
    } else if (op == 'permissions' || op == 'update') {
      final id = (body['id'] as num).toInt();
      final perms = (body['permissions'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      Permissions.setRolePermissions(id, perms);
    } else {
      final perms = (body['permissions'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      final name = body['name']?.toString() ?? '';
      final rawSlug = body['slug']?.toString() ?? '';
      final slug = rawSlug.trim().isNotEmpty ? rawSlug : Permissions.normalizeSlug(name);
      Permissions.createRole(
        slug,
        name,
        description: body['description']?.toString() ?? '',
        permissions: perms,
      );
    }
    return LynResponse.json({
      'ok': true,
      'roles': Permissions.listRoles(),
    });
  }

  LynResponse _apiRbacGroups(LynRequest request) {
    final body = request.jsonMap();
    final op = (body['op'] ?? body['action'] ?? 'create').toString().toLowerCase();
    switch (op) {
      case 'delete':
        Permissions.deleteUserGroup((body['id'] as num).toInt());
      case 'assign_role':
        Permissions.assignRoleToGroup((body['groupId'] as num).toInt(), (body['roleId'] as num).toInt());
      case 'remove_role':
        Permissions.removeRoleFromGroup((body['groupId'] as num).toInt(), (body['roleId'] as num).toInt());
      case 'add_member':
        Permissions.addUserToGroup((body['groupId'] as num).toInt(), body['userId']);
      case 'remove_member':
        Permissions.removeUserFromGroup((body['groupId'] as num).toInt(), body['userId']);
      case 'assign_user_role':
        Permissions.assignRoleToUser(body['userId'], (body['roleId'] as num).toInt());
      default:
        final name = body['name']?.toString() ?? '';
        final rawSlug = body['slug']?.toString() ?? '';
        final slug = rawSlug.trim().isNotEmpty ? rawSlug : Permissions.normalizeSlug(name);
        Permissions.createUserGroup(
          slug,
          name,
          description: body['description']?.toString() ?? '',
        );
    }
    return LynResponse.json({
      'ok': true,
      'groups': Permissions.listUserGroups(),
    });
  }

  bool _hasAbility(String ab) {
    final sess = Session.get(sessionKey);
    if (sess is Map && sess['isSuperAdmin'] == true) return true;
    return Auth.can(ab) || Permissions.allowed(ab);
  }

  LynResponse? _hostError(LynRequest request) {
    if (allowedHosts.isEmpty && (Env.get(hostsEnv)?.trim().isEmpty ?? true)) return null;
    final allowed = <String>{
      ...allowedHosts.map((e) => e.trim().toLowerCase()),
      ...(Env.get(hostsEnv) ?? '').split(',').map((e) => e.trim().toLowerCase()).where((e) => e.isNotEmpty),
    };
    final raw = request.header('host')?.trim().toLowerCase() ?? '';
    if (raw.isEmpty) return null;
    final colon = raw.indexOf(':');
    final host = colon > 0 && !raw.startsWith('[') ? raw.substring(0, colon) : raw;
    if (!allowed.contains(host)) {
      return LynResponse.json({'ok': false, 'error': 'Admin host "$host" not allowed'}, status: 403);
    }
    return null;
  }

  static LynResponse _withAdminSecurityHeaders(LynResponse res) => res
      .withHeaderIfAbsent('Cache-Control', 'no-store')
      .withHeaderIfAbsent('X-Content-Type-Options', 'nosniff')
      .withHeaderIfAbsent('X-Frame-Options', 'DENY')
      .withHeaderIfAbsent('Referrer-Policy', 'no-referrer');

  /// RFC 4180 CSV parser for `import` admin views.
  static List<Map<String, String>> parseCsv(String csv) {
    final lines = const LineSplitter().convert(csv.trim());
    if (lines.isEmpty) return const [];
    final headers = _splitCsvLine(lines.first);
    final rows = <Map<String, String>>[];
    for (var i = 1; i < lines.length; i++) {
      if (lines[i].trim().isEmpty) continue;
      final vals = _splitCsvLine(lines[i]);
      final row = <String, String>{};
      for (var c = 0; c < headers.length; c++) {
        row[headers[c]] = c < vals.length ? vals[c] : '';
      }
      rows.add(row);
    }
    return rows;
  }

  static List<String> _splitCsvLine(String line) {
    final out = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (inQuotes) {
        if (ch == '"' && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else if (ch == '"') {
          inQuotes = false;
        } else {
          buf.write(ch);
        }
      } else {
        if (ch == '"') {
          inQuotes = true;
        } else if (ch == ',') {
          out.add(buf.toString().trim());
          buf.clear();
        } else {
          buf.write(ch);
        }
      }
    }
    out.add(buf.toString().trim());
    return out;
  }

  static String toCsv(List<dynamic> rows) {
    if (rows.isEmpty) return '';
    final first = rows.first;
    if (first is! Map) return rows.map((r) => r.toString()).join('\n');
    final cols = first.keys.map((k) => k.toString()).toList();
    String esc(dynamic v) {
      final s = (v ?? '').toString();
      if (s.contains(',') || s.contains('"') || s.contains('\n')) {
        return '"${s.replaceAll('"', '""')}"';
      }
      return s;
    }
    final sb = StringBuffer()..writeln(cols.map(esc).join(','));
    for (final r in rows) {
      if (r is Map) sb.writeln(cols.map((c) => esc(r[c])).join(','));
    }
    return sb.toString();
  }

  String _renderAdminHtml() => _loadResource('admin.html')
      .replaceAll('__LYN_ADMIN_PREFIX__', prefix)
      .replaceAll('__LYN_ADMIN_TITLE__', title);

  String _renderLoginHtml(LynRequest request) {
    final devQuick = (!Env.isProduction() && allowLoopbackDev && request.isLocal())
        ? 'true'
        : 'false';
    return _loadResource('login.html')
        .replaceAll('__LYN_ADMIN_PREFIX__', prefix)
        .replaceAll('__LYN_ADMIN_TITLE__', title)
        .replaceAll('__LYN_DEV_QUICK__', devQuick);
  }

  static String _loadResource(String fileName) {
    for (final candidate in [
      '${Directory.current.path}/lib/src/admin/resources/$fileName',
      '${File.fromUri(Platform.script).parent.parent.path}/lib/src/admin/resources/$fileName',
    ]) {
      final f = File(candidate);
      if (f.existsSync()) return f.readAsStringSync();
    }
    return '<!doctype html><html><head><title>Lyn Admin</title></head><body><h1>Lyn Dart Admin</h1></body></html>';
  }
}
