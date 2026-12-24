/// Reactive Page metadata, query parameters, status, headers, and hardened redirects (H-08, H-09).
library;

import 'dart:async';
import 'errors.dart';

class PageState {
  String titleValue = '';
  final List<String> headTags = [];
  final Map<String, String> metaTags = {};
  final Map<String, String> responseHeaders = {};
  int statusCode = 200;
  String? redirectUrl;
  int redirectStatus = 302;
  String currentPath = '/';
  Map<String, String> queryParams = const {};
  Map<String, String> routeParams = const {};
}

class Page {
  static final Object _zoneKey = Object();
  static PageState _fallback = PageState();

  static PageState get current =>
      (Zone.current[_zoneKey] as PageState?) ?? _fallback;

  static R runScoped<R>(
    R Function() fn, {
    String path = '/',
    Map<String, String> query = const {},
    Map<String, String> params = const {},
  }) {
    final state = PageState()
      ..currentPath = path
      ..queryParams = Map<String, String>.from(query)
      ..routeParams = Map<String, String>.from(params);
    return runZoned(fn, zoneValues: {_zoneKey: state});
  }

  static void reset() {
    _fallback = PageState();
  }

  static String title([String? value]) {
    if (value != null) {
      current.titleValue = value;
    }
    return current.titleValue;
  }

  static void meta(String name, String content) {
    current.metaTags[name] = content;
  }

  static void head(String html) {
    if (html.trim().isNotEmpty) {
      current.headTags.add(html);
    }
  }

  static void stylesheet(String href) {
    final safe = href.replaceAll('"', '&quot;');
    head('<link rel="stylesheet" href="$safe">');
  }

  static void script(String src, {bool defer = true}) {
    final safe = src.replaceAll('"', '&quot;');
    head('<script src="$safe"${defer ? ' defer' : ''}></script>');
  }

  static int status([int? code]) {
    if (code != null) {
      current.statusCode = code;
    }
    return current.statusCode;
  }

  static void header(String name, String value) {
    if (_hasControlChars(name) || _hasControlChars(value)) {
      throw ArgumentError('Header name/value cannot contain CR, LF, or NUL');
    }
    current.responseHeaders[name] = value;
  }

  static String get path => current.currentPath;

  static String query(String key, [String defaultValue = '']) =>
      current.queryParams[key] ?? defaultValue;

  static String param(String key, [String defaultValue = '']) =>
      current.routeParams[key] ?? defaultValue;

  static Never notFound([String message = 'Not Found']) {
    throw NotFoundException(message);
  }

  /// Validates and records a redirect (H-08 & H-09).
  /// Blocks control chars (CR/LF/NUL) and blocks external / protocol-relative /
  /// backslash open redirects unless [external] is true.
  static Never redirect(
    String url, {
    int status = 302,
    bool external = false,
  }) {
    final safe = validateRedirectUrl(url, external: external);
    current.redirectUrl = safe;
    current.redirectStatus = status;
    throw RedirectException(safe, status);
  }

  /// Convenience alias that always stays on-site (H-09).
  static Never redirectLocal(String url, {int status = 302}) =>
      redirect(url, status: status, external: false);

  /// Validates a redirect target according to H-08 and H-09.
  static String validateRedirectUrl(String url, {bool external = false}) {
    // (a tab too: browsers drop it, and `/<tab>/evil.example` is then //evil.example)
    if (url.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw ArgumentError(
        'Redirect URL cannot contain tabs, CR, LF, NUL or other control characters',
      );
    }
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Redirect URL cannot be empty');
    }
    // (browsers drop what is in front, so ` //evil.example` is //evil.example: such an address counts as another site's)
    if (!external && !url.startsWith(trimmed)) {
      throw ArgumentError('Redirect blocked: "$url" starts with a space. Pass external: true when redirecting off-site.');
    }
    if (!external) {
      // Reject protocol-relative //host, backslash /\host or \\host, or any scheme:
      if (trimmed.startsWith('//') ||
          trimmed.startsWith('/\\') ||
          trimmed.startsWith('\\') ||
          trimmed.contains('\\')) {
        throw ArgumentError(
          'Open redirect blocked: "$trimmed". Pass external: true when redirecting off-site.',
        );
      }
      if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(trimmed)) {
        throw ArgumentError(
          'External redirect blocked: "$trimmed". Pass external: true when redirecting off-site.',
        );
      }
      if (!trimmed.startsWith('/') && !trimmed.startsWith('?') && !trimmed.startsWith('#')) {
        throw ArgumentError(
          'Relative redirect must start with /, ?, or #: "$trimmed".',
        );
      }
    } else {
      // Even external redirects must never use javascript:, vbscript:, data:
      final schemeMatch = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):').firstMatch(trimmed);
      if (schemeMatch != null) {
        final scheme = schemeMatch.group(1)!.toLowerCase();
        if (scheme != 'http' && scheme != 'https') {
          throw ArgumentError('Unsafe redirect scheme "$scheme:" blocked.');
        }
      }
    }
    return trimmed;
  }

  static bool _hasControlChars(String s) => s.contains(RegExp(r'[\x00-\x08\x0a-\x1f]'));
}
