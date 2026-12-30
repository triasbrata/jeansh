import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../session/terminal_session.dart' show CommandChannel;
import '../session/tmux.dart' show TmuxSession;
import 'agent_terminals.dart' show terminalTitles;

/// Opens a command on the host with no pty, for a tmux control client.
typedef TerminalOpen = Future<CommandChannel> Function(String command);

/// What the host runs to hear the terminals' programs: a control client that
/// only listens. It sizes no window (`ignore-size`), is sent no pane's output
/// (`no-output`) and leaves the session's variables as they are (`-E`). It sets
/// no option of tmux's. All three want tmux 3.2.
///
/// A client that attaches becomes its window's `latest` all the same, and with
/// `window-size latest` two clients that do size it can then change it no more.
/// So it goes only to a terminal that one client at most sizes, one with none
/// first. The listening clients of this and other devices count for nothing.
/// The server looks again in the command that attaches (`if-shell`), where
/// nothing can come between, that the very same clients are there. Where there
/// is no such terminal it says [terminalWatchBusy] and ends.
String terminalWatchCommand() =>
    "sh -c '${TmuxSession.findTmux}$_watchScript' sh";

/// What [terminalWatchCommand] says where it attaches to nothing.
const terminalWatchBusy = 'jeansh-names-busy';

/// The names of the clients on a session, and on those grouped with it, which
/// show the same window.
const _attached =
    '#{?session_grouped,#{session_group_attached_list},'
    '#{session_attached_list}}';

/// A row `1 name clients` for each session, then one `0 client flags` for each
/// client. A client not known to have `ignore-size` counts as one that sizes.
/// What is left is `count name clients`, one row for each terminal to attach
/// to.
const _watchScript =
    r'case $("$t" -V) in "tmux "[12].*|"tmux 3.0"*|"tmux 3.1"*) '
    r'echo "tmux is older than 3.2"; exit 1;; esac; '
    r's=$("$t" list-sessions -F "1 #{session_name} '
    '$_attached'
    r'" \; list-clients -F "0 #{client_name} #{client_flags}" 2>/dev/null | '
    r'awk "/^1 ade_[0-9A-Za-z-]+_[0-9A-Za-z-]*_[0-9]+ [^ ]*\$/ '
    r'{ all[\$2] = \$3 } '
    r'\$1 == 0 && \$3 ~ /ignore-size/ { deaf[\$2] = 1 } '
    r'END { for (s in all) { n = k = split(all[s], c, /,/); '
    r'for (i = 1; i <= k; i++) if (c[i] in deaf) n--; '
    r'if (n < 2) print n, s, all[s] } }" | '
    r'sort | head -n 1); set -- $s; '
    '[ -n "\$2" ] || { echo $terminalWatchBusy; exit 0; }; '
    // A comma in what `==` compares with is written `#,`.
    r'l=$(printf %s "$3" | sed "s/,/#,/g"); '
    r'exec "$t" -u -C if-shell -F -t "=$2:" '
    r'"#{&&:#{==:#{session_name},$2},#{==:'
    '$_attached'
    r',$l}}" '
    r'"attach-session -E -f ignore-size,no-output -t =$2" '
    '"display-message -p $terminalWatchBusy" 2>&1';

/// Asks tmux to say what runs in the active pane of every terminal, now and
/// whenever it changes, looking once a second: one line, `session=program`
/// each. Anything but a printing character in a program's name comes as `_`,
/// so it cannot end the line.
const terminalWatchSubscribe =
    'refresh-client -B "jeansh-names::#{S:#{?#{m:ade_*,#{session_name}},'
    '#{session_name}=#{s/[^!-~]/_/:pane_current_command} ,}}"\n';

/// What [said], a `pane_current_command`, is shown as: the program's name and
/// nothing after it, which may hold a password. It is the host's text.
String? terminalProgramName(String said) {
  var name = said
      .trim()
      .split(RegExp(r'\s'))
      .first
      .split('/')
      .last
      .replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]'), '')
      .replaceFirst(RegExp('^-+'), '');
  // A Mac names a program for the file it runs, and Claude Code's is called
  // by its version.
  if (RegExp(r'^\d+\.\d+\.\d+$').hasMatch(name)) name = 'claude';
  if (name.length > 24) name = '${name.substring(0, 23)}…';
  return name.isEmpty ? null : name;
}

/// What the terminals of one host are called, wherever one is shown: the name
/// the person gave, else the program in use (`zsh`, `zsh 2`), else
/// `Terminal N`. The one place that decides it.
///
/// The programs are pushed by tmux to one control client per host, kept while
/// a list of terminals is (see [listed] and [leave]).
class TerminalNames extends ChangeNotifier {
  static final _hosts = <String, TerminalNames>{};

  static TerminalNames of(String hostId) =>
      _hosts.putIfAbsent(hostId, TerminalNames.new);

  /// How long another program has to stay before the name follows it. Over
  /// tmux's one look a second, so that a program gone by its next look is
  /// never shown.
  @visibleForTesting
  static Duration settle = const Duration(milliseconds: 1500);

  /// How long a client that heard nothing (a tmux before 3.2, say) is left
  /// before another is tried.
  static const _again = Duration(minutes: 1);

  /// How long a channel may take to open. One that comes later is closed.
  @visibleForTesting
  static Duration openWithin = const Duration(seconds: 20);

  /// The host's terminals, by session, with the name the person gave ('' for
  /// none).
  var _titles = <String, String>{};

  final _programs = <String, String>{};

  /// A program not there for [settle] yet, and its wait.
  final _pending = <String, (String, Timer)>{};

  /// The name each session holds and its number among those of that name in
  /// its workspace: kept while the name is, so none swaps as others close.
  final _marks = <String, (String, int)>{};

  /// The lists that want names, and how each opens a channel.
  final _lists = <Object, TerminalOpen>{};

  CommandChannel? _channel;
  StreamSubscription<String>? _lines;

  /// The session the client is on; null until tmux has said.
  String? _watched;

  /// The client has said what runs, and is still there to say it anew.
  bool _heard = false;

  /// The client found no terminal it may attach to.
  bool _busy = false;

  /// Clients gone since one was last heard: each is waited on longer.
  int _gone = 0;

  /// Raised as the last list leaves: an open asked before that is closed.
  int _round = 0;
  bool _opening = false;
  Timer? _hold;

  /// What [session] is called; null where the host never listed it.
  String? nameOf(String session) => _titles.containsKey(session)
      ? knownNameOf(session) ?? 'Terminal ${session.split('_').last}'
      : null;

  /// The name the person or its program gave [session]; null with neither.
  String? knownNameOf(String session) {
    final title = _titles[session];
    if (title == null) return null;
    return title.isNotEmpty ? title : auto(session);
  }

  /// What a header calls [session], where it reads [read] itself: as
  /// [knownNameOf], else [read]. While nothing is heard a pushed name may be
  /// old, so another program read there goes first.
  String? headingOf(String session, String? read) {
    final known = knownNameOf(session);
    final mark = _marks[session];
    // No mark: a name the person gave, or a program never heard.
    if (_heard || read == null || mark == null) return known ?? read;
    final program = terminalProgramName(read);
    return program == mark.$1 ? known ?? program : program ?? known;
  }

  /// The name its program gives [session], numbered; null while not known.
  String? auto(String session) {
    final mark = _marks[session];
    if (mark == null || !_programs.containsKey(session)) return null;
    return _numbered(mark);
  }

  static String _numbered((String, int) mark) =>
      mark.$2 == 1 ? mark.$1 : '${mark.$1} ${mark.$2}';

  /// Whether what runs in [session] is known, so a blank name shows it.
  bool knows(String session) => _programs.containsKey(session);

  /// [owner] read the host's terminals: [out] answers `terminalListCommand`.
  /// With [open], a client is kept to hear what runs in them.
  void listed(Object owner, String out, TerminalOpen? open) {
    final titles = terminalTitles(out);
    // One more terminal is one more reason to try again.
    if (titles.keys.any((s) => !_titles.containsKey(s))) _hold?.cancel();
    final changed = !mapEquals(titles, _titles);
    // A closed one's program, so that a new one of its name starts afresh.
    for (final s in _titles.keys) {
      if (titles.containsKey(s)) continue;
      _programs.remove(s);
      _pending.remove(s)?.$2.cancel();
    }
    _titles = titles;
    _marks.removeWhere((s, _) => !titles.containsKey(s));
    if (open != null) _lists[owner] = open;
    if (changed) _told();
    // This list's way in first: it has just answered.
    unawaited(_watch(open));
  }

  /// [owner]'s list is gone; with the last one, so is the client.
  void leave(Object owner) {
    if (_lists.remove(owner) == null || _lists.isNotEmpty) return;
    _stop();
    _hold?.cancel();
    _round++;
    _opening = false;
    _gone = 0;
    _titles = {};
    _marks.clear();
    _forgetPrograms();
    // Not now: a list leaves as its widget does.
    scheduleMicrotask(notifyListeners);
  }

  void _told() {
    _number();
    notifyListeners();
  }

  /// Gives each session with a program and no name of its own the lowest free
  /// number of that program's name, and keeps the ones given. A name the
  /// person gave is taken too.
  void _number() {
    String workspace(String session) => session.split('_')[1];
    bool given(String session, (String, int) mark) => _titles.entries.any(
      (t) =>
          t.value == _numbered(mark) && workspace(t.key) == workspace(session),
    );
    final sessions = [..._titles.keys]..sort();
    for (final s in sessions) {
      final program = _programs[s];
      final mark = _marks[s];
      if (_titles[s]!.isNotEmpty ||
          (program != null && mark?.$1 != program) ||
          (mark != null && given(s, mark))) {
        _marks.remove(s);
      }
    }
    for (final s in sessions) {
      final program = _programs[s];
      if (program == null || _titles[s]!.isNotEmpty || _marks[s] != null) {
        continue;
      }
      final taken = {
        for (final MapEntry(:key, :value) in _marks.entries)
          if (value.$1 == program && workspace(key) == workspace(s)) value.$2,
      };
      var n = 1;
      while (taken.contains(n) || given(s, (program, n))) {
        n++;
      }
      _marks[s] = (program, n);
    }
  }

  void _forgetPrograms() {
    for (final (_, timer) in _pending.values) {
      timer.cancel();
    }
    _pending.clear();
    _programs.clear();
  }

  Future<void> _watch([TerminalOpen? open]) async {
    if (_channel != null || _opening || _lists.isEmpty || _titles.isEmpty) {
      return;
    }
    if (_hold?.isActive ?? false) return;
    _opening = true;
    final round = _round;
    Future<CommandChannel>? opening;
    CommandChannel? channel;
    try {
      opening = (open ?? _lists.values.last)(terminalWatchCommand());
      channel = await opening.timeout(openWithin);
    } on TimeoutException {
      opening?.then((late) => late.close(), onError: (Object _) {}).ignore();
    } catch (_) {
      // Not connected: the next list tries again.
    }
    // Every list left while it opened, and this may be another's turn.
    if (round != _round) {
      channel?.close();
      return;
    }
    _opening = false;
    if (channel == null) return _lost();
    _channel = channel;
    _watched = null;
    _busy = false;
    _lines = channel.output
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_line, onError: (Object _) => _ended(), onDone: _ended);
  }

  void _line(String line) {
    if (line == terminalWatchBusy) {
      _busy = true;
      return;
    }
    if (line.startsWith('%session-changed ')) {
      // The first is the one attached to. Where tmux moves a client on as its
      // session ends, it may be one of the person's own, or a terminal open
      // twice over: leave it.
      final name = line.split(' ').skip(2).join(' ');
      if (name != (_watched ??= name)) return _ended();
      _channel?.write(utf8.encode(terminalWatchSubscribe));
      return;
    }
    if (!line.startsWith('%subscription-changed jeansh-names ')) return;
    final value = line.indexOf(' : ');
    if (value < 0) return;
    _gone = 0;
    _heard = true;
    _said({
      for (final word in line.substring(value + 3).split(' '))
        if (word.indexOf('=') case final at when at > 0)
          word.substring(0, at): ?terminalProgramName(word.substring(at + 1)),
    });
  }

  /// What runs in each terminal now. The first word of one is taken at once; a
  /// change once it has stayed [settle].
  void _said(Map<String, String> said) {
    var changed = false;
    _programs.removeWhere((s, _) {
      if (said.containsKey(s)) return false;
      return changed = true;
    });
    for (final s in [..._pending.keys]) {
      if (said[s] != _pending[s]!.$1) _pending.remove(s)!.$2.cancel();
    }
    for (final MapEntry(key: s, value: program) in said.entries) {
      if (!_programs.containsKey(s)) {
        _programs[s] = program;
        changed = true;
      } else if (_programs[s] != program && !_pending.containsKey(s)) {
        _pending[s] = (
          program,
          Timer(settle, () {
            _pending.remove(s);
            _programs[s] = program;
            _told();
          }),
        );
      }
    }
    if (changed) _told();
  }

  void _stop() {
    _lines?.cancel();
    _lines = null;
    _channel?.close();
    _channel = null;
    _heard = false;
  }

  /// The client is gone. One turned away is tried again at the next list, the
  /// names kept as they are. One that never got on (a tmux before 3.2) is left
  /// for [_again]. One that did is replaced, at once the first time and after
  /// a growing wait where they keep going.
  void _ended() {
    final attached = _watched != null;
    _stop();
    if (_busy) return;
    if (!attached) {
      _holdFor(_again);
      return _lost();
    }
    if (_gone++ == 0) {
      unawaited(_watch());
      return;
    }
    final wait = Duration(seconds: 1 << math.min(_gone - 2, 6));
    _holdFor(wait < _again ? wait : _again);
  }

  void _holdFor(Duration wait) {
    _hold?.cancel();
    _hold = Timer(wait, () => unawaited(_watch()));
  }

  /// Nothing is heard: the names go back to `Terminal N`.
  void _lost() {
    if (_programs.isEmpty) return;
    _forgetPrograms();
    notifyListeners();
  }
}
