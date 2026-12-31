import 'package:flutter/widgets.dart';

import 'poll_round.dart';

/// A poll that asks every so often while the window is there to be seen. Hidden
/// or minimised it rests, unless its answer is wanted then too, and it asks
/// once when the window comes back. It asks in the rounds of [PollRound].
class ScreenPoll with WidgetsBindingObserver {
  ScreenPoll(
    Duration every,
    this._ask, {
    bool Function()? whileHidden,
    bool Function()? onScreen,
    bool ahead = false,
  }) {
    WidgetsBinding.instance.addObserver(this);
    _end = PollRound.every(
      every,
      (round) {
        if (!shown) {
          _missed = true;
          if (!(whileHidden?.call() ?? false)) return;
        }
        if (!(onScreen?.call() ?? true) && round.number % rarely != 0) return;
        _ask();
      },
      ahead: ahead,
      onScreen: onScreen,
    );
  }

  /// What is not on screen is asked in one round of this many.
  static const rarely = 6;

  final VoidCallback _ask;
  late final void Function() _end;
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
    _end();
    WidgetsBinding.instance.removeObserver(this);
  }
}
