/// Studio's Activity pages (live events, sent mail) and the choice of a connection; what is kept, for how long and for whom.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/core/private_files.dart';
import 'package:lyn_dart/src/dev/activity_store.dart';
import 'package:lyn_dart/src/dev/mask.dart';
import 'fake_servers.dart';
import 'harness.dart';
import 'page_test.dart' show pageOf, withApp;
import 'studio_fixture.dart';

Map<String, dynamic> _named(Map<String, dynamic> answer, String list, String name) =>
    (answer[list] as List).cast<Map<String, dynamic>>().firstWhere((c) => c['name'] == name);

List<Map<String, dynamic>> _events(Map<String, dynamic> live) => (live['events'] as List).cast<Map<String, dynamic>>();

/// A mailer that refuses every message, as a server does that is down.
class Broken<T> implements MailTransport {
  final Object error;
  Broken(this.error);
  @override
  Future<void> send(MailMessage message) => throw error;
}

/// A hub of the app's own.
class OwnHub extends LiveTransport {
  final List<LiveEvent> got = [];
  bool isDown = false;
  Future<void> Function()? takes;
  @override
  Future<void> publish(LiveEvent event) async => takes != null ? await takes!() : isDown ? throw StateError('no hub at http://app:S3cr/et@1@hub.example') : got.add(event);
}

void registerStudioActivityTests() {
  group('Studio: live events', () {
    Future<void> live(Future<void> Function(StudioApp app) body, [void Function()? register]) =>
        withStudio(body, database: false, setUp: (_) => register?.call());

    test('Channels: those of the app as they were registered, then those with events, each with who follows it', () => live((app) async {
          await app.post('live/send', {'channel': 'job:17'});
          await app.post('live/send', {'channel': 'orders:7', 'payload': '{"a":1}'});
          final answer = await app.get('live');
          expect([for (final c in answer['channels'] as List) (c['name'], c['pattern'], c['subscribers'])],
              [('orders:{id}', true, 0), ('news', false, 0), ('table:*', true, 0), ('orders:7', false, 0), ('job:17', false, 0)]);
          expect([answer['transport'], answer['scope'], answer['history'], answer['payloads'], answer['error']], ['memory', 'process', 'all', true, null]);
          expect([for (final e in _events(answer)) (e['channel'], e['payload'], e['event'])], [('orders:7', '{"a":1}', null), ('job:17', 'null', null)]);
          // A page that follows two channels
          final request = LynRequest(method: 'GET', rawUri: '/_lyn/live?channels=orders:7,news&stream=1');
          final stream = Live.handleRequest(request).stream!.listen((_) {});
          await Future<void>.delayed(const Duration(milliseconds: 20));
          final followed = await app.get('live');
          expect([for (final n in const ['orders:{id}', 'orders:7', 'news', 'job:17']) _named(followed, 'channels', n)['subscribers']], [1, 1, 1, 0]);
          await stream.cancel();
          expect(_named(await app.get('live'), 'channels', 'orders:7')['subscribers'], 0);
        }, () {
          Live.allow('orders:{id}');
          Live.allow('news');
          Live.allow('news', (_) => false);
          Live.allow('table:*');
        }));

    test('What is sent arrives exactly, and is shown so', () => live((app) async {
          Future<String?> sent(String payload) async {
            expect(await app.post('live/send', {'channel': ' orders ', 'payload': payload}), {'ok': true, 'registered': true});
            return _events(await app.get('live')).first['payload'] as String?;
          }

          for (final text in ['{"n":9007199254740993}', '9223372036854775807', '"</script><b>&\'"', '"\\u0000"', '{"b":1,"a":[true,null,1.5]}', '"héé 🫖"']) {
            expect(jsonDecode((await sent(text))!), jsonDecode(text), text);
          }
          expectContains((await sent('{"n": 9007199254740993}'))!, '9007199254740993');
          for (final nothing in ['', ' \r\n\t']) {
            expect(await sent(nothing), 'null');
          }
          final long = (await sent('"${'é' * 5000}"'))!;
          expect([utf8.encode(long).length <= 8 * 1024 + 3, long.endsWith('é…')], [true, true]);
          expect((await app.post('live/send', {'channel': 'elsewhere', 'payload': '1'}))['registered'], false);
        }, () => Live.allow('orders')));

    test('Half a surrogate pair is no crash: every answer and event stays readable', () => live((app) async {
          await app.post('live/send', r'{"channel":"x","payload":"\"a\ud800\""}');
          await app.post('live/send', r'{"channel":"x","payload":"{\"k\":\"\\udc00\"}"}');
          expect(_events(await app.get('live')).length, 2);
          expect((await app.tester.get('/_lyn/live?channels=x&since=0')).status, 200);
          for (final body in [r'{"id":"\ud800"}', r'{"id":"\udfff:tidy"}']) {
            await app.refused('schedules/run', body, 404);
          }
        }, () => Live.channel('x', (a, b, c) => true)));

    test('What can\'t be sent is refused, and nothing is published', () => live((app) async {
          const notJson = '"payload" isn\'t valid JSON';
          for (final (body, status, why) in <(Map<String, Object?>, int, String)>[
            ({}, 400, 'A channel is required'), ({'channel': '  '}, 400, 'A channel is required'), //
            ({'channel': 'orders:{id}'}, 422, '"orders:{id}" stands for many channels: write the name of one'),
            ({'channel': 'a*'}, 422, '"a*" stands for many channels: write the name of one'), //
            ({'channel': 'x', 'payload': '{no'}, 422, notJson), ({'channel': 'x', 'payload': '1e400'}, 422, notJson), ({'channel': 'x', 'payload': '1 2'}, 422, notJson), //
            ({'channel': 'x', 'payload': '${'[' * 60000}${']' * 5000}'}, 422, notJson),
            ({'channel': 'x', 'payload': '"${'a' * (65536 - 1)}"'}, 422, '"payload" is longer than 64 KiB'),
          ]) {
            expect(await app.refused('live/send', body, status), why);
          }
          expect((await app.get('live'))['events'], []);
          await app.post('live/send', {'channel': 'x', 'payload': '"${'a' * (65536 - 2)}"'});
          for (var i = 0; i < 60; i++) {
            Live.publish('x', i);
          }
          final events = _events(await app.get('live'));
          expect([events.length, events.first['payload'], events.last['payload']], [50, '59', '10']);
          expectTrue((events.first['id'] as int) > (events[1]['id'] as int));
        }));

    test('Only Studio\'s own page may read it', () => live((app) async {
          for (final action in ['live', 'mail', 'mail/message?id=1']) {
            final res = await app.tester.get('/_lyn/studio/api/$action', headers: const {'sec-fetch-site': 'same-origin'});
            expect([res.status, res.body], [403, '{"error":"Missing X-Lyn-Studio header"}'], action);
          }
        }));

    test('A hub of the app\'s own, one that is down, and Mercure, which gets it in the background', () => live((app) async {
          final hub = OwnHub();
          Live.useTransport(hub);
          await app.post('live/send', {'channel': 'x', 'payload': '1'});
          expect([(await app.get('live'))['transport'], hub.got.single.payload, _events(await app.get('live')).length], ['OwnHub', 1, 1]);
          // While the hub takes one, another comes, which a page reads before the first is there
          var read = 0;
          hub.takes = () async {
            hub.takes = null;
            Live.publish('x', 'other');
            await app.post('live/send', {'channel': 'x', 'payload': '"third"'});
            read = Live.latestCursor();
          };
          await app.post('live/send', {'channel': 'x', 'payload': '"slow"'});
          expect([for (final e in Live.since(['x'], read)) e.payload], ['slow']);
          expect({for (final e in Live.since(['x'], 0)) e.id}.length, 4);
          Live.reset();
          Live.useTransport(hub);
          await app.post('live/send', {'channel': 'x', 'payload': '1'});
          hub.isDown = true;
          expect(await app.refused('live/send', {'channel': 'x'}, 500), 'no hub at http://••••••••@hub.example');
          expect(_events(await app.get('live')).length, 1);
          Live.useMercure(hubUrl: 'http://127.0.0.1:9/hub', publisherJwt: 'token');
          await app.post('live/send', {'channel': 'x'});
          await Live.flush();
          final answer = await app.get('live');
          expect([answer['transport'], answer['scope'], _events(answer).length], ['mercure', 'process', 2]);
          expectNotContains(jsonEncode(answer), '127.0.0.1');
        }));

    test('Redis: the events of every process; while it is down, no part of its password is in an answer', () async {
      final servers = await FakeServers.start();
      try {
        await live((app) async {
          Live.useRedis(client: servers.redis());
          await app.post('live/send', {'channel': 'orders', 'payload': '{"n":9007199254740993}'});
          await RedisLiveTransport(client: servers.redis()).publish(LiveEvent(id: 1, channel: 'elsewhere', payload: 2, at: DateTime.now().toUtc()));
          final answer = await app.get('live');
          expect([answer['transport'], answer['scope']], ['redis', 'shared']);
          expect([for (final e in _events(answer)) (e['channel'], e['payload'])], [('elsewhere', '2'), ('orders', '{"n":9007199254740993}')]);

          const url = 'redis://app:S3cr/et@1@127.0.0.1:1';
          Env.set('REDIS_URL', url);
          Live.useTransport(Refusing(url));
          final down = await app.get('live');
          expect([down['events'], down['transport'], down['error']], [null, 'redis', 'can\'t reach redis://••••••••@127.0.0.1:1 now']);
          expect(await app.refused('live/send', {'channel': 'orders'}, 500), 'can\'t reach redis://••••••••@127.0.0.1:1 now');
          LynCache.use(RefusingCache(url));
          expect((await app.get('cache'))['error'], 'can\'t reach redis://••••••••@127.0.0.1:1 now');
        });
      } finally {
        servers.stop();
      }
    });
  });

  group('Studio: sent mail', () {
    Future<void> mail(Future<void> Function(StudioApp app, ActivityStore store) body) => withStudio((app) async {
          final cache = app.path('.lyn-cache');
          ActivityStore(cache).renew();
          ActivityStore.keepIn(cache);
          await body(app, ActivityStore(cache));
        }, database: false);

    MailMessage message([String subject = 'Hello']) => MailMessage()
      ..from('shop@x.example')
      ..to('ann@x.example')
      ..subject(subject)
      ..text('Hi');

    Future<List<Map<String, dynamic>>> list(StudioApp app) async => ((await app.get('mail'))['messages'] as List).cast();

    test('A mail is shown as it was sent, without what is attached to it', () => mail((app, _) async {
          Mailer.use(LogMailTransport(app.path('mail.log')));
          await Mailer.send(message('Grüße 🫖')
            ..from('shop@x.example', 'The "Shop", Ltd.')
            ..to('bo@x.example', 'Bo')
            ..cc('cc@x.example')
            ..bcc('bcc@x.example')
            ..replyTo('reply@x.example')
            ..html('<p>Hi</p>')
            ..header('X-Campaign', 'spring')
            ..attach('plan.pdf', utf8.encode('CONTENT-OF-IT')));
          final row = (await list(app)).single;
          expect([row['to'], row['recipients'], row['subject'], row['transport'], row['status'], row['error']],
              [['ann@x.example', 'Bo <bo@x.example>'], 4, 'Grüße 🫖', 'log', 'logged', null]);
          final shown = await app.get('mail/message', query: {'id': '${row['id']}'});
          expect([for (final k in const ['from', 'replyTo', 'to', 'cc', 'bcc', 'recipients', 'text', 'html', 'cut', 'attachments']) shown[k]], [
            'The "Shop", Ltd. <shop@x.example>', 'reply@x.example', ['ann@x.example', 'Bo <bo@x.example>'], ['cc@x.example'], ['bcc@x.example'], 4, 'Hi', '<p>Hi</p>', false, //
            [{'name': 'plan.pdf', 'type': 'application/pdf', 'bytes': 13}],
          ]);
          final headers = {for (final h in shown['headers'] as List) h['name']: h['value']};
          expect([headers.keys.toList(), headers['X-Campaign']], [['Date', 'Message-ID', 'MIME-Version', 'X-Campaign'], 'spring']);
          expectContains(app.read('mail.log'), headers['Message-ID'] as String, 'the one that was sent');
          expectNotContains(jsonEncode(shown), base64.encode(utf8.encode('CONTENT-OF-IT')).substring(0, 12));
          expectNotContains(File(app.path('.lyn-cache/studio/mail/${row['id']}.json')).readAsStringSync(), 'CONTENT-OF-IT');
          for (final (id, status) in [('', 400), ('../../.env', 404), ('x', 404), ('${row['id']}/', 404)]) {
            await app.get('mail/message', query: {'id': id}, status: status);
          }
          expect(await app.post('mail/clear'), {'ok': true});
          expect(await list(app), []);
          expectTrue(File(app.path('mail.log')).existsSync());
          await app.get('mail/message', query: {'id': '${row['id']}'}, status: 404);
        }));

    test('One that failed is kept with why, and the app still hears of it', () => mail((app, _) async {
          for (final (transport, name, why) in [
            (Broken<int>(StateError('smtp://app:S3cr/et@1@mail.example said no')) as MailTransport, 'Broken', 'smtp://••••••••@mail.example said no'),
            (Broken<int>(''), 'Broken', 'The mail wasn\'t sent'),
            (SmtpTransport(host: '127.0.0.1', port: 1), 'smtp', null),
            (HttpApiMailTransport(driver: 'Mailgun', apiKey: 'key-1', endpointOverride: 'http://127.0.0.1:1'), 'mailgun', null),
            (HttpApiMailTransport(driver: 'odd', apiKey: 'key-1'), 'http', 'Unsupported HTTP mail driver "odd"'),
          ]) {
            Mailer.use(transport);
            await expectThrowsAsync<Object>(() => Mailer.send(message()));
            final row = (await list(app)).first;
            expect([row['transport'], row['status']], [name, 'failed']);
            why == null ? expectTrue((row['error'] as String).isNotEmpty) : expect(row['error'], why);
          }
          Mailer.use(ArrayMailTransport());
          await Mailer.send(message());
          expect([for (final k in const ['transport', 'status']) (await list(app)).first[k]], ['memory', 'logged']);
        }));

    test('At most 50, 8 MiB, 256 KiB of each text and a day; longer ones are cut and say so', () => mail((app, store) async {
          Mailer.use(ArrayMailTransport());
          for (var i = 0; i < 60; i++) {
            await Mailer.send(message('$i'));
          }
          expect([for (final m in await list(app)) m['subject']], [for (var i = 59; i >= 10; i--) '$i']);
          store.clearMails();
          await Mailer.send(message()..html('<p>${'é' * 150000}</p>'));
          final long = await app.get('mail/message', query: {'id': '${(await list(app)).single['id']}'});
          expect([long['cut'], (long['html'] as String).endsWith('é…'), utf8.encode(long['html'] as String).length <= 256 * 1024 + 3, long['text']], [true, true, true, 'Hi']);
          for (var i = 0; i < 40; i++) {
            await Mailer.send(message('$i')..html('x' * 300000));
          }
          final many = await list(app);
          expectTrue(many.length < 40 && many.length > 25 && many.first['subject'] == '39', '${many.length}');
          store.clearMails();

          final old = DateTime.now().subtract(const Duration(hours: 25));
          store.addMail(message(), transport: 'smtp', status: 'sent', at: old);
          expect(store.mails(), {});
          final many2 = message();
          for (var i = 0; i < 130; i++) {
            many2.bcc('b$i@x.example');
            many2.header('X-$i', 'v' * 1500);
          }
          await Mailer.send(many2);
          final wide = await app.get('mail/message', query: {'id': '${(await list(app)).single['id']}'});
          expect([(wide['bcc'] as List).length, wide['recipients'], (wide['headers'] as List).length, ((wide['headers'] as List)[1]['value'] as String).length], [100, 131, 100, 1001]);
        }));

    test('Nothing is kept in production, for another machine, when nobody looks any more, for a test, or where it can\'t be', () => mail((app, store) async {
          final transport = ArrayMailTransport();
          final on = app.path('.lyn-cache/studio/on.json');
          Future<void> none(String why) async {
            final before = transport.messages.length;
            Mailer.use(transport);
            await Mailer.send(message());
            expect([store.mails().length, transport.messages.length], [0, before + 1], why);
          }

          Env.set('APP_ENV', 'production');
          await none('production');
          expect(await app.tester.get('/_lyn/studio/api/mail', headers: studioCall).then((r) => r.status), 404);
          Env.set('APP_ENV', 'development');
          final until = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
          for (final text in [
            '{"machine":"another","until":$until}', '{"until":$until}', '{"machine":${jsonEncode(Platform.localHostname)}}', '{"machine":${jsonEncode(Platform.localHostname)},"until":"$until"}', '[]', 'no', '',
          ]) {
            File(on).writeAsStringSync(text);
            await none(text);
          }
          File(on).deleteSync();
          await none('nobody looked');
          store.renew();
          Mailer.fake();
          await Mailer.send(message());
          expect([store.mails().length, Mailer.sent.length], [0, 1]);

          Mailer.use(transport);
          await Mailer.send(message());
          expect(store.mails().length, 1);
          File(on).writeAsStringSync('{"machine":${jsonEncode(Platform.localHostname)},"until":${until - 7200}}');
          await none('the day is over: what was there is gone too');
          expect(Directory(app.path('.lyn-cache/studio/mail')).listSync(), []);

          store.renew();
          ActivityStore.keepIn(null);
          await none('a process that isn\'t a server or a command');
          ActivityStore.keepIn(app.path('.lyn-cache'));
          Directory(app.path('.lyn-cache/studio/mail')).deleteSync();
          File(app.path('.lyn-cache/studio/mail')).writeAsStringSync('');
          await none('no folder');
          File(app.path('.lyn-cache/studio/mail')).deleteSync();
          if (!Platform.isWindows) {
            // A link to somewhere else isn't followed
            Directory(app.path('other')).createSync();
            Link(app.path('.lyn-cache/studio/mail')).createSync(app.path('other'));
            await none('a link');
            expect(Directory(app.path('other')).listSync(), []);
          }
        }));

    test('Files of Studio are for this user only, and those of others in the folder are no reason to fail', () => mail((app, store) async {
          Mailer.use(ArrayMailTransport());
          await Mailer.send(message());
          await app.get('schedules');
          if (!Platform.isWindows) {
            for (final f in Directory(app.path('.lyn-cache/studio')).listSync(recursive: true)) {
              expect(f.statSync().mode & 511, f is Directory ? 448 : 384, f.path);
            }
            expect(Directory(app.path('.lyn-cache/studio')).statSync().mode & 511, 448);
          }
          final kept = app.path('.lyn-cache/studio/mail');
          File('$kept/${DateTime.now().microsecondsSinceEpoch + 5}-00000000.json').writeAsStringSync('{"sentAt":1}');
          File('$kept/x.json').writeAsStringSync('no');
          File('$kept/0123456789ab.tmp').writeAsStringSync('of a process that writes it now');
          final left = File('$kept/ba9876543210.tmp')..writeAsStringSync('of one that died');
          left.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 5)));
          expect((await list(app)).length, 1);
          expect([left.existsSync(), File('$kept/0123456789ab.tmp').existsSync()], [false, true]);
          final before = File(app.path('.lyn-cache/studio/on.json')).statSync().modified;
          store.renew();
          expect(File(app.path('.lyn-cache/studio/on.json')).statSync().modified, before, 'not written again within the minute');
        }));

    test('12 MB of anything go out, and take neither long nor much', () => mail((app, _) async {
          final transport = ArrayMailTransport();
          Mailer.use(transport);
          final big = String.fromCharCodes(Uint16List(6 << 20)..fillRange(0, 6 << 20, 0xD800));
          final watch = Stopwatch()..start();
          await Mailer.send(message()
            ..text(big)
            ..html(big));
          expectTrue(watch.elapsed < const Duration(seconds: 5), '${watch.elapsed}');
          expect(transport.messages.length, 1);
          final shown = await app.get('mail/message', query: {'id': '${(await list(app)).single['id']}'});
          expect([shown['cut'], (shown['text'] as String).length < 100000], [true, true]);
        }));

    test('An app that serves itself keeps them as well, with Studio on', () async {
      for (final studio in [true, false]) {
        await withStudio((app) async {
          Mailer.use(ArrayMailTransport());
          await app.app.listen(port: 0);
          await Mailer.send(message());
          expect(ActivityStore(app.path('.lyn-cache')).mails().length, studio ? 1 : 0);
          await app.app.close();
        }, database: false, studio: studio);
      }
    });

    test('A mail that a served app sends is in the list, also where the app keeps its files elsewhere', () async {
      const api = '''
@Route('/api/send')
Future<Dict> sendMail() async {
  Mailer.use(ArrayMailTransport());
  await Mailer.send(MailMessage()..from('shop@x.example')..to('ann@x.example')..subject('From the app')..text('hi'));
  return {'sent': true};
}
''';
      for (final own in [false, true]) {
        await withApp({'pages/index.lynd': 'LynNode Home() => (<p>hi</p>);', 'api/mail.lynd': api}, (app) async {
          expectContains(await pageOf(app, '/api/send'), 'true');
          final store = ActivityStore(app.activityDir ?? app.config.cacheDir);
          expect([for (final m in store.mails().values) m['subject']], ['From the app']);
        }, prepare: (app) {
          if (own) app.activityDir = '${app.config.root}/kept';
          ActivityStore(app.activityDir ?? app.config.cacheDir).renew(); // as when Studio is open
        });
      }
    });

    test('A mail that a job sends in another process is in the list', () async {
      await withStudio((app) async {
        await app.get('overview');
        Mailer.queue(message('From the queue'));
        Db.disconnectAll();
        final done = await Process.run(Platform.resolvedExecutable, ['run', 'bin/lynd.dart', 'queue:work', '--once', '--queue=mail', '--dir=${app.dir}']);
        if (done.exitCode != 0) throw TestFailure('queue:work: ${done.stdout}${done.stderr}');
        final row = (await list(app)).single;
        expect([row['subject'], row['to'], row['transport'], row['status']], ['From the queue', ['ann@x.example'], 'memory', 'logged']);
      }, files: const {'ui/pages/index.lynd': 'LynNode Home() => (<p>hi</p>);'});
    });
  });

  group('Mail', () {
    test('A queued mail keeps every byte of what is attached, its copies and its headers', () {
      final bytes = List.generate(256, (i) => i);
      final m = MailMessage.fromMap(jsonDecode(jsonEncode((MailMessage()
            ..from('shop@x.example')
            ..to('ann@x.example')
            ..header('Bcc', 'di@x.example')
            ..cc('cy@x.example', 'Cy "C"')
            ..header('X-Order', '7')
            ..attach('all bytes.bin', bytes))
          .toMap())) as Map<String, dynamic>);
      expect([m.attachments.single.name, m.attachments.single.bytes.toList(), m.allRecipients, m.ccAddrs.single.name, m.topHeaders.toList()], [
        'all bytes.bin', bytes, ['ann@x.example', 'cy@x.example', 'di@x.example'], 'Cy "C"', [('X-Order', '7')], //
      ]);
    });

    test('A Bcc that is given as a header is one: delivered, and not in the mail', () {
      final m = MailMessage()
        ..from('shop@x.example')
        ..to('ann@x.example')
        ..header('bcc', 'one@x.example, "Lee, \\"Bo\\"" <bo@x.example>,, Cy <cy@x.example>');
      expect(m.allRecipients, ['ann@x.example', 'one@x.example', 'bo@x.example', 'cy@x.example']);
      expect([for (final a in m.bccAddrs) a.name], [null, 'Lee, "Bo"', 'Cy']);
      // (the letters alone may be in a random id)
      expect(RegExp(r'^\s*bcc\s*:', multiLine: true, caseSensitive: false).hasMatch(m.toMime()), false);
      expectThrows<ArgumentError>(() => MailMessage().header('Bcc', 'nobody'));
    });
  });

  group('Studio: connections', () {
    /// `reports` is another database, `gone` is one that can't be opened.
    Future<void> two(Future<void> Function(StudioApp app) body) => withStudio(body, setUp: (app) {
          Db.connection().execute('CREATE TABLE shop (id INTEGER PRIMARY KEY, name TEXT)');
          Db.connection().execute("INSERT INTO shop (name) VALUES ('of the default')");
          Db.connect(':memory:', name: 'reports', isDefault: false);
          Db.connection('reports').execute('CREATE TABLE shop (id INTEGER PRIMARY KEY, name TEXT)');
          Db.connection('reports').execute("INSERT INTO shop (name) VALUES ('of the reports'), ('second')");
          Db.register('gone', () => throw StateError("can't open mysql://app:S3cr/et@1@db.example/x"), dialect: 'mysql');
          Db.register('unknown', () => DbConnection(NoDatabase(), name: 'unknown'));
        });

    String schema([String? name]) => jsonEncode(Db.select("SELECT name, sql FROM sqlite_master ORDER BY name", const [], name));

    test('They are listed without being opened, the default first', () => two((app) async {
          expect(await app.get('db/connections'), {
            'default': 'default',
            'connections': [
              {'name': 'default', 'driver': 'sqlite'}, {'name': 'gone', 'driver': 'mysql'}, {'name': 'unknown', 'driver': null}, {'name': 'reports', 'driver': 'sqlite'}, //
            ],
          });
        }));

    test('None is none', () => withStudio((app) async => expect(await app.get('db/connections'), {'default': null, 'connections': []}), database: false));

    test('Each answers for itself, and nothing is counted on another than the default', () => two((app) async {
          final asked = <String>[];
          void note(QueryEvent e) => asked.add(e.sql);
          Db.onQueryEvent(note);
          Object? rows(Map<String, dynamic> answer) => (answer['tables'] as List).firstWhere((t) => t['name'] == 'shop')['rows'];
          expect(rows(await app.get('db/tables')), 1);
          asked.clear();
          expect(rows(await app.get('db/tables', query: {'connection': 'reports'})), null);
          Db.offQueryEvent(note);
          expect(asked.where((q) => q.contains('COUNT')).toList(), []);
          for (final (name, first) in [(null, 'of the default'), ('', 'of the default'), ('default', 'of the default'), ('reports', 'of the reports')]) {
            final page = await app.get('db/rows', query: {'table': 'shop', if (name != null) 'connection': name});
            expect((page['items'] as List).first['name'], first, name);
            final read = await app.post('db/query', {'sql': 'SELECT name FROM shop ORDER BY id', 'connection': name});
            expect((read['rows'] as List).first['name'], first, name);
          }
          expectContains(await app.refused('db/query', {'sql': "UPDATE shop SET name = 'x'", 'connection': 'reports'}, 403), 'Not run, because ');
          await app.post('db/query', {'sql': "UPDATE shop SET name = 'x'", 'connection': 'reports', 'allowWrite': true});
          expect([Db.table('shop').get().first['name'], Db.table('shop', 'reports').get().first['name']], ['of the default', 'x']);
        }));

    test('One that isn\'t there is refused by every action, before anything else', () => two((app) async {
          final long = 'é' * 130;
          for (final name in ['nope', 'Default', long]) {
            final why = 'No connection is called "${name == long ? '${'é' * 100}…' : name}"';
            for (final (action, query) in [('db/tables', const <String, String>{}), ('db/rows', {'table': 'nope'}), ('migrations', const <String, String>{})]) {
              expect((await app.get(action, query: {...query, 'connection': name}, status: 404))['error'], why, action);
            }
            for (final (action, body) in [('db/query', {'sql': ''}), ('migrations/run', const <String, Object>{}), ('migrations/rollback', const <String, Object>{})]) {
              expect(await app.refused(action, {...body, 'connection': name}, 404), why, action);
            }
          }
          for (final action in ['db/query', 'migrations/run', 'migrations/rollback']) {
            expect(await app.refused(action, {'connection': ['reports']}, 422), '"connection" must be text', action);
          }
        }));

    test('Migrations: another connection is only looked at, and nothing of the default changes', () => withStudio((app) async {
          Db.connect(':memory:', name: 'reports', isDefault: false);
          final before = schema();
          final list = await app.get('migrations', query: {'connection': 'reports'});
          expect([list['runnable'], (list['migrations'] as List).single['status']], [false, 'pending']);
          for (final action in ['migrations/run', 'migrations/rollback']) {
            expect(await app.refused(action, {'connection': 'reports'}, 422), "This app's migrations run on the default connection only");
          }
          expect([schema(), schema('reports')], [before, '[]']);
          expect((await app.post('migrations/run', {'connection': 'default'}))['applied'], ['one']);
          expect((await app.get('migrations'))['runnable'], true);
        }, setUp: (app) => app.migrations.add(Migration(name: 'one', up: () => Schema.create('t', (t) => t.id()), down: () => Schema.dropIfExists('t')))));

    test('Reading everything makes and changes nothing, on any connection', () => two((app) async {
          final before = [schema(), schema('reports')];
          for (final action in const ['overview', 'db/connections', 'queue', 'cache', 'schedules', 'live', 'mail', 'impersonation', 'diagnostics', 'graph', 'ui/catalog']) {
            await app.get(action);
          }
          for (final connection in const [null, 'reports']) {
            final query = {if (connection != null) 'connection': connection};
            await app.get('db/tables', query: query);
            await app.get('migrations', query: query);
            await app.get('db/rows', query: {...query, 'table': 'shop'});
          }
          expect([schema(), schema('reports')], before);
        }));

    test('One that can\'t be opened says why, without its password; it is tried again each time', () => two((app) async {
          const why = "can't open mysql://••••••••@db.example/x";
          for (final action in ['db/tables', 'db/rows', 'migrations']) {
            expect((await app.get(action, query: {'connection': 'gone', 'table': 'shop'}, status: 500))['error'], why, action);
          }
          expect(await app.refused('db/query', {'sql': 'SELECT 1', 'connection': 'gone'}, 500), why);
          Db.register('gone', () => DbConnection(SqliteDbDriver(':memory:'), name: 'gone'));
          expect((await app.get('db/tables', query: {'connection': 'gone'}))['tables'], []);
          // A database that Studio knows no read-only mode for runs nothing unless that is allowed
          expectContains(await app.refused('db/query', {'sql': 'SELECT 1', 'connection': 'unknown'}, 403), 'this database has no read-only mode');
        }));
  });

  group('Studio: without a database', () {
    const why = "can't open mysql://••••••••@db.example/x";

    test('One that is down: Studio opens all the same, says why where it is needed, and works again when it is back', () => withStudio((app) async {
          var isDown = true;
          Db.register('default', () => isDown ? throw StateError("can't open mysql://app:S3cr/et@1@db.example/x") : DbConnection(SqliteDbDriver(':memory:')), //
              isDefault: true, dialect: 'mysql');
          final overview = await app.get('overview');
          expect([overview['dbConnected'], overview['dbDriver'], overview['tablesCount']], [false, 'mysql', 0]);
          for (final action in ['db/tables', 'migrations', 'queue']) {
            expect((await app.get(action, status: 500))['error'], why, action);
          }
          for (final (action, body) in <(String, Map<String, Object>)>[
            ('db/query', {'sql': 'SELECT 1'}), ('migrations/run', {}), ('migrations/rollback', {}), ('queue/work', {}), ('queue/retry', {'id': 'x'}), ('queue/forget', {'all': true}), //
          ]) {
            expect(await app.refused(action, body, 500), why, action);
          }
          final catalog = await app.get('ui/catalog');
          expect([catalog['tables'], (catalog['catalog'] as List).isEmpty], [[], false], 'components can be added without it');
          isDown = false;
          expect((await app.get('overview'))['dbConnected'], true);
          expect((await app.post('db/query', {'sql': 'SELECT 1 AS n'}))['rows'], [{'n': 1}]);
        }, database: false));

    test('None: every action that needs one says so, before it looks at the rest', () => withStudio((app) async {
          for (final (action, body) in <(String, Map<String, Object>)>[
            ('db/query', {'sql': ''}), ('migrations/run', {}), ('migrations/rollback', {}), ('queue/work', {}), ('queue/retry', {}), ('queue/forget', {}), //
          ]) {
            expect(await app.refused(action, body, 400), 'Database is not connected', action);
          }
          expect((await app.get('db/rows', status: 400))['error'], 'Database is not connected');
          expect([for (final k in const ['dbConnected', 'dbDriver', 'tablesCount']) (await app.get('overview'))[k]], [false, null, 0]);
        }, database: false));

    test('A mistake in the SQL, a migration that fails after one that ran', () => withStudio((app) async {
          expectContains(await app.refused('db/query', {'sql': 'SELEC 1', 'allowWrite': true}, 500), 'syntax error');
          await app.get('db/rows', query: {'table': 'gone'}, status: 404);
          expectContains(await app.refused('migrations/run', {}, 500), 'nowhere');
          expect([for (final m in (await app.get('migrations'))['migrations'] as List) m['status']], ['ran', 'pending']);
        }, setUp: (app) => app.migrations.addAll([
              Migration(name: 'first', up: () => Schema.create('t', (t) => t.id()), down: () {}),
              Migration(name: 'second', up: () => Db.execute('INSERT INTO nowhere VALUES (1)'), down: () {}),
            ])));
  });

  group('Mask', () {
    test('What no message shows', () {
      Env.reset();
      try {
        Env.set('API_TOKEN', 'tok&en/1');
        Env.set('SHORT_SECRET', 'abc');
        Env.set('HOME_SECRET', Directory.systemTemp.path);
        Env.set('GONE_SECRET', '/no/such/folder/here');
        const o = Mask.hidden;
        for (final (text, shown) in [
          ('redis://app:S3cr/et@1@host/0 is down', 'redis://$o@host/0 is down'), ('app:S3cr/et@1@host', '$o@host'), ('mail for ann@x.example', 'mail for ann@x.example'), //
          ('mysql://db.example/x', 'mysql://db.example/x'), ('{"id":7,"to":"ann@x.example"}', '{"id":7,"to":"ann@x.example"}'), //
          ('{"url":"app:s3cret@host"}', '{"url":"$o@host"}'), (r'{\"id\":7,\"to\":\"ann@x.example\"}', r'{\"id\":7,\"to\":\"ann@x.example\"}'), //
          ("dsn=':s3cret@host'", "dsn='$o@host'"), ('Password=hunter2; host=db', 'Password=$o; host=db'), ("pwd = 'a b' x", 'pwd = $o x'), ('passwd="a b', 'passwd=$o'), //
          ('the token tok&en/1, or tok%26en%2F1', 'the token $o, or $o'), ('abc stays', 'abc stays'), ('in ${Directory.systemTemp.path}/x', 'in ${Directory.systemTemp.path}/x'), //
          ('at /no/such/folder/here', 'at $o'), ('a@b: nothing before it', 'a@b: nothing before it'), ('see http://a@b@c/ and x:y@z', 'see http://$o@c/ and $o@z'),
        ]) {
          expect(Mask.message(text), shown, text);
        }
        expect(Mask.message('é' * 1200), '${'é' * 1000}…');
        expect(Mask.message('🫖' * 1000), '🫖' * 1000);
        expect(Mask.message('🫖' * 1001), '${'🫖' * 1000}…');
        final watch = Stopwatch()..start();
        Mask.message('x:' * (5 << 20));
        Mask.message(':@' * (5 << 20));
        expectTrue(watch.elapsed < const Duration(seconds: 2), '${watch.elapsed}');
        for (final (error, shown) in [
          (ArgumentError('one'), 'one'), (StateError('two'), 'two'), (const FormatException('three'), 'three'), (Exception('four'), 'four'), (const FileSystemException('five', '/x'), "five, path = '/x'"), ('six', 'six'), //
        ]) {
          expect(Mask.error(error), shown);
        }
      } finally {
        Env.reset();
      }
    });

    test('Texts are cut between characters', () {
      for (final (text, bytes, cut) in [('abc', 3, 'abc'), ('abcd', 3, 'abc…'), ('ééé', 5, 'éé…'), ('🫖🫖', 7, '🫖…'), ('🫖🫖', 8, '🫖🫖'), ('€€', 5, '€…'), ('', 0, '')]) {
        expect(Mask.start(text, bytes).text, cut, text);
      }
    });
  });

  group('Private files', () {
    test('A lock is one, also in this process, until it is released; a file that can\'t be made is no lock', () {
      final dir = Directory.systemTemp.createTempSync('lyn_files_').path;
      try {
        final held = PrivateFiles.lock('$dir/a');
        expect([held.isHeld, held.isBusy, held.isMissing], [true, false, false]);
        final other = PrivateFiles.lock('$dir/a');
        expect([other.isHeld, other.isBusy], [false, true]);
        other.release();
        expectTrue(PrivateFiles.lockWithin('$dir/a', const Duration(milliseconds: 20)).isBusy);
        held.release();
        final first = PrivateFiles.lock('$dir/a', shared: true), second = PrivateFiles.lock('$dir/a', shared: true);
        expect([first.isHeld, second.isHeld, PrivateFiles.lock('$dir/a').isBusy], [true, true, true]);
        first.release();
        second.release();
        expect([PrivateFiles.lock('$dir/no/a').isMissing, PrivateFiles.lock('$dir/b', create: false).isMissing], [true, true]);
        if (!Platform.isWindows) expectTrue(PrivateFiles.lock('$dir/a', isNew: true).isMissing);
        expect([PrivateFiles.write('$dir/no/x', const [1]), PrivateFiles.folder('$dir/a')], [false, false]);
        Directory('$dir/taken').createSync();
        expect([PrivateFiles.write('$dir/taken', const [1]), Directory(dir).listSync().where((f) => f.path.endsWith('.tmp')).length], [false, 0]);
        PrivateFiles.delete('$dir/nothing');
      } finally {
        Directory(dir).deleteSync(recursive: true);
      }
    });
  });
}

/// A Redis that is down, whose driver repeats the address it was given.
class Refusing extends RedisLiveTransport {
  final String url;
  Refusing(this.url) : super(host: '127.0.0.1', port: 1);
  @override
  Future<void> publish(LiveEvent event) => throw StateError("can't reach $url now");
  @override
  Future<List<LiveEvent>> recent(int limit) => throw StateError("can't reach $url now");
}

class RefusingCache extends MemoryCacheStore {
  final String url;
  RefusingCache(this.url);
  @override
  Never entries(int limit) => throw StateError("can't reach $url now");
}

/// A driver whose database Studio knows nothing of.
class NoDatabase implements DbDriver {
  @override
  String get dialect => 'oracle';
  @override
  List<Map<String, dynamic>> select(String sql, [List<dynamic> params = const []]) => throw StateError('nothing to run "$sql"');
  @override
  int execute(String sql, [List<dynamic> params = const []]) => throw StateError('nothing to run "$sql"');
  @override
  int get lastInsertId => 0;
  @override
  void close() {}
}
