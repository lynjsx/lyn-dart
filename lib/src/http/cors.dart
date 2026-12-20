/// Configurable CORS middleware (never wraps /_lyn/studio or /_lyn/hmr — H-01).
library;

import 'middleware.dart';
import 'request.dart';
import 'response.dart';

class Cors implements LynMiddleware {
  final List<String> origins;
  final List<String> methods;
  final List<String> headers;
  final bool credentials;
  final int maxAge;

  const Cors({
    this.origins = const ['*'],
    this.methods = const ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS'],
    this.headers = const ['Content-Type', 'Authorization', 'X-Lyn-Rpc', 'X-CSRF-TOKEN'],
    this.credentials = false,
    this.maxAge = 600,
  });

  String? _matchOrigin(String? reqOrigin) {
    if (reqOrigin == null || reqOrigin.isEmpty) return null;
    // V-05: never reflect the opaque `Origin: null` (sandboxed iframe, data:,
    // file:) — it is not a trustworthy origin.
    if (reqOrigin.toLowerCase() == 'null') return null;
    if (origins.contains('*')) {
      // V-05: a wildcard with credentials must NOT reflect arbitrary origins
      // alongside Access-Control-Allow-Credentials: true. Fail closed.
      if (credentials) return null;
      return '*';
    }
    for (final o in origins) {
      if (o == reqOrigin) return reqOrigin;
    }
    return null;
  }

  @override
  Future<LynResponse> handle(LynRequest request, NextHandler next) async {
    // V-05: never attach CORS headers to internal framework endpoints — the
    // Admin Console and Live stream must not be reachable cross-origin via a
    // global Cors() an app happens to add.
    final p = request.path;
    if (p == '/_lyn/live' || p.startsWith('/_lyn/admin')) {
      return next(request);
    }
    final reqOrigin = request.header('origin');
    final allowed = _matchOrigin(reqOrigin);

    if (request.method == 'OPTIONS' && reqOrigin != null) {
      var preflight = LynResponse(status: 204);
      if (allowed != null) {
        preflight = preflight
            .withHeader('Access-Control-Allow-Origin', allowed)
            .withHeader('Access-Control-Allow-Methods', methods.join(', '))
            .withHeader('Access-Control-Allow-Headers', headers.join(', '))
            .withHeader('Access-Control-Max-Age', '$maxAge');
        if (credentials) {
          preflight = preflight.withHeader('Access-Control-Allow-Credentials', 'true');
        }
        if (allowed != '*') {
          preflight = preflight.withHeader('Vary', 'Origin');
        }
      }
      return preflight;
    }

    var res = await next(request);
    if (allowed != null) {
      res = res.withHeader('Access-Control-Allow-Origin', allowed);
      if (credentials) {
        res = res.withHeader('Access-Control-Allow-Credentials', 'true');
      }
      if (allowed != '*') {
        res = res.withHeader('Vary', 'Origin');
      }
    }
    return res;
  }
}
