// #1124: the composer's menus are the shared menu rows, picked by pointer and
// by keys, and its chips the shared chip.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/composer_chips.dart';
import 'package:sshbox/src/ui/tui.dart';

const _info = ComposerInfo(
  modelName: 'Opus 5.5',
  modelId: 'claude-opus-5-5',
  modelAlias: 'opus',
  effort: 'high',
  canPickModel: true,
  canPickEffort: true,
);

final _picks = <String>[];

Future<FocusNode> _pump(
  WidgetTester tester, {
  TermulPalette? palette,
  Size size = const Size(1000, 800),
  double scale = 1,
  ChatPermission mode = ChatPermission.manual,
}) async {
  _picks.clear();
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final box = FocusNode();
  addTearDown(box.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(palette ?? TermulPalette.paper),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextField(focusNode: box, autofocus: true),
            Row(
              children: [
                ModeChip(
                  box: box,
                  mode: mode,
                  onPick: (m) => _picks.add('mode ${m.name}'),
                ),
                InfoChip(
                  box: box,
                  part: InfoChipPart.model,
                  listenable: ValueNotifier(0),
                  info: () => _info,
                  onPickModel: (m) => _picks.add('model $m'),
                  onPickEffort: (e) => _picks.add('effort $e'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return box;
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _open(WidgetTester tester, String chip) async {
  await tester.tap(_key(chip));
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

/// The row the keyboard or the pointer is on.
List<String> _lit(WidgetTester tester) => [
  for (final row in tester.widgetList<TuiMenuRow>(find.byType(TuiMenuRow)))
    if (row.lit) row.label,
];

bool _ticked(String key) => find
    .descendant(of: _key(key), matching: find.text('✓'))
    .evaluate()
    .isNotEmpty;

final _desktop = TargetPlatformVariant.only(TargetPlatform.macOS);

void main() {
  testWidgets('the model menu is rows under MODEL and EFFORT with a hairline '
      'between, the ones in use ticked', (tester) async {
    await _pump(tester);
    await _open(tester, 'model-chip');
    expect(find.text('MODEL'), findsOneWidget);
    expect(find.text('EFFORT'), findsOneWidget);
    expect(find.byType(TuiMenuRule), findsOneWidget);
    expect(_ticked('choice-opus'), isTrue);
    expect(_ticked('choice-sonnet'), isFalse);
    expect(_ticked('effort-high'), isTrue);
    for (final id in ['default', ...ChatEffort.levels]) {
      expect(_key('effort-$id'), findsOneWidget, reason: id);
      expect(tester.getSize(_key('effort-$id')).height, TermulInputs.rowHeight);
    }
    // What a level costs, on hover.
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is TuiTooltip &&
            w.message == 'Thinks longer · slower · more tokens',
      ),
      findsOneWidget,
    );
  }, variant: _desktop);

  testWidgets('the arrows and Enter pick, wrapping at the ends, and Esc picks '
      'nothing; the keys go back to the message box', (tester) async {
    final box = await _pump(tester);
    await _open(tester, 'mode-chip');
    expect(box.hasPrimaryFocus, isFalse);
    expect(_lit(tester), isEmpty);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(_lit(tester), ['Bypass']);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_lit(tester), ['Manual']);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_picks, ['mode acceptEdits']);
    expect(find.byType(TuiMenuRow), findsNothing);
    expect(box.hasPrimaryFocus, isTrue);

    await _open(tester, 'model-chip');
    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.byType(TuiMenuRow), findsNothing);
    expect(_picks, ['mode acceptEdits']);
    expect(box.hasPrimaryFocus, isTrue);
  }, variant: _desktop);

  testWidgets('typing the first letters goes to a row, and a letter again to '
      'the next one that starts with it', (tester) async {
    await _pump(tester);
    await _open(tester, 'model-chip');
    await _press(tester, LogicalKeyboardKey.keyS);
    expect(_lit(tester), ['Sonnet']);
    await tester.pump(TuiMenuList.typeAhead);
    // Haiku under MODEL, then High under EFFORT.
    await _press(tester, LogicalKeyboardKey.keyH);
    expect(_lit(tester), ['Haiku']);
    await _press(tester, LogicalKeyboardKey.keyH);
    expect(_lit(tester), ['High']);
    await tester.pump(TuiMenuList.typeAhead);
    await _press(tester, LogicalKeyboardKey.home);
    // Two letters in one go are one word: m alone is Medium, ma is Max.
    await _press(tester, LogicalKeyboardKey.keyM);
    expect(_lit(tester), ['Medium']);
    await _press(tester, LogicalKeyboardKey.keyA);
    expect(_lit(tester), ['Max']);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_picks, ['effort max']);
  }, variant: _desktop);

  testWidgets('a short window scrolls the menu, and the row the keys are on '
      'stays in view', (tester) async {
    await _pump(tester, size: const Size(700, 300));
    await _open(tester, 'model-chip');
    final scroll = find.byType(SingleChildScrollView);
    expect(tester.getRect(scroll).top, greaterThanOrEqualTo(0));
    await _press(tester, LogicalKeyboardKey.end);
    final view = tester.getRect(scroll);
    final last = tester.getRect(_key('effort-max'));
    expect(last.top, greaterThanOrEqualTo(view.top));
    expect(last.bottom, lessThanOrEqualTo(view.bottom));
    await _press(tester, LogicalKeyboardKey.home);
    final first = tester.getRect(_key('choice-default'));
    expect(first.top, greaterThanOrEqualTo(view.top));
    expect(first.bottom, lessThanOrEqualTo(view.bottom));
  }, variant: _desktop);

  testWidgets('a phone shows the menu as a sheet, its rows tall enough to '
      'tap', (tester) async {
    await _pump(tester, size: const Size(390, 780));
    await _open(tester, 'mode-chip');
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(
      tester.getSize(_key('choice-plan')).height,
      greaterThanOrEqualTo(TermulInputs.phoneHeight),
    );
    await tester.tap(_key('choice-plan'));
    await tester.pumpAndSettle();
    expect(_picks, ['mode plan']);
  });

  for (final (name, palette) in [
    ('light', TermulPalette.paper),
    ('dark', TermulPalette.phosphor),
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('$name at $scale× text: both menus open and pick with '
          'nothing overflowing', (tester) async {
        await _pump(tester, palette: palette, scale: scale);
        await _open(tester, 'mode-chip');
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(_key('choice-auto'));
        await tester.tap(_key('choice-auto'));
        await tester.pumpAndSettle();
        await _open(tester, 'model-chip');
        await tester.ensureVisible(_key('effort-low'));
        await tester.tap(_key('effort-low'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(_picks, ['mode auto', 'effort low']);
      }, variant: _desktop);
    }
  }

  testWidgets('a chip has no fill at rest, fills on hover, and is tinted with '
      'its chevron up while its menu is open', (tester) async {
    await _pump(tester);
    final p = TermulPalette.paper;
    Color? fill() =>
        (tester
                    .widget<DecoratedBox>(
                      find
                          .descendant(
                            of: _key('mode-chip'),
                            matching: find.byType(DecoratedBox),
                          )
                          .first,
                    )
                    .decoration
                as BoxDecoration)
            .color;
    Finder inChip(IconData icon) =>
        find.descendant(of: _key('mode-chip'), matching: find.byIcon(icon));
    Color dot() => tester
        .widget<TuiDot>(
          find.descendant(of: _key('mode-chip'), matching: find.byType(TuiDot)),
        )
        .color;

    expect(fill(), isNull);
    expect(dot(), p.yellow);
    expect(inChip(Icons.expand_more), findsOneWidget);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(_key('mode-chip')));
    await tester.pumpAndSettle();
    expect(fill(), isNotNull);
    expect(fill(), isNot(TermulInputs.lit(p)));
    await mouse.removePointer();

    await _open(tester, 'mode-chip');
    expect(fill(), TermulInputs.lit(p));
    expect(dot(), p.accent);
    expect(inChip(Icons.expand_less), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(fill(), isNull);
  }, variant: _desktop);

  testWidgets('a chip that holds the keyboard is ringed in the accent, and '
      'Enter opens its menu', (tester) async {
    await _pump(tester);
    final p = TermulPalette.paper;
    Color ring() {
      final box = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: _key('mode-chip'),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      return ((box.decoration as BoxDecoration).border! as Border).top.color;
    }

    expect(ring(), Colors.transparent);
    Focus.of(
      tester.element(
        find
            .descendant(of: _key('mode-chip'), matching: find.byType(Padding))
            .first,
      ),
    ).requestFocus();
    await tester.pumpAndSettle();
    expect(ring(), TermulInputs.ring(p));
    await _press(tester, LogicalKeyboardKey.enter);
    expect(find.byType(TuiMenuList<ChatPermission>), findsOneWidget);
  }, variant: _desktop);

  testWidgets('a narrow column shows the mode\'s icon alone, its name still '
      'said to a screen reader', (tester) async {
    await _pump(tester, size: const Size(390, 780), mode: ChatPermission.plan);
    expect(find.text('Plan'), findsNothing);
    expect(
      find.descendant(
        of: _key('mode-chip'),
        matching: find.byIcon(modeIcon(ChatPermission.plan)),
      ),
      findsOneWidget,
    );
    expect(
      tester.getSemantics(_key('mode-chip')),
      isSemantics(label: 'Mode Plan', isButton: true),
    );
  });
}
