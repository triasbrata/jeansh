// ignore_for_file: sort_child_properties_last

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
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
import '../../agent/agent_history.dart';
import '../../agent/agent_cli.dart' show AgentCommands;
import '../../agent/message_time.dart';
import '../../agent/agent_files.dart';
import '../../agent/agent_processes.dart';
import '../../agent/workspace.dart';
import '../../chat/claude_chat.dart';
import '../../files/file_browser.dart';
import '../../files/transfers.dart';
import '../../platform.dart';
import '../../session/session_manager.dart';
import '../../windows/windows.dart' show WindowKey;
import 'agent_terminal.dart' show AgentTerminalView;
import 'agent_working_line.dart';
import '../../session/terminal_session.dart' show CommandChannel;
import '../../agent/agent_login.dart';
import '../../agent/agent_sign_in.dart';
import '../anchored_scroll_view.dart';
import '../chat_ask_card.dart';
import '../composer_chips.dart';
import '../dictation_ui.dart';
import '../markdown_input.dart';
import '../own_keys.dart';
import '../chat_page.dart' show drawAgentEntry, drawnPlain;
import '../../db/ai/ade_databases.dart';
import '../../db/ai/db_result.dart' show DbAskState;
import 'ade_db_card.dart';
import '../copy_on_select.dart';
import '../settings_page.dart' show terminalSettings;
import '../slash_command_menu.dart';
import '../terminal_page.dart' show openUrl;
import '../attach_gate.dart';
import '../terminal_paste.dart' show clipboardImage;
import 'agent_composer.dart';
import 'agent_composer_extras.dart';
import 'quote_reply.dart';
import 'agent_dialogs.dart' show confirmStop;
import 'prompt_pin.dart';
import 'sub_agent_view.dart' show hasSubAgent, shortSpan;
import 'permission_card.dart';
import 'restore_card.dart';
import 'sign_in_flow.dart';
import 'attachment_preview.dart';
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
    this.signInRetrying = false,
    this.onTypeInTerminal,
    this.openChannel,
    this.files,
    this.run,
    this.pickFiles,
    this.clipboardPicture,
    this.databases,
    this.onOpenDatabase,
  });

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
  /// opened it): [onStart] resumes it when the user asks.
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

  /// The relay was just started again for "Not logged in": no card until the
  /// new one has replayed its log.
  final bool signInRetrying;

  /// Types [text] into the project's terminal without Enter: what the sign-in
  /// card offers, so a password is only ever typed there.
  final void Function(String text)? onTypeInTerminal;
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
            'Opening it from a search does not start it.',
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
  if (chat == null &&
      t.startError != null &&
      startErrorIsClaudeMissing(t.startError!)) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: _InstallCard(
            key: const ValueKey('install-card'),
            host: t.session.host.displayName,
            windows: t.session.agentOnWindows,
            onType: t.onTypeInTerminal,
            onRetry: t.onRetry,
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

/// What the box holds: its words and what is attached to them.
typedef AgentDraft = ({String text, List<ComposerAttachment> attached});
typedef _Held = AgentDraft;

/// The boxes on screen, for a close to ask what was not sent.
final _onScreen = <_AgentTabViewState>{};

/// Drafts an Undo of a close gives back, by host, workspace and agent: each
/// taken by the next box of its agent.
final _givenBack = <(String, String, String), AgentDraft>{};

/// What is written to the agent [tab] and not sent, in a box on screen; null
/// with nothing.
AgentDraft? unsentDraft(String hostId, String workspace, String tab) {
  for (final box in _onScreen) {
    if (box._agent != (hostId, workspace, tab)) continue;
    if (box._unsent case final draft?) return draft;
  }
  return null;
}

/// Puts [draft] back into the agent's next box, but for what was still going
/// up: its upload ended with the box that began it.
void giveBackDraft(
  String hostId,
  String workspace,
  String tab,
  AgentDraft draft,
) => _givenBack[(hostId, workspace, tab)] = (
  text: draft.text,
  attached: [
    for (final a in draft.attached)
      if (!a.uploading) a,
  ],
);

/// The conversation of one agent, its composer and, below, its terminal.
class AgentTabView extends StatefulWidget {
  const AgentTabView({super.key, required this.tabContext, this.terminal});

  final AgentTabContext tabContext;

  /// The collapsible terminal under the composer.
  final Widget Function(BuildContext context, AgentTabContext tab)? terminal;

  @override
  State<AgentTabView> createState() => _AgentTabViewState();
}

class _AgentTabViewState extends State<AgentTabView> {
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
        )
      : TextEditingController();
  final _focus = FocusNode();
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
  ChatEntry? _target;
  final _targetKey = GlobalKey();
  ChatEntry? _flash;
  Timer? _flashTimer;

  /// What is attached to the message being written.
  final List<ComposerAttachment> _attached = [];

  /// The pastes and attachments a send waits for.
  late final _gate = AttachGate(() {
    if (mounted) setState(() {});
  });
  bool _dropping = false;
  bool _excluded = false;
  final _attachTick = _Tick();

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

  AgentChat? get _chat => widget.tabContext.chat;

  @override
  void initState() {
    super.initState();
    _chat?.addListener(_onChat);
    _text.addListener(_onText);
    HardwareKeyboard.instance.addHandler(_onTypeKey);
    HardwareKeyboard.instance.addHandler(_onJumpKey);
    HardwareKeyboard.instance.addHandler(_onStopKey);
    FocusManager.instance.addEarlyKeyEventHandler(_onAskKey);
    FocusManager.instance.addEarlyKeyEventHandler(_onPageKey);
    _onScreen.add(this);
    if (_givenBack.remove(_agent) case final draft?) {
      _put(draft, atEnd: true);
    }
    _stopRefused = _chat?.stopUnsupported ?? 0;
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
    ChatEntry? around(int step) {
      for (var k = at + step; k >= 0 && k < _shown.length; k += step) {
        if (promptOf(_shown[k]) != null) return _shown[k];
      }
      return null;
    }

    setState(() {
      if (_pinned) _baseSaid = _saidCount();
      _pinned = false;
    });
    _anchor = null;
    _jump = (entry: prompt, top: null);
    // So that ↑ pressed again on the way goes on from here.
    _pin.value = (
      shown: true,
      pinned: null,
      previous: around(-1),
      next: around(1),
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
    final to = key == LogicalKeyboardKey.arrowUp
        ? state?.previous
        : state?.next;
    if (to != null) _jumpToPrompt(to);
    return KeyEventResult.handled;
  }

  /// The same with no field holding the keys; the composer hears its own, and
  /// a terminal or another field keeps theirs.
  bool _onJumpKey(KeyEvent event) {
    if (!mounted ||
        !WindowKey.of(context) ||
        ModalRoute.of(context)?.isCurrent == false ||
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
    if (old.tabContext.chat != widget.tabContext.chat) {
      old.tabContext.chat?.removeListener(_onChat);
      _chat?.addListener(_onChat);
      _seen = 0;
      _anchorId = null;
      _count = 0;
      _jump = null;
      _pin.value = null;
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
    _pinned = false;
    unawaited(() async {
      // This runs from a build: everything below waits for it to end.
      await null;
      if (!mounted) return;
      // An entry's own id, or the uuid of one still to be read.
      var entry = chat.entryOfId(uuid);
      final found = entry != null || await chat.reveal(uuid);
      if (!mounted) return;
      entry ??= chat.entryOfUuid(uuid);
      if (found && entry != null) {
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
      final ctx = _targetKey.currentContext;
      if (ctx != null && _placed(entry) != null) {
        unawaited(
          Scrollable.ensureVisible(
            ctx,
            alignment: 0.15,
            duration: const Duration(milliseconds: 150),
          ),
        );
        setState(() => _flash = entry);
        _flashTimer?.cancel();
        _flashTimer = Timer(const Duration(milliseconds: 1600), () {
          if (mounted) setState(() => _flash = null);
        });
        return;
      }
      if (tries > _walkLimit) return;
      final at = _shown.indexOf(entry);
      // Not drawn yet: waited for.
      if (at >= 0 && !_stepToward(at, guess: tries == 0)) return;
      setState(() {});
      _seek(entry, tries + 1);
    });
  }

  @override
  void dispose() {
    _onScreen.remove(this);
    HardwareKeyboard.instance.removeHandler(_onTypeKey);
    HardwareKeyboard.instance.removeHandler(_onJumpKey);
    _pin.dispose();
    HardwareKeyboard.instance.removeHandler(_onStopKey);
    FocusManager.instance.removeEarlyKeyEventHandler(_onAskKey);
    FocusManager.instance.removeEarlyKeyEventHandler(_onPageKey);
    _chat?.removeListener(_onChat);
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
    if (!WindowKey.of(context) || ModalRoute.of(context)?.isCurrent == false) {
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
  bool get _composerEmpty => _text.text.trim().isEmpty && _attached.isEmpty;

  /// Refusals of a Stop already answered with the Update needed dialog.
  int _stopRefused = 0;

  /// The dialog about the helpers a Stop would end is open.
  bool _confirmingStop = false;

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
    final queued = _chat?.queued.whereType<ChatSaid>();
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
    unawaited(() async {
      final uuid = id!.substring(2);
      await chat.reveal(uuid);
      if (!mounted || walk != _walk) return;
      final found = chat.entryOfUuid(uuid);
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
      // Rebuilt, so that a gap passed on the way is read once the walk ends.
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

  static final _imageToken = RegExp(r'\[image(\d+)\]');
  bool _syncing = false;

  /// What is written and what is attached are one: a picture's `[imageN]` in
  /// the text and its chip go together, and the numbers run 1, 2, 3 in the
  /// order the tokens stand, which is the order the pictures are sent in. A
  /// token that has been deleted takes its chip with it, and so does the
  /// `@path` of an uploaded file.
  void _syncTokens() {
    if (_syncing || _attached.isEmpty) return;
    final text = _text.text;
    final pictures = [
      for (final a in _attached)
        if (a.isPicture) a,
    ];
    final inText = <ComposerAttachment>[];
    final firsts = <Match, ComposerAttachment>{};
    for (final m in _imageToken.allMatches(text)) {
      final n = int.parse(m[1]!);
      final a = pictures.where((p) => p.number == n).firstOrNull;
      if (a != null && !inText.contains(a)) {
        inText.add(a);
        firsts[m] = a;
      }
    }
    final gone = [
      ...pictures.where((a) => !inText.contains(a)),
      for (final a in _attached)
        if (!a.isPicture &&
            !a.uploading &&
            a.mention != null &&
            !text.contains(a.mention!))
          a,
    ];
    var renumbered = false;
    for (final (i, a) in inText.indexed) {
      if (a.number != i + 1) renumbered = true;
    }
    if (gone.isEmpty && !renumbered) return;
    // The text with each first token named by its new number.
    final sel = _text.selection.baseOffset;
    var shift = 0;
    final out = StringBuffer();
    var at = 0;
    for (final e in firsts.entries) {
      final m = e.key;
      final label = '[image${inText.indexOf(e.value) + 1}]';
      out.write(text.substring(at, m.start));
      out.write(label);
      if (sel >= m.end) shift += label.length - (m.end - m.start);
      at = m.end;
    }
    out.write(text.substring(at));
    for (final (i, a) in inText.indexed) {
      a.number = i + 1;
    }
    _syncing = true;
    try {
      final next = out.toString();
      if (next != text) {
        _text.value = TextEditingValue(
          text: next,
          selection: sel < 0
              ? const TextSelection.collapsed(offset: 0)
              : TextSelection.collapsed(
                  offset: (sel + shift).clamp(0, next.length),
                ),
        );
      }
    } finally {
      _syncing = false;
    }
    setState(() => _attached.removeWhere(gone.contains));
    _attachTick.poke();
  }

  void _onText() {
    _syncTokens();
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

  (String, String, String) get _agent => (
    widget.tabContext.session.host.id,
    widget.tabContext.workspace.id,
    widget.tabContext.tab.id,
  );

  /// What is written here and not sent; null with nothing. While an earlier
  /// prompt is recalled, that is what was being written before it, else the
  /// recalled one as edited.
  _Held? get _unsent {
    bool holds(_Held h) =>
        h.text.trim().isNotEmpty || h.attached.any((a) => a.error == null);
    final here = (text: _text.text, attached: [..._attached]);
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
    final here = (text: _text.text, attached: [..._attached]);
    if (_recall == null) {
      _draft = here;
    } else {
      _edited[_recall!] = here;
    }
    final there = to == null
        ? _draft!
        : _edited[to] ?? (text: all[to], attached: const []);
    _recall = to;
    if (to == null) _forgetHistory();
    _put(there, atEnd: atEnd);
    setState(() {});
  }

  void _put(_Held held, {required bool atEnd}) {
    // First, so that the text's tokens find what they name.
    _attached
      ..clear()
      ..addAll(held.attached);
    _text.value = TextEditingValue(
      text: held.text,
      selection: TextSelection.collapsed(offset: atEnd ? held.text.length : 0),
    );
    _attachTick.poke();
  }

  void _forgetHistory() {
    _recall = null;
    _draft = null;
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
    if (_gate.waiting || _attached.any((a) => a.uploading)) return null;
    final at = _recall;
    if (key == LogicalKeyboardKey.escape && at != null) {
      // Over an edit Esc is not history: what was typed stays.
      final all = _prompts;
      if (at >= all.length || _text.text != all[at]) return null;
      if (event is KeyDownEvent) _step(null, all, atEnd: true);
      return KeyEventResult.handled;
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

  /// The history list a phone opens, where there is no ↑.
  /// The composer's box, which the history card opens over.
  final _composerKey = GlobalKey();

  Future<void> _historyList() async {
    final anchor = _composerKey.currentContext;
    if (anchor == null) return;
    final all = _prompts;
    if (all.isEmpty || _gate.waiting || _attached.any((a) => a.uploading)) {
      return;
    }
    // A phone has no ↓ to come back by: what was being written is listed too,
    // from the box itself before anything was recalled.
    final draft = _recall == null
        ? (text: _text.text, attached: [..._attached])
        : _draft;
    // A prompt's place in [all], or -1 for the draft.
    final picked = await showComposerPopup<int>(
      context,
      anchor: anchor,
      card: true,
      builder: (ctx, close) {
        final p = TermulThemeData.of(ctx).palette;
        return Column(
          key: const ValueKey('history-list'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: TuiText('PROMPT HISTORY', size: 10, tone: TuiTextTone.dim),
            ),
            if (draft != null &&
                (draft.text.isNotEmpty || draft.attached.isNotEmpty))
              InkWell(
                key: const ValueKey('history-draft'),
                onTap: () => close(-1),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    'Your draft: ${draft.text}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.accent, fontSize: 13),
                  ),
                ),
              ),
            for (final (i, text) in all.reversed.take(30).indexed)
              InkWell(
                key: ValueKey('history-$i'),
                onTap: () => close(all.length - 1 - i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.text, fontSize: 13),
                  ),
                ),
              ),
          ],
        );
      },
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
      _insertAtCaret('\n', spaced: false);
    } else if (event is KeyDownEvent) {
      _send();
    }
    return KeyEventResult.handled;
  }

  /// Says why [name] was not attached; under a waiting send it stays as a
  /// chip saying so, and the send does not go.
  void _refuse(String why, {String name = 'Attachment'}) {
    if (!mounted) return;
    if (_gate.fail()) {
      var label = name;
      for (var i = 2; _attached.any((a) => a.name == label); i++) {
        label = '$name ($i)';
      }
      setState(() => _attached.add(ComposerAttachment.failed(label, why)));
      _attachTick.poke();
    }
    showToast(
      context,
      why,
      type: TuiToastType.warning,
      duration: const Duration(seconds: 5),
    );
  }

  /// The attach button: any file. A picture becomes an image block, any other
  /// file goes up to the host and is named in the text.
  Future<void> _pickFiles() async {
    final picked = <({String path, String name})>[];
    final custom = widget.tabContext.pickFiles ?? agentPickFilesOverride;
    if (custom != null) {
      picked.addAll(await custom());
    } else {
      for (final file in await FilePicker.pickFiles()) {
        final path = file.path;
        if (path == null) {
          _refuse('${file.name} is not on this device to send.');
          continue;
        }
        picked.add((path: path, name: file.name));
      }
    }
    await _attach(picked);
  }

  Future<void> _dropped(DropDoneDetails details) =>
      _gate.hold(() => _takeDropped(details));

  Future<void> _takeDropped(DropDoneDetails details) async {
    setState(() => _dropping = false);
    final files = <({String path, String name})>[];
    for (final item in details.files) {
      if (FileSystemEntity.isDirectorySync(item.path)) {
        _refuse(
          '${item.name} is a folder: type @ to name one of the project’s.',
        );
        continue;
      }
      files.add((path: item.path, name: item.name));
    }
    await _attach(files);
  }

  /// A paste of a picture from the clipboard; anything else is the field's.
  Future<bool> _pasteImage() => _gate.hold(_takeClipboardPicture);

  Future<bool> _takeClipboardPicture() async {
    try {
      final image =
          await (widget.tabContext.clipboardPicture ?? clipboardImage)();
      if (image == null) return false;
      await _attach([image]);
    } on PlatformException catch (error) {
      _refuse(
        error.message ?? 'The picture on the clipboard could not be taken.',
        name: 'Pasted picture',
      );
    }
    return true;
  }

  Future<void> _attach(List<({String path, String name})> files) =>
      _gate.hold(() => _takeFiles(files));

  Future<void> _takeFiles(List<({String path, String name})> files) async {
    if (!_attachable) {
      return _refuse('Not attached to the agent yet.');
    }
    for (final file in files) {
      if (!mounted) return;
      try {
        final f = File(file.path);
        final size = await f.length();
        final head = await f
            .openRead(0, 16)
            .fold<List<int>>(<int>[], (a, b) => a..addAll(b));
        if (imageMediaType(Uint8List.fromList(head)) != null) {
          final image = await prepareImage(await f.readAsBytes(), file.name);
          if (mounted) {
            final picture = ComposerAttachment.picture(image)
              ..number = _attached.where((a) => a.isPicture).length + 1;
            setState(() => _attached.add(picture));
            _insertAtCaret('[image${picture.number}] ');
            _attachTick.poke();
          }
        } else {
          await _attachFile(f, file.name, size);
        }
      } on AttachException catch (error) {
        _refuse(error.message, name: file.name);
      } on FileSystemException catch (error) {
        _refuse(
          '${file.name} could not be read: ${error.message}',
          name: file.name,
        );
      }
    }
  }

  Future<void> _attachFile(File file, String name, int size) async {
    final t = widget.tabContext;
    final files = t.files;
    if (files == null) {
      return _refuse('Files cannot be attached to this host.', name: name);
    }
    if (size > confirmUploadBytes) {
      final ok = await showTuiConfirmDialog(
        context,
        title: 'Upload a large file',
        message: 'Upload $name (${humanSize(size)}) to the project?',
        detail: 'It goes to ${uploadFolder(t.project.path)} on the host.',
        confirmLabel: 'Upload',
      );
      // Said no to: a send waiting for it does not go without it.
      if (!ok) _gate.fail();
      if (!ok || !mounted) return;
    }
    final item = ComposerAttachment.file(
      name: name,
      size: size,
      uploading: true,
      localPath: file.path,
    );
    setState(() => _attached.add(item));
    _attachTick.poke();
    await _sendUp(item, files);
  }

  /// [item]'s file to the project's uploads, as a transfer: in the Transfers
  /// tab and the window's bar, and cancelled from either or from its ✕. One
  /// that fails stays on its chip, with Try again.
  Future<void> _sendUp(ComposerAttachment item, FileBrowser files) async {
    final t = widget.tabContext;
    final name = item.name;
    final safe = uploadFileName(name);
    final stamp = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toRadixString(
      36,
    );
    final folder = uploadFolder(t.project.path);
    final remote = '$folder/$stamp-$safe';
    final relative = '.jeansh/uploads/$stamp-$safe';
    try {
      await transfers.run(
        name: name,
        host: t.session.host.displayName,
        direction: TransferDirection.upload,
        work: (transfer) async {
          item.transfer = transfer;
          _attachTick.poke();
          for (final dir in [
            folder.substring(0, folder.length - '/uploads'.length),
            folder,
          ]) {
            try {
              await files.makeDirectory(dir);
            } on FileBrowserException {
              // It is there already, or the upload says what is wrong.
            }
          }
          if (transfer.cancelling) throw FileBrowserException.cancelled;
          await files.upload(
            item.localPath!,
            remote,
            onProgress: transfer.report,
            cancel: transfer.cancelled,
          );
        },
      );
    } on Object catch (error) {
      // Taken out: nothing left to say it on. Its ✕ has answered for a send
      // that waited then, and one pressed since goes without it.
      if (!mounted || !_attached.contains(item)) return;
      final cancelled =
          error is FileBrowserException &&
          error.fault == FileBrowserFault.cancelled;
      // A send waiting for it does not go without it.
      final held = _gate.fail();
      if (cancelled) {
        setState(() => _attached.remove(item));
        _attachTick.poke();
        // Cancelled from the bar or the Transfers page, not at the box.
        if (held) {
          showToast(
            context,
            'Not sent: the upload of $name was cancelled.',
            type: TuiToastType.warning,
          );
        }
        return;
      }
      final why = error is FileBrowserException ? error.message : '$error';
      setState(() {
        item.uploading = false;
        item.error = why;
      });
      _attachTick.poke();
      showToast(
        context,
        '$name was not uploaded: $why',
        type: TuiToastType.warning,
        duration: const Duration(seconds: 5),
      );
      return;
    }
    await _excludeUploads();
    // Taken out while it went up: not named in the text.
    if (!mounted || !_attached.contains(item)) return;
    setState(() {
      item.uploading = false;
      item.mention = '@$relative';
      item.remotePath = relative;
    });
    _attachTick.poke();
    _insertAtCaret('@$relative ');
  }

  void _retry(ComposerAttachment item) {
    final files = widget.tabContext.files;
    if (files == null) return;
    setState(() {
      item.error = null;
      item.uploading = true;
    });
    _attachTick.poke();
    unawaited(_gate.hold(() => _sendUp(item, files)));
  }

  /// The first upload into a repository puts `.jeansh/` in its own
  /// .git/info/exclude, so uploads stay out of the Git panel and commits.
  /// Said nowhere if it fails: the upload is what was asked for.
  Future<void> _excludeUploads() async {
    final run = widget.tabContext.run;
    if (_excluded || run == null) return;
    _excluded = true;
    try {
      await run(
        AgentCommands.exclude(widget.tabContext.project.path, '.jeansh/'),
      );
    } on Object {
      _excluded = false;
    }
  }

  void _insertAtCaret(String insert, {bool spaced = true}) {
    final v = _text.value;
    final sel = v.selection.isValid
        ? v.selection
        : TextSelection.collapsed(offset: v.text.length);
    final before = v.text.substring(0, sel.start);
    final apart =
        spaced && before.isNotEmpty && !RegExp(r'\s$').hasMatch(before);
    final text = '${apart ? ' ' : ''}$insert';
    _text.value = TextEditingValue(
      text: v.text.replaceRange(sel.start, sel.end, text),
      selection: TextSelection.collapsed(offset: sel.start + text.length),
    );
  }

  void _removeAttachment(ComposerAttachment item) {
    // On its way up: stopped, and no part of it left on the host.
    if (item.uploading) {
      if (item.transfer case final transfer?) {
        _gate.fail();
        transfers.cancel(transfer);
      }
    }
    setState(() => _attached.remove(item));
    _attachTick.poke();
    if (item.isPicture) {
      final text = _text.text;
      final m = RegExp('\\[image${item.number}\\] ?').firstMatch(text);
      if (m != null) {
        _text.value = TextEditingValue(
          text: text.replaceRange(m.start, m.end, ''),
          selection: TextSelection.collapsed(offset: m.start),
        );
      }
      _syncTokens();
      return;
    }
    final token = item.mention;
    if (token != null) {
      final text = _text.text;
      final at = text.indexOf(token);
      if (at >= 0) {
        final end = at + token.length;
        final cut = end < text.length && text[end] == ' ' ? end + 1 : end;
        _text.value = TextEditingValue(
          text: text.replaceRange(at, cut, ''),
          selection: TextSelection.collapsed(offset: at),
        );
      }
    }
  }

  /// `/login` was typed: shown the sign-in card instead of sending it, which a
  /// stream-json session cannot take.
  bool _loginCard = false;

  /// Runs `claude auth login` on the host for the card. When it goes through,
  /// the message the card came up for is sent again: the host starts claude
  /// anew before handing it over.
  void _signIn(AgentChat chat) {
    final t = widget.tabContext;
    final again = chat.notSignedIn ? chat.lastSent : null;
    final host = t.session.host.displayName;
    unawaited(
      signInOf(t.session).start(
        () {
          final command = AgentCommands.login();
          if (t.openChannel != null) return t.openChannel!(command);
          // A terminal of its own, so claude reads the code as it does in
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
    if (_gate.busy) {
      unawaited(
        _gate.sendAfter(() {
          if (mounted) _send();
        }),
      );
      return;
    }
    if (_attached.any((a) => a.error != null)) {
      return _refuse('Not sent: remove the attachment that failed first.');
    }
    final text = _text.text;
    // In the order of their tokens in the text, which is how they are named.
    final images = [
      for (final a in [..._attached]..sort((x, y) => x.number - y.number))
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
        SlashCommand.opensDialog(typed.group(1)!)) {
      showToast(
        context,
        '/${typed.group(1)} is not available here: it opens a dialog in the '
        "terminal. Run it in the project's terminal.",
        type: TuiToastType.warning,
      );
      return;
    }
    if (chat.sendWith(text, images)) {
      _text.clear();
      setState(() {
        _attached.clear();
        _mention = null;
      });
      _attachTick.poke();
      // A recalled prompt was sent: what was being written comes back.
      final draft = _draft;
      _forgetHistory();
      if (draft != null) _put(draft, atEnd: true);
      // What was just sent is seen, wherever the reader was.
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

  List<AttachItem> _composerItems() => [
    for (final a in _attached)
      AttachItem(
        name: a.isPicture ? 'image${a.number}' : a.name,
        subtitle:
            a.error ??
            (a.isPicture
                ? '${a.name} · ${humanSize(a.size)}'
                : '${humanSize(a.size)} · ${fileTypeOf(a.name)}'),
        failed: a.error != null,
        thumb: a.image?.bytes,
        uploading: a.uploading,
        transfer: a.transfer,
        onOpen: () => _previewAttachment(a),
        onRemove: () => _removeAttachment(a),
        onRetry: a.error != null && a.localPath != null
            ? () => _retry(a)
            : null,
      ),
  ];

  /// A chip's preview: the picture, the file's text, or what it is.
  void _previewAttachment(ComposerAttachment item) {
    if (item.uploading || item.error != null) return;
    final image = item.image;
    unawaited(
      showAttachmentPreview(
        context,
        AttachmentSource(
          name: item.name,
          size: item.size,
          imageBytes: image?.bytes,
          path: item.remotePath,
          loadText: item.localPath == null
              ? null
              : () => readLocalText(item.localPath!),
        ),
      ),
    );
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
  /// which is asked when the chip is first built.
  AttachItem _sentPicture(
    List<ChatPicture> all,
    int i,
    String name,
    ChatPicture pic,
  ) {
    final ref = pic.ref;
    final kept = pic.bytes == null && ref != null
        ? widget.tabContext.chat?.pictureOf(ref)
        : null;
    final bytes = pic.bytes ?? kept?.bytes;
    final gone = bytes == null && (kept == null || kept.gone);
    final unread = bytes == null && (kept?.unread ?? false);
    return AttachItem(
      name: name,
      subtitle: bytes != null
          ? humanSize(bytes.length)
          : gone
          ? 'no longer kept'
          : unread
          ? 'tap to load again'
          : 'loading…',
      thumb: bytes,
      loading: bytes == null && !gone && !unread,
      onOpen: () {
        if (bytes != null && all.length > 1) {
          _openGallery(all, i);
        } else if (bytes != null) {
          _openPicture(name, bytes);
        } else if (unread) {
          unawaited(_loadAndOpen(name, ref!));
        } else if (gone) {
          final update = widget.tabContext.onUpdateNeeded;
          final old =
              (kept?.tooOld ?? false) ||
              (widget.tabContext.outdated?.call() ?? false);
          if (old && update != null) {
            update();
            return;
          }
          if (ref != null) unawaited(widget.tabContext.chat?.retryPicture(ref));
          showToast(
            context,
            'The host no longer keeps this picture.',
            type: TuiToastType.warning,
          );
        }
      },
    );
  }

  void _openPicture(String name, Uint8List bytes) => unawaited(
    showAttachmentPreview(
      context,
      AttachmentSource(name: name, size: bytes.length, imageBytes: bytes),
    ),
  );

  /// A tap on a picture that was not got: asked for again, and opened when it
  /// comes.
  Future<void> _loadAndOpen(String name, String ref) async {
    final bytes = await widget.tabContext.chat?.retryPicture(ref);
    if (!mounted) return;
    if (bytes != null) {
      _openPicture(name, bytes);
    } else {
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
        bytes: (i) {
          final ref = all[i].ref;
          return all[i].bytes ??
              (ref == null ? null : chat.pictureOf(ref).bytes);
        },
        changes: chat,
      ),
    );
  }

  /// On a desktop, files dropped on the tab are attached, as the button does.
  Widget _dropTarget(Widget child) {
    if (!isDesktop) return child;
    final p = TermulThemeData.of(context).palette;
    return DropTarget(
      enable: _attachable && Visibility.of(context),
      onDragEntered: (_) => setState(() => _dropping = true),
      onDragExited: (_) => setState(() => _dropping = false),
      onDragDone: _dropped,
      child: Stack(
        fit: StackFit.expand,
        children: [
          child,
          if (_dropping)
            IgnorePointer(
              child: DecoratedBox(
                key: const ValueKey('drop-highlight'),
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: 0.08),
                  border: Border.all(color: p.accent, width: 2),
                ),
              ),
            ),
        ],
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
          key: identical(entries[i], _target) ? _targetKey : null,
          color: identical(entries[i], _flash) ? p.selection : null,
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
                  ended: (run) =>
                      _subOpener(chat, run) ??
                      adeDbResult(
                        context,
                        run,
                        databases: t.databases,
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
                    retried: chat.retried(run),
                    onRetry: (scope) => chat.retryDenied(run, scope),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final body = Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              Listener(
                onPointerDown: (e) => _held = e.kind == PointerDeviceKind.mouse,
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
                    scroll: _scroll,
                    push: _pinPush,
                    onJump: _jumpToPrompt,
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
            claude: describeClaude(chat.claudePath, chat.claudeVersion),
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
    return _dropTarget(body);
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
            footer: _QueuedLine(onSendNow: () => unawaited(_sendNow(e))),
            onTapLink: _link,
          ),
        ),
    ],
  );

  Widget _composer(BuildContext context, AgentChat chat) {
    final t = widget.tabContext;
    final phone = MediaQuery.sizeOf(context).width < composerSheetBelow;
    ComposerInfo info() {
      final reported = chat.modelId;
      final launched = t.tab.model;
      // What the agent was launched on is its pick until Claude says it runs
      // another: nothing else names a launch's window.
      final pick =
          chat.modelAlias ??
          (launched != null &&
                  (reported == null ||
                      ComposerInfo.runs(chat.catalog, launched, reported))
              ? launched
              : null);
      final id = reported ?? launched;
      return ComposerInfo(
        modelId: id,
        modelName:
            ChatModel.shortName(id) ?? ChatModel.shortName(chat.modelAlias),
        modelAlias: pick,
        effort: chat.effort,
        catalog: chat.catalog,
        recommendedEffort: chat.recommendedEffort,
        appliedEffort: chat.appliedEffort,
        ultracode: chat.ultracode,
        contextTokens: chat.context?.recounting ?? false
            ? null
            : chat.context?.tokens,
        contextWindow: chat.context?.window,
        tokensIn: chat.tokensIn,
        tokensOut: chat.tokensOut,
        costUsd: chat.costUsd,
        limits: chat.quota?.windows ?? const [],
        canPickModel: chat.canChange,
        canPickEffort: chat.canChange,
        canCompact: chat.canChange && !chat.working,
      );
    }

    InfoChip chip(InfoChipPart part, {bool compact = false}) => InfoChip(
      part: part,
      compact: compact,
      box: _focus,
      listenable: chat,
      onPickModel: (alias) => chat.setModel(alias),
      onPickEffort: (level) => chat.setEffort(level ?? ChatEffort.defaultLabel),
      onUltracode: chat.setUltracode,
      onCompact: () => chat.send('/compact'),
      info: info,
    );
    // Claude's mode, changed for every device: live, or for Bypass by the
    // relay starting Claude again with --resume.
    Widget? modeChip(bool compact) => chat.permission == null
        ? null
        : ModeChip(
            box: _focus,
            compact: compact,
            mode: chat.permission!,
            enabled: chat.canChange,
            disabledHint: 'Not attached to the agent.',
            onPick: (mode) async {
              if (mode == chat.permission) return;
              if (mode == ChatPermission.bypass &&
                  !await confirmBypass(context, restarts: true)) {
                return;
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
    // A phone has no ↑: its history, right of the mode.
    Widget? history() => !phone || _prompts.isEmpty
        ? null
        : IconButton(
            key: const ValueKey('history-button'),
            tooltip: 'Prompt history',
            visualDensity: VisualDensity.compact,
            iconSize: 20,
            onPressed: () => unawaited(_historyList()),
            icon: const Icon(Icons.history),
          );
    // Out of sight, as under another tab: listening ends, the words kept.
    if (_dictation.busy && !Visibility.of(context)) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_dictation.finish()),
      );
    }
    final palette = TermulThemeData.of(context).palette;
    if (_text case final MarkdownEditingController markdown) {
      markdown
        ..mono = terminalSettings.value.fontFamily
        ..dim = palette.dim
        ..accent = palette.accent
        // See-through, so a selection over code still shows.
        ..panel = palette.text.withValues(alpha: 0.08)
        ..quoteInk = palette.dim
        ..languageInk = palette.green
        ..codeBrightness = Theme.of(context).brightness;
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
                commands: chat.slashCommands == null
                    ? const AsyncSnapshot.nothing()
                    : AsyncSnapshot.withData(
                        ConnectionState.done,
                        chat.slashCommands!,
                      ),
                child: AgentComposer(
                  boxKey: _composerKey,
                  focus: _focus,
                  folder: t.project.name,
                  folderPath: t.project.path,
                  machine: t.session.host.displayName,
                  ring: chip(InfoChipPart.ring),
                  attachments: AttachStrip(
                    items: _composerItems,
                    changes: _attachTick,
                    tiles: true,
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                  ),
                  field: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _onMentionKey,
                    child: Actions(
                      actions: {
                        PasteTextIntent: _PasteImageOrText(
                          _pasteImage,
                          _gate.hold,
                        ),
                      },
                      child: quoted(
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
                    IconButton(
                      key: const ValueKey('attach-button'),
                      tooltip: 'Attach a file or picture',
                      visualDensity: VisualDensity.compact,
                      iconSize: 20,
                      onPressed: _pickFiles,
                      icon: const Icon(Icons.add),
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
                              ((_composerEmpty && !_gate.busy) ||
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
                              label: _gate.waiting ? 'Attaching…' : 'Send',
                              logName: 'Agent send',
                              icon: _gate.waiting ? null : Icons.arrow_upward,
                              leading: _gate.waiting
                                  ? const TuiSpinner(size: 10)
                                  : null,
                              variant:
                                  (_composerEmpty && !_gate.busy) ||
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
    this.claude = '',
    this.startedVersion,
  });

  /// The claude the relay started, as it reported it: path and version.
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

  @override
  void initState() {
    super.initState();
    _signedInBefore = widget.signIn.phase == SignInPhase.done;
    if (widget.startedVersion != null) {
      currentClaudeVersion(widget.open).then((v) {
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
          TuiText("Claude isn't signed in on ${widget.host}", bold: true),
          const SizedBox(height: 4),
          TuiText(
            widget.claude.isEmpty
                ? 'The claude on the host says it is not signed in.'
                : '${widget.claude} says it is not signed in.',
            tone: TuiTextTone.muted,
            size: 12,
          ),
          if (_current != null &&
              widget.startedVersion != null &&
              _current != widget.startedVersion) ...[
            const SizedBox(height: 4),
            TuiText(
              'Started with ${widget.startedVersion}; Retry restarts with the '
              'current claude ($_current).',
              tone: TuiTextTone.muted,
              size: 12,
              key: const ValueKey('claude-version-differs'),
            ),
          ],
          const SizedBox(height: 4),
          if (running) ...[
            const SizedBox(height: 6),
            SignInFlow(signIn: signIn),
          ] else ...[
            TuiText(
              'Sign in runs claude auth login on ${widget.host} and shows its '
              'address here. Every agent on this host then starts again, a '
              'busy one when its turn ends.',
              tone: TuiTextTone.muted,
              size: 12,
            ),
            if (failed) ...[
              const SizedBox(height: 6),
              TuiText(
                signIn.stillSignedOut && mac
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
                TuiButton(
                  label: 'Retry',
                  variant: TuiButtonVariant.secondary,
                  logName: 'Agent retry sign in',
                  onPressed: widget.onRetry,
                ),
              ],
            ),
          ],
          if (mac && !running) ...[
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
  });

  final String host;
  final bool windows;
  final void Function(String text)? onType;
  final VoidCallback? onRetry;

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
        TuiText("Claude Code isn't installed on $host", bold: true),
        const SizedBox(height: 6),
        TuiText(
          'The agent runs the claude your own shell runs, and finds none. '
          '$appName does not bring one.',
          tone: TuiTextTone.muted,
          size: 12,
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            TuiButton(
              label: 'Install Claude Code',
              logName: 'Agent install claude',
              onPressed: onType == null ? null : () => _install(context),
            ),
            TuiButton(
              label: 'Retry',
              variant: TuiButtonVariant.secondary,
              logName: 'Agent retry install',
              onPressed: onRetry,
            ),
          ],
        ),
      ],
    );
  }
}

/// Under a queued message: "Queued · Send now".
class _QueuedLine extends StatelessWidget {
  const _QueuedLine({required this.onSendNow});

  final VoidCallback onSendNow;

  @override
  Widget build(BuildContext context) {
    final link = TuiButton(
      key: const ValueKey('send-now'),
      label: 'Send now',
      logName: 'Send now',
      variant: TuiButtonVariant.link,
      size: TuiButtonSize.small,
      onPressed: onSendNow,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const TuiText('Queued ·', tone: TuiTextTone.dim, size: 11),
        isDesktop ? TuiTooltip(message: '⌃X ⌃S', child: link) : link,
      ],
    );
  }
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

/// Paste in the box: a picture on the clipboard is attached, and the field's
/// own text paste happens only when there was none.
class _PasteImageOrText extends Action<PasteTextIntent> {
  _PasteImageOrText(this.take, this.hold);

  final Future<bool> Function() take;

  /// A send waits for a paste, a text one too.
  final Future<void> Function(Future<void> Function() work) hold;

  @override
  Object? invoke(PasteTextIntent intent) {
    final text = callingAction;
    unawaited(
      hold(() async {
        if (await take()) return;
        final pasted = text?.invoke(intent);
        if (pasted is Future) await pasted;
      }),
    );
    return null;
  }
}

class _Tick extends ChangeNotifier {
  void poke() => notifyListeners();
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
