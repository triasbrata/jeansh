/// When a profile is taken without being asked for (#1307): the last minute
/// had something slow in it, the app has been at rest for a few seconds (the
/// stall of taking it then goes unseen), and the last one is long enough ago.
library;

import 'dart:async';
import 'dart:ui' show FrameTiming;

class SlowTake {
  SlowTake(
    this.take, {
    this.window = const Duration(seconds: 60),
    this.rest = const Duration(seconds: 3),
    this.apart = const Duration(minutes: 5),
    this.budget = const Duration(microseconds: 16700),
    this.missedFrames = 20,
    this.now = DateTime.now,
  });

  final DateTime Function() now;

  /// Takes the profile. Frames and input during it are not looked at.
  final Future<void> Function() take;

  /// How far back the VM's samples go.
  final Duration window;
  final Duration rest, apart, budget;

  /// This many frames over [budget] within [window] count as slow.
  final int missedFrames;

  DateTime? _slow, _busy, _taken;
  final _missed = <DateTime>[];
  Timer? _waiting;
  bool _taking = false;

  bool get taking => _taking;

  /// The overlay's log saw something slow.
  void slow() {
    if (_taking) return;
    _slow = now();
    _wait();
  }

  void input() {
    _busy = now();
  }

  /// Every frame drawn: it is not rest, and a slow one counts.
  void frame(FrameTiming timing) =>
      frameTook(timing.buildDuration, timing.rasterDuration);

  void frameTook(Duration build, Duration raster) {
    input();
    if (_taking || (build <= budget && raster <= budget)) return;
    final at = now();
    _missed
      ..add(at)
      ..removeWhere((t) => at.difference(t) > window);
    if (_missed.length >= missedFrames) slow();
  }

  /// Asked for by hand: at once, whatever the rules say.
  Future<void> byHand() => _take();

  // A timer only while there is something slow to take.
  void _wait() {
    _waiting ??= Timer.periodic(const Duration(seconds: 1), (_) => _look());
  }

  void _look() {
    final at = now();
    final slow = _slow;
    // The samples of the slow moment are (all but) gone: nothing left to take.
    if (slow == null || at.difference(slow) >= window - rest) {
      _drop();
      return;
    }
    if (_taking) return;
    if (_taken != null && at.difference(_taken!) < apart) return;
    if (_busy != null && at.difference(_busy!) < rest) return;
    unawaited(_take());
  }

  Future<void> _take() async {
    if (_taking) return;
    _taking = true;
    _taken = now();
    _drop();
    try {
      await take();
    } finally {
      _taking = false;
    }
  }

  void _drop() {
    _slow = null;
    _missed.clear();
    _waiting?.cancel();
    _waiting = null;
  }

  void dispose() => _drop();
}
