/// Default SecurityHeaders middleware enabled automatically on LynApp (H-05).
/// Includes X-Frame-Options, COOP, nosniff, Referrer-Policy, Permissions-Policy,
/// baseline CSP, and HTTPS-only HSTS. Fully overridable.
library;

import 'middleware.dart';
import 'request.dart';
import 'response.dart';

class SecurityHeaders implements LynMiddleware {
  static const Map<String, String> defaultHeaders = {
    'X-Frame-Options': 'SAMEORIGIN',
    'Cross-Origin-Opener-Policy': 'same-origin',
    'X-Content-Type-Options': 'nosniff',
    'Referrer-Policy': 'strict-origin-when-cross-origin',
    'Permissions-Policy': 'camera=(), microphone=(), geolocation=()',
    'Content-Security-Policy':
        "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https:; font-src 'self' data:; connect-src 'self'",
  };

  final Map<String, String> overrides;
  final bool hsts;
  final int hstsMaxAge;

  const SecurityHeaders({
    this.overrides = const {},
    this.hsts = true,
    this.hstsMaxAge = 31536000,
  });

  @override
  Future<LynResponse> handle(LynRequest request, NextHandler next) async {
    var res = await next(request);
    final merged = <String, String>{...defaultHeaders, ...overrides};
    merged.forEach((k, v) {
      if (v.isEmpty) return; // empty string disables a default header
      if (!res.hasHeader(k)) {
        res = res.withHeader(k, v);
      }
    });
    if (hsts && request.isHttps && !res.hasHeader('Strict-Transport-Security')) {
      res = res.withHeader(
        'Strict-Transport-Security',
        'max-age=$hstsMaxAge; includeSubDomains',
      );
    }
    return res;
  }
}
