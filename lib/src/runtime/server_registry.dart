/// Hardened RPC Dispatcher (`POST /_lyn/rpc`) enforcing H-02, H-06, H-07, H-13, H-14, H-18, H-24, #7, #10, #19.
library;

import 'dart:async';
import '../admin/admin_access.dart';
import '../auth/auth.dart';
import '../auth/permissions.dart';
import '../auth/rate_limiter.dart';
import '../compiler/analyzer.dart';
import '../config/env.dart';
import '../core/error_log.dart';
import '../core/errors.dart';
import '../core/json_util.dart';
import '../dev/profiler.dart';
import '../http/middleware.dart';
import '../http/request.dart';
import '../http/response.dart';
import '../service/mesh.dart';
import 'argument_types.dart';

typedef RpcHandler = FutureOr<dynamic> Function(List<dynamic> args, Map<String, dynamic> namedArgs, LynRequest request);
typedef RpcGlobalGuard = bool Function(String fnName, LynRequest request);

class ServerFunctionEntry {
  final String name;
  final RpcHandler handler;
  final List<ParamDef> params;
  final AuthAnn? auth;
  final List<RateLimitAnn> rateLimits;
  final List<PermissionAnn> permissions;
  final List<LynMiddleware> middlewares;
  final ServiceAnn? service;

  /// Registered for `@Service` alone: no browser code calls it, so only a signed call to its node runs it.
  final bool serviceOnly;
  final AdminAnn? admin;
  final String docSummary;
  final String file;
  final int line;

  const ServerFunctionEntry({
    required this.name,
    required this.handler,
    this.params = const [],
    this.auth,
    this.rateLimits = const [],
    this.permissions = const [],
    this.middlewares = const [],
    this.service,
    this.serviceOnly = false,
    this.admin,
    this.docSummary = '',
    this.file = '<dart>',
    this.line = 1,
  });
}

class ServerRegistry {
  static const int maxBatch = 100; // H-06
  static const int maxBodyBytes = LynRequest.maxRpcBodyBytes; // 1 MB (H-06)

  final Map<String, ServerFunctionEntry> _functions = {};
  RpcGlobalGuard? _globalGuard;

  /// Who may call an `@Admin` function: see [AdminAccess].
  AdminAccess? adminAccess;
  bool _debug = false;

  void configure({RpcGlobalGuard? guard, bool? debug}) {
    if (guard != null) _globalGuard = guard;
    if (debug != null) _debug = debug;
  }

  /// H-02: Debug output is ALWAYS false in production regardless of configuration.
  bool get isDebug => !Env.isProduction() && _debug;

  void register(ServerFunctionEntry entry) {
    _functions[entry.name] = entry;
  }

  void registerFn(
    String name,
    RpcHandler handler, {
    List<ParamDef> params = const [],
    AuthAnn? auth,
    List<RateLimitAnn> rateLimits = const [],
    List<PermissionAnn> permissions = const [],
    List<LynMiddleware> middlewares = const [],
    ServiceAnn? service,
    bool serviceOnly = false,
    AdminAnn? admin,
    String docSummary = '',
    String file = '<dart>',
    int line = 1,
  }) {
    register(ServerFunctionEntry(
      name: name,
      handler: handler,
      params: params,
      auth: auth,
      rateLimits: rateLimits,
      permissions: permissions,
      middlewares: middlewares,
      service: service,
      serviceOnly: serviceOnly,
      admin: admin,
      docSummary: docSummary,
      file: file,
      line: line,
    ));
  }

  ServerFunctionEntry? lookup(String name) => _functions[name];
  Map<String, ServerFunctionEntry> get all => Map.unmodifiable(_functions);

  /// Handles `POST /_lyn/rpc` (single call `{fn, args}` or batched `{batch: [{fn, args}, ...]}`).
  Future<LynResponse> handleRpc(LynRequest request) async {
    if (request.method != 'POST') {
      return LynResponse.json(
        {'ok': false, 'error': 'Method Not Allowed'},
        status: 405,
        headers: {'Allow': 'POST'},
      );
    }

    // H-06: Body size limit (1 MB)
    if (request.rawBody.length > maxBodyBytes) {
      return LynResponse.json(
        {'ok': false, 'error': 'RPC payload exceeds 1 MB limit'},
        status: 413,
      );
    }

    // H-07: Strict JSON Content-Type + X-Lyn-Rpc header + same-origin CSRF checks
    if (!request.isJson) {
      return LynResponse.json(
        {'ok': false, 'error': 'RPC requires Content-Type: application/json'},
        status: 415,
      );
    }
    if (request.header('x-lyn-rpc') != '1') {
      return LynResponse.json(
        {'ok': false, 'error': 'Missing X-Lyn-Rpc: 1 header'},
        status: 403,
      );
    }
    if (request.isCrossSite()) {
      return LynResponse.json(
        {'ok': false, 'error': 'Cross-site RPC requests are forbidden'},
        status: 403,
      );
    }

    // Isolated microservice node verification (H-18, findings #7, #10, #16)
    var effectiveReq = request;
    final selfSvc = Mesh.selfName();
    // V-12: the forwarded mesh user is bound into a request-scoped zone around
    // the invocation (see below) instead of mutating the session store.
    dynamic meshUser;
    if (selfSvc != null) {
      final authHdr = request.header('authorization') ?? '';
      if (!authHdr.toLowerCase().startsWith('bearer ')) {
        return LynResponse.json(
          {'ok': false, 'error': 'Missing service Bearer token'},
          status: 401,
        );
      }
      try {
        final claims = ServiceAuth.verify(
          token: authHdr.substring(7).trim(),
          expectedTargetService: selfSvc,
          rawBody: request.bodyText,
          // V-12: honour LYN_SERVICE_ALLOWED_CALLERS so one shared key cannot
          // let an unlisted peer reach this node.
          allowedCallers: ServiceAuth.allowedCallers(),
        );
        if (claims.clientIp != null && claims.clientIp!.isNotEmpty) {
          effectiveReq = LynRequest(
            method: request.method,
            rawUri: request.rawUri,
            path: request.path,
            query: request.query,
            headers: request.headers,
            cookies: request.cookies,
            rawBody: request.rawBody,
            remoteAddr: request.remoteAddr,
            isSecure: request.isSecure,
            routeParams: request.routeParams,
            formFields: request.formFields,
            files: request.files,
            verifiedMeshClientIp: claims.clientIp,
          );
        }
        meshUser = claims.user;
      } on RpcError catch (e) {
        return LynResponse.json({'ok': false, 'error': e.message}, status: e.status);
      }
    }

    Map<String, dynamic> body;
    try {
      body = effectiveReq.jsonMap(maxDepth: LynRequest.maxJsonDepth);
    } on FormatException catch (e) {
      return LynResponse.json({'ok': false, 'error': 'Invalid JSON payload: ${e.message}'}, status: 400);
    }

    // The actual dispatch, run below under the forwarded mesh user's zone (V-12)
    // when this is an isolated node, so the function's own guards and any
    // @Admin(ability) check see that user without persisting a session.
    Future<LynResponse> runInvoke() async {
      // Batched call `{batch: [...]}`
      if (body['batch'] is List) {
        final batch = body['batch'] as List;
        if (batch.length > maxBatch) {
          return LynResponse.json(
            {'ok': false, 'error': 'RPC batch exceeds maximum of $maxBatch calls'},
            status: 400,
          );
        }
        final results = <Map<String, dynamic>>[];
        for (final item in batch) {
          if (item is! Map) {
            results.add({'ok': false, 'status': 400, 'error': 'Invalid batch item'});
            continue;
          }
          final fnName = item['fn']?.toString() ?? '';
          final rawArgs = item['args'];
          final single = await _invokeSingle(fnName, rawArgs, effectiveReq, signed: selfSvc != null);
          results.add({...single}..remove('_response'));
        }
        return LynResponse.json({'ok': true, 'results': results});
      }

      final fnName = body['fn']?.toString() ?? '';
      final rawArgs = body['args'];
      final res = await _invokeSingle(fnName, rawArgs, effectiveReq, signed: selfSvc != null);
      final status = (res['status'] as int?) ?? (res['ok'] == true ? 200 : 400);
      final inner = res['_response'] as LynResponse?;
      final payload = Map<String, dynamic>.from(res)..remove('status')..remove('_response');
      var response = LynResponse(
        status: status,
        headers: const {'Content-Type': 'application/json; charset=utf-8'},
        body: LynJson.encode(payload),
        cookies: inner?.cookies,
      );
      // Headers that @Middleware set, except those that describe its body
      inner?.headers.forEach((name, value) {
        if (!name.toLowerCase().startsWith('content-')) response = response.withHeader(name, value);
      });
      final retry = RpcError('', status, res['data']).responseHeaders;
      return retry.isEmpty ? response : response.withHeaders(retry);
    }

    return meshUser != null ? Auth.runWithMeshUser(meshUser, runInvoke) : runInvoke();
  }

  /// Runs a function for the admin console: like a call from the browser, with guards that ask for the console's user.
  Future<Map<String, dynamic>> invokeForConsole(String fnName, dynamic args, LynRequest request, ConsoleUser console) =>
      _invokeSingle(fnName, args, request, console: console);

  Future<Map<String, dynamic>> _invokeSingle(
    String fnName,
    dynamic rawArgs,
    LynRequest request, {
    ConsoleUser? console,
    bool signed = false,
  }) async {
    Profiler.noteRoute('rpc', '/_lyn/rpc', fnName);
    final entry = _functions[fnName];
    if (entry == null || (entry.serviceOnly && !signed)) {
      return {'ok': false, 'status': 404, 'error': 'Unknown server function "$fnName"'};
    }

    // Global guard (H-13: must explicitly return true)
    if (_globalGuard != null && _globalGuard!(fnName, request) != true) {
      return {'ok': false, 'status': 403, 'error': 'Forbidden'};
    }

    // The console is the web app's: its rule is asked here, also for a function that runs on another node, which trusts the
    // signed call of this one
    if (entry.admin != null && console == null) {
      if (Mesh.selfName() == null) {
        try {
          AdminAccess.check(adminAccess, request, entry.admin!, auth: entry.auth, permissions: entry.permissions);
        } on RpcError catch (e) {
          return {'ok': false, 'status': e.status, 'error': e.message};
        }
      } else if (entry.admin!.ability.isNotEmpty) {
        // V-12: an isolated mesh node has no console to check membership against,
        // but an @Admin(ability: ...) function must still be satisfied by the
        // forwarded mesh user's own permissions — it is no longer skipped.
        final has = Auth.can(entry.admin!.ability) || Permissions.allowed(entry.admin!.ability);
        if (!has) {
          return {
            'ok': false,
            'status': Auth.check() ? 403 : 401,
            'error': Auth.check() ? 'Forbidden' : 'Authentication required',
          };
        }
      }
    }

    // Remote microservice forwarding if `@Service('...')` is split onto another node
    if (entry.service != null && Mesh.isRemoteService(entry.service!.name)) {
      final argsList = rawArgs is List ? rawArgs : <dynamic>[];
      try {
        final remoteResult = await Mesh.forwardRpc(
          targetService: entry.service!.name,
          fnName: fnName,
          args: argsList,
          user: Auth.user() is Map ? Map<String, dynamic>.from(Auth.user() as Map) : null,
          clientIp: request.clientIp,
        );
        return {'ok': true, 'status': 200, 'result': remoteResult};
      } on RpcError catch (e) {
        return {
          'ok': false,
          'status': e.status,
          'error': e.message,
          if (e.data != null) 'data': e.data,
        };
      }
    }

    // Strict argument checking & type coercion (H-24)
    List<dynamic> posArgs;
    Map<String, dynamic> namedArgs;
    try {
      final bound = bindAndCoerceArgs(entry.params, rawArgs);
      posArgs = bound.$1;
      namedArgs = bound.$2;
    } on RpcError catch (e) {
      return {'ok': false, 'status': e.status, 'error': e.message};
    }

    // Run `@Middleware`, `@Auth`, `@Permission`, `@RateLimit` around real request (finding #19!)
    try {
      final pipelineRes = await MiddlewarePipeline(entry.middlewares).run(
        request,
        (req) async {
          // @Auth
          if (entry.auth != null) {
            if (!(console?.call(null) ?? Auth.check())) {
              throw const RpcError('Unauthenticated', 401);
            }
            if (entry.auth!.ability != null &&
                entry.auth!.ability!.isNotEmpty &&
                !(console ?? Auth.can)(entry.auth!.ability!)) {
              throw const RpcError('Forbidden', 403);
            }
          }

          // @Permission
          for (final perm in entry.permissions) {
            if (perm.enforce && !(console ?? Permissions.allowed)(perm.key)) {
              throw RpcError('Missing permission "${perm.key}"', 403);
            }
          }

          // @RateLimit (repeatable + optional `by: 'argName'`) (H-14)
          for (var i = 0; i < entry.rateLimits.length; i++) {
            final rl = entry.rateLimits[i];
            var bucketKey = 'rpc:$fnName:$i:${req.clientNetwork}';
            if (rl.by != null && rl.by!.isNotEmpty) {
              final argVal = _extractNamedArgValue(entry.params, posArgs, namedArgs, rl.by!);
              bucketKey = 'rpc:$fnName:$i:by:${rl.by}=$argVal';
            }
            RateLimiter.enforce(bucketKey, max: rl.max, perSeconds: rl.perSeconds);
          }

          final result = await entry.handler(posArgs, namedArgs, req);
          return LynResponse.json({'ok': true, 'result': result});
        },
      );

      if (pipelineRes.status == 200 && pipelineRes.header('content-type')?.startsWith('application/json') == true) {
        return {...LynJson.decodeObject(pipelineRes.body), 'status': 200, '_response': pipelineRes};
      }
      // A middleware answered in the function's place: that is a refusal, whatever it sent
      final status = pipelineRes.status >= 400 ? pipelineRes.status : 403;
      String? message;
      try {
        message = LynJson.decodeObject(pipelineRes.body)['error']?.toString();
      } on FormatException {
        if (pipelineRes.header('content-type')?.startsWith('text/plain') == true) message = pipelineRes.body;
      }
      return {
        'ok': false,
        'status': status,
        'error': message == null || message.isEmpty ? 'Refused by middleware' : message,
        '_response': pipelineRes.status >= 400 ? pipelineRes : null,
      };
    } on ValidationError catch (e) {
      return {'ok': false, 'status': 422, 'error': e.message, 'data': e.data};
    } on RpcError catch (e) {
      return {
        'ok': false,
        'status': e.status,
        'error': e.message,
        if (e.data != null) 'data': e.data,
      };
    } on HttpException catch (e) {
      return {'ok': false, 'status': e.status, 'error': e.message};
    } catch (e, st) {
      Profiler.noteError(e);
      ErrorLog.report('$fnName()', e, st);
      return {
        'ok': false,
        'status': 500,
        'error': isDebug ? e.toString() : 'Internal server error',
      };
    }
  }

  /// Strict RPC argument validation & coercion (H-24: rejects extra positional & unknown named args).
  static (List<dynamic>, Map<String, dynamic>) bindAndCoerceArgs(
    List<ParamDef> params,
    dynamic rawArgs,
  ) {
    if (params.isEmpty) {
      if (rawArgs == null ||
          (rawArgs is List && rawArgs.isEmpty) ||
          (rawArgs is Map && rawArgs.isEmpty)) {
        return (const [], const {});
      }
      throw const RpcError('Too many arguments supplied (expected 0)', 400);
    }

    final posDefs = params.where((p) => !p.isNamed).toList();
    final namedDefs = {for (final p in params.where((p) => p.isNamed)) p.name: p};
    final posOut = <dynamic>[];
    final namedOut = <String, dynamic>{};

    if (rawArgs == null) {
      for (final p in posDefs) {
        if (!p.isOptionalPositional && p.defaultExpr == null) {
          throw RpcError('Missing required argument "${p.name}"', 400);
        }
      }
      for (final p in namedDefs.values) {
        if (p.isRequired) {
          throw RpcError('Missing required named argument "${p.name}"', 400);
        }
      }
      return (posOut, namedOut);
    }

    if (rawArgs is List) {
      if (rawArgs.length > posDefs.length) {
        throw RpcError(
          'Too many positional arguments (expected at most ${posDefs.length}, got ${rawArgs.length})',
          400,
        );
      }
      for (var i = 0; i < posDefs.length; i++) {
        final p = posDefs[i];
        if (i < rawArgs.length) {
          posOut.add(ArgumentTypes.convert(p.name, p.type, rawArgs[i]));
        } else if (!p.isOptionalPositional && p.defaultExpr == null) {
          throw RpcError('Missing required argument "${p.name}"', 400);
        }
      }
      return (posOut, namedOut);
    }

    if (rawArgs is Map) {
      final allByName = {for (final p in params) p.name: p};
      for (final k in rawArgs.keys) {
        final ks = k.toString();
        if (!allByName.containsKey(ks)) {
          throw RpcError('Unknown named argument "$ks" (H-24)', 400);
        }
      }
      for (final p in posDefs) {
        if (rawArgs.containsKey(p.name)) {
          posOut.add(ArgumentTypes.convert(p.name, p.type, rawArgs[p.name]));
        } else if (!p.isOptionalPositional && p.defaultExpr == null) {
          throw RpcError('Missing required argument "${p.name}"', 400);
        }
      }
      for (final p in namedDefs.values) {
        if (rawArgs.containsKey(p.name)) {
          namedOut[p.name] = ArgumentTypes.convert(p.name, p.type, rawArgs[p.name]);
        } else if (p.isRequired) {
          throw RpcError('Missing required named argument "${p.name}"', 400);
        }
      }
      return (posOut, namedOut);
    }

    throw const RpcError('RPC args must be a JSON array or object', 400);
  }

  static String _extractNamedArgValue(
    List<ParamDef> params,
    List<dynamic> posArgs,
    Map<String, dynamic> namedArgs,
    String targetName,
  ) {
    if (namedArgs.containsKey(targetName)) {
      return namedArgs[targetName]?.toString() ?? '';
    }
    final posDefs = params.where((p) => !p.isNamed).toList();
    for (var i = 0; i < posDefs.length && i < posArgs.length; i++) {
      if (posDefs[i].name == targetName) {
        return posArgs[i]?.toString() ?? '';
      }
    }
    return '';
  }
}
