/// What the batteries do at their edges: sign-in with other sites, storage, validation, models, tokens, CORS, context, calls of
/// server functions, between services, and in somebody else's server.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/cli/cli.dart';
import 'harness.dart';

class _Shelf extends Model {
  @override
  String get table => 'shelves';
  @override
  List<String> get fillable => const ['name', 'open', 'size', 'weight', 'tags'];
  @override
  Map<String, String> get casts => const {'open': 'bool', 'size': 'int', 'weight': 'double', 'tags': 'json'};
  @override
  List<String> get hidden => const ['Secret'];
  @override
  bool get softDeletes => true;
  @override
  bool get timestamps => true;
  @override
  Map<String, RelationDef> get relations => {
        'books': RelationDef(kind: RelationKind.hasMany, factory: _Volume.new, foreignKey: 'shelf_id', localKey: 'id'),
        'first': RelationDef(kind: RelationKind.hasOne, factory: _Volume.new, foreignKey: 'shelf_id', localKey: 'id'),
      };
}

class _Volume extends Model {
  @override
  String get table => 'volumes';
  @override
  List<String> get guarded => const [];
  @override
  Map<String, RelationDef> get relations => {
        'shelf': RelationDef(kind: RelationKind.belongsTo, factory: _Shelf.new, foreignKey: 'id', localKey: 'shelf_id'),
        'readers': RelationDef(
            kind: RelationKind.belongsToMany, factory: _Reader.new, foreignKey: 'volume_id', localKey: 'id', pivotTable: 'loans', relatedPivotKey: 'reader_id'),
      };
}

class _Reader extends Model {
  @override
  String get table => 'readers';
}

OutboundResponse _answer(Object? body, [int status = 200]) =>
    OutboundResponse(status: status, headers: const {}, bodyBytes: Uint8List.fromList(utf8.encode(body is String ? body : jsonEncode(body))));

LynRequest _request(String path, {String method = 'GET', Map<String, String> headers = const {}, Object? json, String remoteAddr = '127.0.0.1'}) => LynRequest(
      method: method,
      rawUri: path,
      headers: {if (json != null) ...{'content-type': 'application/json', 'x-lyn-rpc': '1'}, ...headers},
      rawBody: json == null ? null : Uint8List.fromList(utf8.encode(jsonEncode(json))),
      remoteAddr: remoteAddr,
    );

Future<T> _session<T>(Future<T> Function() act) async {
  late T result;
  await Session.withSession(_request('/'), () async {
    result = await act();
    return LynResponse.text('');
  });
  return result;
}

Future<(int, dynamic)> _call(ServerRegistry registry, Object? json, {Map<String, String> headers = const {}, String method = 'POST', String remoteAddr = '127.0.0.1'}) async {
  final res = await registry.handleRpc(_request('/_lyn/rpc', method: method, json: json, headers: headers, remoteAddr: remoteAddr));
  return (res.status, jsonDecode(res.body));
}

void registerBatteriesTests() {
  group('Batteries', () {
    test('OAuth: the way back takes only its own state, exchanges the code with the verifier, and trusts only verified addresses', () async {
      final asked = <(String, String, Map<String, String>, String)>[];
      Object? tokens = {'access_token': 'T1'};
      Object? person = {'sub': 'u1', 'name': 'Kim', 'email': 'kim@x.example', 'email_verified': true, 'picture': 'p.png'};
      Object? emails = const [];
      var status = (200, 200, 200);
      Outbound.fake((method, url, headers, body) {
        asked.add((method, url, headers, utf8.decode(body)));
        if (url.endsWith('/user/emails')) return _answer(emails, status.$3);
        return method == 'POST' ? _answer(tokens, status.$1) : _answer(person, status.$2);
      });
      OAuth.setStateSecret('s' * 40);
      const id = 'client', secret = 'hidden', back = 'https://app.example/back';
      OAuth.registerGoogle(clientId: id, clientSecret: secret, redirectUri: back);
      OAuth.registerGitHub(clientId: id, clientSecret: secret, redirectUri: back);
      OAuth.registerDiscord(clientId: id, clientSecret: secret, redirectUri: back);
      OAuth.registerMicrosoft(clientId: id, clientSecret: secret, redirectUri: back, tenant: 'acme');
      Future<OAuthUser> comeBack(String provider, {String? startedAt, String? code = 'C1', String Function(String cookie)? cookie, String? state}) {
        final start = OAuth.begin(startedAt ?? provider);
        final query = {if (code != null) 'code': code, 'state': state ?? start.state};
        final sent = cookie == null ? start.stateCookie.value : cookie(start.stateCookie.value);
        return OAuth.handleCallback(provider, _request('/back?${Uri(queryParameters: query).query}', headers: {'cookie': '${OAuth.stateCookieName}=$sent'}));
      }

      try {
        for (final (provider, host) in [('google', 'accounts.google.com'), ('github', 'github.com'), ('discord', 'discord.com'), ('microsoft', 'login.microsoftonline.com')]) {
          final start = OAuth.begin(provider);
          final url = Uri.parse(start.url);
          expect([url.host, url.queryParameters['redirect_uri'], url.queryParameters['state'], url.queryParameters['code_challenge_method']], [host, back, start.state, 'S256']);
          expectNotContains(start.url, secret);
        }
        expectContains(OAuth.begin('microsoft').url, '/acme/oauth2/v2.0/authorize');
        expectThrows<StateError>(() => OAuth.begin('nobody'));
        await expectThrowsAsync<StateError>(() => OAuth.handleCallback('nobody', _request('/back')));

        final kim = await comeBack('google');
        expect(kim.toMap(), {'provider': 'google', 'id': 'u1', 'name': 'Kim', 'email': 'kim@x.example', 'unverifiedEmail': null, 'avatar': 'p.png'});
        final exchange = Uri.splitQueryString(asked[0].$4);
        expect([asked[0].$1, asked[0].$2, exchange['code'], exchange['client_secret'], exchange['grant_type']], ['POST', 'https://oauth2.googleapis.com/token', 'C1', secret, 'authorization_code']);
        expectTrue(exchange['code_verifier']!.length >= 43, 'the verifier of the sign-in goes along');
        expect(asked[1].$3['Authorization'], 'Bearer T1');
        asked.clear();

        // Nothing is asked of the provider for a state that isn't this browser's and this provider's
        for (final (what, attempt) in <(String, Future<Object?> Function())>[
          ('no code', () => comeBack('google', code: null)),
          ('an empty code', () => comeBack('google', code: '')),
          ('no state', () => comeBack('google', state: '')),
          ("another browser's state", () => comeBack('google', state: OAuth.begin('google').state)),
          ('no cookie', () => comeBack('google', cookie: (_) => '')),
          ('a cookie of one part', () => comeBack('google', cookie: (c) => c.replaceAll('.', ''))),
          ('a cookie of three parts', () => comeBack('google', cookie: (c) => '$c.x')),
          ('a changed cookie', () => comeBack('google', cookie: (c) => 'e30${c.substring(c.indexOf('.'))}')),
          ("another provider's state", () => comeBack('google', startedAt: 'github')),
        ]) {
          await expectThrowsAsync<StateError>(attempt, what);
        }
        expect(asked, <Object>[]);

        // Ten minutes later, or signed for another purpose, it is over
        String own(Map<String, Object> claims) {
          final body = base64UrlEncodeNoPad(utf8.encode(jsonEncode({'typ': OAuth.stateType, 'p': 'google', 's': 'n1', 'v': 'v1', 'exp': 9999999999, ...claims})));
          return '$body.${hmacSha256Base64Url('s' * 40, body)}';
        }

        expect(OAuth.verifyState('google', 'n1', own({})), 'v1');
        for (final claims in [{'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 - 1}, {'typ': 'access'}, {'p': 'github'}, {'s': 'n2'}]) {
          expectThrows<StateError>(() => OAuth.verifyState('google', 'n1', own(claims)), '$claims');
        }
        expectThrows<StateError>(() => OAuth.verifyState('google', null, own({})));

        // The provider refuses, or says nothing of use
        status = (400, 200, 200);
        expectContains('${await expectThrowsAsync<StateError>(() => comeBack('google'))}', 'HTTP 400');
        status = (200, 401, 200);
        expectContains('${await expectThrowsAsync<StateError>(() => comeBack('google'))}', 'HTTP 401');
        status = (200, 200, 200);
        tokens = const {'error': 'no'};
        await expectThrowsAsync<StateError>(() => comeBack('google'));
        tokens = {'access_token': 'T1'};

        Future<List<String?>> mail(String provider) async {
          final user = await comeBack(provider);
          return [user.email, user.unverifiedEmail];
        }

        person = {'sub': 'u1', 'email': 'kim@x.example', 'email_verified': false};
        expect(await mail('google'), [null, 'kim@x.example']);
        person = {'id': 5, 'username': 'kim', 'email': 'kim@x.example', 'verified': true};
        expect(await mail('discord'), ['kim@x.example', null]);
        person = {'id': 5, 'email': 'kim@x.example'};
        expect(await mail('discord'), [null, 'kim@x.example']);
        person = {'id': 5, 'mail': 'boss@acme.example'};
        expect(await mail('microsoft'), [null, 'boss@acme.example']);
        // GitHub's own list decides, not the profile
        person = {'id': 5, 'login': 'kim', 'email': 'shown@x.example'};
        emails = [{'email': 'a@x.example', 'verified': true}, {'email': 'b@x.example', 'verified': true, 'primary': true}];
        expect(await mail('github'), ['b@x.example', null]);
        emails = [{'email': 'a@x.example', 'primary': true}, {'email': 'b@x.example', 'verified': true}];
        expect(await mail('github'), ['b@x.example', null]);
        emails = [{'email': 'a@x.example', 'primary': true}];
        expect(await mail('github'), [null, 'a@x.example']);
        emails = 'not a list';
        expect(await mail('github'), [null, 'shown@x.example']);
        status = (200, 200, 403);
        expect(await mail('github'), [null, 'shown@x.example']);
        // Another provider's addresses count when it says so, or when the app trusts it
        for (final trusted in [false, true]) {
          OAuth.registerProvider(OAuthProviderConfig(name: 'Acme', clientId: id, clientSecret: secret, redirectUri: back, authorizeUrl: 'https://acme.example/a',
              tokenUrl: 'https://acme.example/t', userInfoUrl: 'https://acme.example/u', scopes: const ['openid'], emailVerified: trusted));
          person = {'sub': 'u1', 'email': 'kim@x.example'};
          expect(await mail('acme'), trusted ? ['kim@x.example', null] : [null, 'kim@x.example']);
        }
      } finally {
        Outbound.fake(null);
        OAuth.reset();
      }
    });

    test('S3: signatures are those of the AWS documentation, also for names with special characters and for a port', () async {
      S3Disk disk({String endpoint = 'https://s3.amazonaws.com', String bucket = 'examplebucket', bool pathStyle = false}) => S3Disk(
          endpoint: endpoint, bucket: bucket, pathStyle: pathStyle, accessKeyId: 'AKIAIOSFODNN7EXAMPLE', secretAccessKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY');
      final then = DateTime.utc(2013, 5, 24);
      // docs.aws.amazon.com/AmazonS3/latest/API/sigv4-query-string-auth.html and sig-v4-header-based-auth.html
      expectContains(disk().temporaryUrl('test.txt', expiresInSeconds: 86400, nowUtc: then), 'https://examplebucket.s3.amazonaws.com/test.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256&');
      expectContains(disk().temporaryUrl('test.txt', expiresInSeconds: 86400, nowUtc: then), '&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404');
      final listed = disk().signHeaders(method: 'GET', uri: Uri.parse('https://examplebucket.s3.amazonaws.com/?max-keys=2&prefix=J'), payload: const [], nowUtc: then);
      expectContains(listed['Authorization']!, 'Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7');

      final minio = disk(endpoint: 'http://127.0.0.1:9000/', bucket: 'media', pathStyle: true);
      // The server signs the address it got: everything but letters, digits and -._~ is percent-encoded in it
      final sent = <(String, String, Map<String, String>, int)>[];
      Object? answer = '';
      var status = 200;
      Outbound.fake((method, url, headers, body) {
        sent.add((method, url, headers, body.length));
        return _answer(answer, status);
      });
      try {
        await minio.put("my photos/über (1)!*'.png", [1, 2, 3], contentType: 'image/png');
        expect([sent[0].$1, sent[0].$2, sent[0].$4], ['PUT', 'http://127.0.0.1:9000/media/my%20photos/%C3%BCber%20%281%29%21%2A%27.png', 3]);
        expect([sent[0].$3['Host'], sent[0].$3['Content-Type']], ['127.0.0.1:9000', 'image/png']);
        // A link for this server is signed for the host with its port, as the browser sends it
        final link = Uri.parse(minio.temporaryUrl('a.txt', nowUtc: then));
        expect(link.authority, '127.0.0.1:9000');
        expectFalse(link.queryParameters['X-Amz-Signature'] ==
            Uri.parse(disk(endpoint: 'http://127.0.0.1', bucket: 'media', pathStyle: true).temporaryUrl('a.txt', nowUtc: then)).queryParameters['X-Amz-Signature']);
        sent.clear();
        answer = '<ListBucketResult><Contents><Key>a &amp; b/&#252;.txt</Key></Contents><Contents><Key>c&#x21;&lt;</Key></Contents></ListBucketResult>';
        expect(await minio.list('a & b/'), ['a & b/ü.txt', 'c!<']);
        expect(sent[0].$2, 'http://127.0.0.1:9000/media?list-type=2&prefix=a%20%26%20b%2F');
        answer = 'hello';
        expect([utf8.decode((await minio.get('a.txt'))!), await minio.exists('a.txt'), await minio.delete('a.txt')], ['hello', true, true]);
        expect([for (final s in sent.skip(1)) s.$1], ['GET', 'HEAD', 'DELETE']);
        status = 404;
        expect([await minio.get('a.txt'), await minio.exists('a.txt'), await minio.delete('a.txt'), await minio.list()], [null, false, false, <String>[]]);
        status = 403;
        await expectThrowsAsync<StateError>(() => minio.get('a.txt'));
        await expectThrowsAsync<StateError>(() => minio.put('a.txt', const []));
      } finally {
        Outbound.fake(null);
      }
    });

    test('a local disk stays in its folder, lists what is in it, and its links end', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_disk_');
      try {
        final disk = LocalDisk('${dir.path}/files', baseUrl: '/files/', signingSecret: 'k' * 40);
        for (final path in ['', '/etc/passwd', '../x', 'a/../../x', 'a//b', './a', r'a\b', 'C:/x', 'a\u0000b']) {
          expectThrows<ArgumentError>(() => disk.resolveSafePath(path), path);
          expectFalse(disk.verifySignedUrl(path, 9999999999, 'x'), path);
        }
        await disk.put('b/two words.txt', utf8.encode('2'));
        await disk.put('a.txt', utf8.encode('1'));
        Link('${dir.path}/files/out').createSync('${dir.path}/files/../..');
        expect(await disk.list(), ['a.txt', 'b/two words.txt']);
        expect([await disk.list('b'), await disk.list('nothing'), await disk.exists('a.txt'), await disk.get('c.txt')], [['b/two words.txt'], <String>[], true, null]);
        await expectThrowsAsync<ArgumentError>(() => disk.put('out/x.txt', const []));
        expect([await disk.delete('a.txt'), await disk.delete('a.txt'), await disk.exists('a.txt')], [true, false, false]);

        final link = Uri.parse(disk.temporaryUrl('b/two words.txt', method: 'put'));
        final (expires, sig) = (int.parse(link.queryParameters['expires']!), link.queryParameters['sig']!);
        expect(link.path, '/files/b/two%20words.txt');
        expectTrue(disk.verifySignedUrl('b/two words.txt', expires, sig, method: 'PUT'));
        expectFalse(disk.verifySignedUrl('b/two words.txt', expires, sig));
        expectFalse(disk.verifySignedUrl('b/two words.txt', expires + 1, sig, method: 'PUT'));
        final over = Uri.parse(disk.temporaryUrl('a.txt', expiresInSeconds: -1)).queryParameters;
        expectFalse(disk.verifySignedUrl('a.txt', int.parse(over['expires']!), over['sig']!));

        Storage.register('local', disk);
        final file = UploadedFile.fake('../avatar.php', utf8.encode('GIF89a rest'), mime: 'application/x-httpd-php');
        final stored = await file.store('/avatars/');
        expectTrue(RegExp(r'^avatars/[0-9a-f]{32}\.gif$').hasMatch(stored), stored);
        expect(await disk.exists(stored), true);
        expectThrows<ArgumentError>(() => Storage.disk('nowhere'));
      } finally {
        Storage.reset();
        dir.deleteSync(recursive: true);
      }
    });

    test('uploads: what a file is comes from its bytes, and code never passes as something else', () {
      UploadedFile file(List<int> bytes, [String mime = 'application/octet-stream']) => UploadedFile.fake('x', bytes, mime: mime);
      List<int> text(String s) => utf8.encode(s);
      for (final (bytes, said, mime, extension) in <(List<int>, String, String, String)>[
        ([0xFF, 0xD8, 0xFF, 0xE0], 'text/html', 'image/jpeg', 'jpg'), (text('RIFF1234WEBP'), '', 'image/webp', 'webp'), (text('%PDF-1.7'), '', 'application/pdf', 'pdf'),
        ([0x50, 0x4B, 3, 4], '', 'application/zip', 'zip'), ([0x1F, 0x8B], '', 'application/gzip', 'gz'), (text('0000ftypisom'), '', 'video/mp4', 'mp4'),
        (text('  <?PHP echo 1;'), 'image/png', 'application/x-httpd-php', 'bin'), (text('<?xml version="1.0"?>\n<svg/>'), 'image/png', 'image/svg+xml', 'bin'),
        (text('<!DOCTYPE html><p>'), 'text/plain', 'text/html', 'bin'), (text('<script>1</script>'), 'text/plain', 'text/html', 'bin'),
        (text('{"a": 1}'), 'application/json', 'application/json', 'json'), (text('{"a": 1}'), '', 'text/plain', 'txt'), (text('a,b\n1,2'), 'text/csv', 'text/csv', 'csv'),
        ([1, 2, 3, 0], 'image/png', 'application/octet-stream', 'bin'), (const [], 'image/png', 'application/octet-stream', 'bin'),
      ]) {
        final f = file(bytes, said);
        expect([f.mimeType, f.safeExtension()], [mime, extension], '$bytes $said');
      }
      final svg = file(text('<svg/>'));
      expectThrows<ValidationError>(() => svg.validate(allowedMimes: ['image/*']));
      svg.validate(allowedMimes: ['image/svg+xml']);
      final plain = file(text('hi'))..validate(maxBytes: 2, allowedMimes: ['text/*'], allowedExtensions: ['.TXT']);
      expectThrows<ValidationError>(() => plain.validate(maxBytes: 1));
      expectThrows<ValidationError>(() => plain.validate(allowedExtensions: ['png']));
      for (final (given, name) in [(r'C:\docs\a.txt', 'a.txt'), ('../../.env', 'env'), ('..', 'upload.bin'), ('', 'upload.bin'), ('a\r\nb.txt', 'ab.txt'), (' . x', 'x')]) {
        expect(UploadedFile.safeName(given), name, given);
      }
      expectTrue(utf8.encode(UploadedFile.safeName('a' * 500)).length <= 200);
    });

    test('validation: each rule takes what it should, refuses the rest, and gives values of its type', () {
      const uuid = '0f8fad5b-d9cb-469f-a165-70867728950e';
      Object? result(Object? value, String rules, [Map<String, dynamic> others = const {}]) {
        try {
          return Validator.validate({'f': value, ...others}, {'f': rules})['f'];
        } on ValidationError catch (e) {
          return e.errors['f'];
        }
      }

      for (final (value, rules, expected) in <(Object?, String, Object?)>[
        ('x', 'string', 'x'), (5, 'string', false), ('-7', 'integer', -7), ('7.5', 'int', false), (7.5, 'integer', false), ('7.5', 'numeric', 7.5), ('NaN', 'numeric', false),
        ('1e999', 'numeric', false), ('true', 'boolean', true), (0, 'bool', Object), ('yes', 'boolean', false), ([1], 'array', [1]), ('a', 'list', false),
        ('kim@x.example', 'email', 'kim@x.example'), ('kim@x', 'email', false), ('a b@x.example', 'email', false), ('https://x.example/a', 'url', 'https://x.example/a'),
        ('javascript:alert(1)', 'url', false), ('https://', 'url', false), ('10', 'integer|min:9', 10), ('8', 'integer|min:9', false), ('ab', 'min:3', false), ([1], 'min:2', false),
        (1, 'min:2', false), ({'a': 1}, 'min:2', false), ('10', 'numeric|max:9', false), ('abcd', 'max:3', false), ([1, 2], 'max:1', false), (5, 'max:4', false), ({'a': 1}, 'max:2', false),
        ('5', 'integer|between:1,5', 5), ('6', 'integer|between:1,5', false), ('abc', 'between:4,5', false), ([1], 'between:2,3', false), (9, 'between:1,5', false), (3, 'between:1,5', 3),
        ({'a': 1}, 'between:1,5', false), ('b', 'in:a, b', 'b'), ('c', 'in:a,b', false), ('a', 'not_in:a,b', false), ('c', 'not_in:a,b', 'c'), ('ab1', r'regex:^[a-z]+\d$', 'ab1'),
        ('1', r'regex:^[a-z]+$', false), ('abc', 'alpha', 'abc'), ('ab1', 'alpha', false), ('ab1', 'alpha_num', 'ab1'), ('ab-1', 'alpha_num', false), (uuid, 'uuid', uuid), ('x', 'uuid', false),
        ('2026-12-23', 'date', '2026-12-23'), ('soon', 'date', false), ('  ', 'required', false), (null, 'required', false), (<int>[], 'required', false), (null, 'nullable|integer', null), ('', 'integer', null),
      ]) {
        final got = result(value, rules);
        if (expected == false) {
          expectTrue(got is List && got.isNotEmpty, '$value $rules: $got');
        } else if (expected != Object) {
          expect(got, expected, '$value $rules');
        } else {
          expect(got, false, '$value $rules');
        }
      }
      expect(result('a', 'confirmed', {'f_confirmation': 'a'}), 'a');
      expect(result('a', 'confirmed'), ['The f confirmation does not match.']);
      expect(result('a', 'same:g', {'g': 'b'}), ['The f and g must match.']);
      expect(result('a', 'different:g', {'g': 'a'}), ['The f and g must be different.']);
      // Only the checked fields come out, with all errors at once; a rule that can't be read is the developer's error
      expect(Validator.validate({'a': 1, 'admin': true}, {'a': ['required', 'integer']}), {'a': 1});
      expect(expectThrows<ValidationError>(() => validate({'a': 'x'}, {'a': 'integer|email', 'b': 'required'})).errors.map((k, v) => MapEntry(k, v.length)), {'a': 2, 'b': 1});
      for (final rules in ['requird', 'min:x', 'max:', 'between:1', 'between:a,b']) {
        expectThrows<ArgumentError>(() => validate({'a': 'x'}, {'a': rules}), rules);
      }
      Db.connect(':memory:');
      try {
        Db.execute('CREATE TABLE users (id INTEGER PRIMARY KEY, email TEXT)');
        Db.table('users').insert({'email': 'kim@x.example'});
        expect(validate({'email': 'new@x.example', 'by': 1}, {'email': 'unique:users', 'by': 'exists:users,id'}), {'email': 'new@x.example', 'by': 1});
        expect(expectThrows<ValidationError>(() => validate({'email': 'kim@x.example', 'by': 2}, {'email': 'unique:users,email', 'by': 'exists:users,id'})).errors.keys.toList(), ['email', 'by']);
      } finally {
        Db.disconnectAll();
      }
    });

    test('models: values have their types, only what changed is written, and what is deleted softly stays out', () {
      Db.connect(':memory:');
      try {
        for (final sql in [
          'CREATE TABLE shelves (id INTEGER PRIMARY KEY, name TEXT, open INTEGER, size TEXT, weight TEXT, tags TEXT, secret TEXT, created_at TEXT, updated_at TEXT, deleted_at TEXT)',
          'CREATE TABLE volumes (id INTEGER PRIMARY KEY, shelf_id INTEGER, title TEXT)',
          'CREATE TABLE readers (id INTEGER PRIMARY KEY, name TEXT)',
          'CREATE TABLE loans (volume_id INTEGER, reader_id INTEGER)',
        ]) {
          Db.execute(sql);
        }
        final shelf = Model.create(_Shelf.new, {'name': 'A', 'open': '1', 'size': '12', 'weight': '1.5', 'tags': '["x"]', 'secret': 'mine', ' name': 'B', 'id': 99});
        expect([shelf.id, shelf['name'], shelf['open'], shelf['size'], shelf['weight'], shelf['tags'], shelf['secret']], [1, 'A', true, 12, 1.5, ['x'], null]);
        expect([shelf.exists, shelf.isDirty], [true, false]);
        final found = Model.findOrFail(_Shelf.new, 1);
        found['secret'] = 'mine';
        found['tags'] = ['x', 'y'];
        expect(found.dirty.keys.toSet(), {'secret', 'tags'});
        found.save();
        expect(Db.table('shelves').value('tags'), '["x","y"]');
        final shown = Model.find(_Shelf.new, 1)!.toJson();
        expect([shown['tags'], shown.containsKey('secret'), shown['created_at'] is String, shown['updated_at'] is String], [['x', 'y'], false, true, true]);
        expectThrows<ArgumentError>(() => found['name; DROP'] = 1);
        expect(expectThrows<RpcError>(() => Model.findOrFail(_Shelf.new, 7)).status, 404);

        for (final (shelf, title) in [(1, 'One'), (1, 'Two'), (2, 'Three'), (null, 'Lost')]) {
          Model.create(_Volume.new, {'shelf_id': shelf, 'title': title});
        }
        Model.create(_Shelf.new, {'name': 'B'});
        for (final name in ['Kim', 'Ana']) {
          Db.table('readers').insert({'name': name});
        }
        Db.table('loans').insert({'volume_id': 1, 'reader_id': 1});
        Db.table('loans').insert({'volume_id': 1, 'reader_id': 2});
        Db.table('loans').insert({'volume_id': 3, 'reader_id': 9});
        List<Object?> titles(Object? list) => [for (final v in list as List) v['title'] ?? v['name']];
        final shelves = Model.query(_Shelf.new).withRelations(['books.readers', 'first']).orderBy('id').get();
        expect([for (final s in shelves) [titles(s['books']), s['first']?['title']]], [[['One', 'Two'], 'One'], [['Three'], 'Three']]);
        expect(titles((shelves[0]['books'] as List)[0]['readers']), ['Kim', 'Ana']);
        expect(titles((shelves[1]['books'] as List)[0]['readers']), <Object>[]);
        expect((shelves[0].toMap()['books'] as List).first['title'], 'One');
        expectThrows<ArgumentError>(() => Model.query(_Shelf.new).withRelations(['books.delete']));

        shelves[0].delete();
        ModelQuery<_Shelf> all() => Model.query(_Shelf.new);
        expect([all().count(), all().pluck('name'), all().withTrashed().count(), Model.find(_Shelf.new, 1)], [1, ['B'], 2, null]);
        expect([for (final v in Model.query(_Volume.new).withRelations(['shelf']).orderBy('id').get()) v['shelf']?['name']], [null, null, 'B', null]);
        shelves[0].restore();
        expect(all().whereNull('deleted_at').whereNotNull('name').whereIn('id', [1, 2]).whereNotIn('id', [2]).whereGroup((q) => q.where('name', 'A').orWhere('name', 'Z')).pluck('id'), [1]);
        shelves[0].forceDelete();
        expect([all().withTrashed().count(), shelves[0].exists, all().limit(5).offset(1).get().length], [1, false, 0]);
        final book = Model.find(_Volume.new, 4)!..delete();
        expect([book.exists, Model.query(_Volume.new).count()], [false, 3]);
      } finally {
        Db.disconnectAll();
      }
    });

    test('queries: joins, locks and pages for each kind of database, and one value of a list of rows', () {
      Db.connect(':memory:');
      try {
        Db.execute('CREATE TABLE a (id INTEGER PRIMARY KEY, n INTEGER, b_id INTEGER)');
        Db.execute('CREATE TABLE b (id INTEGER PRIMARY KEY, name TEXT)');
        for (final n in [1, 1, 2]) {
          Db.table('a').insert({'n': n, 'b_id': n});
        }
        Db.table('b').insert({'name': 'one'});
        expect(Db.table('a').join('b', 'b.id', 'a.b_id').count(), 2);
        expect(Db.table('a').leftJoin('b', 'b.id', 'a.b_id').whereNull('b.id').select(['a.id']).pluck('a.id'), [3]);
        expectThrows<ArgumentError>(() => Db.table('a').join('b', 'b.id', 'a.b_id', type: 'CROSS'));
        expect([Db.table('a').distinct().select(['n']).count(), Db.table('a').groupBy('n').count(), Db.table('a').distinct().sum('n')], [2, 2, 3.0]);
        expectThrows<StateError>(() => Db.table('a').groupBy('n').sum('n'));
        expectThrows<ArgumentError>(() => Db.table('a').aggregate('SLEEP', 'n'));
        final page = Db.table('a').orderBy('id', 'desc').paginate(page: 9, perPage: 2);
        expect([(page['data'] as List).map((r) => r['id']).toList(), page['current_page'], page['last_page']], [[1], 2, 2]);
        expect([Db.table('a').where('id', 1).increment('n', 4, {'b_id': 9}), Db.table('a').where('id', 1).decrement('n'), Db.table('a').where('id', 1).value('n')], [1, 1, 4]);
        expect(Db.table('a').where('n', '=', null).orWhere('n', '!=', null).count(), 3);
        expect(Db.table('a').limit(-1).get(), <Object>[]);
        expect(Db.table('a').lockForUpdate().toSelectSql().$1, 'SELECT * FROM "a"');
      } finally {
        Db.disconnectAll();
      }
      for (final (dialect, locked, shared, paged) in [
        ('mysql', 'SELECT * FROM `a` FOR UPDATE', 'SELECT * FROM `a` LOCK IN SHARE MODE', 'SELECT * FROM `a` LIMIT 5 OFFSET 10'),
        ('pgsql', 'SELECT * FROM "a" FOR UPDATE', 'SELECT * FROM "a" FOR SHARE', 'SELECT * FROM "a" LIMIT 5 OFFSET 10'),
        ('sqlsrv', 'SELECT * FROM [a]', 'SELECT * FROM [a]', 'SELECT * FROM [a] ORDER BY (SELECT NULL) OFFSET 10 ROWS FETCH NEXT 5 ROWS ONLY'),
      ]) {
        Query query() => Query(DbConnection(_Silent(dialect)), 'a');
        expect([query().lockForUpdate().toSelectSql().$1, query().sharedLock().toSelectSql().$1, query().limit(5).offset(10).toSelectSql().$1], [locked, shared, paged]);
      }
    });

    test('tokens taken back stay so in another process, and also when the note of it can no longer be read', () async {
      final dir = Directory.systemTemp.createTempSync('lyn_revoked_');
      const secret = 'a secret of more than thirty-two bytes';
      try {
        Auth.useRevocationStore(FileTokenRevocations('${dir.path}/revoked'));
        Map<String, dynamic>? read(String token) => Auth.verifyToken(token, secret: secret);
        final (one, two, other) = (Auth.issueToken({'sub': 9}, secret: secret), Auth.issueToken({'sub': 7}, secret: secret), Auth.issueToken({'sub': 8}, secret: secret));
        Auth.revokeToken(one);
        Auth.useRevocationStore(FileTokenRevocations('${dir.path}/revoked'));
        expect([read(one), read(two)?['sub'], read(other)?['sub']], [null, 7, 8]);
        Auth.revokeUserTokens(7);
        expect([read(two), read(other)?['sub']], [null, 8]);
        await Future<void>.delayed(const Duration(milliseconds: 2));
        final again = Auth.issueToken({'sub': 7}, secret: secret);
        expect(read(again)?['sub'], 7);
        // (an earlier moment doesn't give tokens back)
        FileTokenRevocations('${dir.path}/revoked').revokeUserBefore('7', 1);
        expect(read(two), null);
        final files = Directory('${dir.path}/revoked').listSync().whereType<File>().toList();
        expect(files.length, 2);
        for (final file in files) {
          if (!Platform.isWindows) expect(file.statSync().mode & 0x3f, 0, 'only this user reads ${file.path}');
          for (final broken in ['', '{"ex', '[]', '{"exp": "x", "before": null}']) {
            file.writeAsStringSync(broken);
            expect(read(file.path.contains('jti_') ? one : again), null, broken);
          }
        }
        // The user can sign in again after that, and a note of a token that is over goes
        Auth.revokeUserTokens(7);
        await Future<void>.delayed(const Duration(milliseconds: 2));
        expect(read(Auth.issueToken({'sub': 7}, secret: secret))?['sub'], 7);
        final store = FileTokenRevocations('${dir.path}/revoked')..revokeJti('old', 1);
        expect([store.isJtiRevoked('old'), store.isJtiRevoked('never'), Directory('${dir.path}/revoked').listSync().length], [false, false, 2]);
        Directory('${dir.path}/revoked').deleteSync(recursive: true);
        expectThrows<FileSystemException>(() => store.revokeJti('x', 9999999999));
      } finally {
        Auth.useRevocationStore(MemoryTokenRevocations());
        dir.deleteSync(recursive: true);
      }
    });

    test('CORS: a named site gets its own name, others get nothing, and a preflight never runs the app', () async {
      var ran = 0;
      Future<LynResponse> ask(Cors cors, {String method = 'GET', String? origin}) =>
          cors.handle(_request('/api', method: method, headers: {if (origin != null) 'origin': origin}), (_) async => LynResponse.text('${++ran}'));
      Map<String, String?> sent(LynResponse r) => {'Allow-Origin': r.header('Access-Control-Allow-Origin'), 'Allow-Credentials': r.header('Access-Control-Allow-Credentials'), 'Max-Age': r.header('Access-Control-Max-Age'), 'Vary': r.header('Vary')};
      const some = Cors(origins: ['https://app.example'], credentials: true, maxAge: 60);
      expect(sent(await ask(some, origin: 'https://app.example')), {'Allow-Origin': 'https://app.example', 'Allow-Credentials': 'true', 'Max-Age': null, 'Vary': 'Origin'});
      for (final origin in ['https://app.example.evil.example', 'http://app.example', 'null', null]) {
        expect(sent(await ask(some, origin: origin)), {'Allow-Origin': null, 'Allow-Credentials': null, 'Max-Age': null, 'Vary': null});
      }
      expect(sent(await ask(const Cors(), origin: 'https://any.example')), {'Allow-Origin': '*', 'Allow-Credentials': null, 'Max-Age': null, 'Vary': null});
      final before = ran;
      final preflight = await ask(some, method: 'OPTIONS', origin: 'https://app.example');
      expect([preflight.status, preflight.header('Access-Control-Allow-Methods')], [204, 'GET, POST, PUT, PATCH, DELETE, OPTIONS']);
      expect(sent(preflight), {'Allow-Origin': 'https://app.example', 'Allow-Credentials': 'true', 'Max-Age': '60', 'Vary': 'Origin'});
      expect(sent(await ask(some, method: 'OPTIONS', origin: 'https://other.example'))['Allow-Origin'], null);
      expect(ran, before);
      await ask(some, method: 'OPTIONS'); // (no browser's preflight)
      expect(ran, before + 1);
    });

    test('context: a value for the server, for some components or behind a rule reaches no other', () {
      try {
        Context.define('theme', defaultValue: 'light');
        Context.define('key', serverOnly: true);
        Context.define('cart', hasDefault: true, allow: ['Cart']);
        Context.define('staff', defaultValue: 1, guard: (name) => name.startsWith('Admin'));
        Context.runScoped(() {
          Context.set('theme', 'dark');
          Context.set('key', 'sk');
          expect([Context.get('theme'), Context.use('theme', null, 'Page'), Context.get('key'), Context.get('none', 3), Context.get('cart', 5)], ['dark', 'dark', 'sk', 3, null]);
          for (final (key, name) in [('key', 'Page'), ('cart', 'Page'), ('staff', 'Page')]) {
            expectThrows<StateError>(() => Context.use(key, null, name), key);
          }
          expect([Context.use('cart', 1, 'Cart'), Context.use('staff', 0, 'AdminBar'), Context.use('new', 4, 'Page'), Context.get('new')], [null, 1, 4, 4]);
        });
        // The next request starts afresh
        expect([Context.get('theme'), Context.get('new')], ['light', null]);
        Context.setStrict(true);
        expectThrows<StateError>(() => Context.use('new', 4, 'Page'));
        expect(Context.use('theme', null, 'Page'), 'light');
      } finally {
        Context.reset();
      }
    });

    test('server functions: what is not a proper call is refused, and arguments by name get to their places', () async {
      final registry = ServerRegistry();
      const params = [ParamDef(type: 'int', name: 'a'), ParamDef(type: 'int', name: 'b', isOptionalPositional: true, defaultExpr: '2'), ParamDef(type: 'int', name: 'c', isOptionalPositional: true, defaultExpr: '3')];
      registry.registerFn('place', (args, named, r) => [...args, named], params: params);
      registry.registerFn('named', (args, named, r) => [args, named],
          params: const [ParamDef(type: 'String', name: 'x'), ParamDef(type: 'int', name: 'n', isNamed: true, isRequired: true), ParamDef(type: 'int', name: 'm', isNamed: true)]);
      registry.registerFn('none', (args, named, r) => 'ok');
      registry.registerFn('fails', (args, named, r) => throw StateError('no route to redis://app:S3cr/et@1@h/0'));
      registry.registerFn('invalid', (args, named, r) => validate(const {}, const {'name': 'required'}));
      registry.registerFn('limited', (args, named, r) => 'ok', params: const [ParamDef(type: 'String', name: 'who')], rateLimits: const [RateLimitAnn(1, 60, 'who')]);
      registry.registerFn('inner', (args, named, r) => 'ok', serviceOnly: true);
      final call = {'fn': 'none', 'args': const <Object>[]};
      expect((await _call(registry, call)).$2, {'ok': true, 'result': 'ok'});
      expect((await _call(registry, call, method: 'GET')).$1, 405);
      expect((await _call(registry, call, headers: {'content-type': 'text/plain'})).$1, 415);
      expect((await _call(registry, call, headers: {'x-lyn-rpc': '0'})).$1, 403);
      expect((await _call(registry, call, headers: {'sec-fetch-site': 'cross-site'})).$1, 403);
      expect((await _call(registry, 'x' * (1024 * 1024))).$1, 413);
      expect((await _call(registry, const [1])).$1, 400);
      expect((await _call(registry, {'batch': List.filled(101, call)})).$1, 400);
      final (_, batch) = await _call(registry, {'batch': [call, 5, {'fn': 'gone'}, {'fn': 'inner'}, {'fn': 'invalid'}]});
      expect([for (final r in batch['results'] as List) r['status']], [200, 400, 404, 404, 422]);

      for (final (fn, args, status, result) in <(String, Object?, int, Object?)>[
        ('place', [1, 5], 200, [1, 5, {}]), ('place', {'a': 1, 'b': '5'}, 200, [1, 5, {}]), ('place', {'a': 1}, 200, [1, {}]), ('place', null, 400, 'Missing required argument "a"'),
        ('place', <int>[], 400, 'Missing required argument "a"'), ('place', {'b': 1}, 400, 'Missing required argument "a"'), ('place', [1, 2, 3, 4], 400, null), ('place', {'a': 1, 'd': 1}, 400, null),
        // c doesn't slip into the place of b
        ('place', {'a': 1, 'c': 9}, 400, 'Argument "c" needs "b", which stands before it'),
        ('named', {'x': 'k', 'n': 4}, 200, [['k'], {'n': 4}]), ('named', {'x': 'k'}, 400, 'Missing required named argument "n"'), ('named', 'k', 400, 'RPC args must be a JSON array or object'),
        ('none', [1], 400, null), ('none', <String, int>{}, 200, 'ok'),
      ]) {
        final (got, body) = await _call(registry, {'fn': fn, 'args': args});
        expect(got, status, '$fn $args: $body');
        if (result != null) expect(status == 200 ? body['result'] : body['error'], result, '$fn $args');
      }
      expect([for (final who in ['a', 'a', 'b']) (await _call(registry, {'fn': 'limited', 'args': [who]})).$1], [200, 429, 200]);

      // What went wrong is for the developer's own computer, without passwords
      registry.configure(debug: true);
      expect((await _call(registry, {'fn': 'fails'})).$2['error'], 'Bad state: no route to redis://••••••••@h/0');
      for (final (address, headers) in [('192.168.1.7', <String, String>{}), ('127.0.0.1', {'x-forwarded-for': '203.0.113.9'})]) {
        expect((await _call(registry, {'fn': 'fails'}, remoteAddr: address, headers: headers)).$2, {'ok': false, 'error': 'Internal server error'});
      }
      registry.configure(guard: (name, request) => name != 'none');
      expect((await _call(registry, call)).$1, 403);
      RateLimiter.reset();
    });

    test('between services: calls are signed, go to the next copy when one is down, and keep the names of arguments', () async {
      final keys = Ed25519.generateKeyPair();
      final asked = <String>[];
      OutboundResponse Function(String url, Map<String, String> headers, String body) node = (url, headers, body) => throw const SocketException('down');
      Outbound.fake((method, url, headers, body) {
        asked.add(url);
        return node(url, headers, utf8.decode(body));
      });
      final registry = ServerRegistry()
        ..registerFn('charge', (args, named, r) => 'here $args', params: const [ParamDef(type: 'int', name: 'euro')], service: const ServiceAnn('billing'));
      Env.reset();
      Mesh.reset();
      try {
        Env.set('INTERNAL_SERVICE_KEY', 'k' * 40);
        expect((await _call(registry, {'fn': 'charge', 'args': [5]})).$2['result'], 'here [5]');
        await expectThrowsAsync<RpcError>(() => Mesh.forwardRpc(targetService: 'billing', fnName: 'charge', args: [5]));
        Env.set('LYN_SPLIT_SERVICES', 'billing=http://n1:1|http://n2:1,mail=http://m:1');
        expect(Mesh.services(), {'billing': ['http://n1:1', 'http://n2:1'], 'mail': ['http://m:1']});
        Env.set('LYN_SPLIT_SERVICES', '{"billing": "http://n1:1, http://n2:1", "mail": ["http://m:1"]}');
        expect(Mesh.services(), {'billing': ['http://n1:1', 'http://n2:1'], 'mail': ['http://m:1']});
        Mesh.register('mail', ['http://other:1/ ', '']);
        expect([Mesh.services()['mail'], Mesh.isRemoteService('billing'), Mesh.isRemoteService('shop')], [['http://other:1'], true, false]);

        // Those of lyn.json count when nothing else names the service
        final home = Directory.systemTemp.createTempSync('lyn_services_');
        try {
          final json = File('${home.path}/lyn.json')
            ..writeAsStringSync('{"services": {"billing": "http://json:1", "mail": "http://json:2", "stock": ["http://s1:1/", " http://s2:1"]}}');
          LynApp(LynConfig.load(home.path));
          expect(Mesh.services(), {'billing': ['http://n1:1', 'http://n2:1'], 'mail': ['http://other:1'], 'stock': ['http://s1:1', 'http://s2:1']});
          for (final wrong in ['["http://a"]', '{"a": 5}', '{"a": ["http://a", 5]}', '{"a": {"at": "http://a"}}']) {
            json.writeAsStringSync('{"services": $wrong}');
            final config = LynConfig.load(home.path);
            expect([config.services, config.problems.length], [<String, String>{}, 1]);
          }
          json.writeAsStringSync('{}');
          LynApp(LynConfig.load(home.path));
          expect(Mesh.services().keys.toSet(), {'billing', 'mail'});
        } finally {
          home.deleteSync(recursive: true);
        }

        final (down, _) = await _call(registry, {'fn': 'charge', 'args': [5]});
        expect([down, asked], [503, ['http://n1:1/_lyn/rpc', 'http://n2:1/_lyn/rpc']]);
        asked.clear();
        final tokens = <String>[];
        Object? got;
        node = (url, headers, body) {
          if (url.startsWith('http://n2')) return _answer({'ok': false, 'error': 'later'}, 502);
          tokens.add(headers['Authorization']!.substring(7));
          final claims = ServiceAuth.verify(token: tokens.last, expectedTargetService: 'billing', rawBody: body);
          got = [jsonDecode(body), claims.callerService, claims.clientIp];
          return _answer({'ok': true, 'result': 'there'});
        };
        final (_, there) = await _call(registry, {'fn': 'charge', 'args': {'euro': 5}});
        expect([there['result'], asked, got], ['there', ['http://n2:1/_lyn/rpc', 'http://n1:1/_lyn/rpc'], [{'fn': 'charge', 'args': {'euro': 5}}, 'gateway', '127.0.0.1']]);
        node = (url, headers, body) => _answer({'ok': false, 'error': 'Too much', 'data': {'max': 3}}, 422);
        asked.clear();
        final (refused, why) = await _call(registry, {'fn': 'charge', 'args': [5]});
        expect([refused, why['error'], why['data'], asked.length], [422, 'Too much', {'max': 3}, 1]);

        // A node answers signed calls for itself only, each once
        Mesh.setSelfName('billing');
        String token({String to = 'billing', String body = '{"fn":"charge","args":[5]}'}) =>
            ServiceAuth.issue(callerService: 'web', targetService: to, rawBody: body, user: {'id': 7}, clientIp: '203.0.113.9');
        final body = {'fn': 'charge', 'args': [5]};
        Future<int> signed(String? value) => _session(() async => (await _call(registry, body, headers: {if (value != null) 'authorization': 'Bearer $value'})).$1);
        final good = token();
        expect([await signed(null), await signed('x'), await signed('a.b.c'), await signed(good), await signed(good)], [401, 401, 401, 200, 401]);
        expect([await signed(token(to: 'mail')), await signed(token(body: '{}')), await signed('${token()}x'), await signed('${good.split('.').take(2).join('.')}.')], [403, 401, 401, 401]);
        // With keys of each service, the shared secret opens nothing
        Env.set('LYN_SERVICE_PUBLIC_KEYS', 'web:${base64UrlEncodeNoPad(keys.publicKey)},broken');
        expect(await signed(token()), 401);
        Env.set('LYN_SERVICE_SIGNING_KEY', base64UrlEncodeNoPad(keys.seed));
        expect([await signed(token()), await signed('${token()}AA')], [200, 401]);
        expect(await signed(ServiceAuth.issue(callerService: 'stranger', targetService: 'billing', rawBody: jsonEncode(body))), 403);
        Env.reset();
        expect(await signed(good), 500, 'a node without keys answers nobody');
      } finally {
        Outbound.fake(null);
        Env.reset();
        Mesh.reset();
      }
    });

    test('signed calls count once also between processes that share a folder', () {
      final dir = Directory.systemTemp.createTempSync('lyn_replay_');
      try {
        final (a, b) = (FileReplayStore('${dir.path}/seen'), FileReplayStore('${dir.path}/seen'));
        final later = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60;
        expect([a.claim('../x', later), b.claim('../x', later), b.claim('y', 1)], [true, false, true]);
        expect(FileReplayStore('${dir.path}/seen').claim('z', later), true);
        expect(dir.listSync(recursive: true).whereType<File>().length, 2, 'the one that is over is gone');
        a.clear();
        expect(b.claim('../x', later), true);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test("in somebody else's server: an island with its script, and the app behind dart:io or any other handler", () async {
      final app = LynApp()
        ..registerEndpoint('/hello', 'hello', (r) => LynResponse.text('hello ${r.query['name']} from ${r.remoteAddress}'))
        ..registerEndpoint('/echo', 'echo', (r) => LynResponse.text(r.bodyText), methods: const ['POST']);
      final adapter = LynIslandAdapter(app, assetBase: '/shop/assets');
      LynNode hello(Map<String, dynamic> props) => Html.element('b', {'title': props['t']}, ['Hi']);
      expect(adapter.renderIsland('Hi', hello, props: {'t': '<x>'}, includeRuntime: false), '<b title="&lt;x&gt;">Hi</b>');
      expectContains(adapter.renderIsland('Hi', hello), '<b>Hi</b>\n');
      final res = await adapter.handleGeneric(method: 'GET', rawUri: '/hello?name=Kim', headers: const {}, remoteAddr: '192.0.2.1');
      expect([res.status, res.body], [200, 'hello Kim from 192.0.2.1']);
      expect((await adapter.handleGeneric(method: 'POST', rawUri: '/echo', headers: const {'content-type': 'text/plain'}, body: utf8.encode('abc'))).body, 'abc');
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen(adapter.handleDartIo);
      final client = HttpClient();
      try {
        final answer = await (await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}/hello?name=Ana'))).close();
        expect(await utf8.decodeStream(answer), 'hello Ana from 127.0.0.1');
      } finally {
        client.close(force: true);
        await server.close(force: true);
      }
    });

    test("an app's own tests: what they send arrives as from a browser, and what they expect in vain says what came instead", () async {
      final app = LynApp()
        ..registerEndpoint('/form', 'form', (r) {
          final file = r.file('photo')!;
          return {'title': r.formFields['title'], 'file': [file.name, file.mimeType, file.size], 'secure': r.isSecure, 'ip': r.clientIp, 'as': r.header('x-as'), 'c': r.cookie('c')};
        }, methods: const ['POST'])
        ..registerEndpoint('/text', 'text', (r) => LynResponse.text('got ${r.body}').withCookie(LynCookie(name: 'seen', value: 'a b')), methods: const ['POST'])
        ..registerEndpoint('/go', 'go', (r) => LynResponse.redirect('/there'));
      final tester = AppTester(app)
        ..withHeader('X-As', 'kim')
        ..withCookie('c', 'x;y')
        ..fromIp('192.0.2.5')
        ..overHttps();
      final sent = await tester.postMultipart('/form', fields: {'title': 'Žluť\r\n--x'}, files: [(field: 'photo', fileName: '../a.png', bytes: utf8.encode('%PDF-1'), contentType: 'image/png')]);
      expect(jsonDecode(sent.body), {'title': 'Žluť\r\n--x', 'file': ['a.png', 'application/pdf', 6], 'secure': true, 'ip': '192.0.2.5', 'as': 'kim', 'c': 'x;y'});
      final text = await tester.post('/text', body: 'abc');
      expect(tester.cookies['seen'], 'a b');
      final gone = await tester.get('/go');
      text..assertStatus(200)..assertSee('got abc')..assertDontSee('xyz')..assertHeader('content-type')..assertHeaderMissing('x-none');
      sent..assertJsonPath('file.2', 6)..assertJsonPath('title', 'Žluť\r\n--x');
      gone..assertRedirect()..assertRedirect('/there');
      for (final (wrong, says) in <(void Function(), String)>[
        (() => text.assertStatus(404), 'got 200'), (() => text.assertRedirect(), 'got 200'), (() => gone.assertRedirect('/here'), '/there'), (() => text.assertSee('xyz'), 'got abc'),
        (() => text.assertDontSee('abc'), 'abc'), (() => text.assertHeader('x-none'), 'x-none'), (() => text.assertHeader('content-type', 'x'), 'text/plain'),
        (() => text.assertHeaderMissing('content-type'), 'text/plain'), (() => sent.assertJsonPath('file.9', 1), 'file.9'), (() => sent.assertJsonPath('gone.a', 1), 'gone.a'), (() => sent.assertJsonPath('ip', 1), '192.0.2.5'),
      ]) {
        expectContains('${expectThrows<AssertionError>(wrong)}', says);
      }
      expect([(await tester.post('/go')).status, (await tester.post('/go')).raw.header('allow'), (await tester.post('/_lyn/health')).status], [405, 'GET', 405]);
      final slash = await tester.get('/go/?a=1');
      expect([slash.status, slash.raw.header('location')], [308, '/go?a=1']);
    });

    test('a job that fails tells the pages nothing but that, its owner sees it, and a later attempt can still succeed', () async {
      final told = <String?>[];
      var tries = 0;
      LynQueue.reset();
      LynQueue.register('broken', (job) => throw StateError('no route to redis://app:S3cr/et@1@h/0'));
      LynQueue.register('refused', (job) => throw const RpcError('The file has no rows'));
      LynQueue.register('shaky', (job) => ++tries == 1 ? throw StateError('once') : 'done');
      try {
        for (final name in ['broken', 'refused']) {
          final id = LynQueue.dispatch(name, const {}, ownerId: '7', maxAttempts: 1);
          await LynQueue.work();
          final state = LynQueue.jobProgress(id)!;
          told.add(state['message'] as String?);
          expect([state['status'], state['error'], LynQueue.isOwner(id, 7), LynQueue.isOwner(id, 8), LynQueue.isOwner(id, null)], ['failed', state['message'], true, false, false]);
        }
        expect(told, ['The job failed', 'The file has no rows']);
        expect([for (final j in LynQueue.failed()) j['name']].toSet(), {'broken', 'refused'});
        final id = LynQueue.dispatch('shaky', const {}, maxAttempts: 2);
        expect([await LynQueue.work(), LynQueue.jobProgress(id)!['status'], await LynQueue.work()], [1, 'pending', 0]);
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        LynQueue.start(interval: const Duration(milliseconds: 20));
        for (var i = 0; i < 100 && LynQueue.jobProgress(id)!['status'] != 'completed'; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect([LynQueue.jobProgress(id)!['result'], LynQueue.stats()['failed'], tries], ['done', 2, 2]);
      } finally {
        LynQueue.stop();
        LynQueue.reset();
      }
    });

    test('commands: help and version, a key pair that signs, and what is no command', () async {
      Future<(int, String, String)> run(List<String> args) async {
        final (out, err) = (StringBuffer(), StringBuffer());
        final code = await LynCli.run(args, out: out, err: err);
        return (code, '$out', '$err');
      }

      expectContains((await run(['help'])).$2, 'lynd');
      expectContains((await run([])).$2, 'serve');
      expectTrue(RegExp(r'^lyn-dart \d+\.\d+\.\d+ ').hasMatch((await run(['version'])).$2));
      expectContains((await run(['ui:list'])).$2, 'VirtualList');
      final (_, keys, _) = await run(['service:keygen', 'web']);
      final lines = {for (final m in RegExp(r'^(\w+)=(\S+)$', multiLine: true).allMatches(keys)) m[1]!: m[2]!};
      try {
        lines.forEach(Env.set);
        final token = ServiceAuth.issue(callerService: 'web', targetService: 'billing', rawBody: '{}');
        expect(ServiceAuth.verify(token: token, expectedTargetService: 'billing', rawBody: '{}').callerService, 'web');
      } finally {
        Env.reset();
      }
      final (code, _, said) = await run(['serv']);
      expect(code, 1);
      expectContains(said, 'Unknown command "serv"');
      final dir = Directory.systemTemp.createTempSync('lyn_cmd_');
      try {
        File('${dir.path}/lyn.json').writeAsStringSync('{}');
        File('${dir.path}/ui/pages/index.lynd')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('LynNode Index() => <p>x</b>;\n');
        for (final command in ['check', 'build', 'serve', 'schedule:run']) {
          final (code, _, said) = await run([command, dir.path]);
          expect(code, 1, command);
          expectContains(said, 'index.lynd:1:', command);
        }
        for (final args in [['--port', 'x'], ['--port', '70000'], ['--split', '--service', 'a']]) {
          expect((await run(['serve', dir.path, ...args])).$1, 1, '$args');
        }
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('markup made in Dart code: values, lists, options and styles are written so that they stay text', () {
      String tag(String name, Map<String, dynamic> attrs, [List<dynamic> children = const []]) => Html.element(name, attrs, children).html;
      expect(tag('p', {'key': 1, 'permission': 'a.b', 'onclick': 'x', 'srcdoc': 'x', 'className': ['a', null, 'b'], 'hidden': true, 'title': false, 'aria-busy': false}, [1, null, true, ['<', {2, 3}.map((e) => e)]]),
          '<p class="a b" hidden aria-busy="false">1&lt;23</p>');
      expect(tag('p', {'class': {'on': true, 'off': 0, '0': 'x'}, 'style': {'color': 'red;x:y', 'width': null}}), '<p class="on x" style="color:red\\;x:y"></p>');
      expect(tag('p', {'class': const <String>[], 'style': const <String, Object>{}}), '<p></p>');
      expect(tag('div', {'html': '<b>x</b>'}, ['gone']), '<div data-pe-html><b>x</b></div>');
      expect(tag('br', const {}), '<br>');
      expect(tag('style', const {}, ['a{}</STYLE><script>', true]), '<style>a{}<\\/style><script></style>');
      expect([tag('textarea', {'value': '\nx<'}), tag('textarea', {'value': true}), tag('textarea', {'value': null})], ['<textarea>\n\nx&lt;</textarea>', '<textarea>1</textarea>', '<textarea></textarea>']);
      final options = [Html.element('option', {'value': 'a&b'}, ['1']), Html.element('option', {'selected': true}, ['c <d>']), Html.element('option', {'value': 'a&b'}, ['3'])];
      expect(tag('select', {'value': 'a&b'}, options), '<select><option value="a&amp;b" selected>1</option><option>c &lt;d&gt;</option><option value="a&amp;b">3</option></select>');
      expectContains(tag('select', {'value': ['c <d>', 'a&b'], 'multiple': true}, options), '<option selected>c &lt;d&gt;</option><option value="a&amp;b" selected>3');
      expectNotContains(tag('select', {'value': null}, options), 'selected');
    });

    test('sign-in: tokens of a cookie or a header, acting as another user and back, and a password hash that gets stronger', () async {
      Env.set('APP_KEY', 'k' * 40);
      try {
        final token = Auth.issueToken({'sub': 7}, audience: 'api');
        Future<Object?> who(Map<String, String> headers, {String? audience, String? cookie}) =>
            Auth.runWithStatelessToken(_request('/', headers: headers), () async => (Auth.user() as Map?)?['sub'], cookieName: cookie, audience: audience);
        expect([await who({'authorization': 'bearer $token'}), await who({'authorization': 'Bearer $token'}, audience: 'web'), await who({'cookie': 't=$token'}), await who({'cookie': 't=$token'}, cookie: 't')], [7, null, null, 7]);
        expect(await who({'authorization': 'Bearer ${Auth.issueToken({'sub': 7}, type: 'reset')}'}), null);

        final old = Auth.hashPassword('open sesame', iterations: 1000);
        String? stronger;
        Auth.configure(credentialsResolver: (c) => c['email'] == 'kim@x.example' ? {'id': 7, 'password_hash': old} : c['email'] == 'odd' ? {'id': 8} : null);
        await _session(() async {
          bool attempt(String email, String password) => Auth.attempt({'email': email, 'password': password}, onRehash: (user, hash) => stronger = hash);
          expect([attempt('kim@x.example', 'wrong'), attempt('nobody', 'open sesame'), attempt('odd', ''), Auth.check()], [false, false, false, false]);
          final before = Session.id;
          expect([attempt('kim@x.example', 'open sesame'), Auth.user(), Session.id == before], [true, {'id': 7}, false]);
          expect([Auth.needsRehash(stronger!), Auth.verifyPassword('open sesame', stronger!)], [false, true]);
          Auth.impersonate({'id': 9});
          Auth.impersonate({'id': 10});
          expect([Auth.user(), Auth.isImpersonating, Auth.impersonatorId], [{'id': 10}, true, 7]);
          Auth.stopImpersonating();
          expect([Auth.user(), Auth.isImpersonating, Auth.impersonatorId], [{'id': 7}, false, null]);
          Auth.logout();
          expect(Auth.check(), false);
        });
        // Signing out with a token takes the token back
        await _session(() => Auth.runWithStatelessToken(_request('/', headers: {'authorization': 'Bearer $token'}), () async => Auth.logout()));
        expect(await who({'authorization': 'Bearer $token'}), null);
      } finally {
        Auth.reset();
        Env.reset();
      }
    });
  });
}

/// A driver that only has a dialect.
class _Silent implements DbDriver {
  @override
  final String dialect;
  _Silent(this.dialect);
  @override
  List<Map<String, dynamic>> select(String sql, [List<dynamic> bindings = const []]) => const [];
  @override
  int execute(String sql, [List<dynamic> bindings = const []]) => 0;
  @override
  int get lastInsertId => 0;
  @override
  void close() {}
}
