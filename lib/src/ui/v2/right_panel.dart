import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../session/session_manager.dart';
import '../../telemetry/tap_log.dart';
import '../termul/tui_side_panel.dart';
import '../termul/tui_tabs.dart';
import '../termul/tui_tooltip.dart';
import '../title_bar.dart';
import '../tui.dart' show TermulTextAction, TermulThemeData, TuiAppBar;

enum RightPanelTab { files, git, agent }

/// What the panel offers for a tab: Files, Git and Agent; Files and Git; or
/// nothing, and then neither it nor its button is there.
enum PanelOffer { agent, filesAndGit, none }

/// The table (#1138), for one tab: the app's own [page], an [agent]'s, a
/// [database]'s, else one of [kind]; none of them is Hosts. Every kind is
/// named, so that a new one does not compile until it has chosen.
PanelOffer panelOffer({
  AppPage? page,
  OpenAgentTab? agent,
  DbTab? database,
  TabKind? kind,
  WebTab? web,
}) {
  if (page != null) {
    return switch (page) {
      AppPage.settings || AppPage.transfers => PanelOffer.none,
    };
  }
  if (agent != null) return PanelOffer.agent;
  if (database != null) return PanelOffer.none;
  return switch (kind) {
    null => PanelOffer.none,
    TabKind.terminal ||
    TabKind.chat ||
    TabKind.git ||
    TabKind.diff ||
    TabKind.file => PanelOffer.filesAndGit,
    // A page from a host's file has that file's host and folder.
    TabKind.web =>
      web?.htmlPath == null ? PanelOffer.none : PanelOffer.filesAndGit,
  };
}

/// [panelOffer] for the tab [sessions] has on screen.
PanelOffer panelShowing(SessionManager sessions) => panelOffer(
  page: sessions.activePage,
  agent: sessions.activeAgent,
  database: sessions.activeDb,
  kind: sessions.activeId == null ? null : sessions.activeKind,
  web: sessions.activeWeb,
);

/// The window's panel of Files, Git and Agent: whether it is open, the tab showing
/// and its width, all kept between runs.
///
/// Where the card has no room for both, it opens over the card, and only when
/// asked: one that was docked shuts to its button, and is docked again when
/// there is room.
///
/// A window too narrow for the sidebar has it as a page of its own, opened only
/// when asked and not kept: what is open beside is left as it is.
class RightPanelController extends ChangeNotifier {
  static const openKey = 'sshbox.v2.panel.open';
  static const tabKey = 'sshbox.v2.panel.tab';

  /// The last of Files and Git picked, for where there is no agent to show.
  static const lastKey = 'sshbox.v2.panel.last';
  static const widthKey = 'sshbox.v2.panel.width';

  static const firstWidth = 336.0;
  static const minWidth = 280.0;

  /// What the page keeps beside a docked panel.
  static const minPage = 480.0;

  /// What stays in sight of the card under a panel over it, to click.
  static const _rim = 48.0;

  bool _docked = false;
  bool _over = false;
  bool _offered = true;

  /// Null until the card was laid out.
  bool? _fits;

  /// The window is too narrow for the sidebar: the panel is a page over it.
  bool _page = false;
  bool _pageOpen = false;
  double _room = 0;
  double _width = firstWidth;
  bool _disposed = false;

  RightPanelTab _tab = RightPanelTab.files;
  RightPanelTab _last = RightPanelTab.files;

  /// The tab picked.
  RightPanelTab get tab => _tab;

  /// The tab to show: Agent is picked and there is no [agent] on screen, so
  /// the last of Files and Git stands in.
  RightPanelTab tabFor({required bool agent}) =>
      _tab == RightPanelTab.agent && !agent ? _last : _tab;

  /// Whether the tab showing has the panel. Where it has none the panel and
  /// its button are gone, and what the user chose is left as it was.
  bool get offered => _offered;

  void offer(bool offered) {
    if (offered == _offered) return;
    _offered = offered;
    notifyListeners();
  }

  /// The panel stands over the card, not beside it.
  bool get over => _offered && !_page && _fits == false && _over;

  bool get shown => _offered && (_page ? _pageOpen : _beside);

  /// Open beside the page.
  bool get _beside => _fits == false ? _over : _docked;

  /// The panel is showing as a page of its own.
  bool get paged => _page && shown;

  /// Over the card or the window: in front of the tab, so it goes first.
  bool get covering => over || paged;

  double get width => _width.clamp(minWidth, _widest);

  double get _widest =>
      math.max(minWidth, _room - (_fits == false ? _rim : minPage));

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    _docked = prefs.getBool(openKey) ?? false;
    _tab =
        RightPanelTab.values.asNameMap()[prefs.getString(tabKey)] ??
        RightPanelTab.files;
    final last = RightPanelTab.values.asNameMap()[prefs.getString(lastKey)];
    _last = _tab == RightPanelTab.agent ? last ?? RightPanelTab.files : _tab;
    _width = math.max(minWidth, prefs.getDouble(widthKey) ?? firstWidth);
    notifyListeners();
  }

  /// The card is [card] wide, or the window where the panel is a [page] over
  /// it, or has no place at all, as on a narrow tablet, which never opens it.
  /// Told while it is laid out, so those listening hear after.
  void room(double card, {bool page = false}) {
    _room = card;
    final fits = card >= minWidth + minPage;
    if (page ? _page : !_page && fits == _fits) return;
    // A page left open when the window gets wide is the panel.
    final leftOpen = !page && _pageOpen;
    _page = page;
    _pageOpen = false;
    if (!page) {
      // Over the card with room again: docked, as it is now open.
      if (fits && (_over || leftOpen)) {
        _docked = true;
        unawaited(_save());
      }
      _over = !fits && (_over || leftOpen);
      _fits = fits;
    }
    scheduleMicrotask(() {
      if (!_disposed) notifyListeners();
    });
  }

  /// Opens the panel on [tab].
  void show(RightPanelTab tab) {
    _pick(tab);
    _setOpen(true);
  }

  void _pick(RightPanelTab tab) {
    _tab = tab;
    if (tab != RightPanelTab.agent) _last = tab;
  }

  void select(RightPanelTab tab) {
    _pick(tab);
    notifyListeners();
    unawaited(_save());
  }

  void toggle() {
    if (_offered) _setOpen(!shown);
  }

  void close() => _setOpen(false);

  /// Takes a panel that is over the card away; a docked one stays.
  void dismissOver() {
    // Also one the tab just shown has no panel for, or it would be back with
    // the next tab that has.
    if (_page) {
      // A panel the narrow window hides was over the tab that is left.
      _over = false;
      if (_pageOpen) _setOpen(false);
    } else if (_fits == false && _over) {
      _setOpen(false);
    }
  }

  void _setOpen(bool open) {
    if (_page) {
      _pageOpen = open;
    } else if (_fits == false) {
      _over = open;
    } else {
      _docked = open;
    }
    notifyListeners();
    unawaited(_save());
  }

  void resize(double width) {
    _width = width.clamp(minWidth, _widest);
    notifyListeners();
  }

  Future<void> saveWidth() => _save();

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(openKey, _docked);
    await prefs.setString(tabKey, _tab.name);
    await prefs.setString(lastKey, _last.name);
    await prefs.setDouble(widthKey, _width);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// [pages] with the panel at their right edge, [panel] built while it shows.
class RightPanelFrame extends StatelessWidget {
  const RightPanelFrame({
    super.key,
    required this.controller,
    required this.pages,
    required this.panel,
  });

  final RightPanelController controller;
  final Widget pages;
  final WidgetBuilder panel;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => LayoutBuilder(
      builder: (context, box) {
        controller.room(box.maxWidth);
        return TuiSidePanelFrame(
          width: controller.width,
          over: controller.over,
          onDismiss: controller.close,
          onResize: controller.resize,
          onResizeEnd: () => unawaited(controller.saveWidth()),
          panel: controller.shown ? Builder(builder: panel) : null,
          child: pages,
        );
      },
    ),
  );
}

/// The panel as a page of its own, in a window too narrow to have it beside the
/// page: [panel] under a header with the way back. The header keeps below a
/// Mac's window buttons, and the band they are in moves the window.
class RightPanelPage extends StatelessWidget {
  const RightPanelPage({
    super.key,
    required this.title,
    required this.onBack,
    required this.panel,
    this.needsYou = false,
  });

  static const pageKey = ValueKey('right-panel-page');

  final String title;
  final VoidCallback onBack;
  final Widget panel;

  /// The agent or chat under the page waits for an answer: the way back is
  /// marked as the sidebar marks it.
  final bool needsYou;

  @override
  Widget build(BuildContext context) => Stack(
    key: pageKey,
    fit: StackFit.expand,
    children: [
      Column(
        children: [
          TuiAppBar(
            title: Text(title),
            leading: TermulTextAction(
              label: needsYou ? 'Back, needs you' : 'Back',
              text: '←',
              mark: needsYou
                  ? TermulThemeData.of(context).palette.yellow
                  : null,
              onTap: onBack,
            ),
          ),
          Expanded(child: SafeArea(top: false, child: panel)),
        ],
      ),
      if (drawsInTitleBar)
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: MediaQuery.paddingOf(context).top,
          child: const Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: dragWindow,
          ),
        ),
    ],
  );
}

/// ⌘⇧B on a Mac, Ctrl+Shift+B elsewhere: the key that shuts the panel's page.
ShortcutActivator rightPanelKey() => SingleActivator(
  LogicalKeyboardKey.keyB,
  meta: defaultTargetPlatform == TargetPlatform.macOS,
  control: defaultTargetPlatform != TargetPlatform.macOS,
  shift: true,
  includeRepeats: false,
);

/// The [RightPanelPage] as a route of its own, over a phone's agent screen:
/// Back, Esc and the panel's key return to what is under it, which keeps its
/// place. Built again as [changes] says.
Future<void> pushRightPanelPage(
  NavigatorState navigator, {
  required Listenable changes,
  required String Function() title,
  required bool Function() needsYou,
  required WidgetBuilder panel,
}) => navigator.push(
  MaterialPageRoute<void>(
    builder: (page) {
      void back() => unawaited(Navigator.of(page).maybePop());
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): back,
          rightPanelKey(): back,
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            body: ListenableBuilder(
              listenable: changes,
              builder: (context, _) => RightPanelPage(
                title: title(),
                needsYou: needsYou(),
                onBack: back,
                panel: panel(context),
              ),
            ),
          ),
        ),
      );
    },
  ),
);

/// What the panel holds: its tabs, and under them Files, Git and, with an agent
/// on screen, [agent]. Files and Git are built from when each first shows, so
/// that it reads nothing unasked; neither loses its place to the other.
class RightPanel extends StatefulWidget {
  const RightPanel({
    super.key,
    required this.tab,
    required this.onTab,
    required this.files,
    required this.git,
    this.agent,
  });

  static const panelKey = ValueKey('right-panel');

  final RightPanelTab tab;

  final ValueChanged<RightPanelTab> onTab;
  final Widget files;
  final Widget git;

  /// Null leaves the Agent tab out; [tab] is never Agent then.
  final Widget? agent;

  @override
  State<RightPanel> createState() => _RightPanelState();
}

class _RightPanelState extends State<RightPanel> {
  bool _filesShown = false;
  bool _gitShown = false;

  @override
  Widget build(BuildContext context) => Padding(
    key: RightPanel.panelKey,
    padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TuiPanelTabs(
          tabs: [
            (
              label: 'Files',
              icon: Icons.folder_outlined,
              count: 0,
              counted: 'open',
            ),
            (
              label: 'Git',
              icon: Icons.account_tree_outlined,
              count: 0,
              counted: 'changed',
            ),
            if (widget.agent != null)
              (
                label: 'Agent',
                icon: Icons.auto_awesome,
                count: 0,
                counted: 'running',
              ),
          ],
          index: widget.tab.index,
          onChanged: (i) => widget.onTab(RightPanelTab.values[i]),
        ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (_filesShown |= widget.tab == RightPanelTab.files)
                _page(RightPanelTab.files, widget.files),
              if (_gitShown |= widget.tab == RightPanelTab.git)
                _page(RightPanelTab.git, widget.git),
              if (widget.agent case final agent?)
                _page(RightPanelTab.agent, agent),
            ],
          ),
        ),
      ],
    ),
  );

  // Keyed: one coming in ahead of another moves neither.
  Widget _page(RightPanelTab of, Widget page) => Visibility(
    key: ValueKey(of),
    visible: widget.tab == of,
    maintainState: true,
    child: ExcludeFocus(excluding: widget.tab != of, child: page),
  );
}

/// The button at the right end of the top strip.
class RightPanelButton extends StatelessWidget {
  const RightPanelButton({super.key, required this.controller});

  static const open = 'Show Files and Git';
  static const shut = 'Hide Files and Git';

  final RightPanelController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => !controller.offered
        ? const SizedBox.shrink()
        : TuiIconButton(
            icon: '·',
            data: Icons.view_sidebar_outlined,
            tooltip: controller.shown ? shut : open,
            selected: controller.shown,
            onPressed: () {
              logTap(context, 'Files and Git', 'button');
              controller.toggle();
            },
          ),
  );
}
