import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/key_bar.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

/// [test] on every widget but a sidebar row's: v2's sidebar lists This
/// machine's shells (#718), each with a "Close …" of its own, so a tab's ✕
/// is the one outside it.
Finder byWidgetOutsideSidebar(bool Function(Widget widget) test) =>
    find.byElementPredicate(
      (e) =>
          test(e.widget) &&
          e.findAncestorWidgetOfExactType<SidebarRow>() == null,
    );

/// A terminal tab's button for [action] (Chat with Claude, Git, Browse
/// files, Upload a file to /tmp) in the key bar, where the tab has one:
/// narrower than the sidebar, and on touch.
Finder keyBarAction(String action) => find.descendant(
  of: find.byType(TerminalKeyBar),
  matching: find.byTooltip(action),
);

/// Beside the sidebar a desktop has no bar: the four are under the header's ⋮.
final terminalMenu = find.byTooltip('Terminal menu');

/// Whether a terminal tab is there with [action] to be asked for.
bool shellActionThere(String action) =>
    keyBarAction(action).evaluate().isNotEmpty ||
    terminalMenu.evaluate().isNotEmpty;

/// Asks the terminal tab for [action], by its button or through the ⋮.
Future<void> tapShellAction(WidgetTester tester, String action) async {
  final button = keyBarAction(action);
  if (button.evaluate().isNotEmpty) {
    await tester.tap(button.first);
    return;
  }
  await tester.tap(terminalMenu.first);
  // The menu is pushed after the frame in hand and then fades in, and a pump
  // on the real app draws one frame: so frame by frame until its entry can be
  // hit, and a few more for it to stop moving.
  Future<void> frames(int count) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  final entry = find.text(action).hitTestable();
  for (var i = 0; i < 50 && entry.evaluate().isEmpty; i++) {
    await frames(1);
  }
  await frames(3);
  await tester.tap(entry.last);
  await frames(6);
}
