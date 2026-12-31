/// When a profile is taken without being asked for (#1307): the last minute
/// had something slow in it, the app has been at rest for a few seconds (the
/// stall of taking it then goes unseen), and the last one is long enough ago.
library;

import 'dart:async';

class SlowTake {
  SlowTake(
    this.take, {
    this.window = const Duration(seconds: 60),
    this.rest = const Duration(seconds: 3),
    this.apart = const Duration(minutes: 5),
    this.heavyFrames = 20,
    this.now = DateTime.now,
  });

  final DateTime Function() now;

  /// Takes the profile. Frames and input during it are not looked at.
  final Future<void> Function({required bool byHand}) take;

  /// How far back the VM's samples go.
  final Duration window;
  final Duration rest, apart;

  /// This many heavy frames within [window] count as slow.
  final int heavyFrames;

  DateTime? _slow, _busy, _taken;
  final _heavy = <DateTime>[];
  Timer? _waiting;
  bool _taking = false;

  bool get taking => _taking;

  /// Something was slow: the overlay's log has a line for it.
  void sawSlow() {
    if (_taking) return;
    _slow = now();
    _wait();
  }

  void input() {
    _busy = now();
  }

  /// Every frame the app drew. [heavy] took more than two of the screen's
  /// frame times, [slow] has a line of its own: either is the app at work. Any
  /// other, such as a blinking caret's, is rest.
  void frame({bool heavy = false, bool slow = false}) {
    if (!heavy && !slow) return;
    input();
    if (_taking) return;
    if (slow) return sawSlow();
    final at = now();
    _heavy
      ..add(at)
      ..removeWhere((t) => at.difference(t) > window);
    if (_heavy.length >= heavyFrames) sawSlow();
  }

  /// Asked for by hand: at once, whatever the rules say.
  Future<void> byHand() => _take(byHand: true);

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
    unawaited(_take(byHand: false));
  }

  Future<void> _take({required bool byHand}) async {
    if (_taking) return;
    _taking = true;
    _taken = now();
    _drop();
    try {
      await take(byHand: byHand);
    } finally {
      _taking = false;
    }
  }

  void _drop() {
    _slow = null;
    _heavy.clear();
    _waiting?.cancel();
    _waiting = null;
  }

  void dispose() => _drop();
}
