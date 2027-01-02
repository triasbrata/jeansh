import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/db/history/mongo_query_history.dart';
import 'package:sshbox/src/db/mongo_engine.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/telemetry/app_log.dart';
import 'package:sshbox/src/ui/mongo/mongo_history_panel.dart';
import 'package:sshbox/src/ui/mongo/mongo_workspace.dart';
import 'package:sshbox/src/ui/termul/components.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';

import 'support/fake_mongo.dart';
import 'support/pointer.dart';

FakeMongo seeded() => FakeMongo({
  'admin': {},
  'shop': {
    'orders': [
      for (var i = 1; i <= 30; i++)
        {
          '_id': i,
          'status': i.isEven ? 'done' : 'pending',
          'city': i % 3 == 0 ? 'Bandung' : 'Surabaya',
        },
    ],
    'users': [
      {'_id': 1, 'name': 'Sari'},
    ],
  },
});

/// Finds sent by the workspace, newest last.
List<Map<String, Object?>> finds(FakeMongo f) => [
  for (final (_, c) in f.log)
    if (c.containsKey('find')) c,
];

class Rig {
  Rig(this.t, {FakeMongo? fake, MongoQueryStore? store})
    : fake = fake ?? seeded(),
      store = store ?? InMemoryMongoQueryStore();

  final WidgetTester t;
  final FakeMongo fake;
  final MongoQueryStore store;
  Object? failWith;

  Future<void> open({Size size = const Size(1200, 1000)}) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MongoWorkspace(
            engine: MongoEngine((db, c) async {
              if (failWith != null &&
                  c.containsKey('find') &&
                  c.toString().contains('boom')) {
                throw DbException('$failWith');
              }
              return fake.run(db, c);
            }, authSource: 'admin'),
            prefsKey: 'c1',
            queryStore: store,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('mongo-coll-shop.orders')));
    await t.pumpAndSettle();
  }

  Finder get filter => find.descendant(
    of: find.byWidgetPredicate((w) => w is TuiField && w.label == 'Filter'),
    matching: find.byType(TextField),
  );

  Future<void> run(String text) async {
    await t.enterText(filter, text);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('mongo-find')));
    await t.pumpAndSettle();
  }

  String get typed => t.widget<TextField>(filter).controller!.text;

  Future<void> openHistory() async {
    await t.tap(find.byKey(const ValueKey('mongo-history')));
    await t.pumpAndSettle();
  }

  Future<List<MongoRecentQuery>> recents([String coll = 'orders']) =>
      store.recents(mongoQueryScope('c1', 'shop', coll));
}

void main() {
  group('keeping what ran', () {
    testWidgets('a query that ran is kept; opening, paging and a failure are '
        'not', (t) async {
      final r = Rig(t)..failWith = 'bad';
      await r.open();
      expect(await r.recents(), isEmpty);
      await r.run('{"status":"done"}');
      expect(
        [for (final x in await r.recents()) x.query.filter],
        ['{"status":"done"}'],
      );
      await r.run('{"boom":1}');
      expect(await r.recents(), hasLength(1));
      // A repeat is one entry, on top.
      await r.run('{"city":"Bandung"}');
      await r.run('{"status":"done"}');
      expect(
        [for (final x in await r.recents()) x.query.filter],
        ['{"status":"done"}', '{"city":"Bandung"}'],
      );
    });

    testWidgets('recents belong to one collection', (t) async {
      final r = Rig(t);
      await r.open();
      await r.run('{"status":"done"}');
      await t.tap(find.byKey(const ValueKey('mongo-coll-shop.users')));
      await t.pumpAndSettle();
      expect(await r.recents('users'), isEmpty);
      await r.openHistory();
      expect(find.byKey(const ValueKey('history-empty')), findsOneWidget);
      expect(find.text('Queries in shop.users'), findsOneWidget);
    });
  });

  group('the History panel', () {
    testWidgets(
      'its cards are blocks, the picked one edged green; their buttons are '
      'the shared icon button and a press is logged',
      (t) async {
        final r = Rig(t);
        await r.open();
        await r.run('{"status":"done"}');
        await r.run('{"city":"Bandung"}');
        await r.openHistory();
        final [other, picked] = [for (final q in await r.recents()) q.id];
        final card = find.byKey(ValueKey('history-card-$picked'));
        TuiBlock block(String id) =>
            t.widget(find.byKey(ValueKey('history-card-$id')));
        expect(block(picked).edge, isNull);
        await t.tap(card);
        await t.pumpAndSettle();
        final palette = TermulThemeData.of(t.element(card)).palette;
        expect(block(picked).edge, palette.green);
        expect(block(picked).color, palette.selection);
        expect(block(other).edge, isNull);
        final side = defaultTargetPlatform == TargetPlatform.macOS ? 32 : 48;
        for (final name in ['star', 'copy', 'delete']) {
          final button = find.byKey(ValueKey('history-$name-$picked'));
          expect(t.widget(button), isA<TuiIconButton>());
          expect(t.getSize(button), Size.square(side.toDouble()));
        }
        final mark = appLog.length;
        await t.tap(find.byKey(ValueKey('history-delete-$picked')));
        await t.pumpAndSettle();
        expect(card, findsNothing);
        expect(
          appLog.current.split('\n').skip(mark).join('\n'),
          contains('tap Mongo history delete'),
        );
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.macOS,
      }),
    );

    testWidgets('lists recents with their time and parts; a card fills the '
        'bar, a second tap runs it', (t) async {
      final r = Rig(t);
      await r.open();
      await r.run('{"status":"done"}');
      await r.run('{"city":"Bandung"}');
      await r.openHistory();
      expect(find.text('Queries in shop.orders'), findsOneWidget);
      expect(find.text('Recents'), findsOneWidget);
      expect(find.text('Favorites'), findsOneWidget);
      expect(find.text('just now'), findsNWidgets(2));
      final id = (await r.recents()).last.id; // the done one
      final before = finds(r.fake).length;
      await t.tap(find.byKey(ValueKey('history-card-$id')));
      await t.pumpAndSettle();
      expect(r.typed, '{"status":"done"}');
      expect(finds(r.fake).length, before, reason: 'the first tap only fills');
      await t.tap(find.byKey(ValueKey('history-card-$id')));
      await t.pumpAndSettle();
      expect(finds(r.fake).length, before + 1);
      expect((finds(r.fake).last['filter'] as Map)['status'], 'done');
      // The panel closed on the run.
      expect(find.byKey(const ValueKey('history-title')), findsNothing);
    });

    testWidgets('Enter runs the chosen card', (t) async {
      final r = Rig(t);
      await r.open();
      await r.run('{"status":"done"}');
      await r.openHistory();
      final id = (await r.recents()).single.id;
      await t.tap(find.byKey(ValueKey('history-card-$id')));
      await t.pumpAndSettle();
      final before = finds(r.fake).length;
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(finds(r.fake).length, before + 1);
    });

    testWidgets('☆ keeps a recent under a name, Favorites lists it, rename '
        'and delete work, copy puts the query on the clipboard', (t) async {
      final copied = <String>[];
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      final r = Rig(t);
      await r.open();
      await r.run('{"status":"done"}');
      await r.openHistory();
      final id = (await r.recents()).single.id;
      await t.tap(find.byKey(ValueKey('history-star-$id')));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, 'Done ones');
      await t.tap(find.widgetWithText(TuiButton, 'Save'));
      await t.pumpAndSettle();
      // It lands on the Favorites tab, under its name.
      expect(find.byKey(const ValueKey('history-favorites')), findsOneWidget);
      expect(find.text('Done ones'), findsOneWidget);
      final fav = (await r.store.favorites(
        mongoQueryScope('c1', 'shop', 'orders'),
      )).single;
      await t.tap(find.byKey(ValueKey('favorite-copy-${fav.id}')));
      await t.pumpAndSettle();
      expect(copied.single, contains('"status": "done"'));
      await t.tap(find.byKey(ValueKey('favorite-rename-${fav.id}')));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, 'Finished');
      await t.tap(find.widgetWithText(TuiButton, 'Rename').last);
      await t.pumpAndSettle();
      expect(find.text('Finished'), findsOneWidget);
      expect(find.text('Done ones'), findsNothing);
      await t.tap(find.byKey(ValueKey('favorite-delete-${fav.id}')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('favorites-empty')), findsOneWidget);
      // The recent is still there.
      expect(await r.recents(), hasLength(1));
    });

    testWidgets('a recent can be deleted', (t) async {
      final r = Rig(t);
      await r.open();
      await r.run('{"status":"done"}');
      await r.openHistory();
      final id = (await r.recents()).single.id;
      await t.tap(find.byKey(ValueKey('history-delete-$id')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('history-empty')), findsOneWidget);
      expect(await r.recents(), isEmpty);
    });

    testWidgets('a query with project, sort and a size shows only the parts '
        'that were set, and fills the options', (t) async {
      final r = Rig(t);
      await r.open();
      await r.store.record(
        mongoQueryScope('c1', 'shop', 'orders'),
        const MongoSavedQuery(
          filter: '{"a":1}',
          sort: '{"b":-1}',
          size: 50,
          skip: 10,
        ),
      );
      await r.openHistory();
      expect(find.text('filter'), findsOneWidget);
      expect(find.text('sort'), findsOneWidget);
      expect(find.text('limit'), findsOneWidget);
      expect(find.text('skip'), findsOneWidget);
      expect(find.text('project'), findsNothing);
      final id = (await r.recents()).single.id;
      await t.tap(find.byKey(ValueKey('history-card-$id')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('history-close')));
      await t.pumpAndSettle();
      // The options opened by themselves: Sort and Skip hold the query's.
      final sort = find.descendant(
        of: find.byWidgetPredicate((w) => w is TuiField && w.label == 'Sort'),
        matching: find.byType(TextField),
      );
      expect(t.widget<TextField>(sort).controller!.text, '{"b":-1}');
    });

    testWidgets('a store that cannot be read says so', (t) async {
      final store = _BrokenStore();
      final r = Rig(t, store: store);
      await r.open();
      await r.openHistory();
      expect(find.byKey(const ValueKey('history-error')), findsOneWidget);
    });

    testWidgets('on a phone the panel is a bottom sheet', (t) async {
      final r = Rig(t);
      await r.open(size: const Size(400, 800));
      await r.run('{"status":"done"}');
      await r.openHistory();
      expect(find.byKey(const ValueKey('history-title')), findsOneWidget);
      // A sheet reaches the bottom of the screen; the dialog has Close.
      expect(find.byKey(const ValueKey('history-close')), findsNothing);
      final panel = t.getBottomLeft(
        find.byKey(const ValueKey('history-title')),
      );
      expect(panel.dy, greaterThan(300));
    });
  });

  group('suggestions while typing', () {
    Future<Rig> withRecents(WidgetTester t, {Size? size}) async {
      final r = Rig(t);
      await r.open(size: size ?? const Size(1200, 1000));
      await r.run('{"status":"pending"}');
      await r.run('{"city":"Bandung"}');
      await r.run('{"status":"done"}');
      return r;
    }

    Future<void> focus(Rig r) async {
      // The bar still holds the last query, which narrows the list to
      // nothing: clear it, as a person would to see them all.
      await r.t.tap(r.filter);
      await r.t.enterText(r.filter, '');
      await r.t.pumpAndSettle();
    }

    List<String> shown(WidgetTester t) => [
      for (var i = 0; i < 8; i++)
        if (find.byKey(ValueKey('suggestion-$i')).evaluate().isNotEmpty)
          t
              .widget<Text>(
                find
                    .descendant(
                      of: find.byKey(ValueKey('suggestion-$i')),
                      matching: find.byType(Text),
                    )
                    .first,
              )
              .data!,
    ];

    testWidgets('focusing the field lists this collection\'s filters, newest '
        'first', (t) async {
      final r = await withRecents(t);
      await focus(r);
      expect(shown(t), [
        '{ status: "done" }',
        '{ city: "Bandung" }',
        '{ status: "pending" }',
      ]);
      expect(find.text('just now'), findsNWidgets(3));
    });

    testWidgets('typing narrows them, and a filter equal to the text is not '
        'offered again', (t) async {
      final r = await withRecents(t);
      await focus(r);
      await t.enterText(r.filter, '{"status"');
      await t.pumpAndSettle();
      expect(shown(t), ['{ status: "done" }', '{ status: "pending" }']);
      await t.enterText(r.filter, '{"status":"done"}');
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('suggestions')), findsNothing);
      await t.enterText(r.filter, 'zzz');
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('suggestions')), findsNothing);
    });

    testWidgets('Down highlights and previews one, Enter applies it without '
        'running, Esc closes', (t) async {
      final r = await withRecents(t);
      await focus(r);
      final before = finds(r.fake).length;
      expect(find.text('Move down to see a query formatted.'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      // The second suggestion is previewed, formatted.
      final preview = find.byKey(const ValueKey('suggestion-preview'));
      expect(
        find.descendant(of: preview, matching: find.textContaining('Bandung')),
        findsOneWidget,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(r.typed, '{"city":"Bandung"}');
      expect(finds(r.fake).length, before, reason: 'applying does not run');
      expect(find.byKey(const ValueKey('suggestions')), findsNothing);
      // Up past the first leaves none highlighted; Esc closes without change.
      await t.enterText(r.filter, '{');
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('suggestions')), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('suggestions')), findsNothing);
      expect(r.typed, '{');
    });

    testWidgets('Enter with nothing highlighted still runs the find', (
      t,
    ) async {
      final r = await withRecents(t);
      await focus(r);
      final before = finds(r.fake).length;
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(finds(r.fake).length, before + 1);
    });

    Finder row(int i) => find.byKey(ValueKey('suggestion-$i'));

    /// Inside the row [i], to look for its ground.
    Finder inRow(int i) =>
        find.descendant(of: row(i), matching: find.byType(Text)).first;

    /// The rows lit: (filled as picked, washed under the pointer).
    (int, int) lit(WidgetTester t) {
      final p = TermulThemeData.of(t.element(row(0))).palette;
      return (
        fills(t, inRow(0), p.selection),
        fills(t, inRow(0), TuiPickRow.wash(p)),
      );
    }

    testWidgets('with nothing picked, the row under the pointer has the light '
        'wash only, and Enter runs what was typed', (t) async {
      final r = await withRecents(t);
      await focus(r);
      final before = finds(r.fake).length;
      final mouse = await mouseAt(t, t.getCenter(row(0)));
      await mouse.moveTo(t.getCenter(row(1)));
      await t.pumpAndSettle();
      expect(lit(t), (0, 1));
      expect(find.text('Move down to see a query formatted.'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(r.typed, '', reason: 'the pointer picked nothing');
      expect(finds(r.fake).length, before + 1);
    });

    testWidgets('with a row picked by the keys, a pointer that moves over '
        'another takes the pick, and Enter takes that one', (t) async {
      final r = await withRecents(t);
      await focus(r);
      // At rest over a row, it takes nothing from the keys.
      final mouse = await mouseAt(t, t.getCenter(row(1)));
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      final preview = find.byKey(const ValueKey('suggestion-preview'));
      Finder previewed(String text) =>
          find.descendant(of: preview, matching: find.textContaining(text));
      expect(previewed('done'), findsOneWidget);
      expect(lit(t), (1, 0));
      await mouse.moveTo(t.getCenter(row(2)));
      await t.pumpAndSettle();
      expect(previewed('pending'), findsOneWidget);
      expect(lit(t), (1, 0));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(r.typed, '{"status":"pending"}');
    });

    testWidgets('typing drops the pick the pointer took', (t) async {
      final r = await withRecents(t);
      await focus(r);
      final mouse = await mouseAt(t, t.getCenter(row(0)));
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await mouse.moveTo(t.getCenter(row(1)));
      await t.pumpAndSettle();
      await t.enterText(r.filter, '{"status"');
      await t.pumpAndSettle();
      expect(lit(t).$1, 0);
      expect(find.text('Move down to see a query formatted.'), findsOneWidget);
      // The list moved under the error text: the pointer comes back to a row,
      // which it only washes again.
      await mouse.moveTo(t.getCenter(row(0)));
      await t.pumpAndSettle();
      expect(lit(t), (0, 1));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(r.typed, '{"status"');
    });

    testWidgets('a tap on a suggestion applies it', (t) async {
      final r = await withRecents(t);
      await focus(r);
      await t.tap(find.byKey(const ValueKey('suggestion-1')));
      await t.pumpAndSettle();
      expect(r.typed, '{"city":"Bandung"}');
    });

    testWidgets('another collection offers none of them', (t) async {
      final r = await withRecents(t);
      await t.tap(find.byKey(const ValueKey('mongo-coll-shop.users')));
      await t.pumpAndSettle();
      await focus(r);
      expect(find.byKey(const ValueKey('suggestions')), findsNothing);
    });

    testWidgets('they hang no wider than the field, so Find stays reachable '
        'and a find closes them', (t) async {
      final r = await withRecents(t);
      await focus(r);
      final list = find.byKey(const ValueKey('suggestions'));
      final field = find.byWidgetPredicate(
        (w) => w is TuiField && w.label == 'Filter',
      );
      expect(
        t.getTopRight(list).dx,
        lessThanOrEqualTo(t.getTopRight(field).dx + 0.5),
      );
      // With a suggestion highlighted, Find still runs what is in the bar.
      final before = finds(r.fake).length;
      await t.tap(find.byKey(const ValueKey('mongo-find')));
      await t.pumpAndSettle();
      expect(finds(r.fake).length, before + 1);
      expect(list, findsNothing);
    });

    testWidgets('on a phone they sit above the field, with no preview', (
      t,
    ) async {
      final r = await withRecents(t, size: const Size(400, 800));
      await focus(r);
      final list = find.byKey(const ValueKey('suggestions'));
      expect(list, findsOneWidget);
      expect(
        t.getBottomLeft(list).dy,
        lessThanOrEqualTo(t.getTopLeft(r.filter).dy),
      );
      expect(find.byKey(const ValueKey('suggestion-preview')), findsNothing);
    });
  });

  group('the helpers', () {
    test('queryAgo says minutes and hours, then the date', () {
      final now = DateTime(2026, 12, 17, 12);
      expect(
        queryAgo(now.subtract(const Duration(seconds: 10)), now),
        'just now',
      );
      expect(
        queryAgo(now.subtract(const Duration(minutes: 4)), now),
        '4 minutes ago',
      );
      expect(
        queryAgo(now.subtract(const Duration(minutes: 1)), now),
        '1 minute ago',
      );
      expect(
        queryAgo(now.subtract(const Duration(hours: 3)), now),
        '3 hours ago',
      );
      expect(queryAgo(DateTime(2026, 12, 3), now), '3 Dec');
      expect(queryAgo(DateTime(2025, 12, 3), now), '3 Dec 2025');
    });

    test('shellLine reads like the shell', () {
      expect(
        shellLine({
          'total': {r'$gt': 1000000},
          'a b': 'x',
        }),
        r'{ total: { $gt: 1000000 }, "a b": "x" }',
      );
      expect(shellLine({}), '{}');
    });
  });
}

class _BrokenStore extends InMemoryMongoQueryStore {
  @override
  Future<List<MongoRecentQuery>> recents(String scope) async =>
      throw StateError('no');
}
