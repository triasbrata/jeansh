import 'package:flutter/material.dart';

import '../agent/agent_focus.dart';
import '../agent/workspace.dart' show AgentTab;
import '../models/host_profile.dart';
import '../session/session_manager.dart';

/// The one page behind a host's agent tabs: it keeps the workspace view and
/// the tabs on the same agent. A tab picked is told to the view through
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
    void Function(String workspaceId, AgentTab tab) onShowAgent,
    void Function(String workspaceId, String tabId) onAgentRemoved,
  )
  builder;

  @override
  State<AgentCard> createState() => _AgentCardState();
}

class _AgentCardState extends State<AgentCard> {
  /// The agent the view was last on, as far as the tabs know.
  (String, String)? _shown;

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
      _shown = (tab.workspaceId, tab.agentTabId);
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
    if (_shown == (tab.workspaceId, tab.agentTabId)) return;
    _shown = (tab.workspaceId, tab.agentTabId);
    _later = null;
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
    _shown = (workspaceId, agent.id);
    if (tab.workspaceId == workspaceId && tab.agentTabId == agent.id) return;
    widget.sessions.openAgent(
      widget.host,
      workspaceId: workspaceId,
      agentTabId: agent.id,
      title: agent.name,
    );
    if (tab.agentTabId.isEmpty) widget.sessions.closeAgent(tab);
  }

  void _onAgentRemoved(String workspaceId, String tabId) {
    final gone = widget.sessions.agentTabs
        .where(
          (t) =>
              t.hostId == widget.host.id &&
              t.workspaceId == workspaceId &&
              t.agentTabId == tabId,
        )
        .firstOrNull;
    if (gone != null) widget.sessions.closeAgent(gone);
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
    return widget.builder(context, active, _onShowAgent, _onAgentRemoved);
  }
}
