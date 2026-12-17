/// Integration Adapter for embedding `.lynd` islands or mounting `LynApp` inside
/// existing `dart:io`, Shelf, or Dart Frog applications.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import '../http/app.dart';
import '../http/request.dart';
import '../http/response.dart';
import '../runtime/browser_runtime.dart';
import '../runtime/component_context.dart';
import '../runtime/lyn_node.dart';

class LynIslandAdapter {
  final LynApp app;
  final String assetBase;
  final String rpcUrl;

  const LynIslandAdapter(
    this.app, {
    this.assetBase = '/_lyn/assets',
    this.rpcUrl = '/_lyn/rpc',
  });

  /// Renders a single component island fragment + minimal tree-shaken script tags
  /// ready to embed into any host template or Dart web framework.
  String renderIsland(
    String componentName,
    LynNode Function(Map<String, dynamic> props) renderFn, {
    Map<String, dynamic> props = const {},
    String componentJs = '',
    bool includeRuntime = true,
  }) {
    final ctx = ComponentContext(
      componentJsMap: {
        if (componentJs.isNotEmpty) componentName: componentJs,
      },
    );
    final node = ComponentContext.runScoped(ctx, () => renderFn(props));
    if (!includeRuntime) return node.html;
    final scripts = BrowserRuntime.runtimeTags(
      modules: ctx.modules,
      usedDart: ctx.dartHelpers,
      compJs: ctx.renderComponentJs(),
      assetBase: assetBase,
      hasIslands: ctx.islands.isNotEmpty,
      stateHtml: ctx.renderStateScripts(),
    );
    return '${node.html}\n$scripts';
  }

  /// Handles a `dart:io` [HttpRequest] directly (for mounting under an existing server).
  Future<void> handleDartIo(HttpRequest req) async {
    final lynReq = await LynRequest.fromHttpRequest(req);
    final lynRes = await app.handle(lynReq);
    await lynRes.writeTo(req.response);
  }

  /// Generic Shelf/Dart Frog compatible request handler signature.
  Future<LynResponse> handleGeneric({
    required String method,
    required String rawUri,
    required Map<String, String> headers,
    List<int> body = const [],
    String remoteAddr = '127.0.0.1',
  }) {
    final lynReq = LynRequest(
      method: method,
      rawUri: rawUri,
      headers: headers,
      rawBody: body.isEmpty ? null : Uint8List.fromList(body),
      remoteAddr: remoteAddr,
    );
    return app.handle(lynReq);
  }
}
