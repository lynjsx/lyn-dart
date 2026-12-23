/// Zero-dependency OAuth 2.0 + PKCE (S256) supporting GitHub, Google, Discord, Microsoft, and custom OIDC.
/// Hardened (H-17, H-20, H-31, #6):
///   - State token carries mandatory `typ: lyn-oauth-state`
///   - Verified-email-only guarantee: `OAuthUser.email` is ONLY set for provider-verified addresses;
///     unverified addresses go into `OAuthUser.unverifiedEmail` (Microsoft is never treated as verified).
///   - Uses `Outbound.send` (no redirects).
library;

import 'dart:convert';
import '../config/env.dart';
import '../core/crypto.dart';
import '../http/outbound.dart';
import '../http/request.dart';
import '../http/response.dart';

class OAuthProviderConfig {
  final String name;
  final String clientId;
  final String clientSecret;
  final String redirectUri;
  final String authorizeUrl;
  final String tokenUrl;
  final String userInfoUrl;
  final List<String> scopes;
  final bool emailVerified;

  const OAuthProviderConfig({
    required this.name,
    required this.clientId,
    required this.clientSecret,
    required this.redirectUri,
    required this.authorizeUrl,
    required this.tokenUrl,
    required this.userInfoUrl,
    required this.scopes,
    this.emailVerified = false,
  });
}

class OAuthUser {
  final String provider;
  final String id;
  final String? name;
  final String? email; // ONLY populated when verified by provider (#6, H-20)
  final String? unverifiedEmail;
  final String? avatar;
  final String accessToken;
  final Map<String, dynamic> raw;

  const OAuthUser({
    required this.provider,
    required this.id,
    this.name,
    this.email,
    this.unverifiedEmail,
    this.avatar,
    required this.accessToken,
    this.raw = const {},
  });

  Map<String, dynamic> toMap() => {
        'provider': provider,
        'id': id,
        'name': name,
        'email': email,
        'unverifiedEmail': unverifiedEmail,
        'avatar': avatar,
      };
}

class OAuth {
  static const String stateType = 'lyn-oauth-state'; // H-17
  static const String stateCookieName = 'lyn_oauth_state';
  static const int stateTtlSeconds = 600; // 10 minutes (H-20)

  static final Map<String, OAuthProviderConfig> _providers = {};
  static String? _stateSecret;

  static void setStateSecret(String secret) => _stateSecret = secret;

  static String _requireStateSecret() =>
      Env.checkSecret(_stateSecret ?? Env.get('APP_KEY'), 'OAuth state secret');

  static void registerProvider(OAuthProviderConfig config) {
    _providers[config.name.toLowerCase()] = config;
  }

  static void registerGitHub({
    required String clientId,
    required String clientSecret,
    required String redirectUri,
    List<String> scopes = const ['read:user', 'user:email'],
  }) =>
      registerProvider(OAuthProviderConfig(
        name: 'github',
        clientId: clientId,
        clientSecret: clientSecret,
        redirectUri: redirectUri,
        authorizeUrl: 'https://github.com/login/oauth/authorize',
        tokenUrl: 'https://github.com/login/oauth/access_token',
        userInfoUrl: 'https://api.github.com/user',
        scopes: scopes,
      ));

  static void registerGoogle({
    required String clientId,
    required String clientSecret,
    required String redirectUri,
    List<String> scopes = const ['openid', 'email', 'profile'],
  }) =>
      registerProvider(OAuthProviderConfig(
        name: 'google',
        clientId: clientId,
        clientSecret: clientSecret,
        redirectUri: redirectUri,
        authorizeUrl: 'https://accounts.google.com/o/oauth2/v2/auth',
        tokenUrl: 'https://oauth2.googleapis.com/token',
        userInfoUrl: 'https://openidconnect.googleapis.com/v1/userinfo',
        scopes: scopes,
      ));

  static void registerDiscord({
    required String clientId,
    required String clientSecret,
    required String redirectUri,
    List<String> scopes = const ['identify', 'email'],
  }) =>
      registerProvider(OAuthProviderConfig(
        name: 'discord',
        clientId: clientId,
        clientSecret: clientSecret,
        redirectUri: redirectUri,
        authorizeUrl: 'https://discord.com/api/oauth2/authorize',
        tokenUrl: 'https://discord.com/api/oauth2/token',
        userInfoUrl: 'https://discord.com/api/users/@me',
        scopes: scopes,
      ));

  static void registerMicrosoft({
    required String clientId,
    required String clientSecret,
    required String redirectUri,
    String tenant = 'common',
    List<String> scopes = const ['openid', 'profile', 'email', 'User.Read'],
  }) =>
      registerProvider(OAuthProviderConfig(
        name: 'microsoft',
        clientId: clientId,
        clientSecret: clientSecret,
        redirectUri: redirectUri,
        authorizeUrl: 'https://login.microsoftonline.com/$tenant/oauth2/v2.0/authorize',
        tokenUrl: 'https://login.microsoftonline.com/$tenant/oauth2/v2.0/token',
        userInfoUrl: 'https://graph.microsoft.com/v1.0/me',
        scopes: scopes,
      ));

  /// Generates authorization URL + signed HttpOnly PKCE S256 state cookie (H-17, H-20).
  static ({String url, LynCookie stateCookie, String state}) begin(
    String providerName, {
    bool secureCookie = false,
  }) {
    final cfg = _providers[providerName.toLowerCase()];
    if (cfg == null) throw StateError('Unknown OAuth provider: $providerName');

    final stateNonce = randomHex(24);
    final codeVerifier = base64UrlEncodeNoPad(randomBytes(32));
    final codeChallenge = base64UrlEncodeNoPad(sha256Bytes(utf8.encode(codeVerifier)));

    final key = _requireStateSecret();
    final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    final payload = {
      'typ': stateType, // H-17: purpose-bound state token!
      'p': cfg.name,
      's': stateNonce,
      'v': codeVerifier,
      'exp': nowSec + stateTtlSeconds,
    };
    final body = base64UrlEncodeNoPad(utf8.encode(jsonEncode(payload)));
    final sig = hmacSha256Base64Url(key, body);
    final signedCookie = '$body.$sig';

    final uri = Uri.parse(cfg.authorizeUrl).replace(queryParameters: {
      'client_id': cfg.clientId,
      'redirect_uri': cfg.redirectUri,
      'response_type': 'code',
      'scope': cfg.scopes.join(' '),
      'state': stateNonce,
      'code_challenge': codeChallenge,
      'code_challenge_method': 'S256',
    });

    final cookie = LynCookie(
      name: stateCookieName,
      value: signedCookie,
      maxAge: stateTtlSeconds,
      httpOnly: true,
      secure: secureCookie || Env.isProduction(),
      sameSite: 'Lax',
    );
    return (url: uri.toString(), stateCookie: cookie, state: stateNonce);
  }

  static LynCookie clearStateCookie({bool secure = false}) => LynCookie(
        name: stateCookieName,
        value: '',
        maxAge: 0,
        httpOnly: true,
        secure: secure || Env.isProduction(),
        sameSite: 'Lax',
      );

  /// Verifies state cookie (`typ == lyn-oauth-state`, provider match, expiry, nonce match)
  /// and returns the PKCE code_verifier.
  static String verifyState(
    String providerName,
    String? returnedState,
    String? cookieValue,
  ) {
    if (returnedState == null || returnedState.isEmpty) {
      throw StateError('Missing OAuth state parameter');
    }
    if (cookieValue == null || cookieValue.isEmpty) {
      throw StateError('Missing OAuth state cookie');
    }
    final dot = cookieValue.indexOf('.');
    if (dot <= 0 || dot != cookieValue.lastIndexOf('.')) {
      throw StateError('Invalid OAuth state cookie format');
    }
    final body = cookieValue.substring(0, dot);
    final sig = cookieValue.substring(dot + 1);
    final key = _requireStateSecret();
    if (!timingSafeEquals(sig, hmacSha256Base64Url(key, body))) {
      throw StateError('Invalid OAuth state signature');
    }
    final claims =
        jsonDecode(utf8.decode(base64UrlDecodeNoPad(body))) as Map<String, dynamic>;
    // H-17: require explicit lyn-oauth-state purpose
    if (claims['typ'] != stateType) {
      throw StateError('Token is not a valid OAuth state cookie');
    }
    if (claims['p']?.toString().toLowerCase() != providerName.toLowerCase()) {
      throw StateError('OAuth state provider mismatch');
    }
    final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    if (((claims['exp'] as num?)?.toInt() ?? 0) < nowSec) {
      throw StateError('OAuth state expired');
    }
    if (!timingSafeEquals(claims['s']?.toString() ?? '', returnedState)) {
      throw StateError('OAuth state mismatch');
    }
    return claims['v']?.toString() ?? '';
  }

  /// Exchanges authorization code with PKCE code_verifier and fetches verified user info.
  static Future<OAuthUser> handleCallback(
    String providerName,
    LynRequest request,
  ) async {
    final cfg = _providers[providerName.toLowerCase()];
    if (cfg == null) throw StateError('Unknown OAuth provider: $providerName');

    final code = request.query['code'];
    if (code == null || code.isEmpty) {
      throw StateError('Missing OAuth authorization code');
    }
    final verifier = verifyState(
      providerName,
      request.query['state'],
      request.cookie(stateCookieName),
    );

    final tokenForm = Uri(queryParameters: {
      'grant_type': 'authorization_code',
      'client_id': cfg.clientId,
      'client_secret': cfg.clientSecret,
      'redirect_uri': cfg.redirectUri,
      'code': code,
      'code_verifier': verifier,
    }).query;

    final tokenRes = await Outbound.send(
      'POST',
      cfg.tokenUrl,
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'Accept': 'application/json',
      },
      body: tokenForm,
    );
    if (!tokenRes.ok) {
      throw StateError('OAuth token exchange failed (HTTP ${tokenRes.status})');
    }
    final tokenJson = jsonDecode(tokenRes.body) as Map<String, dynamic>;
    final accessToken = tokenJson['access_token']?.toString() ?? '';
    if (accessToken.isEmpty) {
      throw StateError('OAuth provider did not return an access_token');
    }

    final userRes = await Outbound.send(
      'GET',
      cfg.userInfoUrl,
      headers: {
        'Authorization': 'Bearer $accessToken',
        'Accept': 'application/json',
        'User-Agent': 'lyn-dart-oauth',
      },
    );
    if (!userRes.ok) {
      throw StateError('OAuth user profile fetch failed (HTTP ${userRes.status})');
    }
    final raw = jsonDecode(userRes.body) as Map<String, dynamic>;

    return _extractUser(cfg, accessToken, raw);
  }

  /// Normalizes provider user profile enforcing verified-only emails (H-17, finding #6).
  static Future<OAuthUser> normalizeUser(
    String providerName,
    Map<String, dynamic> raw, {
    String accessToken = '',
  }) =>
      _extractUser(
        OAuthProviderConfig(
          name: providerName,
          clientId: '',
          clientSecret: '',
          redirectUri: '',
          authorizeUrl: '',
          tokenUrl: '',
          userInfoUrl: '',
          scopes: const [],
        ),
        accessToken,
        raw,
      );

  static Future<OAuthUser> _extractUser(
    OAuthProviderConfig cfg,
    String accessToken,
    Map<String, dynamic> raw,
  ) async {
    String? verifiedEmail;
    String? unverifiedEmail;
    final prov = cfg.name.toLowerCase();

    if (prov == 'github') {
      // Finding #6: ALWAYS query /user/emails and accept ONLY verified === true
      final profileEmail = raw['email']?.toString();
      try {
        final emRes = await Outbound.send(
          'GET',
          'https://api.github.com/user/emails',
          headers: {
            'Authorization': 'Bearer $accessToken',
            'Accept': 'application/json',
            'User-Agent': 'lyn-dart-oauth',
          },
        );
        if (emRes.ok) {
          final list = jsonDecode(emRes.body) as List<dynamic>;
          for (final item in list) {
            if (item is Map && item['verified'] == true && item['primary'] == true) {
              verifiedEmail = item['email']?.toString();
              break;
            }
          }
          if (verifiedEmail == null) {
            for (final item in list) {
              if (item is Map && item['verified'] == true) {
                verifiedEmail = item['email']?.toString();
                break;
              }
            }
          }
          if (verifiedEmail == null && list.isNotEmpty && list.first is Map) {
            unverifiedEmail = (list.first as Map)['email']?.toString();
          }
        } else {
          unverifiedEmail = profileEmail;
        }
      } catch (_) {
        unverifiedEmail = profileEmail;
      }
      return OAuthUser(
        provider: 'github',
        id: _idOf(cfg, raw['id']),
        name: (raw['name'] ?? raw['login'])?.toString(),
        email: verifiedEmail,
        unverifiedEmail: verifiedEmail == null ? (unverifiedEmail ?? profileEmail) : null,
        avatar: raw['avatar_url']?.toString(),
        accessToken: accessToken,
        raw: raw,
      );
    }

    if (prov == 'google') {
      final rawEmail = raw['email']?.toString();
      final isVerified = raw['email_verified'] == true || raw['email_verified'] == 'true';
      if (isVerified) {
        verifiedEmail = rawEmail;
      } else {
        unverifiedEmail = rawEmail;
      }
      return OAuthUser(
        provider: 'google',
        id: _idOf(cfg, raw['sub'] ?? raw['id']),
        name: raw['name']?.toString(),
        email: verifiedEmail,
        unverifiedEmail: unverifiedEmail,
        avatar: raw['picture']?.toString(),
        accessToken: accessToken,
        raw: raw,
      );
    }

    if (prov == 'discord') {
      final rawEmail = raw['email']?.toString();
      if (raw['verified'] == true) {
        verifiedEmail = rawEmail;
      } else {
        unverifiedEmail = rawEmail;
      }
      return OAuthUser(
        provider: 'discord',
        id: _idOf(cfg, raw['id']),
        name: (raw['global_name'] ?? raw['username'])?.toString(),
        email: verifiedEmail,
        unverifiedEmail: unverifiedEmail,
        avatar: raw['avatar']?.toString(),
        accessToken: accessToken,
        raw: raw,
      );
    }

    if (prov == 'microsoft') {
      // Finding #6 (nOAuth): Microsoft mail/userPrincipalName is tenant-controlled -> NEVER verified!
      final rawEmail = (raw['mail'] ?? raw['userPrincipalName'])?.toString();
      return OAuthUser(
        provider: 'microsoft',
        id: _idOf(cfg, raw['id'] ?? raw['sub']),
        name: (raw['displayName'] ?? raw['name'])?.toString(),
        email: null,
        unverifiedEmail: rawEmail,
        accessToken: accessToken,
        raw: raw,
      );
    }

    // Custom OIDC provider
    final rawEmail = raw['email']?.toString();
    final isVerified = cfg.emailVerified ||
        raw['email_verified'] == true ||
        raw['email_verified'] == 'true';
    return OAuthUser(
      provider: cfg.name,
      id: _idOf(cfg, raw['sub'] ?? raw['id']),
      name: raw['name']?.toString(),
      email: isVerified ? rawEmail : null,
      unverifiedEmail: isVerified ? null : rawEmail,
      avatar: (raw['picture'] ?? raw['avatar'])?.toString(),
      accessToken: accessToken,
      raw: raw,
    );
  }

  /// Who somebody is at the provider. Without it everybody would be one and the same person here.
  static String _idOf(OAuthProviderConfig cfg, Object? id) {
    final text = id is String ? id.trim() : (id is int || id is double && id.isFinite) ? '$id' : '';
    if (text.isEmpty) throw StateError("The profile that ${cfg.name} sent has no id, so it can't be told who signed in");
    return text;
  }

  static void reset() {
    _providers.clear();
    _stateSecret = null;
  }
}
