import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_chat.dart';
import '../../agent/agent_cli.dart' show AgentCliException;
import '../../agent/agent_import.dart' show BringCheck, BringState;
import '../../agent/agent_peers.dart';
import '../../agent/message_time.dart';
import '../../chat/claude_chat.dart' show ChatBusMessage;
import '../copy_on_select.dart';
import '../tui.dart';
import 'agent_bus_controls.dart';
import 'agent_composer.dart' show agentColumnWidth;

/// What an agent and a session that Wren does not run said to each other,
/// oldest first and shown at the newest, each message whole. Read only: there
/// is no box to write in. Back, or Esc, goes to the conversation it took the
/// place of.
class PeerView extends StatefulWidget {
  const PeerView({
    super.key,
    required this.chat,
    required this.name,
    required this.load,
    required this.onBack,
    required this.onAgent,
    required this.outside,
    required this.onShow,
    required this.onTapLink,
    this.check,
    this.onBring,
  });

  /// The agent's conversation, whose word of a new message reads them again.
  final AgentChat chat;

  /// The session's name, as its row has it.
  final String name;

  /// Reads the messages from the host.
  final Future<PeerMessages> Function() load;
  final VoidCallback onBack;

  /// Goes to the agent's conversation, where it waits for an answer.
  final VoidCallback onAgent;

  /// Whether the session is known not to be one of Wren's.
  final bool outside;

  /// Goes to where the conversation shows the message of a transcript line.
  final void Function(String uuid) onShow;
  final void Function(String text, String? href, String title) onTapLink;

  /// Whether the session can be brought into Wren (#1147), and doing it;
  /// null where that is not offered.
  final Future<BringCheck> Function()? check;
  final Future<void> Function(ValueChanged<bool> working)? onBring;

  @override
  State<PeerView> createState() => _PeerViewState();
}

class _PeerViewState extends State<PeerView> {
  final _focus = FocusNode(debugLabel: 'session messages', skipTraversal: true);
  PeerMessages? _messages;
  String? _error;

  /// The list of sessions there was when the messages were last asked for.
  List<AgentPeer>? _askedFor;
  bool _loading = false;

  /// What the host said of bringing the session in, or why it said nothing.
  BringCheck? _can;
  String? _cannot;

  /// Asking or bringing in; [_working] once the takeover itself runs.
  bool _asking = false;
  bool _working = false;

  /// Whether the agent waits for an answer, which this view hides.
  late bool _waits = widget.chat.waitsForAnswer;
  late bool _busPaused = widget.chat.busPaused;
  late int _pendingBusAsks = widget.chat.pendingBusAsks;

  @override
  void initState() {
    super.initState();
    widget.chat.addListener(_changed);
    unawaited(_load());
    unawaited(_look());
    // Esc is heard here once the conversation under this gave up the keys.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(PeerView old) {
    super.didUpdateWidget(old);
    if (old.chat != widget.chat) {
      old.chat.removeListener(_changed);
      widget.chat.addListener(_changed);
      _waits = widget.chat.waitsForAnswer;
      _busPaused = widget.chat.busPaused;
      _pendingBusAsks = widget.chat.pendingBusAsks;
    }
  }

  @override
  void dispose() {
    widget.chat.removeListener(_changed);
    _focus.dispose();
    super.dispose();
  }

  /// The agent's own events say when there is something new: no timer.
  void _changed() {
    final waits = widget.chat.waitsForAnswer;
    final paused = widget.chat.busPaused;
    final pending = widget.chat.pendingBusAsks;
    if (waits != _waits || paused != _busPaused || pending != _pendingBusAsks) {
      setState(() {
        _waits = waits;
        _busPaused = paused;
        _pendingBusAsks = pending;
      });
    }
    if (!identical(widget.chat.peers, _askedFor)) unawaited(_load());
  }

  Future<void> _load() async {
    // One read at a time; what came meanwhile is read when it ends.
    if (_loading) return;
    _loading = true;
    final asked = _askedFor = widget.chat.peers;
    try {
      final messages = await widget.load();
      if (!mounted) return;
      setState(() {
        _messages = messages;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error =
            e is AgentCliException && e.code == AgentCliException.helperTooOld
            ? 'The helper on the host is older, and cannot read these '
                  'messages.'
            : 'Not read: $e';
      });
    } finally {
      _loading = false;
    }
    if (mounted && !identical(widget.chat.peers, asked)) unawaited(_load());
  }

  Future<void> _look() async {
    final check = widget.check;
    if (check == null) return;
    BringCheck? can;
    String? cannot;
    try {
      can = await check();
    } catch (e) {
      cannot = 'Could not ask whether it can be brought in: $e';
    }
    if (!mounted) return;
    setState(() {
      _can = can;
      _cannot = cannot;
    });
  }

  Future<void> _bring() async {
    setState(() => _asking = true);
    try {
      await widget.onBring!((working) {
        if (mounted) setState(() => _working = working);
      });
    } finally {
      if (mounted) setState(() => _asking = _working = false);
    }
    if (mounted) await _look();
  }

  /// The button to bring the session into Wren, or the line saying why there
  /// is none.
  Widget? _bringLine() {
    final why = _cannot ?? _can?.why ?? '';
    final ready = _can?.ready ?? false;
    if (!ready && why.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Align(
        alignment: Alignment.centerRight,
        child: ready
            ? TuiButton(
                key: const ValueKey('peer-bring'),
                label: _working ? 'Bringing in…' : 'Bring into Wren',
                variant: TuiButtonVariant.secondary,
                size: TuiButtonSize.small,
                focusable: true,
                logName: 'Agent session bring into Wren',
                onPressed: _asking ? null : () => unawaited(_bring()),
              )
            : TuiText(
                why,
                key: const ValueKey('peer-bring-why'),
                size: 12,
                tone: TuiTextTone.muted,
              ),
      ),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    widget.onBack();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
      child: ColoredBox(
        color: p.bg,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TuiAppBar(
              toolbarHeight: 44,
              automaticallyImplyLeading: false,
              titleSpacing: 8,
              leading: TuiButton(
                key: const ValueKey('peer-back'),
                label: 'Back',
                leading: Icon(Icons.arrow_back, size: 14, color: p.muted),
                variant: TuiButtonVariant.ghost,
                size: TuiButtonSize.small,
                focusable: true,
                logName: 'Agent session back',
                onPressed: widget.onBack,
              ),
              title: Row(
                children: [
                  Flexible(
                    child: Semantics(
                      header: true,
                      child: TuiText(
                        widget.name,
                        bold: true,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  if (widget.outside && _can?.state != BringState.inWren) ...[
                    const SizedBox(width: 8),
                    const TuiBadge(label: 'Not in Wren'),
                  ],
                ],
              ),
            ),
            ?_bringLine(),
            if (_busPaused)
              AgentBusPauseBanner(
                banner: widget.chat.busPauseBanner ?? busPausedBannerText,
                reason: widget.chat.busPauseReason,
                onResume: widget.chat.resumeBus,
                onStopAllWorkers: widget.chat.stopAllBusWorkers,
              ),
            AgentBusControls(
              paused: _busPaused,
              pendingGates: _pendingBusAsks,
              pauseReason: widget.chat.busPauseReason,
              onPause: widget.chat.pauseBus,
              onResume: widget.chat.resumeBus,
              onStopAllWorkers: widget.chat.stopAllBusWorkers,
            ),
            if (_waits)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Semantics(
                        liveRegion: true,
                        child: const TuiText(
                          'The agent needs you',
                          key: ValueKey('peer-needs-you'),
                          size: 12,
                          tone: TuiTextTone.yellow,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TuiButton(
                      key: const ValueKey('peer-to-agent'),
                      label: 'Back to the agent',
                      variant: TuiButtonVariant.link,
                      size: TuiButtonSize.small,
                      focusable: true,
                      logName: 'Agent session needs you',
                      onPressed: widget.onAgent,
                    ),
                  ],
                ),
              ),
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: agentColumnWidth),
                  child: _body(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    final messages = _messages;
    final error = _error;
    if (messages == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: TuiText(error ?? 'Reading…', tone: TuiTextTone.muted),
            ),
            if (error != null)
              TuiButton(
                key: const ValueKey('peer-retry'),
                label: 'Try again',
                variant: TuiButtonVariant.link,
                focusable: true,
                logName: 'Agent session read again',
                onPressed: () => unawaited(_load()),
              ),
          ],
        ),
      );
    }
    final list = messages.list;
    if (list.isEmpty) {
      return const Center(
        child: TuiText('No messages to show.', tone: TuiTextTone.muted),
      );
    }
    // What was read stays on show where reading again failed.
    final notes = [
      ?error,
      if (messages.more) 'Earlier messages are not shown.',
    ];
    return CopyOnSelect(
      child: SelectionArea(
        // Laid out from the end, so it opens at the newest.
        child: ListView.builder(
          key: const ValueKey('peer-messages'),
          reverse: true,
          padding: const EdgeInsets.all(12),
          itemCount: list.length + notes.length,
          itemBuilder: (context, i) => i < list.length
              ? _message(list.length - 1 - i, list[list.length - 1 - i])
              : Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TuiText(
                    notes[i - list.length],
                    size: 11,
                    tone: TuiTextTone.dim,
                  ),
                ),
        ),
      ),
    );
  }

  Widget _message(int index, PeerMessage m) {
    final at = m.at;
    final said = [
      m.incoming ? 'Received' : 'Sent',
      if (at != null) shortWhen(at, messageNow()),
    ].join(' · ');
    return Padding(
      key: ValueKey('peer-message-$index'),
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: m.incoming
                ? MainAxisAlignment.start
                : MainAxisAlignment.end,
            children: [
              Flexible(child: TuiText(said, size: 11, tone: TuiTextTone.muted)),
              if (m.show case final uuid?) ...[
                const SizedBox(width: 8),
                TuiButton(
                  key: ValueKey('peer-show-$index'),
                  label: 'Show in conversation',
                  variant: TuiButtonVariant.link,
                  size: TuiButtonSize.small,
                  focusable: true,
                  logName: 'Agent session show in conversation',
                  onPressed: () => widget.onShow(uuid),
                ),
              ],
            ],
          ),
          // Distinct peer audit chrome: peer traffic is never drawn as a human
          // chat bubble.
          AgentBusMessageCard(
            message: ChatBusMessage(
              msgId: m.show ?? 'peer-$index',
              incoming: m.incoming,
              fromWs: '',
              fromTab: widget.name,
              fromName: widget.name,
              fromBackend: 'peer',
              fromMode: '',
              tainted: false,
              preview: m.text,
              at: m.at,
            ),
          ),
        ],
      ),
    );
  }
}
