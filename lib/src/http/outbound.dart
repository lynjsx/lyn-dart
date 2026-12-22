/// Hardened Outbound HTTP client (H-08, H-31):
///   - Never follows redirects (so Authorization/API keys are never leaked to another host)
///   - Enforces TLS certificate verification
///   - Validates all outgoing header names and values against CR/LF/NUL
///   - Enforces request timeout
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'response.dart';

class OutboundResponse {
  final int status;
  final Map<String, String> headers;
  final Uint8List bodyBytes;

  const OutboundResponse({
    required this.status,
    required this.headers,
    required this.bodyBytes,
  });

  bool get ok => status >= 200 && status < 300;
  bool get isOk => ok;
  String get body => utf8.decode(bodyBytes, allowMalformed: true);
}

class OutboundHttp {
  static void fake(OutboundFakeHandler? handler) => Outbound.fake(handler);

  static Future<OutboundResponse> send({
    required String method,
    required String url,
    Map<String, String> headers = const {},
    Object? body,
    Duration timeout = const Duration(seconds: 15),
  }) =>
      Outbound.send(
        method,
        url,
        headers: headers,
        body: body,
        timeout: timeout,
      );
}

typedef OutboundFakeHandler = FutureOr<OutboundResponse> Function(
  String method,
  String url,
  Map<String, String> headers,
  Uint8List body,
);

class Outbound {
  static OutboundFakeHandler? _fakeHandler;

  /// Installs a fake handler for offline unit tests. Pass null to restore real HTTP.
  static void fake(OutboundFakeHandler? handler) => _fakeHandler = handler;

  /// Throws when the answer is larger than [maxBytes].
  static Future<OutboundResponse> send(
    String method,
    String url, {
    Map<String, String> headers = const {},
    Object? body,
    Duration timeout = const Duration(seconds: 15),
    int? maxBytes,
  }) async {
    // Validate headers against CR/LF/NUL (H-08)
    final cleanHeaders = <String, String>{};
    headers.forEach((k, v) {
      LynResponse.assertCleanHeader(k, v);
      cleanHeaders[k] = v;
    });

    final bodyBytes = body == null
        ? Uint8List(0)
        : (body is Uint8List
            ? body
            : (body is List<int>
                ? Uint8List.fromList(body)
                : Uint8List.fromList(utf8.encode(body.toString()))));

    if (_fakeHandler != null) {
      return await _fakeHandler!(method.toUpperCase(), url, cleanHeaders, bodyBytes);
    }

    final uri = Uri.parse(url);
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw ArgumentError('Outbound HTTP only supports http/https URLs: $url');
    }

    final client = HttpClient()..connectionTimeout = timeout;
    // TLS verification is ON by default in dart:io (never set badCertificateCallback = true!)
    try {
      final req = await client.openUrl(method.toUpperCase(), uri).timeout(timeout);
      req.followRedirects = false; // H-31: never forward credentials across redirects
      req.maxRedirects = 0;
      cleanHeaders.forEach(req.headers.set);
      if (bodyBytes.isNotEmpty) {
        req.add(bodyBytes);
      }
      final res = await req.close().timeout(timeout);
      final respBytes = await res.fold<BytesBuilder>(BytesBuilder(copy: false), (b, chunk) {
        if (maxBytes != null && b.length + chunk.length > maxBytes) throw HttpException('$url answers with more than $maxBytes bytes');
        return b..add(chunk);
      }).timeout(timeout);
      final respHeaders = <String, String>{};
      res.headers.forEach((k, v) => respHeaders[k.toLowerCase()] = v.join(', '));
      return OutboundResponse(
        status: res.statusCode,
        headers: respHeaders,
        bodyBytes: respBytes.takeBytes(),
      );
    } finally {
      client.close(force: true);
    }
  }
}
