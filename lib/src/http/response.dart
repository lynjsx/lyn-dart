/// HTTP Response with CR/LF/NUL header validation (H-08), safe cookies,
/// SSE streaming support, and zero X-Powered-By leakage (H-04).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '../core/json_util.dart';
import '../core/page.dart';

class LynCookie {
  final String name;
  final String value;
  final String path;
  final String? domain;
  final int? maxAge;
  final bool httpOnly;
  final bool secure;
  final String sameSite;

  const LynCookie({
    required this.name,
    required this.value,
    this.path = '/',
    this.domain,
    this.maxAge,
    this.httpOnly = true,
    this.secure = false,
    this.sameSite = 'Lax',
  });

  String toHeaderValue() {
    LynResponse.assertCleanHeader(name, value);
    final parts = <String>['$name=${Uri.encodeComponent(value)}', 'Path=$path'];
    if (domain != null && domain!.isNotEmpty) parts.add('Domain=$domain');
    if (maxAge != null) parts.add('Max-Age=$maxAge');
    if (httpOnly) parts.add('HttpOnly');
    if (secure) parts.add('Secure');
    if (sameSite.isNotEmpty) parts.add('SameSite=$sameSite');
    return parts.join('; ');
  }
}

class LynResponse {
  final int status;
  final Map<String, String> headers;
  final List<LynCookie> cookies;
  final List<String> _rawSetCookies;
  final Uint8List bodyBytes;
  final Stream<List<int>>? stream;

  LynResponse({
    this.status = 200,
    Map<String, String>? headers,
    List<LynCookie>? cookies,
    List<String>? setCookies,
    Uint8List? bodyBytes,
    String? body,
    this.stream,
  })  : headers = _validatedHeaders(headers ?? const {}),
        cookies = List<LynCookie>.from(cookies ?? const []),
        _rawSetCookies = List<String>.from(setCookies ?? const []),
        bodyBytes = bodyBytes ??
            (body != null ? Uint8List.fromList(utf8.encode(body)) : Uint8List(0)) {
    for (final raw in _rawSetCookies) {
      assertCleanHeader('Set-Cookie', raw);
    }
  }

  String get body => utf8.decode(bodyBytes, allowMalformed: true);

  List<String> get setCookies => [
        ..._rawSetCookies,
        ...cookies.map((c) => c.toHeaderValue()),
      ];

  String? header(String name) {
    final lower = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == lower) return entry.value;
    }
    return null;
  }

  bool hasHeader(String name) => header(name) != null;

  factory LynResponse.html(
    String html, {
    int status = 200,
    Map<String, String> headers = const {},
  }) =>
      LynResponse(
        status: status,
        headers: {'Content-Type': 'text/html; charset=utf-8', ...headers},
        body: html,
      );

  factory LynResponse.json(
    dynamic data, {
    int status = 200,
    Map<String, String> headers = const {},
  }) =>
      LynResponse(
        status: status,
        headers: {'Content-Type': 'application/json; charset=utf-8', ...headers},
        body: LynJson.encode(data),
      );

  factory LynResponse.text(
    String text, {
    int status = 200,
    Map<String, String> headers = const {},
  }) =>
      LynResponse(
        status: status,
        headers: {'Content-Type': 'text/plain; charset=utf-8', ...headers},
        body: text,
      );

  factory LynResponse.bytes(
    Uint8List data, {
    String contentType = 'application/octet-stream',
    int status = 200,
    Map<String, String> headers = const {},
  }) =>
      LynResponse(
        status: status,
        headers: {'Content-Type': contentType, ...headers},
        bodyBytes: data,
      );

  factory LynResponse.redirect(
    String location, {
    int status = 302,
    bool external = false,
    Map<String, String> headers = const {},
  }) {
    final safe = Page.validateRedirectUrl(location, external: external);
    return LynResponse(
      status: status,
      headers: {'Location': safe, ...headers},
    );
  }

  factory LynResponse.sse(
    Stream<String> events, {
    Map<String, String> headers = const {},
  }) =>
      LynResponse(
        status: 200,
        headers: {
          'Content-Type': 'text/event-stream; charset=utf-8',
          'Cache-Control': 'no-cache, no-store',
          'Connection': 'keep-alive',
          'X-Accel-Buffering': 'no',
          ...headers,
        },
        stream: events.map((chunk) => utf8.encode(chunk)),
      );

  LynResponse withHeader(String name, String value) {
    assertCleanHeader(name, value);
    final next = Map<String, String>.from(headers);
    next.removeWhere((k, _) => k.toLowerCase() == name.toLowerCase());
    next[name] = value;
    return LynResponse(
      status: status,
      headers: next,
      cookies: cookies,
      setCookies: _rawSetCookies,
      bodyBytes: bodyBytes,
      stream: stream,
    );
  }

  LynResponse withHeaderIfAbsent(String name, String value) =>
      hasHeader(name) ? this : withHeader(name, value);

  LynResponse withHeaders(Map<String, String> extra) {
    final next = Map<String, String>.from(headers);
    extra.forEach((k, v) {
      assertCleanHeader(k, v);
      next.removeWhere((existing, _) => existing.toLowerCase() == k.toLowerCase());
      next[k] = v;
    });
    return LynResponse(
      status: status,
      headers: next,
      cookies: cookies,
      setCookies: _rawSetCookies,
      bodyBytes: bodyBytes,
      stream: stream,
    );
  }

  LynResponse withCookie(LynCookie cookie) => LynResponse(
        status: status,
        headers: headers,
        cookies: [...cookies, cookie],
        setCookies: _rawSetCookies,
        bodyBytes: bodyBytes,
        stream: stream,
      );

  /// Writes this response to a `dart:io` [HttpResponse], stripping `X-Powered-By` (H-04).
  Future<void> writeTo(HttpResponse out) async {
    out.statusCode = status;
    out.headers.removeAll('x-powered-by');
    headers.forEach((k, v) {
      if (k.toLowerCase() != 'x-powered-by') {
        out.headers.set(k, encodedHeader(k, v));
      }
    });
    for (final cookie in setCookies) {
      out.headers.add(HttpHeaders.setCookieHeader, encodedHeader('set-cookie', cookie));
    }
    if (stream != null) {
      out.bufferOutput = false; // (a buffer would hold events back until 8 KB have gathered)
      final events = header('content-type')?.startsWith('text/event-stream') == true;
      try {
        await out.addStream(events ? _keptAlive(stream!) : stream!); // ends, and cancels the stream, when the client is gone
        await out.close();
      } catch (_) {
        // the client closed the connection
      }
    } else {
      out.add(bodyBytes);
      await out.close();
    }
  }

  /// Server-sent events with a comment at the start, which sends the headers, and every 15 seconds: without one, a connection
  /// that the other side closed stays open here until the next event.
  static Stream<List<int>> _keptAlive(Stream<List<int>> events) {
    const comment = [58, 10, 10]; // ":\n\n"
    late final StreamController<List<int>> out;
    StreamSubscription<List<int>>? source;
    Timer? timer;
    out = StreamController<List<int>>(
      onListen: () {
        out.add(comment);
        timer = Timer.periodic(const Duration(seconds: 15), (_) => out.add(comment));
        source = events.listen(out.add, onError: out.addError, onDone: () {
          timer?.cancel();
          out.close();
        });
      },
      onPause: () => source?.pause(),
      onResume: () => source?.resume(),
      onCancel: () {
        timer?.cancel();
        return source?.cancel();
      },
    );
    return out.stream;
  }

  /// A header's value as it is sent. Dart's server writes ASCII only and refuses anything else, so other characters go out
  /// percent-encoded in UTF-8: `Location: /%C4%8D` for `/č`, which is how an address is written anyway.
  static String encodedHeader(String name, String value) => value.replaceAllMapped(
      name.toLowerCase() == 'location' ? RegExp(r'[^\x21-\x7e]+') : RegExp(r'[^\t\x20-\x7e]+'),
      (m) => [for (final byte in utf8.encode(m[0]!)) '%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}'].join());

  static void assertCleanHeader(String name, String value) {
    if (name.isEmpty || _hasCtl(name) || name.contains(':') || name.contains(' ')) {
      throw ArgumentError('Invalid HTTP header name: "$name"');
    }
    if (_hasCtl(value)) {
      throw ArgumentError('HTTP header value for "$name" contains forbidden CR/LF/NUL');
    }
  }

  static Map<String, String> _validatedHeaders(Map<String, String> input) {
    final out = <String, String>{};
    input.forEach((k, v) {
      assertCleanHeader(k, v);
      out[k] = v;
    });
    return out;
  }

  static bool _hasCtl(String s) {
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c == 0 || c == 10 || c == 13) return true;
    }
    return false;
  }
}
