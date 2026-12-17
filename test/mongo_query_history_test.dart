import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/db/history/mongo_query_history.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;

MongoSavedQuery q(String filter, {int skip = 0, String sort = ''}) =>
    MongoSavedQuery(filter: filter, skip: skip, sort: sort);

void run(String name, MongoQueryStore Function() make) {
  group(name, () {
    final a = mongoQueryScope('c1', 'shop', 'orders');
    final b = mongoQueryScope('c1', 'shop', 'users');

    test('recents are newest first and per collection', () async {
      SharedPreferences.setMockInitialValues({});
      final s = make();
      await s.record(a, q('{"a":1}'));
      await s.record(a, q('{"a":2}'));
      await s.record(b, q('{"b":1}'));
      expect(
        [for (final r in await s.recents(a)) r.query.filter],
        ['{"a":2}', '{"a":1}'],
      );
      expect([for (final r in await s.recents(b)) r.query.filter], ['{"b":1}']);
      // Another connection, same names: nothing.
      expect(await s.recents(mongoQueryScope('c2', 'shop', 'orders')), isEmpty);
    });

    test('an identical repeat moves to the top, a different part does not '
        'count as one', () async {
      SharedPreferences.setMockInitialValues({});
      final s = make();
      await s.record(a, q('{"a":1}'));
      await s.record(a, q('{"a":2}'));
      await s.record(a, q('{"a":1}'));
      await s.record(a, q('{"a":1}', skip: 10));
      final r = await s.recents(a);
      expect(r, hasLength(3));
      expect(r[0].query.skip, 10);
      expect(r[1].query.filter, '{"a":1}');
      expect(r[1].query.skip, 0);
      expect(r[2].query.filter, '{"a":2}');
    });

    test('the last 50 are kept', () async {
      SharedPreferences.setMockInitialValues({});
      final s = make();
      for (var i = 0; i < 60; i++) {
        await s.record(a, q('{"n":$i}'));
      }
      final r = await s.recents(a);
      expect(r, hasLength(50));
      expect(r.first.query.filter, '{"n":59}');
      expect(r.last.query.filter, '{"n":10}');
    });

    test('a recent can be deleted', () async {
      SharedPreferences.setMockInitialValues({});
      final s = make();
      await s.record(a, q('{"a":1}'));
      await s.record(a, q('{"a":2}'));
      await s.removeRecent(a, (await s.recents(a)).first.id);
      expect([for (final r in await s.recents(a)) r.query.filter], ['{"a":1}']);
    });

    test(
      'favorites: named, by name, renamed, removed, never two alike',
      () async {
        SharedPreferences.setMockInitialValues({});
        final s = make();
        final f = await s.addFavorite(a, 'Pending', q('{"s":"p"}'));
        await s.addFavorite(a, 'avg', q('{}'));
        expect(
          [for (final x in await s.favorites(a)) x.name],
          ['avg', 'Pending'],
        );
        await expectLater(
          s.addFavorite(a, ' pending ', q('{}')),
          throwsA(isA<DbException>()),
        );
        await expectLater(
          s.addFavorite(a, '  ', q('{}')),
          throwsA(isA<DbException>()),
        );
        await s.renameFavorite(a, f.id, 'Waiting');
        expect(
          [for (final x in await s.favorites(a)) x.name],
          ['avg', 'Waiting'],
        );
        await expectLater(
          s.renameFavorite(a, f.id, 'AVG'),
          throwsA(isA<DbException>()),
        );
        await s.removeFavorite(a, f.id);
        expect([for (final x in await s.favorites(a)) x.name], ['avg']);
        expect(await s.favorites(b), isEmpty);
      },
    );

    test('clear forgets one collection or all', () async {
      SharedPreferences.setMockInitialValues({});
      final s = make();
      await s.record(a, q('{}'));
      await s.record(b, q('{}'));
      await s.clear(a);
      expect(await s.recents(a), isEmpty);
      expect(await s.recents(b), hasLength(1));
      await s.clear();
      expect(await s.recents(b), isEmpty);
    });
  });
}

void main() {
  run('in memory', InMemoryMongoQueryStore.new);
  run('in the preferences', PrefsMongoQueryStore.new);

  test('the preferences keep every part and survive a new store', () async {
    SharedPreferences.setMockInitialValues({});
    final a = mongoQueryScope('c1', 'shop', 'orders');
    await PrefsMongoQueryStore().record(
      a,
      const MongoSavedQuery(
        filter: '{"s":1}',
        project: '{"n":1}',
        sort: '{"t":-1}',
        size: 50,
        skip: 25,
      ),
    );
    await PrefsMongoQueryStore().addFavorite(a, 'k', const MongoSavedQuery());
    final r = (await PrefsMongoQueryStore().recents(a)).single.query;
    expect(
      (r.filter, r.project, r.sort, r.size, r.skip),
      ('{"s":1}', '{"n":1}', '{"t":-1}', 50, 25),
    );
    expect((await PrefsMongoQueryStore().favorites(a)).single.name, 'k');
  });

  test('a preferences value this version cannot read is left out', () async {
    SharedPreferences.setMockInitialValues({PrefsMongoQueryStore.key: '[1'});
    expect(await PrefsMongoQueryStore().recents('x'), isEmpty);
  });
}
