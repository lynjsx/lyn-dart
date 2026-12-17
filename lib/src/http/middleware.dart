/// Middleware interface and composable async HTTP pipeline.
library;

import 'dart:async';
import 'request.dart';
import 'response.dart';

typedef NextHandler = Future<LynResponse> Function(LynRequest request);

abstract class LynMiddleware {
  Future<LynResponse> handle(LynRequest request, NextHandler next);
}

class FnMiddleware implements LynMiddleware {
  final String name;
  final Future<LynResponse> Function(LynRequest req, NextHandler next) _fn;

  FnMiddleware(this._fn, {this.name = 'FnMiddleware'});

  @override
  Future<LynResponse> handle(LynRequest request, NextHandler next) =>
      _fn(request, next);
}

class MiddlewarePipeline {
  final List<LynMiddleware> _middlewares;

  const MiddlewarePipeline(this._middlewares);

  Future<LynResponse> run(LynRequest request, NextHandler destination) {
    Future<LynResponse> dispatch(int idx, LynRequest req) {
      if (idx >= _middlewares.length) return destination(req);
      return _middlewares[idx].handle(req, (nextReq) => dispatch(idx + 1, nextReq));
    }

    return dispatch(0, request);
  }
}
