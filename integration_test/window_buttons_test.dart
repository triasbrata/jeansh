// A Mac's three window buttons stand in the sidebar's row (#1341): the red
// one's middle 24 from the left and the top of the sidebar, at the window's
// edge or in the card over the page, and in the middle of the strip where no
// sidebar is under them. Where they are is read from AppKit, through
// accessibility, as the window is made narrow, wide again, full screen and
// back. macOS only, in its own step of the desktop-macos job. Every state that
// is wrong is said at the end, so one run shows all of them.
//
// With --dart-define=JEANSH_SHOTS=folder each state is also pictured off the
// screen, the window's real buttons in it, beside the numbers read.

import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/main.dart' as app;
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/title_bar.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/shell.dart';

import 'mac_desk.dart';
import 'shell_finders.dart';

const _shots = String.fromEnvironment('JEANSH_SHOTS');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'the window buttons stand in the sidebar\'s row',
    skip: !Platform.isMacOS,
    (tester) async {
      // The sidebar docked and the tabs on top, whatever a run before left.
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(V2Shell.collapsedKey);
      await tabLayout.choose(TabLayout.horizontal);
      await app.main();
      await _until(
        tester,
        () => firstRunShown || shellShown,
        'Home, or the first-run screens',
      );
      await passFirstRun(tester);
      await _until(
        tester,
        () async => await _mac('count of windows') != '0',
        'the app to have a window',
      );
      await _mac('set frontmost to true');

      // Widths the shell's own: with room for the whole sidebar, too narrow
      // for it, and too narrow for anything beside the tabs.
      final roomy = V2Shell.roomyFrom.round() + 120;
      final narrow = (V2Shell.narrowBelow + V2Shell.roomyFrom) ~/ 2;
      final narrowest = V2Shell.narrowBelow.round() - 80;
      await _size(tester, roomy, 700);

      const sidebar = lightsInSidebar;
      // Beside a sidebar put away for want of room or by hand, the page is in
      // a frame 6 wide, the strip with it.
      const strip = Offset(30, 26);
      const card = Offset(30, 30);

      final step = await _expectAt(tester, sidebar, 'docked, tabs on top');
      _searchOn(tester, sidebar.dy, 'docked, tabs on top');
      _check(titleBar.value, (
        inset: 2 * (lightsInset + step),
        height: windowButtonsHeight,
      ), 'docked, tabs on top: the room left for the buttons');

      // Too narrow for the sidebar, the strip has them; narrower still there
      // is no frame round it. Before the sidebar is hidden and shown by hand:
      // one the user has shown stays docked however narrow the window gets
      // above narrowBelow.
      await _size(tester, narrow, 600);
      await _expectAt(tester, strip, 'narrow, in the strip', step: step);
      await _size(tester, narrowest, 600);
      await _expectAt(tester, lightsInBand, 'narrowest', step: step);

      await _size(tester, roomy, 700);
      await _expectAt(tester, sidebar, 'after a resize', step: step);

      await tabLayout.choose(TabLayout.vertical);
      await _settle(tester);
      await _expectAt(tester, sidebar, 'docked', step: step);
      _searchOn(tester, sidebar.dy, 'docked');

      await tester.tap(_spot('Hide sidebar'));
      await _settle(tester);
      await _expectNone('gone with the sidebar');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(2, 400));
      await _settle(tester);
      await _expectAt(tester, card, 'floating', step: step);
      _searchOn(tester, card.dy, 'floating');
      await mouse.moveTo(const Offset(600, 400));
      await _settle(tester);
      await _expectNone('gone as it left');
      await mouse.removePointer();
      await tester.tap(_spot('Show sidebar'));
      await tabLayout.choose(TabLayout.horizontal);
      await _settle(tester);

      await _fullScreen(tester, true);
      await _pictureFullScreen();
      _check(titleBar.value, (inset: 0.0, height: 0.0), 'full screen');
      await _fullScreen(tester, false);
      await _expectAt(tester, sidebar, 'after full screen', step: step);

      expect(_wrong, isEmpty, reason: _wrong.join('\n'));
    },
  );
}

Finder _spot(String tooltip) =>
    find.byWidgetPredicate((w) => w is TuiIconButton && w.tooltip == tooltip);

final _search = _spot('Search ⌘K');

/// What was found wrong, said at the end.
final _wrong = <String>[];

/// An expectation that lets the test go on to the next state.
void _check(Object? actual, Object? matcher, String said) {
  try {
    expect(actual, matcher, reason: said);
  } on TestFailure catch (failure) {
    // Printed now too, should a later step stop the test.
    debugPrint('window buttons, WRONG: ${failure.message}');
    _wrong.add('${failure.message}');
  }
}

/// The search icon's middle, on the buttons' line.
void _searchOn(WidgetTester tester, double y, String state) {
  final found = _search.evaluate().length == 1;
  _check(
    found ? tester.getCenter(_search).dy : null,
    y,
    '$state: the search icon',
  );
}

Future<void> _until(
  WidgetTester tester,
  FutureOr<bool> Function() done,
  String what,
) async {
  final end = DateTime.now().add(const Duration(seconds: 20));
  while (!await done()) {
    if (DateTime.now().isAfter(end)) fail('Gave up waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await tester.pump();
  }
}

/// Past a slide, a resize and the post to the runner.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await tester.pump();
  }
}

/// System Events, asked of the app.
Future<String> _mac(String command) async {
  final result = await Process.run('osascript', [
    '-e',
    'tell application "System Events" to tell process "Jeansh" to $command',
  ]);
  expect(result.exitCode, 0, reason: '$command: ${result.stderr}');
  return '${result.stdout}'.trim();
}

/// The window's "x y width height" on the screen.
Future<List<int>> _window() async =>
    (await _mac('get {position, size} of window 1'))
        .split(',')
        .map((n) => int.parse(n.trim()))
        .toList();

Future<void> _size(WidgetTester tester, int width, int height) async {
  await _mac('set position of window 1 to {10, 40}');
  await _mac('set size of window 1 to {$width, $height}');
  await _settle(tester);
  final got = await _window();
  _check((got[2] - width).abs(), lessThan(3), 'window $got, asked $width wide');
}

Future<void> _fullScreen(WidgetTester tester, bool on) async {
  await _mac('set value of attribute "AXFullScreen" of window 1 to $on');
  await _until(tester, () async {
    // Between the two the window is out of System Events' list for a moment.
    final result = await Process.run('osascript', [
      '-e',
      'tell application "System Events" to tell process "Jeansh" to '
          'get value of attribute "AXFullScreen" of window 1',
    ]);
    return '${result.stdout}'.trim() == '$on';
  }, 'full screen $on');
  // The way there and back is a second or so of animation.
  for (var i = 0; i < 3; i++) {
    await _settle(tester);
  }
}

/// Each button's middle from the window's top left, close first; none where
/// they are hidden.
Future<List<Offset>> _middles() async {
  final window = await _window();
  final List<String> buttons;
  try {
    buttons = await macTrafficLights(window.join(' '));
  } on StateError {
    return const [];
  }
  return [
    for (final button in buttons)
      () {
        final [x, y, w, h] = button.split(' ').map(double.parse).toList();
        return Offset(x + w / 2 - window[0], y + h / 2 - window[1]);
      }(),
  ];
}

/// The three buttons with the red one at [red] and the others [step] apart,
/// the system's own distance: the first call reads it, and returns it.
Future<double> _expectAt(
  WidgetTester tester,
  Offset red,
  String state, {
  double? step,
}) async {
  final middles = await _middles();
  final window = await _window();
  final said =
      '$state: window ${window[2]}x${window[3]}, button middles '
      '${middles.map((m) => '(${m.dx}, ${m.dy})').join(' ')}';
  debugPrint('window buttons: $said');
  await _picture(state, window, said);
  _check(middles, hasLength(3), said);
  // The usual distance, where it could not be read.
  if (middles.length != 3) return step ?? 23;
  final apart = step ?? middles[1].dx - middles[0].dx;
  _check(apart, inInclusiveRange(18, 26), said);
  for (final (i, middle) in middles.indexed) {
    _check(middle.dx, closeTo(red.dx + i * apart, 1), said);
    _check(middle.dy, closeTo(red.dy, 1), said);
  }
  return apart;
}

/// No buttons on the screen.
Future<void> _expectNone(String state) async {
  final middles = await _middles();
  final said = '$state: button middles $middles';
  debugPrint('window buttons: $said');
  await _picture(state, await _window(), said);
  _check(middles, isEmpty, said);
}

/// Full screen, where the buttons are AppKit's own: pictured, not measured.
Future<void> _pictureFullScreen() async {
  try {
    final window = await _window();
    await _picture(
      'full screen',
      window,
      'full screen: window ${window[2]}x${window[3]}, '
          'title bar ${titleBar.value}',
    );
  } on TestFailure catch (failure) {
    _check(failure.message, isNull, 'full screen: no picture');
  }
}

/// The window as the screen shows it, the runner's own buttons with it.
Future<void> _picture(String state, List<int> window, String said) async {
  if (_shots.isEmpty) return;
  await Directory(_shots).create(recursive: true);
  final name = '$_shots/${state.replaceAll(RegExp('[^a-z]+'), '-')}';
  final shot = await Process.run('screencapture', [
    '-x',
    '-R${window.join(',')}',
    '$name.png',
  ]);
  _check(shot.exitCode, 0, '$state: screencapture: ${shot.stderr}');
  await File('$name.txt').writeAsString('$said\n');
}
