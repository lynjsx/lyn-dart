/// Server-side HTML renderer matching runtime/lyn.js and phpeir's Html.php (H-25).
library;

import 'lyn_node.dart';

class Html {
  static const Set<String> voidTags = {
    'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input',
    'link', 'meta', 'param', 'source', 'track', 'wbr',
  };

  static const Set<String> booleanAttrs = {
    'disabled', 'checked', 'selected', 'readonly', 'required',
    'multiple', 'hidden', 'open', 'autofocus', 'novalidate',
  };

  static const Set<String> urlAttrs = {
    'href', 'xlink:href', 'src', 'action', 'formaction',
    'poster', 'cite', 'srcset',
    // V-02: URL-bearing attributes that were previously unguarded.
    'data', 'background', 'ping', 'dynsrc', 'lowsrc',
  };

  static const Set<String> imageAttrs = {'src', 'poster', 'srcset'};

  // V-02: only genuine raster image data URLs are active-markup-free. SVG is
  // excluded because it can carry <script>/event handlers.
  static final RegExp _rasterDataUrl = RegExp(
    r'^data:image/(png|jpe?g|gif|webp|avif|bmp|x-icon|vnd\.microsoft\.icon)[;,]',
    caseSensitive: false,
  );

  // V-02: an HTML attribute name must look like one. Anything with whitespace,
  // '>', quotes, '=' or other tag-breaking characters is dropped entirely.
  static final RegExp _attrNameOk = RegExp(r'^[a-zA-Z_:][a-zA-Z0-9_.:-]*$');

  static const Set<String> safeSchemes = {
    'http', 'https', 'mailto', 'tel', 'sms', 'blob',
  };

  static const Set<String> stringBooleans = {
    'draggable', 'spellcheck', 'contenteditable',
  };

  static String escape(dynamic value) {
    if (value == null || value is bool) return '';
    if (value is LynNode) return value.html;
    final s = value.toString();
    final sb = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      switch (ch) {
        case '&':
          sb.write('&amp;');
        case '<':
          sb.write('&lt;');
        case '>':
          sb.write('&gt;');
        case '"':
          sb.write('&quot;');
        case "'":
          sb.write('&#039;');
        default:
          sb.write(ch);
      }
    }
    return sb.toString();
  }

  static String text(dynamic value) {
    if (value == null || value is bool) return '';
    if (value is LynNode) return value.html;
    if (value is Iterable) {
      return value.map(text).join();
    }
    return escape(value);
  }

  /// Renders a tag, its attributes, and children.
  static LynNode element(
    String tag, [
    Map<String, dynamic> attrs = const {},
    List<dynamic> children = const [],
  ]) {
    final lowerTag = tag.toLowerCase();
    final effectiveAttrs = Map<String, dynamic>.from(attrs);
    effectiveAttrs.remove('key');
    effectiveAttrs.remove('permission'); // Never leak RBAC permission attribute into HTML

    var effectiveChildren = List<dynamic>.from(children);

    // html={...}: trusted HTML marked with data-pe-html so hydration ignores inner markers
    if (effectiveAttrs.containsKey('html')) {
      final h = effectiveAttrs['html'];
      final rawHtml = h is LynNode
          ? h
          : LynNode(h == null || h == false ? '' : h.toString());
      effectiveChildren = [rawHtml];
      final rebuilt = <String, dynamic>{};
      effectiveAttrs.forEach((k, v) {
        if (k == 'html') {
          rebuilt['data-pe-html'] = true;
        } else {
          rebuilt[k] = v;
        }
      });
      effectiveAttrs
        ..clear()
        ..addAll(rebuilt);
    }

    // value={...} on <textarea>
    if (lowerTag == 'textarea' && effectiveAttrs.containsKey('value')) {
      final v = effectiveAttrs.remove('value');
      effectiveChildren = [v == null || v == false ? '' : v];
    }

    // value={...} on <select>
    if (lowerTag == 'select' && effectiveAttrs.containsKey('value')) {
      final selected = effectiveAttrs.remove('value');
      final inner = _selectOptions(renderChildren(effectiveChildren), selected);
      return LynNode('<$tag${renderAttributes(effectiveAttrs)}>$inner</$tag>');
    }

    final attrStr = renderAttributes(effectiveAttrs);
    if (voidTags.contains(lowerTag)) {
      return LynNode('<$tag$attrStr>');
    }

    if (lowerTag == 'style') {
      final css = effectiveChildren
          .map((c) => c is LynNode ? c.html : (c == null || c is bool ? '' : c.toString()))
          .join()
          .replaceAll(RegExp(r'</style', caseSensitive: false), r'<\/style');
      return LynNode('<$tag$attrStr>$css</$tag>');
    }

    final inner = renderChildren(effectiveChildren);
    return LynNode('<$tag$attrStr>$inner</$tag>');
  }

  static LynNode fragment(List<dynamic> children) =>
      LynNode(renderChildren(children));

  static String renderChildren(List<dynamic> children) {
    final sb = StringBuffer();
    for (final child in children) {
      if (child == null || child is bool) continue;
      if (child is List) {
        sb.write(renderChildren(child));
      } else if (child is Iterable) {
        sb.write(renderChildren(child.toList()));
      } else if (child is LynNode) {
        sb.write(child.html);
      } else {
        sb.write(text(child));
      }
    }
    return sb.toString();
  }

  static String renderAttributes(Map<String, dynamic> attrs) {
    final sb = StringBuffer();
    attrs.forEach((name, value) {
      sb.write(attribute(name, value));
    });
    return sb.toString();
  }

  static String normalizeAttrName(String name) {
    if (name == 'className') return 'class';
    if (name == 'htmlFor') return 'for';
    return name;
  }

  static String attribute(String rawName, dynamic value) {
    final name = normalizeAttrName(rawName);
    final lower = name.toLowerCase();

    // V-02: reject any attribute name that is not a well-formed HTML name. This
    // blocks tag-breakout keys (`x><svg>`, quotes, `=`) and leading-whitespace
    // smuggling (` onclick`, ` srcdoc`) that would otherwise slip past the
    // startsWith('on') / == 'srcdoc' checks below.
    if (!_attrNameOk.hasMatch(name)) return '';

    // Never emit inline on* handlers, srcdoc, key, or RBAC permission attributes (H-25)
    if (lower == 'key' ||
        lower == 'permission' ||
        lower == 'srcdoc' ||
        lower.startsWith('on')) {
      return '';
    }

    if (value is bool &&
        (stringBooleans.contains(lower) || lower.startsWith('aria-'))) {
      return ' $name="${value ? 'true' : 'false'}"';
    }
    if (value == null || value == false) return '';

    if (value is Map) {
      final strVal = name == 'style'
          ? styleDeclarations(value)
          : tokenListMap(value);
      if (strVal.isEmpty) return '';
      return ' $name="${escape(strVal)}"';
    }
    if (value is List) {
      final strVal = tokenList(value);
      if (strVal.isEmpty) return '';
      return ' $name="${escape(strVal)}"';
    }

    if (value == true || (booleanAttrs.contains(lower) && _truthy(value))) {
      return ' $name';
    }

    var strVal = value.toString();
    if (urlAttrs.contains(lower)) {
      strVal = safeUrl(strVal, lower);
    }
    return ' $name="${escape(strVal)}"';
  }

  /// Validates URL attributes on server with 100% parity to runtime/lyn.js (H-25).
  static String safeUrl(String url, [String? attr]) {
    final lowerAttr = attr?.toLowerCase();
    if (lowerAttr == 'srcset') {
      for (final candidate in url.split(',')) {
        final trimmed = candidate.trim();
        if (trimmed.isEmpty) continue;
        final first = trimmed.split(RegExp(r'[\t\n\f\r ]+')).first;
        if (safeUrl(first, 'src') != first) return 'about:blank';
      }
      return url;
    }

    final bare = url
        .replaceFirst(RegExp(r'^[\x00-\x20]+'), '')
        .replaceAll(RegExp(r'[\t\n\r]'), '');
    final m = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):').firstMatch(bare);
    if (m == null) return url;
    final scheme = m.group(1)!.toLowerCase();
    if (safeSchemes.contains(scheme)) return url;
    // V-02: a data: URL is only safe when it is a raster image on an image
    // attribute. data:image/svg+xml (scriptable) and data:text/html are blocked,
    // as is any data: URL on a non-image attribute such as <object data>.
    if (scheme == 'data' &&
        lowerAttr != null &&
        imageAttrs.contains(lowerAttr) &&
        _rasterDataUrl.hasMatch(bare)) {
      return url;
    }
    return 'about:blank';
  }

  static String cssEscape(String css) => css.replaceAllMapped(
        RegExp(r'\\[\s\S]?|[;{}]'),
        (m) => m.group(0)!.length == 2 ? m.group(0)! : '\\${m.group(0)!}',
      );

  static String styleDeclarations(Map<dynamic, dynamic> map) {
    final parts = <String>[];
    map.forEach((k, v) {
      if (v != null && v != false) {
        parts.add('${cssEscape(k.toString())}:${cssEscape(v.toString())}');
      }
    });
    return parts.join(';');
  }

  static String tokenList(List<dynamic> list) => list
      .where(_truthy)
      .map((v) => v.toString())
      .where((s) => s.isNotEmpty)
      .join(' ');

  static String tokenListMap(Map<dynamic, dynamic> map) {
    final out = <String>[];
    map.forEach((k, v) {
      if (_truthy(v)) {
        final ks = k.toString();
        if (RegExp(r'^\d+$').hasMatch(ks)) {
          out.add(v.toString());
        } else {
          out.add(ks);
        }
      }
    });
    return out.join(' ');
  }

  static bool _truthy(dynamic v) =>
      v != null && v != false && v != 0 && v != '';

  static String _selectOptions(String html, dynamic selected) {
    final wanted = (selected is List ? selected : [selected ?? ''])
        .map((v) => v is bool ? (v ? '1' : '') : v.toString())
        .toList();
    var found = false;
    return html.replaceAllMapped(
      RegExp(
        r'<option\b([^>]*)>(.*?)(?=</option>|<option\b|</select>|</optgroup>|$)',
        caseSensitive: false,
        dotAll: true,
      ),
      (m) {
        var attrs = (m.group(1) ?? '').replaceAll(
          RegExp(r'\sselected(?:="[^"]*")?(?=[\s>/]|$)', caseSensitive: false),
          '',
        );
        final inner = m.group(2) ?? '';
        final valMatch =
            RegExp(r'\svalue="([^"]*)"', caseSensitive: false).firstMatch(attrs);
        final val = valMatch != null
            ? _decodeEntities(valMatch.group(1)!)
            : _decodeEntities(inner.replaceAll(RegExp(r'<[^>]*>'), '')).trim();
        if (wanted.contains(val) && (!found || selected is List)) {
          found = true;
          attrs += ' selected';
        }
        return '<option$attrs>$inner';
      },
    );
  }

  static String _decodeEntities(String s) => s
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');
}
