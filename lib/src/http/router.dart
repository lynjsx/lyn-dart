/// Page & JSON Endpoint Router with canonical open-redirect-safe path normalization (findings #4 & #18)
/// and non-JSON cross-site CSRF protection on endpoints (finding #12).
library;

import 'dart:async';
import '../admin/admin_access.dart';
import '../auth/auth.dart';
import '../auth/permissions.dart';
import '../auth/rate_limiter.dart';
import '../compiler/analyzer.dart';
import '../core/errors.dart';
import '../runtime/lyn_node.dart';
import 'middleware.dart';
import 'request.dart';
import 'response.dart';

typedef PageHandler = FutureOr<LynNode> Function(Map<String, dynamic> props, LynRequest request);
typedef EndpointHandler = FutureOr<dynamic> Function(LynRequest request);

class PageRoute {
  final String pattern;
  final RegExp regex;
  final List<String> paramNames;
  final String componentName;
  final PageHandler handler;
  final List<ParamDef> params;
  final List<String> layouts;
  final String file;
  final bool explicit;
  final AuthAnn? auth;
  final List<RateLimitAnn> rateLimits;
  final List<PermissionAnn> permissions;
  final List<LynMiddleware> middlewares;

  /// The @Auth of the layouts around the page.
  final List<AuthAnn> layoutAuth;

  const PageRoute({
    required this.pattern,
    required this.regex,
    required this.paramNames,
    required this.componentName,
    required this.handler,
    this.params = const [],
    this.layouts = const [],
    this.file = '<dart>',
    this.explicit = false,
    this.auth,
    this.rateLimits = const [],
    this.permissions = const [],
    this.middlewares = const [],
    this.layoutAuth = const [],
  });
}

class EndpointRoute {
  final String pattern;
  final RegExp regex;
  final List<String> paramNames;
  final List<String> methods;
  final String name;
  final EndpointHandler handler;
  final List<ParamDef> params;
  final AuthAnn? auth;
  final List<RateLimitAnn> rateLimits;
  final List<PermissionAnn> permissions;
  final List<LynMiddleware> middlewares;
  final AdminAnn? admin;
  final String docSummary;
  final String file;
  final int line;

  const EndpointRoute({
    required this.pattern,
    required this.regex,
    required this.paramNames,
    required this.methods,
    required this.name,
    required this.handler,
    this.params = const [],
    this.auth,
    this.rateLimits = const [],
    this.permissions = const [],
    this.middlewares = const [],
    this.admin,
    this.docSummary = '',
    this.file = '<dart>',
    this.line = 1,
  });
}

class RouteMatch<T> {
  final T route;
  final Map<String, String> params;
  const RouteMatch(this.route, this.params);
}

class LynRouter {
  final List<PageRoute> pages = [];
  final List<EndpointRoute> endpoints = [];
  PageRoute? notFoundPage;

  /// Who may call an `@Admin` endpoint: see [AdminAccess].
  AdminAccess? adminAccess;

  static (RegExp, List<String>) compilePattern(String pattern) {
    final norm = normalizePattern(pattern);
    if (norm == '/') return (RegExp(r'^/$'), const []);
    final paramNames = <String>[];
    final segments = norm.substring(1).split('/');
    final buf = StringBuffer('^');
    for (final seg in segments) {
      if (seg.startsWith('[...') && seg.endsWith(']')) {
        paramNames.add(seg.substring(4, seg.length - 1));
        buf.write('/(.*)');
      } else if (seg.startsWith('{...') && seg.endsWith('}')) {
        paramNames.add(seg.substring(4, seg.length - 1));
        buf.write('/(.*)');
      } else if ((seg.startsWith('{') && seg.endsWith('}')) ||
          (seg.startsWith('[') && seg.endsWith(']'))) {
        paramNames.add(seg.substring(1, seg.length - 1));
        buf.write('/([^/]+)');
      } else {
        buf.write('/${RegExp.escape(seg)}');
      }
    }
    buf.write(r'$');
    return (RegExp(buf.toString()), paramNames);
  }

  static String normalizePattern(String raw) {
    var p = raw.trim();
    if (!p.startsWith('/')) p = '/$p';
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    return p;
  }

  /// Canonical open-redirect-safe path normalization (findings #4 & #18):
  /// Returns null if [rawPath] is already canonical; otherwise returns a guaranteed
  /// single-leading-slash same-site canonical path (collapses `//`, strips trailing `/`,
  /// encodes `\` as `%5C`).
  static String? canonicalRedirectPath(String rawPath) {
    if (rawPath == '/') return null;
    final hasBackslash = rawPath.contains('\\');
    final hasDoubleSlash = rawPath.contains('//');
    final hasTrailingSlash = rawPath.length > 1 && rawPath.endsWith('/');
    if (!hasBackslash && !hasDoubleSlash && !hasTrailingSlash) return null;

    final escaped = rawPath.replaceAll('\\', '%5C');
    final parts = escaped.split('/').where((s) => s.isNotEmpty).toList();
    final canonical = parts.isEmpty ? '/' : '/${parts.join('/')}';
    return canonical == rawPath ? null : canonical;
  }

  void addPage(
    String pattern,
    String componentName,
    PageHandler handler, {
    List<ParamDef> params = const [],
    List<String> layouts = const [],
    String file = '<dart>',
    bool explicit = false,
    AuthAnn? auth,
    List<RateLimitAnn> rateLimits = const [],
    List<PermissionAnn> permissions = const [],
    List<LynMiddleware> middlewares = const [],
    List<AuthAnn> layoutAuth = const [],
  }) {
    final (re, names) = compilePattern(pattern);
    pages.add(PageRoute(
      pattern: normalizePattern(pattern),
      regex: re,
      paramNames: names,
      componentName: componentName,
      handler: handler,
      params: params,
      layouts: layouts,
      file: file,
      explicit: explicit,
      auth: auth,
      rateLimits: rateLimits,
      permissions: permissions,
      middlewares: middlewares,
      layoutAuth: layoutAuth,
    ));
  }

  void addEndpoint(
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
    final (re, names) = compilePattern(pattern);
    endpoints.add(EndpointRoute(
      pattern: normalizePattern(pattern),
      regex: re,
      paramNames: names,
      methods: methods.map((m) => m.toUpperCase()).toList(),
      name: name,
      handler: handler,
      params: params,
      auth: auth,
      rateLimits: rateLimits,
      permissions: permissions,
      middlewares: middlewares,
      admin: admin,
      docSummary: docSummary,
      file: file,
      line: line,
    ));
  }

  /// V-15: malformed percent-encoding (e.g. `%FF`) makes `Uri.decodeComponent`
  /// throw `ArgumentError`. Decoding must never throw out of route matching —
  /// it runs again inside the error handler's `_routeOf`, which would raise a
  /// second, uncaught exception (leaking raw errors and bypassing
  /// SecurityHeaders). Fall back to the raw segment instead.
  static String _decodeParam(String raw) {
    try {
      return Uri.decodeComponent(raw);
    } catch (_) {
      // ArgumentError (malformed `%`) or FormatException (e.g. `%FF` is not
      // valid UTF-8) — fall back to the raw segment rather than throw.
      return raw;
    }
  }

  RouteMatch<PageRoute>? matchPage(String path) {
    for (final r in pages) {
      final m = r.regex.firstMatch(path);
      if (m == null) continue;
      final params = <String, String>{};
      for (var i = 0; i < r.paramNames.length; i++) {
        params[r.paramNames[i]] = _decodeParam(m.group(i + 1) ?? '');
      }
      return RouteMatch(r, params);
    }
    return null;
  }

  (RouteMatch<EndpointRoute>?, List<String>) matchEndpoint(String path, String method) {
    final allowed = <String>{};
    final upper = method.toUpperCase();
    for (final r in endpoints) {
      final m = r.regex.firstMatch(path);
      if (m == null) continue;
      allowed.addAll(r.methods);
      if (r.methods.contains(upper) || (upper == 'HEAD' && r.methods.contains('GET'))) {
        final params = <String, String>{};
        for (var i = 0; i < r.paramNames.length; i++) {
          params[r.paramNames[i]] = _decodeParam(m.group(i + 1) ?? '');
        }
        return (RouteMatch(r, params), allowed.toList());
      }
    }
    return (null, allowed.toList());
  }

  /// Dispatches a matched endpoint enforcing CSRF (finding #12), Auth, Permissions, RateLimit, Middleware.
  /// With [console], the admin console runs it, and the guards ask for the console's user.
  Future<LynResponse> dispatchEndpoint(
    RouteMatch<EndpointRoute> match,
    LynRequest request, {
    ConsoleUser? console,
  }) async {
    final ep = match.route;
    final req = request.withRouteParams(match.params);

    // Finding #12: state-changing non-JSON endpoint bodies are refused when cross-site
    final isStateChanging = const {'POST', 'PUT', 'PATCH', 'DELETE'}.contains(req.method);
    if (isStateChanging && !req.isJson && req.isCrossSite()) {
      return LynResponse.json(
        {'ok': false, 'error': 'Cross-site non-JSON requests to endpoints are forbidden'},
        status: 403,
      );
    }

    try {
      return await MiddlewarePipeline(ep.middlewares).run(req, (r) async {
        if (ep.admin != null && console == null) {
          AdminAccess.check(adminAccess, r, ep.admin!, auth: ep.auth, permissions: ep.permissions);
        }
        if (ep.auth != null) {
          if (!(console?.call(null) ?? Auth.check())) throw const RpcError('Unauthenticated', 401);
          if (ep.auth!.ability != null &&
              ep.auth!.ability!.isNotEmpty &&
              !(console ?? Auth.can)(ep.auth!.ability!)) {
            throw const RpcError('Forbidden', 403);
          }
        }
        for (final perm in ep.permissions) {
          if (perm.enforce && !(console ?? Permissions.allowed)(perm.key)) {
            throw RpcError('Missing permission "${perm.key}"', 403);
          }
        }
        for (var i = 0; i < ep.rateLimits.length; i++) {
          final rl = ep.rateLimits[i];
          RateLimiter.enforce(
            'ep:${ep.name}:$i:${r.clientNetwork}',
            max: rl.max,
            perSeconds: rl.perSeconds,
          );
        }
        final result = await ep.handler(r);
        if (result is LynResponse) return result;
        if (result is LynNode) return LynResponse.html(result.html);
        return LynResponse.json(result);
      });
    } on ValidationError catch (e) {
      return LynResponse.json({'ok': false, 'error': e.message, 'errors': e.errors}, status: 422);
    } on RpcError catch (e) {
      return LynResponse.json(
        {'ok': false, 'error': e.message, if (e.data != null) 'data': e.data},
        status: e.status,
        headers: e.responseHeaders,
      );
    } on HttpException catch (e) {
      return LynResponse.json({'ok': false, 'error': e.message}, status: e.status);
    }
  }
}
