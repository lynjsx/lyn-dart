/// Regression tests for the framework hardening fixes from the feedback1.md
/// white-box audit verification: V-04/V-07/V-13/V-15/V-16 (round 1) and
/// V-02/V-11/V-12/V-20 (round 2).
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

void registerFrameworkHardeningTests() {
  group('Framework hardening (feedback1 V-04/V-07/V-13/V-16)', () {
    test('V-04: redirect validation rejects TAB, DEL and other control chars', () {
      // TAB inside a relative URL — browsers strip it, turning `/\t/evil` into
      // a protocol-relative `//evil` open redirect.
      expectThrows<ArgumentError>(() => Page.validateRedirectUrl('/\t/evil.example'));
      // TAB splitting a dangerous scheme past the scheme check.
      expectThrows<ArgumentError>(
          () => Page.validateRedirectUrl('java\tscript:alert(1)', external: true));
      // DEL (0x7f).
      expectThrows<ArgumentError>(() => Page.validateRedirectUrl('/foo\x7fbar'));
      // A clean relative URL still passes unchanged.
      expect(Page.validateRedirectUrl('/dashboard?x=1'), '/dashboard?x=1');
      // A clean https URL still passes when external.
      expect(Page.validateRedirectUrl('https://example.com/ok', external: true),
          'https://example.com/ok');
    });

    test('V-07: assetJs returns "" for missing bundles and never throws', () {
      // Many distinct bogus names must each resolve to "" (and must not be
      // cached — exercised here for correctness; the cap is in assetJs).
      for (var i = 0; i < 200; i++) {
        expect(BrowserRuntime.assetJs('missing_bundle_$i'), '');
      }
      // Sanity: a real runtime bundle still loads non-empty.
      expectTrue(BrowserRuntime.assetJs('lyn').isNotEmpty,
          'the "lyn" runtime bundle should still load');
    });

    test('V-13: a blocked rate-limit bucket survives eviction pressure', () {
      RateLimiter.reset();
      // Block the victim (maxAttempts: 1 -> second hit is refused).
      expectTrue(RateLimiter.hit('victim', maxAttempts: 1, decaySeconds: 3600).allowed);
      expectFalse(RateLimiter.hit('victim', maxAttempts: 1, decaySeconds: 3600).allowed);
      // Spray past the 10k bucket cap to force eviction.
      for (var i = 0; i < 10050; i++) {
        RateLimiter.hit('spray_$i', maxAttempts: 100, decaySeconds: 3600);
      }
      // The victim's lockout must NOT have been evicted/reset.
      expectFalse(RateLimiter.hit('victim', maxAttempts: 1, decaySeconds: 3600).allowed,
          'blocked bucket must survive eviction (V-13)');
      RateLimiter.reset();
    });

    test('V-16: JSON decode rejects over-deep nesting before allocating', () {
      final deep = '${'[' * 100}${']' * 100}'; // depth 100 > default 64
      expectThrows<FormatException>(() => LynJson.decode(deep, maxDepth: 64));
      // A shallow document still decodes normally.
      final ok = LynJson.decode('{"a":[1,2,3]}') as Map<String, dynamic>;
      expect((ok['a'] as List)[0], 1);
    });

    test('V-15: route matching tolerates malformed percent-encoding (no throw)', () {
      final router = LynRouter();
      router.addPage('/products/{sku}', 'Product',
          (props, req) async => LynNode('<p>ok</p>'));
      // `%FF` is not valid UTF-8 -> Uri.decodeComponent throws FormatException;
      // `%ZZ` is a malformed escape -> ArgumentError. Neither may escape route
      // matching (it runs again inside the error handler's _routeOf).
      final m1 = router.matchPage('/products/%FF');
      expectTrue(m1 != null, 'route must still match on %FF');
      expect(m1!.params['sku'], '%FF');
      final m2 = router.matchPage('/products/%ZZ');
      expectTrue(m2 != null, 'route must still match on %ZZ');
      expect(m2!.params['sku'], '%ZZ');
      // A well-formed param still decodes normally.
      final m3 = router.matchPage('/products/a%20b');
      expect(m3!.params['sku'], 'a b');
    });
  });

  group('Framework hardening round 2 (feedback1 V-02/V-11/V-12/V-20)', () {
    test('V-02: Html.attribute drops tag-breaking / smuggled attribute names', () {
      // Leading-space smuggling past the on*/srcdoc checks.
      expect(Html.attribute(' onclick', 'x'), '');
      expect(Html.attribute(' srcdoc', '<x>'), '');
      // Tag breakout via '>' or quotes.
      expect(Html.attribute('x><svg', '1'), '');
      expect(Html.attribute('a"b', '1'), '');
      expect(Html.attribute('a b', '1'), '');
      // A clean name still renders.
      expect(Html.attribute('data-id', '7'), ' data-id="7"');
      expect(Html.attribute('class', 'card'), ' class="card"');
    });

    test('V-02: safeUrl blocks scriptable data: URLs and <object data>', () {
      // data:image/svg+xml is scriptable -> blocked even on an image attr.
      expect(Html.safeUrl('data:image/svg+xml,<svg onload=alert(1)>', 'src'),
          'about:blank');
      // data:text/html on any attr -> blocked.
      expect(Html.safeUrl('data:text/html,<script>alert(1)</script>', 'src'),
          'about:blank');
      // Raster data: on an image attr is still allowed.
      final png = 'data:image/png;base64,iVBORw0KGgo=';
      expect(Html.safeUrl(png, 'src'), png);
      // <object data={...}> now runs through safeUrl (data is a URL attr).
      expect(Html.attribute('data', 'javascript:alert(1)'),
          ' data="about:blank"');
      // A normal https URL is untouched.
      expect(Html.safeUrl('https://example.com/a.png', 'src'),
          'https://example.com/a.png');
    });

    test('V-11: isPublicAddress rejects loopback/private/metadata/mapped', () {
      bool pub(String s) => Outbound.isPublicAddress(InternetAddress(s));
      expectFalse(pub('127.0.0.1'), 'loopback');
      expectFalse(pub('169.254.169.254'), 'cloud metadata');
      expectFalse(pub('10.0.0.5'), 'RFC1918 10/8');
      expectFalse(pub('172.16.4.4'), 'RFC1918 172.16/12');
      expectFalse(pub('192.168.1.1'), 'RFC1918 192.168/16');
      expectFalse(pub('100.100.0.1'), 'CGNAT 100.64/10');
      expectFalse(pub('::1'), 'IPv6 loopback');
      expectFalse(pub('::ffff:127.0.0.1'), 'IPv4-mapped loopback');
      expectFalse(pub('fd00::1'), 'IPv6 ULA');
      expectTrue(pub('8.8.8.8'), 'public IPv4');
      expectTrue(pub('2606:4700:4700::1111'), 'public IPv6');
    });

    test('V-11: Outbound.send refuses blocked destinations before connecting',
        () async {
      await expectThrowsAsync<OutboundBlocked>(
          () => Outbound.send('GET', 'http://127.0.0.1/'));
      await expectThrowsAsync<OutboundBlocked>(
          () => Outbound.send('GET', 'http://169.254.169.254/latest/meta-data/'));
      await expectThrowsAsync<OutboundBlocked>(
          () => Outbound.send('GET', 'http://[::ffff:127.0.0.1]/'));
    });

    test('V-12: runWithMeshUser binds the user via zone, not the session', () async {
      final user = {'id': 'svc-caller', 'name': 'Mesh'};
      await Auth.runWithMeshUser(user, () async {
        expect(Auth.user(), user);
        expectTrue(Auth.check());
      });
      // The forwarded user must NOT have been written into the session store.
      expectFalse(Session.has('_lyn_auth_user'),
          'mesh user must not persist into the session (V-12)');
    });

    test('V-12: ServiceAuth.allowedCallers parses the env allow-list', () {
      // Env.get prefers Platform.environment; this var is unset there in tests,
      // so Env.set takes effect.
      Env.set('LYN_SERVICE_ALLOWED_CALLERS', '');
      expect(ServiceAuth.allowedCallers(), null);
      Env.set('LYN_SERVICE_ALLOWED_CALLERS', ' billing , orders ,');
      final set = ServiceAuth.allowedCallers();
      expectTrue(set != null && set.contains('billing') && set.contains('orders'),
          'allow-list should be trimmed and split');
      expectFalse(set!.contains(''), 'empty entries dropped');
      // Neutralise so the allow-list does not leak into later tests.
      Env.set('LYN_SERVICE_ALLOWED_CALLERS', '');
    });

    test('V-20: sniffMime catches comment-padded / BOM-prefixed active markup', () {
      Uint8List b(String s) => Uint8List.fromList(s.codeUnits);
      // Comment before an SVG.
      expect(UploadedFile.sniffMime(b('<!-- x --><svg onload=1>')), 'image/svg+xml');
      // BOM before an HTML body tag.
      expect(UploadedFile.sniffMime(b('\uFEFF<body onload=1>')), 'text/html');
      // <html> must not be accepted as client-claimed text/csv.
      expect(UploadedFile.sniffMime(b('<html><body>x'), fallback: 'text/csv'),
          'text/html');
      // A genuine CSV is still text/csv.
      expect(UploadedFile.sniffMime(b('a,b,c\n1,2,3\n'), fallback: 'text/csv'),
          'text/csv');
      // PHP still detected.
      expect(UploadedFile.sniffMime(b('<?php echo 1;')), 'application/x-httpd-php');
    });
  });
}
