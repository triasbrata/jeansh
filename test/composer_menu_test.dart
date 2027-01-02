// #1124: the composer's menus are the shared menu rows, picked by pointer and
// by keys, and its chips the shared chip.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/agent/agent_composer.dart';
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

/// How many rows are washed as the one picked, however they got so.
int _washes(WidgetTester tester) => find
    .descendant(
      of: find.byType(TuiRowLight),
      matching: find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).borderRadius ==
                TermulInputs.rowRadius,
      ),
    )
    .evaluate()
    .length;

bool _ticked(String key) => find
    .descendant(of: _key(key), matching: find.text('✓'))
    .evaluate()
    .isNotEmpty;

final _desktop = TargetPlatformVariant.only(TargetPlatform.macOS);

void main() {
  testWidgets('the model menu is a row a model, a hairline, then Effort, '
      'the ones in use ticked', (tester) async {
    await _pump(tester);
    await _open(tester, 'model-chip');
    expect(find.byType(TuiMenuCaption), findsNothing);
    expect(find.byType(TuiMenuRule), findsOneWidget);
    expect(_ticked('choice-opus'), isTrue);
    expect(_ticked('choice-sonnet'), isFalse);
    await _open(tester, 'menu-effort');
    expect(_ticked('effort-high'), isTrue);
    for (final id in ['default', ...ChatEffort.levels]) {
      expect(_key('effort-$id'), findsOneWidget, reason: id);
      expect(tester.getSize(_key('effort-$id')).height, TermulInputs.rowHeight);
    }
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
    await _press(tester, LogicalKeyboardKey.keyH);
    expect(_lit(tester), ['Haiku']);
    await tester.pump(TuiMenuList.typeAhead);
    // Into Effort, on the level in use; the letters go on inside it.
    await _press(tester, LogicalKeyboardKey.keyE);
    expect(_lit(tester), ['Effort']);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_lit(tester), ['Effort', 'High']);
    // Two letters in one go are one word: m alone is Medium, ma is Max.
    await _press(tester, LogicalKeyboardKey.home);
    await _press(tester, LogicalKeyboardKey.keyM);
    expect(_lit(tester), ['Effort', 'Medium']);
    await _press(tester, LogicalKeyboardKey.keyA);
    expect(_lit(tester), ['Effort', 'Max']);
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
    final last = tester.getRect(_key('menu-effort'));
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
        await tester.ensureVisible(_key('menu-effort'));
        await _open(tester, 'menu-effort');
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

  testWidgets('a pointer at rest leaves the arrows their row: one row is lit, '
      'and only a moved pointer takes it', (tester) async {
    await _pump(tester);
    await _open(tester, 'mode-chip');
    final at = tester.getCenter(_key('choice-plan'));
    await _press(tester, LogicalKeyboardKey.escape);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: at);
    addTearDown(mouse.removePointer);
    // The menu opens under the pointer, which picks nothing.
    await _open(tester, 'mode-chip');
    expect(_lit(tester), isEmpty);
    expect(_washes(tester), 0);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_lit(tester), ['Manual']);
    expect(_washes(tester), 1);
    await mouse.moveTo(at + const Offset(4, 0));
    await tester.pumpAndSettle();
    expect(_lit(tester), ['Plan']);
    expect(_washes(tester), 1);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_lit(tester), ['Auto']);
    expect(_washes(tester), 1);
  }, variant: _desktop);

  testWidgets('a row scrolled under a pointer at rest is not picked by Enter', (
    tester,
  ) async {
    await _pump(tester, size: const Size(1000, 230));
    await _open(tester, 'model-chip');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(_key('choice-opus')));
    addTearDown(mouse.removePointer);
    await tester.pump();
    await _press(tester, LogicalKeyboardKey.end);
    expect(_lit(tester), ['Effort']);
    expect(_washes(tester), 1);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_picks, ['model haiku']);
  }, variant: _desktop);

  testWidgets('a menu that scrolls opens with the one in use in view', (
    tester,
  ) async {
    await _pump(
      tester,
      size: const Size(1000, 240),
      mode: ChatPermission.bypass,
    );
    await _open(tester, 'mode-chip');
    expect(_key('choice-manual').hitTestable(), findsNothing);
    expect(_key('choice-bypass').hitTestable(), findsOneWidget);
    expect(tester.getRect(_key('choice-bypass')).bottom, lessThan(240));
  }, variant: _desktop);

  testWidgets('a screen reader tells the choice in use, checked, from the row '
      'the keys are on, selected', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester);
    await _open(tester, 'mode-chip');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    SemanticsNode node(String key) => tester.getSemantics(
      find.descendant(of: _key(key), matching: find.byType(InkWell)),
    );
    expect(
      node('choice-manual'),
      isSemantics(isChecked: true, isSelected: false),
    );
    expect(
      node('choice-acceptEdits'),
      isSemantics(isChecked: false, isSelected: true),
    );
    semantics.dispose();
  }, variant: _desktop);

  testWidgets('a long model name keeps its size and is cut with an ellipsis, '
      'whole in the tooltip', (tester) async {
    final name = 'm' * 100;
    Future<void> pump(double width, double scale) async {
      tester.view
        ..physicalSize = Size(width, 700)
        ..devicePixelRatio = 1;
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: AgentComposer(
              focus: focus,
              folder: 'api',
              machine: 'box',
              field: const SizedBox(height: 20),
              attachments: const SizedBox.shrink(),
              lead: const [SizedBox(width: 44)],
              mode: ModeChip(mode: ChatPermission.manual, onPick: (_) {}),
              model: InfoChip(
                part: InfoChipPart.model,
                listenable: ValueNotifier(0),
                info: () => ComposerInfo(modelName: name, effort: 'high'),
              ),
              end: const [SizedBox(width: 48)],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    addTearDown(tester.view.reset);
    await pump(390, 1);
    // A scaled chip would draw the line lower than its own height.
    final word = find.text(name);
    final box = tester.renderObject<RenderBox>(word);
    final drawn =
        box.localToGlobal(box.size.bottomRight(Offset.zero)) -
        box.localToGlobal(Offset.zero);
    expect(drawn.dy, moreOrLessEquals(box.size.height, epsilon: .01));
    expect(drawn.dx, lessThan(390));
    expect(drawn.dx, greaterThan(40));
    expect(tester.widget<Text>(word).overflow, TextOverflow.ellipsis);
    expect(
      find.byWidgetPredicate(
        (w) => w is TuiTooltip && w.message.startsWith(name),
      ),
      findsOneWidget,
    );
    // Narrow with big text: nothing overflows.
    await pump(320, 2);
    expect(tester.takeException(), isNull);
  }, variant: _desktop);

  testWidgets('with the mode chip at the left of a wide composer, the mode '
      'menu opens from the chip\'s left edge inside the composer', (
    tester,
  ) async {
    const window = Size(1280, 800);
    tester.view
      ..physicalSize = window
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: agentColumnWidth),
              child: AgentComposer(
                focus: focus,
                folder: 'api',
                machine: 'box',
                field: const SizedBox(height: 20),
                attachments: const SizedBox.shrink(),
                lead: const [SizedBox(width: 44)],
                mode: ModeChip(mode: ChatPermission.manual, onPick: (_) {}),
                model: InfoChip(
                  part: InfoChipPart.model,
                  listenable: ValueNotifier(0),
                  info: () => _info,
                ),
                end: const [SizedBox(width: 48)],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final composer = tester.getRect(_key('composer-box'));
    final chip = tester.getRect(_key('mode-chip'));
    await _open(tester, 'mode-chip');
    final panel = tester.getRect(
      find.ancestor(
        of: find.byType(TuiMenuList<ChatPermission>),
        matching: find.byType(TuiRaised),
      ),
    );
    expect(panel.left, greaterThanOrEqualTo(chip.left));
    expect(panel.left, moreOrLessEquals(chip.left, epsilon: .01));
    expect(panel.right, lessThanOrEqualTo(composer.right));
    expect(panel.left, greaterThanOrEqualTo(0));
    expect(panel.right, lessThanOrEqualTo(window.width));
  }, variant: _desktop);

  testWidgets('in a narrow window with a right panel or on a phone, the mode '
      'menu stays inside the window bounds', (tester) async {
    Future<Rect> openIn({
      required Size window,
      double sidebarWidth = 0,
      double rightPanelWidth = 0,
      required bool sheet,
    }) async {
      tester.view
        ..physicalSize = window
        ..devicePixelRatio = 1;
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (sidebarWidth > 0) SizedBox(width: sidebarWidth),
                  Expanded(
                    child: AgentComposer(
                      focus: focus,
                      folder: 'api',
                      machine: 'box',
                      field: const SizedBox(height: 20),
                      attachments: const SizedBox.shrink(),
                      lead: const [SizedBox(width: 44)],
                      mode: ModeChip(
                        compact: true,
                        mode: ChatPermission.manual,
                        onPick: (_) {},
                      ),
                      model: InfoChip(
                        compact: true,
                        part: InfoChipPart.model,
                        listenable: ValueNotifier(0),
                        info: () => _info,
                      ),
                      end: const [SizedBox(width: 48)],
                    ),
                  ),
                  if (rightPanelWidth > 0) SizedBox(width: rightPanelWidth),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _open(tester, 'mode-chip');
      return tester.getRect(
        sheet
            ? find.byType(BottomSheet)
            : find.ancestor(
                of: find.byType(TuiMenuList<ChatPermission>),
                matching: find.byType(TuiRaised),
              ),
      );
    }

    addTearDown(tester.view.reset);

    // Narrow desktop column with sidebar and right panel open: menu stays
    // inside window bounds and does not open left of the chip.
    const narrowDesktop = Size(640, 700);
    final desktopPanel = await openIn(
      window: narrowDesktop,
      sidebarWidth: 220,
      rightPanelWidth: 200,
      sheet: false,
    );
    expect(desktopPanel.left, greaterThanOrEqualTo(0));
    expect(desktopPanel.right, lessThanOrEqualTo(narrowDesktop.width));
    expect(desktopPanel.top, greaterThanOrEqualTo(0));
    expect(desktopPanel.bottom, lessThanOrEqualTo(narrowDesktop.height));
    await _press(tester, LogicalKeyboardKey.escape);

    // Narrow column pushed near the right edge of a narrow desktop window.
    final rightEdgePanel = await openIn(
      window: narrowDesktop,
      sidebarWidth: 380,
      sheet: false,
    );
    expect(rightEdgePanel.left, greaterThanOrEqualTo(0));
    expect(rightEdgePanel.right, lessThanOrEqualTo(narrowDesktop.width));
    expect(rightEdgePanel.top, greaterThanOrEqualTo(0));
    expect(rightEdgePanel.bottom, lessThanOrEqualTo(narrowDesktop.height));
    await _press(tester, LogicalKeyboardKey.escape);

    // Phone width: opens as a bottom sheet within the window bounds.
    const phone = Size(390, 780);
    final phoneSheet = await openIn(window: phone, sheet: true);
    expect(phoneSheet.left, greaterThanOrEqualTo(0));
    expect(phoneSheet.right, lessThanOrEqualTo(phone.width));
    expect(phoneSheet.top, greaterThanOrEqualTo(0));
    expect(phoneSheet.bottom, lessThanOrEqualTo(phone.height));
  }, variant: _desktop);
}
