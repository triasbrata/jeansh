import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_background.dart';
import '../../agent/agent_chat.dart';
import '../../agent/agent_draft_store.dart';
import '../../agent/agent_working.dart';
import '../../agent/sub_message.dart';
import '../../agent/workspace.dart' show AgentBackend;
import '../../chat/claude_chat.dart';
import '../chat_page.dart' show drawAgentEntry, replyStartsTurn;
import '../composer_chips.dart' show composerSheetBelow;
import '../copy_on_select.dart';
import '../toast.dart';
import '../tui.dart';
import 'agent_composer.dart';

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

/// Whether [run] has a sub-agent to go into: an Agent call that says so, or
/// any call a sub-agent's task names.
bool hasSubAgent(AgentChat chat, ChatToolRun run) =>
    run.isSubAgentCall && chat.subAgentRun(run.id) != null ||
    chat.backgroundTasks.any((t) => t.isSubAgent && t.toolUseId == run.id);

/// The name of the sub-agent [id]: what it was asked to do, else its type.
String subNameOf(AgentChat chat, String id) =>
    subAgentName(chat.subAgentRun(id), subTaskOf(chat, id));

SubAgentState _stateOf(AgentChat chat, String id) {
  final run = chat.subAgentRun(id);
  return run?.state ?? subAgentState(subTaskOf(chat, id), null);
}

/// Why the sub-agent [id] failed: what its call answered, else Claude's word of
/// its end. Null where it did not fail or no reason is known.
String? subFailure(AgentChat chat, String id) {
  if (_stateOf(chat, id) != SubAgentState.failed) return null;
  // A call that launched it in the background answered that alone.
  final call = chat.subAgentRun(id)?.call;
  final said = (call?.failed ?? false)
      ? call?.result
      : subTaskOf(chat, id)?.summary;
  final line = said?.trim().split('\n').first ?? '';
  return line.isEmpty ? null : line;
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

/// A sub-agent's own conversation, live: what it was asked and told, what it
/// said and the tools it ran, and under it a box for words to it, which the
/// main agent passes on. Read only, with the reason, where it takes none.
class SubAgentView extends StatefulWidget {
  const SubAgentView({
    super.key,
    required this.chat,
    required this.id,
    required this.onTapLink,
    required this.onOpenSub,
    this.footer = false,
    this.hostId = '',
  });

  final String hostId;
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
  late final ScrollController _scroll;
  Timer? _tick;
  int _drawn = 0;
  final _text = TextEditingController();
  final _focus = FocusNode();
  AgentDraftStore? _ownDrafts;
  AgentDraftStore? _boundDrafts;
  AgentDraftStore get _drafts => _boundDrafts ??=
      AgentDraftScope.maybeOf(context) ?? (_ownDrafts ??= AgentDraftStore());
  bool _restoringDraft = false;

  /// Looks for a message passed on in the sub-agent's transcript, once its
  /// events said more since the last look: Claude Code does not say when it
  /// is read. Repeat looks back off while the same messages remain unseen so
  /// an old host is not polled on every event.
  Timer? _look;
  Timer? _lookReset;
  String? _lookedAt;
  String? _unseenCounts;
  int _missedLooks = 0;
  static const _lookAfter = Duration(seconds: 2);
  static const _lookBackoff = [
    _lookAfter,
    Duration(seconds: 10),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];
  static const _lookCooldown = Duration(seconds: 90);

  @override
  void initState() {
    super.initState();
    final place = subPlaces[_placeKey];
    _scroll = ScrollController(
      initialScrollOffset: place != null && place.isFinite ? place : 0,
    );
    if (place == double.infinity) _toEnd();
    widget.chat.addListener(_changed);
    _text.addListener(_keepDraft);
    _boundDrafts =
        AgentDraftScope.maybeOf(context) ?? (_ownDrafts ??= AgentDraftStore());
    _load();
    _keepTime();
  }

  String get _placeKey => _placeKeyOf(widget);

  static String _placeKeyOf(SubAgentView view) =>
      '${view.chat.ws}/${view.chat.tab}/${view.id}';

  SubAgentDraftKey get _draftKey => _draftKeyOf(widget);

  static SubAgentDraftKey _draftKeyOf(SubAgentView view) => (
    hostId: view.hostId,
    workspaceId: view.chat.ws,
    agentId: view.chat.tab,
    subAgentId: view.id,
  );

  /// Keeps where [view] was read to, for the next time it is opened. Nothing
  /// is kept of one that had nothing to read yet.
  void _keepPlace(SubAgentView view) {
    if (!_scroll.hasClients || !_scroll.position.hasContentDimensions) return;
    if (view.chat.subAgentRun(view.id)?.entries.isEmpty ?? true) return;
    final at = _scroll.position;
    subPlaces[_placeKeyOf(view)] = at.maxScrollExtent - at.pixels <= 2
        ? double.infinity
        : at.pixels;
  }

  /// To the end of a list that knows its length only as far as it is laid
  /// out: again while the end moves away.
  void _toEnd([int tries = 6, double? lastEnd]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final end = _scroll.position.maxScrollExtent;
      final pixels = _scroll.position.pixels;
      if ((pixels - end).abs() < 0.5 && end == lastEnd) return;
      if (pixels != end) _scroll.jumpTo(end);
      if (tries > 1) _toEnd(tries - 1, end);
    });
  }

  int _count() =>
      (widget.chat.subAgentRun(widget.id)?.entries.length ?? 0) +
      _relays().length;

  @override
  void deactivate() {
    // Here, not in dispose: the list still holds its place.
    _keepPlace(widget);
    super.deactivate();
  }

  void _keepDraft() {
    if (_restoringDraft) return;
    _drafts.setSubAgent(
      _draftKey,
      SavedSubAgentDraft(text: _text.text, selection: _text.selection),
    );
  }

  @override
  void didUpdateWidget(SubAgentView old) {
    super.didUpdateWidget(old);
    if (old.chat != widget.chat) {
      old.chat.removeListener(_changed);
      widget.chat.addListener(_changed);
    }
    if (_placeKeyOf(old) != _placeKey) _keepPlace(old);
    if (_draftKeyOf(old) != _draftKey || old.chat != widget.chat) {
      _lookedAt = null;
      _unseenCounts = null;
      _missedLooks = 0;
      _look?.cancel();
      _look = null;
      _lookReset?.cancel();
      _lookReset = null;
      _load();
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    _look?.cancel();
    _lookReset?.cancel();
    widget.chat.removeListener(_changed);
    _scroll.dispose();
    _text.dispose();
    _focus.dispose();
    _ownDrafts?.clear();
    super.dispose();
  }

  /// What the relay's log no longer holds comes from the sub-agent's own
  /// transcript on the host.
  void _load() {
    final chat = widget.chat;
    final id = widget.id;
    final saved = _drafts.getSubAgent(_draftKey);
    // Not heard by the listener, which would overwrite the draft mid-restore.
    _restoringDraft = true;
    try {
      if (saved == null) {
        _text.value = TextEditingValue.empty;
      } else {
        final len = saved.text.length;
        final sel = saved.selection.isValid
            ? TextSelection(
                baseOffset: saved.selection.baseOffset.clamp(0, len),
                extentOffset: saved.selection.extentOffset.clamp(0, len),
              )
            : TextSelection.collapsed(offset: len);
        _text.value = TextEditingValue(text: saved.text, selection: sel);
      }
    } finally {
      _restoringDraft = false;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(chat.loadSubAgentHistory(id));
      _watch();
    });
  }

  /// The messages the main conversation holds for this sub-agent.
  List<SubRelay> _relays() {
    final chat = widget.chat;
    final taskId = subTaskOf(chat, widget.id)?.taskId;
    if (taskId == null) return const [];
    return subRelays([...chat.drawn, ...chat.queued], taskId: taskId);
  }

  Map<ChatEntry, SubRelay> _matched(List<SubRelay> relays) => matchTold(
    (widget.chat.subAgentRun(widget.id)?.entries ?? const <ChatEntry>[])
        .whereType<ChatSaid>()
        .where((e) => e.mine),
    relays,
  );

  bool _isAgy() =>
      widget.chat.backend == AgentBackend.agy ||
      widget.chat.subAgentRun(widget.id)?.call?.name == 'invoke_subagent';

  /// Looks again while a message passed on was not seen read: for a new one,
  /// and (with backoff) for new things the sub-agent did.
  void _watch() {
    if (_isAgy()) return;
    final state = _unseenState();
    if (state == null) {
      _unseenCounts = null;
      _missedLooks = 0;
      _look?.cancel();
      _look = null;
      _lookReset?.cancel();
      _lookReset = null;
      return;
    }
    final (key, counts) = state;
    final countsChanged = counts != _unseenCounts;
    if (countsChanged) {
      _unseenCounts = counts;
      _missedLooks = 0;
      _lookReset?.cancel();
      _lookReset = null;
      if (_look != null) {
        _look!.cancel();
        _look = null;
      }
    }
    if (key == _lookedAt || _look != null) return;
    final delay = _missedLooks < _lookBackoff.length
        ? _lookBackoff[_missedLooks]
        : _lookBackoff.last;
    _lookReset?.cancel();
    _lookReset = null;
    _look = Timer(delay, () async {
      _lookedAt = _unseenState()?.$1;
      await widget.chat.loadSubAgentHistory(widget.id);
      if (!mounted) return;
      _look = null;
      final after = _unseenState();
      if (after == null) {
        _unseenCounts = null;
        _missedLooks = 0;
        return;
      }
      if (after.$2 == _unseenCounts) {
        if (_missedLooks < _lookBackoff.length - 1) _missedLooks++;
        _lookReset?.cancel();
        _lookReset = Timer(_lookCooldown, () {
          _lookReset = null;
          _missedLooks = 0;
        });
      } else {
        _unseenCounts = after.$2;
        _missedLooks = 0;
      }
      _watch();
    });
  }

  /// How far the sub-agent is, while something passed on to it was not seen in
  /// its transcript; null when nothing is.
  (String key, String counts)? _unseenState() {
    final run = widget.chat.subAgentRun(widget.id);
    final relays = _relays();
    final matched = _matched(relays).values.toSet();
    final unread = [
      for (final e in run?.entries ?? const <ChatEntry>[])
        if (e is ChatSaid && e.unread) e,
    ].length;
    final passed = relays
        .where((r) => r.state == SubRelayState.passed && !matched.contains(r))
        .length;
    if (unread + passed == 0) return null;
    final state = _stateOf(widget.chat, widget.id);
    final counts = '$unread $passed';
    return ('$counts ${run?.heard} $state', counts);
  }

  /// Asks the main agent to pass [words] on; false where it could not be sent.
  bool _pass(String words) {
    final taskId = subTaskOf(widget.chat, widget.id)?.taskId;
    if (taskId == null) return false;
    final sent = widget.chat.send(
      subMessageText(
        taskId,
        subNameOf(widget.chat, widget.id),
        words,
        backend: widget.chat.backend,
      ),
    );
    if (!sent) {
      showToast(
        context,
        'Not sent: not attached to the agent yet.',
        type: TuiToastType.warning,
      );
    }
    return sent;
  }

  /// Once for a lost message, however often it is tapped before the new one is
  /// in the conversation.
  void _tryAgain(SubRelay relay) {
    if (subRetried[relay.entry] ?? false) return;
    subRetried[relay.entry] = true;
    if (!_pass(relay.words)) subRetried[relay.entry] = false;
    setState(() {});
  }

  void _send() {
    final words = _text.text.trim();
    if (words.isNotEmpty && _pass(words)) {
      _text.clear();
      _drafts.removeSubAgent(_draftKey);
    }
    _focus.requestFocus();
  }

  /// Enter sends and Shift+Enter makes a new line, as in the main box.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final composing = _text.value.composing;
    if (event is! KeyDownEvent ||
        (key != LogicalKeyboardKey.enter &&
            key != LogicalKeyboardKey.numpadEnter) ||
        (composing.isValid && !composing.isCollapsed)) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      final at = _text.selection;
      if (at.isValid) {
        _text.value = _text.value.replaced(at, '\n');
      }
    } else {
      _send();
    }
    return KeyEventResult.handled;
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
    final n = _count();
    final following =
        !_scroll.hasClients ||
        _scroll.position.maxScrollExtent - _scroll.position.pixels <= 2;
    final grew = n != _drawn;
    _drawn = n;
    _keepTime();
    _watch();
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

  Widget _agyMetadataCard({
    required SubAgentRun? run,
    required BackgroundTask? task,
    required SubAgentState state,
  }) {
    final input = run?.call?.input ?? const <String, dynamic>{};
    String? pick(List<String> keys) {
      for (final k in keys) {
        final v = input[k];
        if (v is String && v.trim().isNotEmpty) return stripControls(v.trim());
      }
      return null;
    }

    final role = pick(const ['Role', 'role', 'description']);
    final typeName =
        pick(const ['TypeName', 'typeName', 'subagent_type']) ??
        task?.subagentType;
    final model = pick(const ['Model', 'model']);
    final workspace = pick(const ['Workspace', 'workspace']);
    final prompt = pick(const ['Prompt', 'prompt']);
    final conversationId = task?.taskId;
    final dotState = switch (state) {
      SubAgentState.running => TuiAgentState.working,
      SubAgentState.done => TuiAgentState.done,
      SubAgentState.failed => TuiAgentState.blocked,
      SubAgentState.stopped => TuiAgentState.idle,
    };
    final badges = [
      if (typeName != null && typeName.isNotEmpty)
        TuiBadge(label: typeName, tone: TuiTextTone.accent),
      if (model != null && model.isNotEmpty)
        TuiBadge(label: model, tone: TuiTextTone.muted),
      if (workspace != null && workspace.isNotEmpty)
        TuiBadge(label: workspace, tone: TuiTextTone.muted),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TuiBox(
        key: const ValueKey('agy-sub-meta'),
        expanded: false,
        title: 'Sub-agent',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                TuiStatusDot(state: dotState),
                const SizedBox(width: 6),
                TuiText(
                  state.name,
                  size: 11,
                  bold: true,
                  tone: state == SubAgentState.failed
                      ? TuiTextTone.red
                      : TuiTextTone.muted,
                ),
                if (conversationId != null && conversationId.isNotEmpty) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: TuiText(
                      conversationId,
                      key: const ValueKey('agy-sub-id'),
                      size: 11,
                      tone: TuiTextTone.dim,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
            if (role != null && role.isNotEmpty) ...[
              const SizedBox(height: 6),
              TuiText(role, size: 12, bold: true),
            ],
            if (badges.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 4, children: badges),
            ],
            if (prompt != null && prompt.isNotEmpty) ...[
              const SizedBox(height: 8),
              const TuiDivider(),
              const SizedBox(height: 8),
              TuiText(prompt, key: const ValueKey('sub-prompt'), size: 12),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final run = widget.chat.subAgentRun(widget.id);
    final task = subTaskOf(widget.chat, widget.id);
    final isAgy = _isAgy();
    final state = _stateOf(widget.chat, widget.id);
    final prompt = run?.call?.input['prompt'];
    final relays = _relays();
    final told = _matched(relays);
    final entries = run?.entries ?? const <ChatEntry>[];
    final seen = told.values.toSet();
    // A sub-agent that has ended is not waited for.
    final running = state == SubAgentState.running;
    final resultSummary = isAgy && !running
        ? (() {
            final s = task?.summary?.trim();
            if (s != null && s.isNotEmpty) return stripControls(s);
            final r = run?.call?.result?.trim();
            if (r != null && r.isNotEmpty) return stripControls(r);
            return null;
          })()
        : null;
    Widget waits(Key key) =>
        TuiText('Waiting', key: key, size: 11, tone: TuiTextTone.muted);
    final waiting = [
      for (final (i, r) in relays.indexed)
        // One sent again stands for the one that was not passed on.
        if (!seen.contains(r) &&
            !(r.state == SubRelayState.notPassed &&
                relays.skip(i + 1).any((later) => later.words == r.words)))
          r,
    ];
    final readOnly = subReadOnlyReason(widget.chat, widget.id, task);
    final failed = state == SubAgentState.failed;
    final subName = subNameOf(widget.chat, widget.id);
    Widget bubble(String words, {Widget? footer}) => drawAgentEntry(
      ChatSaid(words, mine: true),
      onTapLink: widget.onTapLink,
      footer: footer,
    );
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
                  if (isAgy)
                    _agyMetadataCard(run: run, task: task, state: state)
                  else if (prompt is String && prompt.trim().isNotEmpty)
                    Container(
                      key: const ValueKey('sub-prompt'),
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        border: Border.all(color: p.border),
                      ),
                      child: TuiText(stripControls(prompt.trim()), size: 12),
                    ),
                  if (resultSummary != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: TuiBox(
                        key: const ValueKey('agy-sub-result'),
                        expanded: false,
                        title: 'Result',
                        child: TuiText(resultSummary, size: 12),
                      ),
                    ),
                  if (!isAgy && entries.isEmpty && waiting.isEmpty)
                    const TuiText(
                      'Nothing yet.',
                      size: 11,
                      tone: TuiTextTone.dim,
                    ),
                  for (final (i, e) in entries.indexed) ...[
                    // What it was told: as really sent, where that is known.
                    if (e is ChatSaid && e.mine)
                      bubble(
                        told[e]?.sent ?? told[e]?.words ?? e.text,
                        footer: e.unread && running && !isAgy
                            ? waits(const ValueKey('sub-unread'))
                            : null,
                      )
                    else
                      drawAgentEntry(
                        e,
                        agent: replyStartsTurn(entries, i) ? subName : null,
                        onTapLink: widget.onTapLink,
                      ),
                    if (e is ChatToolRun &&
                        (e.isSubAgentCall || hasSubAgent(widget.chat, e)))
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
                  for (final (i, r) in waiting.indexed)
                    bubble(
                      r.words,
                      footer: r.state == SubRelayState.notPassed
                          ? Row(
                              key: ValueKey('sub-not-passed-$i'),
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const TuiText(
                                  'Not passed on',
                                  size: 11,
                                  tone: TuiTextTone.red,
                                ),
                                if (readOnly == null &&
                                    (r.entry.turnOver ||
                                        r.entry.delivery == Delivery.failed ||
                                        !widget.chat.working)) ...[
                                  const SizedBox(width: 8),
                                  TuiButton(
                                    key: ValueKey('sub-try-again-$i'),
                                    label: 'Try again',
                                    variant: TuiButtonVariant.link,
                                    logName: 'Agent sub-agent try again',
                                    onPressed: subRetried[r.entry] ?? false
                                        ? null
                                        : () => _tryAgain(r),
                                  ),
                                ],
                              ],
                            )
                          // Otherwise nothing is known, and nothing is marked.
                          : r.waits(
                              working: widget.chat.working,
                              running: running,
                            )
                          ? waits(ValueKey('sub-waiting-$i'))
                          : null,
                    ),
                ],
              ),
            ),
          ),
        ),
        if (widget.footer || readOnly != null)
          Container(
            key: const ValueKey('sub-footer'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: p.border)),
            ),
            child: TuiText(
              [
                if (readOnly == null)
                  subSummary(widget.chat, widget.id)
                else ...[
                  subSummary(
                    widget.chat,
                    widget.id,
                    // A failed one says so first.
                    lead: failed ? null : 'Read-only',
                  ),
                  failed ? 'read-only: $readOnly' : readOnly,
                ],
                ?subFailure(widget.chat, widget.id),
              ].join(' · '),
              size: 11,
              tone: failed ? TuiTextTone.red : TuiTextTone.muted,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        if (readOnly == null)
          _composer(
            context,
            queued: relays.any((r) => widget.chat.isQueued(r.entry)),
          ),
      ],
    );
  }

  Widget _composer(BuildContext context, {required bool queued}) {
    final phone = MediaQuery.sizeOf(context).width < composerSheetBelow;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 6, bottom: 4),
            child: TuiText(
              queued
                  ? "Waits for the main agent's turn"
                  : 'The main agent passes this on.',
              key: const ValueKey('sub-composer-note'),
              size: 11,
              tone: TuiTextTone.muted,
            ),
          ),
          AgentComposer.text(
            focus: _focus,
            field: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: _onKey,
              child: TuiInput(
                key: const ValueKey('sub-field'),
                controller: _text,
                focusNode: _focus,
                framed: false,
                prompt: '',
                hint: 'Message ${subNameOf(widget.chat, widget.id)}…',
                maxLines: 6,
                textInputAction: phone
                    ? TextInputAction.newline
                    : TextInputAction.send,
                onSubmitted: (_) => _send(),
              ),
            ),
            end: [
              const Spacer(),
              TuiButton(
                key: const ValueKey('sub-send'),
                label: 'Send',
                logName: 'Agent sub-agent send',
                icon: Icons.arrow_upward,
                onPressed: _send,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The way back to the agent, said as a button.
Widget _backTo(BuildContext context, String agent, VoidCallback onAgent) =>
    TuiButton(
      key: const ValueKey('sub-crumb-agent'),
      label: agent,
      leading: Icon(
        Icons.arrow_back,
        size: TermulButtons.icon,
        color: TermulThemeData.of(context).palette.text,
      ),
      variant: TuiButtonVariant.secondary,
      size: TuiButtonSize.small,
      compact: true,
      oneLine: true,
      logName: 'Agent back from sub-agent',
      onPressed: onAgent,
    );

/// A sub-agent's place while its agent has no conversation here: the way back,
/// and [child], which says why.
class SubAgentAwayView extends StatelessWidget {
  const SubAgentAwayView({
    super.key,
    required this.agent,
    required this.onAgent,
    required this.child,
  });

  final String agent;
  final VoidCallback onAgent;
  final Widget child;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: TermulThemeData.of(context).palette.bg,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TuiViewBar(
          child: Align(
            alignment: Alignment.centerLeft,
            child: _backTo(context, agent, onAgent),
          ),
        ),
        Expanded(child: child),
      ],
    ),
  );
}

/// A sub-agent in its agent's place: where it is under its agent, how it
/// stands, and its conversation. The agent's chip is the tab's, so the board's
/// one bar has the way back to the agent, and Stop while it can be. A phone has
/// a screen of its own for one instead.
class SubAgentTabView extends StatelessWidget {
  const SubAgentTabView({
    super.key,
    required this.chat,
    required this.agent,
    required this.chain,
    required this.onAgent,
    required this.onLevel,
    this.onStop,
    required this.onTapLink,
    required this.onOpenSub,
    this.hostId = '',
  });

  final String hostId;
  final AgentChat chat;

  /// The agent's name, the first crumb.
  final String agent;

  /// The sub-agents from the agent's own down to the one shown.
  final List<String> chain;

  /// Back to the agent's conversation.
  final VoidCallback onAgent;

  /// Back to the sub-agent at this place in [chain].
  final void Function(int index) onLevel;

  /// Asks for one of the agent's own sub-agents to be stopped; a nested one
  /// has no Stop, as in the panel.
  final void Function(PanelSubAgent sub)? onStop;
  final void Function(String text, String? href, String title) onTapLink;
  final void Function(String id) onOpenSub;

  Widget _stop() => ListenableBuilder(
    listenable: chat,
    builder: (context, _) {
      final sub = panelSubAgents(chat)
          .where((s) => s.id == chain.last && s.canStop)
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
      color: TermulThemeData.of(context).palette.bg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TuiViewBar(
            end: onStop == null ? null : _stop(),
            child: Wrap(
              spacing: 14,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  key: const ValueKey('sub-crumbs'),
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _backTo(context, agent, onAgent),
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
                // Its own listener keeps it counting with the view below.
                _SubStatus(chat: chat, id: chain.last),
              ],
            ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: agentColumnWidth),
                child: SubAgentView(
                  key: ValueKey('sub-of-${chain.last}'),
                  hostId: hostId,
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
    final state = _stateOf(widget.chat, widget.id);
    final stopping =
        state == SubAgentState.running &&
        (subTaskOf(widget.chat, widget.id)?.stopping ?? false);
    return TuiText(
      [
        subSummary(widget.chat, widget.id, lead: stopping ? 'stopping…' : null),
        ?subFailure(widget.chat, widget.id),
      ].join(' · '),
      key: const ValueKey('sub-status'),
      size: 11,
      tone: state == SubAgentState.failed ? TuiTextTone.red : TuiTextTone.muted,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}
