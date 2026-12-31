/// "Save the last minute" of a profile build (#1307): the Dart samples the VM
/// still holds, to a Pyroscope on this machine, when asked or once something
/// was slow. It hangs off the dev build's overlay (#1306); [startProfiling]
/// answers null in a build with nowhere to push.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../perf/perf_monitor.dart';
import '../update/updater.dart' show buildVersion;
import 'pyroscope_take.dart';
import 'slow_take.dart';

export 'pyroscope_take.dart' show Asked, Take, pyroscopeTarget;

typedef TakeProfile = Future<Take> Function({
  required Uri target,
  required String version,
  required String screen,
  required Asked asked,
  VoidCallback? fetched,
});

/// Stands in for the build's target, and for the VM, in a test.
@visibleForTesting
({Uri target, TakeProfile take})? profilingForTest;

bool get canProfile =>
    pyroscopeTarget() != null || (!kReleaseMode && profilingForTest != null);

Profiling? startProfiling(
  PerfMonitor monitor, {
  required void Function(Take, Asked) taken,
}) {
  if (!canProfile) return null;
  final test = kReleaseMode ? null : profilingForTest;
  return Profiling(
    monitor,
    test?.target ?? pyroscopeTarget()!,
    taken,
    take: test?.take ?? takeProfile,
  );
}

class Profiling {
  Profiling(
    this._monitor,
    this._target,
    this._taken, {
    TakeProfile take = takeProfile,
    DateTime Function() now = DateTime.now,
    int Function()? frameNumber,
  }) : _takeProfile = take,
       _frame = frameNumber ?? _current {
    _policy = SlowTake(
      ({required byHand}) => _take(byHand ? Asked.hand : Asked.slow),
      now: now,
    );
    _monitor
      ..leftOut = stalled
      ..counted = _policy.frame;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
    HardwareKeyboard.instance.addHandler(_key);
  }

  final PerfMonitor _monitor;
  final Uri _target;
  final void Function(Take, Asked) _taken;
  final TakeProfile _takeProfile;
  late final SlowTake _policy;

  // The frames the last take's stall touched.
  int? _from, _until;

  /// The number of the frame in the making, or of the last one made.
  final int Function() _frame;

  static int _current() =>
      SchedulerBinding.instance.platformDispatcher.frameData.frameNumber;

  /// Whether a frame met the stall of taking a profile. By its number: the one
  /// in the making when the VM was asked, to the first after it answered.
  bool stalled(int frame) {
    final from = _from, until = _until;
    return from != null && frame >= from && (until == null || frame <= until);
  }

  /// The key and the overlay's button.
  Future<void> saveLastMinute() => _policy.byHand();

  Future<void> _take(Asked asked) async {
    final screen = _monitor.app().screen.name;
    _from = _frame();
    _until = null;
    final take = await _takeProfile(
      target: _target,
      version: buildVersion,
      screen: screen,
      asked: asked,
      fetched: () => _until = _frame() + 1,
    );
    _until ??= _frame() + 1;
    _monitor.note('profile', {
      'screen': screen,
      'asked': asked.name,
      'samples': take.samples,
      'ok': take.error == null,
    });
    _taken(take, asked);
  }

  void _pointer(PointerEvent event) => _policy.input();

  bool _key(KeyEvent event) {
    _policy.input();
    return false;
  }

  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointer);
    HardwareKeyboard.instance.removeHandler(_key);
    _monitor
      ..leftOut = null
      ..counted = null;
    _policy.dispose();
  }
}
