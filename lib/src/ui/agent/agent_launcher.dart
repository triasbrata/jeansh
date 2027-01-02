import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../../dictation.dart';
import '../../agent/agent_attach.dart';
import '../../agent/agent_chat.dart' show BackendInfo;
import '../../agent/agent_cli.dart';
import '../../agent/agent_import.dart';
import '../../agent/agent_search.dart';
import '../../agent/command_check.dart';
import '../../agent/workspace.dart';
import '../../chat/claude_chat.dart' show ChatModel, ChatPermission, ClaudeChat;
import '../../chat/claude_models.dart'
    show hostModelCatalog, lastModelCatalog, modelCatalogVersion;
import '../../chat/slash_commands.dart';
import '../../files/file_browser.dart';
import '../../files/transfers.dart';
import '../../platform.dart';
import '../../session/duplicate_command.dart' show hasControl;
import '../../session/terminal_session.dart' show SshSessionException;
import '../composer_chips.dart'
    show
        ComposerInfo,
        composerSheetBelow,
        confirmBypass,
        modeColour,
        modeIcon,
        showComposerMenu;
import '../dictation_ui.dart';
import '../markdown_input.dart';
import '../model_menu.dart';
import '../owned_routes.dart';
import '../settings_page.dart' show terminalSettings;
import '../slash_command_menu.dart';
import '../terminal_paste.dart' show clipboardImage;
import '../termul/tui_on_colour.dart';
import '../toast.dart';
import '../tui.dart';
import 'agent_composer.dart';
import 'agent_composer_extras.dart';
import 'agent_defaults.dart';
import 'agent_tab_view.dart' show agentPickOverride;
import 'message_attach.dart';

/// Commands that act on a session, which a new agent does not have yet.
const _needsSession = {
  'agents',
  'clear',
  'color',
  'compact',
  'context',
  'recap',
};

/// What the launcher returns.
sealed class LauncherChoice {
  const LauncherChoice();
}

/// A new agent in [projectId], [text] and [images] its first message. [model],
/// [permission], and [backend] are what applies to this one.
class LaunchNew extends LauncherChoice {
  const LaunchNew({
    required this.projectId,
    required this.text,
    required this.model,
    required this.permission,
    this.backend = AgentBackend.defaultId,
    this.effort,
    this.images = const [],
  });
  final String projectId;
  final List<AttachedImage> images;
  final String text;
  final String model;
  final String permission;
  final String backend;

  /// The level the agent is given, or null for the model's own.
  final String? effort;
}

/// A terminal in [projectId], '' for one of no project, running [command]
/// where one was typed.
class LaunchTerminal extends LauncherChoice {
  const LaunchTerminal(this.projectId, {this.command = ''});
  final String projectId;
  final String command;
}

/// "Open database": one of those saved is picked next.
class LaunchDatabase extends LauncherChoice {
  const LaunchDatabase();
}

/// "Import several sessions…": the multi-select import, with the choice of
/// the workspace they go into.
class LaunchImportSeveral extends LauncherChoice {
  const LaunchImportSeveral();
}

/// An agent of this host, to switch to.
class LaunchSwitch extends LauncherChoice {
  const LaunchSwitch(this.ws, this.tab);
  final String ws;
  final String tab;
}

/// A Claude Code session of this machine that ADE does not hold, to import
/// and resume.
class LaunchImport extends LauncherChoice {
  const LaunchImport(this.session);
  final ImportSession session;
}

/// An agent the launcher can switch to, as the window knows it.
class LauncherAgent {
  const LauncherAgent({
    required this.ws,
    required this.tab,
    required this.name,
    required this.where,
    this.status = '',
  });
  final String ws;
  final String tab;
  final String name;

  /// `workspace › project`.
  final String where;
  final String status;
}

/// ⌘T / Ctrl+T, New Tab and +: a bar in the middle of the window, as a
/// browser's address bar, to start an agent with a first message or to find one
/// that exists, an agent of this host or a Claude Code session of this machine.
/// With [openers] it offers a terminal and a database too, and, where
/// [isCommand] says the first word typed is a command in the terminal's folder,
/// a terminal that runs what is typed.
///
/// Picking "New agent" (or ⌘Enter, Ctrl+Enter), or typing what nothing
/// matches, turns the panel into the new agent's composer; Escape there goes
/// back to the list.
///
/// [machine] names the window's host, [current] the agent on show, which is
/// not the row picked to begin with. [loadCommands] and [loadFiles] read a
/// folder's slash commands and files on the host, for `/` and `@` in the new
/// agent's box; null, and the box has neither. [files] is where a file
/// attached to the first message goes up to, [run] runs a command there, and
/// [connected] says whether the host can be reached now.
Future<LauncherChoice?> showAgentLauncher(
  BuildContext context, {
  required List<AgentProject> projects,
  Map<String, Color> colours = const {},
  AgentProject? project,
  required List<LauncherAgent> agents,
  required AgentSearch search,
  required Future<List<ImportSession>> Function() loadSessions,
  List<HostBackend>? backends,
  Future<List<HostBackend>> Function()? loadBackends,
  AgentDefaults? defaults,
  bool sessionsOnly = false,
  bool openers = false,
  String machine = '',
  String host = '',
  (String ws, String tab)? current,
  Future<List<SlashCommand>> Function(String cwd)? loadCommands,
  Future<ProjectFiles> Function(String cwd)? loadFiles,
  Future<bool> Function(String word, String folder)? isCommand,
  FileBrowser? Function()? files,
  Future<String> Function(String command)? run,
  bool Function()? connected,
  @visibleForTesting
  Future<({String path, String name})?> Function()? clipboardPicture,
}) => showDialog<LauncherChoice>(
  context: context,
  builder: (ctx) => AgentLauncher(
    projects: projects,
    colours: colours,
    project: project,
    agents: agents,
    search: search,
    loadSessions: loadSessions,
    backends: backends,
    loadBackends: loadBackends,
    defaults: defaults ?? agentDefaults,
    sessionsOnly: sessionsOnly,
    openers: openers,
    machine: machine,
    host: host,
    current: current,
    loadCommands: loadCommands,
    loadFiles: loadFiles,
    isCommand: isCommand,
    files: files,
    run: run,
    connected: connected,
    clipboardPicture: clipboardPicture,
  ),
);

/// [showAgentLauncher] over one host, where [run] runs a command: [cli] is its
/// jeansh-agent and [open] the channel its conversations are searched over.
/// The agents offered are [workspaces]', the last used ([recent]) first, each
/// doing what [status] says.
Future<LauncherChoice?> showHostLauncher(
  BuildContext context, {
  required AgentRun run,
  required AgentCli cli,
  required AgentSearchOpen open,
  required AgentRecent recent,
  required List<Workspace> Function() workspaces,
  required String Function(String ws, String tab) status,
  required List<AgentProject> projects,
  Map<String, Color> colours = const {},
  AgentProject? project,
  List<HostBackend>? backends,
  bool sessionsOnly = false,
  bool openers = false,
  String machine = '',
  String host = '',
  (String ws, String tab)? current,
  FileBrowser? Function()? files,
  bool Function()? connected,
}) async {
  final used = [for (final r in await recent.load()) '${r.ws}/${r.tab}'];
  int rank(LauncherAgent a) {
    final i = used.indexOf('${a.ws}/${a.tab}');
    return i < 0 ? 1 << 20 : i;
  }

  final agents = <LauncherAgent>[
    for (final w in workspaces())
      for (final p in w.projects)
        for (final t in p.tabs)
          LauncherAgent(
            ws: w.id,
            tab: t.id,
            name: t.name,
            where: '${w.name} › ${p.name}',
            status: status(w.id, t.id),
          ),
  ]..sort((a, b) => rank(a).compareTo(rank(b)));
  if (!context.mounted) return null;
  final search = AgentSearch(open);
  try {
    return await showAgentLauncher(
      context,
      loadCommands: (cwd) async {
        final said = await run(ClaudeChat.slashCommandsCommand(cwd: cwd))
            .timeout(const Duration(seconds: 30));
        return SlashCommand.parse(said) ??
            (throw const FormatException('The host listed no commands.'));
      },
      loadFiles: (cwd) async =>
          ProjectFiles.parse(await run(AgentCommands.files(cwd))),
      isCommand: (word, folder) async =>
          CommandCheck.parse(await run(CommandCheck.command(word, folder))) ??
          (throw const FormatException('The host did not say.')),
      projects: projects,
      colours: colours,
      project: project,
      agents: agents,
      search: search,
      sessionsOnly: sessionsOnly,
      openers: openers,
      machine: machine,
      host: host,
      current: current,
      files: files,
      run: run,
      connected: connected,
      backends: backends,
      loadBackends: backends == null ? cli.backends : null,
      loadSessions: () async => [
        for (final g in await cli.importList())
          for (final s in g.sessions)
            if (importedInto(s.sessionId, workspaces()) == null) s,
      ],
    );
  } finally {
    search.dispose();
  }
}

class _Item {
  const _Item(
    this.id,
    this.icon,
    this.title,
    this.detail,
    this.action,
    this.choice, {
    this.code = false,
    this.badge,
    this.badgeIcon,
    this.badgeTone = TuiTextTone.muted,
  });
  final String id;
  final IconData icon;
  final String title;
  final String detail;
  final String action;

  /// Null: the row that opens the new agent's composer.
  final LauncherChoice? choice;

  /// [detail] is a command: in the terminal's font, and shown whole.
  final bool code;
  final String? badge;
  final IconData? badgeIcon;
  final TuiTextTone badgeTone;
}

class AgentLauncher extends StatefulWidget {
  const AgentLauncher({
    super.key,
    required this.projects,
    this.colours = const {},
    required this.agents,
    required this.search,
    required this.loadSessions,
    this.backends,
    this.loadBackends,
    required this.defaults,
    this.project,
    this.sessionsOnly = false,
    this.openers = false,
    this.machine = '',
    this.host = '',
    this.current,
    this.loadCommands,
    this.loadFiles,
    this.isCommand,
    this.files,
    this.run,
    this.connected,
    this.clipboardPicture,
  });

  /// The host's files as they are when asked: a reconnect makes them anew.
  final FileBrowser? Function()? files;
  final Future<String> Function(String command)? run;

  /// Whether the host can be reached now; null where it always can.
  final bool Function()? connected;

  /// Where a paste looks for a picture; the system's clipboard where null.
  final Future<({String path, String name})?> Function()? clipboardPicture;
  final Future<bool> Function(String word, String folder)? isCommand;
  final Future<List<SlashCommand>> Function(String cwd)? loadCommands;
  final Future<ProjectFiles> Function(String cwd)? loadFiles;
  final String machine;

  /// The window's host id: whose model list the chips offer.
  final String host;
  final (String ws, String tab)? current;
  final List<AgentProject> projects;

  /// The colour of each project's folder icon, by its id.
  final Map<String, Color> colours;
  final AgentProject? project;
  final List<LauncherAgent> agents;
  final AgentSearch search;
  final Future<List<ImportSession>> Function() loadSessions;
  final List<HostBackend>? backends;
  final Future<List<HostBackend>> Function()? loadBackends;
  final AgentDefaults defaults;
  final bool sessionsOnly;
  final bool openers;

  @override
  State<AgentLauncher> createState() => _AgentLauncherState();
}

class _AgentLauncherState extends State<AgentLauncher>
    with MessageAttach<AgentLauncher> {
  /// The list's filter and, on a desktop drawn as Markdown, the new agent's
  /// message.
  final TextEditingController _text = isDesktop
      ? MarkdownEditingController(
          mono: '',
          dim: Colors.grey,
          accent: Colors.grey,
          panel: Colors.transparent,
          hidesMarkers: true,
        )
      : TextEditingController();

  /// A node for each field: one shared by both kept the focus across the swap,
  /// and the field that came in had no keyboard until it was clicked.
  final _listFocus = FocusNode();
  final _writeFocus = FocusNode();
  FocusNode get _focus => _writing ? _writeFocus : _listFocus;

  /// Dictation into the box, the list's filter or the new agent's message.
  late final _dictation = Dictation(
    _text,
    onProblem: (message) {
      if (mounted) dictationProblem(context, message);
    },
    onInserted: () => _onTyped(_text.text),
  );

  /// The row picked by hand (the arrows, Tab, its project); null while the
  /// launcher picks by itself.
  String? _hand;

  /// The row picked by itself, and the one Enter still runs for [_grace] after
  /// results moved that pick.
  String? _auto;
  String? _held;
  Timer? _holdTimer;
  static const _grace = Duration(milliseconds: 500);

  /// The matches of the words typed, in the order they first showed.
  final _shown = <String>{};
  String? _shownFor;

  /// What the host said of a first word, null while asked; and those it did
  /// not answer, not asked again. See [_checkKey].
  final _checks = <(String, String), bool?>{};
  final _unanswered = <(String, String)>{};

  /// Those of [_unanswered] that never reached the host: asked again once it
  /// is back.
  final _offline = <(String, String)>{};
  Timer? _checkTimer;
  bool _asking = false;
  static const _pause = Duration(milliseconds: 600);
  static const _answerIn = Duration(seconds: 5);

  /// The first word the terminal row stays for while the host is asked again,
  /// from another folder.
  String? _runWas;

  /// The composer just opened by itself: an Enter meant for the list is not
  /// to send.
  Timer? _opened;

  /// How many rows ↓ has gone down from a text of several lines: ↑ comes back
  /// up them before it moves the caret.
  int _down = 0;

  /// The host's sessions could not be listed.
  bool _noSessions = false;

  /// A screen reader was told that a search is on.
  bool _heard = false;

  /// Each row's own, to scroll to it.
  final _rowKeys = <String, GlobalKey>{};

  List<ImportSession>? _sessions;
  List<HostBackend>? _hostBackends;
  late bool _sessionsOnly = widget.sessionsOnly;

  /// The panel is the new agent's composer rather than the list.
  bool _writing = false;

  /// What was written when Escape left the composer: nothing matching it does
  /// not open the composer again until it changes.
  String? _backFrom;

  /// Something is attached: what is written is a message, not a search.
  bool _carried = false;

  /// Each folder's commands and files, once asked for.
  final _commands = <String, AsyncSnapshot<List<SlashCommand>>>{};
  final _files = <String, AsyncSnapshot<ProjectFiles>>{};

  /// The `@` being typed in the composer, and its picked row.
  MentionQuery? _mention;
  int _mentionAt = 0;

  // The overrides for this agent only: null is "what Settings says".
  String? _project;

  /// The new terminal's project: none until the user picks one, whatever the
  /// sidebar is on.
  String _terminalProject = '';
  String? _backend;
  String? _model;
  ({String? level})? _effort;
  String? _permission;

  late final Listenable _catalogUpdates = Listenable.merge([
    lastModelCatalog,
    modelCatalogVersion,
  ]);

  @override
  TextEditingController get attachText => _text;
  @override
  FileBrowser? get attachFiles {
    try {
      return widget.files?.call();
    } on SshSessionException {
      return null; // Still connecting.
    }
  }

  @override
  Future<String> Function(String command)? get attachRun => widget.run;
  @override
  bool get attachConnected => widget.connected?.call() ?? true;
  @override
  String get attachHost => widget.machine;
  @override
  String get attachProject => _chosen.path;
  @override
  String? get attachBlocked => widget.projects.isEmpty
      ? 'Nothing can be attached: there is no project to put it in.'
      : _sessionsOnly
      ? 'A session takes no attachments. Turn off Sessions to start an agent.'
      : null;
  @override
  Future<List<({String path, String name})>> Function()? get attachPicker =>
      agentPickOverride;
  @override
  Future<({String path, String name})?> Function() get attachClipboard =>
      widget.clipboardPicture ?? clipboardImage;

  /// The first attachment takes the words on to the composer; without the
  /// last one they are a search again.
  @override
  void attachmentsChanged({bool added = false}) {
    final had = _carried;
    _carried = attached.isNotEmpty;
    if (_writing) return;
    if (added) return _write(keepCaret: true);
    if (!had || _carried) return;
    _backFrom = _typed;
    widget.search.query(_text.text);
    _wantCheck();
    setState(() {
      _hand = null;
      _settle();
    });
  }

  @override
  void initState() {
    super.initState();
    widget.search.addListener(_changed);
    _text.addListener(_onText);
    _auto = _autoId(_items());
    _hostBackends = widget.backends;
    if (_hostBackends == null && widget.loadBackends != null) {
      unawaited(
        widget.loadBackends!().then((list) {
          if (!mounted) return;
          setState(() => _hostBackends = list);
        }, onError: (_) {}),
      );
    }
    widget.loadSessions().then(
      (s) {
        _sessions = s;
        _changed();
      },
      onError: (_) {
        _sessions = const [];
        _noSessions = true;
        _changed();
      },
    );
  }

  @override
  void dispose() {
    // What still goes up goes with the panel. Not now: the window's transfer
    // bar listens, and the tree is locked.
    final going = [
      for (final a in attached)
        if (a.uploading) ?a.transfer,
    ];
    scheduleMicrotask(() => going.forEach(transfers.cancel));
    widget.search.removeListener(_changed);
    _holdTimer?.cancel();
    _checkTimer?.cancel();
    _opened?.cancel();
    _dictation.dispose();
    _text.dispose();
    _listFocus.dispose();
    _writeFocus.dispose();
    super.dispose();
  }

  /// Results came in: from the search, the sessions or the command check.
  void _changed() {
    if (!mounted) return;
    setState(_resultsIn);
    _after();
  }

  void _after() {
    _announce();
    _maybeWrite();
  }

  /// Where results moved the row picked by itself, Enter does for a moment what
  /// it did: nobody can stop a key already on its way down. Where they took the
  /// row picked by hand, it does nothing for that moment.
  void _resultsIn() {
    final items = _items();
    final now = _autoId(items);
    if (_hand != null && items.every((i) => i.id != _hand)) {
      _hand = null;
      _hold('');
    } else if (_hand == null && now != _auto) {
      _hold(_held ?? _auto ?? '');
    }
    _auto = now;
  }

  /// Enter runs the row [id], '' for none, for [_grace].
  void _hold(String id) {
    _held = id;
    _holdTimer?.cancel();
    _holdTimer = Timer(_grace, () => _held = null);
  }

  /// The pick as it is now is what the user sees: nothing held.
  void _settle() {
    _holdTimer?.cancel();
    _held = null;
    _auto = _autoId(_items());
  }

  void _pickByHand(String id) {
    _holdTimer?.cancel();
    _held = null;
    _hand = id;
  }

  void _onTyped(String v) {
    if (v.trim() != _backFrom) _backFrom = null;
    // The same words searched again would empty the list for a moment.
    if (!_carried && v.trim() != widget.search.state.query) {
      widget.search.query(v);
    }
    _wantCheck();
    setState(() {
      _hand = null;
      _settle();
    });
    _after();
  }

  bool get _loading =>
      !_carried &&
      (_sessions == null || (!_sessionsOnly && widget.search.state.searching));

  /// Tells a screen reader that a search started, and what it found, once each.
  void _announce() {
    if (_carried) return;
    final on = _typed.isNotEmpty && _loading;
    if (on == _heard) return;
    _heard = on;
    if (_typed.isEmpty) return;
    final found = _items()
        .where((i) => i.id.startsWith('agent-') || i.id.startsWith('session-'))
        .length;
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        on
            ? 'Searching conversations'
            : widget.search.state.error != null && !_sessionsOnly
            ? 'Search failed'
            : found == 0
            ? 'Nothing found'
            : '$found found',
        Directionality.of(context),
      ),
    );
  }

  /// What a new terminal would run: the words typed, where they are one line.
  String? get _command {
    if (_carried ||
        !widget.openers ||
        _sessionsOnly ||
        widget.isCommand == null) {
      return null;
    }
    final q = _typed;
    // Several lines hold a newline, which is a control character.
    if (hasControl(q) || CommandCheck.firstWord(q).isEmpty) return null;
    return q;
  }

  /// A name is the same command in every folder; a path is not.
  (String, String) get _checkKey {
    final word = CommandCheck.firstWord(_typed);
    return (word, word.contains('/') ? _terminalFolder() : '');
  }

  /// Whether the host has yet to say about what is typed.
  bool get _checking =>
      _command != null &&
      _checks[_checkKey] == null &&
      !_unanswered.contains(_checkKey);

  /// Whether the terminal row shows: the host said yes, or did of this word
  /// and is being asked again.
  bool get _runs {
    if (_command == null) return false;
    final key = _checkKey;
    return _checks[key] ?? (_runWas == key.$1 && !_unanswered.contains(key));
  }

  /// Asks the host about the first word once the typing pauses.
  void _wantCheck() {
    _checkTimer?.cancel();
    if (attachConnected) {
      _unanswered.removeAll(_offline);
      _offline.clear();
    }
    if (_command == null) return;
    _checkTimer = Timer(_pause, _askHost);
  }

  /// Asks about what is typed now, each question once and one at a time: the
  /// host starts a shell for each.
  void _askHost() {
    if (_asking || !mounted || _command == null) return;
    final key = _checkKey;
    if (_checks.containsKey(key) || _unanswered.contains(key)) return;
    unawaited(_check(key));
  }

  Future<void> _check((String, String) key) async {
    _asking = true;
    _checks[key] = null;
    bool? said;
    try {
      said = await widget.isCommand!(key.$1, _terminalFolder()).timeout(
        _answerIn,
      );
    } on SshSessionException {
      _offline.add(key);
    } catch (_) {
      // No answer: no row, and no error.
    }
    _asking = false;
    if (!mounted) return;
    if (said == null) {
      _checks.remove(key);
      _unanswered.add(key);
    } else {
      _checks[key] = said;
    }
    _changed();
    // What was typed while it was asked, where its pause is over too. Never
    // the same question again, or one that fails at once would not end.
    if (!(_checkTimer?.isActive ?? false) && _checkKey != key) _askHost();
  }

  /// Escape ends dictation first; [then] is what it does with none.
  void _escape(VoidCallback then) {
    if (_dictation.busy) {
      unawaited(_dictation.finish());
    } else {
      then();
    }
  }

  String? get _listeningHint => switch (_dictation.state) {
    DictationState.listening => 'Listening…',
    DictationState.transcribing => 'Transcribing…',
    DictationState.idle => null,
  };

  String get _typed => _text.text.trim();

  String get _projectId =>
      _project ?? (widget.project ?? widget.projects.first).id;
  String get _defaultBackend => widget.projects.isEmpty
      ? AgentBackend.defaultId
      : _chosen.defaultBackend ?? AgentBackend.defaultId;
  String get _backendId => _backend ?? _defaultBackend;
  List<ChatPermission> get _availableModes =>
      BackendInfo.defaultsFor(_backendId).modes;
  String get _modelAlias =>
      _model ??
      (_backendId == AgentBackend.defaultId
          ? widget.defaults.value.model
          : ChatModel.defaultAlias);
  String? get _effortLevel => switch (_effort) {
    null =>
      _backendId == AgentBackend.defaultId
          ? widget.defaults.effort.value
          : null,
    final picked => picked.level,
  };
  String get _permissionFlag {
    final raw = _permission ?? widget.defaults.value.permission;
    final parsed = ChatPermission.reported(raw);
    if (parsed == null || !_availableModes.contains(parsed)) {
      return ChatPermission.manual.flag;
    }
    return parsed.flag;
  }

  bool _matches(String q, Iterable<String> fields) {
    final hay = fields.join('\n').toLowerCase();
    return q
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .every(hay.contains);
  }

  /// Whether every word of [q] starts a word of [name].
  bool _names(String q, String name) {
    final words = name.toLowerCase().split(' ');
    return q
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .every((typed) => words.any((w) => w.startsWith(typed)));
  }

  /// The rows as they show. With words typed: what matches, the terminal that
  /// would run them, then New agent. With none, New agent and the openers lead.
  List<_Item> _items() {
    final q = _typed;
    final items = <_Item>[];
    final matches = <_Item>[];
    // With something attached no other row can be run, and lose it.
    if (_carried) return [_newFrom(q)];
    if (!_sessionsOnly) {
      final openers = [
        if (widget.openers) ...[
          _Item(
            'terminal',
            Icons.terminal,
            'New terminal',
            'Enter opens it at once, in ${_terminalFolder()}',
            'Open',
            LaunchTerminal(_terminalProject),
          ),
          const _Item(
            'database',
            Icons.storage_outlined,
            'Open database',
            'Saved connections and database files',
            'Open',
            LaunchDatabase(),
          ),
        ],
      ];
      if (q.isEmpty) {
        items.addAll([
          const _Item(
            'new',
            Icons.auto_awesome_outlined,
            'New agent',
            _newAgentSays,
            'Write prompt',
            null,
          ),
          ...openers,
        ]);
      } else {
        matches.addAll(openers.where((item) => _names(q, item.title)));
      }
      final seen = <String>{};
      void agent(LauncherAgent a, [String said = '']) {
        if (!seen.add('${a.ws}/${a.tab}')) return;
        matches.add(
          _Item(
            'agent-${a.ws}-${a.tab}',
            Icons.auto_awesome_outlined,
            a.name,
            // What was said that matched, else where the agent is.
            said.isNotEmpty
                ? said
                : [a.where, if (a.status.isNotEmpty) a.status].join(' · '),
            'Switch to agent',
            LaunchSwitch(a.ws, a.tab),
          ),
        );
      }

      if (q.isEmpty) {
        widget.agents.take(5).forEach(agent);
      } else {
        for (final a in widget.agents) {
          if (_matches(q, [a.name, a.where])) agent(a);
        }
        for (final h in widget.search.state.hits) {
          final known = widget.agents
              .where((a) => a.ws == h.ws && a.tab == h.tab)
              .firstOrNull;
          agent(
            known ??
                LauncherAgent(
                  ws: h.ws,
                  tab: h.tab,
                  name: h.tabName,
                  where: '${h.wsName} › ${h.projectName}',
                ),
            h.isMeta ? '' : h.snippet,
          );
        }
      }
    }
    final sessions = [...?_sessions]
      ..sort((a, b) => b.effectiveTimestamp.compareTo(a.effectiveTimestamp));
    final pool = q.isEmpty
        ? sessions.take(_sessionsOnly ? 30 : 5)
        : sessions.where(
            (s) => _matches(q, [
              s.title,
              s.cwd,
              s.name,
              s.backend,
              s.backendLabel,
            ]),
          );
    for (final s in pool) {
      matches.add(
        _Item(
          'session-${s.sessionId}',
          Icons.history,
          s.title,
          [
            folderName(s.cwd),
            if (s.started != null) agentAgo(s.started),
            s.stateLabel,
          ].join(' · '),
          'Import & resume',
          LaunchImport(s),
          badge: s.backendLabel,
          badgeIcon: agentBackendIcon(s.backend),
          badgeTone: s.backend == AgentBackend.agy
              ? TuiTextTone.accent
              : TuiTextTone.muted,
        ),
      );
    }
    if (q.isEmpty) return items..addAll(matches);
    final command = _command;
    return [
      ..._inOrder(matches),
      if (command != null && _runs)
        _Item(
          'run',
          Icons.terminal,
          'Run in a new terminal',
          command,
          'Run',
          LaunchTerminal(_terminalProject, command: command),
          code: true,
        ),
      if (!_sessionsOnly) _newFrom(q),
    ];
  }

  /// The New agent row, naming what is written.
  _Item _newFrom(String q) => _Item(
    'new',
    Icons.add,
    q.isEmpty
        ? 'New agent'
        : 'New agent · ${q.replaceAll(RegExp(r'\s+'), ' ')}',
    _newAgentSays,
    'Write prompt',
    null,
  );

  /// [matches] in the order they first showed for the words typed: what comes
  /// later goes below, so that no row moves from under the hand.
  List<_Item> _inOrder(List<_Item> matches) {
    final asked = '$_sessionsOnly $_typed';
    if (asked != _shownFor) {
      _shownFor = asked;
      _shown.clear();
    }
    _shown.addAll(matches.map((m) => m.id));
    final byId = {for (final m in matches) m.id: m};
    return [for (final id in _shown) ?byId[id]];
  }

  static const _newAgentSays = 'Write the first message, then start';

  /// Where the new terminal opens: its project's folder, else the home.
  String _terminalFolder() =>
      widget.projects
          .where((p) => p.id == _terminalProject)
          .firstOrNull
          ?.path ??
      '~';

  String _projectName([String? id]) =>
      widget.projects.firstWhere((p) => p.id == (id ?? _projectId)).name;

  /// The projects a row's choice goes through; a terminal may have none.
  List<(String, String)> _choices({required bool terminal}) => [
    if (terminal) ('', 'No project'),
    for (final p in widget.projects) (p.id, p.name),
  ];

  void _pickProject(String id, {required bool terminal}) {
    final moved = !terminal && id != _projectId;
    setState(() {
      if (!terminal) {
        final prevBackend = _backendId;
        _project = id;
        if (_backendId != prevBackend) {
          _model = null;
          _effort = null;
          if (_permission != null) {
            final parsed = ChatPermission.reported(_permission);
            if (parsed == null || !_availableModes.contains(parsed)) {
              _permission = null;
            }
          }
        }
        return;
      }
      _runWas = _runs ? _checkKey.$1 : null;
      _terminalProject = id;
      _resultsIn();
    });
    // A path typed is looked for from the terminal's folder.
    if (terminal) _wantCheck();
    // What went up into the other project's folder goes up into this one's.
    if (moved) reattachFiles();
    _focus.requestFocus();
  }

  /// Tab on a row with a project choice: the next one.
  void _nextProject({required bool terminal}) {
    final ids = [for (final (id, _) in _choices(terminal: terminal)) id];
    final at = ids.indexOf(terminal ? _terminalProject : _projectId);
    _pickProject(ids[(at + 1) % ids.length], terminal: terminal);
  }

  /// The project choice on the New agent and terminal rows, framed on the row
  /// [picked].
  Widget? _rowProject(String item, {required bool picked}) {
    if (!_hasChoice(item)) return null;
    final terminal = item != 'new';
    final id = terminal ? _terminalProject : _projectId;
    final choices = _choices(terminal: terminal);
    return _Chip<String>(
      keyName: switch (item) {
        'run' => 'run-project',
        'terminal' => 'terminal-project',
        _ => 'agent-project',
      },
      icon: Icons.folder_outlined,
      tint: widget.colours[id],
      leading: (v) => TuiProjectIcon(widget.colours[v]),
      picked: id,
      label: id.isEmpty ? 'No project' : _projectName(id),
      framed: picked,
      options: choices.length > 1 ? choices : const [],
      onPicked: (v) {
        // On the row already picked, results must not take the pick from it.
        if (picked) setState(() => _pickByHand(item));
        _pickProject(v, terminal: terminal);
      },
    );
  }

  /// Under the list, always in view: what the words typed would start.
  bool _pinned(_Item item) =>
      _typed.isNotEmpty && (item.id == 'new' || item.id == 'run');

  /// The row picked by itself: the first match, else New agent; with nothing
  /// typed, the first that is not the agent already on show.
  String? _autoId(List<_Item> items) {
    if (items.isEmpty) return null;
    if (_typed.isNotEmpty) {
      return (items.where((i) => !_pinned(i)).firstOrNull ??
              items.where((i) => i.id == 'new').firstOrNull)
          ?.id;
    }
    final shown = switch (widget.current) {
      (final ws, final tab) => 'agent-$ws-$tab',
      null => null,
    };
    return (items.where((i) => i.id != shown).firstOrNull ?? items.first).id;
  }

  /// The pointer moved over the row [id]: picked by hand, as with the arrows.
  void _point(String id) {
    if (_hand == id) return;
    final items = _items();
    final auto = _autoId(items);
    // Over a text of several lines ↑ comes back up the rows from here.
    _down =
        (items.indexWhere((i) => i.id == id) -
            items.indexWhere((i) => i.id == auto)) %
        items.length;
    setState(() => _pickByHand(id));
  }

  /// The row filled: the one picked by hand while it is there.
  int _at(List<_Item> items) {
    var i = items.indexWhere((it) => it.id == _hand);
    if (i < 0) {
      final auto = _autoId(items);
      i = items.indexWhere((it) => it.id == auto);
    }
    return i < 0 ? 0 : i;
  }

  void _move(int by) {
    final items = _items();
    if (items.isEmpty) return;
    // With words typed the ends meet: New agent is one up from the first.
    final next = _at(items) + by;
    final id =
        items[_typed.isEmpty
                ? next.clamp(0, items.length - 1)
                : next % items.length]
            .id;
    setState(() => _pickByHand(id));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _rowKeys[id]?.currentContext;
      if (row == null || !mounted) return;
      // Each scrolls one way only, and only where the row is out of view.
      for (final edge in const [
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ]) {
        Scrollable.ensureVisible(row, alignmentPolicy: edge);
      }
    });
  }

  /// The list's box as drawn; null before it is.
  EditableTextState? get _box =>
      _focus.context?.findAncestorStateOfType<EditableTextState>();

  /// Whether [a] and [b] are on one line as drawn, a wrapped one counting as
  /// its own.
  bool _oneLine(RenderEditable box, int a, int b) {
    final first = box.getLocalRectForCaret(TextPosition(offset: a));
    final other = box.getLocalRectForCaret(TextPosition(offset: b));
    return (first.top - other.top).abs() < first.height / 2;
  }

  /// Whether ↑ ↓ (by [by]) pick a row rather than move the caret: always over a
  /// text of one line; over several, ↓ from the last one and on from there.
  bool _arrowPicks(int by) {
    final box = _box?.renderEditable;
    final end = _text.text.length;
    if (box == null || _down > 0 || _oneLine(box, 0, end)) return true;
    final at = _text.selection;
    return by > 0 &&
        at.isCollapsed &&
        _items().length > 1 &&
        _oneLine(box, at.extentOffset, end);
  }

  void _arrow(int by) {
    final box = _box?.renderEditable;
    final rows = _items().length;
    if (box != null && rows > 0 && !_oneLine(box, 0, _text.text.length)) {
      // Round the rows and back at the text.
      _down = (_down + by) % rows;
    }
    _move(by);
  }

  /// Shift+Enter: a line break in the list's box.
  void _newLine() {
    final box = _box;
    if (box == null) return;
    final sel = _text.selection.isValid
        ? _text.selection
        : TextSelection.collapsed(offset: _text.text.length);
    // As typed: the box says so and keeps the caret in view.
    box.userUpdateTextEditingValue(
      TextEditingValue(
        text: _text.text.replaceRange(sel.start, sel.end, '\n'),
        selection: TextSelection.collapsed(offset: sel.start + 1),
      ),
      SelectionChangedCause.keyboard,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (box.mounted) box.bringIntoView(_text.selection.extent);
    });
  }

  /// Enter and Go. A moment after results moved the pick, still the row from
  /// before.
  void _enter() {
    final items = _items();
    if (items.isEmpty) return;
    if (_hand == null && _held != null) {
      final held = items.where((i) => i.id == _held).firstOrNull;
      if (held != null) _run(held);
      return;
    }
    _run(items[_at(items)]);
  }

  /// ⌘Enter and Ctrl+Enter: the new agent, whatever row is picked.
  void _newAgent() {
    if (!_dictation.busy && !_sessionsOnly) _write();
  }

  void _run(_Item item) {
    final c = item.choice;
    if (c == null) return _write();
    // Something is on its way in: no other row is to be run over it.
    if (attachGate.busy) return;
    Navigator.pop(context, c);
  }

  /// Answers with [choice] and closes the panel, its own menus and previews
  /// with it: a send that waited must not pop one of those instead. Anything
  /// else over it, such as Settings, stays as it is. Nothing where the panel is
  /// closing already.
  void _close([LauncherChoice? choice]) {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    removeOwnedRoutes(route);
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(choice);
    } else {
      navigator.removeRoute(route, choice);
    }
  }

  /// Something is attached, or on its way in.
  bool get _holds => attached.isNotEmpty || attachGate.busy;

  /// Escape on the list, or a tap outside it: closes, but asks before what is
  /// attached is dropped with it.
  Future<void> _leave() async {
    if (!_holds) return Navigator.pop(context);
    final drop = await showTuiConfirmDialog(
      context,
      title: 'Drop the attachments?',
      message:
          'Closing this drops what is attached to the new agent’s message.',
      confirmLabel: 'Drop',
      cancelDefault: true,
    );
    if (drop && mounted) _close();
  }

  /// Nothing to switch to or import for what is written, and the search has
  /// said so: it is a new agent's first message.
  void _maybeWrite() {
    final q = _typed;
    final s = widget.search.state;
    if (_writing || _sessionsOnly || _carried || q.isEmpty || q == _backFrom) {
      return;
    }
    if (_sessions == null || s.searching || s.query != q || s.error != null) {
      return;
    }
    // Nor where the sessions are unknown: one of them may be what is meant.
    if (_noSessions) return;
    // The host may yet offer a terminal for it.
    if (_checking) return;
    if (_items().any((i) => i.id != 'new')) return;
    _write();
    _opened?.cancel();
    _opened = Timer(_grace, () {});
  }

  void _write({bool keepCaret = false}) {
    setState(() => _writing = true);
    _onText();
    _refocus(keepCaret: keepCaret);
  }

  void _back() {
    attachGate.cancel();
    _opened?.cancel();
    setState(() {
      _writing = false;
      _backFrom = _typed;
      _hand = null;
      _mention = null;
    });
    if (!_carried) widget.search.query(_text.text);
    // The first word may have changed in the composer.
    _wantCheck();
    setState(_settle);
    _refocus();
  }

  /// The list's field and the composer's are two: the one on show takes the
  /// focus once it is there, the caret after what is written, or where it was
  /// with [keepCaret].
  void _refocus({bool keepCaret = false}) {
    // Counted from the end, which what is put in at the caret leaves as it is.
    final after = keepCaret && _text.selection.isValid
        ? _text.text.length - _text.selection.extentOffset
        : 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Not from a menu or a picture open over the panel: once that closes.
      if (_covered) {
        _owesFocus = true;
      } else {
        _focus.requestFocus();
      }
      _text.selection = TextSelection.collapsed(
        offset: (_text.text.length - after).clamp(0, _text.text.length),
      );
    });
  }

  /// Something is open over the panel.
  bool get _covered => !(ModalRoute.isCurrentOf(context) ?? true);

  /// The box on show was to take the focus while the panel was covered.
  bool _owesFocus = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_owesFocus && !_covered) {
      _owesFocus = false;
      _refocus(keepCaret: true);
    }
  }

  /// A word is being composed (an IME): Enter finishes it, and is not ours.
  bool get _composing {
    final composing = _text.value.composing;
    return composing.isValid && !composing.isCollapsed;
  }

  /// A bare `/` is a command not yet chosen, not a message.
  bool get _sendable =>
      attached.isNotEmpty ||
      attachGate.busy ||
      (_typed.isNotEmpty && _typed != '/');

  void _send() {
    if (_dictation.busy) return;
    // What is still being read or uploaded goes in this message too.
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
    if (!_sendable) return;
    // In the order of their tokens in the text, which is how they are named.
    final images = [
      for (final a in [...attached]..sort((x, y) => x.number - y.number))
        ?a.image,
    ];
    final command = SlashCommand.named(_typed);
    if (images.isEmpty &&
        command != null &&
        SlashCommand.opensDialog(command)) {
      showToast(
        context,
        '/$command is not available here: it opens a dialog in the terminal.',
        type: TuiToastType.warning,
      );
      return;
    }
    _close(
      LaunchNew(
        projectId: _projectId,
        text: _typed,
        model: _modelAlias,
        permission: _permissionFlag,
        backend: _backendId,
        effort: startEffort(
          hostModelCatalog(widget.host, backend: _backendId),
          _modelAlias,
          _effortLevel,
        ),
        images: images,
      ),
    );
  }

  AgentProject get _chosen =>
      widget.projects.firstWhere((p) => p.id == _projectId);

  String get _cwd => _chosen.path;

  /// Asks the host for [key]'s [load], keeping what it answered.
  void _ask<T>(
    Map<String, AsyncSnapshot<T>> into,
    String key,
    Future<T> Function(String cwd) load,
  ) {
    // One that failed is asked again: the host may be back.
    if (into[key] case final had? when !had.hasError) return;
    into[key] = AsyncSnapshot<T>.waiting();
    unawaited(
      load(key).then(
        (value) {
          if (!mounted) return;
          setState(
            () =>
                into[key] = AsyncSnapshot.withData(ConnectionState.done, value),
          );
        },
        onError: (Object error) {
          if (!mounted) return;
          setState(
            () => into[key] = AsyncSnapshot<T>.withError(
              ConnectionState.done,
              error,
            ),
          );
        },
      ),
    );
  }

  void _wantCommands() {
    if (widget.loadCommands case final load?) {
      setState(() => _ask(_commands, _cwd, load));
    }
  }

  AsyncSnapshot<List<SlashCommand>> get _offeredCommands {
    final read = _commands[_cwd] ?? const AsyncSnapshot.nothing();
    final all = read.data;
    if (all == null) return read;
    return AsyncSnapshot.withData(ConnectionState.done, [
      for (final c in all)
        if (!_needsSession.contains(c.name)) c,
    ]);
  }

  /// Follows the `@` being typed in the composer, and what is attached by
  /// its name in the words.
  void _onText() {
    _down = 0;
    syncAttachTokens();
    if (!_writing || widget.loadFiles == null) return;
    final sel = _text.selection;
    final at = sel.isValid && sel.isCollapsed
        ? mentionAt(_text.text, sel.baseOffset)
        : null;
    if (at?.start != _mention?.start ||
        at?.query != _mention?.query ||
        (at == null) != (_mention == null)) {
      setState(() {
        _mention = at;
        _mentionAt = 0;
      });
    }
    if (at != null) _ask(_files, _cwd, widget.loadFiles!);
  }

  List<String> get _mentionMatches =>
      _files[_cwd]?.data?.matching(_mention?.query ?? '') ?? const [];

  void _pickMention(String path) {
    final m = _mention;
    if (m == null) return;
    _text.value = applyMention(_text.value, m, path);
    _focus.requestFocus();
  }

  /// `@` at the caret, a space before it where it would be part of a word.
  void _startMention() {
    final text = _text.text;
    final sel = _text.selection;
    final at = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    final space = at == 0 || text[at - 1].trim().isEmpty ? '' : ' ';
    _text.value = TextEditingValue(
      text: text.replaceRange(at, end, '$space@'),
      selection: TextSelection.collapsed(offset: at + space.length + 1),
    );
    _refocus();
  }

  Future<void> _attachMenu(BuildContext anchor) async {
    final picked = await showComposerMenu<String>(
      context,
      anchor: anchor,
      width: 260,
      fromLeft: true,
      flip: true,
      entries: [
        // A sheet on a phone is away from the button, so it says what it is.
        if (MediaQuery.sizeOf(context).width < composerSheetBelow)
          const TuiMenuHeader('Add to message', caps: false),
        const TuiMenuItem(
          key: ValueKey('attach-file'),
          value: 'file',
          label: 'Photo or file…',
          leading: Icon(Icons.attach_file),
        ),
        if (widget.loadFiles != null)
          const TuiMenuItem(
            key: ValueKey('attach-mention'),
            value: 'mention',
            label: 'Mention a file',
            leading: Icon(Icons.alternate_email),
          ),
      ],
    );
    if (!mounted) return;
    if (picked == 'file') {
      await pickAttachments();
      if (mounted) _refocus(keepCaret: true);
    }
    if (picked == 'mention') _startMention();
  }

  @override
  Widget build(BuildContext context) {
    // A search is not a message: only the composer draws Markdown.
    if (_text case final MarkdownEditingController markdown) {
      markdown.plain = !_writing;
    }
    final p = TermulThemeData.of(context).palette;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final body = ListenableBuilder(
      listenable: _dictation,
      builder: (context, _) =>
          _writing ? _composer(context, narrow) : _palette(context),
    );
    // Back, and a tap outside, leave the composer before they close the panel.
    final guarded = attachDropTarget(
      PopScope(
        canPop: !_writing && !_holds,
        onPopInvokedWithResult: (popped, _) {
          if (popped) return;
          _writing ? _back() : unawaited(_leave());
        },
        child: body,
      ),
    );
    if (narrow) {
      return Dialog.fullscreen(
        backgroundColor: p.panel,
        child: SafeArea(child: guarded),
      );
    }
    return TuiDialogFrame(
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.fromLTRB(16, 72, 16, 16),
      maxWidth: 800,
      maxHeight: 560,
      padding: EdgeInsets.zero,
      child: guarded,
    );
  }

  static bool _hasChoice(String? item) =>
      item == 'new' || item == 'terminal' || item == 'run';

  Widget _palette(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final items = _items();
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final at = _at(items);
    final picked = items.isEmpty ? null : items[at].id;
    return CallbackShortcuts(
      bindings: {
        // Elsewhere Tab moves the focus, as it does.
        if (picked != null && _hasChoice(picked))
          const SingleActivator(LogicalKeyboardKey.tab): () {
            setState(() => _pickByHand(picked));
            _nextProject(terminal: picked != 'new');
          },
        _RowArrow(() => _arrowPicks(1), LogicalKeyboardKey.arrowDown): () =>
            _arrow(1),
        _RowArrow(() => _arrowPicks(-1), LogicalKeyboardKey.arrowUp): () =>
            _arrow(-1),
        _Finished(() => _composing, shift: true): _newLine,
        _Finished(() => _composing): () {
          if (!_dictation.busy) _enter();
        },
        _Finished(() => _composing, meta: true): _newAgent,
        _Finished(() => _composing, control: true): _newAgent,
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            _escape(() => unawaited(_leave())),
      },
      child: LayoutBuilder(
        builder: (context, box) {
          // The box gives up lines before the list gives up two rows and the
          // pinned ones; in a window too short even so, those scroll in it.
          final scale = MediaQuery.textScalerOf(context);
          final line = scale.scale(TermulInputs.text(p).fontSize!) * 1.3;
          final rows = _carried ? 1 : 2 + items.where(_pinned).length;
          final spare =
              box.maxHeight -
              _besides -
              (_carried ? _stripHeight : 0) -
              rows * scale.scale(_rowHeight);
          final pin = spare >= line;
          // Never one line: a field of one line joins the lines of a paste into
          // one, which a terminal would then run.
          final lines = (spare / line).floor().clamp(2, _maxLines);
          return Column(
            mainAxisSize: narrow ? MainAxisSize.max : MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: attachPaste(
                        TuiInput(
                          key: const ValueKey('launcher-field'),
                          framed: false,
                          prompt: '',
                          hint:
                              _listeningHint ??
                              'Start a new agent or find a session…',
                          leading: Icon(
                            (_typed.isEmpty && !_carried) || _sessionsOnly
                                ? Icons.search
                                : Icons.add,
                            size: 20,
                          ),
                          controller: _text,
                          focusNode: _focus,
                          autofocus: true,
                          maxLines: lines,
                          keyboardType: TextInputType.text,
                          textInputAction: TextInputAction.done,
                          onChanged: _onTyped,
                        ),
                      ),
                    ),
                    // Its own place, kept while the row picked has no choice:
                    // the text neither runs under it nor moves.
                    if (!narrow && !_sessionsOnly)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(0, 14, 14, 0),
                        child: Visibility(
                          visible: _hasChoice(picked),
                          maintainSize: true,
                          maintainAnimation: true,
                          maintainState: true,
                          child: const TuiText(
                            'Tab · project',
                            size: 11,
                            tone: TuiTextTone.muted,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (_carried)
                AttachStrip(
                  items: attachItems,
                  changes: attachTick,
                  tiles: true,
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                ),
              // On a phone the bar stays at the foot, over the keyboard.
              if (narrow)
                Expanded(child: _list(context, items, at, pin: pin))
              else
                Flexible(child: _list(context, items, at, pin: pin)),
              if (pin && items.any(_pinned))
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final (i, it) in items.indexed)
                        if (_pinned(it)) _row(i, it, at),
                    ],
                  ),
                ),
              _bar(context, items),
            ],
          );
        },
      ),
    );
  }

  /// The most lines the list's box grows to before it scrolls inside.
  static const _maxLines = 8;

  /// A row of the list, and what the panel holds beside the rows and the lines:
  /// the box's padding and the bar.
  static const _rowHeight = 56.0;
  static const _besides = 80.0;

  /// The tiles of what is attached, under the box.
  static const _stripHeight = 88.0;

  Widget _mentionList() {
    final read = _files[_cwd];
    return MentionList(
      project: _chosen.name,
      matches: _mentionMatches,
      at: _mentionAt,
      onPick: _pickMention,
      onHover: (i) {
        if (i != _mentionAt) setState(() => _mentionAt = i);
      },
      truncated: read?.data?.truncated ?? false,
      loading: read?.connectionState == ConnectionState.waiting,
      failed: read?.hasError ?? false ? '${read!.error}' : null,
    );
  }

  KeyEventResult _onMentionKey(FocusNode node, KeyEvent event) {
    if (_mention == null || event is KeyUpEvent) return KeyEventResult.ignored;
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

  /// The new agent, before it exists: where it works, then the box.
  Widget _composer(BuildContext context, bool narrow) {
    final p = TermulThemeData.of(context).palette;
    if (_text case final MarkdownEditingController markdown) {
      markdown.wear(context, font: terminalSettings.value.fontFamily);
    }
    Widget quoted(Widget field) => _text is MarkdownEditingController
        ? QuoteBars(controller: _text, color: p.dim, child: field)
        : field;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () => _escape(_back),
      },
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: narrow ? MainAxisSize.max : MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const SizedBox(width: 6),
                Icon(Icons.add, size: 16, color: p.accent),
                const SizedBox(width: 8),
                const Expanded(child: TuiText('New agent', bold: true)),
                InkWell(
                  key: const ValueKey('launcher-back'),
                  onTap: _back,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: TuiText(
                      narrow ? '‹ Back' : 'Esc back',
                      size: 12,
                      tone: narrow ? TuiTextTone.accent : TuiTextTone.dim,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: _onWriteKey,
                      child: SlashCommandMenu(
                        card: true,
                        below: true,
                        places: {
                          if (widget.machine.isNotEmpty)
                            SlashGroup.builtIn: widget.machine,
                          SlashGroup.skills: _chosen.name,
                        },
                        enabled: widget.loadCommands != null,
                        controller: _text,
                        commands: _offeredCommands,
                        onOpen: _wantCommands,
                        child: AgentComposer(
                          places: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              _projectChip(),
                              _backendChip(),
                              _Chip<String>(
                                keyName: 'machine',
                                composer: true,
                                icon: Icons.dns_outlined,
                                label: widget.machine,
                                tip: 'This window works on one machine',
                              ),
                            ],
                          ),
                          attachments: AttachStrip(
                            items: attachItems,
                            changes: attachTick,
                            tiles: true,
                            padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                          ),
                          focus: _focus,
                          field: Focus(
                            canRequestFocus: false,
                            skipTraversal: true,
                            onKeyEvent: _onMentionKey,
                            child: attachPaste(
                              quoted(
                                TuiInput(
                                  key: const ValueKey('launcher-field'),
                                  framed: false,
                                  prompt: '',
                                  hint:
                                      _listeningHint ??
                                      'Message the new agent…',
                                  controller: _text,
                                  focusNode: _focus,
                                  autofocus: !_covered,
                                  minLines: 2,
                                  maxLines: 8,
                                  // A phone's Return is a new line.
                                  textInputAction: narrow
                                      ? TextInputAction.newline
                                      : TextInputAction.send,
                                  // Focused again within the call, the field
                                  // keeps the on-screen keyboard it was to close.
                                  onSubmitted: (_) => _opened?.isActive ?? false
                                      ? _focus.requestFocus()
                                      : _send(),
                                ),
                              ),
                            ),
                          ),
                          lead: [
                            Builder(
                              builder: (anchor) => IconButton(
                                key: const ValueKey('launcher-attach'),
                                tooltip: 'Add a photo or a file',
                                visualDensity: VisualDensity.compact,
                                iconSize: 18,
                                onPressed: () => unawaited(_attachMenu(anchor)),
                                icon: const Icon(Icons.add),
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                          mode: _modeChip(),
                          model: _modelChip(),
                          middle: _dictation.busy
                              ? DictationMeter(_dictation)
                              : null,
                          end: [
                            const SizedBox(width: 4),
                            DictationButton(_dictation, iconSize: 18),
                            const SizedBox(width: 4),
                            ListenableBuilder(
                              listenable: _text,
                              builder: (context, _) => TuiButton(
                                key: const ValueKey('launcher-send'),
                                // While it waits it says so in words.
                                label: attachGate.waiting
                                    ? 'Attaching…'
                                    : 'Send',
                                logName: 'Launcher send',
                                icon: attachGate.waiting
                                    ? null
                                    : Icons.arrow_upward,
                                leading: attachGate.waiting
                                    ? const TuiSpinner(size: 10)
                                    : null,
                                variant: _sendable && !_dictation.busy
                                    ? TuiButtonVariant.primary
                                    : TuiButtonVariant.secondary,
                                onPressed: _sendable && !_dictation.busy
                                    ? _send
                                    : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_mention != null) _mentionList(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Enter sends and Shift+Enter is a new line, as in a running agent's box.
  KeyEventResult _onWriteKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent ||
        (key != LogicalKeyboardKey.enter &&
            key != LogicalKeyboardKey.numpadEnter)) {
      return KeyEventResult.ignored;
    }
    if (_composing) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isShiftPressed) {
      final at = _text.selection.isValid
          ? _text.selection
          : TextSelection.collapsed(offset: _text.text.length);
      _text.value = TextEditingValue(
        text: _text.text.replaceRange(at.start, at.end, '\n'),
        selection: TextSelection.collapsed(offset: at.start + 1),
      );
    } else if (event is KeyDownEvent && !(_opened?.isActive ?? false)) {
      _send();
    }
    return KeyEventResult.handled;
  }

  Widget _projectChip() => _Chip<String>(
    keyName: 'project',
    composer: true,
    icon: Icons.folder_outlined,
    tint: widget.colours[_projectId],
    leading: (v) => TuiProjectIcon(widget.colours[v]),
    picked: _projectId,
    label: _projectName(),
    overridden: _project != null,
    options: widget.projects.length > 1
        ? [for (final p in widget.projects) (p.id, p.name)]
        : const [],
    onPicked: (v) => _pickProject(v, terminal: false),
  );

  Widget _backendChip() => _Chip<String>(
    keyName: 'backend',
    composer: true,
    icon: agentBackendIcon(_backendId),
    picked: _backendId,
    label: HostBackend.labelFor(_backendId, _hostBackends),
    overridden: _backend != null && _backend != _defaultBackend,
    menu: _pickBackend,
  );

  Future<void> _pickBackend(BuildContext anchor) async {
    final choices = _hostBackends != null && _hostBackends!.isNotEmpty
        ? _hostBackends!
        : [
            for (final id in AgentBackend.ids)
              HostBackend(
                id: id,
                name: AgentBackend.label(id),
                available: true,
              ),
          ];
    final picked = await showComposerMenu<String>(
      context,
      anchor: anchor,
      width: 240,
      fromLeft: true,
      flip: true,
      entries: [
        const TuiMenuHeader('Backend'),
        for (final b in choices)
          TuiMenuItem<String>(
            key: ValueKey('choice-backend-${b.id}'),
            value: b.id,
            label: b.name,
            leading: Icon(agentBackendIcon(b.id)),
            checked: b.id == _backendId,
            enabled: b.available,
            line: !b.available
                ? 'Not installed on this host'
                : b.baseUrl.isNotEmpty
                ? b.baseUrl
                : null,
          ),
      ],
    );
    if (!mounted) return;
    if (picked != null && picked != _backendId) {
      setState(() {
        _backend = picked;
        _model = null;
        _effort = null;
        if (_permission != null) {
          final parsed = ChatPermission.reported(_permission);
          if (parsed == null ||
              !BackendInfo.defaultsFor(picked).modes.contains(parsed)) {
            _permission = null;
          }
        }
      });
    }
    _focus.requestFocus();
  }

  // Drawn again as a host's list arrives.
  Widget _modelChip() => ListenableBuilder(
    listenable: _catalogUpdates,
    builder: (context, _) => _modelChipNow(),
  );

  Widget _modelChipNow() {
    final catalog = hostModelCatalog(widget.host, backend: _backendId);
    final label = modelLabel(catalog, _modelAlias);
    // Not said beside a model that does not take it.
    final effort = startEffort(catalog, _modelAlias, _effortLevel);
    // The icon says what it is where there is no room for the word.
    final words = MediaQuery.sizeOf(context).width < 600
        ? label
        : '$label model';
    return _Chip<String>(
      keyName: 'model',
      composer: true,
      icon: Icons.auto_awesome_outlined,
      label: effort == null ? words : '$words · ${effortName(effort)}',
      overridden: _model != null || _effort != null,
      menu: _modelMenu,
    );
  }

  /// The message box's own menu, for the agent about to start.
  Future<void> _modelMenu(BuildContext anchor) async {
    final picked = await showModelMenu(
      context,
      anchor: anchor,
      fromLeft: true,
      flip: true,
      listenable: _catalogUpdates,
      info: () => ComposerInfo(
        modelAlias: _modelAlias,
        effort: _effortLevel,
        catalog: hostModelCatalog(widget.host, backend: _backendId),
        canPickModel: true,
        canPickEffort: BackendInfo.defaultsFor(_backendId).supportsEffort,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (picked.effort) {
        _effort = (level: picked.value);
      } else {
        _model = picked.value;
      }
    });
    _focus.requestFocus();
  }

  Widget _modeChip() {
    final modes = _availableModes;
    final mode = modes.firstWhere(
      (m) => m.flag == _permissionFlag,
      orElse: () => modes.first,
    );
    return _Chip<String>(
      keyName: 'permission',
      composer: true,
      icon: modeIcon(mode),
      dot: (p) => modeColour(p, mode),
      picked: mode.flag,
      label: mode.label,
      overridden: _permission != null,
      options: [for (final m in modes) (m.flag, m.label)],
      onPicked: (v) async {
        if (v == 'bypassPermissions' &&
            !await confirmBypass(context, restarts: false)) {
          return;
        }
        if (!mounted) return;
        setState(() => _permission = v);
        _focus.requestFocus();
      },
    );
  }

  /// Under the list: import, the sessions filter and Go. What a new agent
  /// gets is chosen in its composer.
  Widget _bar(BuildContext context, List<_Item> items) {
    final importable =
        _sessionsOnly || items.any((i) => i.choice is LaunchImport);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (_dictation.busy)
            Expanded(child: DictationMeter(_dictation))
          else
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (importable)
                    _Chip<String>(
                      keyName: 'import',
                      key: const ValueKey('launcher-import-several'),
                      label: MediaQuery.sizeOf(context).width < 600
                          ? 'Import'
                          : 'Import several…',
                      onTap: () =>
                          Navigator.pop(context, const LaunchImportSeveral()),
                    ),
                  if (!_carried)
                    _Chip<String>(
                      keyName: 'sessions',
                      key: const ValueKey('launcher-filter-sessions'),
                      icon: Icons.history,
                      label: 'Sessions',
                      overridden: _sessionsOnly,
                      onTap: () {
                        setState(() {
                          _sessionsOnly = !_sessionsOnly;
                          _hand = null;
                          _settle();
                        });
                        _wantCheck();
                      },
                    ),
                ],
              ),
            ),
          const SizedBox(width: 8),
          DictationButton(_dictation, iconSize: 18),
          const SizedBox(width: 8),
          TuiButton(
            key: const ValueKey('launcher-go'),
            label: 'Go',
            logName: 'Launcher go',
            onPressed: items.isEmpty || _dictation.busy ? null : _enter,
          ),
        ],
      ),
    );
  }

  Widget _row(int i, _Item item, int at) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final apple = switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.iOS => true,
      _ => false,
    };
    return KeyedSubtree(
      key: _rowKeys[item.id] ??= GlobalKey(),
      child: _LauncherRow(
        key: ValueKey('launcher-row-$i'),
        selected: i == at,
        item: item,
        onTap: () => _run(item),
        onPoint: () => _point(item.id),
        shortcut: item.id != 'new' || _typed.isEmpty || narrow
            ? null
            : apple
            ? '⌘Enter'
            : 'Ctrl+Enter',
        choice: _rowProject(item.id, picked: i == at),
      ),
    );
  }

  /// The rows that scroll, then what the search has to say: that it is on, that
  /// it failed, or that there is nothing.
  Widget _list(
    BuildContext context,
    List<_Item> items,
    int at, {
    required bool pin,
  }) {
    final error = _sessionsOnly || _carried || _typed.isEmpty
        ? null
        : widget.search.state.error;
    final failed = [
      if (error != null)
        error.startsWith('Search') ? error : 'Search failed: $error',
      if (_noSessions) 'Sessions could not be listed.',
    ];
    final said = _loading || _carried
        ? null
        : failed.isNotEmpty
        ? failed.join('\n')
        : (_typed.isNotEmpty || _sessionsOnly) &&
              items.every((i) => i.id == 'new')
        ? 'Nothing found.'
        : null;
    // With nothing typed, a heading parts what starts from what is there.
    final recent = _typed.isNotEmpty || _sessionsOnly
        ? -1
        : items.indexWhere((it) => it.id.contains('-'));
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, it) in items.indexed)
            if (!_pinned(it)) ...[
              if (i == recent)
                const Padding(
                  padding: EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: TuiText(
                    'Recent agents and sessions',
                    size: 11,
                    tone: TuiTextTone.muted,
                  ),
                ),
              _row(i, it, at),
            ],
          if (_loading)
            const Padding(
              key: ValueKey('launcher-searching'),
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  TuiSpinner(size: 12),
                  SizedBox(width: 12),
                  Flexible(
                    child: TuiText(
                      'Searching conversations…',
                      size: 12,
                      tone: TuiTextTone.muted,
                    ),
                  ),
                ],
              ),
            ),
          if (said != null)
            Padding(
              key: const ValueKey('launcher-said'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: TuiText(
                said,
                size: 12,
                tone: TuiTextTone.muted,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (!pin)
            for (final (i, it) in items.indexed)
              if (_pinned(it)) _row(i, it, at),
        ],
      ),
    );
  }
}

/// Enter, left to the input method while [composing] says a word is being
/// composed.
class _Finished extends SingleActivator {
  const _Finished(this.composing, {super.meta, super.control, super.shift})
    : super(LogicalKeyboardKey.enter);

  final bool Function() composing;

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) =>
      super.accepts(event, state) && !composing();
}

/// An arrow that is the list's only where [picks] says so; elsewhere it is the
/// field's, and moves the caret.
class _RowArrow extends SingleActivator {
  const _RowArrow(this.picks, super.trigger);

  final bool Function() picks;

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) =>
      super.accepts(event, state) && picks();
}

/// A chip of the palette: a choice with [options], a button with [onTap], or
/// only a label.
class _Chip<T> extends StatelessWidget {
  const _Chip({
    super.key,
    required this.keyName,
    required this.label,
    this.icon,
    this.dot,
    this.tint,
    this.leading,
    this.picked,
    this.tip,
    this.composer = false,
    this.overridden = false,
    this.framed = false,
    this.options = const [],
    this.onPicked,
    this.menu,
    this.onTap,
  });
  final String keyName;
  final String label;
  final IconData? icon;

  /// A mode's spot of colour, in place of [icon] on a composer's chip.
  final Color Function(TermulPalette p)? dot;

  /// A project's colour, the icon's in place of the words'.
  final Color? tint;

  /// The icon before each of [options], and the one ticked.
  final Widget Function(T value)? leading;
  final T? picked;
  final String? tip;

  /// Under the message being written: the composer's own chip.
  final bool composer;

  /// Set for this agent, or on: drawn in the accent.
  final bool overridden;

  /// The accent round it alone, as on the launcher's picked row.
  final bool framed;
  final List<(T, String)> options;
  final void Function(T)? onPicked;

  /// A composer's chip that opens a menu of its own under [anchor].
  final Future<void> Function(BuildContext anchor)? menu;
  final VoidCallback? onTap;

  Future<void> _menu(BuildContext context, BuildContext anchor) async {
    final picked = await showComposerMenu<T>(
      context,
      anchor: anchor,
      width: 240,
      fromLeft: true,
      // Under the chip where there is more room: the launcher may be at the
      // top of the window.
      flip: true,
      entries: [
        for (final (v, l) in options)
          TuiMenuItem<T>(
            value: v,
            label: l,
            leading: leading?.call(v),
            checked: v == this.picked,
          ),
      ],
    );
    if (picked != null) onPicked?.call(picked);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final color = overridden ? p.accent : p.text;
    final iconColor = switch (tint) {
      final picked? => tuiProjectInk(context, picked, on: p.panel),
      null => null,
    };
    if (composer) {
      return TuiChip(
        key: ValueKey('launcher-chip-$keyName'),
        label: label,
        // The whole name, where the chip cuts it.
        tip: [label, ?tip].join('\n'),
        dot: dot?.call(p),
        icon: dot == null ? icon : null,
        tint: iconColor,
        words: [label],
        ink: overridden ? p.accent : null,
        chevron: options.isNotEmpty || menu != null,
        onTap:
            menu ??
            (options.isEmpty ? null : (anchor) => _menu(context, anchor)),
      );
    }
    Widget chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: TermulInputs.radius,
        border: Border.all(color: overridden || framed ? p.accent : p.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: iconColor ?? color),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: color),
            ),
          ),
          if (options.isNotEmpty) ...[
            const SizedBox(width: 4),
            Icon(Icons.expand_more, size: 14, color: p.muted),
          ],
        ],
      ),
    );
    if (tip != null) chip = TuiTooltip(message: tip!, child: chip);
    if (onTap != null) {
      return Semantics(
        button: true,
        toggled: keyName == 'sessions' ? overridden : null,
        child: InkWell(
          onTap: onTap,
          borderRadius: TermulInputs.radius,
          child: chip,
        ),
      );
    }
    if (options.isEmpty) {
      return KeyedSubtree(key: ValueKey('launcher-chip-$keyName'), child: chip);
    }
    return Builder(
      key: ValueKey('launcher-chip-$keyName'),
      builder: (anchor) => Semantics(
        button: true,
        child: InkWell(
          onTap: () => _menu(context, anchor),
          borderRadius: TermulInputs.radius,
          child: chip,
        ),
      ),
    );
  }
}

class _LauncherRow extends StatelessWidget {
  const _LauncherRow({
    super.key,
    required this.selected,
    required this.item,
    required this.onTap,
    required this.onPoint,
    this.shortcut,
    this.choice,
  });
  final bool selected;
  final _Item item;
  final VoidCallback onTap;
  final VoidCallback onPoint;

  /// The key that runs it from any row.
  final String? shortcut;

  /// The row's own choice, at its end instead of what it does.
  final Widget? choice;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final radius = BorderRadius.circular(10);
    Widget line(
      String text, {
      Color? color,
      double size = 13,
      bool bold = false,
    }) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: color ?? p.text,
        fontSize: size,
        fontWeight: bold ? FontWeight.w600 : null,
      ),
    );
    return TuiPickRow(
      key: ValueKey('launcher-${item.id}'),
      onTap: onTap,
      onPoint: onPoint,
      borderRadius: radius,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? p.selection : null,
          borderRadius: radius,
        ),
        child: Row(
          children: [
            Icon(item.icon, size: 16, color: selected ? p.accent : p.muted),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  line(item.title, bold: true),
                  if (item.code)
                    // Whole, however long: it scrolls past a few lines.
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 72),
                      child: SingleChildScrollView(
                        child: TuiText(
                          item.detail,
                          code: true,
                          size: 12,
                          tone: TuiTextTone.muted,
                        ),
                      ),
                    )
                  else
                    line(item.detail, color: p.muted, size: 11),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (item.badge case final badge?) ...[
              TuiBadge(
                label: badge,
                icon: item.badgeIcon,
                tone: item.badgeTone,
              ),
              const SizedBox(width: 8),
            ],
            if (shortcut case final shortcut?) ...[
              TuiText(shortcut, size: 11, tone: TuiTextTone.muted),
              const SizedBox(width: 10),
            ],
            if (choice case final choice?)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: choice,
              )
            else
              line(item.action, color: p.muted, size: 11),
          ],
        ),
      ),
    );
  }
}
