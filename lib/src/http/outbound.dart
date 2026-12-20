/// Hardened Outbound HTTP client (H-08, H-31):
///   - Never follows redirects (so Authorization/API keys are never leaked to another host)
///   - Enforces TLS certificate verification
///   - Validates all outgoing header names and values against CR/LF/NUL
///   - Enforces request timeout
///   - V-11: refuses private / loopback / link-local / cloud-metadata destinations
///     by default (SSRF), pins the validated IP against DNS rebinding, and caps
///     the response body size against decompression bombs.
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
    bool allowPrivateNetwork = false,
    int maxResponseBytes = Outbound.defaultMaxResponseBytes,
  }) =>
      Outbound.send(
        method,
        url,
        headers: headers,
        body: body,
        timeout: timeout,
        allowPrivateNetwork: allowPrivateNetwork,
        maxResponseBytes: maxResponseBytes,
      );
}

typedef OutboundFakeHandler = FutureOr<OutboundResponse> Function(
  String method,
  String url,
  Map<String, String> headers,
  Uint8List body,
);

/// Thrown when a destination resolves to a blocked (private/loopback/metadata)
/// address, or when a response exceeds [Outbound.defaultMaxResponseBytes].
class OutboundBlocked implements Exception {
  final String message;
  const OutboundBlocked(this.message);
  @override
  String toString() => 'OutboundBlocked: $message';
}

class Outbound {
  static OutboundFakeHandler? _fakeHandler;

  /// Default response-body cap (10 MiB) guarding against decompression bombs
  /// and endless streams (V-11).
  static const int defaultMaxResponseBytes = 10 * 1024 * 1024;

  /// Installs a fake handler for offline unit tests. Pass null to restore real HTTP.
  static void fake(OutboundFakeHandler? handler) => _fakeHandler = handler;

  /// True when [addr] is safe to reach from a general outbound request, i.e. a
  /// routable public address. Rejects loopback, link-local (incl. the cloud
  /// metadata address 169.254.169.254), multicast, unspecified, RFC1918 private,
  /// CGNAT (100.64/10), IPv6 ULA (fc00::/7), and IPv4-mapped forms of all of
  /// these. Exposed for tests (V-11).
  static bool isPublicAddress(InternetAddress addr) {
    if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return false;
    final b = addr.rawAddress;
    if (b.length == 4) return _publicV4(b);
    if (b.length == 16) {
      // Unspecified ::
      if (b.every((x) => x == 0)) return false;
      // IPv4-mapped (::ffff:a.b.c.d) and IPv4-compatible (::a.b.c.d): judge the
      // embedded v4 address so ::ffff:127.0.0.1 cannot slip through.
      final mapped = b.sublist(0, 10).every((x) => x == 0) &&
          b[10] == 0xff &&
          b[11] == 0xff;
      final compat = b.sublist(0, 12).every((x) => x == 0);
      if (mapped || compat) return _publicV4(b.sublist(12));
      // fc00::/7 unique local
      if ((b[0] & 0xfe) == 0xfc) return false;
      // fe80::/10 link-local (also caught by isLinkLocal) and ff00::/8 multicast
      if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return false;
      if (b[0] == 0xff) return false;
      return true;
    }
    return false;
  }

  static bool _publicV4(List<int> b) {
    final a = b[0], c = b[1];
    if (a == 0) return false; // 0.0.0.0/8
    if (a == 10) return false; // 10/8 private
    if (a == 127) return false; // loopback
    if (a == 169 && c == 254) return false; // link-local + metadata
    if (a == 172 && c >= 16 && c <= 31) return false; // 172.16/12
    if (a == 192 && c == 168) return false; // 192.168/16
    if (a == 100 && c >= 64 && c <= 127) return false; // 100.64/10 CGNAT
    if (a == 198 && (c == 18 || c == 19)) return false; // 198.18/15 benchmark
    if (a >= 224) return false; // 224/4 multicast + 240/4 reserved + 255.* broadcast
    return true;
  }

  static Future<OutboundResponse> send(
    String method,
    String url, {
    Map<String, String> headers = const {},
    Object? body,
    Duration timeout = const Duration(seconds: 15),
    bool allowPrivateNetwork = false,
    int maxResponseBytes = defaultMaxResponseBytes,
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

    // V-11: resolve the destination and refuse non-public addresses unless the
    // caller explicitly opts in (internal mesh / S3 / OAuth). The validated
    // address is pinned on the socket so a second DNS answer cannot rebind us
    // onto a private target after the check.
    InternetAddress? pinned;
    if (!allowPrivateNetwork) {
      final literal = InternetAddress.tryParse(uri.host);
      if (literal != null) {
        if (!isPublicAddress(literal)) {
          throw OutboundBlocked('destination ${uri.host} is not a public address');
        }
        pinned = literal;
      } else {
        final List<InternetAddress> addrs;
        try {
          addrs = await InternetAddress.lookup(uri.host).timeout(timeout);
        } on TimeoutException {
          throw OutboundBlocked('DNS lookup for ${uri.host} timed out');
        }
        if (addrs.isEmpty) {
          throw OutboundBlocked('no address for ${uri.host}');
        }
        for (final a in addrs) {
          if (!isPublicAddress(a)) {
            throw OutboundBlocked(
                'destination ${uri.host} resolves to blocked address ${a.address}');
          }
        }
        pinned = addrs.first;
      }
    }

    final client = HttpClient()..connectionTimeout = timeout;
    // TLS verification is ON by default in dart:io (never set badCertificateCallback = true!)
    if (pinned != null) {
      final ip = pinned;
      // Connect to the validated IP; HttpClient keeps uri.host for the Host
      // header and TLS SNI/certificate check, so pinning does not weaken TLS.
      client.connectionFactory =
          (Uri u, String? proxyHost, int? proxyPort) => Socket.startConnect(ip, u.port);
    }
    try {
      final req = await client.openUrl(method.toUpperCase(), uri).timeout(timeout);
      req.followRedirects = false; // H-31: never forward credentials across redirects
      req.maxRedirects = 0;
      cleanHeaders.forEach(req.headers.set);
      if (bodyBytes.isNotEmpty) {
        req.add(bodyBytes);
      }
      final res = await req.close().timeout(timeout);
      // V-11: stream with a hard size cap (applies after autoUncompress) so a
      // gzip bomb or endless body cannot exhaust memory.
      final builder = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(timeout)) {
        builder.add(chunk);
        if (builder.length > maxResponseBytes) {
          throw OutboundBlocked(
              'response body exceeded $maxResponseBytes bytes');
        }
      }
      final respHeaders = <String, String>{};
      res.headers.forEach((k, v) => respHeaders[k.toLowerCase()] = v.join(', '));
      return OutboundResponse(
        status: res.statusCode,
        headers: respHeaders,
        bodyBytes: builder.takeBytes(),
      );
    } finally {
      client.close(force: true);
    }
  }
}
