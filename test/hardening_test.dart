/// Comprehensive Security Hardening Baseline Tests (H-01..H-35 & Feedback #3).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

class _TestUserModel extends Model {
  @override
  String get table => 'orm_users';

  @override
  List<String> get fillable => const ['name', 'email'];

  @override
  List<String> get guarded => const ['is_admin'];
}

class _FailClosedModel extends Model {
  @override
  String get table => 'orm_users';
}

class _FailingLiveTransport implements LiveTransport {
  @override
  String? get hubUrl => null;

  @override
  Future<void> publish(LiveEvent event) async {
    throw StateError('Transport down!');
  }
}

void registerHardeningTests() {
  group('Hardening Baseline (H-01..H-35)', () {
    test('H-01 & H-02: Studio & HMR refuse prod, non-loopback, DNS-rebinding Host, cross-site GET/POST, and run outside CORS', () async {
      Env.reset();
      Env.set('APP_ENV', 'local');

      final tmp = Directory.systemTemp.createTempSync('lyn_h01_');
      try {
        final cfg = LynConfig(
          root: tmp.path,
          uiDir: '${tmp.path}/ui',
          cacheDir: '${tmp.path}/.lyn-cache',
          publicDir: '${tmp.path}/public',
          storageDir: '${tmp.path}/storage',
          migrationsDir: '${tmp.path}/migrations',
          dev: true,
          studio: true,
        );
        final app = LynApp(cfg)
          ..use(const Cors(origins: ['https://evil.example'], credentials: true))
          ..hot()
          ..studio();
        final tester = AppTester(app);

        // Localhost GET overview succeeds
        final ok = await tester.get(
          '/_lyn/studio/api/overview',
          headers: const {'host': '127.0.0.1:8080'},
        );
        expect(ok.status, 200);

        // DNS rebinding Host refused
        final badHost = await tester.get(
          '/_lyn/studio/api/overview',
          headers: const {'host': 'evil.com'},
        );
        expect(badHost.status, 403);

        // Sec-Fetch-Site: cross-site refused on GET read too
        final crossSiteGet = await tester.get(
          '/_lyn/studio/api/overview',
          headers: const {'host': 'localhost:8080', 'sec-fetch-site': 'cross-site'},
        );
        expect(crossSiteGet.status, 403);

        // Non-loopback remoteAddr refused
        final nonLoopback = await app.handle(LynRequest(
          method: 'GET',
          rawUri: '/_lyn/studio/api/overview',
          headers: const {'host': 'localhost:8080'},
          remoteAddr: '203.0.113.5',
        ));
        expect(nonLoopback.status, 403);

        // Mutation without X-Lyn-Studio: 1 refused
        final noHdr = await tester.postJson(
          '/_lyn/studio/api/profiler/clear',
          const {},
          headers: const {'host': 'localhost:8080'},
        );
        expect(noHdr.status, 403);

        // Remote UI demo iframe requires Sec-Fetch-Site: same-origin
        final badDemo = await tester.get(
          '/_lyn/studio/api/ui/remote/demo',
          headers: const {'host': 'localhost:8080', 'sec-fetch-site': 'none'},
        );
        expect(badDemo.status, 403);
        final okDemo = await tester.get(
          '/_lyn/studio/api/ui/remote/demo',
          headers: const {'host': 'localhost:8080', 'sec-fetch-site': 'same-origin'},
        );
        expect(okDemo.status, 200);

        // HMR runs BEFORE global CORS (no Access-Control-Allow-Origin + refuses cross-site)
        final hmrCross = await tester.get(
          '/_lyn/hmr',
          headers: const {
            'host': 'localhost:8080',
            'origin': 'https://evil.example',
            'sec-fetch-site': 'cross-site',
          },
        );
        expect(hmrCross.status, 403);
        expect(hmrCross.header('access-control-allow-origin'), null);

        // H-02: LYN_ENV=prod / APP_ENV=production disables Studio & HMR
        Env.set('LYN_ENV', 'prod');
        expectTrue(Env.isProduction());
        expectThrows<StateError>(() => LynApp(cfg).studio());
        expectThrows<StateError>(() => LynApp(cfg).hot());
      } finally {
        Env.reset();
        tmp.deleteSync(recursive: true);
      }
    });

    test('Studio .env view hides the middle of secrets; env/reveal gives the full .env value to Studio only', () async {
      expect(Env.maskMiddle('sk_live_0123456789abcdef3f9a'), 'sk_l••••••••3f9a', 'long value keeps 4 at each end');
      expect(Env.maskMiddle('abcdefxyzyz'), 'ab••••••••yz', 'medium value keeps 2 at each end');
      expect(Env.maskMiddle('short'), '••••••••', 'short value hidden whole');
      expect(Env.maskMiddle('ééabcdefüü'), 'éé••••••••üü', 'multibyte characters are not cut');
      expect(Env.maskMiddle('😀😀abcdef😀😀'), '😀😀••••••••😀😀', 'a character outside the BMP counts once');

      Env.reset();
      Env.set('APP_ENV', 'local');
      const secret = 'sk_live_0123456789abcdef3f9a';
      final tmp = Directory.systemTemp.createTempSync('lyn_envreveal_');
      try {
        File('${tmp.path}/.env').writeAsStringSync('STRIPE_SECRET=$secret\nAPP_NAME=Studio Test\n');
        Env.load(tmp.path);
        final cfg = LynConfig(
          root: tmp.path,
          uiDir: '${tmp.path}/ui',
          cacheDir: '${tmp.path}/.lyn-cache',
          publicDir: '${tmp.path}/public',
          storageDir: '${tmp.path}/storage',
          migrationsDir: '${tmp.path}/migrations',
          dev: true,
          studio: true,
        );
        final tester = AppTester(LynApp(cfg)..studio());
        const local = {'host': '127.0.0.1:8080', 'x-lyn-studio': '1'};

        final ov = await tester.get('/_lyn/studio/api/overview', headers: local);
        expect(ov.status, 200);
        expectNotContains(ov.body, secret, 'the overview never carries the full secret');
        final rows = {
          for (final r in (ov.jsonMap()['env'] as List).cast<Map>()) r['key']: r,
        };
        expect(rows['STRIPE_SECRET']?['masked'], true, 'STRIPE_SECRET marked masked');
        expect(rows['STRIPE_SECRET']?['value'], 'sk_l••••••••3f9a', 'STRIPE_SECRET has its middle hidden');
        expect(rows['STRIPE_SECRET']?['file'], true, 'STRIPE_SECRET comes from .env');
        expect(rows['APP_NAME']?['masked'], false, 'APP_NAME not masked');
        expect(rows['APP_NAME']?['value'], 'Studio Test', 'APP_NAME shown as is');
        expect(Env.maskedMap()['STRIPE_SECRET'], '•••••• (28 chars)', 'the older maskedMap() is unchanged');

        Future<TestResponse> reveal(Map<String, String> headers, {String key = 'STRIPE_SECRET'}) =>
            tester.postJson('/_lyn/studio/api/env/reveal', {'key': key}, headers: headers);
        final shown = await reveal(local);
        expect(shown.status, 200);
        expect(shown.jsonMap()['value'], secret, 'the revealed value is the full one');
        expect((await tester.get('/_lyn/studio/api/env/reveal', headers: local)).status, 405, 'reveal refuses GET');
        expect((await reveal(const {'host': '127.0.0.1:8080'})).status, 403, 'reveal needs the X-Lyn-Studio header');
        expect((await reveal(const {...local, 'sec-fetch-site': 'cross-site'})).status, 403, 'reveal refuses another site');
        expectTrue(Platform.environment.containsKey('PATH'), 'PATH is set in the process environment');
        expect((await reveal(local, key: 'PATH')).status, 404, 'reveal gives only .env values, not the process environment');
        expect((await reveal(local, key: '')).status, 404, 'reveal needs a key');
      } finally {
        Env.reset();
        tmp.deleteSync(recursive: true);
      }
    });

    test('H-03: No default secrets; >=32 byte secret enforced in production', () {
      Env.reset();
      Env.set('APP_ENV', 'production');
      expectThrows<StateError>(() => Env.checkSecret(Env.get('APP_KEY'), 'APP_KEY'));
      Env.set('APP_KEY', 'short-key');
      expectThrows<StateError>(() => Env.checkSecret(Env.get('APP_KEY'), 'APP_KEY'));
      Env.set('APP_KEY', 'a' * 32);
      expect(Env.checkSecret(Env.get('APP_KEY'), 'APP_KEY').length, 32);
      Env.reset();
    });

    test('H-04 & H-05: Versionless health endpoint, default SecurityHeaders incl. COOP, override & opt-out', () async {
      final app = LynApp();
      app.registerPage('/', 'Home', (p, r) => LynNode('<h1>ok</h1>'));
      final t = AppTester(app);

      final health = await t.get('/_lyn/health');
      expect(health.status, 200);
      expectNotContains(health.body.toLowerCase(), 'dart');

      final page = await t.get('/');
      expect(page.header('x-content-type-options'), 'nosniff');
      expect(page.header('x-frame-options'), 'SAMEORIGIN');
      expect(page.header('cross-origin-opener-policy'), 'same-origin');

      // Override via custom SecurityHeaders
      final customApp = LynApp()
        ..use(const SecurityHeaders(overrides: {'X-Frame-Options': 'DENY'}));
      customApp.registerPage('/', 'Home', (p, r) => LynNode('ok'));
      final customRes = await AppTester(customApp).get('/');
      expect(customRes.header('x-frame-options'), 'DENY');

      // Opt-out via withoutSecurityHeaders()
      final optOut = LynApp()..withoutSecurityHeaders();
      optOut.registerPage('/', 'Home', (p, r) => LynNode('ok'));
      final optRes = await AppTester(optOut).get('/');
      expect(optRes.header('cross-origin-opener-policy'), null);
    });

    test('H-06 & H-07: RPC limits (1MB, depth 64, 100 batch), strict CSRF (Origin: null, cross-site), and endpoint CSRF', () async {
      final app = LynApp();
      app.rpc.registerFn('echo', (args, named, req) => args.isNotEmpty ? args.first : 'empty');
      app.registerEndpoint('/api/form', 'form', (req) => LynResponse.json({'ok': true}), methods: const ['POST']);
      final t = AppTester(app);

      // Missing X-Lyn-Rpc header -> 403
      final noHdr = await app.handle(LynRequest(
        method: 'POST',
        rawUri: '/_lyn/rpc',
        headers: const {'content-type': 'application/json', 'host': 'localhost'},
        body: '{"fn":"echo","args":["hi"]}',
      ));
      expect(noHdr.status, 403);

      // Non-JSON content-type -> 415
      final badCt = await app.handle(LynRequest(
        method: 'POST',
        rawUri: '/_lyn/rpc',
        headers: const {'content-type': 'text/plain', 'x-lyn-rpc': '1', 'host': 'localhost'},
        body: '{"fn":"echo","args":["hi"]}',
      ));
      expect(badCt.status, 415);

      // Origin: null -> 403
      final nullOrig = await app.handle(LynRequest(
        method: 'POST',
        rawUri: '/_lyn/rpc',
        headers: const {
          'content-type': 'application/json',
          'x-lyn-rpc': '1',
          'host': 'localhost',
          'origin': 'null',
        },
        body: '{"fn":"echo","args":["hi"]}',
      ));
      expect(nullOrig.status, 403);

      // > 1 MB payload -> 413
      final huge = Uint8List(1024 * 1024 + 16);
      final tooBig = await app.handle(LynRequest(
        method: 'POST',
        rawUri: '/_lyn/rpc',
        headers: const {'content-type': 'application/json', 'x-lyn-rpc': '1', 'host': 'localhost'},
        rawBody: huge,
      ));
      expect(tooBig.status, 413);

      // Depth > 64 -> 400
      final deep = '${'[' * 70}1${']' * 70}';
      final tooDeep = await app.handle(LynRequest(
        method: 'POST',
        rawUri: '/_lyn/rpc',
        headers: const {'content-type': 'application/json', 'x-lyn-rpc': '1', 'host': 'localhost'},
        body: '{"fn":"echo","args":[$deep]}',
      ));
      expect(tooDeep.status, 400);

      // Batch > 100 -> 400
      final batch = List.generate(101, (_) => {'fn': 'echo', 'args': ['x']});
      final bigBatch = await t.postJson(
        '/_lyn/rpc',
        {'batch': batch},
        headers: const {'x-lyn-rpc': '1', 'host': 'localhost'},
      );
      expect(bigBatch.status, 400);

      // Non-JSON cross-site POST to endpoint refused (finding #12)
      final crossForm = await app.handle(LynRequest(
        method: 'POST',
        rawUri: '/api/form',
        headers: const {
          'content-type': 'application/x-www-form-urlencoded',
          'host': 'localhost',
          'sec-fetch-site': 'cross-site',
        },
        body: 'a=1',
      ));
      expect(crossForm.status, 403);
    });

    test('H-08 & H-09: Header CR/LF/NUL rejection, Open Redirect blocks, and Canonical 308 safety (#4, #18)', () {
      // CRLF/NUL injection refused
      expectThrows<ArgumentError>(() => LynResponse.text('ok').withHeader('X-Test', 'a\r\nSet-Cookie: evil=1'));
      expectThrows<ArgumentError>(() => Page.header('X-Bad', 'foo\nbar'));

      // Open redirects blocked unless external: true
      expectThrows<ArgumentError>(() => Page.validateRedirectUrl('https://evil.com/phish'));
      expectThrows<ArgumentError>(() => Page.validateRedirectUrl('//evil.com/phish'));
      expectThrows<ArgumentError>(() => Page.validateRedirectUrl(r'/\evil.com/phish'));
      // Browsers drop a tab inside an address
      for (final to in ['/\t/evil.example', '/\t\t/evil.example', '\t/\t/evil.example', 'java\tscript:alert(1)']) {
        expectThrows<ArgumentError>(() => Page.validateRedirectUrl(to));
        expectThrows<ArgumentError>(() => LynResponse.redirect(to));
      }
      expect(Page.validateRedirectUrl('/a%09b?q=1'), '/a%09b?q=1');
      expect(Page.validateRedirectUrl('/dashboard?tab=1'), '/dashboard?tab=1');
      expect(Page.validateRedirectUrl('https://trusted.example', external: true), 'https://trusted.example');

      // Canonical 308 never emits protocol-relative or raw-backslash redirect (#4, #18)
      expect(LynRouter.canonicalRedirectPath('//a//evil.com/'), '/a/evil.com');
      final bslash = LynRouter.canonicalRedirectPath(r'/\evil.com/');
      expectTrue(bslash != null && !bslash.startsWith('//') && !bslash.contains('\\'));
      expect(LynRouter.canonicalRedirectPath('/about/'), '/about');
    });

    test('H-10: Static file serving hides dotfiles (except .well-known) and enforces realpath symlink containment', () async {
      final tmp = Directory.systemTemp.createTempSync('lyn_h10_');
      final pub = Directory('${tmp.path}/public')..createSync();
      final outside = File('${tmp.path}/secret.txt')..writeAsStringSync('TOP_SECRET');
      File('${pub.path}/.env').writeAsStringSync('SECRET=1');
      File('${pub.path}/logo.txt').writeAsStringSync('LOGO');
      Directory('${pub.path}/.well-known').createSync();
      File('${pub.path}/.well-known/security.txt').writeAsStringSync('Contact: security@example.com');
      Link('${pub.path}/escape.txt').createSync(outside.path);

      try {
        final app = LynApp(LynConfig(
          root: tmp.path,
          uiDir: '${tmp.path}/ui',
          cacheDir: '${tmp.path}/.lyn-cache',
          publicDir: pub.path,
          storageDir: '${tmp.path}/storage',
          migrationsDir: '${tmp.path}/migrations',
        ));
        final t = AppTester(app);

        expect((await t.get('/logo.txt')).status, 200);
        expect((await t.get('/.well-known/security.txt')).status, 200);
        expect((await t.get('/.env')).status, 404);
        expect((await t.get('/escape.txt')).status, 404);
      } finally {
        tmp.deleteSync(recursive: true);
      }
    });

    test('H-11 & H-12: Session Secure in prod, login rotation, logout invalidation, and right-to-left CIDR XFF', () async {
      Env.reset();
      Env.set('APP_ENV', 'production');
      try {
        final req = LynRequest(method: 'GET', rawUri: '/');
        String? firstId;
        String? rotatedId;
        await Session.withSession(req, () async {
          firstId = Session.id;
          Auth.login({'id': 1, 'name': 'Ada'});
          rotatedId = Session.id;
          expectTrue(rotatedId != firstId, 'Session ID must rotate on login');
          Auth.logout();
          expect(Auth.user(), null);
          return LynResponse.text('ok');
        });
        final res = await Session.withSession(req, () async {
          Session.put('k', 'v');
          return LynResponse.text('ok');
        });
        expectTrue(
          res.setCookies.any((c) => c.contains('HttpOnly') && c.contains('Secure')),
          'Production session cookie must have HttpOnly and Secure',
        );
      } finally {
        Env.reset();
      }

      // H-12: Trusted proxy right-to-left CIDR XFF parsing
      LynRequest.trustProxies(const ['10.0.0.0/8']);
      try {
        final r = LynRequest(
          method: 'GET',
          rawUri: '/',
          remoteAddr: '10.1.2.3',
          headers: const {'x-forwarded-for': '9.9.9.9, 198.51.100.7, 10.0.0.5'},
        );
        expect(r.clientIp, '198.51.100.7');
        final untrusted = LynRequest(
          method: 'GET',
          rawUri: '/',
          remoteAddr: '203.0.113.9',
          headers: const {'x-forwarded-for': '1.2.3.4'},
        );
        expect(untrusted.clientIp, '203.0.113.9');
      } finally {
        LynRequest.clearTrustedProxies();
      }
    });

    test('H-14..H-17: RateLimiter, PBKDF2 600k + dummy hash + typ/aud tokens + persistent revocations + OAuth PKCE S256', () async {
      Env.reset();
      Env.set('APP_KEY', 'k' * 40);

      // RateLimiter
      RateLimiter.reset();
      expectTrue(RateLimiter.hit('rl_test', maxAttempts: 2, decaySeconds: 60).allowed);
      expectTrue(RateLimiter.hit('rl_test', maxAttempts: 2, decaySeconds: 60).allowed);
      expectFalse(RateLimiter.hit('rl_test', maxAttempts: 2, decaySeconds: 60).allowed);

      // Password hashing (PBKDF2-HMAC-SHA256)
      final h = Auth.hashPassword('s3cr3t-pass!', iterations: 10000);
      expectTrue(Auth.verifyPassword('s3cr3t-pass!', h));
      expectFalse(Auth.verifyPassword('wrong', h));
      expectTrue(Auth.needsRehash(h), 'Lower iteration hash must signal needsRehash');
      Auth.verifyDummyPassword('anything'); // runs constant-time dummy hash without throwing

      // Stateless token with typ + aud + persistent FileTokenRevocations
      final revDir = Directory.systemTemp.createTempSync('lyn_rev_');
      try {
        Auth.useRevocationStore(FileTokenRevocations(revDir.path));
        final tok = Auth.issueToken({'sub': 'u1', 'role': 'admin'}, audience: 'api');
        final claims = Auth.verifyToken(tok, expectedAudience: 'api');
        expect(claims?['sub'], 'u1');
        expect(claims?['typ'], Auth.tokenAccess);
        // Wrong audience or wrong typ refused
        expect(Auth.verifyToken(tok, expectedAudience: 'other'), null);
        expect(Auth.verifyToken(tok, expectedType: 'lyn-oauth-state'), null);
        // Revoke token -> refused even across new FileTokenRevocations instance
        Auth.revokeToken(tok);
        Auth.useRevocationStore(FileTokenRevocations(revDir.path));
        expect(Auth.verifyToken(tok, expectedAudience: 'api'), null);
      } finally {
        Auth.useRevocationStore(MemoryTokenRevocations());
        revDir.deleteSync(recursive: true);
      }

      // OAuth PKCE S256 & verified-only email extraction (finding #6 & H-17)
      OAuth.reset();
      OAuth.registerGitHub(
        clientId: 'cid',
        clientSecret: 'csec',
        redirectUri: 'https://app.example/cb',
      );
      final authStart = OAuth.begin('github');
      expectContains(authStart.url, 'code_challenge_method=S256');
      expectContains(authStart.url, 'state=');
      final verifier = OAuth.verifyState('github', authStart.state, authStart.stateCookie.value);
      expectTrue(verifier.length >= 32);

      // Auth access token MUST NOT verify as OAuth state cookie!
      final fakeState = Auth.issueToken({'p': 'github', 's': authStart.state, 'v': 'abc'});
      expectThrows<StateError>(() => OAuth.verifyState('github', authStart.state, fakeState));

      // Unverified Google email must be ignored; Microsoft mail/UPN never trusted as verified (nOAuth #6)
      final gUser = await OAuth.normalizeUser('google', {
        'sub': '123',
        'name': 'Eve',
        'email': 'spoof@example.com',
        'email_verified': false,
      });
      expect(gUser.email, null);
      final msUser = await OAuth.normalizeUser('microsoft', {
        'id': 'ms-1',
        'displayName': 'Tenant User',
        'mail': 'spoof@tenant.example',
      });
      expect(msUser.email, null);
      Env.reset();
    });

    test('H-18: Pure-Dart Ed25519 + ServiceAuth HMAC/Ed25519 + default-ON replay cache + no APP_KEY fallback', () {
      Env.reset();
      ServiceAuth.resetReplayCache();

      // RFC 8032 pure-Dart Ed25519 sign & verify
      final kp = Ed25519.generateKeyPair();
      final msg = Uint8List.fromList(utf8.encode('hello-mesh'));
      final sig = Ed25519.sign(kp.seed, msg);
      expectTrue(Ed25519.verify(kp.publicKey, msg, sig));
      final tampered = Uint8List.fromList(utf8.encode('hello-mesh!'));
      expectFalse(Ed25519.verify(kp.publicKey, tampered, sig));

      // Ed25519 ServiceAuth + replay rejection
      Env.set('LYN_SERVICE_SIGNING_KEY', kp.seedBase64Url);
      Env.set('LYN_SERVICE_PUBLIC_KEYS', 'gateway:${kp.publicKeyBase64Url}');
      final body = '{"fn":"charge","args":[1]}';
      final tok = ServiceAuth.issue(
        callerService: 'gateway',
        targetService: 'billing',
        rawBody: body,
        clientIp: '198.51.100.42',
        user: {'id': 7},
      );
      final claims = ServiceAuth.verify(
        token: tok,
        expectedTargetService: 'billing',
        rawBody: body,
      );
      expect(claims.callerService, 'gateway');
      expect(claims.clientIp, '198.51.100.42');
      expect(claims.user?['id'], 7);

      // Exact replay MUST be rejected (default-ON replay cache)
      expectThrows<RpcError>(() => ServiceAuth.verify(
            token: tok,
            expectedTargetService: 'billing',
            rawBody: body,
          ));

      // Body tamper rejected
      final tok2 = ServiceAuth.issue(
        callerService: 'gateway',
        targetService: 'billing',
        rawBody: body,
      );
      expectThrows<RpcError>(() => ServiceAuth.verify(
            token: tok2,
            expectedTargetService: 'billing',
            rawBody: '{"fn":"charge","args":[9999]}',
          ));

      // Finding #10: Never falls back to APP_KEY
      Env.reset();
      Env.set('APP_KEY', 'z' * 40);
      expectThrows<StateError>(() => ServiceAuth.issue(
            callerService: 'gateway',
            targetService: 'billing',
            rawBody: body,
          ));
      Env.reset();
    });

    test('H-19: Live deny-by-default channels, max 32 cap, ETag 304, SSE stream, and transport failure safety', () async {
      Live.reset();
      final app = LynApp();
      final t = AppTester(app);

      expect((await t.get('/_lyn/live')).status, 400);
      expect((await t.get('/_lyn/live?channels=secret')).status, 403);
      final many = List.generate(33, (i) => 'c$i').join(',');
      expect((await t.get('/_lyn/live?channels=$many')).status, 400);

      Live.allow('orders');
      Live.publish('orders', {'id': 42});
      final poll1 = await t.get('/_lyn/live?channels=orders&since=0');
      expect(poll1.status, 200);
      final etag = poll1.header('etag');
      expectTrue(etag != null && etag.isNotEmpty);

      final cur = (poll1.json() as Map)['cursor'];
      final poll304 = await t.get(
        '/_lyn/live?channels=orders&since=$cur',
        headers: {'if-none-match': etag!},
      );
      expect(poll304.status, 304);

      final sse = await t.get('/_lyn/live?channels=orders&since=0&stream=1');
      expect(sse.status, 200);
      expectContains(sse.header('content-type') ?? '', 'text/event-stream');

      // Finding #23: failing transport never throws after DB write
      Live.useTransport(_FailingLiveTransport());
      Live.publish('orders', {'id': 43});
      Live.reset();
    });

    test('H-20..H-23: Real SQLite3 FFI, transactions, fail-closed ORM Model, SQL identifier safety, Validator', () {
      Db.disconnectAll();
      Db.connect('sqlite::memory:');
      try {
        Schema.create('orm_users', (t) {
          t.id();
          t.string('name', 120);
          t.string('email', 160);
          t.integer('is_admin').defaultValue(0);
        });

        Db.transaction(() {
          Db.table('orm_users').insert({'name': 'Alice', 'email': 'alice@example.com', 'is_admin': 0});
        });
        expect(Db.table('orm_users').count(), 1);
        expectThrows<StateError>(() {
          Db.transaction(() {
            Db.table('orm_users').insert({'name': 'RolledBack', 'email': 'rb@example.com'});
            throw StateError('abort');
          });
        });
        expect(Db.table('orm_users').count(), 1);

        // H-20: Fail-closed default guarded=['*']
        final fc = _FailClosedModel();
        fc.fill({'name': 'Hacker', 'is_admin': 1});
        expectTrue(fc.toMap().isEmpty, 'Default guarded=["*"] must block all mass assignment');

        // H-20: Case & whitespace bypass (' is_admin', 'IS_ADMIN') blocked
        final m = _TestUserModel();
        m.fill({'name': 'Bob', 'email': 'bob@example.com', ' is_admin': 1, 'IS_ADMIN': 1});
        expect(m['name'], 'Bob');
        expectFalse(m.toMap().containsKey('is_admin'));
        expectFalse(m.toMap().containsKey(' is_admin'));
        expectFalse(m.toMap().containsKey('IS_ADMIN'));

        // H-22: Strict SQL identifier validation
        expectThrows<ArgumentError>(() => Db.table('orm_users; DROP TABLE orm_users--').get());
        expectThrows<ArgumentError>(() => Db.table('orm_users').orderBy('id; DROP TABLE orm_users').get());

        // H-23: Validator numeric bounds + unknown rule throw
        expectThrows<ValidationError>(() => Validator.validate(
              {'age': '100'},
              {'age': 'required|integer|max:50'},
            ));
        final valid = Validator.validate(
          {'age': '25', 'extra': 'ignored'},
          {'age': 'required|integer|between:18,65'},
        );
        expect(valid, {'age': 25});
        expectThrows<ArgumentError>(() => Validator.validate({'x': 'a'}, {'x': 'nonexistent_rule'}));
      } finally {
        Db.disconnectAll();
      }
    });

    test('H-25..H-31: XSS safeUrl/srcset, LynJson embedded escaping, Mail RFC5322 & SMTP dot-stuffing/EHLO, Upload sniffing, LocalDisk containment & S3 SigV4', () async {
      // H-25: safeUrl & srcset (matches phpeir's Html::safeUrl -> 'about:blank' for blocked schemes)
      expect(Html.safeUrl('javascript:alert(1)', 'href'), 'about:blank');
      expect(Html.safeUrl('vbscript:msgbox(1)', 'href'), 'about:blank');
      expect(Html.safeUrl('data:text/html,<script>alert(1)</script>', 'href'), 'about:blank');
      expect(Html.safeUrl('data:image/png;base64,AAAA', 'href'), 'about:blank');
      expect(Html.safeUrl('data:image/png;base64,AAAA', 'src'), 'data:image/png;base64,AAAA');
      expect(Html.safeUrl('https://cdn.test/a.png 1x, javascript:alert(1) 2x', 'srcset'), 'about:blank');
      expect(Html.safeUrl('https://cdn.test/a.png 1x, https://cdn.test/b.png 2x', 'srcset'), 'https://cdn.test/a.png 1x, https://cdn.test/b.png 2x');

      // H-27: Embedded JSON escaping (</script>, U+2028/2029, lone surrogate)
      final enc = LynJson.encodeEmbedded({'x': '</script>\u2028\u2029', 'bad': String.fromCharCode(0xD800)});
      expectNotContains(enc, '</script>');
      expectContains(enc, r'\u003c/script\u003e');
      expectContains(enc, r'\u2028');
      expectContains(enc, '\uFFFD');

      // H-28, #8 & #17: Mail display-name RFC 5322 escaping, EHLO strict parser, CR/LF/CRLF dot-stuffing
      final hdr = MailAddress('alice@example.com', 'Evil "Boss" <x@y>').format();
      expectContains(hdr, r'\"Boss\"');
      expectThrows<ArgumentError>(() => MailAddress('a@b.com\r\nBcc: c@d.com'));
      final stuffed = SmtpTransport.dataSection('line1\r.hidden\n.also\r\n.normal');
      expectContains(stuffed, '\r\n..hidden\r\n..also\r\n..normal');
      final caps = SmtpTransport.parseEhloCapabilities(['250-starttls.mail.test', '250 SIZE 1024']);
      expectFalse(caps.contains('STARTTLS'), 'Hostname containing starttls must NOT match STARTTLS capability (#8)');

      // H-29: Upload filename sanitization & magic-byte MIME sniffing
      final fakePng = UploadedFile(
        originalName: '../../.htaccess',
        clientMime: 'image/png',
        bytes: Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0]),
      );
      expect(fakePng.mimeType, 'image/png');
      expectFalse(fakePng.name.contains('..'));
      expectFalse(fakePng.name.startsWith('.'));

      final svgDisguised = UploadedFile(
        originalName: 'evil.png',
        clientMime: 'image/png',
        bytes: Uint8List.fromList(utf8.encode('<svg onload="alert(1)"></svg>')),
      );
      expectThrows<ValidationError>(() => svgDisguised.validate(allowedMimes: const ['image/*']));

      // H-30: LocalDisk symlink escape rejection + HMAC signed URLs
      Env.set('APP_KEY', 's' * 40);
      final tmp = Directory.systemTemp.createTempSync('lyn_disk_');
      final outside = File('${tmp.path}/outside.txt')..writeAsStringSync('SECRET');
      final root = Directory('${tmp.path}/store')..createSync();
      Link('${root.path}/sym.txt').createSync(outside.path);
      try {
        final disk = LocalDisk(root.path);
        await expectThrowsAsync<ArgumentError>(() => disk.get('sym.txt'));
        await disk.put('ok.txt', utf8.encode('hello'));
        final fetched = await disk.get('ok.txt');
        expect(utf8.decode(fetched!), 'hello');
        final url = disk.temporaryUrl('ok.txt');
        final q = Uri.parse('https://app.test$url').queryParameters;
        expectTrue(disk.verifySignedUrl('ok.txt', int.parse(q['expires']!), q['sig']!));
      } finally {
        Env.reset();
        tmp.deleteSync(recursive: true);
      }

      // H-31: S3 SigV4 authorization header
      final s3 = S3Disk(
        endpoint: 'https://s3.us-east-1.amazonaws.com',
        bucket: 'my-bucket',
        region: 'us-east-1',
        accessKeyId: 'AKIAEXAMPLE',
        secretAccessKey: 'SECRETKEY',
      );
      final signed = s3.signHeaders(
        method: 'GET',
        uri: Uri.parse('https://s3.us-east-1.amazonaws.com/my-bucket/docs/report.pdf'),
        payload: const [],
        nowUtc: DateTime.utc(2026, 1, 2, 3, 4, 5),
      );
      expectContains(signed['Authorization'] ?? '', 'AWS4-HMAC-SHA256');
      expectTrue(signed.containsKey('x-amz-date'));
    });
  });
}
