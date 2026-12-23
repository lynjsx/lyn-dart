/// What the other ports could do and this one couldn't, before 0.3.0.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'fake_servers.dart';
import 'harness.dart';

class _Author extends Model {
  @override
  String get table => 'authors';
  @override
  List<String> get fillable => const ['name'];
  @override
  Map<String, RelationDef> get relations => {'posts': const RelationDef(kind: RelationKind.hasMany, factory: _Post.new, foreignKey: 'author_id', localKey: 'id')};
}

class _Post extends Model {
  @override
  String get table => 'posts';
  @override
  List<String> get fillable => const ['title', 'author_id'];
  @override
  Map<String, RelationDef> get relations => {
        'comments': const RelationDef(kind: RelationKind.hasMany, factory: _Comment.new, foreignKey: 'post_id', localKey: 'id'),
        'author': const RelationDef(kind: RelationKind.belongsTo, factory: _Author.new, foreignKey: 'id', localKey: 'author_id'),
      };
}

class _Comment extends Model {
  @override
  String get table => 'comments';
}

void registerAlignmentTests() {
  group('Queries', () {
    void orders() {
      Db.connect('sqlite::memory:');
      Schema.create('orders', (t) {
        t.id();
        t.integer('shop');
        t.string('status');
        t.float('total');
        t.string('owner').nullable();
      });
      for (final (shop, status, total, owner) in [(1, 'open', 10, 'ann'), (1, 'paid', 5.5, 'bo'), (1, 'paid', 4.5, 'ann'), (2, 'open', 99, 'ann')]) {
        db('orders').insert({'shop': shop, 'status': status, 'total': total, 'owner': owner});
      }
    }

    test('groups, pluck, whereNotIn, distinct, increment', () {
      orders();
      Query mine() => db('orders').where('shop', 1).whereGroup((q) => q.where('status', 'open').orWhere('owner', 'ann'));
      expect(mine().orderBy('id').pluck('id'), [1, 3], "the other shop's order isn't in it");
      expect(mine().sum('total'), 14.5);
      expect(db('orders').where('id', 4).orWhereGroup((q) => q.where('shop', 1).where('status', 'open')).orderBy('id').pluck('id'), [1, 4]);
      expect(db('orders').whereNotIn('owner', ['ann']).pluck('orders.owner'), ['bo']);
      expect(db('orders').whereNotIn('id', []).count(), 4);
      expect(db('orders').distinct().select(['owner']).count(), 2);
      expect(db('orders').distinct().orderBy('owner').pluck('owner'), ['ann', 'bo']);
      expect(db('orders').where('id', 1).increment('total', 2, {'status': 'paid'}), 1);
      db('orders').where('id', 1).decrement('total', 0.5);
      expect(db('orders').where('id', 1).first(), {'id': 1, 'shop': 1, 'status': 'paid', 'total': 11.5, 'owner': 'ann'});
      expect(db('orders').where('id', 2).value('total'), 5.5);
      // A filter that can't be part of the query is an error, not left out
      expectThrows<ArgumentError>(() => db('orders').whereGroup((q) {}).delete());
      expectThrows<ArgumentError>(() => db('orders').whereGroup((q) => q.where('1=1 --', 1)).delete());
      expectThrows<ArgumentError>(() => db('orders').increment('total = 0 --'));
      expectThrows<StateError>(() => db('orders').groupBy('shop').sum('total'));
      expect(db('orders').count(), 4);
    });

    test('update, delete, increment and decrement refuse limit, offset, join and groupBy', () {
      orders();
      Query mine() => db('orders').where('shop', 1);
      final before = db('orders').orderBy('id').get();
      final parts = <String, Query Function()>{
        'limit': () => mine().limit(1),
        'offset': () => mine().offset(1),
        'join': () => mine().join('orders', 'orders.id', 'orders.id'),
        'groupBy': () => mine().groupBy('status'),
      };
      final changes = <String, int Function(Query)>{
        'update': (q) => q.update({'status': 'x'}),
        'delete': (q) => q.delete(),
        'increment': (q) => q.increment('total'),
        'decrement': (q) => q.decrement('total'),
      };
      parts.forEach((part, query) => changes.forEach((what, change) {
            var said = '';
            try {
              change(query());
            } on StateError catch (e) {
              said = e.message;
            }
            expect(said.startsWith("$what() can't follow $part()") && said.contains('whereIn('), true, '$what after $part: $said');
            expect(db('orders').orderBy('id').get(), before, '$what after $part changed rows');
          }));
      // A read leaves no limit behind: the same query can be used for a change
      final q = mine();
      q.first();
      q.paginate(page: 1, perPage: 1);
      expect(q.get().length, 3);
      expect(db('orders').whereIn('id', mine().orderBy('id').limit(1).pluck('id')).delete(), 1);
      expect(q.orderBy('id').delete(), 2);
      expect(db('orders').pluck('id'), [4]);
    });

    test('live() follows the table when a row can be found by something else than its id', () {
      orders();
      expect(Live.trackReads(() => db('orders').where('id', 1).get()).$2, ['table:orders', 'table:orders:1']);
      expect(Live.trackReads(() => db('orders').where('id', 1).orWhere('shop', 2).get()).$2, ['table:orders']);
    });

    test('after a commit, and never after a rollback', () async {
      orders();
      final did = <String>[];
      final logged = <String>[];
      ErrorLog.handler = (where, error, stack) => logged.add('$where: $error');
      try {
        Db.afterCommit(() => did.add('now'));
        Db.transaction(() {
          Db.afterCommit(() => did.add('outer ${db('orders').count()}'));
          db('orders').where('id', 1).delete();
          expectThrows<StateError>(() => Db.transaction(() {
                Db.afterCommit(() => did.add('inner, rolled back'));
                throw StateError('no');
              }));
          Db.transaction(() => Db.afterCommit(() => throw StateError('mail is down')));
          Db.afterCommit(() async => throw StateError('later'));
          Db.afterCommit(() => did.add('last'));
          expect(did, ['now']);
        });
        expect(did, ['now', 'outer 3', 'last']);
        expectThrows<StateError>(() => Db.transaction(() {
              Db.afterCommit(() => did.add('never'));
              throw StateError('no');
            }));
        await Db.transactionAsync(() async {
          Db.afterCommit(() => did.add('async'));
          await Future<void>.delayed(Duration.zero);
        });
        await Future<void>.delayed(Duration.zero);
        expect(did, ['now', 'outer 3', 'last', 'async']);
        expect(logged, ['After a commit: Bad state: mail is down', 'After a commit: Bad state: later']);
      } finally {
        ErrorLog.handler = null;
      }
    });

    test('relations inside relations', () {
      Db.connect('sqlite::memory:');
      Schema.create('authors', (t) { t.id(); t.string('name'); t.timestamps(); });
      Schema.create('posts', (t) { t.id(); t.integer('author_id'); t.string('title'); t.timestamps(); });
      Schema.create('comments', (t) { t.id(); t.integer('post_id'); t.string('body'); });
      for (var a = 1; a <= 3; a++) {
        Model.create(_Author.new, {'name': 'A$a'});
        for (var p = 0; p < 2; p++) {
          final post = Model.create(_Post.new, {'title': 'P$a$p', 'author_id': a});
          if (a < 3) db('comments').insert({'post_id': post.id, 'body': 'C$a$p'});
        }
      }
      var queries = 0;
      void count(String sql, List<dynamic> bindings, double ms) => queries++;
      Db.onQuery(count);
      final all = Model.query(_Author.new).orderBy('id').withRelations(['posts.comments', 'posts.author']).get();
      Db.offQuery(count);
      expect(queries, 4, 'one for each relation');
      final first = all.first.toMap()['posts'] as List;
      expect(first.length, 2);
      expect((first[1]['comments'] as List).single['body'], 'C11');
      expect(first[0]['author']['name'], 'A1');
      expect((all.last.toMap()['posts'] as List).first['comments'], const []);
      expectContains('${expectThrows<ArgumentError>(() => Model.query(_Author.new).withRelations(['posts.likes']))}', 'Unknown relation "likes" in "posts.likes" on model posts');
    });

    test('Schema.table changes a table', () {
      orders();
      Schema.table('orders', (t) {
        t.renameColumn('owner', 'buyer');
        t.string('note').nullable();
        t.integer('items').defaultValue(1).index();
        t.string('code').nullable().unique();
        t.dropColumn('status');
      });
      expect([for (final c in Schema.columns('orders')) c['name']], ['id', 'shop', 'total', 'buyer', 'note', 'items', 'code']);
      expect(db('orders').where('id', 2).value('items'), 1);
      db('orders').where('id', 1).update({'code': 'x'});
      expectThrows<Object>(() => db('orders').where('id', 2).update({'code': 'x'}));
      expectThrows<ArgumentError>(() => Schema.table('orders', (t) => t.string('must')));
      // All or nothing
      expectThrows<Object>(() => Schema.table('orders', (t) {
            t.string('a').nullable();
            t.dropColumn('gone');
          }));
      expectFalse(Schema.columns('orders').any((c) => c['name'] == 'a'));
    });
  });

  group('Redis', () {
    test('one connection for all, with a password and TLS, and after it broke', () async {
      final servers = await FakeServers.start();
      try {
        final redis = servers.redis();
        final big = 'é' * 300000;
        final answers = await Future.wait([
          redis.command(['SET', 'a', big]),
          redis.command(['GET', 'a']),
          redis.command(['GET', 'none']),
          redis.command(['ODD']),
          redis.command(['CONNECTIONS']),
        ]);
        expect(answers[0], 'OK');
        expectTrue(answers[1] == big);
        expect(answers[2], null);
        expect('${answers[3]}', '[1, Redis: ERR inside, ok]');
        expect(answers[4], 1);
        expect((await expectThrowsAsync<RedisException>(() => redis.command(['NOPE', 'secret words']))).message, "ERR unknown command 'NOPE'");
        await expectThrowsAsync<RedisException>(() => redis.command(['DROP']));
        expect(await redis.command(['CONNECTIONS']), 2, 'it connects again');

        final port = servers.port('rediss');
        final tls = RedisRespClient.url('rediss://app:secret@localhost:$port/1', caFile: servers.ca);
        expectTrue(await tls.command(['GET', 'a']) == big);
        // Not a certificate that the system knows, and not one for this name
        for (final client in [RedisRespClient.url('rediss://:secret@localhost:$port'), RedisRespClient.url('rediss://:secret@127.0.0.1:$port', caFile: servers.ca)]) {
          expectContains('${await expectThrowsAsync<RedisException>(() => client.command(['GET', 'a']))}', 'no encrypted connection');
        }
        final wrong = RedisRespClient(port: servers.port('redis'), password: 'guess');
        expectContains('${await expectThrowsAsync<RedisException>(() => wrong.command(['GET', 'a']))}', 'WRONGPASS');
        for (final url in ['http://x', 'redis://h/a', 'redis://h/1/2', 'redis://:secret@']) {
          expectNotContains('${expectThrows<ArgumentError>(() => RedisRespClient.url(url))}', 'secret');
        }
        await redis.close();
        await tls.close();
      } finally {
        servers.stop();
      }
      await expectThrowsAsync<RedisException>(() => servers.redis().command(['GET', 'a']));
    });

    test('a cache for several servers', () async {
      final servers = await FakeServers.start();
      try {
        final client = servers.redis();
        final cache = RedisCacheStore(client, prefix: 'shop*:');
        await client.command(['SET', 'shopping', 'kept']);
        for (var i = 0; i < 5; i++) {
          await cache.put('k$i', {'n': i});
        }
        expect(await cache.get('k3'), {'n': 3});
        expect(await cache.has('k3'), true);
        expect(await cache.increment('n', 2), 2);
        expect(await cache.decrement('n'), 1);
        await cache.forget('k3');
        expect(await cache.get('k3'), null);
        await cache.flush();
        expect(await cache.get('k1'), null);
        expect(await client.command(['GET', 'shopping']), 'kept');
        await expectThrowsAsync<StateError>(() => RedisCacheStore(client, prefix: '').flush());
        await client.close();
      } finally {
        servers.stop();
      }
    });
  });

  group('Sessions in a store', () {
    String? cookieOf(LynResponse r) => r.cookies.where((c) => c.name == Session.cookieName).lastOrNull?.value;
    Future<LynResponse> visit(String? cookie, FutureOr<void> Function() fn, {Map<String, String> headers = const {}}) => Session.withSession(
          LynRequest(method: 'GET', rawUri: '/', headers: {if (cookie != null) 'cookie': '${Session.cookieName}=$cookie'}),
          () async {
            await fn();
            return LynResponse.text('ok', headers: headers);
          },
        );

    Future<void> check(SessionStore store, Future<String> Function() everything) async {
      Session.use(store);
      try {
        expect(cookieOf(await visit(null, () {})), null, 'a visit that keeps nothing has no session');
        final guest = cookieOf(await visit(null, () {
          Session.put('cart', [1, 2]);
          Session.flash('note', 'hi');
        }))!;
        expectNotContains(await everything(), guest, 'the store has only a hash of the id');

        final fresh = await visit(guest, () {
          expect(Session.get('cart'), [1, 2]);
          expect(Session.getFlash('note'), 'hi');
        });
        expectTrue(cookieOf(fresh) != null); // (the flash message is gone now)
        await visit(guest, () => expect(Session.getFlash('note'), null));

        // Two requests at once keep what the other one changed
        await Future.wait([
          visit(guest, () async {
            Session.put('a', 1);
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }),
          visit(guest, () => Session.put('b', 2)),
        ]);
        await visit(guest, () => expect([Session.get('a'), Session.get('b')], [1, 2]));

        await store.create('both', {}, 60);
        await Future.wait([for (var i = 0; i < 8; i++) store.change('both', (d) => d['$i'] = i, 60)]);
        expect((await store.load('both'))!.length, 8, 'changes at once');
        await store.delete('both');

        // Signing in gives another id, and the one before is of no use
        final user = cookieOf(await visit(guest, () => Auth.login({'id': 7})))!;
        expectTrue(user != guest);
        await visit(guest, () => expect([Auth.user(), Session.get('cart')], [null, null]));
        await visit(user, () => expect([Auth.user(), Session.get('cart')], [{'id': 7}, [1, 2]]));

        // A request that was on its way while the user signed out doesn't bring the session back
        final out = Completer<void>();
        final late = visit(user, () async {
          Session.put('late', 1);
          await out.future;
          expect(await Session.refresh(), false);
        });
        expect(cookieOf(await visit(user, Auth.logout)), '');
        out.complete();
        expect(cookieOf(await late), null);
        await visit(user, () => expect(Auth.user(), null));
        // An id that the visitor made up isn't taken
        expectTrue(cookieOf(await visit('a' * 48, () => Session.put('x', 1))) != 'a' * 48);
      } finally {
        Session.reset();
      }
    }

    test('the database', () async {
      Db.connect('sqlite::memory:');
      final store = DatabaseSessions();
      await check(store, () async => jsonEncode(Db.select('SELECT * FROM _lyn_sessions')));

      await store.create('old', {'a': 1}, -1);
      expect(await store.load('old'), null);
      expect(await store.change('old', (d) => d['b'] = 1, 60), null);
      // While it is used it goes on, and so does the cookie
      Session.useDefault();
      final id = cookieOf(await visit(null, () => Session.put('a', 1)))!;
      expect(cookieOf(await visit(id, () {})), null);
      final row = Db.select('SELECT * FROM _lyn_sessions ORDER BY expires_at DESC').first;
      final aged = (jsonDecode(row['data'] as String) as Map)..['_lyn_at'] = 1;
      Db.execute('UPDATE _lyn_sessions SET data = ?, expires_at = expires_at - 5000 WHERE id = ?', [jsonEncode(aged), row['id']]);
      expect(cookieOf(await visit(id, () {}, headers: {'Cache-Control': 'public, max-age=60'})), null, 'not in an answer that visitors share');
      expect(cookieOf(await visit(id, () {})), id);
      expect(Db.select('SELECT expires_at FROM _lyn_sessions WHERE id = ?', [row['id']]).single, {'expires_at': row['expires_at']});

      // Without its store a visitor is a guest, and keeps the cookie
      final logged = <String>[];
      ErrorLog.handler = (where, error, stack) => logged.add(where);
      try {
        Db.execute('DROP TABLE _lyn_sessions');
        expect(cookieOf(await visit(id, () => expect(Session.get('a'), null))), null);
        expect(cookieOf(await visit(null, () => Session.put('a', 1))), null);
        expect(logged, ['Reading a session', 'Saving a session']);
      } finally {
        ErrorLog.handler = null;
        Session.reset();
      }
    });

    test('Redis', () async {
      final servers = await FakeServers.start();
      final redis = servers.redis();
      try {
        await check(RedisSessions(redis), () async {
          final keys = (await redis.command(['SCAN', '0', 'MATCH', 'lyn:session:*']) as List)[1] as List;
          return '$keys ${[for (final k in keys) await redis.command(['GET', '$k'])]}';
        });
        final store = RedisSessions(redis);
        await store.create('k', {'a': 1}, 60);
        expect(await store.change('k', (d) { d['b'] = 2; }, 60), {'a': 1, 'b': 2});
        await store.delete('k');
        expect(await store.change('k', (d) => d['b'] = 2, 60), null);
      } finally {
        await redis.close();
        servers.stop();
      }
    });
  });

  group('Live', () {
    Future<void> until(bool Function() ok, String what) async {
      for (var i = 0; i < 300; i++) {
        if (ok()) return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      throw TestFailure('waited for $what');
    }

    LynRequest ask(String query, [String? cookie]) =>
        LynRequest(method: 'GET', rawUri: '/_lyn/live?$query', headers: {if (cookie != null) 'cookie': '${Session.cookieName}=$cookie'});

    test('push: pages are told where to listen, rules are asked each time, and there is a limit', () async {
      Live.reset();
      Session.reset();
      Db.connect('sqlite::memory:');
      Session.use(DatabaseSessions());
      try {
        var isOpen = true;
        Live.channel('chat:{room}', (ch, params, req) => isOpen && Auth.user() != null);
        final app = LynApp()..registerEndpoint('/in', 'in', (r) { Auth.login({'id': 1}); return {}; })..registerEndpoint('/out', 'out', (r) { Auth.logout(); return {}; });
        Future<String> signIn() async => (await app.handle(LynRequest(method: 'GET', rawUri: '/in'))).cookies.single.value;
        Future<LynResponse> open(String cookie, [int since = 0]) => app.handle(ask('channels=chat:1&since=$since&stream=1', cookie));
        Map<String, dynamic> json(LynResponse r) => jsonDecode(r.body) as Map<String, dynamic>;

        final ann = await signIn(), bo = await signIn();
        expectFalse(json(await app.handle(ask('channels=chat:1', ann))).containsKey('hubUrl'));
        Live.push(maxConnections: 2);
        final first = await app.handle(ask('channels=chat:1', ann));
        final cursor = json(first)['cursor'] as int;
        expect(json(first)['hubUrl'], '/_lyn/live?channels=chat%3A1&since=$cursor&stream=1');
        final again = await app.handle(LynRequest(method: 'GET', rawUri: '/_lyn/live?channels=chat:1&since=$cursor', headers: {'cookie': '${Session.cookieName}=$ann', 'if-none-match': first.header('etag')!}));
        expect(again.status, 200, 'a page that polls learns the address though nothing happened');

        final heard = <String, List<String>>{'ann': [], 'bo': []};
        final ended = <String>[];
        void follow(String who, LynResponse r) =>
            r.stream!.transform(utf8.decoder).listen(heard[who]!.add, onDone: () => ended.add(who));
        Live.publish('chat:1', 'before');
        follow('ann', await open(ann, cursor));
        follow('bo', await open(bo, cursor));
        await until(() => heard.values.every((h) => h.length == 1), 'what came before');
        expect(Live.connections, 2);
        expect((await open(ann)).status, 503);
        expectFalse(json(await app.handle(ask('channels=chat:1', ann))).containsKey('hubUrl'));
        Live.publish('chat:2', 'not theirs');
        Live.publish('chat:1', {'at': DateTime.utc(2026)});
        await until(() => heard.values.every((h) => h.length == 2), 'the event');
        expectContains(heard['ann']![1], '"payload":{"at":"2026');

        // Bo signs out, in another request: nothing more for them
        await app.handle(LynRequest(method: 'GET', rawUri: '/out', headers: {'cookie': '${Session.cookieName}=$bo'}));
        Live.publish('chat:1', 'after');
        await until(() => ended.contains('bo') && heard['ann']!.length == 3, 'the end for Bo');
        expect(heard['bo']!.length, 2);
        isOpen = false;
        Live.publish('chat:1', 'closed');
        await until(() => ended.contains('ann'), 'the end for Ann');
        expect(heard['ann']!.length, 3);
        expect(Live.connections, 0);

        isOpen = true;
        Live.streamLasts = const Duration(milliseconds: 50);
        follow('ann', await open(await signIn(), Live.latestCursor()));
        await until(() => ended.length == 3, 'the end of its time');
        // The browser went away
        Live.streamLasts = const Duration(seconds: 60);
        final sub = (await open(await signIn())).stream!.listen((_) {});
        expect(Live.connections, 1);
        await sub.cancel();
        expect(Live.connections, 0);
      } finally {
        Live.streamLasts = const Duration(seconds: 60);
        Live.reset();
        Session.reset();
      }
    });

    test('Redis: what another process publishes arrives here, with the same ids, also after the connection broke', () async {
      final servers = await FakeServers.start();
      final redis = servers.redis();
      final logged = <String>[];
      ErrorLog.handler = (where, error, stack) => logged.add(where);
      Live.reset();
      try {
        final other = RedisLiveTransport(client: servers.redis());
        Future<void> elsewhere(String text) => other.publish(LiveEvent(id: 0, channel: 'news', payload: text, at: DateTime.now()));
        List<dynamic> here([int since = 0]) => [for (final e in Live.since(['news'], since)) e.payload];
        await elsewhere('early');
        Live.useRedis(client: redis);
        await until(() => here().length == 1, 'what is kept');
        Live.publish('news', 'mine');
        await Live.flush();
        await elsewhere('theirs');
        await until(() => here().length == 3, 'both');
        expect(here(), ['early', 'mine', 'theirs']);
        final kept = await redis.command(['LRANGE', '{lyn:live:}events', '0', '-1']) as List;
        expect([for (final e in kept) (jsonDecode('$e') as Map)['id']], [for (final e in Live.since(['news'], 0)) e.id]);

        // Away for a moment: what came meanwhile is there afterwards, once
        final cursor = Live.latestCursor();
        await redis.command(['DROPALL']);
        await elsewhere('meanwhile').catchError((Object _) => elsewhere('meanwhile'));
        await until(() => here(cursor).isNotEmpty, 'what came meanwhile');
        await elsewhere('then');
        await until(() => here(cursor).length == 2, 'what came then');
        expect(here(cursor), ['meanwhile', 'then']);

        // Without Redis, the pages of this process get theirs
        servers.stop();
        logged.clear();
        Live.publish('news', 'alone');
        Live.publish('news', 'alone too');
        await Live.flush();
        expect(here(cursor), ['meanwhile', 'then', 'alone', 'alone too']);
        expect(logged.where((w) => w == 'Sending live events').length, 1);
        other.close();
      } finally {
        ErrorLog.handler = null;
        Live.reset();
        try { servers.stop(); } catch (_) {}
      }
    });

    test('in the browser', () async {
      final r = await Process.run('node', ['test/live-runtime.mjs']);
      expect(r.exitCode, 0, '${r.stdout}${r.stderr}');
    });
  });
}
