import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_background.dart' show BackgroundTask;
import '../../agent/agent_chat.dart' show AgentChat;
import '../../agent/workspace.dart' show AgentBackend;
import '../tui.dart';

/// User choice from the in-process subagent hands-off popup (#1424).
enum AgentSwitchChoice { drain, harvest, cancel }

/// Shows the hands-off popup when switching a tab's backend while in-process
/// subagents are still running (#1424).
///
/// When [chat] is provided, choosing drain keeps the dialog open to display the
/// live bounded 45s `draining_for_switch` countdown and closes automatically
/// once the switch finishes.
Future<AgentSwitchChoice?> showAgentSwitchDialog(
  BuildContext context, {
  required String fromBackend,
  required String toBackend,
  required List<BackgroundTask> runningSubAgents,
  required bool limitWaiting,
  String? limitReason,
  AgentChat? chat,
  int timeoutSeconds = 45,
}) => showDialog<AgentSwitchChoice>(
  context: context,
  barrierDismissible: false,
  builder: (ctx) => AgentSwitchDialog(
    fromBackend: fromBackend,
    toBackend: toBackend,
    runningSubAgents: runningSubAgents,
    limitWaiting: limitWaiting,
    limitReason: limitReason,
    chat: chat,
    timeoutSeconds: timeoutSeconds,
  ),
);

/// Guided hands-off dialog shown before switching engines with active
/// in-process subagents (#1424). Built exclusively from shared `Tui*`
/// components with zero raw styling.
class AgentSwitchDialog extends StatefulWidget {
  const AgentSwitchDialog({
    super.key,
    required this.fromBackend,
    required this.toBackend,
    required this.runningSubAgents,
    required this.limitWaiting,
    this.limitReason,
    this.draining = false,
    this.drainDeadline,
    this.timeoutSeconds = 45,
    this.chat,
    this.onDrain,
    this.onHarvest,
    this.onCancel,
  });

  final String fromBackend;
  final String toBackend;
  final List<BackgroundTask> runningSubAgents;
  final bool limitWaiting;
  final String? limitReason;
  final bool draining;
  final DateTime? drainDeadline;
  final int timeoutSeconds;
  final AgentChat? chat;
  final VoidCallback? onDrain;
  final VoidCallback? onHarvest;
  final VoidCallback? onCancel;

  static const drainLabel = 'Ask subagents to wrap up & hand over, then switch';
  static const harvestLabel = 'Switch now with zero-token harvest';

  @override
  State<AgentSwitchDialog> createState() => _AgentSwitchDialogState();
}

class _AgentSwitchDialogState extends State<AgentSwitchDialog> {
  Timer? _ticker;
  bool _requestedDrain = false;
  bool _closed = false;

  bool get _isDraining =>
      widget.draining ||
      _requestedDrain ||
      (widget.chat?.drainingForSwitch ?? false);

  DateTime? get _deadline =>
      widget.drainDeadline ?? widget.chat?.switchDrainDeadline;

  int get _timeoutSeconds {
    final chatSec = widget.chat?.switchDrainTimeoutSeconds;
    if (chatSec != null && chatSec > 0 && widget.chat!.drainingForSwitch) {
      return chatSec;
    }
    return widget.timeoutSeconds > 0 ? widget.timeoutSeconds : 45;
  }

  int get _remainingSeconds {
    final deadline = _deadline;
    if (deadline == null) return _timeoutSeconds;
    final ms = deadline.difference(DateTime.now()).inMilliseconds;
    if (ms <= 0) return 0;
    final sec = (ms + 999) ~/ 1000;
    return sec > _timeoutSeconds ? _timeoutSeconds : sec;
  }

  @override
  void initState() {
    super.initState();
    widget.chat?.addListener(_onChatChanged);
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant AgentSwitchDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chat != widget.chat) {
      oldWidget.chat?.removeListener(_onChatChanged);
      widget.chat?.addListener(_onChatChanged);
    }
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    widget.chat?.removeListener(_onChatChanged);
    super.dispose();
  }

  void _syncTicker() {
    if (_isDraining && _ticker == null) {
      _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (!mounted) return;
        setState(() {});
      });
    } else if (!_isDraining && _ticker != null) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  void _onChatChanged() {
    final chat = widget.chat;
    if (!mounted || chat == null) return;
    if (_requestedDrain &&
        !chat.switchingBackend &&
        !chat.drainingForSwitch &&
        !_closed) {
      _closed = true;
      Navigator.pop(context, AgentSwitchChoice.drain);
      return;
    }
    setState(_syncTicker);
  }

  void _handleDrain() {
    if (widget.limitWaiting) return;
    if (widget.onDrain != null) {
      widget.onDrain!();
      return;
    }
    final chat = widget.chat;
    if (chat != null) {
      setState(() {
        _requestedDrain = true;
        _syncTicker();
      });
      unawaited(chat.switchBackend(widget.toBackend, mode: 'drain'));
      return;
    }
    Navigator.pop(context, AgentSwitchChoice.drain);
  }

  void _handleHarvest() {
    if (widget.onHarvest != null) {
      widget.onHarvest!();
      return;
    }
    final chat = widget.chat;
    if (chat != null) {
      unawaited(chat.switchBackend(widget.toBackend, mode: 'harvest'));
      if (!_closed) {
        _closed = true;
        Navigator.pop(context, AgentSwitchChoice.harvest);
      }
      return;
    }
    Navigator.pop(context, AgentSwitchChoice.harvest);
  }

  void _handleCancel() {
    if (widget.onCancel != null) {
      widget.onCancel!();
      return;
    }
    if (!_closed) {
      _closed = true;
      Navigator.pop(context, AgentSwitchChoice.cancel);
    }
  }

  String _subAgentTitle(BackgroundTask t) {
    final desc = t.description.trim();
    if (desc.isNotEmpty) return desc;
    final name = t.name.trim();
    if (name.isNotEmpty) return name;
    return t.taskId;
  }

  @override
  Widget build(BuildContext context) {
    final fromLabel = AgentBackend.label(
      AgentBackend.normalize(widget.fromBackend),
    );
    final toLabel = AgentBackend.label(
      AgentBackend.normalize(widget.toBackend),
    );
    final draining = _isDraining;
    final count = widget.runningSubAgents.length;
    final remaining = _remainingSeconds;
    final total = _timeoutSeconds;
    final progress = total > 0 ? (total - remaining) / total : 0.0;

    return TuiDialog(
      title: draining
          ? 'Draining subagents for switch'
          : 'Switch backend ($fromLabel → $toLabel)',
      maxWidth: 540,
      actions: [
        TuiButton(
          key: const ValueKey('switch-cancel-option'),
          label: draining ? 'Hide' : 'Cancel',
          variant: TuiButtonVariant.secondary,
          onPressed: _handleCancel,
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TuiText(
            draining
                ? 'Waiting for active in-process subagents to wrap up and commit hand-backs to ledger.jsonl before switching to $toLabel.'
                : '$count active in-process ${count == 1 ? 'subagent is' : 'subagents are'} still running on $fromLabel. Choose how to hand over before switching to $toLabel:',
            size: 12,
            tone: TuiTextTone.muted,
          ),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              child: TuiBox(
                title: 'Active in-process subagents ($count)',
                expanded: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (
                      var i = 0;
                      i < widget.runningSubAgents.length;
                      i++
                    ) ...[
                      if (i > 0) const SizedBox(height: 8),
                      _SubAgentRow(
                        title: _subAgentTitle(widget.runningSubAgents[i]),
                        type: widget.runningSubAgents[i].subagentType,
                        id: widget.runningSubAgents[i].taskId,
                        draining: draining,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (draining) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const TuiBadge(
                  label: 'draining_for_switch',
                  tone: TuiTextTone.yellow,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TuiText(
                    '${remaining}s remaining before automatic zero-token harvest',
                    key: const ValueKey('switch-drain-countdown'),
                    size: 12,
                    tone: TuiTextTone.yellow,
                    bold: true,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TuiProgressBar(value: progress.clamp(0.0, 1.0), height: 4),
            const SizedBox(height: 8),
            const TuiSpinner(
              label: 'Committing subagent hand-backs to ledger.jsonl…',
              size: 14,
            ),
          ] else if (widget.limitWaiting) ...[
            const SizedBox(height: 12),
            TuiBox(
              title: 'Rate limit active',
              expanded: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const TuiBadge(
                        label: 'LLM wrap-up disabled',
                        tone: TuiTextTone.red,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TuiText(
                    widget.limitReason != null &&
                            widget.limitReason!.trim().isNotEmpty
                        ? '${widget.limitReason!.trim()} Using zero-token harvest of saved subagent logs by default.'
                        : '$fromLabel has hit its usage limit, so LLM wrap-up is unavailable. Zero-token harvest reads saved subagent logs directly without spending quota.',
                    key: const ValueKey('switch-limit-reason'),
                    size: 12,
                    tone: TuiTextTone.muted,
                  ),
                ],
              ),
            ),
          ],
          if (!draining) ...[
            const SizedBox(height: 12),
            TuiButton(
              key: const ValueKey('switch-drain-option'),
              label: AgentSwitchDialog.drainLabel,
              variant: widget.limitWaiting
                  ? TuiButtonVariant.secondary
                  : TuiButtonVariant.primary,
              focusable: !widget.limitWaiting,
              autofocus: !widget.limitWaiting,
              onPressed: widget.limitWaiting ? null : _handleDrain,
            ),
            const SizedBox(height: 8),
            TuiButton(
              key: const ValueKey('switch-harvest-option'),
              label: AgentSwitchDialog.harvestLabel,
              variant: widget.limitWaiting
                  ? TuiButtonVariant.primary
                  : TuiButtonVariant.secondary,
              focusable: widget.limitWaiting,
              autofocus: widget.limitWaiting,
              onPressed: _handleHarvest,
            ),
          ] else ...[
            const SizedBox(height: 12),
            TuiButton(
              key: const ValueKey('switch-harvest-option'),
              label: AgentSwitchDialog.harvestLabel,
              variant: TuiButtonVariant.secondary,
              onPressed: _handleHarvest,
            ),
          ],
        ],
      ),
    );
  }
}

class _SubAgentRow extends StatelessWidget {
  const _SubAgentRow({
    required this.title,
    required this.id,
    required this.draining,
    this.type,
  });

  final String title;
  final String id;
  final bool draining;
  final String? type;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Expanded(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TuiText(title, size: 12, bold: true),
            if (id.isNotEmpty && id != title)
              TuiText(id, size: 11, tone: TuiTextTone.dim),
          ],
        ),
      ),
      if (type != null && type!.isNotEmpty) ...[
        const SizedBox(width: 6),
        TuiBadge(label: type!, tone: TuiTextTone.muted),
      ],
      const SizedBox(width: 6),
      TuiBadge(
        label: draining ? 'draining' : 'running',
        tone: draining ? TuiTextTone.yellow : TuiTextTone.accent,
      ),
    ],
  );
}
