/// Regression tests for the framework hardening fixes V-04, V-07, V-13, V-16
/// (from the feedback1.md white-box audit verification).
library;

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
}
