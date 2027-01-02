// ignore_for_file: sort_child_properties_last

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app_name.dart';
import '../../dictation.dart';
import '../../agent/agent_attach.dart';
import '../../agent/agent_background.dart' show BgStatus;
import '../../agent/agent_chat.dart';
import '../../agent/agent_draft_store.dart';
import '../../agent/agent_history.dart';
import '../../agent/picture_cache.dart';
import '../../agent/agent_cli.dart' show AgentCommands, HostBackend;
import '../../agent/message_time.dart';
import '../../agent/agent_files.dart';
import '../../agent/agent_processes.dart';
import '../../agent/workspace.dart';
import '../../chat/claude_chat.dart';
import '../../files/file_browser.dart';
import '../../platform.dart';
import '../../session/session_manager.dart';
import '../../windows/windows.dart' show WindowKey;
import '../termul/tui_covered.dart';
import 'agent_terminal.dart' show AgentTerminalView;
import 'agent_working_line.dart';
import '../../session/terminal_session.dart' show CommandChannel;
import '../../agent/agent_login.dart';
import '../../agent/agent_sign_in.dart';
import '../anchored_scroll_view.dart';
import '../chat_ask_card.dart';
import '../composer_chips.dart';
import '../dictation_ui.dart';
import '../file_editor_page.dart' show PictureView, showPicture;
import '../markdown_input.dart';
import '../own_keys.dart';
import '../chat_page.dart' show drawAgentEntry, drawnPlain, replyStartsTurn;
import '../../db/ai/ade_databases.dart';
import '../../db/ai/db_result.dart' show DbAskState;
import 'ade_db_card.dart';
import '../copy_on_select.dart';
import '../settings_page.dart' show terminalSettings;
import '../slash_command_menu.dart';
import '../terminal_page.dart' show openUrl;
import '../terminal_paste.dart' show clipboardImage;
import 'agent_bus_controls.dart';
import 'agent_composer.dart';
import 'agent_composer_extras.dart';
import 'quote_reply.dart';
import 'agent_dialogs.dart' show confirmStop;
import 'agent_switch_dialog.dart' show showAgentSwitchDialog;
import 'prompt_pin.dart';
import 'sub_agent_view.dart' show hasSubAgent, shortSpan;
import 'permission_card.dart';
import 'restore_card.dart';
import 'sign_in_flow.dart';
import 'attachment_preview.dart';
import 'held_picture.dart';
import 'limit_line.dart';
import 'message_attach.dart';
import 'outbox_strip.dart';
import '../toast.dart';
import '../tui.dart';

export 'permission_card.dart'
    show AskGate, EnterFor, PermissionCard, RefusedRow;

/// The most lines the message box grows to; past it the text scrolls inside.
const composerMaxLines = 10;

/// A message box narrower than this has no room for the mode's name or the
/// model's version.
const _composerCompactBelow = 480.0;

/// How near the bottom (in logical pixels) the reader counts as being at it.
const bottomSlack = 40.0;

/// What the attach button opens when a test has no system picker to drive; the
/// system's own where null.
@visibleForTesting
Future<List<({String path, String name})>> Function()? agentPickFilesOverride;

/// The same, for the new agent's composer.
Future<List<({String path, String name})>> Function()? get agentPickOverride =>
    agentPickFilesOverride;

/// What a tab view is told about the tab it shows.
class AgentTabContext {
  const AgentTabContext({
    required this.session,
    required this.workspace,
    required this.project,
    required this.tab,
    required this.chat,
    this.dormant = false,
    this.onStart,
    this.revealUuid,
    this.onRevealed,
    this.onOpenPath,
    this.onOpenSub,
    this.startError,
    this.onRetry,
    this.onChangeFolder,
    this.outdated,
    this.onUpdateNeeded,
    this.onHoldWait,
    this.onHoldFork,
    this.onHoldStop,
    this.holdWaiting = false,
    this.onDismissForkNotice,
    this.signInRetrying = false,
    this.onTypeInTerminal,
    this.onOpenTerminal,
    this.openChannel,
    this.files,
    this.run,
    this.pickFiles,
    this.clipboardPicture,
    this.databases,
    this.onOpenDatabase,
    this.backends,
  });

  /// Discovered host backends for the mid-conversation switch menu; null falls
  /// back to the built-in list.
  final List<HostBackend>? backends;

  /// The window's database bridge (#548); null where there is none.
  final AdeDatabases? databases;
  final OpenInDatabase? onOpenDatabase;

  /// How a command is run on the host, for what the tab writes there (a
  /// token); the session's own where null.
  final Future<CommandChannel> Function(String command)? openChannel;

  /// Where a file attached to a message goes up to, and how a command is run
  /// on the host (the project's file list for `@`). Null where there are none.
  final FileBrowser? files;
  final Future<String> Function(String command)? run;

  /// What the attach button opens and where a paste looks for a picture; the
  /// system's own where null. For tests, which have no picker or clipboard.
  final Future<List<({String path, String name})>> Function()? pickFiles;
  final Future<({String path, String name})?> Function()? clipboardPicture;

  final LiveSession session;
  final Workspace workspace;
  final AgentProject project;
  final AgentTab tab;

  /// Null until the agent is started and attached.
  final AgentChat? chat;

  /// The agent is not running and opening it did not start it (a search hit
  /// opened it, or its tab was moved here): [onStart] resumes it when the user
  /// asks.
  final bool dormant;
  final VoidCallback? onStart;

  /// A message to scroll to and flash, by transcript uuid; [onRevealed] says
  /// it was dealt with.
  final String? revealUuid;
  final VoidCallback? onRevealed;

  /// A file path in the conversation was tapped: peek at it, at its line.
  final void Function(String path, int? line)? onOpenPath;

  /// Opens the sub-agent an Agent row of the conversation started, running or
  /// ended; null where there is nowhere to show it.
  final void Function(String toolUseId)? onOpenSub;

  /// Why the host would not start this agent, when it would not; the tab then
  /// says so, with a way out, instead of waiting for ever.
  final String? startError;
  final VoidCallback? onRetry;
  final VoidCallback? onChangeFolder;

  /// Whether the agent's relay is older than the helper on the host, and what
  /// offers to reload it.
  final bool Function()? outdated;
  final VoidCallback? onUpdateNeeded;

  /// A session that runs in the background elsewhere (the chat's `hold`): what
  /// the banner's three buttons do, and whether Wait was pressed.
  final VoidCallback? onHoldWait;
  final VoidCallback? onHoldFork;
  final VoidCallback? onHoldStop;
  final bool holdWaiting;

  /// Dismisses the one-line notice shown in a forked tab (e.g. forked mid-turn).
  final VoidCallback? onDismissForkNotice;

  /// The relay was just started again for "Not logged in": no card until the
  /// new one has replayed its log.
  final bool signInRetrying;

  /// Types [text] into the project's terminal without Enter: what the sign-in
  /// card offers, so a password is only ever typed there.
  final void Function(String text)? onTypeInTerminal;

  /// Opens the host's plain terminal, offered where Claude Code is missing.
  final VoidCallback? onOpenTerminal;
}

/// What stands where the conversation would of an agent that has none here:
/// that it is not running, or why it did not start. Null where neither is so.
Widget? agentNotStarted(AgentTabContext t) {
  final chat = t.chat;
  if (chat == null && t.dormant) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const TuiText('This agent is not running.', tone: TuiTextTone.muted),
          const SizedBox(height: 4),
          const TuiText(
            'Start it to go on with the conversation.',
            tone: TuiTextTone.muted,
            size: 11,
          ),
          const SizedBox(height: 12),
          TuiButton(
            label: 'Start ${t.tab.name}',
            logName: 'Agent start',
            onPressed: t.onStart,
          ),
        ],
      ),
    );
  }
  final missingBackend = t.startError == null
      ? null
      : (missingBackendFromError(t.startError!) ??
            (startErrorIsBackendMissing(t.startError!, backend: t.tab.backend)
                ? t.tab.backend
                : null));
  if (chat == null && t.startError != null && missingBackend != null) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: _InstallCard(
            key: const ValueKey('install-card'),
            host: t.session.host.displayName,
            windows: t.session.agentOnWindows,
            backend: missingBackend,
            onType: t.onTypeInTerminal,
            onRetry: t.onRetry,
            onTerminal: t.onOpenTerminal,
          ),
        ),
      ),
    );
  }
  if (chat == null && t.startError != null) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            key: const ValueKey('start-error'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TuiText(
                '${t.tab.name} did not start',
                bold: true,
                tone: TuiTextTone.red,
              ),
              const SizedBox(height: 6),
              TuiText(t.startError!, tone: TuiTextTone.muted, size: 12),
              const SizedBox(height: 4),
              TuiText(
                'Project folder: ${t.project.path}',
                tone: TuiTextTone.dim,
                size: 11,
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  TuiButton(
                    label: 'Change project folder',
                    logName: 'Agent change folder',
                    onPressed: t.onChangeFolder,
                  ),
                  TuiButton(
                    label: 'Retry',
                    variant: TuiButtonVariant.secondary,
                    logName: 'Agent retry start',
                    onPressed: t.onRetry,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
  return null;
}

typedef _Held = DraftPiece;

/// The conversation of one agent, its composer and, below, its terminal.
class AgentTabView extends StatefulWidget {
  const AgentTabView({super.key, required this.tabContext, this.terminal});

  final AgentTabContext tabContext;

  /// The collapsible terminal under the composer.
  final Widget Function(BuildContext context, AgentTabContext tab)? terminal;

  @override
  State<AgentTabView> createState() => _AgentTabViewState();
}

class _AgentTabViewState extends State<AgentTabView>
    with MessageAttach<AgentTabView> {
  late final _scroll = _EndController(
    reading: () => !_pinned && _anchorId != null,
    following: () => _pinned && !_held && _restoreDone && _target == null,
  );

  /// On a desktop the box draws its Markdown as it is typed; its colours are
  /// the theme's, set as it is built.
  final TextEditingController _text = isDesktop
      ? MarkdownEditingController(
          mono: '',
          dim: Colors.grey,
          accent: Colors.grey,
          panel: Colors.transparent,
          hidesMarkers: true,
        )
      : TextEditingController();
  final _focus = FocusNode();
  AgentDraftStore? _ownDrafts;
  AgentDraftStore? _boundDrafts;
  AgentDraftStore get _drafts => _boundDrafts ??=
      AgentDraftScope.maybeOf(context) ?? (_ownDrafts ??= AgentDraftStore());
  bool _restoringDraft = false;
  late final _dictation = Dictation(
    _text,
    onProblem: (message) {
      if (mounted) dictationProblem(context, message);
    },
  );

  /// The reader is at the bottom (within [bottomSlack]): new things scroll
  /// into view. Away from it, nothing ever moves the view.
  bool _pinned = true;

  /// Set while the view is being brought to the bottom, so that the settling
  /// of a list measured as it goes is not taken for the reader scrolling.
  bool _sticking = false;
  bool _stickNext = false;

  /// A mouse button is down on the conversation: what is under a drag that is
  /// selecting must not move, so the end is not followed until it is up.
  bool _held = false;

  /// What the reader has not seen: messages (the user's and Claude's) that
  /// arrived while they were away from the bottom.
  int _unseen = 0;
  int _baseSaid = 0;
  int _seen = 0;

  /// Where this agent was left, read from the device before the conversation
  /// is shown; applied once it has something to show.
  bool _savedReady = false;
  bool _restoreDone = false;
  bool _restoring = false;
  ({
    bool bottom,
    String? id,
    double offset,
    int said,
    String? seen,
    String? sid,
  })?
  _saved;
  Timer? _saveTimer;

  /// The search match being walked to; null once it is reached, or once the
  /// reader took the view elsewhere.
  ChatEntry? _target;
  ChatEntry? _flash;
  Timer? _flashTimer;

  /// The project's files for `@`, read once when one is first typed.
  ProjectFiles? _projectFiles;
  bool _filesLoading = false;
  String? _filesError;
  MentionQuery? _mention;
  int _mentionAt = 0;

  /// The entries the list was last built with.
  List<ChatEntry> _shown = const [];

  /// The prompt pinned over the list, changed only when what it says does.
  final _pin = ValueNotifier<PromptPin?>(null);

  /// The prompt a jump went to, and how far below the view's top it came to
  /// rest; null until it has.
  ({ChatEntry entry, double? top})? _jump;

  /// Which walk of the list to a message is the current one.
  int _walk = 0;

  /// ↑ is reading older pages for the prompt before. [_lookBacks] counts the
  /// times the view was taken: what waited on a read since then, ↑'s or a
  /// search match's, lets go.
  final _lookingBack = ValueNotifier(false);
  int _lookBacks = 0;

  AgentChat? get _chat => widget.tabContext.chat;

  @override
  void initState() {
    super.initState();
    _chat?.addListener(_onChat);
    widget.tabContext.databases?.addListener(_onDatabases);
    _text.addListener(_onText);
    attachTick.addListener(_saveDraft);
    HardwareKeyboard.instance.addHandler(_onTypeKey);
    HardwareKeyboard.instance.addHandler(_onJumpKey);
    HardwareKeyboard.instance.addHandler(_onStopKey);
    FocusManager.instance.addEarlyKeyEventHandler(_onAskKey);
    FocusManager.instance.addEarlyKeyEventHandler(_onPageKey);
    _boundDrafts =
        AgentDraftScope.maybeOf(context) ?? (_ownDrafts ??= AgentDraftStore());
    _drafts.registerAgentBox(_agentKey, _readUnsent);
    _restoreDraftFor(_agentKey);
    _stopRefused = _chat?.stopUnsupported ?? 0;
    // Answered while no view was up.
    WidgetsBinding.instance.addPostFrameCallback((_) => _showTakenBack());
    _maybeReveal();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _frameTick());
    unawaited(_loadSaved());
  }

  /// How many messages there are to have seen: those read in from older pages
  /// are not news.
  int _saidCount() {
    var n = -(_chat?.olderSaid ?? 0);
    for (final e in _chat?.entries ?? const <ChatEntry>[]) {
      if (e is ChatSaid) n++;
    }
    return n;
  }

  /// The name of the newest message counted in [_baseSaid].
  String? _seenSaid() {
    final chat = _chat;
    if (chat == null) return null;
    var n = _saidCount() - _baseSaid;
    for (final e in chat.entries.reversed) {
      if (e is ChatSaid && n-- <= 0) return chat.idOf(e);
    }
    return null;
  }

  /// How many messages came after the one named [seen], null when it is not
  /// loaded.
  int? _saidAfter(String? seen) {
    var n = 0;
    for (final e in (_chat?.entries ?? const <ChatEntry>[]).reversed) {
      if (seen != null && _chat!.idOf(e) == seen) return n;
      if (e is ChatSaid) n++;
    }
    return null;
  }

  /// Reads the page above when the reader is within two views of the oldest
  /// message loaded.
  void _wantOlder() {
    final chat = _chat;
    if (chat == null ||
        !chat.moreBefore ||
        chat.loadingOlder ||
        !_restoreDone ||
        _restoring ||
        !_scroll.hasClients) {
      return;
    }
    final p = _scroll.position;
    if (p.hasContentDimensions &&
        p.pixels - p.minScrollExtent < 2 * p.viewportDimension) {
      unawaited(chat.loadOlder());
    }
  }

  /// Reads into a gap the row [hole] stands for, from the side the reader is
  /// coming from.
  void _fillHole(ChatHole hole) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chat = _chat;
      final box = _placed(hole);
      final top = _listTop();
      if (!mounted ||
          chat == null ||
          _restoring ||
          box == null ||
          top == null) {
        return;
      }
      final y = box.localToGlobal(Offset.zero).dy - top;
      unawaited(
        chat.fillHole(hole, down: y > _scroll.position.viewportDimension / 2),
      );
    });
  }

  /// The reader scrolled (or the list did): pinned to the bottom or not.
  void _onScroll() {
    if (!_scroll.hasClients || _sticking || _restoring) return;
    final p = _scroll.position;
    final near = p.maxScrollExtent - p.pixels <= bottomSlack;
    if (near == _pinned) return;
    setState(() {
      _pinned = near;
      if (near) {
        _unseen = 0;
        _baseSaid = _saidCount();
      }
    });
  }

  /// Brings the view to the bottom and keeps it there while the list, which
  /// measures what it builds as it goes, settles: the bottom is looked for
  /// again each frame until it stops moving.
  void _stick() {
    if (!_savedReady || !_restoreDone || _held) return;
    _sticking = true;
    var tries = 0;
    double? last;
    void step() {
      if (!mounted ||
          !_scroll.hasClients ||
          _target != null ||
          !_pinned ||
          _held) {
        _sticking = false;
        return;
      }
      final max = _scroll.position.maxScrollExtent;
      _scroll.jumpTo(max);
      if ((last != null && (last! - max).abs() < 1) || ++tries > 14) {
        _sticking = false;
        final said = _saidCount();
        if (!_pinned || _unseen != 0 || _baseSaid != said) {
          setState(() {
            _pinned = true;
            _unseen = 0;
            _baseSaid = said;
          });
        }
        return;
      }
      last = max;
      again(step);
    }

    again(step);
  }

  /// [step] after the next frame, which is asked for: a jump to where the
  /// list already is draws nothing, and a step left waiting would take the
  /// reader back when they next scroll.
  static void again(VoidCallback step) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => step())
      ..scheduleFrame();
  }

  void _release() {
    if (!_held) return;
    _held = false;
    if (_pinned) _stick();
  }

  /// The message the list is anchored after: what is up to it grows upwards
  /// from the foot of the view, what comes later downwards. So the end is where
  /// the list starts, and nothing is walked to get there. Named, not numbered,
  /// so that history put above it moves nothing. Null for a short
  /// conversation, which is a plain list from the top.
  String? _anchorId;

  /// How many entries the last build had: more than [_bulk] new ones at once
  /// is a conversation loaded, not one going on.
  int _count = 0;
  static const _bulk = 30;

  /// How many entries sat above the anchor when it was last looked for.
  int _above = 0;

  /// How many of [entries] sit above the anchor.
  int _split(AgentChat chat, List<ChatEntry> entries) {
    final loaded = _pinned && entries.length - _count > _bulk;
    if (_count == 0 && entries.isNotEmpty) _showEnd();
    _count = entries.length;
    final id = _anchorId;
    var from = entries.length - 1;
    if (!loaded) {
      if (id == null) return 0;
      for (var k = entries.length - 1; k >= 0; k--) {
        if (chat.idOf(entries[k]) == id) return _above = k + 1;
      }
      // The anchor is gone. Under a reader the next message above takes its
      // place, so that the two halves part where they did.
      if (!_pinned) from = math.min(_above - 1, from);
    }
    // Anchored anew: at the newest message for one following the end.
    _showEnd();
    for (var k = from; k >= 0; k--) {
      final last = chat.idOf(entries[k]);
      if (last == null) continue;
      _anchorId = last;
      return _above = k + 1;
    }
    _anchorId = null;
    return 0;
  }

  /// A reader following the end is there in the very frame that draws a
  /// conversation shown for the first time, or anchored anew.
  void _showEnd() {
    if (!_pinned) return;
    _scroll.toEnd = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _scroll.toEnd = false);
  }

  static const _newer = ValueKey('after-anchor');

  /// The list's padding above its first message and below its last.
  static const _foot = 14.0;

  /// One half of the list: the entry [at] gives for each of its [count] places,
  /// keeping its widget, and what it holds, as others come and go around it.
  Widget _rowSliver(
    List<ChatEntry> entries, {
    required int count,
    required int Function(int) at,
    required Widget Function(BuildContext, int) row,
  }) => _HeldSliverList(
    holding: () => !_pinned,
    delegate: SliverChildBuilderDelegate(
      (context, k) => row(context, at(k)),
      childCount: count,
      findChildIndexCallback: (key) {
        if (key is! ObjectKey) return null;
        final i = entries.indexOf(key.value! as ChatEntry);
        if (i < 0) return null;
        // The place [i] has in this half, the inverse of [at].
        final k = at(0) <= at(1) ? i - at(0) : at(0) - i;
        return k < 0 || k >= count ? null : k;
      },
    ),
  );

  /// The boxes of the messages built now, by message.
  final Map<ChatEntry, RenderBox> _boxes = {};

  /// What the reader is looking at: the first message still on show and how
  /// far below the top of the list it starts. Kept for the next time.
  ({ChatEntry entry, double top})? _anchor;

  double? _listTop() {
    final box = _scroll.hasClients
        ? _scroll.position.context.notificationContext?.findRenderObject()
        : null;
    return box is RenderBox && box.attached
        ? box.localToGlobal(Offset.zero).dy
        : null;
  }

  /// After each frame: notes what the reader is looking at, and the prompt
  /// they are under. Registered again from itself, so it follows every frame
  /// there is and asks for none.
  void _frameTick() {
    if (!mounted) return;
    _wantOlder();
    _noteAnchor();
    _notePin();
    WidgetsBinding.instance.addPostFrameCallback((_) => _frameTick());
  }

  /// Notes the message at the top of the view, from the layout just done.
  void _noteAnchor() {
    _anchor = null;
    if (_pinned ||
        _sticking ||
        _restoring ||
        _target != null ||
        !_scroll.hasClients) {
      return;
    }
    final top = _listTop();
    if (top == null) return;
    ({ChatEntry entry, double top})? best;
    for (final row in _rows(top)) {
      final y = row.y;
      if (y + row.height <= 0) continue;
      // The first message that starts on show; one that began above the top
      // is not what is being read, and its own top does not move when its
      // bottom does. Only when none starts on show (a message as tall as the
      // view) is the one crossing the top taken.
      final starts = y >= -0.5;
      final bestStarts = best != null && best.top >= -0.5;
      final better = best == null
          ? true
          : starts
          ? (!bestStarts || y < best.top)
          : (!bestStarts && y > best.top);
      if (better) best = (entry: row.entry, top: y);
    }
    _anchor = best;
  }

  // --- The pinned prompt ---------------------------------------------------

  /// The box of [entry]'s row where the list holds it now. Null for one not
  /// built, and for one kept alive off the list: it is still attached and sized,
  /// but its place reads as not a number.
  RenderBox? _placed(ChatEntry entry) {
    final box = _boxes[entry];
    if (box == null || !box.attached || !box.hasSize) return null;
    RenderObject? r = box;
    while (r != null && r.parentData is! SliverMultiBoxAdaptorParentData) {
      r = r.parent;
    }
    final data = r?.parentData;
    return data is SliverMultiBoxAdaptorParentData && data.keptAlive
        ? null
        : box;
  }

  /// The rows built and on the list now, each with how far below [top] it
  /// starts.
  Iterable<({ChatEntry entry, double y, double height})> _rows(
    double top,
  ) sync* {
    for (final entry in _boxes.keys) {
      final box = _placed(entry);
      if (box == null) continue;
      yield (
        entry: entry,
        y: box.localToGlobal(Offset.zero).dy - top,
        height: box.size.height,
      );
    }
  }

  /// After each frame: which prompt the view is under. Only the rows built are
  /// measured; the prompts around them are found in the entries.
  void _notePin() {
    final top = _listTop();
    final jump = _jump;
    // While a jump is walking there, the pin already says where it goes.
    if (top == null || (jump != null && _restoring)) return;
    ChatEntry? first;
    var firstTop = double.infinity;
    double? jumpTop;
    for (final row in _rows(top)) {
      if (identical(row.entry, jump?.entry)) jumpTop = row.y;
      if (row.y + row.height > 0.5 && row.y < firstTop) {
        first = row.entry;
        firstTop = row.y;
      }
    }
    final at = first == null ? -1 : _shown.indexOf(first);
    if (at < 0) {
      _pin.value = null;
      return;
    }
    // Scrolled, or moved by what arrived: the jump is over.
    if (jump != null &&
        (jumpTop == null ||
            jump.top == null ||
            (jumpTop - jump.top!).abs() >= 1)) {
      _jump = null;
    }
    _pin.value = pinFor(
      _shown,
      first: at,
      firstTop: firstTop,
      jumped: _jump?.entry,
      more: _chat?.moreBefore ?? false,
    );
  }

  /// How far up the pinned line is pushed: the next prompt's top takes it.
  double _pinPush(ChatEntry pinned, double height) {
    final top = _listTop();
    if (top == null) return 0;
    var push = 0.0;
    for (final row in _rows(top)) {
      if (row.y < -0.5 || promptOf(row.entry) == null) continue;
      // Itself back on screen: nothing to say for it.
      if (identical(row.entry, pinned)) return -height;
      push = math.min(push, math.max(-height, row.y - height));
    }
    return push;
  }

  /// Brings [prompt] to the top of the view.
  void _jumpToPrompt(ChatEntry prompt) {
    final at = _shown.indexOf(prompt);
    if (at < 0 || !_scroll.hasClients) return;
    ChatEntry? previous;
    var gap = false;
    for (var k = at - 1; k >= 0; k--) {
      if (_shown[k] is ChatHole) {
        gap = true;
        break;
      }
      if (promptOf(_shown[k]) != null) {
        previous = _shown[k];
        break;
      }
    }
    ChatEntry? next;
    for (var k = at + 1; k < _shown.length; k++) {
      if (promptOf(_shown[k]) != null) {
        next = _shown[k];
        break;
      }
    }

    setState(() {
      if (_pinned) _baseSaid = _saidCount();
      _pinned = false;
    });
    _letGo();
    _anchor = null;
    _jump = (entry: prompt, top: null);
    // So that ↑ pressed again on the way goes on from here.
    _pin.value = (
      shown: true,
      pinned: null,
      previous: previous,
      next: next,
      earlier: previous == null && (gap || (_chat?.moreBefore ?? false))
          ? prompt
          : null,
    );
    _restoring = true;
    _restoreTo(
      prompt,
      0,
      0,
      walk: ++_walk,
      done: (reached, top) => _jump = (entry: reached, top: top),
    );
  }

  /// The reader took the view in hand, or sent it elsewhere: the walk to a
  /// search match, the reading of its page and ↑'s of older ones let go of it.
  void _letGo() {
    _target = null;
    _lookBacks++;
    _lookingBack.value = false;
  }

  /// ↑ where the prompt before [from] is in a gap or a page not read yet: it
  /// is read until the prompt is there, and the view goes to it.
  Future<void> _lookBack(ChatEntry from) async {
    final chat = _chat;
    if (chat == null || _lookingBack.value) return;
    final mine = ++_lookBacks;
    _lookingBack.value = true;
    ChatEntry? found;
    while (found == null) {
      final entries = chat.drawn;
      // Gone, with a conversation read anew: there is nothing to go from.
      final at = entries.indexOf(from);
      ChatHole? hole;
      for (var k = at - 1; k >= 0 && found == null; k--) {
        if (entries[k] is ChatHole) {
          hole = entries[k] as ChatHole;
          break;
        }
        if (promptOf(entries[k]) != null) found = entries[k];
      }
      if (found != null || at < 0 || (hole == null && !chat.moreBefore)) break;
      final read = hole != null
          ? await chat.fillHole(hole, down: false)
          : await chat.loadOlder(asked: true);
      if (!mounted || mine != _lookBacks) return;
      if (!read) {
        showToast(
          context,
          'Earlier messages were not read. Try ↑ again.',
          type: TuiToastType.warning,
          duration: const Duration(seconds: 5),
        );
        break;
      }
    }
    if (found != null) {
      // What was just read is in the list after the next frame.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || mine != _lookBacks) return;
    }
    _lookingBack.value = false;
    if (found != null) _jumpToPrompt(found);
  }

  /// ⌥↑ and ⌥↓ (Alt elsewhere): the prompt before, and after.
  KeyEventResult _jumpKey(KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowUp &&
        key != LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (event is KeyUpEvent ||
        !keys.isAltPressed ||
        keys.isControlPressed ||
        keys.isMetaPressed ||
        keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final state = _pin.value;
    final up = key == LogicalKeyboardKey.arrowUp;
    final to = up ? state?.previous : state?.next;
    if (to != null) {
      _jumpToPrompt(to);
    } else if (up && state?.earlier != null) {
      unawaited(_lookBack(state!.earlier!));
    }
    return KeyEventResult.handled;
  }

  /// The same with no field holding the keys; the composer hears its own, and
  /// a terminal or another field keeps theirs.
  bool _onJumpKey(KeyEvent event) {
    if (!mounted ||
        !WindowKey.of(context) ||
        ModalRoute.of(context)?.isCurrent == false ||
        TuiCovered.of(context) ||
        !TickerMode.getValuesNotifier(context).value.enabled) {
      return false;
    }
    final focus = FocusManager.instance.primaryFocus;
    final at = focus?.context;
    if (focus == _focus ||
        (at != null &&
            (at.widget is EditableText ||
                at.findAncestorWidgetOfExactType<EditableText>() != null ||
                at.findAncestorWidgetOfExactType<AgentTerminalView>() !=
                    null))) {
      return false;
    }
    return _jumpKey(event) == KeyEventResult.handled;
  }

  @override
  void didUpdateWidget(AgentTabView old) {
    super.didUpdateWidget(old);
    final oldKey = _keyOf(old.tabContext);
    if (oldKey != _agentKey) {
      _drafts.unregisterAgentBox(oldKey, _readUnsent);
      _drafts.registerAgentBox(_agentKey, _readUnsent);
      _restoreDraftFor(_agentKey);
    }
    if (old.tabContext.databases != widget.tabContext.databases) {
      old.tabContext.databases?.removeListener(_onDatabases);
      widget.tabContext.databases?.addListener(_onDatabases);
    }
    if (old.tabContext.chat != widget.tabContext.chat) {
      old.tabContext.chat?.removeListener(_onChat);
      _chat?.addListener(_onChat);
      _seen = 0;
      _anchorId = null;
      _count = 0;
      _jump = null;
      _pin.value = null;
      _letGo();
      // A match still being read was the old conversation's: this one is
      // followed at its end.
      if (_revealing != null) _pinned = true;
    }
    if (old.tabContext.revealUuid != widget.tabContext.revealUuid ||
        old.tabContext.chat != widget.tabContext.chat) {
      _maybeReveal();
    }
    // A chat that came after the view has something to show.
    _applySaved();
  }

  String? _revealing;

  void _maybeReveal() {
    final uuid = widget.tabContext.revealUuid;
    final chat = _chat;
    if (uuid == null || chat == null || _revealing == uuid) return;
    _revealing = uuid;
    // Going to a message, not to the end: nothing brings the view down.
    _letGo();
    _pinned = false;
    final mine = _lookBacks;
    unawaited(() async {
      // This runs from a build: everything below waits for it to end.
      await null;
      if (!mounted) return;
      // An entry's own id, or the uuid of one still to be read.
      var entry = chat.entryOfId(uuid);
      final found = entry != null || await chat.reveal(uuid);
      if (!mounted) return;
      entry ??= chat.entryOfUuid(uuid);
      if (mine != _lookBacks) {
        // Taken while the page was read: where the view is now says whether
        // new output is followed.
        _onScroll();
      } else if (found && entry != null) {
        final at = entry;
        setState(() {
          _pinned = false;
          _target = at;
        });
        _seek(at, 0);
      }
      // The same message can be asked for again.
      _revealing = null;
      widget.tabContext.onRevealed?.call();
    }());
  }

  /// Where the row [at] of [count] is likely to be.
  static double _guess(ScrollPosition p, int at, int count) => count <= 1
      ? p.minScrollExtent
      : p.minScrollExtent +
            (p.maxScrollExtent - p.minScrollExtent) * at / (count - 1);

  /// Steps a walk may take: far more than any conversation needs, so that a
  /// list that never settles does not walk for ever.
  static const _walkLimit = 600;

  /// Moves the list towards the row [at] of [_shown], which it does not hold.
  /// The first step jumps to where the row should be, the next ones go on by
  /// most of a view, the way it is from the rows on the list: a row kept alive
  /// off it says nothing of where the list is. False at an end of the list,
  /// where there is nowhere left to go.
  bool _stepToward(int at, {required bool guess}) {
    final p = _scroll.position;
    final on = {
      for (final e in _boxes.keys)
        if (_placed(e) != null) e,
    };
    final first = _shown.indexWhere(on.contains);
    final to =
        (guess || first < 0
                ? _guess(p, at, _shown.length)
                : p.pixels + p.viewportDimension * (at < first ? -0.8 : 0.8))
            .clamp(p.minScrollExtent, p.maxScrollExtent);
    if (!guess && (to - p.pixels).abs() < 0.5) return false;
    p.jumpTo(to);
    return true;
  }

  /// Brings [entry] on screen: a list built as it is scrolled does not know
  /// where a row is, so it walks there until the row is on it, then scrolls it
  /// into view.
  void _seek(ChatEntry entry, int tries) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || _target != entry) return;
      final box = _placed(entry);
      if (box != null) {
        unawaited(
          _scroll.position
              .ensureVisible(
                box,
                alignment: 0.15,
                duration: const Duration(milliseconds: 150),
              )
              .whenComplete(() {
                // There: from here the place is the reader's own again. A
                // match at the end took no scroll to say it is followed.
                if (!mounted || _target != entry) return;
                setState(() => _target = null);
                _onScroll();
              }),
        );
        setState(() => _flash = entry);
        _flashTimer?.cancel();
        _flashTimer = Timer(const Duration(milliseconds: 1600), () {
          if (mounted) setState(() => _flash = null);
        });
        return;
      }
      final at = _shown.indexOf(entry);
      // Not drawn yet: waited for.
      if (tries > _walkLimit ||
          at >= 0 && !_stepToward(at, guess: tries == 0)) {
        _target = null;
        return;
      }
      setState(() {});
      _seek(entry, tries + 1);
    });
  }

  @override
  void dispose() {
    _boundDrafts?.unregisterAgentBox(_agentKey, _readUnsent);
    attachTick.removeListener(_saveDraft);
    HardwareKeyboard.instance.removeHandler(_onTypeKey);
    HardwareKeyboard.instance.removeHandler(_onJumpKey);
    _pin.dispose();
    _lookingBack.dispose();
    HardwareKeyboard.instance.removeHandler(_onStopKey);
    FocusManager.instance.removeEarlyKeyEventHandler(_onAskKey);
    FocusManager.instance.removeEarlyKeyEventHandler(_onPageKey);
    _chat?.removeListener(_onChat);
    widget.tabContext.databases?.removeListener(_onDatabases);
    _flashTimer?.cancel();
    _saveTimer?.cancel();
    unawaited(_saveScroll());
    _dictation.dispose();
    _text.removeListener(_onText);
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _chord?.cancel();
    _text.dispose();
    _focus.dispose();
    _ownDrafts?.clear();
    super.dispose();
  }

  /// Whether the composer is on screen: set by each build.
  bool _composerShown = false;

  /// Typing with nothing in the window taking text goes into the composer, as
  /// in a chat app: the key is heard before any widget, the composer takes the
  /// focus and gets the character itself (with no text field focused there is
  /// no input connection for the platform to commit it to). Shortcuts, Enter,
  /// Esc, Tab and the arrows keep their meaning; so does typing in a terminal,
  /// a dialog or any other field.
  bool _onTypeKey(KeyEvent event) {
    // Kept in the card while another tab shows: nothing is typed into it.
    if (event is! KeyDownEvent ||
        !mounted ||
        !_composerShown ||
        !TickerMode.getValuesNotifier(context).value.enabled) {
      return false;
    }
    final ch = event.character;
    if (ch == null ||
        ch.isEmpty ||
        ch.codeUnits.any((c) => c < 0x20 || c == 0x7f)) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) {
      return false;
    }
    if (!WindowKey.of(context) ||
        TuiCovered.of(context) ||
        ModalRoute.of(context)?.isCurrent == false) {
      return false;
    }
    final focus = FocusManager.instance.primaryFocus;
    final at = focus?.context;
    if (focus == _focus) return false;
    // Space on a card's button is that button's.
    if (ch == ' ' && at?.findAncestorStateOfType<AskGate>() != null) {
      return false;
    }
    if (at != null &&
        (at.widget is EditableText ||
            at.findAncestorWidgetOfExactType<EditableText>() != null ||
            at.findAncestorWidgetOfExactType<AgentTerminalView>() != null ||
            OwnKeys.holds(at))) {
      return false;
    }
    // At the end, as a chat app does.
    final v = _text.value;
    _text.value = TextEditingValue(
      text: v.text + ch,
      selection: TextSelection.collapsed(offset: v.text.length + ch.length),
    );
    _focus.requestFocus();
    return true;
  }

  // --- Stop ------------------------------------------------------------------

  /// Nothing written and nothing attached: the button stops rather than sends.
  bool get _composerEmpty => _text.text.trim().isEmpty && attached.isEmpty;

  /// Refusals of a Stop already answered with the Update needed dialog.
  int _stopRefused = 0;

  /// The dialog about the helpers a Stop would end is open.
  bool _confirmingStop = false;

  /// The dialog confirming a forced backend switch is open.
  bool _confirmingSwitch = false;

  /// Last backend switch error already surfaced in a toast.
  String? _shownSwitchError;

  /// Esc stops the turn, as in Claude Code, unless it is in the composer with
  /// something written (where it closes the lists and leaves the history), in
  /// another field being typed into, or in a terminal.
  bool _onStopKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !mounted ||
        !_composerShown ||
        !(_chat?.working ?? false) && !_dictation.busy) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed ||
        keys.isControlPressed ||
        keys.isMetaPressed ||
        keys.isAltPressed) {
      return false;
    }
    if (!Visibility.of(context) ||
        TuiCovered.of(context) ||
        !WindowKey.of(context) ||
        ModalRoute.of(context)?.isCurrent == false) {
      return false;
    }
    // A card waiting where the keys are: its Esc denies, and the turn goes on.
    if (_askTarget()?.gate.onScreen ?? false) return false;
    final focus = FocusManager.instance.primaryFocus;
    final at = focus?.context;
    if (focus == _focus) {
      final composing = _text.value.composing;
      if (!_composerEmpty || composing.isValid && !composing.isCollapsed) {
        return false;
      }
    } else if (at != null) {
      final field = at.widget is EditableText
          ? at.widget as EditableText
          : at.findAncestorWidgetOfExactType<EditableText>();
      // Text that is only selected is not a field being typed into.
      if (field != null && !field.readOnly ||
          at.findAncestorWidgetOfExactType<AgentTerminalView>() != null ||
          OwnKeys.holds(at)) {
        return false;
      }
    }
    // Dictating: this Esc ends that, the next one the turn.
    if (_dictation.busy) {
      unawaited(_dictation.finish());
    } else {
      unawaited(_stop());
    }
    return true;
  }

  // --- The keys of a permission card ------------------------------------------

  /// The key being held since it answered or pressed a card, and the event
  /// that did, so one press answers one card, in one of two views side by side.
  static LogicalKeyboardKey? _askHeld;
  static KeyEvent? _askEvent;

  /// The cards with "Tell Claude…" open: the person is writing their answer.
  final _telling = <String>{};

  /// Each card's gate, by its request.
  final _cards = <String, AskGate>{};

  /// This view is in front and nothing is written in its box.
  bool get _askable {
    if (!mounted ||
        !TickerMode.getValuesNotifier(context).value.enabled ||
        !Visibility.of(context) ||
        TuiCovered.of(context) ||
        !WindowKey.of(context) ||
        ModalRoute.of(context)?.isCurrent == false) {
      return false;
    }
    final drawers = Scaffold.maybeOf(context);
    if (drawers != null && (drawers.isDrawerOpen || drawers.isEndDrawerOpen)) {
      return false;
    }
    return _composerEmpty && !_dictation.busy;
  }

  bool _isAbove(BuildContext other) {
    var above = false;
    context.visitAncestorElements((e) {
      above = identical(e, other);
      return !above;
    });
    return above;
  }

  /// The focus is the conversation's: on nothing, on what this view sits in,
  /// or on text selected in it. A control, a field, the box or a terminal
  /// keeps its own keys.
  bool _pageFocus(FocusNode? focus) {
    final at = focus?.context;
    if (focus == null || at == null) return true;
    if (_isAbove(at)) return true;
    if (focus == _focus ||
        focus is FocusScopeNode ||
        at.findAncestorStateOfType<_AgentTabViewState>() != this ||
        at.findAncestorWidgetOfExactType<AgentTerminalView>() != null) {
      return false;
    }
    final field = at.widget is EditableText
        ? at.widget as EditableText
        : at.findAncestorWidgetOfExactType<EditableText>();
    if (field != null) return field.readOnly;
    // Text selected in an answer: the focus is the selection's own, not that of
    // a control inside it.
    var selection = false;
    at.visitAncestorElements((e) {
      if (e.widget is Focus) return false;
      selection = e is StatefulElement && e.state is SelectableRegionState;
      return !selection;
    });
    return selection;
  }

  ChatPermissionRequest? get _oldestAsk => _chat?.entries
      .whereType<ChatPermissionRequest>()
      .where((r) => r.pending)
      .firstOrNull;

  /// The requests waiting, a database's too, and whether dictation runs, as
  /// [AskGate.asks] compares them.
  String _asks() => [
    if (_dictation.busy) 'dictating',
    for (final r in _chat?.entries ?? const [])
      if (r is ChatPermissionRequest && r.pending)
        r.requestId
      else if (r is ChatDbRequest &&
          widget.tabContext.databases?.bridge?.request(r.id)?.state ==
              DbAskState.asking)
        r.id,
  ].join(' ');

  /// A command was opened to be read from its start: the end is not followed
  /// meanwhile, unless that is where the view still is once it has opened.
  void _readFromStart() {
    if (!_pinned) return;
    setState(() => _pinned = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onScroll();
    });
  }

  /// Whom Enter answers, for the hint of [r]'s card.
  EnterFor _keysFor(ChatPermissionRequest r) {
    if (_dictation.busy) return EnterFor.dictating;
    final focus = FocusManager.instance.primaryFocus;
    final at = focus?.context;
    final card = at?.findAncestorWidgetOfExactType<PermissionCard>();
    if (card != null) {
      if (card.request != r) return EnterFor.other;
      final gate = _cards[r.requestId];
      final field = at!.findAncestorWidgetOfExactType<EditableText>();
      if (field?.readOnly == false) return EnterFor.button;
      if (field == null && !(gate?.allows(focus!) ?? false)) {
        return EnterFor.button;
      }
    } else if (!_pageFocus(focus)) {
      return EnterFor.away;
    } else if (_oldestAsk != r) {
      return EnterFor.other;
    }
    return _composerEmpty ? EnterFor.here : EnterFor.words;
  }

  /// The gate whose Allow, or its arrow, has the focus in this view.
  AskGate? _gateAt(FocusNode? focus) {
    final at = focus?.context;
    final gate = at?.findAncestorStateOfType<AskGate>();
    return gate != null &&
            gate.allows(focus!) &&
            at!.findAncestorStateOfType<_AgentTabViewState>() == this
        ? gate
        : null;
  }

  /// The card Enter and Esc answer from where the focus is, or null: the one
  /// holding it, else, with the focus on the conversation, the oldest one.
  ({ChatPermissionRequest request, AskGate gate, bool onButton})? _askTarget() {
    if (!_askable) return null;
    final focus = FocusManager.instance.primaryFocus;
    final at = focus?.context;
    final card = at?.findAncestorWidgetOfExactType<PermissionCard>();
    final ChatPermissionRequest? request;
    var onButton = false;
    if (card != null) {
      final text = at!.findAncestorWidgetOfExactType<EditableText>();
      if (at.findAncestorStateOfType<_AgentTabViewState>() != this ||
          text?.readOnly == false) {
        return null;
      }
      request = card.request;
      onButton = text == null;
    } else {
      if (!_pageFocus(focus)) return null;
      request = _oldestAsk;
      if (_telling.contains(request?.requestId)) return null;
    }
    final gate = _cards[request?.requestId];
    return request != null && request.pending && (gate?.mounted ?? false)
        ? (request: request, gate: gate!, onButton: onButton)
        : null;
  }

  /// The page key the last view scrolled for: with two views side by side it
  /// scrolls one.
  static KeyEvent? _pageEvent;

  /// Page Up and Page Down read the conversation with no mouse, and so a tall
  /// card to its end: from the conversation itself, or from an empty box.
  KeyEventResult _onPageKey(KeyEvent event) {
    final key = event.logicalKey;
    final down = key == LogicalKeyboardKey.pageDown;
    if (!down && key != LogicalKeyboardKey.pageUp ||
        event is KeyUpEvent ||
        identical(event, _pageEvent) ||
        !mounted ||
        !_scroll.hasClients ||
        !TickerMode.getValuesNotifier(context).value.enabled ||
        !Visibility.of(context) ||
        TuiCovered.of(context) ||
        !WindowKey.of(context) ||
        ModalRoute.of(context)?.isCurrent == false) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed ||
        keys.isControlPressed ||
        keys.isMetaPressed ||
        keys.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus == _focus ? !_composerEmpty : !_pageFocus(focus)) {
      return KeyEventResult.ignored;
    }
    _pageEvent = event;
    _letGo();
    final p = _scroll.position;
    final page = p.viewportDimension * (down ? .8 : -.8);
    p.jumpTo((p.pixels + page).clamp(p.minScrollExtent, p.maxScrollExtent));
    return KeyEventResult.handled;
  }

  /// Heard before the focused widget, so that no key allows but through here:
  /// Enter allows and Esc denies the waiting card, and a key that would press
  /// a focused Allow presses it only when the card's gate is open.
  KeyEventResult _onAskKey(KeyEvent event) {
    final key = event.logicalKey;
    final enter =
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    // What presses a focused button.
    final press =
        enter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.gameButtonA;
    final esc = key == LogicalKeyboardKey.escape;
    if (!press && !esc || !mounted) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      if (_askHeld == key) _askHeld = null;
      return KeyEventResult.ignored;
    }
    final gate = _gateAt(FocusManager.instance.primaryFocus);
    if (event is KeyRepeatEvent) {
      return _askHeld == key || gate != null
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (identical(event, _askEvent)) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final modified =
        keys.isShiftPressed ||
        keys.isControlPressed ||
        keys.isMetaPressed ||
        keys.isAltPressed;
    if (gate != null && press) {
      _askHeld = key;
      _askEvent = event;
      // The button presses itself, or the key goes nowhere.
      return !modified && _askable && gate.keyReady()
          ? KeyEventResult.ignored
          : KeyEventResult.handled;
    }
    if (!enter && !esc || modified) return KeyEventResult.ignored;
    final target = _askTarget();
    if (target == null) return KeyEventResult.ignored;
    if (esc && !target.gate.onScreen) return KeyEventResult.ignored;
    _askHeld = key;
    _askEvent = event;
    // A card's Deny and "Tell Claude…" do their own pressing.
    if (enter && target.onButton) return KeyEventResult.ignored;
    if (esc) {
      _answerAsk(target.request, () => _chat!.deny(target.request));
    } else if (target.gate.keyReady()) {
      target.gate.allow();
    }
    // An Enter that may not allow yet goes nowhere.
    return KeyEventResult.handled;
  }

  /// Answers [r]. A focused button of its card goes with it, and the focus
  /// stays on the conversation rather than going back to where it was before.
  bool _answerAsk(ChatPermissionRequest r, bool Function() answer) {
    final focus = FocusManager.instance.primaryFocus;
    final held =
        focus?.context
            ?.findAncestorWidgetOfExactType<PermissionCard>()
            ?.request ==
        r;
    final sent = answer();
    if (!sent) {
      showToast(
        context,
        'Not sent: not attached to the agent yet.',
        type: TuiToastType.warning,
      );
    } else if (held) {
      focus!.unfocus();
    }
    return sent;
  }

  /// Stops the turn, asking first when that would also end sub-agents working
  /// in the background.
  Future<void> _stop() async {
    final chat = _chat;
    if (chat == null || !chat.working || _confirmingStop) return;
    final helpers = _helperNames(chat);
    if (helpers.isNotEmpty) {
      // The turn may have ended while the question was open.
      if (!await _okToEnd(helpers) || !chat.working) return;
    }
    if (!chat.interrupt() && mounted) {
      showToast(
        context,
        'Not stopped: not attached to the agent yet.',
        type: TuiToastType.warning,
      );
    }
  }

  /// Asks before a turn's end takes the sub-agents in the background with it.
  Future<bool> _okToEnd(List<String> helpers) async {
    _confirmingStop = true;
    final yes = await confirmStop(context, helpers);
    _confirmingStop = false;
    return yes && mounted;
  }

  /// Switches the running agent's backend mid-conversation, showing the
  /// hands-off popup when in-process subagents are running (#1424) or confirming
  /// when other background jobs are active.
  Future<void> _switchBackend(String target, {bool force = false}) async {
    final chat = _chat;
    if (chat == null || _confirmingSwitch) return;
    if (!chat.canChange ||
        !chat.supportsSwitchBackend ||
        chat.working ||
        _oldestAsk != null ||
        chat.switchingBackend) {
      return;
    }
    if (!force && chat.runningSubAgents.isNotEmpty) {
      _confirmingSwitch = true;
      final limit = chat.limit;
      final limitWaiting = limit?.waiting == true;
      final limitReason = limitWaiting
          ? 'Rate limit active${limit!.window.isNotEmpty ? ' (${limit.window})' : ''} — outgoing backend cannot spend tokens to wrap up.'
          : null;
      await showAgentSwitchDialog(
        context,
        fromBackend: chat.backend,
        toBackend: target,
        runningSubAgents: chat.runningSubAgents,
        limitWaiting: limitWaiting,
        limitReason: limitReason,
        chat: chat,
      );
      _confirmingSwitch = false;
      return;
    }
    var useForce = force;
    if (!useForce && chat.runningHelpers.isNotEmpty) {
      final ok = await _confirmForceSwitch();
      if (!ok) return;
      useForce = true;
    }
    await chat.switchBackend(target, force: useForce);
  }

  Future<bool> _confirmForceSwitch({String? detail}) async {
    if (!mounted || _confirmingSwitch) return false;
    _confirmingSwitch = true;
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Switch backend',
      message:
          'Subagents or background jobs are still running and will stop if '
          'you switch now. Switch anyway?',
      detail: detail,
      confirmLabel: 'Switch anyway',
      cancelLabel: 'Cancel',
      cancelDefault: true,
    );
    _confirmingSwitch = false;
    return ok && mounted;
  }

  Future<void> _handleForceSwitchPrompt(String target, String reason) async {
    final ok = await _confirmForceSwitch(detail: reason);
    if (!ok) return;
    await _switchBackend(target, force: true);
  }

  /// Jumps the wait for [queued]: the CLI's send-now, which leaves helpers
  /// running. Where the host's relay or Claude is from before it, it is a Stop
  /// and asks as one does.
  Future<void> _sendNow(ChatEntry queued) async {
    final chat = _chat;
    if (chat == null || _confirmingStop) return;
    if (!chat.sendNowKeepsHelpers && chat.runningHelpers.isNotEmpty) {
      final ok = await _okToEnd(_helperNames(chat));
      if (!ok || !chat.isQueued(queued)) return;
    }
    if (!chat.sendNow(queued) && mounted) {
      showToast(
        context,
        'Not sent now: not attached to the agent yet.',
        type: TuiToastType.warning,
      );
    }
  }

  /// Takes [queued] out of Claude's queue, to be edited.
  void _takeBack(ChatEntry queued) {
    if (!(_chat?.takeBack(queued) ?? true) && mounted) {
      showToast(
        context,
        'Not taken back: not attached to the agent yet.',
        type: TuiToastType.warning,
      );
    }
    _focus.requestFocus();
  }

  void _showTakenBack() {
    final chat = _chat;
    if (!mounted || chat == null) return;
    for (
      var answer = chat.nextTakeBack();
      answer != null;
      answer = chat.nextTakeBack()
    ) {
      if (answer.refused case final why?) {
        showToast(context, why, type: TuiToastType.warning);
      } else {
        _putBack(chat, answer);
      }
    }
  }

  /// Puts a message taken back in the box at once, above what is there with an
  /// empty line between, its pictures and files attached again. A picture the
  /// echo left out is a chip still loading.
  void _putBack(AgentChat chat, TakeBack taken) {
    // A send that waits was not pressed on these words: they are not sent
    // unread, and it is pressed again.
    attachGate.cancel();
    final back = <ComposerAttachment>[];
    var count = 0;
    for (final message in taken.said) {
      for (final p in message.pictures) {
        final name = 'picture ${++count}';
        final bytes = p.bytes;
        if (bytes != null) {
          final image = AttachedImage(
            name: name,
            mediaType: imageMediaType(bytes) ?? 'image/png',
            bytes: bytes,
          );
          back.add(ComposerAttachment.picture(image)..number = count);
          continue;
        }
        final chip = ComposerAttachment.loading(name)..number = count;
        back.add(chip);
        final read = switch (p.ref) {
          final ref? => chat.retryPicture(ref),
          null => Future<Uint8List?>.value(),
        };
        unawaited(
          read.timeout(_pictureWait, onTimeout: () => null).then(chip.fill),
        );
        // Bytes that come after it was given up still fill the chip.
        unawaited(
          read.then((bytes) {
            if (bytes == null) return;
            chip.fill(bytes);
            if (!mounted) return;
            setState(() {});
            attachTick.poke();
          }),
        );
        _awaitPicture(chip);
      }
    }
    final token = RegExp(r'\[image(\d+)\]');
    var words = taken.said.map((m) => m.text).join('\n');
    final unnamed = [
      for (var n = 1; n <= count; n++)
        if (!words.contains('[image$n]')) '[image$n] ',
    ];
    words = '${unnamed.join()}$words';
    for (final path in uploadMentions(words)) {
      if (attached.any((a) => a.mention == '@$path')) continue;
      final leaf = path.split('/').last;
      back.add(
        ComposerAttachment.file(
          // Without the stamp the upload put before the name.
          name: leaf.substring(leaf.indexOf('-') + 1),
          size: null,
          mention: '@$path',
        )..remotePath = path,
      );
    }
    // The pictures already in the box are numbered after these.
    final held = {
      for (final a in attached)
        if (a.isPicture) a.number,
    };
    final rest = _text.text.replaceAllMapped(token, (m) {
      final n = int.parse(m[1]!);
      return held.contains(n) ? '[image${n + count}]' : m[0]!;
    });
    for (final a in attached) {
      if (a.isPicture) a.number += count;
    }
    _put((
      text: rest.trim().isEmpty ? words : '$words\n\n$rest',
      attached: [...back, ...attached],
    ), atEnd: true);
    setState(() {});
  }

  static const _pictureWait = Duration(seconds: 20);

  /// A send waits for a picture still being read, as for a paste, and does not
  /// go without it. One that cannot be had is said, as a failed upload is: its
  /// chip has no room for the words.
  void _awaitPicture(ComposerAttachment chip) => unawaited(
    attachGate.hold(() async {
      await chip.settled;
      if (!mounted) return;
      if (chip.error case final why? when attached.contains(chip)) {
        attachGate.fail();
        showToast(
          context,
          why,
          type: TuiToastType.warning,
          duration: const Duration(seconds: 5),
        );
      }
      setState(() {});
      attachTick.poke();
    }),
  );

  List<String> _helperNames(AgentChat chat) => [
    for (final t in chat.runningHelpers)
      _helperName(t.name.isEmpty ? t.description : t.name),
  ];

  /// The first key of ⌃X ⌃S was pressed.
  Timer? _chord;

  /// Ctrl+X then Ctrl+S in the composer sends the last queued message now, as
  /// in Claude Code's terminal. Ctrl+X is left to the field: it still cuts.
  KeyEventResult _sendNowKey(KeyEvent event) {
    final key = event.logicalKey;
    if (event is! KeyDownEvent || _modifierKeys.contains(key)) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final ctrl =
        keys.isControlPressed &&
        !keys.isMetaPressed &&
        !keys.isAltPressed &&
        !keys.isShiftPressed;
    final armed = _chord?.isActive ?? false;
    _chord?.cancel();
    // Not one being taken back: it is not to be sent any more.
    final queued = _chat?.queued.whereType<ChatSaid>().where(
      (e) => !_chat!.isTakingBack(e),
    );
    if (!ctrl || queued == null || queued.isEmpty) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyX) {
      _chord = Timer(const Duration(seconds: 2), () {});
    } else if (armed && key == LogicalKeyboardKey.keyS) {
      unawaited(_sendNow(queued.last));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  static final _modifierKeys = {
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
  };

  static String _helperName(String description) {
    final d = description.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (d.isEmpty) return 'a sub-agent';
    return d.length > 60 ? '${d.substring(0, 60)}…' : d;
  }

  void _onDatabases() {
    if (mounted) setState(() {});
  }

  void _onChat() {
    if (!mounted) return;
    final refused = _chat?.stopUnsupported ?? 0;
    if (refused > _stopRefused) {
      _stopRefused = refused;
      final reload = widget.tabContext.onUpdateNeeded;
      if (reload != null) {
        reload();
      } else {
        showToast(
          context,
          'Not stopped: this agent runs an older helper. Reload the agent.',
          type: TuiToastType.warning,
          duration: const Duration(seconds: 5),
        );
      }
    }
    _applySaved();
    _showTakenBack();
    if (_chat?.takeSwitchForcePrompt() case final prompt?) {
      unawaited(_handleForceSwitchPrompt(prompt.target, prompt.reason));
    }
    final switchErr = _chat?.switchError;
    if (switchErr != null && switchErr != _shownSwitchError) {
      _shownSwitchError = switchErr;
      showToast(
        context,
        switchErr,
        type: TuiToastType.warning,
        duration: const Duration(seconds: 5),
      );
    } else if (switchErr == null) {
      _shownSwitchError = null;
    }
    final n = _chat?.entries.length ?? 0;
    final said = _saidCount();
    if (_pinned || _stickNext) {
      _baseSaid = said;
      _unseen = 0;
      setState(() {});
      // New things, and the last one growing as it is written.
      _stick();
      if (n != _seen) _stickNext = false;
    } else {
      setState(() => _unseen = said > _baseSaid ? said - _baseSaid : 0);
    }
    _seen = n;
  }

  // --- Where the agent was left -------------------------------------------

  String get _scrollKey {
    final t = widget.tabContext;
    return 'sshbox.agent.scroll.${t.session.host.id}.${t.workspace.id}.'
        '${t.tab.id}';
  }

  Future<void> _loadSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_scrollKey);
      if (raw != null) {
        final v = jsonDecode(raw);
        if (v is Map) {
          _saved = (
            bottom: v['bottom'] == true,
            id: v['id'] as String?,
            offset: (v['offset'] as num?)?.toDouble() ?? 0,
            said: (v['said'] as num?)?.toInt() ?? 0,
            seen: v['seen'] as String?,
            sid: v['sid'] as String?,
          );
        }
      }
    } on Object {
      // What cannot be read is no place: the agent opens at its end.
    }
    _savedReady = true;
    if (mounted) _applySaved();
  }

  /// Once, when there is a conversation to show: back to where it was left,
  /// or the end when it was left there, when the place is gone, or when a
  /// search sent here for one message.
  void _applySaved() {
    if (!_savedReady || _restoreDone || !mounted) return;
    final chat = _chat;
    if (chat == null || chat.drawn.isEmpty) return;
    _restoreDone = true;
    // What was kept of another conversation under the same names is not this
    // one's place.
    final other =
        _saved?.sid != null &&
        chat.sessionId != null &&
        _saved!.sid != chat.sessionId;
    final saved = other ? null : _saved;
    final entry = saved == null || saved.bottom || saved.id == null
        ? null
        : chat.entryOfId(saved.id!);
    // Left further back than what is loaded: its page is read in first.
    final id = saved?.id;
    final earlier =
        saved != null &&
        !saved.bottom &&
        entry == null &&
        id != null &&
        id.startsWith('u:') &&
        chat.moreBefore;
    if (saved == null ||
        (entry == null && !earlier) ||
        widget.tabContext.revealUuid != null) {
      _stick();
      return;
    }
    void unseen() {
      final after = _saidAfter(saved.seen);
      if (after != null) {
        _baseSaid = _saidCount() - after;
        _unseen = after;
        return;
      }
      _baseSaid = saved.said;
      final now = _saidCount();
      _unseen = now > saved.said ? now - saved.said : 0;
    }

    setState(() {
      _pinned = false;
      unseen();
    });
    _restoring = true;
    final walk = ++_walk;
    if (entry != null) {
      _restoreTo(entry, saved.offset, 0, walk: walk);
      return;
    }
    final mine = _lookBacks;
    unawaited(() async {
      // `u:<uuid>`, with `#n` for a message's later blocks.
      final uuid = id!.substring(2).split('#').first;
      await chat.reveal(uuid);
      if (!mounted || walk != _walk) return;
      if (mine != _lookBacks) {
        // Taken while the page was read: where the view is now says whether
        // new output is followed.
        _restoring = false;
        _onScroll();
        return;
      }
      final found = chat.entryOfId(id) ?? chat.entryOfUuid(uuid);
      if (found == null) {
        _restoring = false;
        setState(() => _pinned = true);
        _stick();
        return;
      }
      setState(unseen);
      _restoreTo(found, saved.offset, 0, walk: walk);
    }());
  }

  /// Walks the list to [entry] as [_seek] does, then puts it [offset] below
  /// the top of the view. The [tries] of the walk and the [moves] that settle
  /// it there are counted apart: a long walk, in a short and narrow view, is
  /// no reason to stop one move short of the place. Where the conversation was
  /// read again on the way, the same message (by [id]) is walked to.
  void _restoreTo(
    ChatEntry entry,
    double offset,
    int tries, {
    required int walk,
    String? id,
    int moves = 0,
    void Function(ChatEntry reached, double top)? done,
  }) {
    final name = id ?? _chat?.idOf(entry);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // A newer walk has taken over.
      if (walk != _walk) return;
      if (!mounted || !_scroll.hasClients) {
        _restoring = false;
        return;
      }
      var target = entry;
      var at = _shown.indexOf(target);
      if (at < 0 && name != null) {
        target = _chat?.entryOfId(name) ?? entry;
        at = _shown.indexOf(target);
      }
      final p = _scroll.position;
      final box = _placed(target);
      final top = _listTop();
      if (box != null && top != null) {
        final y = box.localToGlobal(Offset.zero).dy - top;
        final to = (p.pixels + y - offset).clamp(
          p.minScrollExtent,
          p.maxScrollExtent,
        );
        // As near as the list goes: at an end, nothing moves and no frame
        // would come to look again.
        if ((y - offset).abs() < 1 ||
            (to - p.pixels).abs() < 0.5 ||
            moves > 12) {
          _restoring = false;
          done?.call(target, y);
          _onScroll();
          return;
        }
        p.jumpTo(to);
        _restoreTo(
          target,
          offset,
          tries,
          walk: walk,
          id: name,
          moves: moves + 1,
          done: done,
        );
        return;
      }
      if (at < 0 || tries > _walkLimit || !_stepToward(at, guess: tries == 0)) {
        _restoring = false;
        return;
      }
      // A frame is asked for: a guess that lands where the list is draws none.
      setState(() {});
      _restoreTo(
        target,
        offset,
        tries + 1,
        walk: walk,
        id: name,
        moves: moves,
        done: done,
      );
    });
  }

  /// Keeps where the reader is, for the next time this agent opens: the
  /// message at the top of the view and how far down it starts, not a pixel
  /// count, which heights change under; or just "the end".
  Future<void> _saveScroll() async {
    final chat = _chat;
    if (!_savedReady || !_restoreDone || _restoring || chat == null) return;
    final a = _anchor;
    final id = a == null ? null : chat.idOf(a.entry);
    final Map<String, Object?> value;
    if (_pinned || a == null || id == null) {
      value = {'bottom': true};
    } else {
      value = {
        'bottom': false,
        'id': id,
        'offset': a.top,
        'said': _baseSaid,
        'seen': ?_seenSaid(),
        'sid': chat.sessionId,
      };
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_scrollKey, jsonEncode(value));
    } on Object {
      // Nothing kept is nothing lost but a place.
    }
  }

  void _saveSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), _saveScroll);
  }

  // --- Attachments and @ --------------------------------------------------

  List<String> get _mentionMatches =>
      _projectFiles?.matching(_mention?.query ?? '') ?? const [];

  bool get _mentionOpen => _mention != null && _attachable;

  bool get _attachable => _chat != null && widget.tabContext.chat != null;

  @override
  TextEditingController get attachText => _text;
  @override
  FileBrowser? get attachFiles => widget.tabContext.files;
  @override
  Future<String> Function(String command)? get attachRun =>
      widget.tabContext.run;
  @override
  String get attachHost => widget.tabContext.session.host.displayName;
  @override
  String get attachProject => widget.tabContext.project.path;
  @override
  String? get attachBlocked =>
      _attachable ? null : 'Not attached to the agent yet.';
  @override
  Future<List<({String path, String name})>> Function()? get attachPicker =>
      widget.tabContext.pickFiles ?? agentPickFilesOverride;
  @override
  Future<({String path, String name})?> Function() get attachClipboard =>
      widget.tabContext.clipboardPicture ?? clipboardImage;

  @override
  void attachmentsChanged({bool added = false}) {
    super.attachmentsChanged(added: added);
    _saveDraft();
  }

  void _onText() {
    syncAttachTokens();
    _saveDraft();
    final sel = _text.selection;
    final at = sel.isValid && sel.isCollapsed
        ? mentionAt(_text.text, sel.baseOffset)
        : null;
    final changed =
        at?.start != _mention?.start ||
        at?.query != _mention?.query ||
        (at == null) != (_mention == null);
    if (!changed) return;
    setState(() {
      _mention = at;
      _mentionAt = 0;
    });
    if (at != null && _projectFiles == null && !_filesLoading) _loadFiles();
  }

  Future<void> _loadFiles() async {
    final run = widget.tabContext.run;
    if (run == null) {
      setState(() => _filesError = 'this host cannot list files');
      return;
    }
    setState(() {
      _filesLoading = true;
      _filesError = null;
    });
    try {
      final out = await run(
        AgentCommands.files(widget.tabContext.project.path),
      );
      if (!mounted) return;
      setState(() => _projectFiles = ProjectFiles.parse(out));
    } on Object catch (error) {
      if (mounted) setState(() => _filesError = '$error');
    } finally {
      if (mounted) setState(() => _filesLoading = false);
    }
  }

  void _pickMention(String path) {
    final m = _mention;
    if (m == null) return;
    final value = applyMention(_text.value, m, path);
    _text.value = value;
    _focus.requestFocus();
  }

  /// ↑ ↓ Enter Tab Esc while `@` is open, as the slash list takes them.
  KeyEventResult _onMentionKey(FocusNode node, KeyEvent event) {
    if (!_mentionOpen || event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      setState(() => _mention = null);
      return KeyEventResult.handled;
    }
    final matches = _mentionMatches;
    if (matches.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      final step = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
      setState(() => _mentionAt = (_mentionAt + step) % matches.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.tab) {
      _pickMention(matches[_mentionAt.clamp(0, matches.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // --- Prompt history, as Claude Code's own ↑ ------------------------------

  /// Where in [_prompts] the box is, or null when it holds what is being
  /// written. That, and a recalled prompt as it was left, edits and all, are
  /// kept until the reader is back or has sent something.
  int? _recall;
  _Held? _draft;
  TextSelection? _draftSelection;
  final Map<int, _Held> _edited = {};

  /// The earlier sessions' prompts as they were when the walk began: one
  /// arriving late would move every place in [_prompts].
  List<String> _past = const [];

  /// This agent's own prompts, oldest first, as every device sees them: what
  /// the user typed, slash commands included, a run of the same prompt once.
  /// What Claude Code wrote itself (a task notification, a meta line) is not
  /// one. Those of its earlier sessions come first.
  List<String> get _prompts {
    final here = <String>[
      for (final e in _chat?.entries ?? const <ChatEntry>[]) ?promptOf(e),
    ];
    if (_recall == null) _past = _chat?.pastPrompts ?? const [];
    // A session left while this device watched is in both: once.
    var both = _past.length < here.length ? _past.length : here.length;
    while (both > 0 &&
        !listEquals(
          _past.sublist(_past.length - both),
          here.sublist(0, both),
        )) {
      both--;
    }
    final out = <String>[];
    for (final p in [..._past, ...here.skip(both)]) {
      // A button's words are not the user's, in an old conversation either.
      if (isRetryMessage(p)) continue;
      if (out.isEmpty || out.last != p) out.add(p);
    }
    return out;
  }

  /// Whether the caret, with nothing selected, stands on the same line of the
  /// box as [offset]: a line as drawn, a wrapped one counting as its own.
  bool _caretOnLineOf(int offset) {
    final selection = _text.selection;
    final box = _focus.context
        ?.findAncestorStateOfType<EditableTextState>()
        ?.renderEditable;
    if (box == null || !selection.isValid || !selection.isCollapsed) {
      return false;
    }
    final caret = box.getLocalRectForCaret(selection.extent);
    final other = box.getLocalRectForCaret(TextPosition(offset: offset));
    return (caret.top - other.top).abs() < caret.height / 2;
  }

  static AgentDraftKey _keyOf(AgentTabContext t) => (
    hostId: t.session.host.id,
    workspaceId: t.workspace.id,
    agentId: t.tab.id,
  );

  AgentDraftKey get _agentKey => _keyOf(widget.tabContext);

  DraftPiece? _readUnsent() => _unsent;

  void _saveDraft() {
    if (_restoringDraft) return;
    _drafts.setAgent(
      _agentKey,
      SavedAgentDraft(
        text: _text.text,
        selection: _text.selection,
        attached: [...attached],
        recall: _recall,
        underlyingText: _draft?.text,
        underlyingSelection: _draftSelection,
        underlyingAttached: _draft?.attached,
        edited: _edited,
      ),
    );
  }

  void _restoreDraftFor(AgentDraftKey key) {
    final saved = _drafts.getAgent(key);
    _restoringDraft = true;
    final toAwait = <ComposerAttachment>[];
    try {
      _forgetHistory();
      if (saved == null) {
        attached.clear();
        _text.value = TextEditingValue.empty;
        _mention = null;
      } else {
        final kept = <ComposerAttachment>[];
        for (final a in saved.attached) {
          if (a.uploading) {
            // An upload from the previous view stopped updating it on dispose.
            if (a.localPath != null) {
              a
                ..uploading = false
                ..error = 'Upload was interrupted.';
              kept.add(a);
            }
          } else {
            kept.add(a);
            if (a.loading) toAwait.add(a);
          }
        }
        // First, so that tokens in the restored text find their attachments.
        attached
          ..clear()
          ..addAll(kept);
        final len = saved.text.length;
        final sel = saved.selection.isValid
            ? TextSelection(
                baseOffset: saved.selection.baseOffset.clamp(0, len),
                extentOffset: saved.selection.extentOffset.clamp(0, len),
              )
            : TextSelection.collapsed(offset: len);
        _text.value = TextEditingValue(text: saved.text, selection: sel);
        _mention = null;
        if (saved.recall != null) {
          _recall = saved.recall;
          if (saved.underlyingText != null ||
              saved.underlyingAttached != null) {
            _draft = (
              text: saved.underlyingText ?? '',
              attached: [...saved.underlyingAttached ?? const []],
            );
            _draftSelection = saved.underlyingSelection;
          }
          _edited.addAll(saved.edited);
        }
      }
    } finally {
      _restoringDraft = false;
    }
    attachTick.poke();
    toAwait.forEach(_awaitPicture);
  }

  /// What is written here and not sent; null with nothing. While an earlier
  /// prompt is recalled, that is what was being written before it, else the
  /// recalled one as edited.
  _Held? get _unsent {
    bool holds(_Held h) =>
        h.text.trim().isNotEmpty || h.attached.any((a) => a.error == null);
    final here = (text: _text.text, attached: [...attached]);
    final at = _recall;
    if (at == null) return holds(here) ? here : null;
    if (_draft case final draft? when holds(draft)) return draft;
    final all = _prompts;
    final edited = at >= all.length || here.text != all[at];
    return edited && holds(here) ? here : null;
  }

  /// Puts prompt [to] in the box, or for null the draft, keeping what is
  /// there now: its text and what is attached to it.
  void _step(int? to, List<String> all, {required bool atEnd}) {
    final here = (text: _text.text, attached: [...attached]);
    if (_recall == null) {
      _draft = here;
      _draftSelection = _text.selection;
    } else {
      _edited[_recall!] = here;
    }
    final there = to == null
        ? _draft!
        : _edited[to] ?? (text: all[to], attached: const []);
    _recall = to;
    if (to == null) _forgetHistory();
    _put(there, atEnd: atEnd);
    _saveDraft();
    setState(() {});
  }

  void _put(_Held held, {required bool atEnd, TextSelection? selection}) {
    // First, so that the text's tokens find what they name.
    attached
      ..clear()
      ..addAll(held.attached);
    final len = held.text.length;
    final sel = selection != null && selection.isValid
        ? TextSelection(
            baseOffset: selection.baseOffset.clamp(0, len),
            extentOffset: selection.extentOffset.clamp(0, len),
          )
        : TextSelection.collapsed(offset: atEnd ? len : 0);
    _text.value = TextEditingValue(text: held.text, selection: sel);
    attachTick.poke();
  }

  void _forgetHistory() {
    _recall = null;
    _draft = null;
    _draftSelection = null;
    _edited.clear();
  }

  /// ↑ ↓ and Esc as the CLI has them; null for a key that is not these now.
  KeyEventResult? _historyKey(KeyEvent event, LogicalKeyboardKey key) {
    if (_mentionOpen) return null;
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed ||
        keys.isControlPressed ||
        keys.isMetaPressed ||
        keys.isAltPressed) {
      return null;
    }
    final composing = _text.value.composing;
    if (composing.isValid && !composing.isCollapsed) return null;
    // An upload writes its path into the box when it is done, and a waiting
    // send takes what is there: the box stays.
    if (attachGate.waiting || attached.any((a) => a.uploading)) return null;
    final at = _recall;
    if (key == LogicalKeyboardKey.escape && at != null) {
      // Over an edit Esc is not history: what was typed stays.
      final all = _prompts;
      if (at >= all.length || _text.text != all[at]) return null;
      if (event is KeyDownEvent) _step(null, all, atEnd: true);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp && at == null && _caretOnLineOf(0)) {
      // A queued message comes back first; the history once none waits.
      final queued = _chat?.toTakeBack;
      if (queued != null || (_chat?.takingBack ?? false)) {
        if (event is KeyDownEvent && queued != null) _takeBack(queued);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.arrowUp && _caretOnLineOf(0)) {
      final all = _prompts;
      final from = at ?? all.length;
      if (from <= 0) return null;
      if (event is KeyDownEvent) _step(from - 1, all, atEnd: false);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown &&
        at != null &&
        _caretOnLineOf(_text.text.length)) {
      if (event is KeyDownEvent) {
        final all = _prompts;
        _step(at + 1 < all.length ? at + 1 : null, all, atEnd: true);
      }
      return KeyEventResult.handled;
    }
    return null;
  }

  /// The composer's box, which the history card opens over.
  final _composerKey = GlobalKey();

  static final _pictureTag = RegExp(r'[ \t]*\[(image\d+|Image #\d+)\][ \t]*');

  /// A prompt as the history list says it: its words first, and "Picture" for
  /// what went as pictures.
  static String _promptRow(String text) {
    if (!text.contains(_pictureTag)) return text;
    final words = text.replaceAll(_pictureTag, ' ').trim();
    return words.isEmpty ? 'Picture' : '$words · Picture';
  }

  /// The history list a phone opens, where there is no ↑.
  Future<void> _historyList() async {
    final anchor = _composerKey.currentContext;
    if (anchor == null) return;
    final all = _prompts;
    // A message being taken back goes into the box as it is now.
    if (all.isEmpty ||
        attachGate.waiting ||
        (_chat?.takingBack ?? false) ||
        attached.any((a) => a.uploading)) {
      return;
    }
    // A phone has no ↓ to come back by: what was being written is listed too,
    // from the box itself before anything was recalled.
    final draft = _recall == null
        ? (text: _text.text, attached: [...attached])
        : _draft;
    // A prompt's place in [all], or -1 for the draft.
    final picked = await showTuiPickCard<int>(
      context,
      anchor: anchor,
      title: 'PROMPT HISTORY',
      cardKey: const ValueKey('history-list'),
      rows: [
        if (draft != null &&
            (draft.text.isNotEmpty || draft.attached.isNotEmpty))
          (
            key: const ValueKey('history-draft'),
            value: -1,
            text: 'Your draft: ${_promptRow(draft.text)}',
            accent: true,
          ),
        for (final (i, text) in all.reversed.take(30).indexed)
          (
            key: ValueKey('history-$i'),
            value: all.length - 1 - i,
            text: _promptRow(text),
            accent: false,
          ),
      ],
    );
    if (picked == null || !mounted) return;
    // Nothing was recalled: the draft is in the box still.
    if (picked >= 0 || _recall != null) {
      _step(picked < 0 ? null : picked, all, atEnd: true);
    }
    _focus.requestFocus();
  }

  /// Enter sends and Shift+Enter makes a new line, wherever the box has the
  /// focus; the slash and `@` lists below this have had their word first.
  KeyEventResult _onEnterKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_focus.hasFocus) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // A message of several lines keeps ⌥↑ ⌥↓ for itself.
    if (!_text.text.contains('\n') &&
        !_mentionOpen &&
        _jumpKey(event) == KeyEventResult.handled) {
      return KeyEventResult.handled;
    }
    if (_sendNowKey(event) == KeyEventResult.handled) {
      return KeyEventResult.handled;
    }
    final hist = _historyKey(event, key);
    if (hist != null) return hist;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    // A word being composed (an IME) is finished by Enter, not sent.
    final composing = _text.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      insertAtCaret('\n', spaced: false);
    } else if (event is KeyDownEvent) {
      _send();
    }
    return KeyEventResult.handled;
  }

  /// `/login` was typed: shown the sign-in card instead of sending it, which a
  /// stream-json session cannot take.
  bool _loginCard = false;

  /// Runs `claude auth login` (or `agy login --no-browser` for Antigravity)
  /// on the host for the card. When it goes through, the message the card came
  /// up for is sent again.
  void _signIn(AgentChat chat) {
    final t = widget.tabContext;
    final isAgy = chat.backend == AgentBackend.agy;
    final again = chat.notSignedIn ? chat.lastSent : null;
    final host = t.session.host.displayName;
    unawaited(
      signInOf(t.session).start(
        () {
          final command = AgentCommands.login(backend: chat.backend);
          if (t.openChannel != null) return t.openChannel!(command);
          // A terminal of its own, so the CLI reads the code as it does in
          // one; Windows has no such thing for jeansh-agent.
          return t.session.agentOnWindows
              ? t.session.openChannel(command)
              : t.session.openPty(command, columns: 1000);
        },
        onSignedIn: (tokenRemoved) {
          if (again != null) chat.sendAgain(again);
          if (!mounted) return;
          setState(() => _loginCard = false);
          showToast(
            context,
            tokenRemoved
                ? 'Signed in on $host. The token saved there was removed, so '
                      'the new sign-in is used.'
                : isAgy
                ? 'Signed in to Antigravity on $host.'
                : 'Signed in on $host. Its agents are starting again.',
            type: TuiToastType.success,
            duration: const Duration(seconds: 5),
          );
        },
      ),
    );
  }

  void _send() {
    final chat = _chat;
    // The words are not all in the box yet.
    if (chat == null || _dictation.busy) return;
    // What is still being pasted or attached goes in this message too.
    if (attachGate.busy) {
      unawaited(
        attachGate.sendAfter(() {
          if (mounted) _send();
        }),
      );
      return;
    }
    if (attached.any((a) => a.error != null)) {
      return refuseAttach('Not sent: remove the attachment that failed first.');
    }
    final text = _text.text;
    // In the order of their tokens in the text, which is how they are named.
    final images = [
      for (final a in [...attached]..sort((x, y) => x.number - y.number))
        if (a.image != null) a.image!,
    ];
    if (text.trim().isEmpty && images.isEmpty) return;
    if (images.isEmpty && text.trim() == '/login') {
      _text.clear();
      setState(() => _loginCard = true);
      return;
    }
    // A command the CLI keeps for its terminal (a dialog) cannot run in a
    // stream session: said, never sent for Claude to take as words.
    final typed = RegExp(r'^/([A-Za-z0-9][A-Za-z0-9:._-]*)')
        .firstMatch(text.trim());
    if (images.isEmpty &&
        typed != null &&
        SlashCommand.opensDialog(typed.group(1)!, backend: chat.backend)) {
      showToast(
        context,
        '/${typed.group(1)} is not available here: it opens a dialog in the '
        "terminal. Run it in the project's terminal.",
        type: TuiToastType.warning,
      );
      return;
    }
    if (chat.sendWith(text, images)) {
      _restoringDraft = true;
      final draft = _draft;
      final draftSelection = _draftSelection;
      try {
        _text.clear();
        setState(() {
          attached.clear();
          _mention = null;
        });
        // A recalled prompt was sent: what was being written comes back.
        _forgetHistory();
        if (draft != null) {
          _put(draft, atEnd: true, selection: draftSelection);
        }
      } finally {
        _restoringDraft = false;
      }
      if (draft != null) {
        _saveDraft();
      } else {
        _drafts.removeAgent(_agentKey);
      }
      attachTick.poke();
      // What was just sent is seen, wherever the reader was.
      _letGo();
      _pinned = true;
      _stickNext = true;
      _unseen = 0;
      _stick();
      _focus.requestFocus();
    } else {
      showToast(
        context,
        'Not sent: not attached to the agent yet.',
        type: TuiToastType.warning,
      );
    }
  }

  /// An `@.jeansh/uploads/…` in a sent message, opened as its chip is.
  Future<void> _previewUpload(String relative) async {
    final t = widget.tabContext;
    final files = t.files;
    final name = relative.split('/').last;
    int? size;
    String? text;
    if (files != null) {
      final r = await readRemoteText(files, '${t.project.path}/$relative');
      text = r.text;
      size = r.size;
    }
    if (!mounted) return;
    await showAttachmentPreview(
      context,
      AttachmentSource(
        name: name,
        size: size,
        path: relative,
        loadText: () async => text,
      ),
    );
  }

  void _link(String text, String? href, String title) {
    final file = parseFileLink(href);
    if (file != null) {
      widget.tabContext.onOpenPath?.call(file.path, file.line);
      return;
    }
    final url = Uri.tryParse(href ?? '');
    if (url != null && url.hasScheme) {
      unawaited(openUrl(context, url));
    }
  }

  /// Puts a selection of [e] in the box as a quote: on a desktop, in what
  /// Claude said, while there is a box.
  void Function(String, double)? _quoter(ChatEntry e) =>
      e is! ChatSaid || e.mine || !isDesktop || !_composerShown
      ? null
      : (selected, near) {
          // A longer one is drawn as written, and reading it as Markdown to
          // find the words could freeze the app.
          final quoted = drawnPlain(e.text)
              ? null
              : quoteOf(e.text, selected, near: near);
          final text = withQuote(
            _text.text,
            quoteLines(quoted ?? selected.trim()),
          );
          _text.value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          );
          _focus.requestFocus();
        };

  /// What Claude says, with the file paths in it made links to open.
  ChatEntry _linked(ChatEntry e) {
    // In plain text a link would read as its source.
    if (e is! ChatSaid ||
        e.mine ||
        widget.tabContext.onOpenPath == null ||
        drawnPlain(e.text)) {
      return e;
    }
    // The links make the text longer, and can take it past a limit.
    final linked = linkifyPaths(e.text);
    return drawnPlain(linked) ? e : ChatSaid(linked, mine: false);
  }

  /// [child] with the day's divider above it when [day] is set, and a message's
  /// time under it: at the right for the user's, at the left for Claude's.
  Widget _timed(ChatEntry e, DateTime? day, Widget child) {
    final at = e is ChatSaid ? e.at : null;
    if (day == null && at == null) return child;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (day != null)
          DaySeparator(
            key: ValueKey('day-${day.year}-${day.month}-${day.day}'),
            label: dayLabel(day, messageNow()),
            tooltip: fullDate(day),
          ),
        child,
        if (at != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Align(
              alignment: (e as ChatSaid).mine
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              child: MessageTime(
                key: ValueKey('time-${at.microsecondsSinceEpoch}'),
                at: at,
              ),
            ),
          ),
      ],
    );
  }

  ChatEntry _withoutPictures(ChatEntry e) =>
      e is ChatSaid && e.mine && e.pictures.isNotEmpty
      ? (ChatSaid(e.text, mine: true)
          ..delivery = e.delivery
          ..why = e.why)
      : e;

  /// The pictures of a message the user sent, as tiles in its bubble.
  Widget? _sentTiles(ChatEntry e) {
    if (e is! ChatSaid || !e.mine || e.pictures.isEmpty) return null;
    return AttachStrip(
      items: () => [
        for (final (i, pic) in e.pictures.indexed)
          _sentPicture(e.pictures, i, 'image${i + 1}', pic),
      ],
      // A picture come, or one that could not be read.
      changes: switch (widget.tabContext.chat) {
        final chat? => Listenable.merge([chat, chat.pictureCache]),
        null => null,
      },
      widthFactor: 1,
      padding: EdgeInsets.zero,
    );
  }

  /// A message the user sent, the files it names as chips above its bubble.
  Widget _withSent(ChatEntry e, Widget bubble) {
    if (e is! ChatSaid || !e.mine) return bubble;
    final items = _sentItems(e);
    if (items.isEmpty) return bubble;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        AttachStrip(
          items: () => items,
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(top: 8, bottom: 6, left: 48),
        ),
        if (e.text.trim().isNotEmpty || e.pictures.isNotEmpty) bubble,
      ],
    );
  }

  /// Each file a sent message names by `@.jeansh/uploads/…`, opened as the
  /// composer's own.
  List<AttachItem> _sentItems(ChatSaid said) => [
    for (final path in uploadMentions(said.text))
      AttachItem(
        name: path.split('/').last,
        subtitle: fileTypeOf(path.split('/').last),
        onOpen: () => unawaited(_previewUpload(path)),
      ),
  ];

  /// A sent picture's chip: its bytes from the message, else from the host,
  /// which is asked while the chip is on screen.
  AttachItem _sentPicture(
    List<ChatPicture> all,
    int i,
    String name,
    ChatPicture pic,
  ) {
    final chat = widget.tabContext.chat;
    final ref = pic.bytes == null ? pic.ref : null;
    final kept = ref == null ? null : chat?.pictureOf(ref, ask: false);
    final gone = pic.bytes == null && (kept == null || kept.gone);
    final unread = kept?.unread ?? false;
    // The length alone, kept when the bytes are not: a chip that held them
    // would keep them.
    final size =
        pic.bytes?.length ??
        kept?.bytes?.length ??
        (ref == null ? null : chat?.pictureCache.sizeOf(chat.pictureKey(ref)));
    return AttachItem(
      name: name,
      subtitle: gone
          ? 'no longer kept'
          : unread
          ? 'tap to load again'
          : size != null
          ? humanSize(size)
          : 'loading…',
      thumb: pic.bytes,
      host: chat != null && ref != null && !gone
          ? (chat: chat, ref: ref)
          : null,
      onOpen: () => _openSent(all, i, name),
    );
  }

  /// A tap on a sent picture's chip, by what there is of it then.
  void _openSent(List<ChatPicture> all, int i, String name) {
    final pic = all[i];
    if (pic.bytes case final bytes?) {
      all.length > 1 ? _openGallery(all, i) : _openPicture(name, bytes);
      return;
    }
    final chat = widget.tabContext.chat;
    final ref = pic.ref;
    final kept = ref == null ? null : chat?.pictureOf(ref, ask: false);
    if (kept == null || kept.gone) {
      final update = widget.tabContext.onUpdateNeeded;
      final old =
          (kept?.tooOld ?? false) ||
          (widget.tabContext.outdated?.call() ?? false);
      if (old && update != null) {
        update();
        return;
      }
      if (ref != null) unawaited(chat?.retryPicture(ref));
      showToast(
        context,
        'The host no longer keeps this picture.',
        type: TuiToastType.warning,
      );
    } else if (!kept.unread && (all.length > 1 || kept.bytes == null)) {
      // The gallery shows one still being read, or dropped, as loading.
      _openGallery(all, i);
    } else {
      unawaited(_loadAndOpen(name, ref!));
    }
  }

  void _openPicture(String name, Uint8List bytes) => unawaited(
    showAttachmentPreview(
      context,
      AttachmentSource(name: name, size: bytes.length, imageBytes: bytes),
    ),
  );

  /// A tap on a picture that could not be read, or a kept single one: asked of
  /// the host where it is not kept, and opened when it is there.
  Future<void> _loadAndOpen(String name, String ref) async {
    final chat = widget.tabContext.chat;
    if (chat == null) return;
    final key = chat.pictureKey(ref);
    // Held from before it comes, so that it is not dropped on arrival.
    final cache = chat.pictureCache..hold(key);
    final bytes = await chat.retryPicture(ref);
    if (!mounted) {
      cache.release(key);
      return;
    }
    // Not over another tab, or over what was opened while it was read.
    final here =
        Visibility.of(context) && (ModalRoute.of(context)?.isCurrent ?? true);
    if (here && bytes != null) {
      unawaited(showPicture(context, HostPicture(key, cache), name));
      // The viewer holds it itself from the frame that builds it.
      WidgetsBinding.instance.addPostFrameCallback((_) => cache.release(key));
      return;
    }
    cache.release(key);
    if (here) {
      showToast(
        context,
        'Picture not loaded from the host. Tap it to try again.',
        type: TuiToastType.warning,
        duration: const Duration(seconds: 5),
      );
    }
  }

  /// One message's pictures, opened at its [first]; the ones still on the
  /// host are asked for as they are come to.
  void _openGallery(List<ChatPicture> all, int first) {
    final chat = widget.tabContext.chat;
    if (chat == null) return;
    unawaited(
      showPictureGallery(
        context,
        count: all.length,
        first: first,
        name: (i) => 'image${i + 1}',
        picture: (i, onZoom) {
          Widget view(ImageProvider? image) => image == null
              ? const Center(child: Text('Picture not available.'))
              : PictureView(key: ValueKey(i), image: image, onZoom: onZoom);
          final ref = all[i].bytes == null ? all[i].ref : null;
          if (ref == null) {
            final bytes = all[i].bytes;
            return view(bytes == null ? null : MemoryImage(bytes));
          }
          return HeldPicture(
            key: ValueKey('gallery-$i'),
            chat: chat,
            ref: ref,
            builder: (context, image, loading) =>
                loading ? const Center(child: TuiSpinner()) : view(image),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tabContext;
    final chat = _chat;
    if (agentNotStarted(t) case final away?) return away;
    if (chat == null) {
      return Center(
        child: TuiText('Starting ${t.tab.name}…', tone: TuiTextTone.muted),
      );
    }
    final p = TermulThemeData.of(context).palette;
    final entries = _shown = chat.drawn;
    final split = _split(chat, entries);
    // How each background command ended, said under the call that started it.
    final outcomes = {
      for (final proc in processesOf(chat))
        if (!proc.running && proc.toolUseId != null) proc.toolUseId!: proc,
    };
    // Database requests in this conversation, so a write or failed query whose
    // live card already shows the outcome is not drawn a second time.
    final dbRequests = [
      for (final entry in entries)
        if (entry is ChatDbRequest) entry,
    ];
    // The first message of each day carries the day's divider.
    final days = List<DateTime?>.filled(entries.length, null);
    DateTime? lastDay;
    for (var k = 0; k < entries.length; k++) {
      final e = entries[k];
      if (e is! ChatSaid || e.at == null) continue;
      final d = dayOf(e.at!);
      if (d != lastDay) {
        days[k] = d;
        lastDay = d;
      }
    }
    _composerShown =
        chat.hold == null &&
        !((chat.notSignedIn && !t.signInRetrying) || _loginCard);
    Widget row(BuildContext context, int i) {
      if (entries[i] case final ChatHole hole) _fillHole(hole);
      return _ItemProbe(
        key: ObjectKey(entries[i]),
        entry: entries[i],
        boxes: _boxes,
        child: Container(
          // Always a colour: one that came and went would make the row anew,
          // and what was opened in it would close under the walk to it.
          color: identical(entries[i], _flash)
              ? p.selection
              : Colors.transparent,
          padding: const EdgeInsets.only(bottom: 10),
          child: _timed(
            entries[i],
            days[i],
            SizedBox(
              width: double.infinity,
              child: _withSent(
                entries[i],
                drawAgentEntry(
                  _linked(_withoutPictures(entries[i])),
                  agent: replyStartsTurn(entries, i) ? t.tab.name : null,
                  header: _sentTiles(entries[i]),
                  onTapLink: _link,
                  onQuote: _quoter(entries[i]),
                  question: (q) => ChatAskCard(
                    key: ObjectKey(q.ask),
                    ask: q.ask,
                    hint: chat.askHint(q.ask),
                    onAnswer: (ask, answers) => chat.answerAsk(ask, answers),
                    onDecline: chat.declineAsk,
                  ),
                  // Refused here, the call's own row says so.
                  permission: (r) =>
                      r.state == PermissionState.denied &&
                          (chat.toolRun(r.toolUseId ?? '')?.denied ?? false)
                      ? const SizedBox.shrink()
                      : PermissionCard(
                          key: ObjectKey(r),
                          request: r,
                          project: t.project.name,
                          backend: chat.backend,
                          rules: chat.rulesForRequest(r),
                          asks: _asks,
                          keys: () => _keysFor(r),
                          onGate: (gate) => _cards[r.requestId] = gate,
                          onOpening: _readFromStart,
                          onTelling: (open) => open
                              ? _telling.add(r.requestId)
                              : _telling.remove(r.requestId),
                          onAllow: () => _answerAsk(r, () => chat.allow(r)),
                          onAllowScope: (scope) =>
                              _answerAsk(r, () => chat.allow(r, scope: scope)),
                          onDeny: () => _answerAsk(r, () => chat.deny(r)),
                          onTell: (words) => _answerAsk(
                            r,
                            () => chat.deny(
                              r,
                              message: 'The user denied this and says: $words',
                            ),
                          ),
                        ),
                  database: (d) => AdeDbCard(
                    key: ObjectKey(d),
                    entry: d,
                    databases: t.databases,
                    agent: t.tab.name,
                    workspace: t.workspace.name,
                    tab: t.tab.id,
                    onOpen: t.onOpenDatabase,
                    asks: _asks,
                  ),
                  busMessage: (m) =>
                      AgentBusMessageCard(key: ObjectKey(m), message: m),
                  busAsk: (a) => AgentBusAskCard(
                    key: ObjectKey(a),
                    ask: a,
                    onDeliver: () => chat.resolveBusAsk(a, deliver: true),
                    onDeny: () => chat.resolveBusAsk(a, deliver: false),
                  ),
                  ended: (run) =>
                      _subOpener(chat, run) ??
                      adeDbResult(
                        context,
                        run,
                        databases: t.databases,
                        tab: t.tab.id,
                        dbRequests: dbRequests,
                        onOpen: t.onOpenDatabase,
                      ) ??
                      switch (outcomes[run.id]) {
                        null => null,
                        final proc => Padding(
                          key: ValueKey('outcome-${run.id}'),
                          padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                          child: TuiText(
                            proc.outcome(DateTime.now(), shortSpan),
                            size: 11,
                            tone: proc.status == BgStatus.failed
                                ? TuiTextTone.red
                                : TuiTextTone.muted,
                          ),
                        ),
                      },
                  restore: (r) => RestoreCard(
                    key: ObjectKey(r),
                    restore: r,
                    onCancel: chat.cancelRestore,
                  ),
                  refused: (run) => RefusedRow(
                    key: ValueKey('allow-retry-${run.id}'),
                    run: run,
                    project: t.project.name,
                    rules: chat.rulesForRun(run),
                    asks: _asks,
                    onOpening: _readFromStart,
                    retried: chat.retryOf(run),
                    allowedLater: chat.allowedLater(run),
                    auto: chat.permission == ChatPermission.auto,
                    onRetry: (scope) => chat.retryDenied(run, scope),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final forkNotice = t.tab.forkNotice;
    final hasForkNotice = forkNotice != null && forkNotice.isNotEmpty;
    final body = Column(
      children: [
        _Conversation(
          foot:
              chat.hold == null &&
                  (hasForkNotice ||
                      chat.busPaused ||
                      chat.limit != null ||
                      chat.outbox.isNotEmpty)
              ? _column(
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [
                      if (hasForkNotice)
                        TuiNotice(
                          key: const ValueKey('fork-notice'),
                          icon: Icons.call_split,
                          title: forkNotice,
                          actions: [
                            if (t.onDismissForkNotice != null)
                              TuiButton(
                                key: const ValueKey('fork-notice-dismiss'),
                                label: 'Dismiss',
                                variant: TuiButtonVariant.ghost,
                                logName: 'Dismiss fork notice',
                                onPressed: t.onDismissForkNotice,
                              ),
                          ],
                        ),
                      if (chat.busPaused)
                        AgentBusPauseBanner(
                          banner: chat.busPauseBanner ?? busPausedBannerText,
                          reason: chat.busPauseReason,
                          onResume: chat.resumeBus,
                          onStopAllWorkers: chat.stopAllBusWorkers,
                        ),
                      if (chat.limit case final limit?)
                        LimitLine(
                          limit: limit,
                          waking: chat.sleep == 'waking',
                          busy: chat.working || chat.waitsForAnswer,
                          onChoose: chat.canChange ? chat.chooseLimit : null,
                        ),
                      if (chat.outbox.isNotEmpty ||
                          (chat.limit != null && chat.supportsOutbox))
                        OutboxStrip(
                          items: chat.outbox,
                          sendingId: chat.outboxSendingId,
                          rateLimited: chat.limit != null,
                          busy:
                              chat.working ||
                              chat.waitsForAnswer ||
                              chat.switchingBackend,
                          canAct: chat.canChange,
                          onEdit: chat.editOutbox,
                          onDelete: chat.removeOutbox,
                          onSendNow: chat.sendOutboxNow,
                        ),
                    ],
                  ),
                )
              : null,
          child: Stack(
            children: [
              Listener(
                // A press, a wheel or a trackpad: the view is the reader's.
                onPointerDown: (e) {
                  _letGo();
                  _held = e.kind == PointerDeviceKind.mouse;
                },
                onPointerSignal: (_) => _letGo(),
                onPointerPanZoomStart: (_) => _letGo(),
                onPointerUp: (_) => _release(),
                onPointerCancel: (_) => _release(),
                child: CopyOnSelect(
                  child: NotificationListener<ScrollEndNotification>(
                    onNotification: (_) {
                      _saveSoon();
                      return false;
                    },
                    child: NotificationListener<ScrollMetricsNotification>(
                      // The box grew or shrank under a reader at the bottom.
                      onNotification: (n) {
                        if (_pinned &&
                            !_sticking &&
                            n.metrics.maxScrollExtent - n.metrics.pixels >
                                bottomSlack) {
                          _stick();
                        }
                        return false;
                      },
                      child: LayoutBuilder(
                        // The scroll view is as wide as the pane, so the
                        // wheel works beside the column; its rows are not.
                        builder: (context, box) => AnchoredScrollView(
                          key: const ValueKey('conversation'),
                          controller: _scroll,
                          center: _newer,
                          // Anchored, the foot of the list is its padding
                          // above the foot of the view, whatever is after
                          // the anchor.
                          anchor: split > 0
                              ? math.max(0, 1 - _foot / box.maxHeight)
                              : 0,
                          slivers: [
                            // Above the center, so it takes nothing from
                            // what is being read as it comes and goes.
                            if (chat.loadingOlder && split > 0)
                              const SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.symmetric(vertical: 8),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      TuiSpinner(size: 12),
                                      SizedBox(width: 8),
                                      TuiText(
                                        'Loading…',
                                        tone: TuiTextTone.muted,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            SliverPadding(
                              padding: split == 0
                                  ? EdgeInsets.zero
                                  : EdgeInsets.fromLTRB(
                                      _side(box),
                                      _foot,
                                      _side(box),
                                      0,
                                    ),
                              sliver: _rowSliver(
                                entries,
                                count: split,
                                at: (k) => split - 1 - k,
                                row: row,
                              ),
                            ),
                            SliverPadding(
                              key: _newer,
                              padding: EdgeInsets.fromLTRB(
                                _side(box),
                                split == 0 ? _foot : 0,
                                _side(box),
                                0,
                              ),
                              sliver: _rowSliver(
                                entries,
                                count: entries.length - split,
                                at: (k) => split + k,
                                row: row,
                              ),
                            ),
                            // The end of the conversation: what waits for
                            // the running turn, then what the agent is doing.
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                _side(box),
                                0,
                                _side(box),
                                _foot,
                              ),
                              sliver: SliverToBoxAdapter(
                                child: chat.hold == null
                                    ? Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          if (chat.queued.isNotEmpty)
                                            _queued(chat),
                                          _StatusLine(chat: chat),
                                        ],
                                      )
                                    : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: _column(
                  PromptPinBar(
                    pin: _pin,
                    loading: _lookingBack,
                    scroll: _scroll,
                    push: _pinPush,
                    onJump: _jumpToPrompt,
                    onEarlier: (from) => unawaited(_lookBack(from)),
                    touch:
                        MediaQuery.sizeOf(context).width < composerSheetBelow,
                  ),
                ),
              ),
              if (!_pinned)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 12,
                  child: Center(
                    child: _NewMessagesPill(
                      unseen: _unseen,
                      onTap: () {
                        _letGo();
                        setState(() {
                          _pinned = true;
                          _unseen = 0;
                          _baseSaid = _saidCount();
                        });
                        _stick();
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
        if ((chat.notSignedIn && !t.signInRetrying) || _loginCard)
          _SignInCard(
            key: const ValueKey('login-card'),
            host: t.session.host.displayName,
            kind: loginHostOf(t.session.host.os),
            backend: chat.backend,
            claude: describeBackendCli(
              chat.claudePath,
              chat.claudeVersion,
              backend: chat.backend,
            ),
            startedVersion: cleanClaudeVersion(chat.claudeVersion),
            onType: t.onTypeInTerminal,
            open: t.openChannel ?? t.session.openChannel,
            signIn: signInOf(t.session),
            onSignIn: () => _signIn(chat),
            onRetry: () {
              setState(() => _loginCard = false);
              chat.restart();
            },
          ),
        if (chat.hold != null)
          _HoldBanner(
            key: const ValueKey('hold-banner'),
            name: t.tab.name,
            hold: chat.hold!,
            waiting: t.holdWaiting,
            onWait: t.onHoldWait,
            onFork: t.onHoldFork,
            onStop: t.onHoldStop,
          )
        else ...[
          // Right over the strip.
          if (_mentionOpen)
            _column(
              MentionList(
                project: widget.tabContext.project.name,
                matches: _mentionMatches,
                at: _mentionAt,
                onPick: _pickMention,
                onHover: (i) {
                  if (i != _mentionAt) setState(() => _mentionAt = i);
                },
                truncated: _projectFiles?.truncated ?? false,
                loading: _filesLoading && _projectFiles == null,
                failed: _projectFiles == null ? _filesError : null,
              ),
            ),
          _column(_composer(context, chat)),
        ],
        ?widget.terminal?.call(context, t),
      ],
    );
    return attachDropTarget(body, enabled: _attachable);
  }

  /// Under an Agent row, the way into its sub-agent.
  Widget? _subOpener(AgentChat chat, ChatToolRun run) {
    final open = widget.tabContext.onOpenSub;
    if (open == null || !hasSubAgent(chat, run)) return null;
    return TuiButton(
      key: ValueKey('sub-card-${run.id}'),
      label: 'Open sub-agent',
      variant: TuiButtonVariant.secondary,
      size: TuiButtonSize.small,
      focusable: true,
      logName: 'Agent open sub-agent from card',
      onPressed: () => open(run.id),
    );
  }

  /// What keeps a conversation row inside the composer's column.
  double _side(BoxConstraints pane) =>
      math.max(24, (pane.maxWidth - agentColumnWidth) / 2 + 24);

  /// [child] in the middle, no wider than the composer.
  Widget _column(Widget child) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: agentColumnWidth),
      // Full width up to it: a column is otherwise as narrow as its words.
      child: SizedBox(width: double.infinity, child: child),
    ),
  );

  /// The messages sent while a turn runs, as they will join the conversation.
  Widget _queued(AgentChat chat) => Column(
    key: const ValueKey('queued-messages'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final e in chat.queued)
        _withSent(
          e,
          drawAgentEntry(
            _withoutPictures(e),
            header: _sentTiles(e),
            footer: _QueuedLine(
              takingBack: chat.isTakingBack(e),
              // On the one ↑ takes, and it does the same. Not while ↑ walks
              // the history.
              onEdit: _recall == null && identical(e, chat.toTakeBack)
                  ? () => _takeBack(e)
                  : null,
              onSendNow: () => unawaited(_sendNow(e)),
            ),
            onTapLink: _link,
          ),
        ),
    ],
  );

  Widget _composer(BuildContext context, AgentChat chat) {
    final t = widget.tabContext;
    final phone = MediaQuery.sizeOf(context).width < composerSheetBelow;
    final backendInfo = chat.backendInfo;
    final supportsCompact =
        AgentBackend.isClaudeFamily(backendInfo.backend) ||
        (chat.slashCommands?.any((c) => c.name == 'compact') ?? false);
    ComposerInfo info() {
      final reported = chat.modelId;
      final launched = t.tab.model;
      // What the agent was launched on is its pick until the backend says it
      // runs another: nothing else names a launch's window.
      final pick =
          chat.modelAlias ??
          (launched != null &&
                  (reported == null ||
                      ComposerInfo.runs(chat.catalog, launched, reported))
              ? launched
              : null);
      final id = reported ?? launched;
      final supportsEffort = backendInfo.supportsEffort;
      return ComposerInfo(
        modelId: id,
        modelName:
            ChatModel.shortName(id) ??
            chat.catalog.of(id)?.name ??
            ChatModel.shortName(chat.modelAlias) ??
            chat.catalog.of(chat.modelAlias)?.name,
        modelAlias: pick,
        effort: supportsEffort ? chat.effort : null,
        catalog: chat.catalog,
        recommendedEffort: supportsEffort ? chat.recommendedEffort : null,
        appliedEffort: supportsEffort ? chat.appliedEffort : null,
        ultracode: backendInfo.supportsUltracode ? chat.ultracode : null,
        contextTokens: chat.context?.recounting ?? false
            ? null
            : chat.context?.tokens,
        contextWindow: chat.context?.window,
        tokensIn: chat.tokensIn,
        tokensOut: chat.tokensOut,
        costUsd: chat.costUsd,
        limits: chat.quota?.windows ?? const [],
        canPickModel: chat.canChange,
        canPickEffort: chat.canChange && supportsEffort,
        canCompact: supportsCompact && chat.canChange && !chat.working,
      );
    }

    InfoChip chip(InfoChipPart part, {bool compact = false}) => InfoChip(
      part: part,
      compact: compact,
      box: _focus,
      listenable: chat,
      onPickModel: (alias) => chat.setModel(alias),
      onPickEffort: backendInfo.supportsEffort
          ? (level) => chat.setEffort(level ?? ChatEffort.defaultLabel)
          : null,
      onUltracode: backendInfo.supportsUltracode ? chat.setUltracode : null,
      onCompact: supportsCompact ? () => chat.send('/compact') : null,
      info: info,
    );
    final allowedModes = backendInfo.modes;
    // The agent's mode, changed for every device: live, or for Bypass (when
    // supported) by the relay starting again with --resume.
    Widget? modeChip(bool compact) => chat.permission == null
        ? null
        : ModeChip(
            box: _focus,
            compact: compact,
            mode: chat.permission!,
            modes: allowedModes,
            enabled: chat.canChange,
            disabledHint: 'Not attached to the agent.',
            onPick: (mode) async {
              if (mode == chat.permission) return;
              if (mode == ChatPermission.bypass) {
                if (!backendInfo.supportsBypass) return;
                if (!await confirmBypass(context, restarts: true)) return;
              }
              if (!chat.setPermission(mode) && context.mounted) {
                showToast(
                  context,
                  'Not changed: not attached to the agent yet.',
                  type: TuiToastType.warning,
                );
              }
            },
          );
    final waitingPermission = _oldestAsk != null;
    final canSwitchBackend =
        chat.canChange &&
        chat.supportsSwitchBackend &&
        !chat.working &&
        !waitingPermission &&
        !chat.switchingBackend;
    final backendDisabledHint = !chat.canChange
        ? 'Not attached to the agent.'
        : !chat.supportsSwitchBackend
        ? 'Update jeansh-agent on this host to switch backends mid-conversation.'
        : chat.drainingForSwitch
        ? 'Draining subagents for switch…'
        : chat.switchingBackend
        ? 'Switching backend…'
        : waitingPermission
        ? 'Answer the pending permission request before switching backend.'
        : chat.working
        ? 'Wait for the current turn to finish before switching backend.'
        : null;
    // A phone has no ↑: its history, right of the mode.
    Widget? history() => !phone || _prompts.isEmpty
        ? null
        : TuiIconButton(
            key: const ValueKey('history-button'),
            tooltip: 'Prompt history',
            size: isDesktop ? TermulButtons.square : TermulButtons.phoneSquare,
            icon: 'history',
            data: Icons.history,
            onPressed: () => unawaited(_historyList()),
          );
    // Out of sight, as under another tab or a panel laid over it: listening
    // ends, the words kept. Asked for on every build, as dictating starts
    // without one and the covering must still bring one.
    final covered = TuiCovered.of(context);
    if (_dictation.busy && (covered || !Visibility.of(context))) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_dictation.finish()),
      );
    }
    final palette = TermulThemeData.of(context).palette;
    if (_text case final MarkdownEditingController markdown) {
      markdown.wear(context, font: terminalSettings.value.fontFamily);
    }
    Widget quoted(Widget field) => _text is MarkdownEditingController
        ? QuoteBars(controller: _text, color: palette.dim, child: field)
        : field;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onEnterKey,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: LayoutBuilder(
          builder: (context, box) {
            // A split, an open panel or a small window: the mode is its icon,
            // the model its family.
            final compact = box.maxWidth < _composerCompactBelow;
            return ListenableBuilder(
              listenable: _dictation,
              builder: (context, _) => SlashCommandMenu(
                card: true,
                controller: _text,
                commands: _slashCommandsSnapshot(chat),
                onOpen: () {
                  if (chat.slashCommands == null &&
                      (chat.sleep == 'sleeping' || chat.sleep == 'waking')) {
                    chat.requestSlashCommands();
                  }
                },
                onRefresh:
                    chat.sleep == 'sleeping' || chat.slashCommandsError != null
                    ? () => chat.requestSlashCommands(refresh: true)
                    : null,
                child: AgentComposer(
                  boxKey: _composerKey,
                  focus: _focus,
                  folder: t.project.name,
                  folderPath: t.project.path,
                  machine: t.session.host.displayName,
                  backend: AgentBackendChip(
                    backend: chat.backend,
                    backends: t.backends,
                    canSwitch: canSwitchBackend,
                    disabledHint: backendDisabledHint,
                    onSwitch: (target) => unawaited(_switchBackend(target)),
                    box: _focus,
                  ),
                  ring: chip(InfoChipPart.ring),
                  attachments: AttachStrip(
                    items: attachItems,
                    changes: attachTick,
                    tiles: true,
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                  ),
                  field: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _onMentionKey,
                    child: attachPaste(
                      quoted(
                        TuiInput(
                          controller: _text,
                          focusNode: _focus,
                          framed: false,
                          prompt: '',
                          // A phone's one line has no room for the rest.
                          hint: _dictation.state == DictationState.listening
                              ? 'Listening…'
                              : _dictation.state == DictationState.transcribing
                              ? 'Transcribing…'
                              : phone
                              ? 'Message ${t.tab.name}…'
                              : 'Message ${t.tab.name} — @ for files, / for commands',
                          maxLines: composerMaxLines,
                          // A phone's Return is a new line; its Send button sends.
                          textInputAction: phone
                              ? TextInputAction.newline
                              : TextInputAction.send,
                          onSubmitted: (_) => _send(),
                        ),
                      ),
                    ),
                  ),
                  lead: [
                    TuiIconButton(
                      key: const ValueKey('attach-button'),
                      tooltip: 'Attach a file or picture',
                      size: isDesktop
                          ? TermulButtons.square
                          : TermulButtons.phoneSquare,
                      icon: '+',
                      data: Icons.add,
                      onPressed: pickAttachments,
                    ),
                    const SizedBox(width: 4),
                  ],
                  mode: switch ((modeChip(compact && !phone), history())) {
                    (null, null) => null,
                    (final mode, final past) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (mode != null) Flexible(child: mode),
                        ?past,
                      ],
                    ),
                  },
                  model: chip(InfoChipPart.model, compact: compact),
                  middle: _dictation.busy ? DictationMeter(_dictation) : null,
                  end: [
                    const SizedBox(width: 4),
                    DictationButton(_dictation),
                    const SizedBox(width: 4),
                    // While a turn runs an empty box stops it; with something written
                    // it sends, queued behind the turn.
                    ListenableBuilder(
                      listenable: _text,
                      builder: (context, _) =>
                          chat.working &&
                              ((_composerEmpty && !attachGate.busy) ||
                                  _dictation.busy)
                          ? TuiButton(
                              key: const ValueKey('composer-stop'),
                              label: 'Stop',
                              logName: 'Agent stop',
                              icon: Icons.stop,
                              variant: TuiButtonVariant.secondary,
                              onPressed: () => unawaited(_stop()),
                            )
                          : TuiButton(
                              key: const ValueKey('composer-send'),
                              // While it waits it says so in words, lit;
                              // a second press adds nothing.
                              label: attachGate.waiting ? 'Attaching…' : 'Send',
                              logName: 'Agent send',
                              icon: attachGate.waiting
                                  ? null
                                  : Icons.arrow_upward,
                              leading: attachGate.waiting
                                  ? const TuiSpinner(size: 10)
                                  : null,
                              variant:
                                  (_composerEmpty && !attachGate.busy) ||
                                      _dictation.busy
                                  ? TuiButtonVariant.secondary
                                  : TuiButtonVariant.primary,
                              onPressed: _dictation.busy ? null : _send,
                            ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The conversation's share of the pane, with [foot] under it: as tall as it
/// asks, up to the whole share, and scrolling past that (large text on a short
/// phone).
class _Conversation extends StatelessWidget {
  const _Conversation({required this.foot, required this.child});

  final Widget? foot;
  final Widget child;

  @override
  Widget build(BuildContext context) => Expanded(
    child: LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          Expanded(child: child),
          if (foot case final foot?)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: box.maxHeight),
              child: SingleChildScrollView(child: foot),
            ),
        ],
      ),
    ),
  );
}

/// "Running in the background elsewhere": a session claude would not resume
/// here, shown read only with the three things that can be done about it.
class _HoldBanner extends StatelessWidget {
  const _HoldBanner({
    super.key,
    required this.name,
    required this.hold,
    required this.waiting,
    required this.onWait,
    required this.onFork,
    required this.onStop,
  });

  final String name;
  final BackgroundHold hold;
  final bool waiting;
  final VoidCallback? onWait;
  final VoidCallback? onFork;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TuiText(
            hold.busy
                ? 'Running in the background elsewhere, working now.'
                : 'Running in the background elsewhere.',
            bold: true,
            tone: TuiTextTone.accent,
          ),
          const SizedBox(height: 4),
          TuiText(
            waiting
                ? 'Waiting: "$name" opens here when it finishes. What you read '
                      'above follows it.'
                : 'You are reading "$name" as it goes; it cannot be typed into '
                      'from here while it runs there.',
            tone: TuiTextTone.muted,
            size: 12,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              TuiButton(
                key: const ValueKey('hold-wait'),
                label: waiting
                    ? 'Waiting…'
                    : 'Wait — it opens here when it finishes',
                variant: TuiButtonVariant.secondary,
                logName: 'Agent hold wait',
                onPressed: waiting ? null : onWait,
              ),
              TuiButton(
                key: const ValueKey('hold-fork'),
                label: 'Fork a copy here',
                variant: TuiButtonVariant.secondary,
                logName: 'Agent hold fork',
                onPressed: onFork,
              ),
              TuiButton(
                key: const ValueKey('hold-stop'),
                label: 'Stop it there and continue here…',
                variant: TuiButtonVariant.danger,
                logName: 'Agent hold stop',
                onPressed: onStop,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The card "Claude isn't signed in on HOST": what to do about it. Sign in runs
/// `claude auth login` on the host, its address and code field here in the
/// card ([SignInFlow]). A Mac keeps the sign-in in the login Keychain, which
/// may stay out of reach in an SSH session, so there a long-lived token is
/// offered too: Set up a token types `claude setup-token` into the project's
/// terminal, the person finishes the sign-in there and pastes the token below,
/// where it is stored in a 600 file for jeansh-agent. Unlocking the keychain
/// stays as a lesser hint. The pasted token and the typed code are written once
/// and their fields emptied.
class _SignInCard extends StatefulWidget {
  const _SignInCard({
    super.key,
    required this.host,
    required this.kind,
    required this.onType,
    required this.onRetry,
    required this.open,
    required this.signIn,
    required this.onSignIn,
    this.backend = AgentBackend.defaultId,
    this.claude = '',
    this.startedVersion,
  });

  /// Which backend this sign-in card is for (`claude` or `agy`).
  final String backend;

  /// The CLI the relay started, as it reported it: path and version.
  final String claude;

  /// The version this agent was started with, to say when a fresh start would
  /// run another one.
  final String? startedVersion;
  final String host;
  final LoginHost kind;
  final void Function(String text)? onType;
  final VoidCallback onRetry;
  final Future<CommandChannel> Function(String command) open;

  /// The connection's sign-in, and what starts it.
  final AgentSignIn signIn;
  final VoidCallback onSignIn;

  @override
  State<_SignInCard> createState() => _SignInCardState();
}

class _SignInCardState extends State<_SignInCard> {
  final _token = TextEditingController();
  String? _note;
  bool _saving = false;
  String? _current;

  /// A sign-in had already gone through when this card came up: this agent
  /// still says it is signed out.
  late final bool _signedInBefore;

  bool get _isAgy => widget.backend == AgentBackend.agy;

  @override
  void initState() {
    super.initState();
    _signedInBefore = widget.signIn.phase == SignInPhase.done;
    if (widget.startedVersion != null) {
      currentBackendVersion(widget.open, backend: widget.backend).then((v) {
        if (mounted) setState(() => _current = v);
      });
    }
  }

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final value = _token.text.trim();
    if (value.isEmpty || _saving) return;
    setState(() {
      _saving = true;
      _note = null;
    });
    final problem = await saveClaudeToken(widget.open, value);
    // Gone from the field whatever came of it: it is never shown again.
    _token.clear();
    if (!mounted) return;
    setState(() {
      _saving = false;
      _note = problem ?? 'Saved on the host. Retry now.';
    });
  }

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.6,
    ),
    child: SingleChildScrollView(
      child: ListenableBuilder(
        listenable: widget.signIn,
        builder: (context, _) => _card(context),
      ),
    ),
  );

  Widget _card(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final mac = widget.kind == LoginHost.mac;
    final signIn = widget.signIn;
    final running = signIn.phase == SignInPhase.running;
    final failed = signIn.phase == SignInPhase.failed;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: p.yellow),
        color: p.yellow.withValues(alpha: 0.08),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TuiText(
            _isAgy
                ? "Antigravity isn't signed in on ${widget.host}"
                : "Claude isn't signed in on ${widget.host}",
            bold: true,
          ),
          const SizedBox(height: 4),
          TuiText(
            widget.claude.isEmpty
                ? (_isAgy
                      ? 'Antigravity (agy) on the host says it is not signed in.'
                      : 'The claude on the host says it is not signed in.')
                : '${widget.claude} says it is not signed in.',
            tone: TuiTextTone.muted,
            size: 12,
          ),
          if (_current != null &&
              widget.startedVersion != null &&
              _current != widget.startedVersion) ...[
            const SizedBox(height: 4),
            TuiText(
              _isAgy
                  ? 'Started with ${widget.startedVersion}; Retry restarts with '
                        'the current agy ($_current).'
                  : 'Started with ${widget.startedVersion}; Retry restarts with '
                        'the current claude ($_current).',
              tone: TuiTextTone.muted,
              size: 12,
              key: const ValueKey('claude-version-differs'),
            ),
          ],
          const SizedBox(height: 4),
          if (running) ...[
            const SizedBox(height: 6),
            SignInFlow(signIn: signIn, backend: widget.backend),
          ] else ...[
            TuiText(
              _isAgy
                  ? 'Sign in runs agy login --no-browser on ${widget.host} and '
                        'shows its address here, or run agy login in the '
                        'terminal.'
                  : 'Sign in runs claude auth login on ${widget.host} and shows '
                        'its address here. Every agent on this host then starts '
                        'again, a busy one when its turn ends.',
              tone: TuiTextTone.muted,
              size: 12,
            ),
            if (failed) ...[
              const SizedBox(height: 6),
              TuiText(
                !_isAgy && signIn.stillSignedOut && mac
                    ? '${signIn.reason} Over SSH a Mac may not be able to '
                          'reach its Keychain: use a long-lived token, below.'
                    : signIn.reason!,
                tone: TuiTextTone.red,
                size: 12,
              ),
              if (signIn.said.isNotEmpty)
                TuiText(signIn.said, tone: TuiTextTone.dim, size: 11),
            ] else if (_signedInBefore) ...[
              const SizedBox(height: 6),
              const TuiText(
                'The last sign-in went through, but this agent still says it '
                'is signed out.',
                tone: TuiTextTone.yellow,
                size: 12,
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                TuiButton(
                  label: 'Sign in',
                  logName: 'Agent sign in',
                  onPressed: widget.onSignIn,
                ),
                if (_isAgy && widget.onType != null)
                  TuiButton(
                    label: 'Run agy login in terminal',
                    variant: TuiButtonVariant.secondary,
                    logName: 'Agent agy login terminal',
                    onPressed: () => widget.onType!(agyLoginCommand),
                  ),
                TuiButton(
                  label: 'Retry',
                  variant: TuiButtonVariant.secondary,
                  logName: 'Agent retry sign in',
                  onPressed: widget.onRetry,
                ),
              ],
            ),
          ],
          if (mac && !running && !_isAgy) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TuiText(
                    'Over SSH a Mac may not reach the sign-in kept in its '
                    'Keychain. If it stays signed out, use a long-lived '
                    'token:',
                    tone: TuiTextTone.dim,
                    size: 11,
                  ),
                ),
                TuiButton(
                  label: 'Set up a token',
                  variant: TuiButtonVariant.secondary,
                  logName: 'Agent set up token',
                  onPressed: widget.onType == null
                      ? null
                      : () => widget.onType!(tokenCommand),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TuiField(
              label: 'Token from claude setup-token',
              controller: _token,
              obscure: true,
              hint: 'Paste it here; it is saved on the host, never shown again',
              onSubmitted: (_) => unawaited(_save()),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                TuiButton(
                  label: _saving ? 'Saving…' : 'Save token',
                  variant: TuiButtonVariant.secondary,
                  logName: 'Agent save token',
                  onPressed: _saving ? null : _save,
                ),
                if (_note != null) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: TuiText(
                      _note!,
                      size: 11,
                      tone: _note!.startsWith('Saved')
                          ? TuiTextTone.green
                          : TuiTextTone.red,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TuiText(
                    macKeychainNote,
                    size: 11,
                    tone: TuiTextTone.dim,
                  ),
                ),
                TuiButton(
                  label: 'Unlock keychain',
                  variant: TuiButtonVariant.secondary,
                  logName: 'Agent unlock keychain',
                  onPressed: widget.onType == null
                      ? null
                      : () => widget.onType!(macUnlockCommand),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Asks before the official installer runs on [host], naming where it comes
/// from and showing the command. [where] says where it runs.
Future<bool> confirmClaudeInstall(
  BuildContext context, {
  required String host,
  required bool windows,
  String where = 'It runs in the project terminal, where you can watch it.',
}) {
  final install = claudeInstallFor(windows: windows);
  return showTuiConfirmDialog(
    context,
    title: 'Install Claude Code',
    message: 'Run the official installer from ${install.name} on $host? $where',
    detail: install.command,
    confirmLabel: 'Install',
    confirmVariant: TuiButtonVariant.primary,
  );
}

/// "Claude Code isn't installed on HOST": the app never brings its own claude.
/// Install Claude Code asks first, naming the official installer and the host,
/// then runs that installer in the project's terminal where it can be watched.
class _InstallCard extends StatelessWidget {
  const _InstallCard({
    super.key,
    required this.host,
    required this.windows,
    required this.onType,
    required this.onRetry,
    this.backend = AgentBackend.defaultId,
    this.onTerminal,
  });

  final String host;
  final bool windows;
  final String backend;
  final void Function(String text)? onType;
  final VoidCallback? onRetry;

  /// The host's plain terminal, where one can be opened.
  final VoidCallback? onTerminal;

  bool get _isAgy => backend == AgentBackend.agy;

  Future<void> _install(BuildContext context) async {
    final ok = await confirmClaudeInstall(
      context,
      host: host,
      windows: windows,
    );
    final command = claudeInstallFor(windows: windows).command;
    if (ok && context.mounted) onType?.call('$command\r');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TuiText(
          _isAgy
              ? "Antigravity (agy) wasn't found on $host"
              : "Claude Code isn't installed on $host",
          bold: true,
        ),
        const SizedBox(height: 6),
        TuiText(
          _isAgy
              ? 'The agent runs the agy your own shell runs, and finds none. '
                    '$appName does not bring one.'
              : 'The agent runs the claude your own shell runs, and finds none. '
                    '$appName does not bring one.',
          tone: TuiTextTone.muted,
          size: 12,
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (!_isAgy)
              TuiButton(
                label: 'Install Claude Code',
                logName: 'Agent install claude',
                onPressed: onType == null ? null : () => _install(context),
              ),
            TuiButton(
              label: 'Retry',
              variant: _isAgy
                  ? TuiButtonVariant.primary
                  : TuiButtonVariant.secondary,
              logName: 'Agent retry install',
              onPressed: onRetry,
            ),
            if (onTerminal != null)
              TuiButton(
                label: 'Open terminal',
                variant: TuiButtonVariant.secondary,
                logName: 'Agent install terminal',
                onPressed: onTerminal,
              ),
          ],
        ),
      ],
    );
  }
}

/// Under a queued message: "Queued · ↑ to edit · Send now", or "Taking back…".
class _QueuedLine extends StatelessWidget {
  const _QueuedLine({
    required this.onSendNow,
    this.onEdit,
    this.takingBack = false,
  });

  final VoidCallback onSendNow;
  final VoidCallback? onEdit;
  final bool takingBack;

  @override
  Widget build(BuildContext context) {
    const dim = TuiTextTone.dim;
    if (takingBack) {
      return const TuiText('Taking back…', tone: dim, size: 11);
    }
    final link = TuiButton(
      key: const ValueKey('send-now'),
      label: 'Send now',
      logName: 'Send now',
      variant: TuiButtonVariant.link,
      size: TuiButtonSize.small,
      onPressed: onSendNow,
    );
    // Wrapped: a narrow phone with large text has no room for one line.
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const TuiText('Queued ·', tone: dim, size: 11),
        if (onEdit != null) ...[
          TuiButton(
            key: const ValueKey('take-back'),
            label: '↑ to edit',
            logName: 'Edit queued message',
            variant: TuiButtonVariant.link,
            size: TuiButtonSize.small,
            onPressed: onEdit,
          ),
          const TuiText('·', tone: dim, size: 11),
        ],
        isDesktop ? TuiTooltip(message: '⌃X ⌃S', child: link) : link,
      ],
    );
  }
}

AsyncSnapshot<List<SlashCommand>> _slashCommandsSnapshot(AgentChat chat) {
  if (chat.slashCommandsError != null && !chat.loadingSlashCommands) {
    return AsyncSnapshot<List<SlashCommand>>.withError(
      ConnectionState.done,
      chat.slashCommandsError!,
    );
  }
  if (chat.loadingSlashCommands) {
    return const AsyncSnapshot.waiting();
  }
  if (chat.slashCommands != null) {
    return AsyncSnapshot.withData(ConnectionState.done, chat.slashCommands!);
  }
  return const AsyncSnapshot.nothing();
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.chat});
  final AgentChat chat;

  @override
  Widget build(BuildContext context) {
    final String? text;
    var tone = TuiTextTone.muted;
    switch (chat.loading ? AgentLink.connecting : chat.link) {
      case AgentLink.connecting:
        text = 'Attaching to the agent…';
      case AgentLink.reconnecting:
        text = 'Connection to the agent lost, trying again…';
        tone = TuiTextTone.yellow;
      case AgentLink.closed:
        text = chat.error ?? 'The agent is not running.';
        tone = TuiTextTone.red;
      case AgentLink.live:
        if (chat.sleep == 'sleeping') {
          text = 'Sleeping. A message wakes it.';
        } else if (chat.sleep == 'waking') {
          text = 'Waking up…';
          tone = TuiTextTone.yellow;
        } else if (chat.stopping) {
          text = 'Stopping…';
          tone = TuiTextTone.yellow;
        } else if (chat.working) {
          return _padded(
            AgentWorkingLine(
              started: chat.turnStarted,
              tokensIn: chat.turnTokensIn,
              tokensOut: chat.turnTokensOut,
            ),
          );
        } else {
          text = null;
        }
    }
    if (text == null) return const SizedBox.shrink();
    return _padded(
      Align(
        alignment: Alignment.centerLeft,
        child: TuiText(text, tone: tone, size: 12),
      ),
    );
  }

  Widget _padded(Widget child) => Padding(
    key: const ValueKey('agent-status'),
    padding: const EdgeInsets.only(top: 4),
    child: child,
  );
}

/// The floating button over the end of the conversation while the reader is
/// away from it: how many messages came in meanwhile, or a plain jump.
class _NewMessagesPill extends StatelessWidget {
  const _NewMessagesPill({required this.unseen, required this.onTap});

  final int unseen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final label = unseen == 0
        ? '↓ Jump to latest'
        : '↓ $unseen new message${unseen == 1 ? '' : 's'}';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: unseen == 0 ? p.panel : p.accent,
        elevation: 3,
        shape: StadiumBorder(
          side: BorderSide(color: unseen == 0 ? p.border : p.accent),
        ),
        child: InkWell(
          key: ValueKey(unseen == 0 ? 'jump-latest' : 'new-messages'),
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: TuiText(
              label,
              size: 12,
              bold: unseen != 0,
              tone: TuiTextTone.normal,
            ),
          ),
        ),
      ),
    );
  }
}

/// Lets the conversation find where a message is on screen: it keeps the
/// message's box in [boxes] while it is built.
class _ItemProbe extends SingleChildRenderObjectWidget {
  const _ItemProbe({
    super.key,
    required this.entry,
    required this.boxes,
    required super.child,
  });

  final ChatEntry entry;
  final Map<ChatEntry, RenderBox> boxes;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderItemProbe(entry, boxes);

  @override
  void updateRenderObject(BuildContext context, _RenderItemProbe r) {
    r.entry = entry;
    r.boxes = boxes;
  }
}

class _RenderItemProbe extends RenderProxyBox {
  _RenderItemProbe(this.entry, this.boxes);

  ChatEntry entry;
  Map<ChatEntry, RenderBox> boxes;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    boxes[entry] = this;
  }

  @override
  void detach() {
    if (identical(boxes[entry], this)) boxes.remove(entry);
    super.detach();
  }
}

/// While [toEnd] is set, the list is put at its end as it is laid out, before
/// anything is painted, where a jump after the frame would be seen. So is one
/// that was at its end while [following]: what grows there, a card being
/// written in, grows upwards and no frame shows it moved.
///
/// Anchored, the list hangs from the foot of the view, so a view made shorter
/// or taller would take what a reader scrolled up is reading with it: while
/// [reading], the offset moves with it, also before anything is painted.
class _EndController extends ScrollController {
  _EndController({required this.reading, required this.following});

  final bool Function() reading;
  final bool Function() following;
  bool toEnd = false;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _EndPosition(
    this,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _EndPosition extends ScrollPositionWithSingleContext {
  _EndPosition(
    this._controller, {
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  final _EndController _controller;

  @override
  bool applyViewportDimension(double viewportDimension) {
    if (hasViewportDimension && hasPixels && _controller.reading()) {
      correctBy(viewportDimension - this.viewportDimension);
    }
    return super.applyViewportDimension(viewportDimension);
  }

  @override
  bool applyContentDimensions(double min, double max) {
    // Held where less follows than the view needs, a reader is at the end at
    // once, not sprung there over the frames after. Asked before super, which
    // starts the spring.
    if (_controller.reading() &&
        pixels - max > 0.5 &&
        activity is IdleScrollActivity) {
      correctPixels(max);
      return false;
    }
    // Staying at the end, also before super: a card made shorter would spring.
    if (hasContentDimensions &&
        hasPixels &&
        (maxScrollExtent - pixels).abs() < 0.5 &&
        (max - pixels).abs() >= 0.5 &&
        activity is IdleScrollActivity &&
        _controller.following()) {
      correctPixels(max);
      return false;
    }
    final settled = super.applyContentDimensions(min, max);
    if (!_controller.toEnd || (max - pixels).abs() < 0.5) return settled;
    correctPixels(max);
    return false; // Laid out again, there.
  }
}

/// Half of the conversation's list, holding what a reader scrolled up reads:
/// while [holding], a row that changes height between the view and where the
/// list is anchored moves the offset with it, as the list is laid out, so that
/// no frame shows the reader moved.
class _HeldSliverList extends SliverList {
  const _HeldSliverList({required super.delegate, required this.holding});

  final bool Function() holding;

  @override
  RenderSliverList createRenderObject(BuildContext context) => _RenderHeldList(
    childManager: context as SliverMultiBoxAdaptorElement,
    holding: holding,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderHeldList r) =>
      r.holding = holding;
}

class _RenderHeldList extends RenderSliverList {
  _RenderHeldList({required super.childManager, required this.holding});

  bool Function() holding;

  /// The row at the view's top edge, and where its end nearer the anchor is,
  /// counted from the anchor: scrolling leaves that alone, and a row nearer
  /// the anchor that changes height does not.
  ({RenderBox row, double at})? _held;

  /// What the list has corrected the offset by itself since [_held] was taken.
  /// Its own correction can be less than what it moves its rows by, when a row
  /// it had dropped comes back another height.
  double _moved = 0;

  bool get _upwards => constraints.growthDirection == GrowthDirection.reverse;

  double? _at(RenderBox row) {
    final data = row.parentData! as SliverMultiBoxAdaptorParentData;
    return data.keptAlive ? null : data.layoutOffset;
  }

  /// Growing upwards, the highest row whose foot shows: the head of the next
  /// is what is read. Growing downwards, the first row that starts on show,
  /// else the one that covers the view.
  ({RenderBox row, double at})? _topRow() {
    final shown = constraints.remainingPaintExtent;
    if (shown <= 0) return null;
    final from = constraints.scrollOffset;
    ({RenderBox row, double at})? first, before;
    for (var row = firstChild; row != null; row = childAfter(row)) {
      final at = _at(row);
      if (at == null) continue;
      if (_upwards) {
        if (at <= from + shown && (first == null || at > first.at)) {
          first = (row: row, at: at);
        }
      } else if (at < from - 0.5) {
        if (before == null || at > before.at) before = (row: row, at: at);
      } else if (at < from + shown && (first == null || at < first.at)) {
        first = (row: row, at: at);
      }
    }
    return first ?? before;
  }

  @override
  void performLayout() {
    super.performLayout();
    // The list is putting itself right first.
    final own = geometry!.scrollOffsetCorrection;
    if (own != null) {
      _moved += own;
      return;
    }
    final held = _held;
    // Off the view, what changes here is over the reader and moves nothing.
    if (held != null &&
        held.row.parent == this &&
        constraints.remainingPaintExtent > 0 &&
        holding()) {
      final at = _at(held.row);
      final off = at == null ? 0.0 : at - held.at - _moved;
      if (off.abs() >= 0.5) {
        _held = (row: held.row, at: at!);
        _moved = 0;
        geometry = SliverGeometry(scrollOffsetCorrection: off);
        return;
      }
    }
    _held = _topRow();
    _moved = 0;
  }
}
