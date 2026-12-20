/// Multipart UploadedFile with magic-byte MIME sniffing, filename sanitization (H-29),
/// and safe extension derivation (finding #15).
library;

import 'dart:convert';
import 'dart:typed_data';
import '../core/crypto.dart';
import '../core/errors.dart';
import '../storage/storage.dart';

class UploadedFile {
  final String name; // Sanitized client filename (H-29)
  final String clientMime;
  final String mimeType; // Sniffed from magic bytes (finding #15)
  final Uint8List bytes;

  static const Set<String> forbiddenExtensions = {
    'dart', 'php', 'phtml', 'phar', 'pht', 'phps', 'php3', 'php4', 'php5',
    'php7', 'php8', 'htaccess', 'shtml', 'html', 'htm', 'xhtml', 'svg',
    'svgz', 'js', 'mjs', 'cjs', 'exe', 'dll', 'sh', 'bash', 'bat', 'cmd',
    'ps1', 'jsp', 'asp', 'aspx', 'cgi', 'pl', 'py', 'rb', 'wasm',
  };

  static const Map<String, String> _mimeToExt = {
    'image/png': 'png',
    'image/jpeg': 'jpg',
    'image/gif': 'gif',
    'image/webp': 'webp',
    'image/avif': 'avif',
    'application/pdf': 'pdf',
    'application/zip': 'zip',
    'application/gzip': 'gz',
    'text/plain': 'txt',
    'text/csv': 'csv',
    'application/json': 'json',
    'audio/mpeg': 'mp3',
    'video/mp4': 'mp4',
    'application/octet-stream': 'bin',
  };

  UploadedFile({
    required String originalName,
    required this.bytes,
    String clientMime = 'application/octet-stream',
  })  : name = safeName(originalName),
        clientMime = clientMime,
        mimeType = sniffMime(bytes, fallback: clientMime);

  factory UploadedFile.fake(
    String name,
    List<int> content, {
    String mime = 'application/octet-stream',
  }) =>
      UploadedFile(
        originalName: name,
        bytes: Uint8List.fromList(content),
        clientMime: mime,
      );

  int get size => bytes.length;

  /// Sanitizes a client upload filename (H-29):
  /// last segment after `/` or `\`, no control chars, no leading dots/spaces,
  /// max 200 UTF-8 bytes, fallback `upload.bin`.
  static String safeName(String raw) {
    var s = raw.replaceAll('\u0000', '');
    final slash = s.lastIndexOf('/');
    final bslash = s.lastIndexOf('\\');
    final cut = slash > bslash ? slash : bslash;
    if (cut >= 0) s = s.substring(cut + 1);
    // Strip control chars (0x00..0x1F, 0x7F)
    s = s.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
    // Strip leading dots and spaces (blocks `.htaccess`, `.env`, etc.)
    s = s.replaceFirst(RegExp(r'^[.\s]+'), '').trim();
    if (s.isEmpty || s == '.' || s == '..') return 'upload.bin';
    // Cap at 200 UTF-8 bytes
    final encoded = utf8.encode(s);
    if (encoded.length > 200) {
      s = utf8.decode(encoded.sublist(0, 200), allowMalformed: true);
    }
    return s.isEmpty ? 'upload.bin' : s;
  }

  /// Detects MIME type strictly from file magic bytes (finding #15).
  static String sniffMime(Uint8List data, {String fallback = 'application/octet-stream'}) {
    if (data.length >= 8 &&
        data[0] == 0x89 &&
        data[1] == 0x50 &&
        data[2] == 0x4E &&
        data[3] == 0x47 &&
        data[4] == 0x0D &&
        data[5] == 0x0A &&
        data[6] == 0x1A &&
        data[7] == 0x0A) {
      return 'image/png';
    }
    if (data.length >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (data.length >= 6) {
      final h6 = String.fromCharCodes(data.sublist(0, 6));
      if (h6 == 'GIF87a' || h6 == 'GIF89a') return 'image/gif';
    }
    if (data.length >= 12 &&
        String.fromCharCodes(data.sublist(0, 4)) == 'RIFF' &&
        String.fromCharCodes(data.sublist(8, 12)) == 'WEBP') {
      return 'image/webp';
    }
    if (data.length >= 4 && String.fromCharCodes(data.sublist(0, 4)) == '%PDF') {
      return 'application/pdf';
    }
    if (data.length >= 4 &&
        data[0] == 0x50 &&
        data[1] == 0x4B &&
        data[2] == 0x03 &&
        data[3] == 0x04) {
      return 'application/zip';
    }
    if (data.length >= 2 && data[0] == 0x1F && data[1] == 0x8B) {
      return 'application/gzip';
    }
    if (data.length >= 12 && String.fromCharCodes(data.sublist(4, 8)) == 'ftyp') {
      return 'video/mp4';
    }
    // Check text-based active types (HTML/SVG/PHP) so they can never masquerade as safe text/images.
    // V-20: scan a larger prefix (4 KB), strip a UTF-8/UTF-16 BOM and leading HTML
    // comments, and look for active markup anywhere in it (not just at offset 0),
    // so `<!-- x --><svg onload>`, `\uFEFF<body onload>` and comment-padded SVG are caught.
    final sampleLen = data.length < 4096 ? data.length : 4096;
    if (sampleLen > 0) {
      var raw = utf8.decode(data.sublist(0, sampleLen), allowMalformed: true);
      // Strip a leading BOM (U+FEFF survives malformed UTF-16 decodes too).
      if (raw.isNotEmpty && raw.codeUnitAt(0) == 0xFEFF) raw = raw.substring(1);
      var head = raw.trimLeft().toLowerCase();
      // Strip leading HTML comments so `<!-- ... --><svg>` is not read as plain text.
      var guard = 0;
      while (head.startsWith('<!--') && guard++ < 64) {
        final end = head.indexOf('-->');
        if (end < 0) break;
        head = head.substring(end + 3).trimLeft();
      }
      if (head.startsWith('<?php') || head.startsWith('<?=')) {
        return 'application/x-httpd-php';
      }
      // SVG anywhere in the sample (covers `<?xml ...?>` and comment padding before it).
      if (head.startsWith('<svg') || head.contains('<svg')) {
        return 'image/svg+xml';
      }
      // Any active HTML markup in the sample → treat as HTML, never as text/csv/plain.
      const htmlSignatures = [
        '<!doctype html', '<html', '<head', '<body', '<script', '<iframe',
        '<object', '<embed', '<img', '<svg', '<a ', '<base', '<link', '<meta',
      ];
      final looksHtml = head.startsWith('<!doctype html') ||
          head.startsWith('<html') ||
          head.startsWith('<head') ||
          head.startsWith('<body') ||
          head.startsWith('<script') ||
          htmlSignatures.any(head.contains);
      if (looksHtml) {
        return 'text/html';
      }
      // Check if mostly printable UTF-8 text
      var printable = true;
      for (var i = 0; i < sampleLen; i++) {
        final b = data[i];
        if (b == 0 || (b < 0x20 && b != 9 && b != 10 && b != 13)) {
          printable = false;
          break;
        }
      }
      if (printable) {
        if ((head.startsWith('{') || head.startsWith('[')) && fallback.contains('json')) {
          return 'application/json';
        }
        // V-20: never honour a client-supplied text/csv when markup is present
        // (handled above — reaching here means no `<tag` was found).
        if (fallback == 'text/csv' && !head.contains('<')) return 'text/csv';
        return 'text/plain';
      }
    }
    return 'application/octet-stream';
  }

  /// Validates upload size, sniffed MIME type, and optional extension list.
  /// Note: `image/*` explicitly EXCLUDES `image/svg+xml` (finding #15).
  void validate({
    int? maxBytes,
    List<String>? allowedMimes,
    List<String>? allowedExtensions,
  }) {
    if (maxBytes != null && size > maxBytes) {
      throw ValidationError({
        'file': ['File exceeds maximum size of $maxBytes bytes.'],
      });
    }
    if (allowedMimes != null && allowedMimes.isNotEmpty) {
      final matched = allowedMimes.any((pattern) {
        final p = pattern.trim().toLowerCase();
        final m = mimeType.toLowerCase();
        if (p == 'image/*') {
          return m.startsWith('image/') && m != 'image/svg+xml';
        }
        if (p.endsWith('/*')) {
          return m.startsWith(p.substring(0, p.length - 1));
        }
        return p == m;
      });
      if (!matched) {
        throw ValidationError({
          'file': ['File MIME type "$mimeType" is not allowed.'],
        });
      }
    }
    if (allowedExtensions != null && allowedExtensions.isNotEmpty) {
      final ext = safeExtension();
      final allowed = allowedExtensions.map((e) => e.toLowerCase().replaceFirst('.', '')).toSet();
      if (!allowed.contains(ext)) {
        throw ValidationError({
          'file': ['File extension ".$ext" is not allowed.'],
        });
      }
    }
  }

  /// Derives safe extension purely from sniffed MIME type (never executable/HTML/SVG — finding #15).
  String safeExtension() {
    final ext = _mimeToExt[mimeType.toLowerCase()] ?? 'bin';
    return forbiddenExtensions.contains(ext) ? 'bin' : ext;
  }

  /// Stores the upload under [directory] on [disk] with a randomized safe filename.
  Future<String> store(String directory, {String disk = 'local'}) async {
    final cleanDir = directory.replaceAll(RegExp(r'^/+|/+$'), '');
    final fileName = '${randomHex(16)}.${safeExtension()}';
    final relPath = cleanDir.isEmpty ? fileName : '$cleanDir/$fileName';
    await Storage.disk(disk).put(relPath, bytes, contentType: mimeType);
    return relPath;
  }
}
