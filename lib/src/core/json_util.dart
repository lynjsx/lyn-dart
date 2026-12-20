/// Safe JSON encoding for embedded <script> tags and invalid UTF-8 handling (H-27).
library;

import 'dart:convert';

class LynJson {
  /// Encodes a Dart value to JSON, replacing unpaired surrogates with U+FFFD (H-27).
  static String encode(dynamic value) {
    final clean = _sanitize(value);
    return jsonEncode(clean);
  }

  /// Encodes JSON safely for embedding inside HTML `<script type="application/json">`
  /// or JS literals (H-27): escapes `<`, `>`, `&`, `'`, U+2028, and U+2029.
  static String encodeEmbedded(dynamic value) {
    final raw = encode(value);
    return raw
        .replaceAll('<', r'\u003c')
        .replaceAll('>', r'\u003e')
        .replaceAll('&', r'\u0026')
        .replaceAll("'", r'\u0027')
        .replaceAll('\u2028', r'\u2028')
        .replaceAll('\u2029', r'\u2029');
  }

  static String quote(String s) => encodeEmbedded(s);

  /// Quotes a string for embedding as a Dart double-quoted string literal (escapes `$` -> `\$`).
  static String dartQuote(String s) => encodeEmbedded(s).replaceAll(r'$', r'\$');

  static dynamic decode(String text, {int maxDepth = 64}) {
    // V-16: reject over-deep nesting with an O(1)-memory linear pre-scan BEFORE
    // jsonDecode allocates the whole tree (a 1 MB body of `[[[...` would
    // otherwise build hundreds of thousands of nested lists first).
    _precheckDepth(text, maxDepth);
    final decoded = jsonDecode(text);
    _checkDepth(decoded, 0, maxDepth);
    return decoded;
  }

  static void _precheckDepth(String text, int maxDepth) {
    var depth = 0;
    var inStr = false;
    var escaped = false;
    for (var i = 0; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      if (inStr) {
        if (escaped) {
          escaped = false;
        } else if (c == 0x5c) {
          escaped = true; // backslash
        } else if (c == 0x22) {
          inStr = false; // closing quote
        }
        continue;
      }
      if (c == 0x22) {
        inStr = true;
      } else if (c == 0x5b || c == 0x7b) {
        // '[' or '{'
        if (++depth > maxDepth) {
          throw FormatException('JSON exceeds maximum nesting depth of $maxDepth');
        }
      } else if (c == 0x5d || c == 0x7d) {
        // ']' or '}'
        if (depth > 0) depth--;
      }
    }
  }

  static Map<String, dynamic> decodeObject(String text, {int maxDepth = 64}) {
    final d = decode(text, maxDepth: maxDepth);
    if (d is Map<String, dynamic>) return d;
    if (d is Map) {
      return d.map((k, v) => MapEntry(k.toString(), v));
    }
    throw const FormatException('Expected JSON object');
  }

  static void _checkDepth(dynamic val, int depth, int maxDepth) {
    if (depth > maxDepth) {
      throw FormatException('JSON exceeds maximum nesting depth of $maxDepth');
    }
    if (val is List) {
      for (final item in val) {
        _checkDepth(item, depth + 1, maxDepth);
      }
    } else if (val is Map) {
      for (final item in val.values) {
        _checkDepth(item, depth + 1, maxDepth);
      }
    }
  }

  static dynamic _sanitize(dynamic value) {
    if (value == null || value is bool || value is num) return value;
    if (value is String) return _sanitizeString(value);
    if (value is List) return value.map(_sanitize).toList();
    if (value is Set) return value.map(_sanitize).toList();
    if (value is Map) {
      final out = <String, dynamic>{};
      value.forEach((k, v) {
        out[_sanitizeString(k.toString())] = _sanitize(v);
      });
      return out;
    }
    if (value is DateTime) return value.toIso8601String();
    try {
      final dynamic dyn = value;
      final dynamic json = dyn.toJson();
      return _sanitize(json);
    } catch (_) {
      return _sanitizeString(value.toString());
    }
  }

  /// Substitutes lone UTF-16 surrogates with U+FFFD so JSON serialization never fails (H-27).
  static String _sanitizeString(String s) {
    var hasBad = false;
    final units = s.codeUnits;
    for (var i = 0; i < units.length; i++) {
      final u = units[i];
      if (u >= 0xD800 && u <= 0xDBFF) {
        if (i + 1 < units.length && units[i + 1] >= 0xDC00 && units[i + 1] <= 0xDFFF) {
          i++;
        } else {
          hasBad = true;
          break;
        }
      } else if (u >= 0xDC00 && u <= 0xDFFF) {
        hasBad = true;
        break;
      }
    }
    if (!hasBad) return s;
    final sb = StringBuffer();
    for (var i = 0; i < units.length; i++) {
      final u = units[i];
      if (u >= 0xD800 && u <= 0xDBFF) {
        if (i + 1 < units.length && units[i + 1] >= 0xDC00 && units[i + 1] <= 0xDFFF) {
          sb.writeCharCode(u);
          sb.writeCharCode(units[++i]);
        } else {
          sb.writeCharCode(0xFFFD);
        }
      } else if (u >= 0xDC00 && u <= 0xDFFF) {
        sb.writeCharCode(0xFFFD);
      } else {
        sb.writeCharCode(u);
      }
    }
    return sb.toString();
  }
}
