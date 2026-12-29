import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/first_run_page.dart';
import 'package:sshbox/src/ui/key_bar.dart';
import 'package:sshbox/src/ui/tabs_shell.dart' show TabStrip;
import 'package:sshbox/src/ui/termul/tui_button.dart' show TuiButton;
import 'package:sshbox/src/ui/termul/tui_input.dart' show TuiInput;
import 'package:sshbox/src/ui/termul/tui_tabs.dart' show TuiPanelTabs;
import 'package:sshbox/src/ui/v2/home_mode.dart' show SidebarSection;
import 'package:sshbox/src/ui/v2/right_panel.dart';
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

/// The first-run slides' Skip, whatever case it is drawn in.
final _slidesSkip = find.byWidgetPredicate(
  (w) =>
      w is Text &&
      (w.data ?? w.textSpan?.toPlainText())?.toLowerCase() == 'skip',
);

final _profileCard = find.byType(FirstRunPage);

/// Whether a fresh install's first screens are up: the slides, or the
/// profile card after them.
bool get firstRunShown =>
    _slidesSkip.evaluate().isNotEmpty || _profileCard.evaluate().isNotEmpty;

/// Goes on to Home from whatever of the first screens is up: the slides'
/// Skip, then the card's Continue.
Future<void> passFirstRun(WidgetTester tester) async {
  Future<void> frames() async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  if (_slidesSkip.evaluate().isNotEmpty) {
    await tester.tap(_slidesSkip.first);
    await frames();
  }
  if (_profileCard.evaluate().isNotEmpty) {
    await tester.tap(
      find.descendant(of: _profileCard, matching: find.text('Continue')),
    );
    await frames();
  }
}

/// The sidebar's gear, or where the sidebar is hidden, as it starts in a
/// window under 880 dp (a Mac runner's), the strip's button that shows it.
Finder get shellControl {
  final gear = find.byTooltip('Settings');
  return gear.evaluate().isNotEmpty ? gear : find.byTooltip('Show sidebar');
}

/// Whether the window's shell is up.
bool get shellShown => shellControl.evaluate().isNotEmpty;

/// An element under the app's navigator.
Element get shellElement => find.byType(TabStrip).evaluate().first;

/// Taps the sidebar's gear. A hidden sidebar is shown for it and hidden again,
/// so the page keeps the width it had.
Future<void> tapSidebarGear(WidgetTester tester) async {
  final gear = find.byTooltip('Settings');
  final hidden = gear.evaluate().isEmpty;
  if (hidden) {
    await tester.tap(find.byTooltip('Show sidebar'));
    await tester.pump(const Duration(milliseconds: 500));
  }
  await tester.tap(gear);
  await tester.pump(const Duration(milliseconds: 500));
  if (hidden) {
    await tester.tap(find.byTooltip('Hide sidebar'));
    await tester.pump(const Duration(milliseconds: 500));
  }
}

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

/// Opens the window's Files and Git panel on [tab], 'Files' or 'Git', and has
/// it shut again for the test after.
Future<void> openShellPanel(WidgetTester tester, String tab) async {
  addTearDown(() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(RightPanelController.openKey);
    await prefs.remove(RightPanelController.tabKey);
    await prefs.remove(RightPanelController.lastKey);
  });
  final show = find.byTooltip(RightPanelButton.open);
  if (show.evaluate().isNotEmpty) {
    await tester.tap(show);
    await tester.pump(const Duration(milliseconds: 600));
  }
  expect(_shellPanelTab(tab), findsOneWidget);
  await pickShellPanelTab(tester, tab);
}

Finder _shellPanelTab(String tab) => find.descendant(
  of: find.byType(TuiPanelTabs),
  matching: find.byWidgetPredicate((w) => w is TuiButton && w.label == tab),
);

/// Picks the panel's [tab], where it shows another and nothing stands over it.
/// What the panel reads can ask a question, such as to install the helper, and
/// a tap would land on that instead: a wait that answers one calls this again.
Future<void> pickShellPanelTab(WidgetTester tester, String tab) async {
  final shown = find.byWidgetPredicate(
    (w) => w is TuiPanelTabs && w.tabs[w.index].label == tab,
  );
  if (shown.evaluate().isNotEmpty) return;
  final button = _shellPanelTab(tab).hitTestable();
  if (button.evaluate().isEmpty) return;
  await tester.tap(button);
  await tester.pump(const Duration(milliseconds: 300));
}

// ---- an agent in the card (#870) -------------------------------------------

/// The row of the agent [name] in the sidebar's AGENTS list.
Finder sidebarAgent(String name) => find.byWidgetPredicate(
  (w) => w is SidebarRow && w.logName == 'Agent' && w.label == name,
);

/// The sidebar's row of the agent [name] while it says [state] under it, such
/// as "Sleeping" or "Stopped".
Finder sidebarAgentIn(String name, String state) =>
    find.descendant(of: sidebarAgent(name), matching: find.text(state));

/// The sidebar's workspace switcher, whose menu holds the workspace's and the
/// host's actions.
final sidebarSwitcher = find.byWidgetPredicate(
  (w) => w is SidebarRow && w.logName == 'Workspace switcher',
);

/// The row of the project [name] in the sidebar's PROJECTS list.
Finder sidebarProject(String name) => find.byWidgetPredicate(
  (w) => w is SidebarRow && w.logName == 'Project' && w.label == name,
);

/// Every row of the sidebar's PROJECTS list.
final sidebarProjects = find.byWidgetPredicate(
  (w) => w is SidebarRow && w.logName == 'Project',
);

/// The sidebar's "New project", the + of its PROJECTS list.
final sidebarNewProject = find.byWidgetPredicate(
  (w) => w is SidebarAction && w.tooltip == 'New project',
);

/// The sidebar's "New agent", the + of its AGENTS list.
final sidebarNewAgent = find.byWidgetPredicate(
  (w) => w is SidebarAction && w.tooltip == 'New agent',
);

/// The "New agent" of the AGENTS list of [project], for where more than one
/// project is unfolded and each has one.
Finder sidebarNewAgentOf(String project) => find.descendant(
  of: find.byWidgetPredicate(
    (w) => w is SidebarSection && w.title == 'Agents' && w.of == project,
  ),
  matching: sidebarNewAgent,
);

/// Opens the agent [name] from the sidebar, as a tab in the card: its row is
/// there once the sidebar has read the host again.
Future<void> openSidebarAgent(WidgetTester tester, String name) async {
  final row = sidebarAgent(name);
  for (var i = 0; i < 300 && row.hitTestable().evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.tap(row);
  await tester.pump(const Duration(milliseconds: 600));
}

/// The tab of the agent [name] in the card's tab strip.
Finder agentTab(String name) =>
    find.descendant(of: find.byType(TabStrip), matching: find.text(name));

/// The message box of the agent on show.
final agentComposer = find.byWidgetPredicate(
  (w) => w is TuiInput && w.hint.startsWith('Message'),
);

/// Where [agentComposer] is typed into.
final agentInput = find.descendant(
  of: agentComposer,
  matching: find.byType(EditableText),
);

/// The agent's File and Git panel.
final agentPanel = find.byKey(const ValueKey('agent-panel'));
