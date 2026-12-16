// ignore_for_file: sort_child_properties_last

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../agent/agent_chat.dart';
import '../../agent/agent_files.dart';
import '../../agent/workspace.dart';
import '../../chat/claude_chat.dart';
import '../../session/session_manager.dart';
import '../../session/terminal_session.dart' show CommandChannel;
import '../../agent/agent_login.dart';
import '../chat_ask_card.dart';
import '../composer_chips.dart';
import '../chat_page.dart' show drawAgentEntry;
import '../slash_command_menu.dart';
import '../terminal_page.dart' show openUrl;
import '../toast.dart';
import '../tui.dart';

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
    this.onTypeInTerminal,
    this.openChannel,
  });

  /// How a command is run on the host, for what the tab writes there (a
  /// token); the session's own where null.
  final Future<CommandChannel> Function(String command)? openChannel;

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
  int _minBuilt = 1 << 30;
  int _maxBuilt = -1;

  AgentChat? get _chat => widget.tabContext.chat;

  @override
  void initState() {
    super.initState();
    _chat?.addListener(_onChat);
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

  /// `/login` was typed: shown the sign-in card instead of sending it, which a
  /// stream-json session cannot take.
  bool _loginCard = false;

  void _send() {
    final chat = _chat;
    if (chat == null) return;
    final text = _text.text;
    if (text.trim().isEmpty) return;
    if (text.trim() == '/login') {
      _text.clear();
      setState(() => _loginCard = true);
      return;
    }
    // A command the CLI keeps for its terminal (a dialog) cannot run in a
    // stream session: said, never sent for Claude to take as words.
    final typed = RegExp(r'^/([A-Za-z0-9][A-Za-z0-9:._-]*)')
        .firstMatch(text.trim());
    if (typed != null && SlashCommand.opensDialog(typed.group(1)!)) {
      showToast(
        context,
        '/${typed.group(1)} is not available here: it opens a dialog in the '
        "terminal. Run it in the project's terminal.",
        type: TuiToastType.warning,
      );
      return;
    }
    if (chat.send(text)) {
      _text.clear();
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
    return Column(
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
                child: SizedBox(
                  width: double.infinity,
                  child: drawAgentEntry(
                    _linked(entries[i]),
                    onTapLink: _link,
                    question: (q) => ChatAskCard(
                      key: ObjectKey(q.ask),
                      ask: q.ask,
                      hint: chat.askHint(q.ask),
                      onAnswer: (ask, answers) => chat.answerAsk(ask, answers),
                      onDecline: chat.declineAsk,
                    ),
                    permission: (r) => PermissionCard(
                      key: ObjectKey(r),
                      request: r,
                      onAllow: () => chat.allow(r),
                      onDeny: () => chat.deny(r),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        if (chat.notSignedIn || _loginCard)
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
        _StatusLine(chat: chat),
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
                Expanded(
                  child: TuiInput(
                    controller: _text,
                    focusNode: _focus,
                    hint: 'Message ${t.tab.name}…',
                    onSubmitted: (_) => _send(),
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
        ?widget.terminal?.call(context, t),
      ],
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
  });

  final ChatPermissionRequest request;
  final VoidCallback onAllow;
  final VoidCallback onDeny;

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
      PermissionState.allowed => ('Allowed', TuiTextTone.green),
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
