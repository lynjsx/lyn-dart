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
import '../auth/auth.dart';
import '../auth/permissions.dart';
import '../auth/rate_limiter.dart';
import '../auth/session.dart';
import '../config/env.dart';
import '../core/crypto.dart';
import '../core/error_log.dart';
import '../core/errors.dart';
import '../core/resources.dart';
import '../db/db.dart';
import '../db/schema.dart';
import '../dev/profiler.dart';
import '../http/request.dart';
import '../http/response.dart';
import '../http/router.dart';
import '../runtime/server_registry.dart';
import 'admin_access.dart';
import 'admin_items.dart';
import 'admin_registry.dart';

typedef AdminGuard = bool Function(LynRequest request);
typedef AdminAuthenticator = FutureOr<Map<String, dynamic>?> Function(
  String username,
  String password,
  LynRequest request,
);

/// Changes of roles and groups by somebody who hasn't full access: within the permissions they hold.
class _RbacAccess {
  final bool full;
  final bool Function(String permission) holds;
  const _RbacAccess(this.full, this.holds);

  void permissions(Iterable<String> keys) {
    if (full) return;
    final missing = {for (final k in keys) ...Permissions.splitKeys(k)}.where((k) => !holds(k)).toList();
    if (missing.isNotEmpty) throw RpcError("You can only hand out or change permissions that you hold. You don't hold: ${missing.join(', ')}", 403);
  }

  void role(int id) => permissions(Permissions.rolePermissions(id));

  /// Who joins a group gets its roles.
  void group(int id) {
    for (final g in Permissions.listUserGroups().where((g) => g['id'] == id)) {
      (g['role_ids'] as List<int>).forEach(role);
    }
  }
}

class AdminPanel {
  /// Lets somebody without full access manage roles and groups, within the permissions they hold.
  static const String rbacAbility = 'admin.rbac';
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
      return _withAdminSecurityHeaders(_canSignIn(request)
          ? LynResponse.html(_loginPage(request))
          : LynResponse.html(_forbidden('Sign in to the app with an account that may use this console, then come back.'), status: 403));
    }

    if (sub == '/api/login' || sub == '/api/dev-login' || sub == '/api/logout') {
      final callErr = _requireAdminCall(request);
      if (callErr != null) return _withAdminSecurityHeaders(callErr);
      // V-10: these all change server state — never on a safe method.
      if (request.method != 'POST') {
        return _withAdminSecurityHeaders(LynResponse.json(
                {'ok': false, 'error': 'Method Not Allowed'}, status: 405)
            .withHeader('Allow', 'POST'));
      }
      if (sub == '/api/login') return _withAdminSecurityHeaders(await _apiLogin(request));
      if (sub == '/api/dev-login') return _withAdminSecurityHeaders(_apiDevLogin(request));
      return _withAdminSecurityHeaders(_apiLogout());
    }

    // Check access for main console & APIs
    final accessErr = _checkAccess(request, isApi);
    if (accessErr != null) return _withAdminSecurityHeaders(accessErr);

    if (sub.isEmpty || sub == '/') {
      return _withAdminSecurityHeaders(LynResponse.html(_page()));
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
          : LynResponse.html(_forbidden('This request is not allowed to use the console.'), status: 403);
    }

    final adminSession = Session.get(sessionKey);
    final user = Auth.user() ?? (adminSession is Map ? Map<String, dynamic>.from(adminSession) : null);

    if (ability != null && ability!.isNotEmpty) {
      if (_hasAbility(ability!)) return null;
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
    return LynResponse.html(
      _forbidden(authenticated ? 'This account may not use the console.' : 'Sign in to the app first, with an account that may use this console.'),
      status: 403,
    );
  }

  Future<LynResponse> _apiLogin(LynRequest request) async {
    if (request.method != 'POST') {
      return LynResponse.json({'ok': false, 'error': 'POST required'}, status: 405);
    }
    // Rate-limit admin login attempts (H-14)
    try {
      RateLimiter.enforce('admin:login:${request.clientNetwork}', max: 10, perSeconds: 60);
    } on RpcError catch (e) {
      return LynResponse.json({'ok': false, 'error': e.message}, status: 429);
    }

    final body = request.jsonMap();
    final username = (body['username'] ?? body['email'] ?? '').toString().trim();
    final password = (body['password'] ?? '').toString();
    // From however many addresses: guesses at one account
    try {
      RateLimiter.enforce('admin:login:account:${username.toLowerCase()}', max: 30, perSeconds: 900);
    } on RpcError catch (e) {
      return LynResponse.json({'ok': false, 'error': e.message}, status: 429);
    }

    if (authenticate != null) {
      final user = await authenticate!(username, password, request);
      if (user != null) {
        Session.regenerate();
        Session.set(sessionKey, {...user, 'username': username});
        return LynResponse.json({'ok': true, 'user': user});
      }
      return LynResponse.json({'ok': false, 'error': 'Invalid credentials'}, status: 401);
    }

    if (_signsInWithApp && !hasEnvCredentials()) {
      return Auth.attempt({'email': username, 'username': username, 'password': password})
          ? LynResponse.json({'ok': true})
          : LynResponse.json({'ok': false, 'error': 'Invalid credentials'}, status: 401);
    }

    final envHash = Env.get('LYN_ADMIN_PASSWORD_HASH')?.trim();
    final envPlain = Env.get('LYN_ADMIN_PASSWORD')?.trim();
    final customUser = Env.get('LYN_ADMIN_USER')?.trim();
    final envUser = customUser ?? 'admin';
    // V-10: when an operator sets a non-guessable LYN_ADMIN_USER, an empty
    // username must NOT bypass the username check. (With the default 'admin'
    // user — already guessable — an empty username stays allowed for
    // back-compat.)
    final userOk = (customUser == null || customUser.isEmpty)
        ? (username.isEmpty || timingSafeEquals(username, envUser))
        : timingSafeEquals(username, envUser);

    bool ok = false;
    if (envHash != null && envHash.isNotEmpty) {
      final passOk = Auth.verifyPassword(password, envHash);
      ok = userOk && passOk;
    } else if (envPlain != null && envPlain.isNotEmpty) {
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
    if (!_devLoginAllowed(request)) {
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

  /// The groups, and the items marked `@Admin` or registered with [AdminRegistry], that [user] may use.
  Map<String, dynamic> discover([ConsoleUser? user]) {
    final items = [
      for (final i in AdminItem.all(router, rpcRegistry))
        if (user == null || i.needs.every(user)) i.toMap(),
    ]..sort((a, b) => (a['order'] as int).compareTo(b['order'] as int));
    final names = {...AdminRegistry.groups.keys, for (final i in items) i['group'] as String};
    final groups = [
      for (final name in names)
        {
          ...(AdminRegistry.groups[name] ?? AdminGroupDef(name: name)).toMap(),
          'slug': AdminItem.slug(name),
          'count': items.where((i) => i['group'] == name).length,
        },
    ]..sort((a, b) => (a['order'] as int).compareTo(b['order'] as int));
    return {'groups': groups.where((g) => g['count'] != 0).toList(), 'items': items};
  }

  Future<LynResponse> _handleApi(String action, LynRequest request) async {
    try {
      switch (action) {
        case 'schema':
          return LynResponse.json(_schema(request));
        case 'invoke':
          return await _apiInvoke(request);
        case 'export':
          return await _apiExport(request);
        case 'rbac':
          _rbacAccess(request);
          return LynResponse.json({
            'ok': true,
            'stored': Db.hasConnection,
            'permissions': _permissionObjects(),
            'roles': Permissions.listRoles(),
            'groups': Permissions.listUserGroups(),
            'users': _accounts(),
          });
        case 'rbac/permissions':
          return _apiRbacPermissions(request);
        case 'rbac/roles':
          return _apiRbacRoles(request);
        case 'rbac/groups':
          return _apiRbacGroups(request);
        case 'rbac/inspect':
          return _apiRbacInspect(request);
        default:
          return LynResponse.json({'ok': false, 'error': 'Unknown Admin API "$action"'}, status: 404);
      }
    } on ArgumentError catch (e) {
      return LynResponse.json({'ok': false, 'error': '${e.message}'}, status: 422);
    } on RpcError catch (e) {
      return LynResponse.json({'ok': false, 'error': e.message}, status: e.status);
    }
  }

  Map<String, dynamic> _schema(LynRequest request) {
    final found = discover(_consoleUser(request));
    final mayManage = _hasFullAccess(request) || _hasAbility(rbacAbility);
    final items = found['items'] as List<Map<String, dynamic>>;
    final byType = <String, int>{};
    for (final i in items) {
      byType.update(i['type'] as String, (n) => n + 1, ifAbsent: () => 1);
    }
    final session = Session.get(sessionKey);
    final user = session is Map ? session : Auth.user();
    return {
      'ok': true,
      'title': title,
      'prefix': prefix,
      'framework': 'lyn-dart',
      'studioUrl': studioUrl,
      'user': user is Map ? {for (final k in const ['id', 'name', 'username', 'email', 'role']) if (user[k] != null) k: user[k]} : null,
      'loggedIn': user != null,
      'loginAvailable': _canSignIn(request),
      'open': _isOpenHere(request),
      'counts': {
        'total': items.length,
        'groups': (found['groups'] as List).length,
        'endpoints': items.where((i) => i['kind'] == 'endpoint').length,
        'functions': items.where((i) => i['kind'] != 'endpoint').length,
        'byType': byType,
      },
      'rbacSummary': {'roles': mayManage ? Permissions.listRoles().length : 0},
      'groups': found['groups'],
      'items': items,
      'canManageRbac': mayManage,
    };
  }

  Future<LynResponse> _apiInvoke(LynRequest request) async {
    final (status, answer) = await _invoke(request);
    return LynResponse.json(answer, status: status);
  }

  /// Runs an item with its own guards, which ask for the console's user.
  Future<(int, Map<String, dynamic>)> _invoke(LynRequest request) async {
    final body = request.jsonMap();
    final id = body['id']?.toString() ?? '';
    final args = body['args'] is Map ? Map<String, dynamic>.from(body['args'] as Map) : <String, dynamic>{};
    final csv = body['csv'] is String && (body['csv'] as String).trim().isNotEmpty ? body['csv'] as String : null;
    (int, Map<String, dynamic>) refuse(int status, String error, [Object? errors]) =>
        (status, {'ok': false, 'status': status, 'error': error, if (errors != null) 'errors': errors});

    final item = AdminItem.all(router, rpcRegistry).where((i) => i.id == id).firstOrNull;
    if (item == null) return refuse(404, 'Admin item "$id" not found');
    final may = _consoleUser(request);
    if (item.meta.ability.isNotEmpty && !may(item.meta.ability)) return refuse(403, 'Forbidden');

    // A CSV file arrives as the parameters `rows` and `csv`, whichever the function has. Registered items get both
    if (csv != null) {
      final names = item.params.map((p) => p.name).toSet();
      if (item.kind == 'registered' || names.contains('rows')) args['rows'] = parseCsv(csv);
      if (item.kind == 'registered' || names.contains('csv')) args['csv'] = csv;
    }

    try {
      if (item.kind == 'registered') {
        return (200, <String, dynamic>{'ok': true, 'data': await AdminRegistry.items[id]!.handler(args, request)});
      }
      if (item.kind == 'rpc') {
        final res = await rpcRegistry.invokeForConsole(item.name, args, request, may);
        if (res['ok'] == true) return (200, <String, dynamic>{'ok': true, 'data': res['result']});
        final data = res['data'];
        return refuse(res['status'] as int, '${res['error']}', data is Map ? data['errors'] : null);
      }
      final ep = item.endpoint!;
      final method = ep.methods.contains('GET') ? 'GET' : ep.methods.first;
      final inPath = {for (final n in ep.paramNames) n: '${args.remove(n) ?? ''}'};
      final res = await router.dispatchEndpoint(
        RouteMatch(ep, inPath),
        LynRequest(
          method: method,
          rawUri: ep.paramNames.fold(ep.pattern, (path, n) => path.replaceFirst('{$n}', Uri.encodeComponent(inPath[n]!))),
          headers: {...request.headers, 'content-type': 'application/json'},
          cookies: request.cookies,
          rawBody: utf8.encode(jsonEncode(args)),
          remoteAddr: request.remoteAddr,
          isSecure: request.isSecure,
        ),
        console: may,
      );
      Object? data = res.body;
      try {
        data = jsonDecode(res.body);
      } on FormatException {
        // An answer in another format is shown as text
      }
      if (res.status < 400) return (200, <String, dynamic>{'ok': true, 'data': data});
      return refuse(res.status, data is Map && data['error'] != null ? '${data['error']}' : 'HTTP ${res.status}', data is Map ? data['errors'] : null);
    } on ValidationError catch (e) {
      return refuse(422, e.message, e.errors);
    } on RpcError catch (e) {
      return refuse(e.status, e.message);
    } on HttpException catch (e) {
      return refuse(e.status, e.message);
    } catch (e, st) {
      Profiler.noteError(e);
      ErrorLog.report('Admin item $id', e, st);
      return refuse(500, Env.isProduction() ? 'Internal server error' : '$e');
    }
  }

  Future<LynResponse> _apiExport(LynRequest request) async {
    final (status, answer) = await _invoke(request);
    if (status >= 400) return LynResponse.json(answer, status: status);
    final data = jsonDecode(jsonEncode(answer['data']));
    final rows = data is List ? data : (data is Map && data['rows'] is List ? data['rows'] as List : const []);
    return LynResponse(
      status: 200,
      headers: {
        'Content-Type': 'text/csv; charset=utf-8',
        'Content-Disposition': 'attachment; filename="export.csv"',
      },
      body: toCsv(rows),
    );
  }

  List<Map<String, dynamic>> _permissionObjects() => [
        for (final p in Permissions.catalog())
          {
            ...p.toMap(),
            'isCustom': p.source == Permissions.customSource,
            'definedIn': switch (p.source) {
              Permissions.customSource => 'this console',
              'programmatic' => 'Permissions.define()',
              final file => file,
            },
          },
      ];

  /// Accounts of the app's `users` table, for groups and the inspector.
  static List<Map<String, dynamic>> _accounts([dynamic id]) {
    if (!Db.hasConnection || !Schema.hasTable('users')) return const [];
    final has = Schema.columns('users').map((c) => '${c['name']}').toSet();
    if (!has.contains('id')) return const [];
    final shown = const ['id', 'name', 'email', 'role'].where(has.contains).toList();
    final query = Db.table('users').select(id == null ? shown : ['*']);
    final rows = id == null ? query.orderBy('id').limit(200).get() : query.where('id', id).limit(1).get();
    return [
      for (final r in rows)
        {
          ...r,
          'name': r['name'] ?? r['email'] ?? '#${r['id']}',
        }
          ..remove('password')
          ..remove('password_hash'),
    ];
  }

  LynResponse _apiRbacInspect(LynRequest request) {
    _rbacAccess(request);
    final body = request.method == 'POST' ? request.jsonMap() : request.query;
    final id = body['user'] ?? body['userId'] ?? body['id'] ?? '';
    if ('$id'.isEmpty) throw ArgumentError('Say which user: {"user": 7}');
    final user = _accounts(id).firstOrNull ?? {'id': id};
    final inspection = Permissions.inspectUser(user);
    final check = '${body['check'] ?? ''}'.trim();
    return LynResponse.json({
      'ok': true,
      'inspection': inspection,
      'groups': inspection['groups'],
      'roles': inspection['roles'],
      'permissions': inspection['permissions'],
      if (check.isNotEmpty) 'check': {'key': check, 'allowed': Permissions.allowed(check, user: user)},
    });
  }

  static List<String> _strings(Object? list) => [for (final e in list is List ? list : const []) '$e'];
  static List<int> _ids(Object? list) =>
      [for (final e in _strings(list)) int.tryParse(e) ?? (throw ArgumentError('"$e" is no id'))];

  static int _id(Map<String, dynamic> body, [String key = 'id']) =>
      int.tryParse('${body[key]}') ?? (throw ArgumentError('"$key" must be a number'));

  /// `create`, `update` (an `id` is given), `delete` (also as the method), or the name in `op`.
  static String _op(LynRequest request, Map<String, dynamic> body) {
    if (request.method == 'DELETE') return 'delete';
    if (request.method != 'POST') throw const RpcError('POST required', 405);
    return (body['op'] ?? body['action'] ?? (body['id'] == null ? 'create' : 'update')).toString().toLowerCase();
  }

  static String _name(Map<String, dynamic> body) {
    final name = '${body['name'] ?? ''}'.trim();
    return name.isEmpty ? throw ArgumentError('A name is required') : name;
  }

  static String _slugOf(Map<String, dynamic> body, List<Map<String, dynamic>> others, String what) {
    final given = '${body['slug'] ?? ''}'.trim();
    final slug = Permissions.normalizeSlug(given.isEmpty ? _name(body) : given);
    if (others.any((o) => o['slug'] == slug)) throw ArgumentError('There is a $what "$slug" already');
    return slug;
  }

  /// Getting into the console isn't enough: whoever answers tickets there could make themselves an administrator.
  _RbacAccess _rbacAccess(LynRequest request) {
    final full = _hasFullAccess(request);
    if (!full && !_hasAbility(rbacAbility)) {
      throw const RpcError("Access Control needs full access ('*') or the permission '$rbacAbility'", 403);
    }
    return _RbacAccess(full, _hasAbility);
  }

  bool _hasFullAccess(LynRequest request) => _isOpenHere(request) || _hasAbility('*');

  LynResponse _apiRbacPermissions(LynRequest request) {
    final access = _rbacAccess(request);
    final body = request.jsonMap();
    final key = '${body['key'] ?? ''}';
    if (_op(request, body) == 'delete') {
      access.permissions([key]);
      Permissions.deleteCustom(key);
      return LynResponse.json({'ok': true, 'permissions': _permissionObjects()});
    }
    final saved = Permissions.saveCustom(
      key,
      label: '${body['label'] ?? ''}',
      category: '${body['category'] ?? ''}',
      description: '${body['description'] ?? ''}',
    );
    return LynResponse.json({'ok': true, 'permission': saved.toMap(), 'permissions': _permissionObjects()});
  }

  LynResponse _apiRbacRoles(LynRequest request) {
    final access = _rbacAccess(request);
    final body = request.jsonMap();
    Map<String, dynamic>? role;
    final op = _op(request, body);
    if (op != 'create') access.role(_id(body));
    access.permissions(_strings(body['permissions']));
    switch (op) {
      case 'delete':
        Permissions.deleteRole(_id(body));
      case 'permissions':
        Permissions.setRolePermissions(_id(body), _strings(body['permissions']));
      case 'update':
        role = Permissions.updateRole(
          _id(body),
          name: body.containsKey('name') ? _name(body) : null,
          description: body['description']?.toString(),
          permissions: body['permissions'] is List ? _strings(body['permissions']) : null,
        );
      case 'create':
        role = Permissions.createRole(
          _slugOf(body, Permissions.listRoles(), 'role'),
          _name(body),
          description: '${body['description'] ?? ''}',
          permissions: _strings(body['permissions']),
        );
      default:
        throw ArgumentError('Unknown "op"');
    }
    return LynResponse.json({'ok': true, if (role != null) 'role': role, 'roles': Permissions.listRoles()});
  }

  LynResponse _apiRbacGroups(LynRequest request) {
    final access = _rbacAccess(request);
    final body = request.jsonMap();
    int? changed;
    void members(int group) {
      if (body['roleIds'] is List) Permissions.setGroupRoles(group, _ids(body['roleIds']));
      if (body['memberIds'] is List) Permissions.setGroupMembers(group, _strings(body['memberIds']));
      changed = group;
    }

    final op = _op(request, body);
    if (op == 'update' || op == 'delete') access.group(_id(body));
    if (body['groupId'] != null) access.group(_id(body, 'groupId'));
    if (body['roleId'] != null) access.role(_id(body, 'roleId'));
    _ids(body['roleIds']).forEach(access.role);
    switch (op) {
      case 'delete':
        Permissions.deleteUserGroup(_id(body));
      case 'assign_role':
        Permissions.assignRoleToGroup(_id(body, 'groupId'), _id(body, 'roleId'));
      case 'remove_role':
        Permissions.removeRoleFromGroup(_id(body, 'groupId'), _id(body, 'roleId'));
      case 'add_member':
        Permissions.addUserToGroup(_id(body, 'groupId'), body['userId']);
      case 'remove_member':
        Permissions.removeUserFromGroup(_id(body, 'groupId'), body['userId']);
      case 'assign_user_role':
        Permissions.assignRoleToUser(body['userId'], _id(body, 'roleId'));
      case 'update':
        Permissions.updateUserGroup(
          _id(body),
          name: body.containsKey('name') ? _name(body) : null,
          description: body['description']?.toString(),
        );
        members(_id(body));
      case 'create':
        members(Permissions.createUserGroup(
          _slugOf(body, Permissions.listUserGroups(), 'group'),
          _name(body),
          description: '${body['description'] ?? ''}',
        )['id'] as int);
      default:
        throw ArgumentError('Unknown "op"');
    }
    final groups = Permissions.listUserGroups();
    return LynResponse.json({
      'ok': true,
      if (changed != null) 'group': groups.firstWhere((g) => g['id'] == changed),
      'groups': groups,
    });
  }

  /// No password, rule or ability is set, and this is the developer's own computer.
  bool _isOpenHere(LynRequest request) =>
      allowLoopbackDev &&
      guard == null &&
      (ability == null || ability!.isEmpty) &&
      authenticate == null &&
      !hasEnvCredentials() &&
      !Env.isProduction() &&
      request.isLocal();

  bool _canSignIn(LynRequest request) =>
      guard == null && (authenticate != null || hasEnvCredentials() || _signsInWithApp || _devLoginAllowed(request));

  /// With `ability:` alone, the console's sign-in page takes the accounts of the app.
  bool get _signsInWithApp => ability != null && ability!.isNotEmpty && Auth.canAttempt;

  bool _devLoginAllowed(LynRequest request) => !Env.isProduction() && allowLoopbackDev && request.isLocal();

  ConsoleUser _consoleUser(LynRequest request) {
    final open = _isOpenHere(request);
    return (ability) => open || (ability == null ? Auth.check() || Session.get(sessionKey) is Map : _hasAbility(ability));
  }

  /// The ability of the app's user, or of who signed in to the console.
  bool _hasAbility(String ab) {
    if (Auth.can(ab) || Permissions.allowed(ab)) return true;
    final session = Session.get(sessionKey);
    if (session is! Map) return false;
    return session['isSuperAdmin'] == true || Auth.can(ab, const [], session) || Permissions.allowed(ab, user: session);
  }

  LynResponse? _hostError(LynRequest request) {
    if (allowedHosts.isEmpty && (Env.get(hostsEnv)?.trim().isEmpty ?? true)) return null;
    final allowed = <String>{
      ...allowedHosts.map((e) => e.trim().toLowerCase()),
      ...(Env.get(hostsEnv) ?? '').split(',').map((e) => e.trim().toLowerCase()).where((e) => e.isNotEmpty),
    };
    final raw = request.header('host')?.trim().toLowerCase() ?? '';
    // V-10: when hosts are restricted, a missing/empty Host must fail closed.
    if (raw.isEmpty) {
      return LynResponse.json({'ok': false, 'error': 'Admin requires a Host header'}, status: 400);
    }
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

  /// The rows of a CSV file (RFC 4180) by column name, all values as text. A value in quotes may hold commas and line breaks.
  static List<Map<String, String>> parseCsv(String csv) {
    final text = csv.startsWith('\uFEFF') ? csv.substring(1) : csv;
    final lines = <List<String>>[];
    var line = <String>[];
    var cell = StringBuffer();
    var quoted = false;
    void endCell() {
      line.add(cell.toString().trim());
      cell = StringBuffer();
    }

    void endLine() {
      endCell();
      if (line.any((c) => c.isNotEmpty)) lines.add(line);
      line = [];
    }

    for (var i = 0; i < text.length; i++) {
      final c = text[i];
      if (quoted) {
        if (c != '"') {
          cell.write(c);
        } else if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write(c);
          i++;
        } else {
          quoted = false;
        }
      } else if (c == '"') {
        quoted = true;
      } else if (c == ',') {
        endCell();
      } else if (c == '\n') {
        endLine();
      } else if (c != '\r') {
        cell.write(c);
      }
    }
    endLine();
    if (lines.isEmpty) return const [];
    final names = lines.removeAt(0);
    return [
      for (final l in lines) {for (final (i, name) in names.indexed) name: i < l.length ? l[i] : ''},
    ];
  }

  static String toCsv(List<dynamic> rows) {
    if (rows.isEmpty) return '';
    final first = rows.first;
    if (first is! Map) return rows.map((r) => r.toString()).join('\n');
    final cols = first.keys.map((k) => k.toString()).toList();
    String esc(dynamic v) {
      var s = (v ?? '').toString();
      // A cell that starts like a formula would be run by a spreadsheet
      // V-22: also neutralize a formula after a leading TAB/CR/LF, and quote
      // cells containing a bare CR — some spreadsheets treat \r as a row break,
      // starting an unquoted `=HYPERLINK(...)` formula row.
      if (RegExp(r'^[\t\r\n ]*[=+\-@]').hasMatch(s) && num.tryParse(s.trim()) == null) {
        s = "'$s";
      }
      if (s.contains(',') || s.contains('"') || s.contains('\n') || s.contains('\r')) {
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

  Map<String, String> get _places => {
        // Inside a script: no `</script>` can end it
        '__BASE_JSON__': jsonEncode(prefix).replaceAll('<', r'\u003c'),
        '__ADMIN_TITLE__': htmlEscape.convert(title),
        '__ADMIN_PREFIX__': htmlEscape.convert(prefix),
      };

  String _page() => Resources.page('admin/resources/admin.html', _places);

  String _forbidden(String reason) =>
      Resources.page('admin/resources/forbidden.html', {..._places, '__FORBIDDEN_REASON__': htmlEscape.convert(reason)});

  String _loginPage(LynRequest request) => Resources.page('admin/resources/login.html', {
        ..._places,
        '__STUDIO_LINK__': studioUrl == null ? '' : '<a class="pill" href="${htmlEscape.convert(studioUrl!)}"><span>Studio</span></a>',
        '__DEV_PICKER__': _devLoginAllowed(request)
            ? '<div class="field" style="margin-top:16px"><p class="sub">On your own computer, while developing:</p>'
                '<button type="button" class="btn" data-dev-id="dev-admin">Continue as local admin</button></div>'
            : '',
      });
}
