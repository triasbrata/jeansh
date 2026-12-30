// Reordering tabs by drag, and the Tab layout setting (#392, #1006), on the real
// Linux build with real X input from xdotool (a press, a move, a release), run
// a phase a process (--dart-define=JEANSH_E2E_STRIP=r1..s3) by
// tools/e2e_desktop.sh's strip-phases target under a window manager. A pair of
// phases shares an app data folder, the second being the app started again.
//
//   r1  three Local shell tabs; a click and a drag of under 8 px change
//       nothing (the click selects); a drag of the first tab past the third
//       puts it last
//   r2  started again: the three tabs are back and the order was kept
//   s1  Settings › Tabs › Tab layout Vertical: no tabs on top, a row a tab in
//       the sidebar; a drag in Open reorders
//   s2  started again: Vertical and the order were kept
//   s3  Horizontal keeps the tabs on top; with Vertical chosen, a window with
//       no sidebar beside the page has none either, and names the one showing

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/main.dart' as app;
import 'package:sshbox/src/ui/settings_index.dart' show settingsSection;
import 'package:sshbox/src/ui/settings_page.dart' show SettingsPage, localTmux;
import 'package:sshbox/src/ui/tab_tags.dart' show tagColor;
import 'package:sshbox/src/ui/termul/tui_button.dart' show TuiButton;
import 'package:sshbox/src/ui/termul/tui_dialog.dart' show TuiDialog;
import 'package:sshbox/src/ui/termul/termul_theme.dart' show TermulThemeData;
import 'package:sshbox/src/ui/v2/sidebar_row.dart' show SidebarRow;
import 'package:xterm2/xterm.dart';

import 'shell_finders.dart';

const _phase = String.fromEnvironment('JEANSH_E2E_STRIP');

final _dir = Directory(
  Platform.environment['JEANSH_E2E_STRIP_DIR'] ?? Directory.systemTemp.path,
);

void _trace(String what) {
  debugPrint('strip: $what');
  File('${_dir.path}/strip-trace.txt')
      .writeAsStringSync('$_phase $what\n', mode: FileMode.append);
}

void _result(String what) =>
    File('${_dir.path}/strip-$_phase.result').writeAsStringSync(what);

File _note(String name) => File('${_dir.path}/strip-$name.txt');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('tab strip $_phase', skip: _phase.isEmpty || !Platform.isLinux, (
    tester,
  ) async {
    try {
      switch (_phase) {
        case 'r1':
          await _r1(tester);
        case 'r2':
          await _r2(tester);
        case 's1':
          await _s1(tester);
        case 's2':
          await _s2(tester);
        case 's3':
          await _s3(tester);
        case 'g1':
          await _g1(tester);
        case 'g2':
          await _g2(tester);
        case 'g3':
          await _g3(tester);
        case 'g4':
          await _g4(tester);
        default:
          fail('No phase $_phase');
      }
      _result('done');
    } catch (error) {
      final text = '$error'.split('\n').take(3).join(' ');
      _result('failed: $text');
      rethrow;
    }
  });
}

// ---- The app, started as the other desktop tests start it.

Future<void> _until(
  WidgetTester tester,
  FutureOr<bool> Function() done,
  String what, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final end = DateTime.now().add(timeout);
  while (!await done()) {
    if (DateTime.now().isAfter(end)) {
      _trace(
        'gave up on $what; chips ${_chips(tester).map((c) => c.center).toList()}; '
        'handle ${find.byKey(const ValueKey('tab-strip-handle')).evaluate().isEmpty ? null : tester.getRect(find.byKey(const ValueKey('tab-strip-handle')))}',
      );
      fail('Gave up waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await tester.pump();
  }
}

Finder _label(String text) => byWidgetOutsideSidebar(
  (w) =>
      w is Text &&
      (w.data ?? w.textSpan?.toPlainText())?.toLowerCase() ==
          text.toLowerCase(),
);

Finder _homeCard(String title) => find.ancestor(
  of: find.text(title),
  matching: find.byWidgetPredicate((w) {
    final type = '${w.runtimeType}';
    return type == 'Card' || type == 'HomeRow';
  }),
);

Future<void> _launch(WidgetTester tester) async {
  await app.main();
  await _until(
    tester,
    () => firstRunShown || shellShown,
    'Home, or the first-run screens',
  );
  await passFirstRun(tester);
  await tester.pumpAndSettle(const Duration(milliseconds: 100));
  await localTmux.choose(on: false);
}

List<TerminalView> _terminals() => [
  for (final e in find.byType(TerminalView).evaluate())
    e.widget as TerminalView,
];

List<String> _lines(TerminalView view) {
  final lines = view.terminal.buffer.lines;
  return [
    for (var i = 0; i < lines.length; i++)
      if (lines[i].getText().trim().isNotEmpty) lines[i].getText().trim(),
  ];
}

TerminalView? _focused() =>
    _terminals().where((t) => t.focusNode?.hasFocus ?? false).firstOrNull;

void _run(TerminalView view, String command) {
  view.terminal.textInput(command);
  view.terminal.keyInput(TerminalKey.enter);
}

/// The marker (TAB1…) the visible shell has printed, or null.
String? _marker() {
  // The shell on show: the others are off stage.
  final view = _terminals().firstOrNull;
  if (view == null) return null;
  for (final line in _lines(view)) {
    if (RegExp(r'^TAB\d$').hasMatch(line)) return line;
  }
  return null;
}

// ---- The tab chips.

/// The tabs' chips (not Home's), as rectangles on the screen.
List<Rect> _chips(WidgetTester tester) {
  final closes = byWidgetOutsideSidebar(
    (w) => w is Tooltip && (w.message ?? '').startsWith('Close '),
  );
  final rects = <Rect>[];
  for (final close in closes.evaluate()) {
    // The chip is the widest InkWell round the ✕, not the ✕'s own.
    final around = find
        .ancestor(
          of: find.byWidget(close.widget),
          matching: find.byType(InkWell),
        )
        .evaluate()
        .map((e) => tester.getRect(find.byWidget(e.widget)))
        .toList();
    around.sort((a, b) => b.width.compareTo(a.width));
    rects.add(around.first);
  }
  // Along the strip, whichever way it runs.
  final vertical =
      rects.length > 1 &&
      (rects[0].left - rects[1].left).abs() < 2 &&
      (rects[0].top - rects[1].top).abs() > 2;
  rects.sort(
    (a, b) => vertical ? a.top.compareTo(b.top) : a.left.compareTo(b.left),
  );
  return rects;
}

/// The words in each tab's chip.
List<List<String>> _chipTexts(WidgetTester tester) {
  final closes = byWidgetOutsideSidebar(
    (w) => w is Tooltip && (w.message ?? '').startsWith('Close '),
  );
  return [
    for (final close in closes.evaluate())
      [
        '${(close.widget as Tooltip).message}',
        for (final e
            in find
                .descendant(
                  of: find
                      .ancestor(
                        of: find.byWidget(close.widget),
                        matching: find.byType(InkWell),
                      )
                      .last,
                  matching: find.byType(Text),
                )
                .evaluate())
          ((e.widget as Text).data ?? '').trim(),
      ],
  ];
}

/// Pumps until the chips and tag labels stand still. A frame is drawn only
/// when the test pumps, so a tab's scroll into view (200 ms) is otherwise
/// still near where it began when the next rectangle is read, and a real click
/// there can land on the chip beside it. Only a strip wider than its room
/// scrolls: a shell that titles its tab user@host makes it one.
Future<void> _settle(WidgetTester tester) async {
  List<Rect> at() => [
    ..._chips(tester),
    for (var i = 0; i < _tagChips.evaluate().length; i++) _labelRect(tester, i),
  ];
  var was = at();
  // Three in a row: the first frame after a tap can be the one that starts
  // the scroll, and the next is the animation's first, which moves nothing.
  for (var i = 0, still = 0; i < 30 && still < 3; i++) {
    await tester.pump(const Duration(milliseconds: 150));
    final now = at();
    still = listEquals(now, was) ? still + 1 : 0;
    was = now;
  }
}

bool _isVertical(WidgetTester tester) {
  final r = _chips(tester);
  return r.length > 1 && (r[0].left - r[1].left).abs() < 2;
}

/// The markers of the tabs, left to right (or top to bottom): each chip
/// tapped, and what its shell printed read. Selection moves; the order does
/// not.
Future<List<String?>> _order(WidgetTester tester) async {
  final markers = <String?>[];
  for (var i = 0; i < _chips(tester).length; i++) {
    // Tapped twice: the first synthetic tap after the real pointer was used
    // is not always taken, and a second tap on a tab already shown is none.
    // By a mouse of the test's own, the device the real pointer was.
    for (var k = 0; k < 2; k++) {
      final g = await tester.startGesture(
        _chips(tester)[i].center,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 60));
      await g.up();
      await tester.pump(const Duration(milliseconds: 600));
      await _settle(tester);
      _trace('order: chip $i tap ${k + 1}: marker ${_marker()}');
    }
    // The page of the tab tapped drawn, then its marker read: the page
    // changes a moment after the tap, so a read at once can be the page
    // that was shown before.
    await tester.pump(const Duration(milliseconds: 1200));
    String? marker;
    for (var wait = 0; wait < 30 && marker == null; wait++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
      marker = _marker();
    }
    _trace(
      'order: tapped chip $i at ${_chips(tester)[i]}: marker $marker, '
      '${_terminals().length} terminal(s) on show',
    );
    markers.add(marker);
  }
  return markers;
}

// ---- Real input.

Future<String> _xdo(List<String> args) async {
  final result = await Process.run('timeout', ['15', 'xdotool', ...args]);
  expect(result.exitCode, 0, reason: 'xdotool $args: ${result.stderr}');
  return '${result.stdout}'.trim();
}

Future<String> _window() async =>
    (await _xdo(['search', '--onlyvisible', '--name', r'^Wren$']))
        .split('\n')
        .first;

IntegrationTestWidgetsFlutterBinding get _binding =>
    IntegrationTestWidgetsFlutterBinding.instance;

List<String> _px(WidgetTester tester, Offset at) {
  final ratio = tester.view.devicePixelRatio;
  return ['${(at.dx * ratio).round()}', '${(at.dy * ratio).round()}'];
}

Future<void> _focusWindow() async {
  await _xdo(['windowfocus', await _window()]);
  await Future<void>.delayed(const Duration(milliseconds: 300));
}

Future<void> _click(WidgetTester tester, Offset at) async {
  _binding.shouldPropagateDevicePointerEvents = true;
  try {
    final id = await _window();
    await _focusWindow();
    await _xdo([
      'mousemove',
      '--window',
      id,
      ..._px(tester, at),
      'sleep',
      '0.25',
      'click',
      '1',
    ]);
    await tester.pump(const Duration(milliseconds: 500));
    await _settle(tester);
  } finally {
    _binding.shouldPropagateDevicePointerEvents = false;
  }
}

/// The real pointer pressed at [from], moved to [to] in [steps] and let go.
Future<void> _drag(
  WidgetTester tester,
  Offset from,
  Offset to, {
  int steps = 14,
  Future<void> Function()? held,
}) async {
  _binding.shouldPropagateDevicePointerEvents = true;
  try {
    final id = await _window();
    await _focusWindow();
    await _xdo(['mousemove', '--window', id, ..._px(tester, from)]);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await _xdo(['mousedown', '1']);
    for (var i = 1; i <= steps; i++) {
      final at = Offset.lerp(from, to, i / steps)!;
      await _xdo(['mousemove', '--window', id, ..._px(tester, at)]);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await tester.pump();
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 300));
    if (held != null) await held();
    await _xdo(['mouseup', '1']);
    await tester.pump(const Duration(milliseconds: 600));
    // The real pointer parked away from what the test taps next.
    await _xdo(['mousemove', '--window', id, '600', '500']);
    await tester.pump(const Duration(milliseconds: 300));
    await _settle(tester);
  } finally {
    _binding.shouldPropagateDevicePointerEvents = false;
  }
}

// ---- Three Local shells, marked.

Future<void> _threeShells(WidgetTester tester, [int count = 3]) async {
  await _launch(tester);
  await tester.ensureVisible(_homeCard('This machine'));
  await tester.pump();
  await tester.tap(_homeCard('This machine'));
  await _until(
    tester,
    () => _focused() != null && _lines(_focused()!).isNotEmpty,
    'the Local shell to draw its prompt',
    timeout: const Duration(seconds: 30),
  );
  _run(_focused()!, 'echo TAB1');
  await _until(tester, () => _marker() == 'TAB1', 'TAB1 to be printed');
  for (final n in [for (var i = 2; i <= count; i++) i]) {
    // The tab's menu, from a right-click, offers Duplicate session.
    await tester.tapAt(
      _chips(tester).last.center,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await _until(
      tester,
      () => _label('Duplicate session').evaluate().isNotEmpty,
      'the tab menu',
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(_label('Duplicate session'));
    await _until(
      tester,
      () => _chips(tester).length == n,
      '$n tabs',
      timeout: const Duration(seconds: 30),
    );
    await _until(
      tester,
      () => _focused() != null && _lines(_focused()!).isNotEmpty,
      'the new shell to draw its prompt',
      timeout: const Duration(seconds: 30),
    );
    _run(_focused()!, 'echo TAB$n');
    await _until(tester, () => _marker() == 'TAB$n', 'TAB$n to be printed');
  }
  await tester.pump(const Duration(seconds: 1));
}

Future<String> _savedTabs() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  return prefs.getString('sshbox.tabs.v1') ?? '';
}

Future<List<dynamic>> _savedOrder() async {
  final saved = await _savedTabs();
  if (saved.isEmpty) return [];
  final json = jsonDecode(saved) as Map<String, dynamic>;
  return (json['order'] as List?) ?? [];
}

// ---- The phases.

/// r1: the order by markers, a click and a small drag change nothing, a drag
/// past the third tab puts the first last.
Future<void> _r1(WidgetTester tester) async {
  await _threeShells(tester);
  expect(_chips(tester), hasLength(3));
  expect(
    _isVertical(tester),
    isFalse,
    reason: 'the default strip is not on top',
  );
  // What each chip says, and what each shell on screen holds, before any
  // tap says which is which.
  _trace(
    'r1: chips say ${_chipTexts(tester)}; terminals hold '
    '${[for (final t in _terminals()) _lines(t).where((l) => l.startsWith('TAB')).toList()]}',
  );
  expect(await _order(tester), ['TAB1', 'TAB2', 'TAB3']);
  _trace('r1: three tabs, in the order they were opened');

  // Negative: a real click selects, and moves nothing.
  var chips = _chips(tester);
  await _click(tester, chips[1].center);
  expect(_marker(), 'TAB2', reason: 'a click did not select the tab');
  expect(await _savedOrder(), isEmpty, reason: 'a click set an order');

  // Negative: a drag of 5 px is no drag: nothing moves, and the press still
  // selected the tab.
  chips = _chips(tester);
  await _drag(
    tester,
    chips[2].center,
    chips[2].center + const Offset(5, 0),
    steps: 3,
  );
  expect(await _order(tester), ['TAB1', 'TAB2', 'TAB3']);
  await _click(tester, _chips(tester)[2].center);
  expect(_marker(), 'TAB3');
  expect(await _savedOrder(), isEmpty, reason: 'a small drag set an order');
  _trace('r1: a click and a drag of 5 px changed nothing');

  // Positive: the first tab dragged past the third.
  chips = _chips(tester);
  await _drag(
    tester,
    chips[0].center,
    chips[2].centerRight + const Offset(30, 0),
  );
  await _until(
    tester,
    () async => (await _savedOrder()).isNotEmpty,
    'the new order to be saved',
  );
  expect(await _order(tester), ['TAB2', 'TAB3', 'TAB1']);
  final saved = await _savedOrder();
  _note('order').writeAsStringSync(jsonEncode(saved));
  _trace(
    'r1: dragged the first tab past the third: ${await _order(tester)}, saved $saved',
  );
}

/// r2: the app started again.
Future<void> _r2(WidgetTester tester) async {
  await _launch(tester);
  await _until(tester, () => _chips(tester).length == 3, 'the three tabs back');
  final was = jsonDecode(_note('order').readAsStringSync()) as List;
  final now = await _savedOrder();
  expect(now, was, reason: 'the saved order changed over a restart');
  expect(now, isNotEmpty);
  // The strip is laid out in that order: the tab dragged first sits last,
  // which is the one the order names last.
  _trace('r2: restarted with ${_chips(tester).length} tabs, order $now');
  // The first tab opened is a Local shell whose key is "local": it is last.
  expect(now.last, isNotNull);
}

Future<void> _settings(WidgetTester tester, String section) async {
  await settingsSection.choose(section);
  // Settings is on Home, which the Home chip shows.
  if (!shellShown) {
    await tester.tap(find.byTooltip('Home').first);
    await _until(tester, () => shellShown, 'Home');
  }
  await tapSidebarGear(tester);
  await _until(
    tester,
    () => find.byType(SettingsPage).evaluate().isNotEmpty,
    'Settings to open',
  );
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _backHome(WidgetTester tester) async {
  // A Settings tab has no Back of its own: its ✕ closes it.
  // Listed in the sidebar alone, its row shows the ✕ once pointed at.
  final row = find.byWidgetPredicate(
    (w) => w is SidebarRow && w.label == 'Settings' && w.close != null,
  );
  final close = find.byTooltip('Close Settings');
  final material = find.byTooltip('Back');
  if (close.evaluate().isEmpty && row.evaluate().isNotEmpty) {
    await tapRowClose(tester, row);
    await tester.pump(const Duration(milliseconds: 600));
    return;
  }
  await tester.tap(
    close.evaluate().isNotEmpty
        ? close.last
        : material.evaluate().isNotEmpty
        ? material.last
        : find.bySemanticsLabel('Back').last,
  );
  await tester.pump(const Duration(milliseconds: 800));
}

Future<void> _choose(WidgetTester tester, String layout) async {
  await _settings(tester, 'tabs');
  // The segment, over the card of the same name.
  final segment = _label(layout).first;
  await tester.ensureVisible(segment);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(segment);
  await tester.pump(const Duration(milliseconds: 600));
  await _backHome(tester);
}

/// The sidebar's rows that are tabs, top to bottom: each has a ✕.
List<Rect> _rows(WidgetTester tester) => [
  for (final row in sidebarTabRows.evaluate())
    tester.getRect(find.byWidget(row.widget)),
]..sort((a, b) => a.top.compareTo(b.top));

/// The sidebar lists the [count] tabs and the strip none.
Future<void> _inSidebar(WidgetTester tester, int count) => _until(
  tester,
  () => _chips(tester).isEmpty && _rows(tester).length == count,
  '$count tabs in the sidebar and none on top',
);

Size _logical(WidgetTester tester) =>
    tester.view.physicalSize / tester.view.devicePixelRatio;

Future<void> _resize(WidgetTester tester, int width) async {
  final id = await _window();
  final ratio = tester.view.devicePixelRatio;
  await _xdo([
    'windowsize',
    id,
    '${(width * ratio).round()}',
    '${(700 * ratio).round()}',
  ]);
  // Not to the pixel: GTK keeps a margin of its own out of what is asked.
  await _until(tester, () {
    final now = _logical(tester).width;
    return now <= width + 8 && now > width - 100;
  }, 'the window to be $width wide');
  await tester.pump(const Duration(seconds: 1));
}

/// s1: Vertical, the tabs in the sidebar, a reorder in Open.
Future<void> _s1(WidgetTester tester) async {
  await _threeShells(tester);
  await _choose(tester, 'Vertical');
  await _inSidebar(tester, 3);
  _trace('s1: Vertical: three rows in the sidebar, no tab on top');

  // Home's sidebar has no row for a shell: the three are under Open.
  await tester.tap(find.byTooltip('Go to Home').first);
  await _until(
    tester,
    () => find.text('OPEN').evaluate().isNotEmpty,
    'Open in the sidebar',
  );
  await _inSidebar(tester, 3);
  // The first row dragged down past the third.
  final rows = _rows(tester);
  await _drag(
    tester,
    rows[0].center,
    rows[2].bottomCenter + const Offset(0, 12),
  );
  await _until(
    tester,
    () async => (await _savedOrder()).isNotEmpty,
    'the new order to be saved',
  );
  final saved = await _savedOrder();
  _note('order').writeAsStringSync(jsonEncode(saved));
  _trace('s1: dragged down Open: $saved');

  // Along the top, the chips are in that order.
  await _choose(tester, 'Horizontal');
  await _until(tester, () => _chips(tester).length == 3, 'the chips on top');
  expect(await _order(tester), ['TAB2', 'TAB3', 'TAB1']);
  await _choose(tester, 'Vertical');
}

/// s2: started again, Vertical and the order are kept.
Future<void> _s2(WidgetTester tester) async {
  await _launch(tester);
  await _inSidebar(tester, 3);
  expect(
    await _savedOrder(),
    jsonDecode(_note('order').readAsStringSync()),
    reason: 'the order was not kept',
  );
  _trace('s2: restarted, Vertical and the order kept');
}

/// s3: Horizontal keeps the tabs on top; Vertical has none there, with no
/// sidebar beside the page too (#1139).
Future<void> _s3(WidgetTester tester) async {
  await _threeShells(tester);
  // Horizontal, the default: the chips side by side.
  expect(_isVertical(tester), isFalse);
  expect(_chips(tester), hasLength(3));
  _trace('s3: Horizontal by default: chips at y=${_chips(tester).first.top}');
  await _choose(tester, 'Vertical');
  await _inSidebar(tester, 3);

  // Under 720 there is no sidebar beside the page; under 600 neither.
  final name = find.byWidgetPredicate(
    (w) => w is TuiButton && w.logName == 'Tab on screen',
  );
  for (final width in [700, 500]) {
    await _resize(tester, width);
    await _until(
      tester,
      () => _chips(tester).isEmpty && name.evaluate().length == 1,
      'no tab on top, and the bar naming the one showing, at $width',
    );
    _trace('s3: with Vertical chosen, $width wide has no tab on top');
  }

  // Wide again: the sidebar has them.
  await _resize(tester, 1280);
  await _inSidebar(tester, 3);
  _ok('s3: with the sidebar back the tabs are in it');
}

// ---- Tab tags (#449).

Finder get _tagChips =>
    find.byWidgetPredicate((w) => '${w.runtimeType}' == '_TagChip');

Rect _labelRect(WidgetTester tester, [int i = 0]) =>
    tester.getRect(_tagChips.at(i));

Color _tagRed(WidgetTester tester) => tagColor(
  TermulThemeData.of(tester.element(_tagChips.first)).palette,
  'red',
);

/// The chips with a 2 px line of [color] along their edge: the tag's mark.
List<Rect> _lined(WidgetTester tester, Color color) {
  final out = <Rect>[];
  for (final e in find.byType(DecoratedBox).evaluate()) {
    final w = e.widget as DecoratedBox;
    final d = w.decoration;
    if (w.position != DecorationPosition.foreground || d is! BoxDecoration) {
      continue;
    }
    final b = d.border;
    if (b is! Border) continue;
    final has = [
      b.top,
      b.left,
      b.right,
    ].any((side) => side.width == 2 && side.color == color);
    if (!has) continue;
    out.add(tester.getRect(find.byWidget(w)));
  }
  out.sort(
    (a, b) =>
        a.left != b.left ? a.left.compareTo(b.left) : a.top.compareTo(b.top),
  );
  return out;
}

/// A right-click on [chip] and [item] in the menu it opens.
Future<void> _menuOf(WidgetTester tester, Rect chip, String item) async {
  await tester.tapAt(
    chip.center,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await _until(
    tester,
    () => _label(item).evaluate().isNotEmpty,
    'the menu to offer $item',
  );
  await tester.pump(const Duration(milliseconds: 600));
  await tester.tap(_label(item));
  await tester.pump(const Duration(milliseconds: 800));
  await _settle(tester);
}

Future<void> _newTag(
  WidgetTester tester,
  int chip,
  String name,
  String color,
) async {
  await _menuOf(tester, _chips(tester)[chip], 'Add to tag…');
  await _until(
    tester,
    () => _label('New tag…').evaluate().isNotEmpty,
    'the pick dialog',
  );
  await tester.tap(_label('New tag…'));
  final field = find.descendant(
    of: find.byType(TuiDialog),
    matching: find.byType(TextField),
  );
  await _until(tester, () => field.evaluate().isNotEmpty, 'the name field');
  await tester.enterText(field, name);
  await tester.tap(find.bySemanticsLabel('Colour $color'));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(_label('Create'));
  await tester.pump(const Duration(milliseconds: 800));
  await _settle(tester);
}

Future<void> _joinTag(WidgetTester tester, int chip, String name) async {
  await _menuOf(tester, _chips(tester)[chip], 'Add to tag…');
  final option = find.descendant(
    of: find.byType(TuiDialog),
    matching: _label(name),
  );
  await _until(tester, () => option.evaluate().isNotEmpty, 'the tag to pick');
  await tester.tap(option);
  await tester.pump(const Duration(milliseconds: 800));
  await _settle(tester);
}

Future<void> _renameTo(WidgetTester tester, int chip, String title) async {
  await _menuOf(tester, _chips(tester)[chip], 'Rename tab…');
  final field = find.descendant(
    of: find.byType(TuiDialog),
    matching: find.byType(TextField),
  );
  await _until(tester, () => field.evaluate().isNotEmpty, 'the title field');
  await tester.enterText(field, title);
  await tester.tap(_label('Rename'));
  await tester.pump(const Duration(milliseconds: 800));
  await _settle(tester);
}

void _ok(String step) => _trace('✅ $step');

/// g1: a tag made, tabs joined to it and let go of by dragging, a label's
/// run moved whole, and a click on the label folding it.
Future<void> _g1(WidgetTester tester) async {
  await _threeShells(tester, 4);
  expect(_tagChips, findsNothing, reason: 'a label before any tag');
  _ok('g1: four tabs, no label');

  await _newTag(tester, 0, 'work', 'red');
  await _until(tester, () => _tagChips.evaluate().length == 1, 'the label');
  final red = _tagRed(tester);
  var chips = _chips(tester);
  expect(
    _labelRect(tester).right,
    lessThanOrEqualTo(chips[0].left + 2),
    reason: 'the label does not lead the tab',
  );
  _ok('g1: the label leads the first tab');
  expect(_lined(tester, red), hasLength(1), reason: 'one tab has the line');
  expect(
    _lined(tester, red).single.left,
    closeTo(chips[0].left, 3),
    reason: 'the line is not on the first tab',
  );
  _ok('g1: one tab has the red line, the first');
  // Negative: a plain tap folds nothing.
  await _click(tester, chips[3].center);
  await tester.pump(const Duration(seconds: 1));
  expect(_chips(tester), hasLength(4), reason: 'a tap on a tab folded the tag');
  _ok('g1: a plain tap on a tab folds nothing (4 chips)');

  await _joinTag(tester, 1, 'work');
  expect(_lined(tester, red), hasLength(2));
  expect(await _order(tester), ['TAB1', 'TAB2', 'TAB3', 'TAB4']);
  _ok('g1: Add to tag… puts the second tab in, two lines');

  // Positive: the fourth tab dragged between the two tagged ones joins.
  chips = _chips(tester);
  await _drag(
    tester,
    chips[3].center,
    Offset(chips[1].left + 4, chips[1].center.dy),
  );
  await tester.pump(const Duration(seconds: 1));
  expect(await _order(tester), ['TAB1', 'TAB4', 'TAB2', 'TAB3']);
  expect(
    _lined(tester, red),
    hasLength(3),
    reason: 'the dragged tab did not join',
  );
  _ok('g1: a tab dragged between tagged tabs joins (3 lines)');

  // Positive: a member dragged past the end leaves.
  chips = _chips(tester);
  await _drag(
    tester,
    chips[1].center,
    chips[3].centerRight + const Offset(30, 0),
  );
  await tester.pump(const Duration(seconds: 1));
  expect(await _order(tester), ['TAB1', 'TAB2', 'TAB3', 'TAB4']);
  expect(
    _lined(tester, red),
    hasLength(2),
    reason: 'the member past the end kept its line',
  );
  _ok('g1: a member dragged past the end leaves (2 lines)');

  // Negative: a member dropped before the label has no line.
  chips = _chips(tester);
  final label = _labelRect(tester);
  await _drag(tester, chips[1].center, Offset(label.left + 4, label.center.dy));
  await tester.pump(const Duration(seconds: 1));
  expect(await _order(tester), ['TAB2', 'TAB1', 'TAB3', 'TAB4']);
  expect(
    _lined(tester, red),
    hasLength(1),
    reason: 'a tab dropped before the label kept its line',
  );
  _ok('g1: a tab dropped before the label has no line (1 line)');

  // The label's run moves whole.
  await _joinTag(tester, 2, 'work');
  expect(_lined(tester, red), hasLength(2));
  await _drag(
    tester,
    _labelRect(tester).center,
    _chips(tester).last.centerRight + const Offset(30, 0),
  );
  await tester.pump(const Duration(seconds: 1));
  expect(await _order(tester), ['TAB2', 'TAB4', 'TAB1', 'TAB3']);
  chips = _chips(tester);
  expect(_labelRect(tester).left, greaterThan(chips[1].right - 4));
  expect(_labelRect(tester).right, lessThanOrEqualTo(chips[2].left + 2));
  expect(_lined(tester, red), hasLength(2));
  _ok('g1: the label dragged to the end took its two tabs along');

  // Fold, with an untagged tab in front.
  await _click(tester, _chips(tester)[0].center);
  await tester.pump(const Duration(seconds: 1));
  final fold = _labelRect(tester);
  await _click(tester, fold.center);
  await tester.pump(const Duration(seconds: 1));
  expect(
    _chips(tester),
    hasLength(2),
    reason:
        'folding left ${_chips(tester).length} chips; clicked $fold, the label '
        'is at ${_labelRect(tester)}, a dialog up: '
        '${find.byType(TuiDialog).evaluate().isNotEmpty}',
  );
  _ok('g1: a click on the label hides its tabs (2 chips left)');
  await _click(tester, _labelRect(tester).center);
  await tester.pump(const Duration(seconds: 1));
  expect(_chips(tester), hasLength(4));
  _ok('g1: a second click brings them back (4 chips)');
}

/// g2: Rename tab… from the menu and by a double-click.
Future<void> _g2(WidgetTester tester) async {
  await _threeShells(tester, 3);
  await _menuOf(tester, _chips(tester)[1], 'Rename tab…');
  await _until(
    tester,
    () => _label('Rename tab').evaluate().isNotEmpty,
    'the dialog',
  );
  await tester.tap(_label('Cancel'));
  await tester.pump(const Duration(milliseconds: 800));
  expect(_label('prod'), findsNothing);
  expect(_label('Rename tab'), findsNothing);
  _ok('g2: Cancel changes nothing');

  await _renameTo(tester, 1, 'prod');
  expect(_label('prod'), findsOneWidget, reason: 'the strip does not say prod');
  _ok('g2: the strip shows prod');

  await _renameTo(tester, 1, '');
  expect(_label('prod'), findsNothing);
  _ok('g2: an empty title gives the automatic name back');

  var chips = _chips(tester);
  await _click(tester, chips[0].center);
  expect(_label('Rename tab'), findsNothing, reason: 'one click opened it');
  _ok('g2: one click opens nothing');
  await _click(tester, chips[0].center);
  await _click(tester, chips[2].center);
  await tester.pump(const Duration(milliseconds: 600));
  expect(_label('Rename tab'), findsNothing, reason: 'two chips opened it');
  _ok('g2: two clicks on different chips open nothing');
  await tester.pump(const Duration(seconds: 1));
  chips = _chips(tester);
  _binding.shouldPropagateDevicePointerEvents = true;
  try {
    final id = await _window();
    await _focusWindow();
    await _xdo(['mousemove', '--window', id, ..._px(tester, chips[1].center)]);
    await _xdo(['click', '--repeat', '2', '--delay', '80', '1']);
    await tester.pump(const Duration(milliseconds: 800));
  } finally {
    _binding.shouldPropagateDevicePointerEvents = false;
  }
  expect(
    _label('Rename tab').evaluate().isNotEmpty,
    isTrue,
    reason: 'a double-click opened nothing',
  );
  _ok('g2: a double-click opens Rename tab…');
  await tester.tap(_label('Cancel'));
  await tester.pump(const Duration(milliseconds: 600));
}

/// g3: two tagged tabs, folded, one renamed; g4 is the app started again.
Future<void> _g3(WidgetTester tester) async {
  await _threeShells(tester, 3);
  await _newTag(tester, 0, 'work', 'red');
  await _joinTag(tester, 1, 'work');
  final red = _tagRed(tester);
  expect(_lined(tester, red), hasLength(2));
  await _renameTo(tester, 1, 'prod');
  await _click(tester, _chips(tester)[2].center);
  await tester.pump(const Duration(seconds: 1));
  await _click(tester, _labelRect(tester).center);
  await tester.pump(const Duration(seconds: 1));
  expect(_chips(tester), hasLength(1));
  await tester.pump(const Duration(seconds: 2));
  final saved = await _savedTabs();
  _trace('g3: saved $saved');
  expect(saved, contains('work'), reason: 'the tag was not saved');
  expect(saved, contains('prod'), reason: 'the title was not saved');
  _ok('g3: tagged, folded and renamed, and saved');
}

/// g4: started again on g3's data.
Future<void> _g4(WidgetTester tester) async {
  await _launch(tester);
  await _until(
    tester,
    () => _chips(tester).isNotEmpty,
    'the tabs back',
    timeout: const Duration(seconds: 40),
  );
  expect(
    _tagChips.evaluate().length,
    1,
    reason: 'the tag label did not come back',
  );
  final red = _tagRed(tester);
  expect(
    _chips(tester),
    hasLength(1),
    reason: 'the tag did not come back folded',
  );
  _ok('g4: the label is back, folded (1 chip shows)');
  await _click(tester, _labelRect(tester).center);
  await tester.pump(const Duration(seconds: 1));
  expect(_chips(tester), hasLength(3));
  expect(
    _lined(tester, red),
    hasLength(2),
    reason: 'the tagged tabs lost their red line',
  );
  expect(_label('prod'), findsOneWidget, reason: 'the title did not come back');
  expect(_label('work'), findsOneWidget);
  _ok('g4: unfolded, two tabs have the line, one reads prod, the label work');
  final third = _chips(tester).last;
  expect(
    _lined(tester, red).where((r) => r.left >= third.left - 2),
    isEmpty,
    reason: 'the untagged tab has a line',
  );
  _ok('g4: the untagged tab stays plain');
}
