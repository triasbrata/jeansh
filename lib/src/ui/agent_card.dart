import 'package:flutter/material.dart';

import '../agent/agent_focus.dart';
import '../agent/workspace.dart' show AgentTab;
import '../models/host_profile.dart';
import '../session/session_manager.dart';

/// The one page behind a host's agent tabs: it keeps the
/// workspace view and the tabs on the same agent. A tab picked is told to the view through
/// [focus]; an agent the view goes to by itself gets its tab.
class AgentCard extends StatefulWidget {
  const AgentCard({
    super.key,
    required this.sessions,
    required this.host,
    required this.focus,
    required this.builder,
  });

  final SessionManager sessions;
  final HostProfile host;
  final ValueNotifier<AgentFocus?> focus;

  /// The view. [active] is false while none of the host's tabs shows.
  final Widget Function(
    BuildContext context,
    bool active,
    AgentSubTabs subs,
    Set<String> openTabs,
    void Function(String workspaceId, AgentTab tab) onShowAgent,
    void Function(String workspaceId, String tabId) onAgentRemoved,
  )
  builder;

  @override
  State<AgentCard> createState() => _AgentCardState();
}

class _AgentCardState extends State<AgentCard> {
  /// The agent the view was last on, as far as the tabs know, and the
  /// sub-agent shown over it.
  (String, String, String?)? _shown;

  /// The tab last shown on a sub-agent: the view keeps it while the card is
  /// hidden.
  OpenAgentTab? _sub;

  static (String, String, String?) _key(OpenAgentTab tab) =>
      (tab.workspaceId, tab.agentTabId, tab.chain.lastOrNull);

  /// What the view went to while a mode screen was over the card.
  (String, AgentTab)? _later;

  /// The tab showing, where it is one of this host's.
  OpenAgentTab? get _tab {
    final tab = widget.sessions.activeAgent;
    return tab?.hostId == widget.host.id ? tab : null;
  }

  @override
  void initState() {
    super.initState();
    widget.sessions.addListener(_follow);
    // Whoever opened the tab may have said more than which agent it is.
    if (widget.focus.value == null) {
      _follow();
    } else if (_tab case final tab?) {
      _shown = _key(tab);
    }
  }

  @override
  void dispose() {
    widget.sessions.removeListener(_follow);
    // The next card of this host starts from what its own tab asks.
    widget.focus.value = null;
    super.dispose();
  }

  void _follow() {
    final tab = _tab;
    // An empty id is a tab still waiting for the view to name its agent.
    if (tab == null || tab.agentTabId.isEmpty) return;
    final arrived = tab.takeArrived();
    if (_shown == _key(tab)) return;
    // The view is on this agent already: showing a sub-agent of it, or going
    // back from one, is no reason to start it. A tab just moved here is told,
    // as the view has to hear that nothing is to be started.
    final there =
        _later == null &&
        _shown?.$1 == tab.workspaceId &&
        _shown?.$2 == tab.agentTabId;
    _shown = _key(tab);
    _later = null;
    if (there && !arrived) return;
    widget.focus.value = AgentFocus(
      workspace: tab.workspaceId,
      tab: tab.agentTabId,
      wake: !arrived,
    );
  }

  void _onShowAgent(String workspaceId, AgentTab agent) {
    final tab = _tab;
    // Out of sight nothing is pulled to the front; the tab says its own
    // agent again when it next shows.
    if (tab == null) {
      _shown = null;
      return;
    }
    // Its tab now would pull the card over the mode screen.
    if (!TickerMode.getValuesNotifier(context).value.enabled) {
      _later = (workspaceId, agent);
      return;
    }
    // The view is on the agent of the tab showing, or on one of its sub-agents.
    if (tab.workspaceId == workspaceId && tab.agentTabId == agent.id) {
      _shown = _key(tab);
      return;
    }
    _shown = (workspaceId, agent.id, null);
    widget.sessions.openAgent(
      widget.host,
      workspaceId: workspaceId,
      agentTabId: agent.id,
      title: agent.name,
    );
    if (tab.agentTabId.isEmpty) widget.sessions.closeAgent(tab);
  }

  void _onAgentRemoved(String workspaceId, String tabId) {
    for (final tab in widget.sessions.agentTabs) {
      if (tab.hostId == widget.host.id &&
          tab.workspaceId == workspaceId &&
          tab.agentTabId == tabId) {
        widget.sessions.closeAgent(tab);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Off in a hidden page of the tabs' stack, and under a mode screen.
    final active = TickerMode.valuesOf(context).enabled;
    if (_later case (final workspaceId, final agent) when active) {
      _later = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onShowAgent(workspaceId, agent);
      });
    }
    final open = [
      for (final t in widget.sessions.agentTabs)
        if (t.hostId == widget.host.id && t.showsSubAgent) t,
    ];
    final openTabs = {
      for (final t in widget.sessions.agentTabs)
        if (t.hostId == widget.host.id && t.agentTabId.isNotEmpty)
          '${t.workspaceId}/${t.agentTabId}',
    };
    if (_tab case final tab?) _sub = tab.showsSubAgent ? tab : null;
    if (!open.contains(_sub)) _sub = null;
    return widget.builder(
      context,
      active,
      (open: open, shown: _sub),
      openTabs,
      _onShowAgent,
      _onAgentRemoved,
    );
  }
}
