/// Built-in HTTP/RPC/Multipart Testing Harness (`AppTester` & fluent `TestResponse`).
library;

import 'dart:convert';
import 'dart:typed_data';
import '../auth/auth.dart';
import '../auth/permissions.dart';
import '../core/json_util.dart';
import '../http/app.dart';
import '../http/request.dart';
import '../http/response.dart';

class TestResponse {
  final LynResponse raw;

  const TestResponse(this.raw);

  int get status => raw.status;
  String get body => raw.body;
  Map<String, String> get headers => raw.headers;
  List<String> get setCookies => raw.setCookies;
  String? header(String name) => raw.header(name);

  dynamic json() => LynJson.decode(body);

  Map<String, dynamic> jsonMap() => LynJson.decodeObject(body);

  TestResponse assertStatus(int expected) {
    if (status != expected) {
      throw AssertionError('Expected HTTP status $expected, got $status.\nBody: $body');
    }
    return this;
  }

  TestResponse assertOk() => assertStatus(200);

  TestResponse assertRedirect([String? location]) {
    if (status < 300 || status >= 400) {
      throw AssertionError('Expected 3xx redirect, got $status.\nBody: $body');
    }
    if (location != null && raw.header('location') != location) {
      throw AssertionError('Expected Location "$location", got "${raw.header('location')}"');
    }
    return this;
  }

  TestResponse assertSee(String text) {
    if (!body.contains(text)) {
      throw AssertionError('Expected response body to contain "$text".\nActual:\n$body');
    }
    return this;
  }

  TestResponse assertDontSee(String text) {
    if (body.contains(text)) {
      throw AssertionError('Expected response body NOT to contain "$text".');
    }
    return this;
  }

  TestResponse assertHeader(String name, [String? expected]) {
    final actual = raw.header(name);
    if (actual == null) {
      throw AssertionError('Expected header "$name" to be present.');
    }
    if (expected != null && actual != expected) {
      throw AssertionError('Expected header "$name" == "$expected", got "$actual".');
    }
    return this;
  }

  TestResponse assertHeaderMissing(String name) {
    final actual = raw.header(name);
    if (actual != null) {
      throw AssertionError('Expected header "$name" to be absent, got "$actual".');
    }
    return this;
  }

  TestResponse assertJsonPath(String dotPath, dynamic expected) {
    dynamic cur = json();
    for (final seg in dotPath.split('.')) {
      if (cur is Map && cur.containsKey(seg)) {
        cur = cur[seg];
      } else if (cur is List) {
        final idx = int.tryParse(seg);
        if (idx == null || idx < 0 || idx >= cur.length) {
          throw AssertionError('JSON path "$dotPath" not found');
        }
        cur = cur[idx];
      } else {
        throw AssertionError('JSON path "$dotPath" not found in $body');
      }
    }
    if (cur != expected) {
      throw AssertionError('JSON path "$dotPath": expected $expected, got $cur');
    }
    return this;
  }
}

class AppTester {
  final LynApp app;
  final Map<String, String> _defaultHeaders = {'host': 'localhost:8080'};
  final Map<String, String> _cookieJar = {};
  String _remoteAddr = '127.0.0.1';
  bool _isSecure = false;

  AppTester(this.app);

  Map<String, dynamic>? _user;

  /// Sends the requests that follow as [user], or as a guest when it is null. A user who signs in through the app wins.
  AppTester actingAs(Map<String, dynamic>? user) {
    _user = user;
    Permissions.clearCache();
    return this;
  }

  AppTester withHeader(String name, String value) {
    _defaultHeaders[name.toLowerCase()] = value;
    return this;
  }

  /// The cookies it has now, by name.
  Map<String, String> get cookies => Map.unmodifiable(_cookieJar);

  AppTester withCookie(String name, String value) {
    _cookieJar[name] = value;
    return this;
  }

  AppTester fromIp(String ip) {
    _remoteAddr = ip;
    return this;
  }

  AppTester overHttps([bool https = true]) {
    _isSecure = https;
    return this;
  }

  Future<TestResponse> request(
    String method,
    String uri, {
    Map<String, String> headers = const {},
    Uint8List? body,
    String? remoteAddr,
    bool? isSecure,
  }) async {
    final merged = Map<String, String>.from(_defaultHeaders);
    headers.forEach((k, v) => merged[k.toLowerCase()] = v);
    if (_cookieJar.isNotEmpty && !merged.containsKey('cookie')) {
      merged['cookie'] = _cookieJar.entries
          .map((e) => '${e.key}=${Uri.encodeComponent(e.value)}')
          .join('; ');
    }

    final req = LynRequest(
      method: method.toUpperCase(),
      rawUri: uri,
      headers: merged,
      rawBody: body ?? Uint8List(0),
      remoteAddr: remoteAddr ?? _remoteAddr,
      isSecure: isSecure ?? _isSecure,
      attributes: {if (_user != null) Auth.actingAsAttribute: _user},
    );
    final res = await app.handle(req);

    // Persist response Set-Cookie into tester cookie jar
    for (final sc in res.setCookies) {
      final first = sc.split(';').first;
      final eq = first.indexOf('=');
      if (eq > 0) {
        final k = first.substring(0, eq).trim();
        final v = Uri.decodeComponent(first.substring(eq + 1).trim());
        if (sc.contains('Max-Age=0')) {
          _cookieJar.remove(k);
        } else {
          _cookieJar[k] = v;
        }
      }
    }
    return TestResponse(res);
  }

  Future<TestResponse> get(String uri, {Map<String, String> headers = const {}}) =>
      request('GET', uri, headers: headers);

  Future<TestResponse> post(
    String uri, {
    Map<String, String> headers = const {},
    String body = '',
  }) =>
      request('POST', uri, headers: headers, body: Uint8List.fromList(utf8.encode(body)));

  Future<TestResponse> postJson(
    String uri,
    dynamic payload, {
    Map<String, String> headers = const {},
  }) =>
      request(
        'POST',
        uri,
        headers: {'content-type': 'application/json', 'accept': 'application/json', ...headers},
        body: Uint8List.fromList(utf8.encode(LynJson.encode(payload))),
      );

  Future<TestResponse> rpc(
    String fn, [
    dynamic args = const [],
    Map<String, String> headers = const {},
  ]) =>
      postJson(
        '/_lyn/rpc',
        {'fn': fn, 'args': args},
        headers: {'x-lyn-rpc': '1', ...headers},
      );

  /// What happened on these live channels after [since], as a page asks for it. The answer has `cursor` and `events`.
  Future<TestResponse> live(List<String> channels, {int since = 0}) =>
      get('/_lyn/live?channels=${Uri.encodeQueryComponent(channels.join(','))}&since=$since', headers: const {'accept': 'application/json'});

  Future<TestResponse> postMultipart(
    String uri, {
    Map<String, String> fields = const {},
    List<({String field, String fileName, List<int> bytes, String contentType})> files = const [],
    Map<String, String> headers = const {},
  }) {
    const boundary = '----LynDartTestBoundary987654';
    final bb = BytesBuilder();
    fields.forEach((k, v) {
      bb.add(utf8.encode(
        '--$boundary\r\nContent-Disposition: form-data; name="$k"\r\n\r\n$v\r\n',
      ));
    });
    for (final f in files) {
      bb.add(utf8.encode(
        '--$boundary\r\nContent-Disposition: form-data; name="${f.field}"; filename="${f.fileName}"\r\nContent-Type: ${f.contentType}\r\n\r\n',
      ));
      bb.add(f.bytes);
      bb.add(utf8.encode('\r\n'));
    }
    bb.add(utf8.encode('--$boundary--\r\n'));
    return request(
      'POST',
      uri,
      headers: {'content-type': 'multipart/form-data; boundary=$boundary', ...headers},
      body: bb.takeBytes(),
    );
  }
}
