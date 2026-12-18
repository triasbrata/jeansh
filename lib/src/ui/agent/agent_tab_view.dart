// ignore_for_file: sort_child_properties_last

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_attach.dart';
import '../../agent/agent_chat.dart';
import '../../agent/agent_cli.dart' show AgentCommands;
import '../../agent/message_time.dart';
import '../../agent/agent_files.dart';
import '../../agent/workspace.dart';
import '../../chat/claude_chat.dart';
import '../../files/file_browser.dart';
import '../../platform.dart';
import '../../session/session_manager.dart';
import '../../session/terminal_session.dart' show CommandChannel;
import '../../agent/agent_login.dart';
import '../../agent/agent_permission_rules.dart';
import '../chat_ask_card.dart';
import '../composer_chips.dart';
import '../chat_page.dart' show drawAgentEntry;
import '../slash_command_menu.dart';
import '../terminal_page.dart' show openUrl;
import '../terminal_paste.dart' show clipboardImage;
import 'agent_composer_extras.dart';
import 'allow_scope_menu.dart';
import 'attachment_preview.dart';
import '../toast.dart';
import '../tui.dart';

/// What the attach button opens when a test has no system picker to drive; the
/// system's own where null.
@visibleForTesting
Future<List<({String path, String name})>> Function()? agentPickFilesOverride;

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
    this.onPeek,
    this.startError,
    this.onRetry,
    this.onChangeFolder,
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
  });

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
  final void Function(String path, int? line)? onPeek;

  /// Why the host would not start this agent, when it would not; the tab then
  /// says so, with a way out, instead of waiting for ever.
  final String? startError;
  final VoidCallback? onRetry;
  final VoidCallback? onChangeFolder;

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
  final _scroll = ScrollController();
  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _follow = true;
  int _seen = 0;
  ChatEntry? _target;
  final _targetKey = GlobalKey();
  ChatEntry? _flash;
  Timer? _flashTimer;

  /// What is attached to the message being written.
  final List<ComposerAttachment> _attached = [];
  bool _dropping = false;
  bool _excluded = false;
  final _attachTick = _Tick();

  /// The project's files for `@`, read once when one is first typed.
  ProjectFiles? _projectFiles;
  bool _filesLoading = false;
  String? _filesError;
  MentionQuery? _mention;
  int _mentionAt = 0;
  int _minBuilt = 1 << 30;
  int _maxBuilt = -1;

  AgentChat? get _chat => widget.tabContext.chat;

  @override
  void initState() {
    super.initState();
    _chat?.addListener(_onChat);
    _text.addListener(_onText);
    _maybeReveal();
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      final p = _scroll.position;
      _follow = p.maxScrollExtent - p.pixels < 80;
    });
  }

  @override
  void didUpdateWidget(AgentTabView old) {
    super.didUpdateWidget(old);
    if (old.tabContext.chat != widget.tabContext.chat) {
      old.tabContext.chat?.removeListener(_onChat);
      _chat?.addListener(_onChat);
      _seen = 0;
    }
    if (old.tabContext.revealUuid != widget.tabContext.revealUuid ||
        old.tabContext.chat != widget.tabContext.chat) {
      _maybeReveal();
    }
  }

  String? _revealing;

  void _maybeReveal() {
    final uuid = widget.tabContext.revealUuid;
    final chat = _chat;
    if (uuid == null || chat == null || _revealing == uuid) return;
    _revealing = uuid;
    unawaited(() async {
      final found = await chat.reveal(uuid);
      if (!mounted) return;
      final entry = chat.entryOfUuid(uuid);
      if (found && entry != null) {
        _follow = false;
        setState(() => _target = entry);
        _seek(entry, 0);
      }
      widget.tabContext.onRevealed?.call();
    }());
  }

  /// Brings [entry] on screen: a list built as it is scrolled does not know
  /// where a row is, so it jumps to where the row should be and walks the way
  /// it was missed until the row is built, then scrolls it into view.
  void _seek(ChatEntry entry, int tries) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || _target != entry) return;
      final ctx = _targetKey.currentContext;
      if (ctx != null) {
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
      if (tries > 60) return;
      final entries = _chat?.entries ?? const <ChatEntry>[];
      final at = entries.indexOf(entry);
      final p = _scroll.position;
      double to;
      if (tries == 0 || _maxBuilt < 0) {
        to = entries.length <= 1
            ? 0
            : p.maxScrollExtent * at / (entries.length - 1);
      } else if (at < _minBuilt) {
        to = p.pixels - p.viewportDimension * 0.8;
      } else {
        to = p.pixels + p.viewportDimension * 0.8;
      }
      _minBuilt = 1 << 30;
      _maxBuilt = -1;
      _scroll.jumpTo(to.clamp(0.0, p.maxScrollExtent));
      setState(() {});
      _seek(entry, tries + 1);
    });
  }

  @override
  void dispose() {
    _chat?.removeListener(_onChat);
    _flashTimer?.cancel();
    _text.removeListener(_onText);
    _scroll.dispose();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChat() {
    if (!mounted) return;
    setState(() {});
    final n = _chat?.entries.length ?? 0;
    if (_follow && n != _seen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
    _seen = n;
  }

  // --- Attachments and @ --------------------------------------------------

  List<String> get _mentionMatches =>
      _projectFiles?.matching(_mention?.query ?? '') ?? const [];

  bool get _mentionOpen => _mention != null && _attachable;

  bool get _attachable => _chat != null && widget.tabContext.chat != null;

  void _onText() {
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

  void _refuse(String why) {
    if (!mounted) return;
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

  Future<void> _dropped(DropDoneDetails details) async {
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
  Future<bool> _pasteImage() async {
    try {
      final image =
          await (widget.tabContext.clipboardPicture ?? clipboardImage)();
      if (image == null) return false;
      await _attach([image]);
    } on PlatformException catch (error) {
      _refuse(
        error.message ?? 'The picture on the clipboard could not be taken.',
      );
    }
    return true;
  }

  Future<void> _attach(List<({String path, String name})> files) async {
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
            setState(() => _attached.add(ComposerAttachment.picture(image)));
            _attachTick.poke();
          }
        } else {
          await _attachFile(f, file.name, size);
        }
      } on AttachException catch (error) {
        _refuse(error.message);
      } on FileSystemException catch (error) {
        _refuse('${file.name} could not be read: ${error.message}');
      }
    }
  }

  Future<void> _attachFile(File file, String name, int size) async {
    final t = widget.tabContext;
    final files = t.files;
    if (files == null) {
      return _refuse('Files cannot be attached to this host.');
    }
    if (size > confirmUploadBytes) {
      final ok = await showTuiConfirmDialog(
        context,
        title: 'upload a large file',
        message: 'Upload $name (${humanSize(size)}) to the project?',
        detail: 'It goes to ${uploadFolder(t.project.path)} on the host.',
        confirmLabel: 'Upload',
      );
      if (!ok || !mounted) return;
    }
    final safe = uploadFileName(name);
    final stamp = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toRadixString(
      36,
    );
    final folder = uploadFolder(t.project.path);
    final remote = '$folder/$stamp-$safe';
    final relative = '.jeansh/uploads/$stamp-$safe';
    final item = ComposerAttachment.file(
      name: name,
      size: size,
      uploading: true,
      localPath: file.path,
    );
    setState(() => _attached.add(item));
    _attachTick.poke();
    try {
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
      await files.upload(file.path, remote);
      await _excludeUploads();
      if (!mounted) return;
      setState(() {
        item.uploading = false;
        item.mention = '@$relative';
        item.remotePath = relative;
      });
      _attachTick.poke();
      _insertAtCaret('@$relative ');
    } on FileBrowserException catch (error) {
      if (mounted) {
        setState(() => _attached.remove(item));
        _attachTick.poke();
        _refuse('$name was not uploaded: ${error.message}');
      }
    }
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

  void _insertAtCaret(String insert) {
    final v = _text.value;
    final sel = v.selection.isValid
        ? v.selection
        : TextSelection.collapsed(offset: v.text.length);
    final before = v.text.substring(0, sel.start);
    final apart = before.isNotEmpty && !RegExp(r'\s$').hasMatch(before);
    final text = '${apart ? ' ' : ''}$insert';
    _text.value = TextEditingValue(
      text: v.text.replaceRange(sel.start, sel.end, text),
      selection: TextSelection.collapsed(offset: sel.start + text.length),
    );
  }

  void _removeAttachment(ComposerAttachment item) {
    setState(() => _attached.remove(item));
    _attachTick.poke();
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

  void _send() {
    final chat = _chat;
    if (chat == null) return;
    final text = _text.text;
    final images = [
      for (final a in _attached)
        if (a.image != null) a.image!,
    ];
    if (_attached.any((a) => a.uploading)) {
      return _refuse('Wait for the upload to finish.');
    }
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
      _follow = true;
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
        name: a.name,
        subtitle: a.isPicture
            ? humanSize(a.size)
            : '${humanSize(a.size)} · ${fileTypeOf(a.name)}',
        thumb: a.image?.bytes,
        uploading: a.uploading,
        onOpen: () => _previewAttachment(a),
        onRemove: () => _removeAttachment(a),
      ),
  ];

  /// A chip's preview: the picture, the file's text, or what it is.
  void _previewAttachment(ComposerAttachment item) {
    if (item.uploading) return;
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
      widget.tabContext.onPeek?.call(file.path, file.line);
      return;
    }
    final url = Uri.tryParse(href ?? '');
    if (url != null && url.hasScheme) {
      unawaited(openUrl(context, url));
    }
  }

  /// What Claude says, with the file paths in it made links to peek at.
  ChatEntry _linked(ChatEntry e) =>
      e is ChatSaid && !e.mine && widget.tabContext.onPeek != null
      ? ChatSaid(linkifyPaths(e.text), mine: false)
      : e;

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

  /// A message the user sent, its attachments as chips above its bubble.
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
        if (e.text.trim().isNotEmpty) bubble,
      ],
    );
  }

  /// What a sent message carried, as chips: its pictures and each file it
  /// names by `@.jeansh/uploads/…`, opened as the composer's own.
  List<AttachItem> _sentItems(ChatSaid said) => [
    for (final (i, pic) in said.pictures.indexed)
      if (pic.bytes != null)
        AttachItem(
          name: 'picture ${i + 1}',
          subtitle: humanSize(pic.bytes!.length),
          thumb: pic.bytes,
          onOpen: () => unawaited(
            showAttachmentPreview(
              context,
              AttachmentSource(
                name: 'picture ${i + 1}',
                size: pic.bytes!.length,
                imageBytes: pic.bytes,
              ),
            ),
          ),
        ),
    for (final path in uploadMentions(said.text))
      AttachItem(
        name: path.split('/').last,
        subtitle: fileTypeOf(path.split('/').last),
        onOpen: () => unawaited(_previewUpload(path)),
      ),
  ];

  /// On a desktop, files dropped on the tab are attached, as the button does.
  Widget _dropTarget(Widget child) {
    if (!isDesktop) return child;
    final p = TermulThemeData.of(context).palette;
    return DropTarget(
      enable: _attachable,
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
    if (chat == null && t.dormant) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const TuiText(
              'This agent is not running.',
              tone: TuiTextTone.muted,
            ),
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
                Row(
                  children: [
                    TuiButton(
                      label: 'Change project folder',
                      logName: 'Agent change folder',
                      onPressed: t.onChangeFolder,
                    ),
                    const SizedBox(width: 8),
                    TuiButton(
                      label: 'Retry',
                      variant: TuiButtonVariant.ghost,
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
    if (chat == null) {
      return Center(
        child: TuiText('Starting ${t.tab.name}…', tone: TuiTextTone.muted),
      );
    }
    final p = TermulThemeData.of(context).palette;
    final entries = chat.entries;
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
    final body = Column(
      children: [
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
            itemCount: entries.length,
            itemBuilder: (context, i) {
              if (i < _minBuilt) _minBuilt = i;
              if (i > _maxBuilt) _maxBuilt = i;
              return Container(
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
                        onTapLink: _link,
                        question: (q) => ChatAskCard(
                          key: ObjectKey(q.ask),
                          ask: q.ask,
                          hint: chat.askHint(q.ask),
                          onAnswer: (ask, answers) =>
                              chat.answerAsk(ask, answers),
                          onDecline: chat.declineAsk,
                        ),
                        permission: (r) => PermissionCard(
                          key: ObjectKey(r),
                          request: r,
                          rules: chat.rulesForRequest(r),
                          onAllow: () => chat.allow(r),
                          onAllowScope: (scope) => chat.allow(r, scope: scope),
                          onDeny: () => chat.deny(r),
                        ),
                        refused: (run) => AllowRetryButton(
                          key: ValueKey('allow-retry-${run.id}'),
                          rules: chat.rulesForRun(run),
                          onPick: (scope) => chat.retryDenied(run, scope),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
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
          _StatusLine(chat: chat),
          if (_mentionOpen)
            MentionList(
              matches: _mentionMatches,
              at: _mentionAt,
              onPick: _pickMention,
              truncated: _projectFiles?.truncated ?? false,
              loading: _filesLoading && _projectFiles == null,
              failed: _projectFiles == null ? _filesError : null,
            ),
          AttachStrip(items: _composerItems, changes: _attachTick),
          SlashCommandMenu(
            controller: _text,
            commands: chat.slashCommands == null
                ? const AsyncSnapshot.nothing()
                : AsyncSnapshot.withData(
                    ConnectionState.done,
                    chat.slashCommands!,
                  ),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: p.border)),
              ),
              child: Row(
                children: [
                  IconButton(
                    key: const ValueKey('attach-button'),
                    tooltip: 'Attach a file or picture',
                    visualDensity: VisualDensity.compact,
                    iconSize: 20,
                    onPressed: _pickFiles,
                    icon: const Icon(Icons.add),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: _onMentionKey,
                      child: Actions(
                        actions: {
                          PasteTextIntent: _PasteImageOrText(_pasteImage),
                        },
                        child: TuiInput(
                          controller: _text,
                          focusNode: _focus,
                          hint: 'Message ${t.tab.name}…',
                          onSubmitted: (_) => _send(),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (chat.permission != null) ...[
                    // Claude's mode, changed for every device: live, or for Bypass
                    // by the relay starting Claude again with --resume.
                    ModeChip(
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
                    ),
                    const SizedBox(width: 8),
                  ],
                  InfoChip(
                    listenable: chat,
                    onPickModel: (alias) => chat.setModel(alias),
                    onPickEffort: (level) {
                      if (level != null) chat.setEffort(level);
                    },
                    info: () {
                      final id = chat.modelId ?? t.tab.model;
                      return ComposerInfo(
                        modelId: id,
                        modelName:
                            ChatModel.shortName(id) ??
                            ChatModel.shortName(chat.modelAlias),
                        modelAlias: chat.modelAlias,
                        effort: chat.effort,
                        contextTokens: chat.context?.recounting ?? false
                            ? null
                            : chat.context?.tokens,
                        contextWindow: chat.context?.window,
                        tokensIn: chat.tokensIn,
                        tokensOut: chat.tokensOut,
                        costUsd: chat.costUsd,
                        limits: chat.quota?.windows ?? const [],
                        title: t.tab.name,
                        canPickModel: chat.canChange,
                        canPickEffort: chat.canChange,
                      );
                    },
                  ),
                  const SizedBox(width: 8),
                  TuiButton(
                    label: 'Send',
                    logName: 'Agent send',
                    onPressed: _send,
                  ),
                ],
              ),
            ),
          ),
        ],
        ?widget.terminal?.call(context, t),
      ],
    );
    return _dropTarget(body);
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
                variant: TuiButtonVariant.ghost,
                logName: 'Agent hold wait',
                onPressed: waiting ? null : onWait,
              ),
              TuiButton(
                key: const ValueKey('hold-fork'),
                label: 'Fork a copy here',
                variant: TuiButtonVariant.ghost,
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

/// The card "Claude isn't signed in on HOST": what to do about it, by the
/// host's OS. A Mac keeps the sign-in in the login Keychain, which stays out of
/// reach in an SSH session even unlocked, so the main action there is a
/// long-lived token: Set up a token types `claude setup-token` into the
/// project's terminal, the person finishes the sign-in there and pastes the
/// token below, where it is stored in a 600 file for jeansh-agent. Unlocking the
/// keychain stays as a lesser hint. Elsewhere, Sign in types `claude`.
/// Nothing the person types in the terminal, a password included, is seen by
/// the app; the pasted token is written once and the field emptied.
class _SignInCard extends StatefulWidget {
  const _SignInCard({
    super.key,
    required this.host,
    required this.kind,
    required this.onType,
    required this.onRetry,
    required this.open,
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

  @override
  State<_SignInCard> createState() => _SignInCardState();
}

class _SignInCardState extends State<_SignInCard> {
  final _token = TextEditingController();
  String? _note;
  bool _saving = false;
  String? _current;

  @override
  void initState() {
    super.initState();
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
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final mac = widget.kind == LoginHost.mac;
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
          TuiText(
            'Sign in opens claude in the terminal below, for its normal '
            'login. Then Retry.',
            tone: TuiTextTone.muted,
            size: 12,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              TuiButton(
                label: 'Sign in',
                logName: 'Agent sign in',
                onPressed: widget.onType == null
                    ? null
                    : () => widget.onType!(loginCommandFor(widget.kind)),
              ),
              TuiButton(
                label: 'Retry',
                variant: TuiButtonVariant.ghost,
                logName: 'Agent retry sign in',
                onPressed: widget.onRetry,
              ),
            ],
          ),
          if (mac) ...[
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
                  variant: TuiButtonVariant.ghost,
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
                  variant: TuiButtonVariant.ghost,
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
                  variant: TuiButtonVariant.ghost,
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
    final install = claudeInstallFor(windows: windows);
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Install Claude Code',
      message:
          'Run the official installer from ${install.name} on $host? It runs '
          'in the project terminal, where you can watch it.',
      detail: install.command,
      confirmLabel: 'Install',
      confirmVariant: TuiButtonVariant.primary,
    );
    if (ok && context.mounted) onType?.call('${install.command}\r');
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
          'Jeansh does not bring one.',
          tone: TuiTextTone.muted,
          size: 12,
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            TuiButton(
              label: 'Install Claude Code',
              logName: 'Agent install claude',
              onPressed: onType == null ? null : () => _install(context),
            ),
            const SizedBox(width: 8),
            TuiButton(
              label: 'Retry',
              variant: TuiButtonVariant.ghost,
              logName: 'Agent retry install',
              onPressed: onRetry,
            ),
          ],
        ),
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
    switch (chat.link) {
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
        } else if (chat.working) {
          text = 'Working…';
          tone = TuiTextTone.yellow;
        } else {
          text = null;
        }
    }
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: TuiText(text, tone: tone, size: 12),
      ),
    );
  }
}

/// Claude asks to use a tool: Allow or Deny, and nothing else, answered from
/// any device. Once answered, here or elsewhere, it says what became of it.
class PermissionCard extends StatelessWidget {
  const PermissionCard({
    super.key,
    required this.request,
    required this.onAllow,
    required this.onDeny,
    this.onAllowScope,
    this.rules = const [],
  });

  final ChatPermissionRequest request;
  final VoidCallback onAllow;
  final VoidCallback onDeny;

  /// Allow with a scope beyond this call: "This agent" or "Always in this
  /// project". Null leaves the card with plain Allow and Deny.
  final void Function(AllowScope scope)? onAllowScope;

  /// What those two would add, shown in the menu.
  final List<PermissionRule> rules;

  String get _summary {
    final s = ChatToolRun(
      id: '',
      name: request.tool,
      input: request.input,
    ).summary;
    return s.length > 400 ? '${s.substring(0, 400)}…' : s;
  }

  String get _details {
    try {
      final j = const JsonEncoder.withIndent('  ').convert(request.input);
      return j.length > 1200 ? '${j.substring(0, 1200)}…' : j;
    } catch (_) {
      return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final pending = request.pending;
    final (word, tone) = switch (request.state) {
      PermissionState.pending => ('Permission needed', TuiTextTone.yellow),
      PermissionState.allowed => (
        request.scopeNote == null
            ? 'Allowed'
            : 'Allowed · ${request.scopeNote}',
        TuiTextTone.green,
      ),
      PermissionState.denied => ('Denied', TuiTextTone.red),
      PermissionState.answeredElsewhere => (
        'Answered on ${request.answeredBy ?? 'another device'}',
        TuiTextTone.muted,
      ),
      PermissionState.withdrawn => ('No longer needed', TuiTextTone.muted),
    };
    return Container(
      key: ValueKey('permission-${request.requestId}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border.all(color: pending ? p.yellow : p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [TuiText(word, tone: tone, bold: true)]),
          const SizedBox(height: 8),
          Text.rich(
            TextSpan(
              children: [
                const TextSpan(text: 'Claude wants to run '),
                TextSpan(
                  text: request.tool,
                  style: TextStyle(color: p.muted),
                ),
                if (_summary.isNotEmpty) ...[
                  const TextSpan(text: ': '),
                  TextSpan(
                    text: _summary,
                    style: TextStyle(
                      fontFamily: TermulFonts.mono,
                      backgroundColor: p.selection,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (pending) ...[
            if (_details.isNotEmpty && _details != '{}')
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                dense: true,
                title: const TuiText(
                  'Details',
                  tone: TuiTextTone.muted,
                  size: 11,
                ),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: SelectableText(
                      _details,
                      style: TextStyle(
                        fontFamily: TermulFonts.mono,
                        fontSize: 11,
                        color: p.muted,
                      ),
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 10),
            Row(
              children: [
                TuiButton(
                  label: 'Allow',
                  logName: 'Agent allow',
                  onPressed: onAllow,
                ),
                if (onAllowScope case final onScope?)
                  Builder(
                    builder: (context) => TuiButton(
                      key: ValueKey('allow-menu-${request.requestId}'),
                      label: '▾',
                      logName: 'Agent allow menu',
                      onPressed: () async {
                        final scope = await pickAllowScope(
                          context,
                          rules: rules,
                          withOnce: false,
                        );
                        if (scope != null) onScope(scope);
                      },
                    ),
                  ),
                const SizedBox(width: 8),
                TuiButton(
                  label: 'Deny',
                  variant: TuiButtonVariant.danger,
                  logName: 'Agent deny',
                  onPressed: onDeny,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Paste in the box: a picture on the clipboard is attached, and the field's
/// own text paste happens only when there was none.
class _PasteImageOrText extends Action<PasteTextIntent> {
  _PasteImageOrText(this.take);

  final Future<bool> Function() take;

  @override
  Object? invoke(PasteTextIntent intent) {
    final text = callingAction;
    unawaited(
      take().then((took) {
        if (!took) text?.invoke(intent);
      }),
    );
    return null;
  }
}

class _Tick extends ChangeNotifier {
  void poke() => notifyListeners();
}
