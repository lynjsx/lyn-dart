/// Hardened Storage abstraction: LocalDisk (traversal/symlink containment + HMAC signed URLs — H-03, H-30)
/// and pure-Dart AWS SigV4 S3Disk (S3, R2, MinIO via OutboundHttp — H-31).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '../config/env.dart';
import '../core/crypto.dart';
import '../http/outbound.dart';

abstract class StorageDisk {
  Future<void> put(String path, List<int> bytes, {String contentType = 'application/octet-stream'});
  Future<Uint8List?> get(String path);
  Future<bool> exists(String path);
  Future<bool> delete(String path);
  Future<List<String>> list([String prefix = '']);
  String temporaryUrl(String path, {int expiresInSeconds = 300, String method = 'GET'});
}

class LocalDisk implements StorageDisk {
  final String root;
  final String? baseUrl;
  final String? signingSecret;

  LocalDisk(
    String rootDir, {
    this.baseUrl,
    this.signingSecret,
  }) : root = Directory(rootDir).absolute.path {
    final d = Directory(root);
    if (!d.existsSync()) d.createSync(recursive: true);
  }

  /// Validates relative storage path and ensures neither path nor any existing ancestor symlink
  /// escapes [root] (H-30).
  String resolveSafePath(String rawPath) {
    if (rawPath.isEmpty ||
        rawPath.contains('\u0000') ||
        rawPath.contains('\\') ||
        rawPath.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(rawPath)) {
      throw ArgumentError('Unsafe storage path "$rawPath" (H-30)');
    }
    final segments = rawPath.split('/');
    for (final seg in segments) {
      if (seg.isEmpty || seg == '.' || seg == '..') {
        throw ArgumentError('Path traversal rejected in storage path "$rawPath" (H-30)');
      }
    }

    final realRoot = Directory(root).resolveSymbolicLinksSync();
    final full = '$realRoot${Platform.pathSeparator}${segments.join(Platform.pathSeparator)}';

    // Walk up to nearest existing ancestor and verify its resolved realpath stays inside realRoot (H-30)
    var probe = full;
    while (true) {
      final type = FileSystemEntity.typeSync(probe, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        final resolved = type == FileSystemEntityType.link
            ? Link(probe).resolveSymbolicLinksSync()
            : (type == FileSystemEntityType.directory
                ? Directory(probe).resolveSymbolicLinksSync()
                : File(probe).resolveSymbolicLinksSync());
        if (resolved != realRoot &&
            !resolved.startsWith('$realRoot${Platform.pathSeparator}')) {
          throw ArgumentError('Symlink escape rejected in storage path "$rawPath" (H-30)');
        }
        break;
      }
      final parent = File(probe).parent.path;
      if (parent == probe) break;
      probe = parent;
    }

    return full;
  }

  @override
  Future<void> put(
    String path,
    List<int> bytes, {
    String contentType = 'application/octet-stream',
  }) async {
    final target = resolveSafePath(path);
    final file = File(target);
    if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
    // Re-check symlink containment after ensuring parent exists
    resolveSafePath(path);
    await file.writeAsBytes(bytes, flush: true);
  }

  @override
  Future<Uint8List?> get(String path) async {
    final target = resolveSafePath(path);
    final file = File(target);
    if (!file.existsSync()) return null;
    return await file.readAsBytes();
  }

  @override
  Future<bool> exists(String path) async {
    final target = resolveSafePath(path);
    return File(target).existsSync();
  }

  @override
  Future<bool> delete(String path) async {
    final target = resolveSafePath(path);
    final file = File(target);
    if (!file.existsSync()) return false;
    await file.delete();
    return true;
  }

  @override
  Future<List<String>> list([String prefix = '']) async {
    final dirPath = prefix.isEmpty ? root : resolveSafePath(prefix);
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return const [];
    final realRoot = Directory(root).resolveSymbolicLinksSync();
    final out = <String>[];
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is File) {
        final resolved = entity.resolveSymbolicLinksSync();
        if (resolved.startsWith('$realRoot${Platform.pathSeparator}')) {
          out.add(
            resolved
                .substring(realRoot.length + 1)
                .replaceAll('\\', '/'),
          );
        }
      }
    }
    out.sort();
    return out;
  }

  String _requireKey() {
    final raw = signingSecret ?? Env.get('APP_KEY');
    return Env.checkSecret(raw, 'LocalDisk signing key / APP_KEY'); // H-03
  }

  @override
  String temporaryUrl(
    String path, {
    int expiresInSeconds = 300,
    String method = 'GET',
  }) {
    resolveSafePath(path);
    final key = _requireKey();
    final expires = (DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000) +
        expiresInSeconds;
    final cleanMethod = method.toUpperCase();
    final sig = hmacSha256Hex(key, '$cleanMethod:$path:$expires');
    final prefix = (baseUrl ?? '/_lyn/storage').replaceAll(RegExp(r'/$'), '');
    final encodedPath = path.split('/').map(Uri.encodeComponent).join('/');
    return '$prefix/$encodedPath?expires=$expires&sig=$sig';
  }

  bool verifySignedUrl(
    String path,
    int expires,
    String sig, {
    String method = 'GET',
  }) {
    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    if (expires <= now) return false;
    try {
      resolveSafePath(path);
    } catch (_) {
      return false;
    }
    final key = _requireKey();
    final expected = hmacSha256Hex(key, '${method.toUpperCase()}:$path:$expires');
    return timingSafeEquals(expected, sig);
  }
}

/// Pure-Dart AWS Signature V4 S3-compatible disk (Amazon S3, Cloudflare R2, MinIO).
class S3Disk implements StorageDisk {
  final String endpoint;
  final String bucket;
  final String region;
  final String accessKeyId;
  final String secretAccessKey;
  final bool pathStyle;

  S3Disk({
    required this.endpoint,
    required this.bucket,
    required this.accessKeyId,
    required this.secretAccessKey,
    this.region = 'us-east-1',
    this.pathStyle = true,
  });

  /// Percent-encoded as signatures want it: also `!*'()`, which [Uri.encodeComponent] leaves, and a space as `%20`.
  static String _encode(String text) => Uri.encodeComponent(text)
      .replaceAllMapped(RegExp(r"[!*'()]"), (m) => '%${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}');

  static String _query(Map<String, String> params) =>
      ([for (final e in params.entries) '${_encode(e.key)}=${_encode(e.value)}']..sort()).join('&');

  /// The host as the client sends it, with a port that isn't the usual one (MinIO's 9000).
  static String _hostHeader(Uri uri) => uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;

  String _encodeKey(String key) => key.split('/').where((s) => s.isNotEmpty).map(_encode).join('/');

  Uri _objectUri(String key) {
    final cleanEnd = endpoint.replaceAll(RegExp(r'/$'), '');
    final encKey = _encodeKey(key);
    if (pathStyle) {
      return Uri.parse('$cleanEnd/${Uri.encodeComponent(bucket)}/$encKey');
    }
    final u = Uri.parse(cleanEnd);
    return u.replace(host: '$bucket.${u.host}', path: '/$encKey');
  }

  Map<String, String> signHeaders({
    required String method,
    required Uri uri,
    required List<int> payload,
    String? contentType,
    DateTime? nowUtc,
  }) {
    final dt = (nowUtc ?? DateTime.now()).toUtc();
    final dateStamp =
        '${dt.year.toString().padLeft(4, '0')}${dt.month.toString().padLeft(2, '0')}${dt.day.toString().padLeft(2, '0')}';
    final amzDate =
        '${dateStamp}T${dt.hour.toString().padLeft(2, '0')}${dt.minute.toString().padLeft(2, '0')}${dt.second.toString().padLeft(2, '0')}Z';
    final payloadHash = bytesToHex(sha256Bytes(payload));
    final hostHeader = _hostHeader(uri);

    final hdrs = <String, String>{
      'host': hostHeader,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amzDate,
      if (contentType != null) 'content-type': contentType,
    };
    final sortedKeys = hdrs.keys.toList()..sort();
    final canonicalHeaders = sortedKeys.map((k) => '$k:${hdrs[k]!.trim()}\n').join();
    final signedHeaders = sortedKeys.join(';');

    final canonicalUri = uri.path.isEmpty ? '/' : uri.path;
    final canonicalQuery = _query(uri.queryParameters);

    final canonicalRequest = [
      method.toUpperCase(),
      canonicalUri,
      canonicalQuery,
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');

    final scope = '$dateStamp/$region/s3/aws4_request';
    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      scope,
      sha256Hex(canonicalRequest),
    ].join('\n');

    final kDate = hmacSha256Bytes(utf8.encode('AWS4$secretAccessKey'), utf8.encode(dateStamp));
    final kRegion = hmacSha256Bytes(kDate, utf8.encode(region));
    final kService = hmacSha256Bytes(kRegion, utf8.encode('s3'));
    final kSigning = hmacSha256Bytes(kService, utf8.encode('aws4_request'));
    final signature = bytesToHex(hmacSha256Bytes(kSigning, utf8.encode(stringToSign)));

    return {
      'Host': hostHeader,
      'x-amz-date': amzDate,
      'x-amz-content-sha256': payloadHash,
      if (contentType != null) 'Content-Type': contentType,
      'Authorization':
          'AWS4-HMAC-SHA256 Credential=$accessKeyId/$scope, SignedHeaders=$signedHeaders, Signature=$signature',
    };
  }

  @override
  Future<void> put(
    String path,
    List<int> bytes, {
    String contentType = 'application/octet-stream',
  }) async {
    final uri = _objectUri(path);
    final headers = signHeaders(
      method: 'PUT',
      uri: uri,
      payload: bytes,
      contentType: contentType,
    );
    final res = await OutboundHttp.send(
      method: 'PUT',
      url: uri.toString(),
      headers: headers,
      body: bytes,
    );
    if (!res.isOk) {
      throw StateError('S3 PUT failed (HTTP ${res.status}): ${res.body}');
    }
  }

  @override
  Future<Uint8List?> get(String path) async {
    final uri = _objectUri(path);
    final headers = signHeaders(method: 'GET', uri: uri, payload: const []);
    final res = await OutboundHttp.send(
      method: 'GET',
      url: uri.toString(),
      headers: headers,
    );
    if (res.status == 404) return null;
    if (!res.isOk) {
      throw StateError('S3 GET failed (HTTP ${res.status})');
    }
    return res.bodyBytes;
  }

  @override
  Future<bool> exists(String path) async {
    final uri = _objectUri(path);
    final headers = signHeaders(method: 'HEAD', uri: uri, payload: const []);
    final res = await OutboundHttp.send(
      method: 'HEAD',
      url: uri.toString(),
      headers: headers,
    );
    return res.isOk;
  }

  @override
  Future<bool> delete(String path) async {
    final uri = _objectUri(path);
    final headers = signHeaders(method: 'DELETE', uri: uri, payload: const []);
    final res = await OutboundHttp.send(
      method: 'DELETE',
      url: uri.toString(),
      headers: headers,
    );
    return res.isOk || res.status == 204;
  }

  static String _xmlText(String text) => text.replaceAllMapped(RegExp(r'&(?:#(\d+)|#x([0-9a-fA-F]+)|(amp|lt|gt|quot|apos));'), (m) {
        final code = m[1] != null ? int.tryParse(m[1]!) : int.tryParse(m[2] ?? '', radix: 16);
        return code != null && code <= 0x10FFFF
            ? String.fromCharCode(code)
            : const {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'"}[m[3]] ?? m[0]!;
      });

  @override
  Future<List<String>> list([String prefix = '']) async {
    final cleanEnd = endpoint.replaceAll(RegExp(r'/$'), '');
    final uri = Uri.parse(
      '$cleanEnd/${Uri.encodeComponent(bucket)}?list-type=2${prefix.isNotEmpty ? '&prefix=${_encode(prefix)}' : ''}',
    );
    final headers = signHeaders(method: 'GET', uri: uri, payload: const []);
    final res = await OutboundHttp.send(
      method: 'GET',
      url: uri.toString(),
      headers: headers,
    );
    if (!res.isOk) return const [];
    return RegExp(r'<Key>([^<]+)</Key>')
        .allMatches(res.body)
        .map((m) => _xmlText(m.group(1)!))
        .toList();
  }

  @override
  String temporaryUrl(
    String path, {
    int expiresInSeconds = 300,
    String method = 'GET',
    DateTime? nowUtc,
  }) {
    final uri = _objectUri(path);
    final dt = (nowUtc ?? DateTime.now()).toUtc();
    final dateStamp =
        '${dt.year.toString().padLeft(4, '0')}${dt.month.toString().padLeft(2, '0')}${dt.day.toString().padLeft(2, '0')}';
    final amzDate =
        '${dateStamp}T${dt.hour.toString().padLeft(2, '0')}${dt.minute.toString().padLeft(2, '0')}${dt.second.toString().padLeft(2, '0')}Z';
    final scope = '$dateStamp/$region/s3/aws4_request';
    final params = <String, String>{
      'X-Amz-Algorithm': 'AWS4-HMAC-SHA256',
      'X-Amz-Credential': '$accessKeyId/$scope',
      'X-Amz-Date': amzDate,
      'X-Amz-Expires': expiresInSeconds.toString(),
      'X-Amz-SignedHeaders': 'host',
    };
    final canonicalQuery = _query(params);
    final canonicalReq = [
      method.toUpperCase(),
      uri.path,
      canonicalQuery,
      'host:${_hostHeader(uri)}\n',
      'host',
      'UNSIGNED-PAYLOAD',
    ].join('\n');
    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      scope,
      sha256Hex(canonicalReq),
    ].join('\n');
    final kDate = hmacSha256Bytes(utf8.encode('AWS4$secretAccessKey'), utf8.encode(dateStamp));
    final kRegion = hmacSha256Bytes(kDate, utf8.encode(region));
    final kService = hmacSha256Bytes(kRegion, utf8.encode('s3'));
    final kSigning = hmacSha256Bytes(kService, utf8.encode('aws4_request'));
    final sig = bytesToHex(hmacSha256Bytes(kSigning, utf8.encode(stringToSign)));
    return '${uri.replace(query: '$canonicalQuery&X-Amz-Signature=$sig')}';
  }
}

class Storage {
  static final Map<String, StorageDisk> _disks = {};
  static String _defaultRoot = '${Directory.current.path}${Platform.pathSeparator}storage';

  static void setDefaultRoot(String rootDir) {
    _defaultRoot = Directory(rootDir).absolute.path;
    _disks.remove('local');
  }

  static void register(String name, StorageDisk disk) {
    _disks[name] = disk;
  }

  static StorageDisk disk([String name = 'local']) {
    final hit = _disks[name];
    if (hit != null) return hit;
    if (name == 'local') {
      final d = LocalDisk(_defaultRoot);
      _disks['local'] = d;
      return d;
    }
    throw ArgumentError('Storage disk "$name" is not registered.');
  }

  static void reset() {
    _disks.clear();
  }
}
