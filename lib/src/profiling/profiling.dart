/// Profiles of the Dart side of a profile build, taken on demand (#1307):
/// [Profiling.start] does nothing in any other build.
library;

import 'dart:async';
import 'dart:developer';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'pyroscope_take.dart';
import 'slow_take.dart';

export 'pyroscope_take.dart' show Asked, ScreenKind, Take, pyroscopeTarget;

class Profiling {
  Profiling._(this._target, this._version, this._screen) {
    _policy = SlowTake(() => _take(Asked.slow));
    SchedulerBinding.instance.addTimingsCallback(_frames);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
    HardwareKeyboard.instance.addHandler(_key);
  }

  /// Null unless this build has somewhere to push to.
  static Profiling? current;

  static void start({
    required String version,
    required ScreenKind Function() screen,
    void Function(Take)? taken,
  }) {
    final target = pyroscopeTarget();
    if (target == null || current != null) return;
    current = Profiling._(target, version, screen).._taken = taken;
  }

  final Uri _target;
  final String _version;
  final ScreenKind Function() _screen;
  void Function(Take)? _taken;
  late final SlowTake _policy;

  // On the frames' own clock (Timeline.now), in microseconds.
  int _stallFrom = 0, _stallUntil = 0;

  /// Whether a frame that began at [micros] (its [FramePhase.vsyncStart]) met
  /// the stall of taking a profile: a log of slow frames leaves it out.
  bool stalled(int micros) =>
      _stallFrom != 0 &&
      micros >= _stallFrom - 100000 &&
      (_stallUntil == 0 || micros <= _stallUntil + 100000);

  /// The overlay's log saw something slow.
  void slow() => _policy.slow();

  /// "Save the last minute": a key and a button.
  Future<void> saveLastMinute() => _policy.byHand();

  Future<void> _take(Asked asked) async {
    _stallFrom = Timeline.now;
    _stallUntil = 0;
    final take = await takeProfile(
      target: _target,
      version: _version,
      screen: _screen(),
      asked: asked,
      fetched: () => _stallUntil = Timeline.now,
    );
    if (_stallUntil == 0) _stallUntil = Timeline.now;
    _taken?.call(take);
  }

  void _frames(List<FrameTiming> timings) {
    for (final t in timings) {
      if (stalled(t.timestampInMicroseconds(FramePhase.vsyncStart))) {
        _policy.input();
      } else {
        _policy.frame(t);
      }
    }
  }

  void _pointer(PointerEvent event) => _policy.input();

  bool _key(KeyEvent event) {
    _policy.input();
    return false;
  }
}
