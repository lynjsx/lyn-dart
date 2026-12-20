/// Authentication, password hashing (PBKDF2-HMAC-SHA256 600k — H-15), purpose-bound revocable tokens (H-17, #16),
/// Gates & RBAC delegation (H-13), stateless Bearer/cookie auth, and Studio impersonation.
library;

import 'dart:async';
import 'dart:convert';
import '../config/env.dart';
import '../core/crypto.dart';
import '../http/request.dart';
import 'permissions.dart';
import 'session.dart';
import 'token_revocations.dart';

typedef AuthGate = bool Function(dynamic user, List<dynamic> args);
typedef UserResolver = dynamic Function(dynamic id);
typedef CredentialsResolver = dynamic Function(Map<String, dynamic> credentials);

class Auth {
  static const String actingAsAttribute = '_lyn_acting_as';
  static const String tokenAccess = 'lyn-access';
  static const String tokenReset = 'lyn-reset';
  static const String tokenVerify = 'lyn-verify';

  static const String _sessionUserKey = '_lyn_auth_user';
  static const String _sessionImpersonateKey = '_lyn_impersonating';
  static const String _sessionOriginalKey = '_lyn_impersonate_original';

  static int defaultPbkdf2Iterations = 600000; // OWASP 2023+ recommendation (H-15)
  static String? _configuredSecret;
  static TokenRevocationStore _revocations = MemoryTokenRevocations();
  static final Map<String, AuthGate> _gates = {};
  static CredentialsResolver? _credentialsResolver;
  static UserResolver? _userResolver;
  static final Object _statelessUserZoneKey = Object();
  static final Object _statelessTokenZoneKey = Object();
  static String? _dummyHash;

  static void configure({
    String? secret,
    int? pbkdf2Iterations,
    CredentialsResolver? credentialsResolver,
    UserResolver? userResolver,
  }) {
    if (secret != null) _configuredSecret = secret;
    if (pbkdf2Iterations != null) {
      defaultPbkdf2Iterations = pbkdf2Iterations;
      _dummyHash = null;
    }
    if (credentialsResolver != null) _credentialsResolver = credentialsResolver;
    if (userResolver != null) _userResolver = userResolver;
  }

  static void useRevocationStore(TokenRevocationStore store) {
    _revocations = store;
  }

  static String _requireSecret([String? override]) {
    final s = override ?? _configuredSecret ?? Env.get('APP_KEY');
    return Env.checkSecret(s, 'APP_KEY');
  }

  // ---- Passwords (H-15 & H-16) ----

  /// Format: `pbkdf2$sha256$<iterations>$<b64salt>$<b64dk>`
  static String hashPassword(String password, {int? iterations}) {
    final iter = iterations ?? defaultPbkdf2Iterations;
    final salt = randomBytes(16);
    final dk = pbkdf2HmacSha256(utf8.encode(password), salt, iter, 32);
    return 'pbkdf2\$sha256\$$iter\$${base64UrlEncodeNoPad(salt)}\$${base64UrlEncodeNoPad(dk)}';
  }

  /// Constant-time password verification; rejects tampered/out-of-range iterations (H-15).
  static bool verifyPassword(String password, String storedHash) {
    final parts = storedHash.split(r'$');
    if (parts.length != 5 || parts[0] != 'pbkdf2' || parts[1] != 'sha256') {
      return false;
    }
    final iter = int.tryParse(parts[2]);
    if (iter == null || iter < 1000 || iter > 2000000) return false;
    try {
      final salt = base64UrlDecodeNoPad(parts[3]);
      final expected = base64UrlDecodeNoPad(parts[4]);
      // V-21: a corrupted hash like `pbkdf2$sha256$1000$$` would decode to an
      // empty salt+key, and timingSafeEqualsBytes([], []) is true for ANY
      // password. Require sane lengths.
      if (salt.length < 8 || expected.length < 16) return false;
      final actual = pbkdf2HmacSha256(utf8.encode(password), salt, iter, expected.length);
      return timingSafeEqualsBytes(actual, expected);
    } catch (_) {
      return false;
    }
  }

  static bool needsRehash(String storedHash, {int? targetIterations}) {
    final parts = storedHash.split(r'$');
    if (parts.length != 5 || parts[0] != 'pbkdf2' || parts[1] != 'sha256') return true;
    final iter = int.tryParse(parts[2]) ?? 0;
    return iter < (targetIterations ?? defaultPbkdf2Iterations);
  }

  /// Constant-time dummy verification for unknown accounts to prevent timing enumeration (H-15, #25).
  static void verifyDummyPassword(String password) {
    _dummyHash ??= hashPassword('lyn-dummy-timing-shield-never-matches');
    verifyPassword(password, _dummyHash!);
  }

  // ---- Signed Purpose-Bound Revocable Tokens (H-03, H-17, #16) ----

  static String issueToken(
    Map<String, dynamic> payload, {
    String type = tokenAccess,
    String? audience,
    int ttlSeconds = 3600,
    String? secret,
  }) {
    final key = _requireSecret(secret);
    final nowMicros = DateTime.now().toUtc().microsecondsSinceEpoch;
    final nowSec = nowMicros ~/ 1000000;
    final claims = <String, dynamic>{
      ...payload,
      'typ': type,
      if (audience != null && audience.isNotEmpty) 'aud': audience,
      'iat': nowSec,
      'iatu': nowMicros,
      'exp': nowSec + ttlSeconds,
      'jti': randomHex(16),
    };
    final body = base64UrlEncodeNoPad(utf8.encode(jsonEncode(claims)));
    final sig = hmacSha256Base64Url(key, body);
    return '$body.$sig';
  }

  /// Verifies token signature, expiry, mandatory `typ`, optional `aud`, and revocation status.
  static Map<String, dynamic>? verifyToken(
    String token, {
    String expectedType = tokenAccess,
    String? expectedAudience,
    String? secret,
  }) {
    final dot = token.indexOf('.');
    if (dot <= 0 || dot != token.lastIndexOf('.')) return null;
    final body = token.substring(0, dot);
    final sig = token.substring(dot + 1);
    final key = _requireSecret(secret);
    final expectedSig = hmacSha256Base64Url(key, body);
    if (!timingSafeEquals(sig, expectedSig)) return null;

    try {
      final claims =
          jsonDecode(utf8.decode(base64UrlDecodeNoPad(body))) as Map<String, dynamic>;
      // Mandatory purpose check (H-17 & finding #16)
      if (claims['typ'] != expectedType) return null;
      if (expectedAudience != null && claims['aud'] != expectedAudience) {
        return null;
      }
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final exp = (claims['exp'] as num?)?.toInt() ?? 0;
      if (exp < nowSec) return null;

      // Revocation check (jti + per-user microsecond timestamp)
      final jti = claims['jti']?.toString();
      if (jti != null && _revocations.isJtiRevoked(jti)) return null;
      final sub = (claims['sub'] ?? claims['id'])?.toString();
      if (sub != null && sub.isNotEmpty) {
        final revokedBefore = _revocations.userRevokedBeforeMicros(sub);
        final iatu = (claims['iatu'] as num?)?.toInt() ??
            (((claims['iat'] as num?)?.toInt() ?? 0) * 1000000);
        if (revokedBefore != null && iatu <= revokedBefore) return null;
      }
      return claims;
    } catch (_) {
      return null;
    }
  }

  static void revokeToken(String token, {String? secret}) {
    final claims = _decodeUnverified(token);
    if (claims == null) return;
    final jti = claims['jti']?.toString();
    final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    var exp = (claims['exp'] as num?)?.toInt() ?? (nowSec + 3600);
    // V-06: clamp the stored expiry so a forged far-future `exp` can't keep a
    // revocation entry alive for decades (it is pruned once past expiry).
    final maxExp = nowSec + 30 * 24 * 3600; // 30 days
    if (exp > maxExp) exp = maxExp;
    if (exp < nowSec) exp = nowSec + 60;
    if (jti != null && jti.isNotEmpty) {
      _revocations.revokeJti(jti, exp);
    }
  }

  static void revokeUserTokens(dynamic userId) {
    final nowMicros = DateTime.now().toUtc().microsecondsSinceEpoch;
    _revocations.revokeUserBefore(userId.toString(), nowMicros);
  }

  static Map<String, dynamic>? _decodeUnverified(String token) {
    final dot = token.indexOf('.');
    if (dot <= 0) return null;
    try {
      return jsonDecode(utf8.decode(base64UrlDecodeNoPad(token.substring(0, dot))))
          as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  // ---- Stateless Request Extraction (Bearer / Cookie) ----

  /// Runs [fn] with stateless token authentication extracted from `Authorization: Bearer ...`
  /// or [cookieName]. ONLY accepts `Auth.tokenAccess` tokens (finding #16!).
  static Future<R> runWithStatelessToken<R>(
    LynRequest request,
    Future<R> Function() fn, {
    String? cookieName,
    String? audience,
  }) async {
    String? rawToken;
    final authHdr = request.header('authorization');
    if (authHdr != null && authHdr.toLowerCase().startsWith('bearer ')) {
      rawToken = authHdr.substring(7).trim();
    } else if (cookieName != null) {
      rawToken = request.cookie(cookieName);
    }

    // The user a test acts as: see AppTester.actingAs. (Only code can set an attribute, never a request from outside.)
    dynamic resolvedUser = request.attributes[actingAsAttribute];
    // V-06: only the token that actually verified may be bound into the zone.
    // Otherwise logout() would feed an unverified/forged Bearer string to
    // revokeToken(), letting an unauthenticated caller flood the revocation
    // store with forged jti/exp or revoke a victim's jti.
    String? verifiedToken;
    if (resolvedUser == null && rawToken != null && rawToken.isNotEmpty) {
      try {
        final claims = verifyToken(
          rawToken,
          expectedType: tokenAccess,
          expectedAudience: audience,
        );
        if (claims != null) {
          verifiedToken = rawToken;
          resolvedUser = _userResolver != null && claims['sub'] != null
              ? _userResolver!(claims['sub'])
              : claims;
        }
      } catch (_) {}
    }

    return runZoned(
      fn,
      zoneValues: {
        _statelessUserZoneKey: resolvedUser,
        _statelessTokenZoneKey: verifiedToken,
      },
    );
  }

  // ---- Session Login / Attempt / Logout / Impersonation ----

  /// Whether [attempt] can find accounts: `Auth.configure(credentialsResolver: ...)` was called.
  static bool get canAttempt => _credentialsResolver != null;

  static bool attempt(
    Map<String, dynamic> credentials, {
    void Function(dynamic user, String newHash)? onRehash,
  }) {
    final password = credentials['password']?.toString() ?? '';
    final candidate = _credentialsResolver?.call(credentials);
    if (candidate == null) {
      verifyDummyPassword(password); // Timing-safe dummy verify (#25)
      return false;
    }
    final hash = candidate is Map
        ? (candidate['password_hash'] ?? candidate['password'] ?? '').toString()
        : '';
    if (hash.isEmpty) {
      // V-21: an OAuth-only / passwordless account would otherwise return in
      // microseconds, revealing (by timing) which emails are SSO-only. Burn
      // the same PBKDF2 time as a normal failed verify.
      verifyDummyPassword(password);
      return false;
    }
    if (!verifyPassword(password, hash)) {
      return false;
    }
    if (needsRehash(hash) && onRehash != null) {
      onRehash(candidate, hashPassword(password));
    }
    final safeUser = candidate is Map
        ? (Map<String, dynamic>.from(candidate)
          ..remove('password')
          ..remove('password_hash'))
        : candidate;
    login(safeUser);
    return true;
  }

  static void login(dynamic user) {
    Session.regenerate(); // H-11: rotate session ID + CSRF on login
    Session.put(_sessionUserKey, user);
    Permissions.clearCache();
  }

  /// Runs [fn] with [user] as the authenticated user for the duration of the
  /// call, via a request-scoped zone — without touching the session store or
  /// emitting a Set-Cookie. Used for forwarded service-mesh RPCs so a mesh call
  /// does not leak a persistent session entry per request (V-12).
  static Future<R> runWithMeshUser<R>(dynamic user, Future<R> Function() fn) =>
      runZoned(fn, zoneValues: {_statelessUserZoneKey: user});

  static void actingAs(dynamic user) {
    if (user == null) {
      Session.forget(_sessionUserKey);
    } else {
      Session.put(_sessionUserKey, user);
    }
    Permissions.clearCache();
  }

  static Future<R> withRequestAuth<R>(
    LynRequest request,
    Future<R> Function() fn,
  ) =>
      runWithStatelessToken(request, fn);

  static dynamic originalUser() => Session.get(_sessionOriginalKey);

  static void logout() {
    final statelessTok = Zone.current[_statelessTokenZoneKey] as String?;
    if (statelessTok != null && statelessTok.isNotEmpty) {
      revokeToken(statelessTok);
    }
    Session.invalidate(); // H-11: server-side invalidation
    Permissions.clearCache();
  }

  static dynamic user() {
    final imp = Session.get(_sessionImpersonateKey);
    if (imp != null) return imp;
    final sessUser = Session.get(_sessionUserKey);
    if (sessUser != null) return sessUser;
    return Zone.current[_statelessUserZoneKey];
  }

  static bool check() => user() != null;

  static void impersonate(dynamic targetUser) {
    if (!Session.has(_sessionOriginalKey)) {
      Session.put(_sessionOriginalKey, Session.get(_sessionUserKey));
    }
    Session.put(_sessionImpersonateKey, targetUser);
    Permissions.clearCache();
  }

  static void stopImpersonating() {
    Session.forget(_sessionImpersonateKey);
    if (Session.has(_sessionOriginalKey)) {
      final orig = Session.get(_sessionOriginalKey);
      Session.forget(_sessionOriginalKey);
      if (orig != null) Session.put(_sessionUserKey, orig);
    }
    Permissions.clearCache();
  }

  static bool get isImpersonating => Session.has(_sessionImpersonateKey);

  // ---- Authorization Gates & RBAC Delegation (fail closed — H-13) ----

  static void defineGate(String ability, AuthGate gate) {
    _gates[ability] = gate;
  }

  static bool can(String ability, [List<dynamic> args = const [], dynamic forUser]) {
    final u = forUser ?? user();
    if (u == null) return false; // Fail closed for guests (H-13)
    final gate = _gates[ability];
    if (gate != null) {
      return gate(u, args) == true;
    }
    if (Permissions.isActive) {
      return Permissions.allowed(ability, user: u);
    }
    return false; // Fail closed for unknown abilities (H-13)
  }

  static void reset() {
    _configuredSecret = null;
    _revocations = MemoryTokenRevocations();
    _gates.clear();
    _credentialsResolver = null;
    _userResolver = null;
    _dummyHash = null;
    defaultPbkdf2Iterations = 600000;
  }
}
