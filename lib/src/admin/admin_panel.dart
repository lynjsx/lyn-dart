/// The Admin Console (`/_lyn/admin`): the app's administration, in development and in production.
///
/// The page is the same file in every Lyn port (`dev/ui/`); this answers its API, whose shapes and guards are those of
/// docs/studio-api.md in lyn-php. Without a rule of the app (`guard`, `ability`, `authenticate`) or `LYN_ADMIN_PASSWORD`,
/// it is only for whoever sits at this computer ([LocalVisitor]), and for the administrators of its `users` table; in
/// production it doesn't start without one. Who may come in still needs each item's own guards.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show InternetAddress, Platform;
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
import '../dev/mask.dart';
import '../dev/port_info.dart';
import '../dev/profiler.dart';
import '../dev/studio.dart';
import '../http/json_body.dart';
import '../http/local_visitor.dart';
import '../http/request.dart';
import '../http/response.dart';
import '../http/router.dart';
import '../runtime/argument_types.dart';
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

/// Whether the app has accounts can't be told, or who somebody is, so nobody gets in until its database answers. For a page of
/// the console this is a 403 with the reason. What the driver said is in the log only.
class _AccountsUnreachable extends RpcError {
  const _AccountsUnreachable()
      : super("The database can't be reached, so Lyn can't check who may use this console. The server's terminal or log has the details.", 503);

  /// What [read] finds of the accounts. "No such table" is an answer; an error isn't.
  static T check<T>(T Function() read) {
    try {
      return read();
    } on _AccountsUnreachable {
      rethrow;
    } catch (e, st) {
      ErrorLog.report('Admin Console, looking for its accounts', e, st);
      throw const _AccountsUnreachable();
    }
  }
}

/// A request to the console, and who makes it.
class _Visit {
  final AdminPanel panel;
  final LynRequest request;
  _Visit(this.panel, this.request);

  /// Who signed in to the console. Null when nobody did, or what they signed in with doesn't hold any more.
  late final Map<String, dynamic>? admin = panel._sessionUser(this);

  /// ... or else to the app.
  Map<String, dynamic>? get user => admin ?? AdminPanel._mapOf(Auth.user());

  /// At this computer, in the console that asks nobody to sign in.
  late final bool open = panel._opensLocally && !panel._needsLogin && LocalVisitor.isLocal(request.remoteAddress, request.headers);

  /// May do everything the console has: who owns the computer, the password of `LYN_ADMIN_PASSWORD`, or an administrator's
  /// account where the role is all that is asked.
  bool get isOwner =>
      open || (admin != null && (admin!['id'] == AdminPanel._envId || admin!['isSuperAdmin'] == true || panel._asksForAdministrator));

  /// Throws [_AccountsUnreachable] when that can't be told, and doesn't ask again in this request.
  bool can(String? ability) {
    if (isOwner) return true;
    if (ability == null) return user != null;
    if (_isUnreachable) throw const _AccountsUnreachable();
    try {
      return _AccountsUnreachable.check(() =>
          Auth.can(ability) ||
          Permissions.allowed(ability) ||
          admin != null && (Auth.can(ability, const [], admin) || Permissions.allowed(ability, user: admin)));
    } on _AccountsUnreachable {
      _isUnreachable = true;
      rethrow;
    }
  }

  bool _isUnreachable = false;

  bool get mayManageAll => isOwner || AdminPanel._isAdministrator(user) || can('*') || can('admin');
}

class AdminPanel {
  /// Lets somebody without full access manage roles and groups, within the permissions they hold.
  static const String rbacAbility = 'admin.rbac';
  static const String defaultPrefix = '/_lyn/admin';
  static const String headerName = 'X-Lyn-Admin';
  static const String sessionKey = '_lyn_admin_auth';
  static const String hostsEnv = 'LYN_ADMIN_HOSTS';

  /// What an account's `role` must be, when nothing but the `users` table says who is an administrator.
  static const List<String> adminRoles = ['admin', 'super', 'superadmin', 'super_admin', 'owner'];

  static const String _envId = 'env-admin';
  static const String _markKey = '_lyn_admin_mark';
  static const String _identityKey = '_lyn_admin_identity';
  static const String _quick = 'quick:';

  final String prefix;
  final String title;
  final LynRouter router;
  final ServerRegistry rpcRegistry;
  final AdminGuard? guard;
  final String? ability;
  final AdminAuthenticator? authenticate;
  final bool builtInLogin;

  /// Whether to sign in is needed at this computer too. By default when there is something to sign in with.
  final bool? requireLogin;

  /// Shows endpoints and functions that look like an administrator's ([AdminItem.looksLikeAdmin]) without `@Admin`.
  final bool autoDiscover;

  /// Shows every endpoint and public function.
  final bool includeAll;
  final bool allowLoopbackDev;
  final List<String> allowedHosts;
  final String? Function()? studioUrl;

  /// Whether the app runs in development, for the quick sign-in and the host names.
  final bool Function() isDevelopment;

  /// The accounts of the quick sign-in, instead of those of the `users` table.
  final List<Map<String, dynamic>>? Function()? devAccounts;

  AdminPanel({
    required this.router,
    required this.rpcRegistry,
    String prefix = defaultPrefix,
    this.title = 'Lyn Admin',
    this.guard,
    String? ability,
    this.authenticate,
    this.builtInLogin = true,
    this.requireLogin,
    this.autoDiscover = true,
    this.includeAll = false,
    this.allowLoopbackDev = false,
    this.allowedHosts = const [],
    this.studioUrl,
    this.isDevelopment = _never,
    this.devAccounts,
  })  : prefix = _normalizePrefix(prefix),
        ability = ability == null || ability.isEmpty ? null : ability {
    // H-02: Fail-closed in production without an explicit authentication/authorization mechanism
    if (Env.isProduction() && !_hasExplicitAccess) {
      throw StateError(
        'Admin Console cannot be enabled in production without guard, ability, authenticate, or LYN_ADMIN_PASSWORD* (H-02)',
      );
    }
  }

  static bool _never() => false;

  /// The console's rule for `@Admin` functions and endpoints called from elsewhere.
  AdminAccess get access => AdminAccess(
        console: (request) => _hostError(request)?.status ?? _notLocalError(request)?.status ?? _accessError(_Visit(this, request), true)?.status,
        hasAbility: (request, ability) => _Visit(this, request).can(ability),
        session: (request) {
          if (request.isCrossSite() || _hostError(request) != null || _notLocalError(request) != null) return null;
          final visit = _Visit(this, request);
          return visit.admin != null && _accessError(visit, true) == null ? visit.can : null;
        },
      );

  static String _normalizePrefix(String raw) {
    final clean = '/${raw.replaceAll(RegExp(r'^/+|/+$'), '')}';
    return clean == '/' ? defaultPrefix : clean;
  }

  static String? _env(String key) {
    final value = Env.get(key)?.trim() ?? '';
    return value.isEmpty ? null : value;
  }

  static bool hasEnvCredentials() => _env('LYN_ADMIN_PASSWORD_HASH') != null || _env('LYN_ADMIN_PASSWORD') != null;

  bool handles(String path) => path == prefix || path.startsWith('$prefix/');

  // ---- What is set, and what that asks for ----

  bool get _hasOwnRule => guard != null || ability != null || authenticate != null;
  bool get _hasExplicitAccess => _hasOwnRule || hasEnvCredentials();
  bool get _inDevelopment => !Env.isProduction() && (allowLoopbackDev || isDevelopment());

  /// Nothing says who may come in, so whoever is at this computer may.
  bool get _opensLocally => allowLoopbackDev && !_hasExplicitAccess && !Env.isProduction();

  /// Throws when the database can't be reached: whether to sign in is needed isn't known then, so nobody comes in.
  static bool get _hasUsersTable => Db.hasConnection && _AccountsUnreachable.check(() => Schema.hasTable('users'));

  /// `Auth.configure(credentialsResolver: ...)` finds the accounts, for an app that has some to find.
  bool get _asksResolver => Auth.canAttempt && (ability != null || _hasUsersTable);
  bool get _hasBackend {
    try {
      return authenticate != null || hasEnvCredentials() || _asksResolver || _hasUsersTable;
    } on _AccountsUnreachable {
      return false; // (in a console that somebody got into without them)
    }
  }

  bool get _needsLogin => requireLogin ?? (_hasExplicitAccess || _hasUsersTable);

  /// Any account of the app could sign in here, so it asks for an administrator's.
  bool get _asksForAdministrator => !_hasExplicitAccess && _hasUsersTable;

  static bool _isAdministrator(Map<dynamic, dynamic>? user) => adminRoles.contains('${user?['role'] ?? ''}'.trim().toLowerCase());

  static Map<String, dynamic>? _mapOf(dynamic user) => user is Map ? Map<String, dynamic>.from(user) : null;

  /// What the page may know of an account.
  static Map<String, dynamic>? _shown(Map<String, dynamic>? user) => user == null
      ? null
      : {
          'id': user['id'] is int ? jsonCell(user['id']) : user['id']?.toString(),
          'name': (user['name'] ?? user['username'] ?? user['email'])?.toString(),
          'email': user['email']?.toString(),
          'role': user['role']?.toString(),
        };

  // ---- Requests ----

  Future<LynResponse> handle(LynRequest request) async {
    final answer = await _answer(request);
    return answer
        .withHeaderIfAbsent('Cache-Control', 'no-store')
        .withHeaderIfAbsent('X-Content-Type-Options', 'nosniff')
        .withHeaderIfAbsent('X-Frame-Options', 'DENY')
        .withHeaderIfAbsent('Content-Security-Policy', "frame-ancestors 'none'")
        .withHeaderIfAbsent('Cross-Origin-Resource-Policy', 'same-origin')
        .withHeaderIfAbsent('Referrer-Policy', 'no-referrer');
  }

  static LynResponse _refused(String error, [int status = 403, Map<String, String> headers = const {}]) =>
      LynResponse.json({'ok': false, 'error': Mask.message(error)}, status: status, headers: headers);

  static LynResponse? _only(LynRequest request, List<String> methods) =>
      methods.contains(request.method) ? null : _refused('Method Not Allowed', 405, {'Allow': methods.join(', ')});

  Future<LynResponse> _answer(LynRequest request) => _guarded(request, () => _route(request));

  /// What went wrong, for the developer's own computer; others hear only that something did, as everywhere.
  static String _detail(LynRequest request, Object error) =>
      !Env.isProduction() && LocalVisitor.isLocal(request.remoteAddress, request.headers) ? Mask.error(error) : 'Internal Server Error';

  Future<LynResponse> _route(LynRequest request) async {
    final refused = _hostError(request) ?? _notLocalError(request);
    if (refused != null) return refused;
    final sub = request.path.substring(prefix.length);
    final isApi = sub.startsWith('/api/');
    final visit = _Visit(this, request);
    const read = ['GET', 'HEAD'];

    if (!isApi) {
      try {
        if (sub == '/login') return _only(request, read) ?? _signInPage(visit);
        final denied = _accessError(visit, false);
        if (denied != null) return denied;
      } on _AccountsUnreachable catch (e) {
        return _forbidden(e.message);
      }
      if (sub.isEmpty || sub == '/') return _only(request, read) ?? LynResponse.html(Resources.page('dev/ui/admin.html', _places));
      return LynResponse.text('Not Found', status: 404);
    }
    if (const {'/api/login', '/api/logout', '/api/dev-login'}.contains(sub)) {
      return _callError(request) ??
          _only(request, const ['POST']) ??
          await switch (sub) {
            '/api/login' => _login(visit),
            '/api/dev-login' => _devLogin(visit),
            _ => _logout(),
          };
    }
    return _accessError(visit, true) ?? _callError(request) ?? await _api(sub.substring(5), visit);
  }

  LynResponse _forbidden(String reason) =>
      LynResponse.html(Resources.page('dev/ui/admin-forbidden.html', {..._places, '__REASON__': _html.convert(reason)}), status: 403);

  /// Where the accounts are those of the `users` table, it doesn't open while that can't be read: nobody could sign in.
  LynResponse _signInPage(_Visit visit) {
    if (!_hasExplicitAccess && requireLogin != false) _hasUsersTable;
    return LynResponse.html(_loginPage(visit));
  }

  static Future<LynResponse> _guarded(LynRequest request, FutureOr<LynResponse> Function() act) async {
    try {
      return await act();
    } on RpcError catch (e) {
      return _refused(e.message, e.status, e.responseHeaders);
    } on ArgumentError catch (e) {
      return _refused('${e.message}', 422);
    } catch (e, st) {
      ErrorLog.report('Admin Console', e, st);
      return _refused(_detail(request, e), 500);
    }
  }

  /// DNS rebinding: a page on attacker.example points its own name at 127.0.0.1, and its requests then come from this
  /// computer and are same-origin. While the app is developed a password doesn't change that; on a server that asks who
  /// comes in, any name will do unless there is a list.
  LynResponse? _hostError(LynRequest request) {
    final allowed = {
      for (final h in [...allowedHosts, ...?Env.get(hostsEnv)?.split(','), ...?Platform.environment[hostsEnv]?.split(',')]) LocalVisitor.hostName(h),
    }..remove(null);
    final local = !_hasOwnRule && (!hasEnvCredentials() || _inDevelopment);
    final raw = request.header('host') ?? '';
    if ((!local && allowed.isEmpty) || raw.trim().isEmpty) return null; // (every browser sends one)
    final name = LocalVisitor.hostName(raw);
    if (name != null) {
      if (allowed.contains(name)) return null;
      if (local && (LocalVisitor.isLocalHost(raw) || InternetAddress.tryParse(name) != null)) return null;
    }
    final shown = name ?? raw.trim();
    return _refused("Lyn Admin does not answer to Host '$shown'. Add $hostsEnv=$shown to .env, or pass allowedHosts to app.admin().");
  }

  LynResponse? _notLocalError(LynRequest request) => !_opensLocally || LocalVisitor.isLocal(request.remoteAddress, request.headers)
      ? null
      : _refused('Lyn Admin is restricted to localhost in dev mode unless an ability, authenticator, or guard is configured'
          '${LocalVisitor.reason(request.headers)}');

  /// A call of the console's own page: with a header that another site can't add without asking first, which it may never.
  static LynResponse? _callError(LynRequest request) {
    if (request.header(headerName) != '1') return _refused('Missing $headerName header');
    final site = (request.header('sec-fetch-site') ?? '').trim().toLowerCase();
    if (!const {'', 'same-origin', 'none'}.contains(site) || !LynStudio.isOwnOrigin(request)) return _refused('Cross-site requests to Lyn Admin are not allowed');
    return null;
  }

  LynResponse? _accessError(_Visit visit, bool isApi) {
    LynResponse forbidden(String reason) => isApi ? _refused('Forbidden') : _forbidden(reason);
    LynResponse signIn() => isApi
        ? _refused('Unauthenticated', 401)
        : builtInLogin
            ? _signInPage(visit)
            : LynResponse.redirect('/login', status: 302);

    if (guard != null) {
      // Only true lets a request in, and not whatever the guard found
      final Object? answer;
      try {
        answer = guard!(visit.request);
      } on RpcError {
        rethrow; // (what it says to the visitor)
      } catch (e, st) {
        // (it may ask a database that is down)
        ErrorLog.report('Admin Console, its guard', e, st);
        const reason = "The app's guard for this console failed, so nobody gets in. The server's terminal or log has the details.";
        return isApi ? _refused(reason, 503) : _forbidden(reason);
      }
      return answer == true ? null : forbidden('Your request was rejected by the configured admin guard.');
    }
    if (ability != null) {
      if (visit.user == null) return signIn();
      return visit.can(ability) ? null : forbidden("Signed-in account lacks the required '$ability' permission.");
    }
    if (_needsLogin) return visit.admin == null ? signIn() : null;
    return visit.open ? null : forbidden('Nothing says who may use this console: see the guide "The Admin Console".');
  }

  // ---- Sign-in ----

  static LynResponse _tooMany(int seconds) =>
      _refused('Too many login attempts. Try again in ${seconds}s.', 429, {'Retry-After': '$seconds'});

  Future<LynResponse> _login(_Visit visit) async {
    final request = visit.request;
    final from = request.clientNetwork;
    final byAddress = RateLimiter.hit('admin:login:$from', maxAttempts: 10, decaySeconds: 60);
    if (!byAddress.allowed) return _tooMany(byAddress.retryAfterSeconds);

    final body = JsonBody.of(request);
    final identity = body.text(body.has('email') ? 'email' : 'username').trim();
    final password = body.text('password');
    if (identity.isEmpty || password.isEmpty) return _refused('Email/username and password are required.', 422);

    // Per account too, or many addresses could guess one password between them. An address that has signed in to the
    // account isn't held up by the others, so they can't lock its owner out
    final account = sha256Hex(identity.toLowerCase());
    final byAccount = 'admin:login:account:$account', known = 'admin:login:known:$account:$from';
    if (RateLimiter.waitFor(known, max: 1) == 0) {
      final result = RateLimiter.hit(byAccount, maxAttempts: 20, decaySeconds: 300);
      if (!result.allowed) return _tooMany(result.retryAfterSeconds);
    }

    Map<String, dynamic>? user;
    if (authenticate != null) {
      user = await authenticate!(identity, password, request);
      if (user != null) user = {...user, 'username': identity};
    } else if (hasEnvCredentials()) {
      user = _envUser(identity, password);
    } else if (_asksResolver || _hasUsersTable) {
      user = _findAccount(identity);
      final hash = _hashOf(user);
      if (hash.isEmpty) {
        Auth.verifyDummyPassword(password); // (as slow as a wrong password: the time doesn't tell which accounts exist)
        user = null;
      } else if (!Auth.verifyPassword(password, hash)) {
        user = null;
      }
    } else {
      return _refused('No authentication backend configured. Connect a database with a users table, set LYN_ADMIN_PASSWORD, or pass '
          'authenticate: to app.admin().', 400);
    }
    if (user == null) return _refused('Invalid email/username or password.', 401);

    if (_asksForAdministrator && !_isAdministrator(user)) {
      return _refused("This account isn't an administrator's (a `role` of ${adminRoles.join(', ')}). To let others in, pass ability: to app.admin().");
    }
    final safe = _signIn(user, identity, quick: false);
    if (ability != null && !_Visit(this, request).can(ability)) {
      Auth.logout();
      return _refused("Account does not have the required '$ability' permission.");
    }
    // (the address's count stays: signing in to an account of one's own must not buy more guesses at another)
    RateLimiter.clear(byAccount);
    RateLimiter.hit(known, maxAttempts: 1, decaySeconds: 30 * 86400);
    return LynResponse.json({'ok': true, 'user': _shown(safe)});
  }

  static String get _envName => _env('LYN_ADMIN_EMAIL') ?? _env('LYN_ADMIN_USER') ?? 'admin';

  static Map<String, dynamic>? _envUser(String identity, String password) {
    final hash = _env('LYN_ADMIN_PASSWORD_HASH');
    final right = hash != null ? Auth.verifyPassword(password, hash) : timingSafeEquals(password, _env('LYN_ADMIN_PASSWORD')!);
    return timingSafeEquals(identity.toLowerCase(), _envName.toLowerCase()) && right
        ? {'id': _envId, 'name': _envName, 'email': _envName, 'role': 'admin'}
        : null;
  }

  /// The account with this email or user name, with its password's hash.
  Map<String, dynamic>? _findAccount(String identity) => _AccountsUnreachable.check(() => _lookUp(identity));

  Map<String, dynamic>? _lookUp(String identity) {
    if (_asksResolver) return _mapOf(Auth.lookup({'email': identity, 'username': identity}));
    final columns = Schema.columns('users').map((c) => '${c['name']}').toSet();
    for (final (column, value) in [('email', identity.toLowerCase()), ('email', identity), ('username', identity)]) {
      final row = columns.contains(column) ? Db.table('users').where(column, value).first() : null;
      if (row != null) return row;
    }
    return null;
  }

  static String _hashOf(Map<String, dynamic>? user) => '${user?['password_hash'] ?? user?['password'] ?? ''}';

  /// Starts the session of [user]. Without an authenticator it holds a mark of what the account was, to end with it.
  Map<String, dynamic> _signIn(Map<String, dynamic> user, String identity, {required bool quick}) {
    final safe = {...user}
      ..remove('password')
      ..remove('password_hash');
    // An account of the app is signed in to the app as well
    safe['id'] != _envId && authenticate == null ? Auth.login(safe) : Session.regenerate();
    Session.set(sessionKey, safe);
    Session.set(_identityKey, identity);
    authenticate == null ? Session.set(_markKey, quick ? '$_quick${_markOf(safe, identity) ?? ''}' : _markOf(safe, identity)) : Session.remove(_markKey);
    return safe;
  }

  Map<String, dynamic>? _sessionUser(_Visit visit) {
    final user = _mapOf(Session.get(sessionKey));
    if (user == null) return null;
    final mark = Session.get(_markKey);
    final identity = '${Session.get(_identityKey) ?? ''}';
    // (without a mark: an authenticator's, or from before there were marks)
    final holds = mark is! String
        ? authenticate != null
        : mark.startsWith(_quick)
            ? _quickSignInWorks(visit.request) && timingSafeEquals(mark, '$_quick${_markOf(user, identity) ?? ''}')
            : authenticate == null && timingSafeEquals(mark, _markOf(user, identity, mark) ?? '');
    if (holds) return user;
    // The password, the name in .env or the role is another one now, or a quick sign-in is used from elsewhere
    for (final key in const [sessionKey, _markKey, _identityKey]) {
      Session.remove(key);
    }
    if (mark is String && '${_mapOf(Auth.user())?['id']}' == '${user['id']}') Auth.actingAs(null);
    return null;
  }

  /// Tells whether an account still is what it was: its password, its role. Null when it is gone, or no administrator's.
  String? _markOf(Map<String, dynamic> user, String identity, [String? mark]) {
    if (user['id'] == _envId) return hasEnvCredentials() ? _envMark(mark?.split(':').first ?? randomHex(8)) : null;
    if (hasEnvCredentials()) return null; // (set since: that is what signs in now)
    final account = _asksResolver
        ? _findAccount(identity)
        : _hasUsersTable
            ? _AccountsUnreachable.check(() => Db.table('users').where('id', user['id']).first())
            : null;
    if (account == null || '${account['id']}' != '${user['id']}' || (_asksForAdministrator && !_isAdministrator(account))) return null;
    return sha256Hex('lyn-admin|${_hashOf(account)}|${account['role'] ?? ''}').substring(0, 32);
  }

  static final Map<String, String> _envMarks = {};

  /// Tells one set of LYN_ADMIN_* from another. Salted and slow, for LYN_ADMIN_PASSWORD may be the password itself: whoever
  /// reads the stored sessions must not be able to guess it quickly.
  static String _envMark(String salt) {
    final password = _env('LYN_ADMIN_PASSWORD_HASH') ?? _env('LYN_ADMIN_PASSWORD') ?? '';
    final key = sha256Hex('$salt|$_envName|$password');
    if (_envMarks.length > 100) _envMarks.clear();
    return _envMarks[key] ??=
        '$salt:${base64UrlEncodeNoPad(pbkdf2HmacSha256(utf8.encode('$_envName|$password'), utf8.encode(salt), 20000, 32))}';
  }

  LynResponse _logout() {
    Session.remove(sessionKey);
    Auth.logout();
    return LynResponse.json({'ok': true});
  }

  /// The developer at this computer, while nothing else says who may come in.
  bool _isDeveloper(LynRequest request) =>
      _opensLocally && isDevelopment() && LocalVisitor.isLocal(request.remoteAddress, request.headers);

  /// It asks for no password, so it is for a request to a name of this computer. An allowed name may be a tunnel's.
  bool _quickSignInWorks(LynRequest request) => _isDeveloper(request) && _asksForThisComputer(request);

  static bool _asksForThisComputer(LynRequest request) {
    final host = (request.header('host') ?? '').trim();
    return host.isEmpty || LocalVisitor.isLocalHost(host);
  }

  List<Map<String, dynamic>> _quickAccounts(LynRequest request) {
    if (!_quickSignInWorks(request)) return const [];
    try {
      final all = devAccounts?.call() ?? (_hasUsersTable ? Db.table('users').orderBy('id').limit(1000).get() : const <Map<String, dynamic>>[]);
      return all.where(_isAdministrator).take(50).toList();
    } catch (_) {
      return const []; // (a table without ids, a database that went away: the sign-in page still opens)
    }
  }

  LynResponse _devLogin(_Visit visit) {
    if (!_quickSignInWorks(visit.request)) return _refused('Quick admin picker is only available on localhost in development');
    final id = JsonBody.of(visit.request).id();
    if (id == null) return _refused('Specify an admin account id', 422);
    if (devAccounts?.call() == null) _hasUsersTable; // (throws while it can't be read)
    final picked = _quickAccounts(visit.request).where((a) => '${a['id']}' == '$id').firstOrNull;
    if (picked == null) return _refused('Admin account not found or does not have an admin role');
    return LynResponse.json({'ok': true, 'user': _shown(_signIn(picked, '${picked['email'] ?? picked['username'] ?? ''}', quick: true))});
  }

  // ---- What it shows ----

  List<AdminItem> get _items => AdminItem.all(router, rpcRegistry, autoDiscover: autoDiscover, includeAll: includeAll);

  /// The groups, and the items marked `@Admin`, found by their name or registered with [AdminRegistry], that [user] may use.
  Map<String, dynamic> discover([ConsoleUser? user]) {
    final items = [
      for (final i in _items)
        if (user == null || i.needs.every(user)) i.toMap(),
    ];
    int by(Map<String, dynamic> a, Map<String, dynamic> b, String name) {
      final order = (a['order'] as int).compareTo(b['order'] as int);
      if (order != 0) return order;
      final names = '${a[name]}'.toLowerCase().compareTo('${b[name]}'.toLowerCase());
      return names != 0 ? names : '${a['id']}'.compareTo('${b['id']}');
    }

    items.sort((a, b) => by(a, b, 'title'));

    final registered = {for (final g in AdminRegistry.groups.values) g.name.toLowerCase(): g};
    final found = <String, Map<String, dynamic>>{};
    for (final item in items) {
      final key = '${item['group']}'.toLowerCase();
      final known = registered[key];
      final order = item['groupOrder'] as int?;
      final group = found[key] ??= {
        'name': known?.label ?? item['group'],
        'slug': AdminItem.slug(known?.name ?? '${item['group']}'),
        'icon': known?.icon ?? '',
        'order': known?.order ?? order ?? item['order'],
        'description': known?.description ?? '',
        'count': 0,
        'types': <String, int>{},
      };
      if (known == null && order != null && order < (group['order'] as int)) group['order'] = order;
      group['count'] = (group['count'] as int) + 1;
      (group['types'] as Map<String, int>).update('${item['type']}', (n) => n + 1, ifAbsent: () => 1);
    }
    final groups = found.values.toList()..sort((a, b) => by(a, b, 'name'));
    // Two groups never share a tab, and none takes the place of the console's own: "R&D" and "R D", or two names without a
    // Latin letter, would come to the same slug
    final taken = {'overview', 'rbac', 'docs'};
    for (final group in groups) {
      final base = group['slug'] as String;
      for (var n = 2; !taken.add(group['slug'] as String); n++) {
        group['slug'] = '$base-$n';
      }
    }
    for (final item in items) {
      item['groupSlug'] = found['${item['group']}'.toLowerCase()]!['slug'];
    }
    return {'groups': groups, 'items': items};
  }

  FutureOr<LynResponse> _api(String action, _Visit visit) {
    final request = visit.request;
    LynResponse read(Map<String, dynamic> Function() answer) => _only(request, const ['GET', 'HEAD']) ?? LynResponse.json(jsonSafe(answer()));
    LynResponse change(Map<String, dynamic> Function(JsonBody body, _RbacAccess access) save, Map<String, dynamic> Function(JsonBody body, _RbacAccess access) delete) {
      final refused = _only(request, const ['POST', 'DELETE']);
      if (refused != null) return refused;
      final access = _rbacAccess(visit);
      final body = JsonBody.of(request);
      if (request.method == 'POST') return LynResponse.json(save(body, access));
      return LynResponse.json(delete(request.body.trim().isEmpty ? JsonBody(request.query) : body, access));
    }

    return switch (action) {
      'schema' => read(() => _schema(visit)),
      'docs' => read(() => {'ok': true, ...PortInfo.adminDocs()}),
      'invoke' => _only(request, const ['POST']) ?? _invoke(visit).then((r) => LynResponse.json(jsonSafe(r), status: r['status'] as int)),
      'export' => _only(request, const ['POST']) ?? _export(visit),
      'rbac' => read(() => _rbac(_rbacAccess(visit))),
      'rbac/inspect' => read(() => _inspect(_rbacAccess(visit), request.query)),
      'rbac/permissions' => change(_savePermission, _deletePermission),
      'rbac/roles' => change(_saveRole, _deleteRole),
      'rbac/groups' => change(_saveGroup, _deleteGroup),
      _ => _refused('Unknown admin endpoint', 404),
    };
  }

  Map<String, dynamic> _schema(_Visit visit) {
    // Who got in without the accounts sees the console also while the database is down: without what only that knows
    T known<T>(T Function() read, T unknown) {
      try {
        return read();
      } on _AccountsUnreachable {
        return unknown; // (it is in the log)
      } catch (e, st) {
        ErrorLog.report('Admin Console, its overview', e, st);
        return unknown;
      }
    }

    final found = discover((ability) => known(() => visit.can(ability), false));
    final items = found['items'] as List<Map<String, dynamic>>;
    final byType = <String, int>{};
    for (final i in items) {
      byType.update(i['type'] as String, (n) => n + 1, ifAbsent: () => 1);
    }
    int kind(String kind) => items.where((i) => i['kind'] == kind).length;
    final manages = known(() => visit.mayManageAll || visit.can(rbacAbility), false);
    return {
      'ok': true,
      'title': title,
      'prefix': prefix,
      'framework': PortInfo.framework(),
      'features': PortInfo.adminFeatures,
      'text': PortInfo.adminText,
      'rpcPath': '/_lyn/rpc',
      'studioUrl': studioUrl?.call(),
      'mode': _hasExplicitAccess ? 'guarded' : 'dev-loopback',
      'loggedIn': visit.user != null,
      'loginAvailable': guard == null && _hasBackend,
      'user': _shown(visit.user),
      'rbacSummary': {
        'permissions': manages ? known(() => Permissions.catalog().length, 0) : 0,
        'roles': manages ? known(() => Permissions.listRoles().length, 0) : 0,
        'groups': manages ? known(() => Permissions.listUserGroups().length, 0) : 0,
      },
      'counts': {
        'total': items.length,
        'groups': (found['groups'] as List).length,
        'endpoints': kind('endpoint'),
        'rpcs': kind('rpc'),
        'adminRpcs': kind('admin_rpc'),
        'byType': byType,
      },
      ...found,
    };
  }

  /// Runs an item with its own guards, which ask for the console's user.
  Future<Map<String, dynamic>> _invoke(_Visit visit) async {
    final request = visit.request;
    final body = JsonBody.of(request);
    final id = body.text('id');
    if (id.isEmpty) throw const RpcError('Missing id', 400);
    final given = body['args'] ?? const <String, dynamic>{};
    if (given is! Map && !(given is List && given.isEmpty)) throw const RpcError('"args" must be an object', 422);
    final args = given is Map ? Map<String, dynamic>.from(given) : <String, dynamic>{};
    final csv = body.text('csv').trim().isEmpty ? null : body.text('csv');

    final item = _items.where((i) => i.id == id).firstOrNull;
    if (item == null) throw RpcError('Unknown admin item "$id"', 404);
    if (item.meta.ability.isNotEmpty && !visit.can(item.meta.ability)) throw const RpcError('Forbidden', 403);

    // A CSV file arrives as the parameters `rows` and `csv`, whichever the function has. Registered items get both
    if (csv != null) {
      final names = item.params.map((p) => p.name).toSet();
      if (item.discovery == 'registered' || names.contains('rows')) args['rows'] = parseCsv(csv);
      if (item.discovery == 'registered' || names.contains('csv')) args['csv'] = csv;
    }

    final watch = Stopwatch()..start();
    double ms() => double.parse((watch.elapsedMicroseconds / 1000).toStringAsFixed(2));
    Map<String, dynamic> done(Object? result) => {'ok': true, 'status': 200, 'result': result, 'durationMs': ms()};
    Map<String, dynamic> refuse(int status, String error, [Object? data]) {
      final errors = data is Map ? data['errors'] : null;
      return {
        'ok': false,
        'status': status,
        'error': Mask.message(error),
        if (errors != null) 'errors': errors,
        if (data != null) 'data': data,
        'durationMs': ms(),
      };
    }

    try {
      if (item.discovery == 'registered') {
        final entry = AdminRegistry.items[item.name]!;
        for (final p in entry.params) {
          if (args[p.name] != null) {
            args[p.name] = ArgumentTypes.convert(p.name, p.type, args[p.name]);
          } else if (p.isRequired) {
            throw ValidationError({p.name: ['${AdminItem.humanize(p.name)} is required']});
          }
        }
        return done(await entry.handler(args, request));
      }
      if (item.endpoint == null) {
        final res = await rpcRegistry.invokeForConsole(item.name, args, request, visit.can);
        return res['ok'] == true ? done(res['result']) : refuse(res['status'] as int, '${res['error']}', res['data']);
      }
      final res = await _callEndpoint(item.endpoint!, args, visit);
      Object? data = res.body;
      try {
        data = jsonDecode(res.body);
      } on FormatException {
        // An answer in another format is shown as text
      }
      return res.status < 400
          ? done(data)
          : refuse(res.status, data is Map && data['error'] != null ? '${data['error']}' : 'HTTP ${res.status}', data is Map ? data : null);
    } on ValidationError catch (e) {
      return refuse(422, e.message, {'errors': e.errors});
    } on RpcError catch (e) {
      return refuse(e.status, e.message, e.data);
    } on HttpException catch (e) {
      return refuse(e.status, e.message);
    } catch (e, st) {
      Profiler.noteError(e);
      ErrorLog.report('Admin item $id', e, st);
      return refuse(500, _detail(request, e));
    }
  }

  Future<LynResponse> _callEndpoint(EndpointRoute ep, Map<String, dynamic> args, _Visit visit) {
    final inPath = {for (final n in ep.paramNames) n: '${args.remove(n) ?? ''}'};
    final request = visit.request;
    return router.dispatchEndpoint(
      RouteMatch(ep, inPath),
      LynRequest(
        method: ep.methods.contains('GET') ? 'GET' : ep.methods.first,
        rawUri: ep.paramNames.fold(ep.pattern, (path, n) => path.replaceFirst('{$n}', Uri.encodeComponent(inPath[n]!))),
        headers: {...request.headers, 'content-type': 'application/json'},
        cookies: request.cookies,
        rawBody: utf8.encode(jsonEncode(args)),
        remoteAddr: request.remoteAddress,
        isSecure: request.isSecure,
      ),
      console: visit.can,
    );
  }

  Future<LynResponse> _export(_Visit visit) async {
    final answer = await _invoke(visit);
    if (answer['ok'] != true) return LynResponse.json(jsonSafe(answer), status: answer['status'] as int);
    final data = jsonDecode(LynResponse.json(jsonSafe(answer['result'])).body);
    final rows = data is Map ? ['items', 'rows', 'data'].map((k) => data[k]).whereType<List<dynamic>>().firstOrNull : data;
    return LynResponse(
      status: 200,
      headers: const {
        'Content-Type': 'text/csv; charset=utf-8',
        'Content-Disposition': 'attachment; filename="export.csv"',
      },
      body: toCsv(rows is List ? rows : const []),
    );
  }

  // ---- Access control ----

  /// Getting into the console isn't enough: whoever answers tickets there could make themselves an administrator.
  _RbacAccess _rbacAccess(_Visit visit) {
    final full = visit.mayManageAll;
    if (!full && !visit.can(rbacAbility)) {
      throw const RpcError("Access Control is for administrators and accounts with the permission '$rbacAbility'", 403);
    }
    return _RbacAccess(full, visit.can);
  }

  static Map<String, dynamic> _roleView(Map<String, dynamic> role, List<Map<String, dynamic>> groups) {
    final ids = [for (final g in groups) if ((g['role_ids'] as List).contains(role['id'])) g['id']];
    final permissions = role['permissions'] as List;
    return {
      'id': role['id'],
      'slug': '${role['slug']}',
      'name': '${role['name']}',
      'description': '${role['description'] ?? ''}',
      'isSystem': false,
      'permissions': permissions,
      'permissionCount': permissions.length,
      'groupIds': ids,
      'groupCount': ids.length,
    };
  }

  static Map<String, dynamic> _groupView(Map<String, dynamic> group, List<Map<String, dynamic>> roles) {
    final own = roles.where((r) => (group['role_ids'] as List).contains(r['id'])).toList();
    final members = group['members'] as List;
    return {
      'id': group['id'],
      'slug': '${group['slug']}',
      'name': '${group['name']}',
      'description': '${group['description'] ?? ''}',
      'roleIds': [for (final r in own) r['id']],
      'roles': [
        for (final r in own)
          {'id': r['id'], 'slug': '${r['slug']}', 'name': '${r['name']}', 'permissionCount': (r['permissions'] as List).length},
      ],
      'memberIds': members,
      'memberCount': members.length,
      'effectivePermissions': Permissions.normalizeList([for (final r in own) ...(r['permissions'] as List).cast<String>()]),
    };
  }

  Map<String, dynamic> _rbac(_RbacAccess _) {
    final roles = Permissions.listRoles(), groups = Permissions.listUserGroups();
    return {
      'ok': true,
      'dbAvailable': Db.hasConnection,
      'permissions': [for (final p in Permissions.catalog()) p.toMap()],
      'roles': [for (final r in roles) _roleView(r, groups)],
      'groups': [for (final g in groups) _groupView(g, roles)],
      'users': [
        for (final u in _accounts())
          {'id': '${u['id']}', 'name': '${u['name'] ?? u['email'] ?? '#${u['id']}'}', 'email': '${u['email'] ?? ''}', 'role': '${u['role'] ?? ''}'},
      ],
    };
  }

  /// Accounts of the app's `users` table: the first 200, or the one with [id], whole.
  static List<Map<String, dynamic>> _accounts([Object? id]) {
    if (!_hasUsersTable) return const [];
    final columns = Schema.columns('users');
    final has = {for (final c in columns) '${c['name']}'};
    if (!has.contains('id')) return const [];
    if (id != null) {
      // (compared as what the column holds: some databases refuse a text there, and MySQL reads "7x" as 7)
      final number = '${columns.firstWhere((c) => c['name'] == 'id')['type']}'.toLowerCase().contains(RegExp('int|serial'));
      final value = number ? int.tryParse('$id') : id;
      return value == null ? const [] : Db.table('users').where('id', value).limit(1).get();
    }
    return Db.table('users').select(const ['id', 'name', 'email', 'role'].where(has.contains).toList()).orderBy('id').limit(200).get();
  }

  static Map<String, dynamic> _inspect(_RbacAccess _, Map<String, dynamic> query) {
    final id = '${query['userId'] ?? ''}'.trim();
    if (id.isEmpty) throw const RpcError('Missing userId', 400);
    final account = _accounts(id).firstOrNull;
    final found = Permissions.inspectUser(account ?? {'id': id});
    if (account == null && (_hasUsersTable || ((found['roles'] as List).isEmpty && (found['groups'] as List).isEmpty))) {
      throw RpcError('There is no user with the id "$id"', 404);
    }
    final check = '${query['check'] ?? ''}'.trim();
    return {
      'ok': true,
      // (no more of the row, which may hold secrets)
      'user': account == null ? {'id': id} : _shown(account),
      'groups': found['groups'],
      'roles': [
        for (final r in found['roles'] as List)
          {for (final k in const ['id', 'slug', 'name', 'sources', 'permissions']) k: (r as Map)[k]},
      ],
      'permissions': found['permissions'],
      if (check.isNotEmpty) 'check': {'key': check, 'allowed': Permissions.allowed(check, user: account ?? {'id': id})},
    };
  }

  static int _idToDelete(JsonBody body) => body.rowId() ?? (throw const RpcError('Missing id', 400));

  /// The name and the slug to save: the given ones, or a slug of the name, which no other role or group has.
  static (String, String?) _named(JsonBody body, int? id, List<Map<String, dynamic>> all, String what) {
    if (id != null && !all.any((o) => o['id'] == id)) throw ArgumentError('${what == 'role' ? 'Role' : 'User group'} #$id not found.');
    final name = body.text('name').trim();
    if (name.isEmpty) throw ArgumentError('A name is required');
    final given = body.text('slug').trim();
    if (given.isEmpty && id != null) return (name, null);
    var slug = Permissions.normalizeSlug(given.isEmpty ? name : given);
    if (slug.isEmpty) slug = '$what-${sha256Hex(name).substring(0, 8)}'; // (a name without Latin letters)
    if (all.any((o) => o['slug'] == slug && o['id'] != id)) throw ArgumentError('There is a $what "$slug" already');
    return (name, slug);
  }

  static Map<String, dynamic> _savePermission(JsonBody body, _RbacAccess _) => {
        'ok': true,
        'permission': Permissions.saveCustom(
          body.text('key'),
          label: body.text('label'),
          category: body.text('category'),
          description: body.text('description'),
        ).toMap(),
      };

  static Map<String, dynamic> _deletePermission(JsonBody body, _RbacAccess access) {
    final key = body.text('key').trim();
    if (key.isEmpty) throw const RpcError('Missing key', 400);
    access.permissions([key]);
    return {'ok': true, 'deleted': Permissions.deleteCustom(key)};
  }

  // (What is asked and what is changed belong together: else a role could get a permission between the two.)

  static Map<String, dynamic> _saveRole(JsonBody body, _RbacAccess access) {
    final id = body.rowId();
    final permissions = body.has('permissions') ? body.texts('permissions') : null;
    return Permissions.atomically(() {
      if (id != null) access.role(id);
      access.permissions(permissions ?? const []);
      final (name, slug) = _named(body, id, Permissions.listRoles(), 'role');
      final role = id == null
          ? Permissions.createRole(slug!, name, description: body.text('description'), permissions: permissions ?? const [])
          : Permissions.updateRole(id,
              name: name, slug: slug, description: body.has('description') ? body.text('description') : null, permissions: permissions);
      return {'ok': true, 'role': _roleView(role, Permissions.listUserGroups())};
    });
  }

  static Map<String, dynamic> _deleteRole(JsonBody body, _RbacAccess access) {
    final id = _idToDelete(body);
    return Permissions.atomically(() {
      access.role(id);
      return {'ok': true, 'deleted': Permissions.deleteRole(id)};
    });
  }

  static Map<String, dynamic> _saveGroup(JsonBody body, _RbacAccess access) {
    final given = body.rowId();
    final roles = body.has('roleIds') ? body.rowIds('roleIds') : null;
    final members = body.has('memberIds') ? body.texts('memberIds') : null;
    final description = body.has('description') ? body.text('description') : null;
    return Permissions.atomically(() {
      if (given != null) access.group(given);
      roles?.forEach(access.role);
      final (name, slug) = _named(body, given, Permissions.listUserGroups(), 'group');
      Permissions.requireRoles(roles ?? const []);
      final id = given ?? Permissions.createUserGroup(slug!, name, description: description ?? '')['id'] as int;
      if (given != null) Permissions.updateUserGroup(id, name: name, slug: slug, description: description);
      if (roles != null) Permissions.setGroupRoles(id, roles);
      if (members != null) Permissions.setGroupMembers(id, members);
      return {'ok': true, 'group': _groupView(Permissions.listUserGroups().firstWhere((g) => g['id'] == id), Permissions.listRoles())};
    });
  }

  static Map<String, dynamic> _deleteGroup(JsonBody body, _RbacAccess access) {
    final id = _idToDelete(body);
    return Permissions.atomically(() {
      access.group(id);
      return {'ok': true, 'deleted': Permissions.deleteUserGroup(id)};
    });
  }

  // ---- CSV ----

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
      if (RegExp(r'^\s*[=+\-@]').hasMatch(s) && num.tryParse(s) == null) s = "'$s";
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

  // ---- Pages ----

  static const _html = HtmlEscape(HtmlEscapeMode(escapeLtGt: true, escapeQuot: true, escapeApos: true));

  /// JSON inside a script: nothing in it can end the script, or be read as markup.
  static String _scriptJson(Object? value) => jsonEncode(value)
      .replaceAllMapped(RegExp("[<>&'\u2028\u2029]"), (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase().padLeft(4, '0')}');

  Map<String, String> get _places => {
        '__BASE_JSON__': _scriptJson(prefix),
        '__ADMIN_TITLE__': _html.convert(title),
        '__ADMIN_PREFIX__': _html.convert(prefix),
      };

  String _loginPage(_Visit visit) => Resources.page('dev/ui/admin-login.html', {
        ..._places,
        '__LOGIN_JSON__': _scriptJson({
          'studioUrl': studioUrl?.call(),
          'devAccounts': [
            for (final a in _quickAccounts(visit.request))
              {'id': '${a['id']}', for (final k in const ['name', 'email', 'role']) k: a[k]?.toString()},
          ],
          // The developer, at a name such as myapp.test
          if (_isDeveloper(visit.request) && !_asksForThisComputer(visit.request) && _hasBackend) 'openAtLocalhost': true,
        }),
      });
}
