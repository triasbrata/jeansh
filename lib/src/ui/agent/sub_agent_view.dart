import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_background.dart';
import '../../agent/agent_chat.dart';
import '../../agent/agent_working.dart';
import '../../chat/claude_chat.dart';
import '../chat_page.dart' show drawAgentEntry;
import '../copy_on_select.dart';
import '../tui.dart';
import 'agent_composer.dart' show agentColumnWidth;

/// `41s`, `1m12s`, `1h02m`: how long something ran.
String shortSpan(Duration d) {
  if (d.inMinutes < 1) return '${d.inSeconds}s';
  String two(int n) => '$n'.padLeft(2, '0');
  if (d.inHours < 1) return '${d.inMinutes}m${two(d.inSeconds % 60)}s';
  return '${d.inHours}h${two(d.inMinutes % 60)}m';
}

/// The task of the sub-agent [id], its Agent call's id or its task's own.
BackgroundTask? subTaskOf(AgentChat chat, String id) {
  for (final t in chat.backgroundTasks) {
    if (t.toolUseId == id || t.taskId == id) return t;
  }
  return null;
}

/// The type of the sub-agent [id], as `Explore`.
String subNameOf(AgentChat chat, String id) {
  final run = chat.subAgentRun(id);
  if (run != null) return run.type;
  final type = subTaskOf(chat, id)?.subagentType;
  return type != null && type.isNotEmpty ? type : 'agent';
}

SubAgentState _stateOf(AgentChat chat, String id) {
  final run = chat.subAgentRun(id);
  return run?.state ?? subAgentState(subTaskOf(chat, id), null);
}

/// `done · 9 tools · 1m12s`, with [lead] in place of the state.
String subSummary(AgentChat chat, String id, {String? lead}) {
  final task = subTaskOf(chat, id);
  final tools = chat.subAgentRun(id)?.toolCount ?? task?.toolCount ?? 0;
  final span = task?.elapsed(DateTime.now());
  return [
    lead ?? _stateOf(chat, id).name,
    '$tools ${tools == 1 ? 'tool' : 'tools'}',
    if (span != null) shortSpan(span),
  ].join(' · ');
}

/// A sub-agent's own conversation, read only and live: what it was asked, what
/// it said and the tools it ran. There is nothing to type into.
class SubAgentView extends StatefulWidget {
  const SubAgentView({
    super.key,
    required this.chat,
    required this.id,
    required this.onTapLink,
    required this.onOpenSub,
    this.footer = false,
  });

  final AgentChat chat;
  final String id;
  final void Function(String text, String? href, String title) onTapLink;

  /// Opens one of the sub-agents this one started.
  final void Function(String id) onOpenSub;

  /// `Read-only · 6 tools · 41s` under it, where no header says so.
  final bool footer;

  @override
  State<SubAgentView> createState() => _SubAgentViewState();
}

class _SubAgentViewState extends State<SubAgentView> {
  final _scroll = ScrollController();
  Timer? _tick;
  int _drawn = 0;

  @override
  void initState() {
    super.initState();
    widget.chat.addListener(_changed);
    _load();
    _keepTime();
  }

  @override
  void didUpdateWidget(SubAgentView old) {
    super.didUpdateWidget(old);
    if (old.chat != widget.chat) {
      old.chat.removeListener(_changed);
      widget.chat.addListener(_changed);
    }
    if (old.chat != widget.chat || old.id != widget.id) _load();
  }

  @override
  void dispose() {
    _tick?.cancel();
    widget.chat.removeListener(_changed);
    _scroll.dispose();
    super.dispose();
  }

  /// What the relay's log no longer holds comes from the sub-agent's own
  /// transcript on the host.
  void _load() {
    final chat = widget.chat;
    final id = widget.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(chat.loadSubAgentHistory(id));
    });
  }

  /// The running time counts while it runs.
  void _keepTime() {
    final running = _stateOf(widget.chat, widget.id) == SubAgentState.running;
    if (!running) {
      _tick?.cancel();
      _tick = null;
    } else {
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  void _changed() {
    if (!mounted) return;
    final n = widget.chat.subAgentRun(widget.id)?.entries.length ?? 0;
    final following =
        !_scroll.hasClients ||
        _scroll.position.maxScrollExtent - _scroll.position.pixels <= 2;
    final grew = n != _drawn;
    _drawn = n;
    _keepTime();
    setState(() {});
    // Followed while the reader is at the end, left where they put it
    // otherwise.
    if (grew && following) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final run = widget.chat.subAgentRun(widget.id);
    final prompt = run?.call?.input['prompt'];
    final entries = run?.entries ?? const <ChatEntry>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CopyOnSelect(
            child: SelectionArea(
              child: ListView(
                key: const ValueKey('sub-view'),
                controller: _scroll,
                padding: const EdgeInsets.all(12),
                children: [
                  if (prompt is String && prompt.trim().isNotEmpty)
                    Container(
                      key: const ValueKey('sub-prompt'),
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        border: Border.all(color: p.border),
                      ),
                      child: TuiText(stripControls(prompt.trim()), size: 12),
                    ),
                  if (entries.isEmpty)
                    const TuiText(
                      'Nothing yet.',
                      size: 11,
                      tone: TuiTextTone.dim,
                    ),
                  for (final e in entries) ...[
                    drawAgentEntry(e, onTapLink: widget.onTapLink),
                    if (e is ChatToolRun && e.isSubAgentCall)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TuiButton(
                          key: ValueKey('sub-open-${e.id}'),
                          label: 'Open sub-agent',
                          variant: TuiButtonVariant.secondary,
                          logName: 'Agent open nested sub-agent',
                          onPressed: () => widget.onOpenSub(e.id),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (widget.footer)
          Container(
            key: const ValueKey('sub-footer'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: p.border)),
            ),
            child: TuiText(
              subSummary(widget.chat, widget.id, lead: 'Read-only'),
              size: 11,
              tone: TuiTextTone.muted,
            ),
          ),
      ],
    );
  }
}

/// A sub-agent in a tab of its own: where it is under its agent, how it
/// stands, and its conversation. A tab of the window's strip has no [onClose],
/// its chip closing it: the board's one bar, with Stop while it can be.
class SubAgentTabView extends StatelessWidget {
  const SubAgentTabView({
    super.key,
    required this.chat,
    required this.agent,
    required this.chain,
    required this.onAgent,
    required this.onLevel,
    this.onClose,
    this.onStop,
    required this.onTapLink,
    required this.onOpenSub,
  });

  final AgentChat chat;

  /// The agent's name, the first crumb.
  final String agent;

  /// The sub-agents from the agent's own down to the one shown.
  final List<String> chain;

  /// Back to the agent's conversation.
  final VoidCallback onAgent;

  /// Back to the sub-agent at this place in [chain].
  final void Function(int index) onLevel;
  final VoidCallback? onClose;

  /// Asks for one of the agent's own sub-agents to be stopped; a nested one
  /// has no Stop, as in the panel.
  final void Function(PanelSubAgent sub)? onStop;
  final void Function(String text, String? href, String title) onTapLink;
  final void Function(String id) onOpenSub;

  Widget _stop() => ListenableBuilder(
    listenable: chat,
    builder: (context, _) {
      final sub = panelSubAgents(chat)
          .where(
            (s) =>
                s.id == chain.last &&
                s.state == SubAgentState.running &&
                s.taskId != null &&
                !s.stopping,
          )
          .firstOrNull;
      if (sub == null) return const SizedBox.shrink();
      return TuiButton(
        key: const ValueKey('sub-tab-stop'),
        label: 'Stop',
        variant: TuiButtonVariant.secondary,
        logName: 'Agent stop sub-agent',
        onPressed: () => onStop!(sub),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final card = onClose == null;
    Widget crumb(String key, String name, VoidCallback? onTap) => InkWell(
      key: ValueKey(key),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: TuiText(
          name,
          size: 12,
          bold: onTap == null,
          tone: onTap == null ? TuiTextTone.normal : TuiTextTone.muted,
        ),
      ),
    );
    return ColoredBox(
      color: p.bg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: EdgeInsets.fromLTRB(card ? 22 : 12, 4, card ? 8 : 4, 4),
            constraints: const BoxConstraints(minHeight: 40),
            decoration: BoxDecoration(
              color: card ? p.sidebar : null,
              border: Border(bottom: BorderSide(color: p.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final parts = [
                        Wrap(
                          key: const ValueKey('sub-crumbs'),
                          spacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            crumb('sub-crumb-agent', agent, onAgent),
                            for (final (i, id) in chain.indexed) ...[
                              const TuiText('›', tone: TuiTextTone.dim),
                              crumb(
                                'sub-crumb-$i',
                                subNameOf(chat, id),
                                i == chain.length - 1 ? null : () => onLevel(i),
                              ),
                            ],
                          ],
                        ),
                        // Its own listener keeps it counting with the view
                        // below.
                        _SubStatus(chat: chat, id: chain.last),
                      ];
                      return card
                          ? Wrap(
                              spacing: 14,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: parts,
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: parts,
                            );
                    },
                  ),
                ),
                if (onStop != null) _stop(),
                if (onClose != null)
                  IconButton(
                    key: const ValueKey('sub-close'),
                    tooltip: 'Close sub-agent',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: onClose,
                  ),
              ],
            ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: card ? agentColumnWidth : double.infinity,
                ),
                child: SubAgentView(
                  key: ValueKey('sub-of-${chain.last}'),
                  chat: chat,
                  id: chain.last,
                  onTapLink: onTapLink,
                  onOpenSub: onOpenSub,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SubStatus extends StatefulWidget {
  const _SubStatus({required this.chat, required this.id});
  final AgentChat chat;
  final String id;

  @override
  State<_SubStatus> createState() => _SubStatusState();
}

class _SubStatusState extends State<_SubStatus> {
  late final Timer _tick = Timer.periodic(const Duration(seconds: 1), (_) {
    if (mounted && _stateOf(widget.chat, widget.id) == SubAgentState.running) {
      setState(() {});
    }
  });

  @override
  void initState() {
    super.initState();
    _tick;
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final run = widget.chat.subAgentRun(widget.id);
    final state = _stateOf(widget.chat, widget.id);
    final stopping =
        state == SubAgentState.running &&
        (subTaskOf(widget.chat, widget.id)?.stopping ?? false);
    final error = state == SubAgentState.failed ? run?.call?.result : null;
    return TuiText(
      [
        subSummary(widget.chat, widget.id, lead: stopping ? 'stopping…' : null),
        // Why it failed, as its call answered.
        ?error?.trim().split('\n').first,
      ].join(' · '),
      key: const ValueKey('sub-status'),
      size: 11,
      tone: TuiTextTone.muted,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}
