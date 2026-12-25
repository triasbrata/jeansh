/// What Settings › Terminal says about a terminal that the session layer and
/// the pages both read.
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm2/xterm.dart' show TerminalCursorType;

import 'telemetry/app_log.dart';

/// The shape of the terminal's cursor. A program that asks for its own, as
/// vim does, still gets it.
class TerminalCursorSetting extends ValueNotifier<TerminalCursorType> {
  TerminalCursorSetting() : super(TerminalCursorType.block);

  static const _key = 'sshbox.terminal.cursor';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    value =
        TerminalCursorType.values.asNameMap()[prefs.getString(_key)] ??
        TerminalCursorType.block;
  }

  Future<void> choose(TerminalCursorType type) async {
    value = type;
    appLog.add('setting terminal cursor ${type.name}');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, type.name);
  }
}

final terminalCursor = TerminalCursorSetting();

/// How many lines a terminal keeps to scroll back to. A terminal keeps the
/// number it was made with, so a change reaches the ones opened after it.
class TerminalScrollbackSetting extends ValueNotifier<int> {
  TerminalScrollbackSetting() : super(standard);

  static const standard = 10000;
  static const choices = [1000, 5000, standard, 50000, 100000];
  static const _key = 'sshbox.terminal.scrollback';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getInt(_key);
    value = choices.contains(saved) ? saved! : standard;
  }

  Future<void> choose(int lines) async {
    value = lines;
    appLog.add('setting terminal scrollback $lines');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_key, lines);
  }
}

final terminalScrollback = TerminalScrollbackSetting();

/// Whether a font's ligatures are drawn: `->` and `!=` as single glyphs.
class TerminalLigaturesSetting extends ValueNotifier<bool> {
  TerminalLigaturesSetting() : super(false);

  static const _key = 'sshbox.terminal.ligatures';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    value = prefs.getBool(_key) ?? false;
  }

  Future<void> choose(bool on) async {
    value = on;
    appLog.add('setting terminal ligatures $on');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, on);
  }
}

final terminalLigatures = TerminalLigaturesSetting();
