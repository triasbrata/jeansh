import 'dart:async';

import 'package:flutter/widgets.dart';

/// A poll that asks every so often while the window is there to be seen. Hidden
/// or minimised it rests, unless its answer is wanted then too, and it asks
/// once when the window comes back.
class ScreenPoll with WidgetsBindingObserver {
  ScreenPoll(Duration every, this._ask, {bool Function()? whileHidden}) {
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(every, (_) {
      if (!shown) {
        _missed = true;
        if (!(whileHidden?.call() ?? false)) return;
      }
      _ask();
    });
  }

  final VoidCallback _ask;
  late final Timer _timer;
  bool _missed = false;

  /// Whether the window is neither hidden nor minimised: one that only lost
  /// the focus is still looked at.
  static bool get shown {
    final state = WidgetsBinding.instance.lifecycleState;
    return state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_missed || !shown) return;
    _missed = false;
    _ask();
  }

  void cancel() {
    _timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
  }
}
