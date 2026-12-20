/// Hardened Microservices `--split` Mesh & ServiceAuth (H-03, H-18, H-31, findings #7, #10, #16):
/// - Supports HMAC-SHA256 (`INTERNAL_SERVICE_KEY` — NEVER falls back to `APP_KEY`!)
///   AND per-service Ed25519 asymmetric signing (`LYN_SERVICE_SIGNING_KEY` / `LYN_SERVICE_PUBLIC_KEYS`)
/// - 60s token lifetime + 30s leeway, bound to target service (`aud`), caller (`svc`), and body SHA-256 hash
/// - Replay cache (`jti`) ON BY DEFAULT (H-18)
/// - Carries visitor IP (`ip`) so isolated nodes rate-limit per real visitor (#7)
/// - Round-robin load balancing + failover signing a FRESH token per attempt (H-18) via OutboundHttp (H-31)
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '../config/env.dart';
import '../core/crypto.dart';
import '../core/errors.dart';
import '../http/outbound.dart';

abstract class ReplayStore {
  /// Returns true if [jti] was NOT seen before (and records it until [expiresAtEpochSec]).
  bool claim(String jti, int expiresAtEpochSec);
  void clear();
}

class MemoryReplayStore implements ReplayStore {
  final Map<String, int> _seen = {};

  @override
  bool claim(String jti, int expiresAtEpochSec) {
    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    _seen.removeWhere((_, exp) => exp < now);
    if (_seen.containsKey(jti)) return false;
    _seen[jti] = expiresAtEpochSec;
    return true;
  }

  @override
  void clear() => _seen.clear();
}

class FileReplayStore implements ReplayStore {
  final String directory;

  FileReplayStore(this.directory) {
    final d = Directory(directory);
    if (!d.existsSync()) {
      d.createSync(recursive: true);
      if (!Platform.isWindows) {
        try {
          Process.runSync('chmod', ['700', directory]);
        } catch (_) {}
      }
    }
  }

  @override
  bool claim(String jti, int expiresAtEpochSec) {
    if (++_claims % 500 == 1) _prune();
    final f = File('$directory${Platform.pathSeparator}${sha256Hex(jti)}.jti');
    try {
      f.createSync(exclusive: true); // of two processes that ask at once, one gets it
    } on PathExistsException {
      return false;
    }
    f.writeAsStringSync(expiresAtEpochSec.toString());
    return true;
  }

  int _claims = 0;

  /// Deletes what is long over: such a token is refused for its age.
  void _prune() {
    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    for (final e in Directory(directory).listSync().whereType<File>()) {
      if (!e.path.endsWith('.jti')) continue;
      try {
        final until = int.tryParse(e.readAsStringSync().trim());
        if (until != null && until < now - 60) e.deleteSync();
      } on FileSystemException {
        // another process was faster
      }
    }
  }

  @override
  void clear() {
    final d = Directory(directory);
    if (!d.existsSync()) return;
    for (final e in d.listSync()) {
      if (e is File && e.path.endsWith('.jti')) {
        try {
          e.deleteSync();
        } catch (_) {}
      }
    }
  }
}

class ServiceTokenClaims {
  final String callerService;
  final String targetService;
  final String bodyHash;
  final String jti;
  final Map<String, dynamic>? user;
  final String? clientIp;

  const ServiceTokenClaims({
    required this.callerService,
    required this.targetService,
    required this.bodyHash,
    required this.jti,
    this.user,
    this.clientIp,
  });
}

class ServiceAuth {
  static const int ttlSeconds = 60;
  static const int leewaySeconds = 30;

  static ReplayStore? _replayStore = MemoryReplayStore(); // H-18: ON BY DEFAULT!
  static bool _replayEnabled = true;

  static void preventReplay([ReplayStore? store]) {
    _replayEnabled = true;
    if (store != null) _replayStore = store;
  }

  static void allowReplay() {
    _replayEnabled = false;
  }

  static void resetReplayCache() {
    _replayStore?.clear();
    _replayEnabled = true;
    _replayStore ??= MemoryReplayStore();
  }

  /// Parses `LYN_SERVICE_PUBLIC_KEYS=gateway:<b64>,orders:<b64>` for Ed25519 mode (#16).
  static Map<String, Uint8List> configuredPublicKeys() {
    final raw = Env.get('LYN_SERVICE_PUBLIC_KEYS')?.trim() ?? '';
    if (raw.isEmpty) return const {};
    final out = <String, Uint8List>{};
    for (final part in raw.split(',')) {
      final colon = part.indexOf(':');
      if (colon <= 0) continue;
      final svc = part.substring(0, colon).trim();
      final keyB64 = part.substring(colon + 1).trim();
      if (svc.isNotEmpty && keyB64.isNotEmpty) {
        out[svc] = base64UrlDecodeNoPad(keyB64);
      }
    }
    return out;
  }

  static String? hmacSecret() {
    // Finding #10: NEVER fall back to APP_KEY!
    final s = Env.get('INTERNAL_SERVICE_KEY')?.trim();
    return (s != null && s.isNotEmpty) ? s : null;
  }

  /// Caller services this node will accept, from `LYN_SERVICE_ALLOWED_CALLERS`
  /// (comma-separated). Null means "no allow-list configured" — every
  /// authenticated caller is accepted, preserving existing single-key meshes.
  /// When set, [ServiceAuth.verify] rejects any `svc` claim not in the list,
  /// so one shared key cannot let a low-privilege peer impersonate another (V-12).
  static Set<String>? allowedCallers() {
    final raw = Env.get('LYN_SERVICE_ALLOWED_CALLERS')?.trim() ?? '';
    if (raw.isEmpty) return null;
    final out = raw
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet();
    return out.isEmpty ? null : out;
  }

  /// Issues a single-use signed service token bound to [targetService], [rawBody], and [clientIp].
  static String issue({
    required String callerService,
    required String targetService,
    required String rawBody,
    Map<String, dynamic>? user,
    String? clientIp,
  }) {
    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    final payload = <String, dynamic>{
      'typ': 'lyn-service',
      'svc': callerService,
      'aud': targetService,
      'bsh': sha256Hex(rawBody),
      'iat': now,
      'exp': now + ttlSeconds,
      'jti': randomToken(16),
      if (user != null) 'user': user,
      if (clientIp != null && clientIp.isNotEmpty) 'ip': clientIp,
    };

    final edSeedB64 = Env.get('LYN_SERVICE_SIGNING_KEY')?.trim();
    if (edSeedB64 != null && edSeedB64.isNotEmpty) {
      final header = base64UrlEncodeNoPad(utf8.encode(jsonEncode({'alg': 'EdDSA', 'typ': 'JWT'})));
      final body = base64UrlEncodeNoPad(utf8.encode(jsonEncode(payload)));
      final signingInput = '$header.$body';
      final sig = Ed25519.sign(base64UrlDecodeNoPad(edSeedB64), utf8.encode(signingInput));
      return '$signingInput.${base64UrlEncodeNoPad(sig)}';
    }

    final secret = Env.checkSecret(hmacSecret(), 'INTERNAL_SERVICE_KEY'); // H-03 & #10
    final header = base64UrlEncodeNoPad(utf8.encode(jsonEncode({'alg': 'HS256', 'typ': 'JWT'})));
    final body = base64UrlEncodeNoPad(utf8.encode(jsonEncode(payload)));
    final signingInput = '$header.$body';
    final sig = hmacSha256Base64Url(secret, signingInput);
    return '$signingInput.$sig';
  }

  /// Verifies an incoming service mesh Bearer token (signature, target service, body hash, expiry, and replay — H-18).
  static ServiceTokenClaims verify({
    required String token,
    required String expectedTargetService,
    required String rawBody,
    Set<String>? allowedCallers,
  }) {
    final parts = token.split('.');
    if (parts.length != 3) {
      throw const RpcError('Malformed service token', 401);
    }
    Map<String, dynamic> header;
    Map<String, dynamic> claims;
    try {
      header = jsonDecode(utf8.decode(base64UrlDecodeNoPad(parts[0]))) as Map<String, dynamic>;
      claims = jsonDecode(utf8.decode(base64UrlDecodeNoPad(parts[1]))) as Map<String, dynamic>;
    } catch (_) {
      throw const RpcError('Invalid service token encoding', 401);
    }

    if (claims['typ']?.toString() != 'lyn-service') {
      throw const RpcError('Invalid service token purpose', 401);
    }

    final alg = header['alg']?.toString() ?? '';
    final caller = claims['svc']?.toString() ?? '';
    final pubKeys = configuredPublicKeys();
    final signingInput = '${parts[0]}.${parts[1]}';

    if (pubKeys.isNotEmpty) {
      // Ed25519 mode: strictly refuse HMAC tokens (#16)
      if (alg != 'EdDSA') {
        throw const RpcError('Service node requires Ed25519 (EdDSA) tokens', 401);
      }
      final pub = pubKeys[caller];
      if (pub == null) {
        throw RpcError('Unknown caller service "$caller"', 403);
      }
      // V-12: a malformed base64url signature must be a 401, not an uncaught
      // FormatException surfacing as a 500.
      Uint8List sigBytes;
      try {
        sigBytes = base64UrlDecodeNoPad(parts[2]);
      } catch (_) {
        throw const RpcError('Invalid Ed25519 service signature', 401);
      }
      if (!Ed25519.verify(pub, utf8.encode(signingInput), sigBytes)) {
        throw const RpcError('Invalid Ed25519 service signature', 401);
      }
    } else {
      // HMAC mode: refuse every call if INTERNAL_SERVICE_KEY is unset (#10)
      final secret = hmacSecret();
      if (secret == null) {
        throw const RpcError(
          'INTERNAL_SERVICE_KEY is not configured on isolated service node',
          500,
        );
      }
      Env.checkSecret(secret, 'INTERNAL_SERVICE_KEY');
      if (alg != 'HS256') {
        throw const RpcError('Unexpected service token algorithm', 401);
      }
      final expectedSig = hmacSha256Base64Url(secret, signingInput);
      if (!timingSafeEquals(expectedSig, parts[2])) {
        throw const RpcError('Invalid HMAC service signature', 401);
      }
    }

    if (allowedCallers != null && !allowedCallers.contains(caller)) {
      throw RpcError('Caller service "$caller" is not permitted', 403);
    }

    if (claims['aud']?.toString() != expectedTargetService) {
      throw const RpcError('Service token audience mismatch', 403);
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    final exp = (claims['exp'] as num?)?.toInt() ?? 0;
    final iat = (claims['iat'] as num?)?.toInt() ?? 0;
    if (exp + leewaySeconds < now || iat - leewaySeconds > now) {
      throw const RpcError('Service token expired or not yet valid', 401);
    }

    final expectedHash = sha256Hex(rawBody);
    if (!timingSafeEquals(expectedHash, claims['bsh']?.toString() ?? '')) {
      throw const RpcError('Service token body digest mismatch', 401);
    }

    final jti = claims['jti']?.toString() ?? '';
    if (jti.isEmpty) {
      throw const RpcError('Service token missing jti', 401);
    }
    if (_replayEnabled && _replayStore != null) {
      if (!_replayStore!.claim(jti, exp + leewaySeconds)) {
        throw const RpcError('Service token replay rejected (H-18)', 401);
      }
    }

    return ServiceTokenClaims(
      callerService: caller,
      targetService: expectedTargetService,
      bodyHash: expectedHash,
      jti: jti,
      user: claims['user'] is Map
          ? Map<String, dynamic>.from(claims['user'] as Map)
          : null,
      clientIp: claims['ip']?.toString(),
    );
  }
}

class Mesh {
  static final Map<String, List<String>> _routes = {}; // serviceName -> list of base URLs
  static final Map<String, int> _rrCursor = {};
  static String? _selfOverride;

  static String? selfName() {
    if (_selfOverride != null) return _selfOverride;
    final envSvc = Env.get('LYN_SERVICE')?.trim();
    return (envSvc != null && envSvc.isNotEmpty) ? envSvc : null;
  }

  static void setSelfName(String? name) => _selfOverride = name;

  static void register(String serviceName, List<String> endpoints) {
    _routes[serviceName] = endpoints
        .map((e) => e.trim().replaceAll(RegExp(r'/$'), ''))
        .where((e) => e.isNotEmpty)
        .toList();
  }

  static Map<String, List<String>> services() {
    final merged = <String, List<String>>{};
    final raw = Env.get('LYN_SPLIT_SERVICES')?.trim() ?? '';
    if (raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is List) {
              merged[k.toString()] = v.map((e) => e.toString()).toList();
            } else if (v is String) {
              merged[k.toString()] = v.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
            }
          });
        }
      } catch (_) {
        // Fallback format: billing=http://127.0.0.1:8081|http://127.0.0.1:8082,mail=http://127.0.0.1:8083
        for (final entry in raw.split(',')) {
          final eq = entry.indexOf('=');
          if (eq <= 0) continue;
          final name = entry.substring(0, eq).trim();
          final urls = entry.substring(eq + 1).split('|').map((u) => u.trim()).where((u) => u.isNotEmpty).toList();
          if (name.isNotEmpty && urls.isNotEmpty) merged[name] = urls;
        }
      }
    }
    merged.addAll(_routes);
    return merged;
  }

  static bool isRemoteService(String serviceName) {
    final self = selfName();
    if (self == serviceName) return false;
    final eps = services()[serviceName];
    return eps != null && eps.isNotEmpty;
  }

  /// Dispatches an RPC call to a remote microservice with round-robin + failover.
  /// Signs a FRESH token per retry attempt so single-use replay protection succeeds (H-18).
  static Future<dynamic> forwardRpc({
    required String targetService,
    required String fnName,
    required List<dynamic> args,
    Map<String, dynamic>? user,
    String? clientIp,
  }) async {
    final eps = services()[targetService];
    if (eps == null || eps.isEmpty) {
      throw RpcError('No endpoints configured for service "$targetService"', 503);
    }

    final bodyStr = jsonEncode({'fn': fnName, 'args': args});
    final startIdx = _rrCursor[targetService] ?? 0;
    _rrCursor[targetService] = (startIdx + 1) % eps.length;

    Object? lastErr;
    for (var attempt = 0; attempt < eps.length; attempt++) {
      final base = eps[(startIdx + attempt) % eps.length];
      final token = ServiceAuth.issue(
        callerService: selfName() ?? 'gateway',
        targetService: targetService,
        rawBody: bodyStr,
        user: user,
        clientIp: clientIp,
      );
      try {
        final res = await OutboundHttp.send(
          method: 'POST',
          url: '$base/_lyn/rpc',
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            'X-Lyn-Rpc': '1',
            'Authorization': 'Bearer $token',
          },
          body: utf8.encode(bodyStr),
          // Internal mesh peers are expected to be on a private network (V-11).
          allowPrivateNetwork: true,
        );
        final decoded = res.body.isNotEmpty ? jsonDecode(res.body) : null;
        if (res.isOk && decoded is Map && decoded['ok'] == true) {
          return decoded['result'];
        }
        final errMsg = decoded is Map && decoded['error'] is String
            ? decoded['error'] as String
            : 'Remote service "$targetService" failed (HTTP ${res.status})';
        // Don't fail over on 4xx client/auth errors
        if (res.status >= 400 && res.status < 500) {
          throw RpcError(errMsg, res.status, decoded is Map ? decoded['data'] : null);
        }
        lastErr = RpcError(errMsg, res.status);
      } on RpcError {
        rethrow;
      } catch (e) {
        lastErr = e;
      }
    }
    throw RpcError('All replicas for service "$targetService" failed: $lastErr', 503);
  }

  static void reset() {
    _routes.clear();
    _rrCursor.clear();
    _selfOverride = null;
    ServiceAuth.resetReplayCache();
  }
}
