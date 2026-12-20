/// Hardened HTTP Request with raw path extraction (#4, #18), trusted proxy resolution (H-12),
/// cross-site CSRF checks (H-07, #12), and bounded multipart parsing (H-06).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '../config/env.dart';
import '../core/errors.dart';
import '../core/json_util.dart';
import 'uploaded_file.dart';

class LynRequest {
  static const int maxMultipartParts = 1000; // H-06
  static const int maxUploadBytes = 50 * 1024 * 1024; // 50 MB
  static const int maxRpcBodyBytes = 1024 * 1024; // 1 MB
  static const int maxJsonDepth = 64; // H-06

  static final List<String> _trustedProxies = [];

  final String method;
  final String rawUri;
  final String path;
  final Map<String, String> query;
  final Map<String, String> headers; // lowercased keys
  final Map<String, String> cookies;
  final Uint8List bodyBytes;
  final String remoteAddress;
  final bool isHttps;
  final Map<String, String> routeParams;
  final Map<String, dynamic> attributes;

  Map<String, String>? _formFields;
  Map<String, UploadedFile>? _files;
  bool _multipartParsed = false;

  LynRequest({
    required String method,
    required this.rawUri,
    String? path,
    Map<String, String>? query,
    Map<String, String>? headers,
    Map<String, String>? cookies,
    Uint8List? bodyBytes,
    Uint8List? rawBody,
    String? body,
    String remoteAddress = '127.0.0.1',
    String? remoteAddr,
    bool isHttps = false,
    bool? isSecure,
    Map<String, String>? routeParams,
    Map<String, dynamic>? attributes,
    Map<String, String>? formFields,
    Map<String, UploadedFile>? files,
    String? verifiedMeshClientIp,
  })  : method = method.toUpperCase(),
        path = path ?? pathOf(rawUri),
        query = query ?? queryOf(rawUri),
        headers = _normalizeHeaders(headers ?? const {}),
        cookies = cookies ?? _parseCookies(_normalizeHeaders(headers ?? const {})['cookie']),
        bodyBytes = rawBody ?? bodyBytes ?? (body != null ? Uint8List.fromList(utf8.encode(body)) : Uint8List(0)),
        remoteAddress = remoteAddr ?? remoteAddress,
        isHttps = isSecure ?? isHttps,
        routeParams = routeParams ?? <String, String>{},
        attributes = <String, dynamic>{
          ...?attributes,
          if (verifiedMeshClientIp != null) '_lyn_mesh_client_ip': verifiedMeshClientIp,
        } {
    if (formFields != null || files != null) {
      _formFields = Map<String, String>.from(formFields ?? const {});
      _files = Map<String, UploadedFile>.from(files ?? const {});
      _multipartParsed = true;
    }
  }

  Uint8List get rawBody => bodyBytes;
  String get remoteAddr => remoteAddress;
  bool get isSecure => isHttps;
  String get bodyText => utf8.decode(bodyBytes, allowMalformed: true);
  Map<String, dynamic> jsonMap({int maxDepth = maxJsonDepth}) =>
      bodyBytes.isEmpty ? <String, dynamic>{} : _parsed(() => LynJson.decodeObject(bodyText, maxDepth: maxDepth));

  static T _parsed<T>(T Function() parse) {
    try {
      return parse();
    } on FormatException catch (e) {
      throw InvalidJsonException(e);
    }
  }

  LynRequest withRouteParams(Map<String, String> params) => LynRequest(
        method: method,
        rawUri: rawUri,
        path: path,
        query: query,
        headers: headers,
        cookies: cookies,
        bodyBytes: bodyBytes,
        remoteAddress: remoteAddress,
        isHttps: isHttps,
        routeParams: params,
        attributes: attributes,
      );

  static Future<LynRequest> fromHttpRequest(HttpRequest req) async {
    final hdrs = <String, String>{};
    req.headers.forEach((name, values) {
      final lower = name.toLowerCase();
      // V-17: multiple Cookie header fields (HTTP/2) must rejoin with '; ',
      // not ', ', or the boundary cookie value is corrupted.
      hdrs[lower] = values.join(lower == 'cookie' ? '; ' : ', ');
    });
    // V-08: only multipart uploads may use the full 50 MB budget. Every other
    // request (JSON, form, GET/HEAD, 404s) is capped at maxRpcBodyBytes so an
    // unauthenticated flood cannot buffer 50 MB of RAM per connection before
    // routing. The RPC handler still enforces its own 1 MB limit downstream.
    final ctEssence =
        (hdrs['content-type'] ?? '').toLowerCase().split(';').first.trim();
    final effectiveMax =
        ctEssence == 'multipart/form-data' ? maxUploadBytes : maxRpcBodyBytes;
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in req.cast<List<int>>()) {
      total += chunk.length;
      if (total > effectiveMax) {
        throw const HttpException(413, 'Payload Too Large');
      }
      builder.add(chunk);
    }
    final peer = req.connectionInfo?.remoteAddress.address ?? '127.0.0.1';
    final proto = hdrs['x-forwarded-proto']?.toLowerCase();
    final https = req.requestedUri.scheme == 'https' ||
        (proto == 'https' && _isTrustedProxy(peer));

    return LynRequest(
      method: req.method,
      rawUri: req.uri.toString(),
      headers: hdrs,
      bodyBytes: builder.takeBytes(),
      remoteAddress: peer,
      isHttps: https,
    );
  }

  /// Extracts path from raw URI WITHOUT host-confusion (#4, #18):
  /// `//a//evil.com/` keeps `//a//evil.com/` so canonicalization redirects safely to `/a/evil.com`!
  static String pathOf(String rawUri) {
    var s = rawUri;
    // Only strip scheme+authority for HTTP/1.1 absolute-form targets (`http://host/path`)
    final absMatch = RegExp(r'^https?://[^/?#]*(.*)$', caseSensitive: false).firstMatch(s);
    if (absMatch != null) {
      s = absMatch.group(1) ?? '/';
    }
    final q = s.indexOf('?');
    if (q >= 0) s = s.substring(0, q);
    final hash = s.indexOf('#');
    if (hash >= 0) s = s.substring(0, hash);
    return s.isEmpty ? '/' : s;
  }

  static Map<String, String> queryOf(String rawUri) {
    final q = rawUri.indexOf('?');
    if (q < 0) return const {};
    var qs = rawUri.substring(q + 1);
    final hash = qs.indexOf('#');
    if (hash >= 0) qs = qs.substring(0, hash);
    if (qs.isEmpty) return const {};
    try {
      return Uri.splitQueryString(qs);
    } catch (_) {
      return const {};
    }
  }

  static void trustProxies(List<String> proxies) {
    _trustedProxies
      ..clear()
      ..addAll(proxies.map((s) => s.trim()).where((s) => s.isNotEmpty));
  }

  static void clearTrustedProxies() => _trustedProxies.clear();

  static List<String> _effectiveTrustedProxies() {
    if (_trustedProxies.isNotEmpty) return _trustedProxies;
    final envVal = Env.get('LYN_TRUSTED_PROXIES');
    if (envVal == null || envVal.trim().isEmpty) return const [];
    return envVal
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  static bool _isTrustedProxy(String ip) {
    final list = _effectiveTrustedProxies();
    if (list.isEmpty) return false;
    for (final entry in list) {
      if (entry == '*' || entry == ip) return true;
      if (entry.contains('/') && _ipInCidr(ip, entry)) return true;
    }
    return false;
  }

  /// Resolves real client IP reading X-Forwarded-For right-to-left ONLY from trusted proxies (H-12).
  /// The address that limits count by: of IPv6 only the network, as a visitor has all addresses of one.
  String get clientNetwork {
    final ip = InternetAddress.tryParse(clientIp);
    if (ip == null || ip.type != InternetAddressType.IPv6) return clientIp;
    final bytes = ip.rawAddress;
    final v4 = bytes.take(10).every((b) => b == 0) && bytes[10] == 255 && bytes[11] == 255;
    return v4 ? bytes.skip(12).join('.') : '${[for (var i = 0; i < 8; i += 2) (bytes[i] << 8 | bytes[i + 1]).toRadixString(16)].join(':')}::/64';
  }

  String get clientIp {
    // Allow isolated service mesh node to inject verified visitor IP (finding #7)
    final meshIp = attributes['_lyn_mesh_client_ip'] as String?;
    if (meshIp != null && meshIp.isNotEmpty) return meshIp;

    if (!_isTrustedProxy(remoteAddress)) return remoteAddress;
    final xff = header('x-forwarded-for');
    if (xff == null || xff.trim().isEmpty) return remoteAddress;
    final chain = xff
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    for (var i = chain.length - 1; i >= 0; i--) {
      if (!_isTrustedProxy(chain[i])) return chain[i];
    }
    return chain.isNotEmpty ? chain.first : remoteAddress;
  }

  String? header(String name) => headers[name.toLowerCase()];

  /// Headers that say the request came through a proxy, so the socket's address isn't the visitor's.
  static const Set<String> _proxyHeaders = {
    'forwarded', 'via', 'x-forwarded-for', 'x-forwarded-host', 'x-forwarded-proto', 'x-forwarded-port',
    'x-forwarded-server', 'x-real-ip', 'x-client-ip', 'true-client-ip', 'cf-connecting-ip',
  };

  /// Whether the request was made on this machine, straight to the app: a loopback peer, no proxy in between, and a local
  /// `Host` (or one of [hosts]). A reverse proxy on the same machine is a loopback peer too, for visitors from anywhere.
  bool isLocal({Iterable<String> hosts = const []}) {
    if (!isLoopbackAddress(remoteAddress)) return false;
    if (_proxyHeaders.any(headers.containsKey)) return false;
    final host = hostName;
    return host == null || isLocalHostName(host) || hosts.contains(host);
  }

  /// The name in the `Host` header, without port and brackets, in small letters. Null when there is none.
  String? get hostName {
    final raw = (header('host') ?? '').trim().toLowerCase();
    if (raw.isEmpty) return null;
    if (raw.startsWith('[')) {
      final close = raw.indexOf(']');
      return close > 1 ? raw.substring(1, close) : raw;
    }
    return ':'.allMatches(raw).length == 1 ? raw.substring(0, raw.indexOf(':')) : raw;
  }

  static bool isLocalHostName(String name) =>
      name == 'localhost' || name.endsWith('.localhost') || isLoopbackAddress(name);

  static bool isLoopbackAddress(String address) {
    final ip = InternetAddress.tryParse(address.trim());
    if (ip == null) return false;
    if (ip.isLoopback) return true;
    final raw = ip.rawAddress; // ::ffff:127.0.0.1
    return raw.length == 16 &&
        raw.take(10).every((b) => b == 0) &&
        raw[10] == 0xff &&
        raw[11] == 0xff &&
        raw[12] == 127;
  }

  String? cookie(String name) => cookies[name];

  String get body => utf8.decode(bodyBytes, allowMalformed: true);

  String get contentType => (header('content-type') ?? '').toLowerCase();

  /// The MIME essence only (before any `;` parameters), per WHATWG Fetch.
  /// V-03: CORS-safelisted types are judged on the essence, so matching the
  /// full header with `contains` let `text/plain; x=application/json` pass the
  /// JSON check with no preflight and bypass the endpoint CSRF guard.
  String get mediaType => contentType.split(';').first.trim();

  bool get isJson =>
      mediaType == 'application/json' ||
      (mediaType.contains('/') && mediaType.endsWith('+json'));

  bool get isMultipart => mediaType == 'multipart/form-data';

  dynamic json({int maxDepth = 64}) {
    if (bodyBytes.isEmpty) return null;
    return _parsed(() => LynJson.decode(body, maxDepth: maxDepth));
  }

  Map<String, dynamic> jsonObject({int maxDepth = 64}) {
    if (bodyBytes.isEmpty) return <String, dynamic>{};
    return _parsed(() => LynJson.decodeObject(body, maxDepth: maxDepth));
  }

  Map<String, String> get formFields {
    _ensureMultipartOrFormParsed();
    return _formFields ?? const {};
  }

  Map<String, UploadedFile> get files {
    _ensureMultipartOrFormParsed();
    return _files ?? const {};
  }

  UploadedFile? file(String field) => files[field];

  /// Cross-site request check (H-07, finding #12):
  /// Checks `Sec-Fetch-Site`, then `Origin` vs `Host`. `Origin: null` is treated as cross-site.
  bool isCrossSite() {
    final sfs = header('sec-fetch-site')?.trim().toLowerCase();
    if (sfs != null && sfs.isNotEmpty) {
      if (sfs != 'same-origin' && sfs != 'none') return true;
    }
    final origin = header('origin')?.trim();
    if (origin != null && origin.isNotEmpty) {
      if (origin.toLowerCase() == 'null') return true;
      final originUri = Uri.tryParse(origin);
      final host = (header('host') ?? '').trim().toLowerCase();
      if (originUri == null || host.isEmpty) return true;
      // V-17: a scheme mismatch (http Origin against an https server) is
      // cross-site, not same-origin.
      if ((originUri.scheme == 'https') != isHttps) return true;
      final originHost = _hostWithPort(originUri);
      final normHost = _normalizeHost(host, originUri.scheme);
      if (originHost != normHost) return true;
    }
    return false;
  }

  void _ensureMultipartOrFormParsed() {
    if (_multipartParsed) return;
    _multipartParsed = true;
    _formFields = <String, String>{};
    _files = <String, UploadedFile>{};

    if (mediaType == 'application/x-www-form-urlencoded') {
      try {
        _formFields!.addAll(Uri.splitQueryString(body));
      } catch (_) {}
      return;
    }

    if (!isMultipart) return;
    final bMatch = RegExp(r'boundary=(?:"([^"]+)"|([^\s;]+))', caseSensitive: false)
        .firstMatch(header('content-type') ?? '');
    if (bMatch == null) return;
    final boundary = bMatch.group(1) ?? bMatch.group(2) ?? '';
    if (boundary.isEmpty) return;

    final delim = utf8.encode('--$boundary');
    // V-08: stop scanning once we have more boundaries than we will ever parse,
    // so a body packed with millions of tiny `--a` boundaries cannot allocate a
    // huge offset list (and stall) before the maxMultipartParts cap below.
    final positions = _findAllBytes(bodyBytes, delim, maxMatches: maxMultipartParts + 2);
    var partCount = 0;

    for (var i = 0; i + 1 < positions.length; i++) {
      // H-06: Cap multipart parts at MAX_MULTIPART_PARTS (1000)
      if (partCount >= maxMultipartParts) break;
      var start = positions[i] + delim.length;
      if (start + 2 <= bodyBytes.length &&
          bodyBytes[start] == 45 &&
          bodyBytes[start + 1] == 45) {
        break; // closing `--`
      }
      if (start + 2 <= bodyBytes.length &&
          bodyBytes[start] == 13 &&
          bodyBytes[start + 1] == 10) {
        start += 2;
      } else if (start < bodyBytes.length && bodyBytes[start] == 10) {
        start += 1;
      }
      var end = positions[i + 1];
      if (end >= 2 && bodyBytes[end - 2] == 13 && bodyBytes[end - 1] == 10) {
        end -= 2;
      } else if (end >= 1 && bodyBytes[end - 1] == 10) {
        end -= 1;
      }
      if (end <= start) continue;

      final partBytes = Uint8List.sublistView(bodyBytes, start, end);
      final sep = _findBytes(partBytes, const [13, 10, 13, 10]);
      final sepLen = sep >= 0 ? 4 : 2;
      final hdrEnd = sep >= 0 ? sep : _findBytes(partBytes, const [10, 10]);
      if (hdrEnd < 0) continue;

      final hdrText = utf8.decode(Uint8List.sublistView(partBytes, 0, hdrEnd), allowMalformed: true);
      final content = Uint8List.fromList(Uint8List.sublistView(partBytes, hdrEnd + sepLen));
      partCount++;

      String? name;
      String? filename;
      var partMime = 'application/octet-stream';
      for (final line in hdrText.split(RegExp(r'\r?\n'))) {
        final lower = line.toLowerCase();
        if (lower.startsWith('content-disposition:')) {
          final nm = RegExp(r'name="([^"]*)"').firstMatch(line);
          if (nm != null) name = nm.group(1);
          final fm = RegExp(r'filename="([^"]*)"').firstMatch(line);
          if (fm != null) filename = fm.group(1);
        } else if (lower.startsWith('content-type:')) {
          partMime = line.substring(13).trim();
        }
      }
      if (name == null || name.isEmpty) continue;
      if (filename != null) {
        _files![name] = UploadedFile(
          originalName: filename,
          bytes: content,
          clientMime: partMime,
        );
      } else {
        _formFields![name] = utf8.decode(content, allowMalformed: true);
      }
    }
  }

  static Map<String, String> _normalizeHeaders(Map<String, String> input) {
    final out = <String, String>{};
    input.forEach((k, v) => out[k.toLowerCase()] = v);
    return out;
  }

  static Map<String, String> _parseCookies(String? header) {
    if (header == null || header.trim().isEmpty) return const {};
    final out = <String, String>{};
    for (final part in header.split(';')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final k = part.substring(0, eq).trim();
      final v = part.substring(eq + 1).trim();
      // V-17: first-wins. Browsers list more-specific-Path cookies first, so a
      // less-specific parent-domain cookie set by a sibling subdomain must not
      // override a host-only cookie (cookie tossing / session fixation).
      if (k.isNotEmpty && !out.containsKey(k)) {
        try {
          out[k] = Uri.decodeComponent(v);
        } catch (_) {
          out[k] = v;
        }
      }
    }
    return out;
  }

  static String _hostWithPort(Uri uri) {
    final h = uri.host.toLowerCase();
    final isDefault = (uri.scheme == 'http' && (uri.port == 80 || !uri.hasPort)) ||
        (uri.scheme == 'https' && (uri.port == 443 || !uri.hasPort));
    return isDefault ? h : '$h:${uri.port}';
  }

  static String _normalizeHost(String host, String scheme) {
    var h = host.toLowerCase();
    if (scheme == 'http' && h.endsWith(':80')) h = h.substring(0, h.length - 3);
    if (scheme == 'https' && h.endsWith(':443')) h = h.substring(0, h.length - 4);
    return h;
  }

  static bool _ipInCidr(String ip, String cidr) {
    final parts = cidr.split('/');
    if (parts.length != 2) return false;
    final prefix = int.tryParse(parts[1]);
    if (prefix == null) return false;
    final addr = InternetAddress.tryParse(ip);
    final net = InternetAddress.tryParse(parts[0]);
    if (addr == null || net == null || addr.type != net.type) return false;
    final a = addr.rawAddress;
    final b = net.rawAddress;
    final fullBytes = prefix ~/ 8;
    final remBits = prefix % 8;
    for (var i = 0; i < fullBytes && i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    if (remBits > 0 && fullBytes < a.length) {
      final mask = (0xff << (8 - remBits)) & 0xff;
      if ((a[fullBytes] & mask) != (b[fullBytes] & mask)) return false;
    }
    return true;
  }

  static int _findBytes(Uint8List haystack, List<int> needle, [int start = 0]) {
    outer:
    for (var i = start; i <= haystack.length - needle.length; i++) {
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

  static List<int> _findAllBytes(Uint8List haystack, List<int> needle,
      {int? maxMatches}) {
    final out = <int>[];
    var p = 0;
    while (p <= haystack.length - needle.length) {
      final idx = _findBytes(haystack, needle, p);
      if (idx < 0) break;
      out.add(idx);
      if (maxMatches != null && out.length >= maxMatches) break;
      p = idx + needle.length;
    }
    return out;
  }
}
