import 'package:flutter/widgets.dart';

import '../../models/host_profile.dart';
import 'agent_tab.dart' show AgentPanes;
import 'home_store.dart';
import 'right_panel.dart' show RightPanelController;
import 'sidebar_mode.dart';

/// Tells the tab strip it sits beside the v2 sidebar: the window's buttons
/// are over the sidebar then, not over the strip, and the first tab is the
/// hosts dashboard, named Hosts.
class ShellScope extends InheritedWidget {
  const ShellScope({
    super.key,
    required this.beside,
    this.headed = false,
    this.showGit,
    this.toModes,
    this.showFolder,
    this.openPalette,
    this.besidePages,
    this.rightPanel,
    this.panelButton,
    this.agentPanes,
    this.home,
    this.onMachine = false,
    this.openMachine,
    this.sidebarButton,
    this.sidebarHidden = false,
    this.lightsOverStrip = false,
    this.listsTabs = false,
    this.tabName,
    this.fixedPlace = false,
    required super.child,
  });

  /// What the sidebar reads, for the Home page to show the same.
  final HomeStore? home;

  /// The sidebar is on a machine, not on Home.
  final bool onMachine;

  /// Takes the sidebar to a machine, as its row there does.
  final void Function(HostProfile host)? openMachine;

  static void Function(HostProfile host)? openMachineOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.openMachine;

  static HomeStore? homeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.home;

  static bool onMachineOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.onMachine ??
      false;

  /// The pages under the strip with what stands beside them; null where there
  /// is no panel.
  final Widget Function(Widget pages)? besidePages;

  static Widget withPanel(BuildContext context, Widget pages) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellScope>()
          ?.besidePages
          ?.call(pages) ??
      pages;

  /// The panel, which the strip's chords ask whether it is in front.
  final RightPanelController? rightPanel;

  static RightPanelController? rightPanelOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ShellScope>()?.rightPanel;

  /// The button at the strip's right end; null where there is no panel.
  final Widget? panelButton;

  static Widget? panelButtonOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.panelButton;

  /// Where an agent view says what the right panel's Agent tab shows; null
  /// where there is no panel.
  final AgentPanes? agentPanes;

  static AgentPanes? agentPanesOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.agentPanes;

  /// The button that hides and shows the sidebar, ahead of the strip's tabs;
  /// null where there is none.
  final Widget? sidebarButton;

  static Widget? sidebarButtonOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.sidebarButton;

  /// What [sidebarButton] says, which the strip draws again for.
  final bool sidebarHidden;

  /// A Mac's window buttons stay over the strip's left end, there being no
  /// sidebar beside it to carry them: the strip leaves them room.
  final bool lightsOverStrip;

  static bool lightsOverStripOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellScope>()
          ?.lightsOverStrip ??
      false;

  /// Settings › Tabs is Vertical, off a phone: the sidebar lists the tabs, in
  /// its place or over the page, and the strip has none.
  final bool listsTabs;

  /// The name of the tab on screen, for that bare strip while the sidebar is
  /// away; null otherwise.
  final Widget? tabName;

  static Widget? tabNameOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.tabName;

  static bool tabsInSidebar(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.listsTabs ??
      false;

  /// The modes' bodies are on the page over a phone's agent, and are of its
  /// project: they have no switcher of workspace and host.
  final bool fixedPlace;

  static bool fixedPlaceOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.fixedPlace ??
      false;

  /// False in a narrow window, which has no sidebar.
  final bool beside;

  /// The narrow window's header is above the tabs: it, not the strip, is what
  /// the window's own buttons are over.
  final bool headed;

  static bool underHeader(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.headed ?? false;

  /// Opens the ⌘K palette; null where there is no sidebar to open it from.
  final VoidCallback? openPalette;

  static VoidCallback? paletteOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.openPalette;

  /// Shows the sidebar's Git mode, where the sidebar is on [hostId] with a
  /// project; false leaves the caller to show Git itself.
  final bool Function(String hostId)? showGit;

  /// Puts the mode screen in the tabs' place, on a phone.
  final VoidCallback? toModes;

  /// Shows [mode]'s screen on a phone, on the folder a terminal of [hostId] is
  /// in; false leaves the terminal its own [panel], which the screen opens too.
  final Future<bool> Function(
    SidebarMode mode,
    String hostId,
    Future<String?> Function() folder,
    VoidCallback panel,
  )?
  showFolder;

  static Future<bool> showSidebarFolder(
    BuildContext context,
    SidebarMode mode,
    String hostId,
    Future<String?> Function() folder,
    VoidCallback panel,
  ) async =>
      await context
          .getInheritedWidgetOfExactType<ShellScope>()
          ?.showFolder
          ?.call(mode, hostId, folder, panel) ??
      false;

  static void showModes(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ShellScope>()?.toModes?.call();

  static bool showSidebarGit(BuildContext context, String hostId) =>
      context.getInheritedWidgetOfExactType<ShellScope>()?.showGit?.call(
        hostId,
      ) ??
      false;

  static bool besideSidebar(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.beside ?? false;

  /// Under the v2 shell at any width: its bar has a Home of its own, so the
  /// first tab is Hosts.
  static bool inside(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>() != null;

  /// On a phone, where a mode's body fills the screen: a body lays itself out
  /// for a thumb then. False in the sidebar.
  static bool phone(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.beside == false;

  @override
  bool updateShouldNotify(ShellScope old) =>
      old.beside != beside ||
      old.headed != headed ||
      old.home != home ||
      old.onMachine != onMachine ||
      old.sidebarHidden != sidebarHidden ||
      old.lightsOverStrip != lightsOverStrip ||
      old.listsTabs != listsTabs ||
      (old.tabName == null) != (tabName == null);
}

/// Whether a phone's soft keyboard is up, said by what sees the insets before
/// a [Scaffold] below takes them.
class KeyboardUp extends InheritedWidget {
  const KeyboardUp({super.key, required this.up, required super.child});

  final bool up;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<KeyboardUp>()?.up ?? false;

  @override
  bool updateShouldNotify(KeyboardUp old) => old.up != up;
}
