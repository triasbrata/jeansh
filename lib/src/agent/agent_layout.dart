import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How big the project's terminal is.
enum AgentTerminalSize {
  /// One bar.
  folded,

  /// [AgentLayoutSetting.terminalHeight] high.
  normal,

  /// Nearly all the conversation's area.
  maximized,
}

/// How this device lays out an agent's terminal: a local preference.
class AgentLayoutSetting extends ChangeNotifier {
  /// Narrower than this a phone's agent screen is D10p's.
  static const double narrowBelow = 600;

  Future<void> _put(Future<void> Function(SharedPreferences p) w) async {
    try {
      await w(await SharedPreferences.getInstance());
    } catch (_) {}
  }

  static const _termKey = 'sshbox.agent.terminal.size';
  static const _termHeightKey = 'sshbox.agent.terminal.height';
  static const minTerminalHeight = 100.0;
  static const maxTerminalHeight = 600.0;
  static const _termColumnKey = 'sshbox.agent.terminal.column';

  /// The column of terminals: icons alone at [terminalColumnIcons], else wide
  /// enough to name them.
  static const terminalColumnIcons = 44.0;
  static const minTerminalColumn = 100.0;
  static const maxTerminalColumn = 320.0;
  static const defaultTerminalColumn = 180.0;

  AgentTerminalSize _terminal = AgentTerminalSize.normal;
  AgentTerminalSize get terminal => _terminal;
  double _terminalHeight = 190;
  double get terminalHeight => _terminalHeight;

  double _terminalColumn = defaultTerminalColumn;
  double get terminalColumn => _terminalColumn;

  /// Whether the user has picked a size: until then a phone has it folded.
  bool _terminalChosen = false;
  bool get terminalChosen => _terminalChosen;

  Future<void> setTerminal(AgentTerminalSize s) async {
    _terminal = s;
    _terminalChosen = true;
    notifyListeners();
    await _put((p) => p.setString(_termKey, s.name));
  }

  void dragTerminalHeight(double h) {
    _terminalHeight = h.clamp(minTerminalHeight, maxTerminalHeight);
    notifyListeners();
  }

  Future<void> saveTerminalHeight() =>
      _put((p) => p.setDouble(_termHeightKey, _terminalHeight));

  /// Narrower than [minTerminalColumn] there is no room for names: icons.
  static double _column(double w) => w < minTerminalColumn
      ? terminalColumnIcons
      : w.clamp(minTerminalColumn, maxTerminalColumn);

  void dragTerminalColumn(double w) {
    _terminalColumn = _column(w);
    notifyListeners();
  }

  Future<void> saveTerminalColumn() =>
      _put((p) => p.setDouble(_termColumnKey, _terminalColumn));

  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final term = prefs.getString(_termKey);
      _terminalChosen = term != null;
      _terminal =
          AgentTerminalSize.values.where((t) => t.name == term).firstOrNull ??
          AgentTerminalSize.normal;
      _terminalHeight = (prefs.getDouble(_termHeightKey) ?? 190).clamp(
        minTerminalHeight,
        maxTerminalHeight,
      );
      _terminalColumn = _column(
        prefs.getDouble(_termColumnKey) ?? defaultTerminalColumn,
      );
      notifyListeners();
    } catch (_) {
      // Defaults stand.
    }
  }

  @visibleForTesting
  void reset() {
    _terminal = AgentTerminalSize.normal;
    _terminalHeight = 190;
    _terminalColumn = defaultTerminalColumn;
    _terminalChosen = false;
    _loaded = false;
  }
}

final agentLayout = AgentLayoutSetting();
