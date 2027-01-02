/// Cross-backend Worker Bus UI controls, pause banner, peer audit chrome, and
/// Deliver / Deny approval cards (#1416, #1557). Built exclusively from shared
/// `Tui*` components with zero raw styling.
library;

import 'package:flutter/material.dart';

import '../../agent/message_time.dart';
import '../../chat/claude_chat.dart' show ChatBusAsk, ChatBusMessage;
import '../tui.dart';

/// Default Wren banner text when the autonomous-turn circuit breaker or user
/// pauses bus exchanges.
const busPausedBannerText = 'Agent exchange paused — Resume?';

/// One-click **`Pause Bus`** / **`Resume Bus`** and **`Stop All Workers`**
/// kill-switch controls for the Peers view and Agent right panel.
class AgentBusControls extends StatelessWidget {
  const AgentBusControls({
    super.key,
    required this.paused,
    this.pendingGates = 0,
    this.pauseReason,
    this.onPause,
    this.onResume,
    this.onStopAllWorkers,
  });

  final bool paused;
  final int pendingGates;
  final String? pauseReason;
  final VoidCallback? onPause;
  final VoidCallback? onResume;
  final VoidCallback? onStopAllWorkers;

  @override
  Widget build(BuildContext context) {
    final reason = pauseReason?.trim() ?? '';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: TuiBox(
        key: const ValueKey('agent-bus-controls'),
        title: 'Worker Bus',
        expanded: false,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TuiBadge(
                  key: const ValueKey('bus-status-badge'),
                  label: paused ? 'Paused' : 'Active',
                  tone: paused ? TuiTextTone.yellow : TuiTextTone.green,
                ),
                if (pendingGates > 0)
                  TuiBadge(
                    key: const ValueKey('bus-held-badge'),
                    label: '$pendingGates held',
                    tone: TuiTextTone.yellow,
                  ),
                if (paused)
                  TuiButton(
                    key: const ValueKey('bus-resume-button'),
                    label: 'Resume Bus',
                    variant: TuiButtonVariant.primary,
                    size: TuiButtonSize.small,
                    focusable: true,
                    logName: 'Worker bus resume',
                    onPressed: onResume,
                  )
                else
                  TuiButton(
                    key: const ValueKey('bus-pause-button'),
                    label: 'Pause Bus',
                    variant: TuiButtonVariant.secondary,
                    size: TuiButtonSize.small,
                    focusable: true,
                    logName: 'Worker bus pause',
                    onPressed: onPause,
                  ),
                TuiButton(
                  key: const ValueKey('bus-stop-all-button'),
                  label: 'Stop All Workers',
                  variant: TuiButtonVariant.danger,
                  size: TuiButtonSize.small,
                  focusable: true,
                  logName: 'Worker bus stop all workers',
                  onPressed: onStopAllWorkers,
                ),
              ],
            ),
            if (paused && reason.isNotEmpty) ...[
              const SizedBox(height: 6),
              TuiText(
                reason,
                size: 11,
                tone: TuiTextTone.muted,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Banner shown when the autonomous-turn circuit breaker or the user has paused
/// agent-to-agent exchanges on the bus.
class AgentBusPauseBanner extends StatelessWidget {
  const AgentBusPauseBanner({
    super.key,
    this.banner = busPausedBannerText,
    this.reason,
    this.onResume,
    this.onStopAllWorkers,
  });

  final String banner;
  final String? reason;
  final VoidCallback? onResume;
  final VoidCallback? onStopAllWorkers;

  @override
  Widget build(BuildContext context) {
    final text = banner.trim().isEmpty ? busPausedBannerText : banner.trim();
    final why = reason?.trim() ?? '';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: TuiAskFrame(
        key: const ValueKey('agent-bus-pause-banner'),
        waiting: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const TuiBadge(label: 'BUS PAUSED', tone: TuiTextTone.yellow),
                Semantics(
                  liveRegion: true,
                  child: TuiText(text, bold: true, tone: TuiTextTone.yellow),
                ),
              ],
            ),
            if (why.isNotEmpty) ...[
              const SizedBox(height: 4),
              TuiText(why, size: 12, tone: TuiTextTone.muted),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                TuiButton(
                  key: const ValueKey('bus-banner-resume'),
                  label: 'Resume',
                  variant: TuiButtonVariant.primary,
                  size: TuiButtonSize.small,
                  focusable: true,
                  logName: 'Worker bus banner resume',
                  onPressed: onResume,
                ),
                if (onStopAllWorkers != null)
                  TuiButton(
                    key: const ValueKey('bus-banner-stop-all'),
                    label: 'Stop All Workers',
                    variant: TuiButtonVariant.danger,
                    size: TuiButtonSize.small,
                    focusable: true,
                    logName: 'Worker bus banner stop all workers',
                    onPressed: onStopAllWorkers,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Distinct peer audit chrome for `relay:bus_message` entries. Peer traffic is
/// NEVER rendered as a human chat bubble.
class AgentBusMessageCard extends StatelessWidget {
  const AgentBusMessageCard({super.key, required this.message, this.onTapPeer});

  final ChatBusMessage message;
  final VoidCallback? onTapPeer;

  @override
  Widget build(BuildContext context) {
    final who = message.fromName.isNotEmpty
        ? message.fromName
        : message.fromTab;
    final dirLabel = message.incoming ? 'FROM PEER' : 'TO PEER';
    final backend = message.fromBackend.isEmpty
        ? 'peer'
        : message.fromBackend.toUpperCase();
    final at = message.at;
    final meta = [
      who,
      if (message.fromMode.isNotEmpty) message.fromMode,
      if (at != null) shortWhen(at, messageNow()),
    ].join(' · ');

    return Padding(
      key: ValueKey('bus-message-${message.msgId}'),
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
      child: TuiBox(
        title: '$dirLabel · $backend',
        expanded: false,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TuiBadge(
                  label: message.incoming ? 'PEER IN' : 'PEER OUT',
                  tone: TuiTextTone.muted,
                ),
                TuiBadge(label: backend, tone: TuiTextTone.muted),
                if (message.tainted)
                  const TuiBadge(label: 'TAINTED', tone: TuiTextTone.yellow),
                if (onTapPeer != null)
                  TuiButton(
                    label: meta,
                    variant: TuiButtonVariant.link,
                    size: TuiButtonSize.small,
                    focusable: true,
                    logName: 'Open bus peer',
                    onPressed: onTapPeer,
                  )
                else
                  TuiText(meta, size: 11, tone: TuiTextTone.muted),
              ],
            ),
            if (message.preview.isNotEmpty) ...[
              const SizedBox(height: 6),
              TuiText(message.preview, size: 12),
            ],
            const SizedBox(height: 4),
            const TuiText(
              'Untrusted peer message (audit record)',
              size: 10,
              tone: TuiTextTone.dim,
            ),
          ],
        ),
      ),
    );
  }
}

/// Human-only Deliver / Deny approval gate card for `relay:bus_ask`.
class AgentBusAskCard extends StatelessWidget {
  const AgentBusAskCard({
    super.key,
    required this.ask,
    this.onDeliver,
    this.onDeny,
  });

  final ChatBusAsk ask;
  final VoidCallback? onDeliver;
  final VoidCallback? onDeny;

  @override
  Widget build(BuildContext context) {
    final who = ask.fromName.isNotEmpty ? ask.fromName : ask.fromTab;
    final fromLabel =
        '$who (${ask.fromBackend.isEmpty ? 'peer' : ask.fromBackend} · ${ask.fromMode})';
    final toLabel =
        '${ask.toTab} (${ask.toBackend.isEmpty ? 'peer' : ask.toBackend} · ${ask.toMode})';

    return Padding(
      key: ValueKey('bus-ask-${ask.requestId}'),
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
      child: TuiAskFrame(
        waiting: !ask.answered,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TuiBadge(
                  label: ask.answered
                      ? (ask.delivered == true ? 'DELIVERED' : 'DENIED')
                      : 'PEER GATE',
                  tone: ask.answered
                      ? (ask.delivered == true
                            ? TuiTextTone.green
                            : TuiTextTone.red)
                      : TuiTextTone.yellow,
                ),
                if (ask.tainted)
                  const TuiBadge(label: 'TAINTED', tone: TuiTextTone.red),
                TuiText('$fromLabel → $toLabel', size: 12, bold: true),
              ],
            ),
            if (ask.reason.isNotEmpty) ...[
              const SizedBox(height: 6),
              TuiText(ask.reason, size: 12, tone: TuiTextTone.muted),
            ],
            if (ask.preview.isNotEmpty) ...[
              const SizedBox(height: 6),
              TuiBox(
                expanded: false,
                padding: const EdgeInsets.all(8),
                child: TuiText(ask.preview, size: 12),
              ),
            ],
            if (!ask.answered) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  TuiButton(
                    key: ValueKey('bus-ask-deliver-${ask.msgId}'),
                    label: 'Deliver',
                    variant: TuiButtonVariant.primary,
                    size: TuiButtonSize.small,
                    focusable: true,
                    logName: 'Deliver held peer message',
                    onPressed: onDeliver,
                  ),
                  TuiButton(
                    key: ValueKey('bus-ask-deny-${ask.msgId}'),
                    label: 'Deny',
                    variant: TuiButtonVariant.danger,
                    size: TuiButtonSize.small,
                    focusable: true,
                    logName: 'Deny held peer message',
                    onPressed: onDeny,
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
