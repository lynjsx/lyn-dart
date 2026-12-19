/// What the other ports could do and this one couldn't, before 0.3.0.
library;

import 'dart:async';
import 'package:lyn_dart/lyn_dart.dart';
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
}
