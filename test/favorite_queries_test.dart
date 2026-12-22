import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/db/history/favorite_queries.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;

void _suite(String label, FavoriteQueries Function() make) {
  group(label, () {
    late FavoriteQueries f;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      f = make();
    });

    test(
      'keeps a query under a name, listed by name, per connection',
      () async {
        await f.add('a', 'Zebra', 'select 1');
        await f.add('a', 'apple', 'select 2');
        await f.add('b', 'other', 'select 3');
        expect([for (final x in await f.list('a')) x.name], ['apple', 'Zebra']);
        expect([for (final x in await f.list('b')) x.sql], ['select 3']);
        expect(await f.list('c'), isEmpty);
      },
    );

    test('renames and removes', () async {
      final x = await f.add('a', 'one', 'select 1');
      await f.add('a', 'two', 'select 2');
      await f.rename('a', x.id, 'uno');
      expect([for (final y in await f.list('a')) y.name], ['two', 'uno']);
      await f.remove('a', x.id);
      expect([for (final y in await f.list('a')) y.name], ['two']);
    });

    test('keeps new text in place of the old, under the same rules', () async {
      final x = await f.add('a', 'one', 'select 1');
      var told = favoritesChanged.value;
      await f.update('a', x.id, 'select 2');
      expect((await f.list('a')).single.sql, 'select 2');
      expect((await f.list('a')).single.name, 'one');
      await f.update('a', 'nothing', 'select 3');
      await f.update('b', x.id, 'select 3');
      expect((await f.list('a')).single.sql, 'select 2');
      await expectLater(
        () => f.update('a', x.id, '  '),
        throwsA(isA<DbException>()),
      );
      if (f is PrefsFavoriteQueries) {
        expect(favoritesChanged.value, greaterThan(told));
      }
    });

    test('refuses a blank name, a blank query and a name taken', () async {
      await f.add('a', 'one', 'select 1');
      for (final bad in [
        () => f.add('a', ' ', 'select 1'),
        () => f.add('a', 'x', '  '),
        () => f.add('a', 'ONE', 'select 2'),
        () => f.add('a', 'x' * 81, 'select 2'),
        () => f.add('a', 'x', 'y' * 8001),
      ]) {
        await expectLater(bad(), throwsA(isA<DbException>()));
      }
      expect(await f.list('a'), hasLength(1));
    });

    test(
      'a rename onto another name is refused, onto its own is not',
      () async {
        final x = await f.add('a', 'one', 'select 1');
        await f.add('a', 'two', 'select 2');
        await expectLater(
          f.rename('a', x.id, 'two'),
          throwsA(isA<DbException>()),
        );
        await f.rename('a', x.id, 'one');
        expect([for (final y in await f.list('a')) y.name], ['one', 'two']);
      },
    );

    test('clear forgets one connection only', () async {
      await f.add('a', 'one', 'select 1');
      await f.add('b', 'one', 'select 1');
      await f.clear('a');
      expect(await f.list('a'), isEmpty);
      expect(await f.list('b'), hasLength(1));
    });
  });
}

void main() {
  _suite('in memory', InMemoryFavoriteQueries.new);
  _suite('on the device', PrefsFavoriteQueries.new);

  test(
    'the device store survives a new object and skips what it cannot read',
    () async {
      SharedPreferences.setMockInitialValues({});
      await PrefsFavoriteQueries().add('a', 'one', 'select 1');
      expect(await PrefsFavoriteQueries().list('a'), hasLength(1));
      SharedPreferences.setMockInitialValues({
        PrefsFavoriteQueries.key: 'not json',
      });
      expect(await PrefsFavoriteQueries().list('a'), isEmpty);
    },
  );
}
