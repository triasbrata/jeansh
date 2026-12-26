import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/db/mongo_engine.dart';
import 'package:sshbox/src/ui/mongo/mongo_shell_tabs.dart';
import 'package:sshbox/src/ui/mongo/mongo_workspace.dart';
import 'package:sshbox/src/ui/termul/components.dart';

import 'support/fake_mongo.dart';
import 'tui_finders.dart';

FakeMongo seeded() => FakeMongo({
  'admin': {},
  'shop': {
    'orders': [
      for (var i = 1; i <= 30; i++)
        {'_id': i, 'status': i.isEven ? 'done' : 'pending', 'n': i},
    ],
  },
});

Finder _stage(int n) => find.descendant(
  of: find.byWidgetPredicate((w) => w is TuiField && w.label == 'Stage $n'),
  matching: find.byType(TextField),
);

Future<void> _open(WidgetTester t, FakeMongo fake, {Size? size}) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = size ?? const Size(1300, 1100);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MongoWorkspace(
          engine: MongoEngine(fake.run, authSource: 'admin'),
          prefsKey: 'c1',
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await t.tap(find.byKey(const ValueKey('mongo-coll-shop.orders')));
  await t.pumpAndSettle();
  await t.tap(findTuiButton('Aggregate'));
  await t.pumpAndSettle();
}

Future<void> _add(WidgetTester t, String json) async {
  final n = find
      .byWidgetPredicate((w) {
        return w is TuiField && w.label.startsWith('Stage ');
      })
      .evaluate()
      .length;
  Future<void> frames() async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
  }

  await t.tap(find.byKey(const ValueKey('mongo-add-stage')));
  await frames();
  await t.tap(find.text(r'$match').last);
  await frames();
  await t.enterText(_stage(n + 1), json);
  await t.pump();
}

Future<void> _settle(WidgetTester t) async {
  await t.pump(const Duration(milliseconds: 500));
  await t.pumpAndSettle();
}

List<Map<String, Object?>> _previews(FakeMongo f) => [
  for (final c in f.log)
    if (c.$2.containsKey('aggregate') &&
        (c.$2['pipeline'] as List).last.toString().contains(r'$limit: 20'))
      c.$2,
];

void main() {
  testWidgets('each stage shows how many documents it gives, and the chosen '
      "one lists its first documents beside the cards", (t) async {
    final fake = seeded();
    await _open(t, fake);
    await _add(t, r'{"$match": {"status": "done"}}');
    await _add(t, r'{"$limit": 3}');
    await _settle(t);
    expect(find.textContaining('→ 15 docs'), findsOneWidget);
    expect(find.textContaining('→ 3 docs'), findsOneWidget);
    // Each preview was the pipeline up to that stage, with a limit of 20.
    final sent = _previews(fake);
    expect((sent.first['pipeline'] as List), hasLength(2));
    expect((sent.last['pipeline'] as List), hasLength(3));
    // The last stage is chosen: its documents are in the panel.
    expect(
      t.widget<Text>(find.byKey(const ValueKey('stage-preview-title'))).data,
      'STAGE 2 RESULT',
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('stage-preview')),
        matching: find.textContaining('status: "done"'),
      ),
      findsNWidgets(3),
    );
    // Choosing stage 1 lists its (up to 8) documents instead.
    await t.tap(find.byKey(const ValueKey('stage-status-0')));
    await t.pumpAndSettle();
    expect(
      t.widget<Text>(find.byKey(const ValueKey('stage-preview-title'))).data,
      'STAGE 1 RESULT',
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('stage-preview')),
        matching: find.textContaining('status: "done"'),
      ),
      findsNWidgets(8),
    );
  });

  testWidgets('a stage turned off is left out of the preview and the run, and '
      'turned on it is back', (t) async {
    final fake = seeded();
    await _open(t, fake);
    await _add(t, r'{"$match": {"status": "done"}}');
    await _add(t, r'{"$limit": 3}');
    await _settle(t);
    fake.log.clear();
    await t.tap(find.byKey(const ValueKey('stage-on-1')));
    await _settle(t);
    expect(
      find.textContaining('Off: left out of the pipeline.'),
      findsOneWidget,
    );
    expect(find.textContaining('→ 15 docs'), findsOneWidget);
    // The one stage left is previewed alone: 15 done orders, 20 at most.
    final sent = _previews(fake);
    expect(sent, hasLength(1));
    expect((sent.single['pipeline'] as List).first, {
      r'$match': {'status': 'done'},
    });
    // Run sends the enabled stages only.
    fake.log.clear();
    await t.tap(find.byKey(const ValueKey('mongo-run-pipeline')));
    await t.pumpAndSettle();
    final run = fake.log.single.$2['pipeline'] as List;
    expect(run, hasLength(1));
    await t.tap(find.byKey(const ValueKey('stage-on-1')));
    await _settle(t);
    expect(find.textContaining('→ 3 docs'), findsOneWidget);
    expect(find.textContaining('Off: left out of the pipeline.'), findsNothing);
  });

  testWidgets('a failing stage shows its error, and the stages after it are '
      'not run', (t) async {
    final fake = seeded();
    await _open(t, fake);
    await _add(t, r'{"$match": {"status": "done"}}');
    await _add(t, r'{"$nope": 1}');
    await _add(t, r'{"$limit": 3}');
    await _settle(t);
    expect(find.textContaining('→ 15 docs'), findsOneWidget);
    expect(find.byKey(const ValueKey('stage-why-1')), findsOneWidget);
    expect(find.textContaining(r'no stage $nope'), findsWidgets);
    expect(find.textContaining('not run'), findsOneWidget);
    // The failing stage's own panel carries the error text.
    await t.tap(find.byKey(const ValueKey('stage-status-1')));
    await t.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('stage-preview')),
        matching: find.text('Stage 2 failed'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('stage-failed')),
        matching: find.textContaining(
          'Stages after it did not run. Fix the stage; the output of stage 1 '
          'is still shown in its card (15 docs).',
        ),
      ),
      findsOneWidget,
    );
    // Only the good stage and the bad one were sent; never the third.
    expect(_previews(fake), hasLength(2));
  });

  testWidgets('a pipeline that writes is not previewed past its \$out', (
    t,
  ) async {
    final fake = seeded();
    await _open(t, fake);
    await _add(t, r'{"$match": {}}');
    await _add(t, r'{"$out": "copy"}');
    await _settle(t);
    expect(find.textContaining('Writes: not previewed'), findsOneWidget);
    // Nothing was written by previewing: no collection "copy".
    expect(fake.data['shop']!.containsKey('copy'), isFalse);
    expect(
      fake.log.any(
        (c) =>
            c.$2.containsKey('aggregate') &&
            c.$2['pipeline'].toString().contains(r'$out'),
      ),
      isFalse,
    );
  });

  testWidgets('a stage that does not read yet is not sent, and the ones after '
      'wait', (t) async {
    final fake = seeded();
    await _open(t, fake);
    await _add(t, r'{"$match": {"status": }}');
    await _add(t, r'{"$limit": 3}');
    await _settle(t);
    expect(
      t.widget<Text>(find.byKey(const ValueKey('stage-why-0'))).data,
      'this stage does not read yet',
    );
    // Both cards say they did not run.
    expect(find.textContaining('not run'), findsNWidgets(2));
    expect(_previews(fake), isEmpty);
  });

  testWidgets('on a narrow window the result sits under the stages', (t) async {
    final fake = seeded();
    await _open(t, fake, size: const Size(500, 1000));
    await _add(t, r'{"$match": {"status": "done"}}');
    await _settle(t);
    expect(find.byKey(const ValueKey('stage-preview')), findsOneWidget);
    expect(find.textContaining('→ 15 docs'), findsOneWidget);
    final panel = t.getTopLeft(find.byKey(const ValueKey('stage-preview')));
    final card = t.getTopLeft(find.byKey(const ValueKey('stage-0')));
    expect(panel.dy, greaterThan(card.dy));
    expect(panel.dx, lessThan(300));
    // The phone's panel is the output of the stage, by its sample size, and
    // the card's header names the operator and the size.
    expect(
      t.widget<Text>(find.byKey(const ValueKey('stage-preview-title'))).data,
      'OUTPUT · SAMPLE 15',
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('stage-status-0')),
        matching: find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains(r'$match'),
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the preview stands beside the stages only where the tab has '
      'room, whatever the window', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1300, 1100);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final card = ValueNotifier<double>(599);
    addTearDown(card.dispose);
    final fake = seeded();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: card,
            builder: (context, width, child) => Center(
              child: SizedBox(width: width, child: child),
            ),
            child: MongoAggregate(
              engine: MongoEngine(fake.run, authSource: 'admin'),
              gate: null,
              db: 'shop',
              collection: 'orders',
            ),
          ),
        ),
      ),
    );
    await _add(t, r'{"$match": {"status": "done"}}');
    await _settle(t);
    final panel = find.byKey(const ValueKey('stage-preview'));
    final stage = find.byKey(const ValueKey('stage-0'));
    expect(t.getTopLeft(panel).dy, greaterThan(t.getTopLeft(stage).dy + 40));

    bool typing() => t
        .state<EditableTextState>(
          find.descendant(of: _stage(1), matching: find.byType(EditableText)),
        )
        .widget
        .focusNode
        .hasFocus;
    await t.tap(_stage(1));
    await t.pumpAndSettle();
    expect(typing(), isTrue);

    card.value = 600;
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(t.getTopLeft(panel).dx, greaterThan(t.getTopRight(stage).dx - 1));
    expect(typing(), isTrue);

    card.value = 599;
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(t.getTopLeft(panel).dx, lessThan(t.getTopRight(stage).dx));
  });
}
