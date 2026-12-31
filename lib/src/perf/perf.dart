/// The dev build's performance overlay and log (#1306).
///
/// Built in only with `--dart-define=WREN_PERF=true`, as Wren Preview and a
/// `flutter run` that asks for it are. Without it [perfBuild] is a constant
/// false, so a release compiles none of what hangs off it.
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

const wrenPerf = bool.fromEnvironment('WREN_PERF');

/// Stands in for the define in a test. A release never reads it.
@visibleForTesting
bool perfForTest = false;

bool get perfBuild => wrenPerf || (!kReleaseMode && perfForTest);

/// Whether the overlay is drawn: ⌘⌥P (Ctrl+Alt+P elsewhere) and Settings ›
/// Developer turn it. The log is written either way.
class PerfOverlaySetting extends ValueNotifier<bool> {
  PerfOverlaySetting() : super(true);

  static const _key = 'sshbox.perf.overlay';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    value = prefs.getBool(_key) ?? true;
  }

  Future<void> choose(bool shown) async {
    value = shown;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, shown);
  }
}

final perfOverlay = PerfOverlaySetting();
