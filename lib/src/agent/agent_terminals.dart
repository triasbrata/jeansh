import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../poll_round.dart';
import '../session/duplicate_command.dart' show hasControl;
import '../session/tmux.dart' show TmuxSession;
import '../session/tmux_stuck.dart';
import 'agent_cli.dart' show agentQuote;
import 'terminal_names.dart';

/// The tmux session of terminal number [n] of a project:
/// `ade_<workspace>_<project>_<n>`, the same from every device. Ids are
/// letters, digits and dashes, so the underscore tells the parts apart. A
/// terminal of no project has [project] empty: `ade_<workspace>__<n>`.
String agentTerminalSession(String ws, String project, int n) =>
    'ade_${ws}_${project}_$n';

/// One terminal tab of a project, as the host's tmux lists it.
class TerminalTab {
  const TerminalTab(
    this.n,
    this.session,
    this.title, {
    this.shell = '',
    int? number,
    this.panel = false,
    this.names,
  }) : number = number ?? n;

  /// What tells the tab from the others listed with it: its number, and for
  /// one moved in from elsewhere, whose number may be taken, a negative one
  /// made of its session's name.
  final int n;

  /// The number it was made with, which its default name shows.
  final int number;
  final String session;

  /// The name the user gave it; empty for the default.
  final String title;

  /// On Windows, where there is no tmux: `powershell` or `gitbash`; [plain]
  /// for a shell opened because tmux would not. Empty for a tmux session.
  final String shell;

  static const plain = 'sh';

  /// The project panel's own: named for its project, and `@jeansh-project`
  /// not set. See [sidebarTerminals].
  final bool panel;

  /// Where the program it runs is heard; null for a shell with no tmux.
  final TerminalNames? names;

  /// What it is called: see [TerminalNames].
  String get label =>
      title.isEmpty ? names?.auto(session) ?? 'Terminal $number' : title;

  /// The rename dialog's field: what a blank name gives.
  String get renameLabel => names?.knows(session) ?? false
      ? 'Name (blank: the program it runs)'
      : 'Name (blank: Terminal $number)';
}

/// tmux 3.4 (Ubuntu 24.04's) hands a `$` in an option's value back as `\$` where
/// a name or `{` follows; 3.6 and later do not. Undone here, so a title reads as
/// it was typed. ponytail: a title really typed as `\$x` loses its backslash.
final _escapedDollar = RegExp(r'\\\$(?=[A-Za-z_{])');

/// What the session option that moves a terminal holds for "no project": no
/// id has an underscore.
const _none = '_';

/// Every terminal is listed in one place. The panel's own ([TerminalTab.panel])
/// only its project's panel lists; every other one, of no project or of a
/// project the user chose (`@jeansh-project` set, its own too), is a tab of
/// its own and only the sidebar lists it. This is what the sidebar lists of a
/// project's [tabs]: a project with no agent ([hasPanel] false) has no panel,
/// so the panel's own are listed there too, none out of reach.
List<TerminalTab> sidebarTerminals(
  List<TerminalTab> tabs, {
  required bool hasPanel,
}) => [
  for (final t in tabs)
    if (!hasPanel || !t.panel) t,
];

/// [name]'s workspace, project and number where it is exactly one of the app's
/// terminals, `ade_<ws>_<project>_<n>`; null for any other name, `ade_notes`
/// among them.
({String ws, String project, int number})? terminalSession(String name) {
  final parts = name.split('_');
  if (parts.length != 4 || parts[0] != 'ade') return null;
  final n = int.tryParse(parts[3]);
  if (n == null || n < 1 || '$n' != parts[3]) return null;
  return (ws: parts[1], project: parts[2], number: n);
}

/// The terminals of [ws] in [out], the answer of [terminalListCommand]:
/// sessions named `ade_<ws>_<project>_<n>`, each listed under [at], the
/// project it is named for unless it was moved (see [terminalMoveCommand]),
/// '' for none. A name is split on its underscores into exactly four parts, so
/// a name that only looks like one (another project whose id starts with this
/// one's, a session of the user's own, the `ade-…` names of earlier builds) is
/// not a terminal.
Iterable<
  ({
    String session,
    int number,
    bool moved,
    bool panel,
    String at,
    String title,
  })
>
_terminals(String out, String? ws) sync* {
  for (final line in out.split('\n')) {
    final space = line.indexOf(' ');
    final first = (space < 0 ? line : line.substring(0, space)).trim();
    // `name/option`: a name of ours holds no slash.
    final slash = first.lastIndexOf('/');
    final name = slash < 0 ? first : first.substring(0, slash);
    final option = slash < 0 ? '' : first.substring(slash + 1);
    final named = terminalSession(name);
    if (named == null) continue;
    if (ws != null && named.ws != ws) continue;
    final n = named.number;
    final at = switch (option) {
      '' => named.project,
      _none => '',
      _ => option,
    };
    final title = space < 0
        ? ''
        : line.substring(space + 1).trim().replaceAll(_escapedDollar, r'$');
    yield (
      session: name,
      number: n,
      moved: at != named.project,
      panel: option.isEmpty && named.project.isNotEmpty,
      at: at,
      title: title,
    );
  }
}

/// Every terminal in [out], of any workspace, by session, with the name the
/// user gave it ('' for none).
Map<String, String> terminalTitles(String out) => {
  for (final t in _terminals(out, null)) t.session: t.title,
};

/// The terminal tabs listed under [ws]'s [project] ('' for those of no
/// project) in [out], by number. With [known], the workspace's projects, those
/// of no project take in what is listed under one that is gone.
List<TerminalTab> parseTerminalList(
  String out,
  String ws,
  String project, {
  Set<String>? known,
  TerminalNames? names,
}) => [
  for (final t in _terminals(out, ws))
    if (t.at == project ||
        (project.isEmpty && known != null && !known.contains(t.at)))
      TerminalTab(
        // One named for another project may have a number taken here.
        t.session.split('_')[2] == project
            ? t.number
            : -(t.session.hashCode & 0x3fffffff) - 1,
        t.session,
        t.title,
        number: t.number,
        panel: t.panel,
        names: names,
      ),
]..sort((a, b) => a.number.compareTo(b.number));

/// The sessions of [ws] listed elsewhere than their names say, and where.
Map<String, String> movedTerminals(String out, String ws) => {
  for (final t in _terminals(out, ws))
    if (t.moved) t.session: t.at,
};

/// The highest number a session is named with for [project], moved away or
/// not: a new one takes the next, its name being free.
int highestTerminalNumber(String out, String ws, String project) {
  var highest = 0;
  for (final t in _terminals(out, ws)) {
    if (t.session.split('_')[2] == project && t.number > highest) {
      highest = t.number;
    }
  }
  return highest;
}

String _script(String body, List<String> args) =>
    "sh -c '${TmuxSession.findTmux}$body' sh ${args.map(agentQuote).join(' ')}";

/// What the host runs to print every tmux session, a line each: its name, a
/// slash and where it was moved to, a space and the title the user gave it
/// (both tmux user options, so every device reads the same).
String terminalListCommand() =>
    "sh -c '${TmuxSession.findTmux}"
    r'"$t" list-sessions -F "#{session_name}/#{@jeansh-project} '
    r'#{@jeansh-title}" 2>/dev/null; '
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

/// Lists session [name] under [project], '' for no project, as a tab of its
/// own: `@jeansh-project` names the project, the session's own too, which takes
/// it off that project's panel. A build that reads the option only as "moved"
/// still lists it under the project. The session and what runs in it are not
/// touched.
String terminalMoveCommand(String name, String project) => _script(
  r'if [ -z "$2" ]; then "$t" set-option -u -t "=$1:" @jeansh-project; '
  r'else "$t" set-option -t "=$1:" @jeansh-project "$2"; fi && echo ok',
  [
    name,
    project.isNotEmpty
        ? project
        : name.split('_')[2].isEmpty
        ? ''
        : _none,
  ],
);

/// Tracks whether the user typed into a new terminal before a command asked
/// for by "Run in a new terminal" was sent to its shell.
class TerminalTypeGuard {
  final _typed = Completer<void>();
  bool _done = false;
  void Function()? _detach;

  /// True once [markTyped] has been called before [finish].
  bool get typed => _typed.isCompleted;

  /// True once typing has succeeded, failed, or been aborted.
  bool get done => _done;

  /// Completes when the user first types into the terminal.
  Future<void> get onTyped => _typed.future;

  /// Marks that user input occurred on the terminal tab. Returns true on the
  /// first transition while active so the caller can flag the tmux session
  /// before forwarding the keystrokes.
  bool markTyped() {
    if (_done || _typed.isCompleted) return false;
    _typed.complete();
    return true;
  }

  /// Registers cleanup run when [finish] executes (immediately if already
  /// finished).
  void attach(void Function() detach) {
    if (_done) {
      detach();
    } else {
      _detach = detach;
    }
  }

  /// Stops watching for input and runs any cleanup registered via [attach].
  void finish() {
    if (_done) return;
    _done = true;
    final detach = _detach;
    _detach = null;
    detach?.call();
  }
}

/// Types [command] and Enter into session [name], whose shell runs it and
/// stays, once that shell waits at its prompt: before, a start file may read
/// the first key, and the tty drops what is past a line's limit. Says `ok`, or
/// `busy` where no prompt came in [within] or the user typed into the session
/// first (`@jeansh-typed` is set). It goes through a tmux buffer as it is: as
/// an argument of `send-keys` a trailing `;` would be tmux's own.
///
/// At a prompt: the pane is not scrolled back, a shell is in front, and its
/// line editor has the tty (no echo, ^V off; a `read` of one key leaves ^V on,
/// but fish's own `read`, which the tty does not tell from its prompt). A shell
/// with no line editor (dash) keeps the tty as it was, so there a prompt on the
/// line must do, for a command a line of the tty can hold, and only where the
/// pane's own default shell is in front: a script a start file runs may be at a
/// `read` of its own. Seen twice in a row.
String terminalTypeCommand(
  String name,
  String command, {
  Duration within = const Duration(seconds: 15),
}) => _script(
  r'n=$1; max=1000; [ "$(uname -s)" = Linux ] && max=4000; '
  r'len=$(($(printf %s "$2" | wc -c))); '
  r'ask() { "$t" display-message -p -t "=$n:" "$1" 2>/dev/null; }; '
  // The process tmux started holds the tty's foreground.
  r'own() { p=$(ask "#{pane_pid}"); '
  r'g=$(sed "s/.*) //" /proc/$p/stat 2>/dev/null | cut -d" " -f6); '
  r'[ -n "$g" ] || g=$(ps -o tpgid= -p $p 2>/dev/null); '
  r'[ "$(echo $g)" = "$p" ]; }; '
  r'ready() { '
  r'[ "$(ask "#{pane_in_mode}")" = 0 ] || return 1; '
  r'c=$(ask "#{pane_current_command}"); c=${c#-}; '
  r'd=$("$t" show-options -gv default-shell 2>/dev/null); '
  r'case $c in zsh|bash|fish|sh|dash|ash|ksh|mksh|tcsh|csh|"${d##*/}") ;; '
  r'*) return 1 ;; esac; '
  r's=" $(stty -a <"$(ask "#{pane_tty}")" 2>/dev/null | tr "\t\n;" "   ") "; '
  r'case $s in '
  r'*" -icanon "*) '
  r'case $s in *" -echo "*) ;; *) return 1 ;; esac; '
  r'case $s in *"lnext = <undef>"*) return 0 ;; esac; '
  // fish leaves ^V on and turns the tty's extensions off.
  r'case $c$s in fish*" -iexten "*) return 0 ;; esac; '
  // busybox ash, nu and the like take ^C themselves instead. Not asked of
  // zsh or bash, under which a full-screen program of a start file may show.
  r'case $c in zsh|bash|fish) return 1 ;; esac; '
  r'case $s in *" -isig "*) return 0 ;; esac ;; '
  r'*" icanon "*) '
  r'case $c in sh|dash|ash|ksh) '
  r'[ "$c" = "${d##*/}" ] && own && '
  r'[ "$(ask "#{cursor_x}")" -gt 0 ] && [ $len -le $max ] && return 0 ;; '
  r'esac ;; '
  r'esac; return 1; }; '
  r'end=$(($(date +%s) + $3)); seen=0; '
  r'while :; do '
  r'"$t" has-session -t "=$n" 2>/dev/null || exit; '
  r'[ -z "$(ask "#{@jeansh-typed}")" ] || { echo busy; exit; }; '
  r'if ready; then seen=$((seen + 1)); else seen=0; fi; '
  r'[ $seen -ge 2 ] && break; '
  r'[ $(date +%s) -ge $end ] && { echo busy; exit; }; '
  r'sleep 0.2 2>/dev/null || sleep 1; '
  r'done; '
  r'"$t" set-option -u -t "=$n:" @jeansh-sent 2>/dev/null || true; '
  r'printf %s "$2" | "$t" load-buffer -b "jeansh-$n" - && '
  r'"$t" if-shell -F -t "=$n:" "#{@jeansh-typed}" '
  r'"delete-buffer -b \"jeansh-$n\"" '
  r'"paste-buffer -d -b \"jeansh-$n\" -t \"=$n:\" ; '
  r'send-keys -t \"=$n:\" Enter ; '
  r'set-option -t \"=$n:\" @jeansh-sent 1" && '
  r'[ "$(ask "#{@jeansh-sent}")" = 1 ] && echo ok || echo busy',
  [name, command, '${within.inSeconds}'],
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
  AgentTerminals(
    this._run,
    this.ws,
    this.project,
    this.folder, {
    this.panel = false,
    this.names,
    this.open,
    this.host,
  }) : memory = false {
    names?.addListener(_tell);
  }

  /// A project's terminals where there is no tmux (Windows): each tab is a
  /// pty shell of its own, kept here, for as long as the window is. Nothing is
  /// read from or written to the host.
  AgentTerminals.memory(this.ws, this.project, this.folder)
    : _run = _noHost,
      memory = true,
      panel = true,
      names = null,
      open = null,
      host = null,
      loaded = true;

  static Future<String> _noHost(String command) async => '';

  final bool memory;

  /// The project panel's list: of the host's sessions only its own.
  final bool panel;

  /// What the host's terminals are called, and what hears their programs
  /// over [open]; null leaves them `Terminal N`.
  final TerminalNames? names;
  final TerminalOpen? open;

  /// The id of the host listed, so that polls of one round list it once; null
  /// shares with none.
  final String? host;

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

  /// Told of the workspace's moved terminals at each look: see
  /// [movedTerminals].
  void Function(Map<String, String> moved)? onMoved;

  /// The workspace's projects, archived ones too, for the list of no project:
  /// see [parseTerminalList]. Null while they are not known.
  Set<String>? Function()? known;

  /// The highest number a session of this project's name has.
  int _highest = 0;

  int get _next =>
      _tabs.fold(_highest, (n, t) => t.number > n ? t.number : n) + 1;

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

  /// What the listeners were last told of, so that a look that finds the same
  /// draws nothing.
  String? _told;

  /// The moved sessions the last look found: see [onMoved].
  Map<String, String> _moved = const {};

  String _shown() => jsonEncode([
    loaded,
    error,
    selected,
    _moved,
    for (final t in _tabs)
      [t.n, t.number, t.session, t.title, t.shell, t.panel],
  ]);

  void _tell() {
    if (_disposed) return;
    _told = _shown();
    notifyListeners();
  }

  Future<void> refresh() async {
    if (memory) return;
    try {
      final command = terminalListCommand();
      final out = await PollRound.shared(
        host,
        command,
        () => _run(command),
        over: this,
      );
      if (_disposed) return;
      names?.listed(this, out, open);
      _tabs = _withPlain([
        for (final t in parseTerminalList(
          out,
          ws,
          project,
          known: known?.call(),
          names: names,
        ))
          if (!panel || t.panel) t,
      ]);
      _highest = highestTerminalNumber(out, ws, project);
      _moved = movedTerminals(out, ws);
      onMoved?.call(_moved);
      if (_tabs.isNotEmpty) _notMade = null;
      final failed = _tabs.isEmpty && out.contains('tmux is not installed');
      error = failed ? out.trim().split('\n').first : _notMade;
    } catch (e) {
      if (_disposed) return;
      error = '$e';
    }
    loaded = true;
    if (current == null) selected = _tabs.firstOrNull?.n;
    if (_shown() != _told) _tell();
  }

  /// [host]'s tabs and this window's own, by number; its own where both have
  /// the number.
  List<TerminalTab> _withPlain(List<TerminalTab> host) => [
    for (final t in host)
      if (!_plain.any((p) => p.n == t.n)) t,
    ..._plain,
  ]..sort((a, b) => a.number.compareTo(b.number));

  /// Tab [n], or a new one, as a plain shell: tmux would not give one.
  void openPlain([int? n]) {
    final tab = _tabs.where((t) => t.n == n).firstOrNull;
    final number = tab?.number ?? n ?? _next;
    _plain.add(
      TerminalTab(
        n ?? number,
        tab?.session ?? agentTerminalSession(ws, project, number),
        '',
        shell: TerminalTab.plain,
        number: number,
      ),
    );
    _tabs = _withPlain(_tabs);
    error = _notMade = null;
    selected = n ?? number;
    _tell();
  }

  /// A project with no terminal gets its first one.
  Future<void> ensureOne() async {
    if (!loaded) await refresh();
    if (loaded && _tabs.isEmpty && error == null) await add();
  }

  /// Another terminal, numbered after the highest there is, in [folder] or
  /// the list's own. [shell] is the Windows kind, `powershell` or `gitbash`.
  Future<TerminalTab?> add({
    String shell = 'powershell',
    String? folder,
  }) async {
    final n = _next;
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
        folder ?? this.folder,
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

  /// Runs [command] in [tab]'s shell, which stays open after it; false where
  /// it was not typed (including when [guard] reports user input before the
  /// command is sent). Only a tmux session takes it.
  Future<bool> type(
    TerminalTab tab,
    String command, {
    TerminalTypeGuard? guard,
  }) async {
    if (memory || tab.shell.isNotEmpty || hasControl(command)) {
      guard?.finish();
      return false;
    }
    if (guard != null && guard.typed) {
      guard.finish();
      return false;
    }
    try {
      final run = _run(terminalTypeCommand(tab.session, command));
      if (guard == null) {
        final out = await run;
        return out.trim().split('\n').last.trim() == 'ok';
      }
      run.ignore();
      final out = await Future.any<String?>([
        run,
        guard.onTyped.then((_) => null),
      ]);
      return out != null && out.trim().split('\n').last.trim() == 'ok';
    } catch (_) {
      return false;
    } finally {
      guard?.finish();
    }
  }

  TerminalTab? _failed(String why) {
    error = _notMade = why;
    _tell();
    return null;
  }

  /// Lists [tab] under [to] instead, '' for no project, on every device; false
  /// where the host would not. Nothing in it is touched.
  Future<bool> move(TerminalTab tab, String to) async {
    try {
      final out = await _run(terminalMoveCommand(tab.session, to));
      if (out.trim().split('\n').last.trim() != 'ok') return false;
    } catch (_) {
      return false;
    }
    if (selected == tab.n) selected = null;
    await refresh();
    return true;
  }

  /// False where the host would not.
  Future<bool> rename(TerminalTab tab, String title) async {
    if (memory || tab.shell.isNotEmpty) {
      final i = _plain.indexWhere((t) => t.n == tab.n);
      if (i >= 0) {
        _plain[i] = TerminalTab(
          tab.n,
          tab.session,
          title.trim(),
          shell: tab.shell,
          number: tab.number,
        );
      }
      _tabs = [
        for (final t in _tabs)
          t.n == tab.n
              ? TerminalTab(
                  t.n,
                  t.session,
                  title.trim(),
                  shell: t.shell,
                  number: t.number,
                )
              : t,
      ];
      _tell();
      return true;
    }
    final out = await _run(terminalRenameCommand(tab.session, title.trim()));
    await refresh();
    return out.trim().split('\n').last.trim() == 'ok';
  }

  /// A tmux session is asked what runs in it; a shell of this window's own is
  /// not, and closing it ends what it runs, so it is taken as busy.
  Future<bool> busy(TerminalTab tab) async => memory || tab.shell.isNotEmpty
      ? true
      : terminalIsBusy(await _run(terminalBusyCommand(tab.session)));

  /// False where the host would not, and still lists it.
  Future<bool> close(TerminalTab tab) async {
    if (memory || tab.shell.isNotEmpty) {
      _plain.removeWhere((t) => t.n == tab.n);
      _tabs = [
        for (final t in _tabs)
          if (t.n != tab.n) t,
      ];
      if (selected == tab.n) selected = _tabs.firstOrNull?.n;
      _tell();
      return true;
    }
    final out = await _run(terminalKillCommand(tab.session));
    final ended = out.trim().split('\n').last.trim() == 'ok';
    if (ended && selected == tab.n) selected = null;
    await refresh();
    // One that was gone already is closed too.
    return ended || !_tabs.any((t) => t.session == tab.session);
  }

  @override
  void dispose() {
    _disposed = true;
    names
      ?..removeListener(_tell)
      ..leave(this);
    super.dispose();
  }
}
