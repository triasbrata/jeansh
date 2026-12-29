import 'dart:async';

import 'package:flutter/foundation.dart';

import '../session/tmux.dart' show TmuxSession;
import '../session/tmux_stuck.dart';
import 'agent_cli.dart' show agentQuote;

/// The tmux session of terminal number [n] of a project:
/// `ade_<workspace>_<project>_<n>`, the same from every device. Ids are
/// letters, digits and dashes, so the underscore tells the parts apart.
String agentTerminalSession(String ws, String project, int n) =>
    'ade_${ws}_${project}_$n';

/// One terminal tab of a project, as the host's tmux lists it.
class TerminalTab {
  const TerminalTab(this.n, this.session, this.title, {this.shell = ''});

  final int n;
  final String session;

  /// The name the user gave it; empty for the default.
  final String title;

  /// On Windows, where there is no tmux: `powershell` or `gitbash`; [plain]
  /// for a shell opened because tmux would not. Empty for a tmux session.
  final String shell;

  static const plain = 'sh';

  String get label => title.isEmpty ? 'Terminal $n' : title;
}

/// tmux 3.4 (Ubuntu 24.04's) hands a `$` in an option's value back as `\$` where
/// a name or `{` follows; 3.6 and later do not. Undone here, so a title reads as
/// it was typed. ponytail: a title really typed as `\$x` loses its backslash.
final _escapedDollar = RegExp(r'\\\$(?=[A-Za-z_{])');

/// The terminal tabs of [ws]'s [project] in [out], the answer of
/// [terminalListCommand]: sessions named `ade_<ws>_<project>_<n>`, by number.
/// A name is split on its underscores into exactly four parts, so a name that
/// only looks like one (another project whose id starts with this one's, a
/// session of the user's own, the `ade-…` names of earlier builds) is not a
/// tab.
List<TerminalTab> parseTerminalList(String out, String ws, String project) {
  final tabs = <TerminalTab>[];
  for (final line in out.split('\n')) {
    final space = line.indexOf(' ');
    final name = (space < 0 ? line : line.substring(0, space)).trim();
    final parts = name.split('_');
    if (parts.length != 4 || parts[0] != 'ade') continue;
    if (parts[1] != ws || parts[2] != project) continue;
    final n = int.tryParse(parts[3]);
    if (n == null || n < 1 || '$n' != parts[3]) continue;
    final title = space < 0
        ? ''
        : line.substring(space + 1).trim().replaceAll(_escapedDollar, r'$');
    tabs.add(TerminalTab(n, name, title));
  }
  return tabs..sort((a, b) => a.n.compareTo(b.n));
}

String _script(String body, List<String> args) =>
    "sh -c '${TmuxSession.findTmux}$body' sh ${args.map(agentQuote).join(' ')}";

/// What the host runs to print every tmux session, a line each: its name,
/// a space and the title the user gave it (a tmux user option, so every
/// device reads the same).
String terminalListCommand() =>
    "sh -c '${TmuxSession.findTmux}"
    r'"$t" list-sessions -F "#{session_name} #{@jeansh-title}" 2>/dev/null; '
    "true'";

/// Makes session [name] in [folder], detached, and says `ok`. What tmux says
/// when it will not is said too: an exec channel gives its stdout alone.
String terminalCreateCommand(String name, String folder) => _script(
  'exec 2>&1; n=\$1; ${TmuxSession.folderStep}${TmuxSession.enterFolder}'
  r'"$t" -u new-session -d -s "$n" && echo ok',
  [name, folder],
);

/// The terminal a pty is opened on: joins session [name], or makes it in
/// [folder].
String terminalAttachCommand(String name, String folder) => _script(
  'n=\$1; ${TmuxSession.folderStep}${TmuxSession.enterFolder}'
  // window-size latest, for this session only: the window follows the client
  // that last moved, so a dock dragged taller grows the pane even while
  // another device keeps a smaller client attached.
  r'exec "$t" -u new-session -A -s "$n" \; '
  r'set-option window-size latest',
  [name, folder],
);

/// A login shell in [folder] with no tmux, on a pty of its own.
String terminalPlainCommand(String folder) =>
    "sh -c '${TmuxSession.folderStep}${TmuxSession.enterFolder}"
    'export TERM=xterm-256color FORCE_HYPERLINK=1; '
    r'exec "${SHELL:-/bin/sh}" -l'
    "' sh '' ${agentQuote(folder)}";

/// Gives session [name] the title [title], or none with an empty one.
String terminalRenameCommand(String name, String title) => _script(
  r'n=$1; if [ -z "$2" ]; then "$t" set-option -u -t "=$n:" @jeansh-title; '
  r'else "$t" set-option -t "=$n:" @jeansh-title "$2"; fi && echo ok',
  [name, title],
);

/// The commands running in the panes of session [name], a line each.
String terminalBusyCommand(String name) => _script(
  r'"$t" list-panes -s -t "=$1:" -F "#{pane_current_command}" 2>/dev/null; true',
  [name],
);

/// Ends session [name] and what runs in it.
String terminalKillCommand(String name) =>
    _script(r'"$t" kill-session -t "=$1" && echo ok', [name]);

/// Whether one of [commands], what runs in a terminal's panes, is something
/// more than a shell waiting at its prompt.
bool terminalIsBusy(String commands) {
  const shells = {
    'bash',
    'zsh',
    'sh',
    'fish',
    'dash',
    'ksh',
    'tcsh',
    'csh',
    'ash',
    'nu',
    '-bash',
    '-zsh',
    '-sh',
    '-fish',
  };
  return commands
      .split('\n')
      .map((c) => c.trim())
      .where((c) => c.isNotEmpty)
      .any((c) => !shells.contains(c));
}

typedef TerminalRun = Future<String> Function(String command);

/// The terminal tabs of one project: read from the host's tmux, so what one
/// device adds, renames or closes the others see at their next look.
class AgentTerminals extends ChangeNotifier {
  AgentTerminals(this._run, this.ws, this.project, this.folder)
    : memory = false;

  /// A project's terminals where there is no tmux (Windows): each tab is a
  /// pty shell of its own, kept here, for as long as the window is. Nothing is
  /// read from or written to the host.
  AgentTerminals.memory(this.ws, this.project, this.folder)
    : _run = _noHost,
      memory = true,
      loaded = true;

  static Future<String> _noHost(String command) async => '';

  final bool memory;

  final TerminalRun _run;
  final String ws;
  final String project;
  final String folder;

  List<TerminalTab> _tabs = const [];
  List<TerminalTab> get tabs => _tabs;
  bool loaded = false;
  String? error;

  /// Why the last terminal asked for was not made, kept while there is none:
  /// a look at the host's list says nothing of it.
  String? _notMade;

  /// Tabs with no tmux under them, known to this window only.
  final _plain = <TerminalTab>[];

  /// The number of the tab in front.
  int? selected;
  bool _disposed = false;

  TerminalTab? get current {
    for (final t in _tabs) {
      if (t.n == selected) return t;
    }
    return null;
  }

  void select(int n) {
    if (selected == n) return;
    selected = n;
    _tell();
  }

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  Future<void> refresh() async {
    if (memory) return;
    try {
      final out = await _run(terminalListCommand());
      if (_disposed) return;
      _tabs = _withPlain(parseTerminalList(out, ws, project));
      if (_tabs.isNotEmpty) _notMade = null;
      final failed = _tabs.isEmpty && out.contains('tmux is not installed');
      error = failed ? out.trim().split('\n').first : _notMade;
    } catch (e) {
      if (_disposed) return;
      error = '$e';
    }
    loaded = true;
    if (current == null) selected = _tabs.firstOrNull?.n;
    _tell();
  }

  /// [host]'s tabs and this window's own, by number; its own where both have
  /// the number.
  List<TerminalTab> _withPlain(List<TerminalTab> host) => [
    for (final t in host)
      if (!_plain.any((p) => p.n == t.n)) t,
    ..._plain,
  ]..sort((a, b) => a.n.compareTo(b.n));

  /// Tab [n], or a new one, as a plain shell: tmux would not give one.
  void openPlain([int? n]) {
    final number = n ?? (_tabs.isEmpty ? 0 : _tabs.last.n) + 1;
    _plain.add(
      TerminalTab(
        number,
        agentTerminalSession(ws, project, number),
        '',
        shell: TerminalTab.plain,
      ),
    );
    _tabs = _withPlain(_tabs);
    error = _notMade = null;
    selected = number;
    _tell();
  }

  /// A project with no terminal gets its first one.
  Future<void> ensureOne() async {
    if (!loaded) await refresh();
    if (loaded && _tabs.isEmpty && error == null) await add();
  }

  /// Another terminal, numbered after the highest there is, in the folder.
  /// [shell] is the Windows kind, `powershell` or `gitbash`.
  Future<TerminalTab?> add({String shell = 'powershell'}) async {
    final n = (_tabs.isEmpty ? 0 : _tabs.last.n) + 1;
    if (memory) {
      _tabs = [
        ..._tabs,
        TerminalTab(n, agentTerminalSession(ws, project, n), '', shell: shell),
      ];
      selected = n;
      _tell();
      return current;
    }
    try {
      final command = terminalCreateCommand(
        agentTerminalSession(ws, project, n),
        folder,
      );
      // The last line: tmux's own words may hold "ok" in them.
      bool made(String out) => out.trim().split('\n').last.trim() == 'ok';
      var out = await _run(command);
      if (!made(out) && tmuxServerEnding(out) && await clearStuckTmux(_run)) {
        out = await _run(command);
      }
      if (!made(out)) {
        return _failed(
          tmuxServerEnding(out)
              ? tmuxStuck
              : out.trim().isEmpty
              ? 'The host did not make it.'
              : out.trim(),
        );
      }
    } catch (e) {
      return _failed('$e');
    }
    error = _notMade = null;
    selected = n;
    await refresh();
    selected = n;
    _tell();
    return current;
  }

  TerminalTab? _failed(String why) {
    error = _notMade = why;
    _tell();
    return null;
  }

  Future<void> rename(TerminalTab tab, String title) async {
    if (memory || tab.shell.isNotEmpty) {
      final i = _plain.indexWhere((t) => t.n == tab.n);
      if (i >= 0) {
        _plain[i] = TerminalTab(
          tab.n,
          tab.session,
          title.trim(),
          shell: tab.shell,
        );
      }
      _tabs = [
        for (final t in _tabs)
          t.n == tab.n
              ? TerminalTab(t.n, t.session, title.trim(), shell: t.shell)
              : t,
      ];
      return _tell();
    }
    await _run(terminalRenameCommand(tab.session, title.trim()));
    await refresh();
  }

  /// A tmux session is asked what runs in it; a shell of this window's own is
  /// not, and closing it ends what it runs, so it is taken as busy.
  Future<bool> busy(TerminalTab tab) async => memory || tab.shell.isNotEmpty
      ? true
      : terminalIsBusy(await _run(terminalBusyCommand(tab.session)));

  Future<void> close(TerminalTab tab) async {
    if (memory || tab.shell.isNotEmpty) {
      _plain.removeWhere((t) => t.n == tab.n);
      _tabs = [
        for (final t in _tabs)
          if (t.n != tab.n) t,
      ];
      if (selected == tab.n) selected = _tabs.firstOrNull?.n;
      return _tell();
    }
    await _run(terminalKillCommand(tab.session));
    if (selected == tab.n) selected = null;
    await refresh();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
