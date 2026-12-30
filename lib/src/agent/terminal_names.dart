import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../session/terminal_session.dart' show CommandChannel;
import '../session/tmux.dart' show TmuxSession;
import 'agent_cli.dart' show agentQuote;
import 'agent_terminals.dart' show terminalTitles;

/// Opens a command on the host with no pty, for a tmux control client.
typedef TerminalOpen = Future<CommandChannel> Function(String command);

/// A control client that only listens: it sizes no window (`ignore-size`), is
/// sent no pane's output (`no-output`) and leaves the session's variables as
/// they are (`-E`). It sets no option of tmux's. All three want tmux 3.2.
String terminalWatchCommand(String session) =>
    "sh -c '${TmuxSession.findTmux}"
    r'exec "$t" -u -C attach-session -E -f ignore-size,no-output -t "=$1" 2>&1'
    "' sh ${agentQuote(session)}";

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
  String _watched = '';
  bool _opening = false;
  bool _heard = false;
  Timer? _hold;

  /// What [session] is called; null where the host never listed it.
  String? nameOf(String session) {
    final title = _titles[session];
    if (title == null) return null;
    if (title.isNotEmpty) return title;
    return auto(session) ?? 'Terminal ${session.split('_').last}';
  }

  /// The name its program gives [session], numbered; null while not known.
  String? auto(String session) {
    final mark = _marks[session];
    if (mark == null || !_programs.containsKey(session)) return null;
    final (name, number) = mark;
    return number == 1 ? name : '$name $number';
  }

  /// Whether what runs in [session] is known, so a blank name shows it.
  bool knows(String session) => _programs.containsKey(session);

  /// [owner] read the host's terminals: [out] answers `terminalListCommand`.
  /// With [open], a client is kept to hear what runs in them.
  void listed(Object owner, String out, TerminalOpen? open) {
    final titles = terminalTitles(out);
    // One more terminal is one more reason to try again.
    if (titles.keys.any((s) => !_titles.containsKey(s))) _hold?.cancel();
    final changed = !mapEquals(titles, _titles);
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
  /// number of that program's name, and keeps the ones given.
  void _number() {
    String workspace(String session) => session.split('_')[1];
    final sessions = [..._titles.keys]..sort();
    for (final s in sessions) {
      final program = _programs[s];
      if (_titles[s]!.isNotEmpty ||
          (program != null && _marks[s]?.$1 != program)) {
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
      while (taken.contains(n)) {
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
    if (_channel != null || _opening || _lists.isEmpty) return;
    if (_hold?.isActive ?? false) return;
    // Not the one just left, which is likely the one just closed.
    final sessions = _titles.keys.toList()..sort();
    final session =
        sessions.where((s) => s != _watched).firstOrNull ??
        sessions.firstOrNull;
    if (session == null) return;
    _opening = true;
    CommandChannel? channel;
    try {
      channel = await (open ?? _lists.values.last)(
        terminalWatchCommand(session),
      );
    } catch (_) {
      // Not connected: the next list tries again.
    }
    _opening = false;
    if (channel == null) return _lost();
    if (_lists.isEmpty) return channel.close();
    _channel = channel;
    _watched = session;
    _heard = false;
    _lines = channel.output
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_line, onError: (Object _) => _ended(), onDone: _ended);
  }

  void _line(String line) {
    if (line.startsWith('%session-changed ')) {
      // Where tmux moves a client on as its session ends, it may be one of the
      // person's own: leave it.
      if (line.split(' ').skip(2).join(' ') != _watched) return _ended();
      _channel?.write(utf8.encode(terminalWatchSubscribe));
      return;
    }
    if (!line.startsWith('%subscription-changed jeansh-names ')) return;
    final value = line.indexOf(' : ');
    if (value < 0) return;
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
  }

  /// The client is gone. One that had been heard is replaced at once, on
  /// another terminal; one that never was is left for [_again].
  void _ended() {
    final heard = _heard;
    _stop();
    if (heard) {
      _heard = false;
      unawaited(_watch());
    } else {
      _hold?.cancel();
      _hold = Timer(_again, () => unawaited(_watch()));
      _lost();
    }
  }

  /// Nothing is heard: the names go back to `Terminal N`.
  void _lost() {
    if (_programs.isEmpty) return;
    _forgetPrograms();
    notifyListeners();
  }
}
