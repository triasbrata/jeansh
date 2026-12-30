// #1174: the shared menu's submenu, digit, badge, switch row and paragraph.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/composer_chips.dart';
import 'package:sshbox/src/ui/tui.dart';

const _sentence =
    'Higher effort means more thorough responses, but takes longer and uses '
    'your limits faster.';

final _picks = <String>[];
final _ultra = ValueNotifier(false);

/// Rows that come above the submenus while the menu is open.
final _grown = ValueNotifier(false);

/// What a tap on the switch asked for; the switch itself follows [_ultra].
final _asked = <bool>[];

List<TuiMenuEntry<String>> _entries({bool effort = true, bool more = true}) => [
  const TuiMenuItem(
    key: ValueKey('choice-opus'),
    value: 'opus',
    label: 'Opus 5.6',
    badge: 'Default',
    digit: 1,
    checked: true,
  ),
  for (final (i, m) in ['Fable 5.2', 'Sonnet 5.6', 'Haiku 5.5'].indexed)
    TuiMenuItem(
      key: ValueKey('choice-${m.split(' ').first.toLowerCase()}'),
      value: m.split(' ').first.toLowerCase(),
      label: m,
      digit: i + 2,
    ),
  if (_grown.value) ...const [
    TuiMenuItem(value: 'new', label: 'Opus 6'),
    TuiMenuItem(value: 'newer', label: 'Opus 7'),
  ],
  const TuiMenuDivider(),
  TuiMenuSubmenu(
    key: const ValueKey('menu-effort'),
    label: 'Effort',
    value: effort ? 'Medium' : null,
    line: effort ? null : 'Haiku 5.5 takes no effort level',
    enabled: effort,
    width: 300,
    entries: [
      const TuiMenuText(_sentence),
      for (final e in ['Low', 'Medium', 'High', 'Extra', 'Max'])
        TuiMenuItem(
          key: ValueKey('effort-${e.toLowerCase()}'),
          value: 'effort ${e.toLowerCase()}',
          label: e,
          checked: e == 'Medium',
          badge: e == 'Medium'
              ? 'Recommended'
              : e == 'Max'
              ? '5× or more usage'
              : null,
          badgeTone: e == 'Max' ? TuiTextTone.yellow : TuiTextTone.muted,
          badgeIcon: e == 'Max' ? Icons.warning_amber_rounded : null,
        ),
      const TuiMenuDivider(),
      TuiMenuSwitch(
        key: const ValueKey('ultracode'),
        label: 'Ultracode',
        line: 'Big coding tasks. Claude plans and runs the workflow.',
        on: _ultra.value,
        onChanged: _asked.add,
      ),
    ],
  ),
  if (more) ...[
    const TuiMenuDivider(),
    const TuiMenuSubmenu(
      key: ValueKey('menu-more'),
      label: 'More models',
      entries: [
        TuiMenuItem(value: 'old', label: 'Opus 4.8', digit: 7),
        TuiMenuItem(value: 'long', label: 'Sonnet 5.6 · 1M'),
      ],
    ),
  ],
];

/// A button at the foot of the window, at the left or the right, that opens
/// the menu as the composer's chips do.
Future<void> _open(
  WidgetTester tester, {
  Size size = const Size(1000, 800),
  Alignment at = Alignment.bottomLeft,
  double scale = 1,
  bool effort = true,
  bool more = true,
  TermulPalette? palette,
  bool popup = false,
}) async {
  _picks.clear();
  _asked.clear();
  _ultra.value = false;
  _grown.value = false;
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(palette ?? TermulPalette.paper),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Align(
          alignment: at,
          child: Builder(
            builder: (button) => TextButton(
              key: const ValueKey('open'),
              onPressed: () async {
                final picked = popup
                    ? await showTuiMenu<String>(
                        button,
                        anchor: button,
                        entries: _entries(effort: effort, more: more),
                      )
                    : await showComposerPopup<String>(
                        button,
                        anchor: button,
                        width: 264,
                        menu: true,
                        builder: (ctx, close) => ListenableBuilder(
                          listenable: Listenable.merge([_ultra, _grown]),
                          builder: (ctx, _) => TuiMenuList<String>(
                            entries: _entries(effort: effort, more: more),
                            onPick: close,
                          ),
                        ),
                      );
                _picks.add('$picked');
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(_key('open'));
  await tester.pumpAndSettle();
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

/// The rows lit, in both menus.
List<String> _lit(WidgetTester tester) => [
  for (final row in tester.widgetList<TuiMenuRow>(find.byType(TuiMenuRow)))
    if (row.lit) row.label,
];

Future<TestGesture> _mouse(WidgetTester tester, Offset at) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: at);
  addTearDown(mouse.removePointer);
  return mouse;
}

/// Moves the pointer in small steps, as a hand does.
Future<void> _glide(
  WidgetTester tester,
  TestGesture mouse,
  Offset from,
  Offset to,
) async {
  for (var i = 1; i <= 8; i++) {
    await mouse.moveTo(Offset.lerp(from, to, i / 8)!);
    await tester.pump(const Duration(milliseconds: 10));
  }
}

bool get _effortOpen => find.text(_sentence).evaluate().isNotEmpty;

final _desktop = TargetPlatformVariant.only(TargetPlatform.macOS);

void main() {
  testWidgets('a row has its digit at the right, the ticked one a tick, and '
      'the digit picks while the menu is open', (tester) async {
    await _open(tester);
    Finder inRow(String key, String text) =>
        find.descendant(of: _key(key), matching: find.text(text));
    expect(inRow('choice-opus', '✓'), findsOneWidget);
    expect(inRow('choice-opus', '1'), findsNothing);
    expect(inRow('choice-fable', '2'), findsOneWidget);
    expect(inRow('choice-opus', 'Default'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.digit3);
    expect(_picks, ['sonnet']);
    expect(find.byType(TuiMenuList<String>), findsNothing);
  }, variant: _desktop);

  testWidgets('a click opens the submenu on the side with room, level with '
      'its row, and picks from it', (tester) async {
    for (final (at, right) in [
      (Alignment.bottomLeft, true),
      (Alignment.bottomRight, false),
    ]) {
      await _open(tester, at: at);
      expect(_effortOpen, isFalse);
      await tester.tap(_key('menu-effort'));
      await tester.pumpAndSettle();
      final row = tester.getRect(_key('menu-effort'));
      final sentence = tester.getRect(find.text(_sentence));
      expect(
        right ? sentence.left > row.right : sentence.right < row.left,
        isTrue,
        reason: '$at: $sentence beside $row',
      );
      // At the foot of the window it stays on the screen.
      expect(tester.getRect(_key('ultracode')).bottom, lessThan(800));
      expect(_key('menu-effort'), findsOneWidget);
      await tester.tap(_key('effort-high'));
      await tester.pumpAndSettle();
      expect(_picks, ['effort high']);
    }
  }, variant: _desktop);

  testWidgets('→ and Enter open a submenu on the row in use, the arrows work '
      'inside, ← and Esc go back one level', (tester) async {
    await _open(tester);
    for (var i = 0; i < 5; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(_lit(tester), ['Effort']);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_lit(tester), ['Effort', 'Medium']);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_lit(tester), ['Effort', 'High']);
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_effortOpen, isFalse);
    expect(_lit(tester), ['Effort']);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_effortOpen, isTrue);
    expect(_lit(tester), ['Effort', 'Medium']);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(_effortOpen, isFalse);
    expect(_picks, isEmpty);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_picks, ['effort low']);
  }, variant: _desktop);

  testWidgets('inside a submenu the digits are its own, not the menu\'s', (
    tester,
  ) async {
    await _open(tester);
    await _press(tester, LogicalKeyboardKey.end);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('Opus 4.8'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.digit2);
    expect(_picks, isEmpty);
    await _press(tester, LogicalKeyboardKey.digit7);
    expect(_picks, ['old']);
  }, variant: _desktop);

  testWidgets('Esc on the menu closes it', (tester) async {
    await _open(tester);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(_picks, ['null']);
  }, variant: _desktop);

  testWidgets('a pointer resting on the row opens it after a moment, and '
      'another row takes it away', (tester) async {
    await _open(tester);
    final row = tester.getCenter(_key('menu-effort'));
    final mouse = await _mouse(tester, row - const Offset(0, 40));
    await mouse.moveTo(row);
    await tester.pump(const Duration(milliseconds: 20));
    expect(_effortOpen, isFalse);
    await tester.pump(TuiMenuList.hoverWait);
    await tester.pump();
    expect(_effortOpen, isTrue);
    await _glide(tester, mouse, row, tester.getCenter(_key('choice-fable')));
    await tester.pumpAndSettle();
    expect(_effortOpen, isFalse);
  }, variant: _desktop);

  testWidgets('it stays open while the pointer goes to it at an angle, across '
      'other rows', (tester) async {
    await _open(tester);
    await tester.tap(_key('menu-effort'));
    await tester.pumpAndSettle();
    final row = tester.getRect(_key('menu-effort'));
    final from = row.centerLeft + const Offset(30, 0);
    final mouse = await _mouse(tester, from);
    await mouse.moveTo(from + const Offset(2, 0));
    // Up to the sentence of the submenu, over the model rows.
    final to = tester.getCenter(find.text(_sentence));
    final crossed = tester.getRect(_key('choice-haiku'));
    await _glide(tester, mouse, from, Offset(crossed.right - 4, crossed.top));
    expect(_effortOpen, isTrue, reason: 'on the way');
    await _glide(tester, mouse, Offset(crossed.right - 4, crossed.top), to);
    await tester.pump(TuiMenuList.aimWait * 2);
    expect(_effortOpen, isTrue, reason: 'arrived');
    // The submenu's row stays lit, and of the menu's own rows no other.
    expect(_lit(tester), contains('Effort'));
    expect(_lit(tester), isNot(contains('Haiku 5.5')));
  }, variant: _desktop);

  testWidgets('a pointer that stops on the way gives the row it is over its '
      'turn', (tester) async {
    await _open(tester);
    await tester.tap(_key('menu-effort'));
    await tester.pumpAndSettle();
    final from = tester.getCenter(_key('menu-effort'));
    final mouse = await _mouse(tester, from);
    final over = tester.getRect(_key('choice-haiku'));
    await _glide(tester, mouse, from, Offset(over.right - 30, over.center.dy));
    await tester.pump(TuiMenuList.aimWait);
    await tester.pumpAndSettle();
    expect(_effortOpen, isFalse);
    expect(_lit(tester), ['Haiku 5.5']);
  }, variant: _desktop);

  testWidgets('the switch keeps the menu open and shows what the host says, '
      'not the tap', (tester) async {
    await _open(tester);
    await tester.tap(_key('menu-effort'));
    await tester.pumpAndSettle();
    bool on() => tester
        .widget<TuiSwitch>(
          find.descendant(
            of: _key('ultracode'),
            matching: find.byType(TuiSwitch),
          ),
        )
        .value;
    await tester.tap(_key('ultracode'));
    await tester.pumpAndSettle();
    expect(_asked, [true]);
    expect(on(), isFalse);
    _ultra.value = true;
    await tester.pumpAndSettle();
    expect(on(), isTrue);
    expect(_picks, isEmpty);
    // By keys too: the last row of the submenu.
    await _press(tester, LogicalKeyboardKey.end);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_asked, [true, false]);
  }, variant: _desktop);

  testWidgets('rows that come while a submenu is open leave that one open', (
    tester,
  ) async {
    await _open(tester);
    await tester.tap(_key('menu-effort'));
    await tester.pumpAndSettle();
    _grown.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Opus 6'), findsOneWidget);
    expect(_effortOpen, isTrue);
    expect(find.text('Opus 4.8'), findsNothing);
  }, variant: _desktop);

  testWidgets('the window resized with a submenu open places it again, or '
      'closes it where there is no room', (tester) async {
    await _open(tester, at: Alignment.bottomLeft);
    await tester.tap(_key('menu-effort'));
    await tester.pumpAndSettle();
    void beside() {
      final row = tester.getRect(_key('menu-effort'));
      final low = tester.getRect(_key('effort-low'));
      expect(low.left, moreOrLessEquals(row.right, epsilon: 2));
      expect(tester.getRect(_key('ultracode')).bottom, lessThan(row.bottom + 200));
    }

    beside();
    tester.view.physicalSize = const Size(900, 560);
    await tester.pumpAndSettle();
    expect(_effortOpen, isTrue);
    beside();
    expect(tester.getRect(_key('ultracode')).bottom, lessThanOrEqualTo(560));
    // The menu stays in the window, and no side of it has room for the
    // submenu now.
    tester.view.physicalSize = const Size(500, 560);
    await tester.pumpAndSettle();
    expect(_effortOpen, isFalse);
    expect(tester.getRect(_key('menu-effort')).left, greaterThanOrEqualTo(0));
  }, variant: _desktop);

  testWidgets('a badge has round ends', (tester) async {
    await _open(tester);
    await tester.tap(_key('menu-effort'));
    await tester.pumpAndSettle();
    final badges = find.byType(TuiBadge);
    expect(badges, findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      final box = tester.widget<Container>(
        find.descendant(of: badges.at(i), matching: find.byType(Container)),
      );
      expect(
        (box.decoration! as BoxDecoration).borderRadius,
        TermulInputs.badgeRadius,
      );
    }
  }, variant: _desktop);

  testWidgets('a row that is off says why and opens nothing', (tester) async {
    await _open(tester, effort: false, more: false);
    expect(find.text('Haiku 5.5 takes no effort level'), findsOneWidget);
    expect(_key('menu-more'), findsNothing);
    await tester.tap(_key('menu-effort'));
    await tester.pumpAndSettle();
    expect(_effortOpen, isFalse);
    // Nor do the keys: End goes to the last model, the last row on.
    await _press(tester, LogicalKeyboardKey.end);
    expect(_lit(tester), ['Haiku 5.5']);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_effortOpen, isFalse);
  }, variant: _desktop);

  testWidgets('in a phone\'s sheet the submenu takes the page\'s place, with '
      'a way back', (tester) async {
    await _open(tester, size: const Size(390, 800));
    Future<void> effort() async {
      await tester.tap(_key('menu-effort'));
      await tester.pumpAndSettle();
      expect(_effortOpen, isTrue);
      expect(_key('choice-opus'), findsNothing);
    }

    void back() {
      expect(_effortOpen, isFalse);
      expect(_key('choice-opus'), findsOneWidget);
    }

    await effort();
    await tester.tap(_key('menu-back'));
    await tester.pumpAndSettle();
    back();
    await effort();
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    back();
    await effort();
    // Android's back button.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    back();
    expect(_picks, isEmpty);
    await effort();
    await tester.tap(_key('effort-low'));
    await tester.pumpAndSettle();
    expect(_picks, ['effort low']);
  });

  testWidgets('a short window scrolls the submenu, and large text does not '
      'overflow either menu', (tester) async {
    await _open(tester, size: const Size(900, 320), scale: 2);
    await tester.ensureVisible(_key('menu-effort'));
    await tester.pumpAndSettle();
    await tester.tap(_key('menu-effort'));
    await tester.pumpAndSettle();
    final panel = tester.getRect(
      find
          .ancestor(of: find.text(_sentence), matching: find.byType(TuiRaised))
          .first,
    );
    expect(panel.top, greaterThanOrEqualTo(0));
    expect(panel.bottom, lessThanOrEqualTo(320));
    await tester.ensureVisible(_key('ultracode'));
    await tester.pumpAndSettle();
    await tester.tap(_key('ultracode'));
    expect(_asked, [true]);
  }, variant: _desktop);

  testWidgets('a popup menu of showTuiMenu holds a submenu too', (
    tester,
  ) async {
    await _open(tester, popup: true, at: Alignment.topLeft);
    await tester.tap(_key('menu-effort'));
    await tester.pumpAndSettle();
    await tester.tap(_key('effort-max'));
    await tester.pumpAndSettle();
    expect(_picks, ['effort max']);
    expect(openMenuCount, 0);
  }, variant: _desktop);
}
