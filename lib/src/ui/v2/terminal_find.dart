import 'package:flutter/foundation.dart';
import 'package:xterm2/xterm.dart';

/// One match of a find query inside a terminal's buffer: [line] is the
/// absolute line index in [Buffer.lines], and `[start, end)` are column
/// indices within that line's text.
typedef TerminalFindMatch = ({int line, int start, int end});

/// Searches a [Terminal]'s buffer (scrollback + active screen) for a text
/// query and tracks the active match index for next/previous navigation.
class TerminalFinder extends ChangeNotifier {
  Terminal? _terminal;
  String _query = '';
  List<TerminalFindMatch> _matches = const [];
  int _index = -1;

  String get query => _query;
  List<TerminalFindMatch> get matches => _matches;
  int get index => _index;

  TerminalFindMatch? get current =>
      _index >= 0 && _index < _matches.length ? _matches[_index] : null;

  /// Human-readable count label for the find bar (`1/3`, `0/0`, or empty when
  /// the query is empty).
  String get countLabel {
    if (_query.isEmpty) return '';
    if (_matches.isEmpty) return 'No matches';
    return '${_index + 1}/${_matches.length}';
  }

  /// Sets the [terminal] to search and re-runs the current query if it
  /// changed.
  void attach(Terminal? terminal) {
    if (identical(_terminal, terminal)) return;
    _terminal = terminal;
    _run();
  }

  /// Searches [terminal] for [query] (case-insensitive substring search).
  void search(String query, {Terminal? terminal}) {
    if (terminal != null) _terminal = terminal;
    _query = query;
    _run();
  }

  /// Clears the query and matches.
  void clear() {
    if (_query.isEmpty && _matches.isEmpty && _index == -1) return;
    _query = '';
    _matches = const [];
    _index = -1;
    notifyListeners();
  }

  /// Moves to the next match, wrapping around to the first.
  TerminalFindMatch? next() {
    if (_matches.isEmpty) return null;
    _index = (_index + 1) % _matches.length;
    notifyListeners();
    return current;
  }

  /// Moves to the previous match, wrapping around to the last.
  TerminalFindMatch? previous() {
    if (_matches.isEmpty) return null;
    _index = (_index - 1 + _matches.length) % _matches.length;
    notifyListeners();
    return current;
  }

  void _run() {
    final terminal = _terminal;
    if (terminal == null || _query.isEmpty) {
      _matches = const [];
      _index = -1;
      notifyListeners();
      return;
    }

    final needle = _query.toLowerCase();
    final buffer = terminal.buffer;
    final found = <TerminalFindMatch>[];
    final lineCount = buffer.lines.length;

    for (var y = 0; y < lineCount; y++) {
      final text = buffer.lines[y].getText().toLowerCase();
      if (text.isEmpty) continue;
      var from = 0;
      while (from <= text.length - needle.length) {
        final at = text.indexOf(needle, from);
        if (at < 0) break;
        found.add((line: y, start: at, end: at + needle.length));
        from = at + needle.length;
      }
    }

    _matches = found;
    _index = found.isEmpty ? -1 : 0;
    notifyListeners();
  }
}
