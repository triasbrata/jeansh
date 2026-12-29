import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../agent/agent_layout.dart';
import '../../telemetry/tap_log.dart';
import '../termul/tui_side_panel.dart';
import '../termul/tui_tabs.dart';
import '../termul/tui_tooltip.dart';

enum RightPanelTab { files, git, agent }

/// The window's panel of Files, Git and Agent: whether it is open, the tab showing
/// and its width, all kept between runs.
///
/// Where the card has no room for both, it opens over the card, and only when
/// asked: one that was docked shuts to its button, and is docked again when
/// there is room. It and an agent's own panel are never open together.
class RightPanelController extends ChangeNotifier {
  RightPanelController() {
    agentLayout.addListener(_agentMoved);
  }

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

  /// Null until the card was laid out.
  bool? _fits;
  double _room = 0;
  double _width = firstWidth;
  bool _agentWasOpen = _agentOpen;
  bool _disposed = false;

  RightPanelTab _tab = RightPanelTab.files;
  RightPanelTab _last = RightPanelTab.files;

  /// The tab picked.
  RightPanelTab get tab => _tab;

  /// The tab to show: Agent is picked and there is no [agent] on screen, so
  /// the last of Files and Git stands in.
  RightPanelTab tabFor({required bool agent}) =>
      _tab == RightPanelTab.agent && !agent ? _last : _tab;

  /// The panel stands over the card, not beside it.
  bool get over => _fits == false && _over;

  bool get shown => _fits == false ? _over : _docked;

  double get width => _width.clamp(minWidth, _widest);

  double get _widest =>
      math.max(minWidth, _room - (_fits == false ? _rim : minPage));

  static bool get _agentOpen =>
      agentLayout.panel == AgentPanelState.normal ||
      agentLayout.panel == AgentPanelState.expanded;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final open = prefs.getBool(openKey) ?? false;
    if (open) await agentLayout.load();
    if (_disposed) return;
    _docked = open;
    _tab =
        RightPanelTab.values.asNameMap()[prefs.getString(tabKey)] ??
        RightPanelTab.files;
    final last = RightPanelTab.values.asNameMap()[prefs.getString(lastKey)];
    _last = _tab == RightPanelTab.agent ? last ?? RightPanelTab.files : _tab;
    _width = math.max(minWidth, prefs.getDouble(widthKey) ?? firstWidth);
    _agentAway();
    notifyListeners();
  }

  /// The card is [card] wide. Told while it is laid out, so those listening
  /// hear after.
  void room(double card) {
    _room = card;
    final fits = card >= minWidth + minPage;
    if (fits == _fits) return;
    // Over the card with room again: docked, as it is now open.
    if (fits && _over) {
      _docked = true;
      unawaited(_save());
    }
    _over = false;
    _fits = fits;
    _agentAway();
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

  void toggle() => _setOpen(!shown);

  void close() => _setOpen(false);

  /// Takes a panel that is over the card away; a docked one stays.
  void dismissOver() {
    if (over) _setOpen(false);
  }

  void _setOpen(bool open) {
    if (_fits == false) {
      _over = open;
    } else {
      _docked = open;
    }
    _agentAway();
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

  /// Showing, it takes an agent's panel's place. After this frame: the agent
  /// view listens, and may be building.
  void _agentAway() {
    if (!shown) return;
    scheduleMicrotask(() async {
      // Read first, or what was kept would undo the shutting.
      await agentLayout.load();
      if (!_disposed && shown && _agentOpen) {
        await agentLayout.setPanel(AgentPanelState.closed);
      }
    });
  }

  /// An agent's panel opened: this one gives its place up, and does not come
  /// back beside it.
  void _agentMoved() {
    final open = _agentOpen;
    final opened = open && !_agentWasOpen;
    _agentWasOpen = open;
    if (!opened || !(_docked || _over)) return;
    _docked = _over = false;
    notifyListeners();
    unawaited(_save());
  }

  @override
  void dispose() {
    _disposed = true;
    agentLayout.removeListener(_agentMoved);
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

/// What the panel holds: its tabs, and under them Files, Git and, with an agent
/// on screen, [agent]. Git is built
/// from the start, to count its changes, and Files from when it first shows,
/// so that it reads nothing unasked; neither loses its place to the other.
class RightPanel extends StatefulWidget {
  const RightPanel({
    super.key,
    required this.tab,
    required this.changes,
    required this.onTab,
    required this.files,
    required this.git,
    this.agent,
  });

  static const panelKey = ValueKey('right-panel');

  final RightPanelTab tab;

  /// The files changed in the workspace, for Git's tab.
  final ValueListenable<int> changes;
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

  @override
  Widget build(BuildContext context) => Padding(
    key: RightPanel.panelKey,
    padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ValueListenableBuilder(
          valueListenable: widget.changes,
          builder: (context, changed, _) => TuiPanelTabs(
            tabs: [
              (label: 'Files', icon: Icons.folder_outlined, count: 0),
              (label: 'Git', icon: Icons.account_tree_outlined, count: changed),
              if (widget.agent != null)
                (label: 'Agent', icon: Icons.auto_awesome, count: 0),
            ],
            index: widget.tab.index,
            onChanged: (i) => widget.onTab(RightPanelTab.values[i]),
          ),
        ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (_filesShown |= widget.tab == RightPanelTab.files)
                _page(RightPanelTab.files, widget.files),
              _page(RightPanelTab.git, widget.git),
              if (widget.agent case final agent?)
                _page(RightPanelTab.agent, agent),
            ],
          ),
        ),
      ],
    ),
  );

  // Keyed: Files coming in ahead of Git moves neither.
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
    builder: (context, _) => TuiIconButton(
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
