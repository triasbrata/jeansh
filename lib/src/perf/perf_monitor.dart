import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:path_provider/path_provider.dart';

import '../session/isolate_transport.dart';
import '../session/session_manager.dart';
import 'perf_log.dart';
import 'process_usage.dart';

/// What was on screen, or was opened: a kind, never a name. [page] is anything
/// pushed over the tabs, a page or a dialog.
enum PerfKind {
  home,
  terminal,
  chat,
  git,
  diff,
  file,
  web,
  db,
  agent,
  transfers,
  settings,
  page,
}

/// What the app holds open: the only things of it the overlay and the log are
/// given, none of them text.
class PerfApp {
  const PerfApp({
    this.screen = PerfKind.home,
    this.tabs = const {},
    this.terminals = 0,
    this.ssh = 0,
  });

  final PerfKind screen;

  /// The open tabs, by kind.
  final Map<PerfKind, int> tabs;

  /// Terminal panes: a split tmux tab holds more than one.
  final int terminals;

  /// SSH connections that are up.
  final int ssh;

  int get tabCount => tabs.values.fold(0, (a, b) => a + b);
  int get agents => tabs[PerfKind.agent] ?? 0;
}

/// [PerfApp] of the windows [all], [focused] the one in front, [covered] when
/// something is pushed over its tabs.
PerfApp perfApp(
  Iterable<SessionManager> all, {
  required SessionManager focused,
  required bool covered,
}) {
  final tabs = <PerfKind, int>{};
  var terminals = 0;
  void count(PerfKind kind, int n) {
    if (n > 0) tabs[kind] = (tabs[kind] ?? 0) + n;
  }

  for (final window in all) {
    for (final session in window.sessions) {
      if (!session.filesOnly) {
        count(PerfKind.terminal, 1);
        final panes = session.tmux?.panes.length ?? 0;
        terminals += panes > 0 ? panes : 1;
      }
      count(PerfKind.file, session.openFiles.length);
      count(PerfKind.diff, session.diffs.length);
      count(PerfKind.web, session.webTabs.length);
      count(PerfKind.chat, session.chatOpen ? 1 : 0);
      count(PerfKind.git, session.gitOpen ? 1 : 0);
    }
    count(PerfKind.db, window.dbTabs.length);
    count(PerfKind.agent, window.agentTabs.length);
    for (final page in window.appPages) {
      count(PerfKind.values.byName(page.name), 1);
    }
  }
  final PerfKind screen;
  if (covered) {
    screen = PerfKind.page;
  } else if (focused.activePage != null) {
    screen = PerfKind.values.byName(focused.activePage!.name);
  } else if (focused.activeDb != null) {
    screen = PerfKind.db;
  } else if (focused.activeAgent != null) {
    screen = PerfKind.agent;
  } else if (focused.activeId == null) {
    screen = PerfKind.home;
  } else {
    screen = PerfKind.values.byName(focused.activeKind.name);
  }
  return PerfApp(
    screen: screen,
    tabs: tabs,
    terminals: terminals,
    ssh: IsolateTransport.liveConnections,
  );
}

/// Milliseconds over some frames.
typedef PerfTimes = ({double p50, double p99, double worst});

PerfTimes _times(List<double> values) {
  if (values.isEmpty) return (p50: 0, p99: 0, worst: 0);
  final sorted = [...values]..sort();
  double at(double share) => sorted[((sorted.length - 1) * share).round()];
  return (p50: at(0.5), p99: at(0.99), worst: sorted.last);
}

typedef _Frame = ({
  Duration at,
  double build,
  double raster,
  bool missed,
  bool own,
});

/// The frames, memory and processor of one reading: what the overlay shows and
/// a line of the log holds.
class PerfSnapshot {
  const PerfSnapshot({
    required this.frames,
    required this.build,
    required this.raster,
    required this.missed,
    required this.footprint,
    required this.peak,
    required this.dartHeap,
    required this.parts,
    required this.images,
    required this.cpu,
    required this.app,
  });

  /// Frames drawn, the overlay's own left out.
  final int frames;
  final PerfTimes build;
  final PerfTimes raster;

  /// Frames whose build or raster took longer than the screen gives one.
  final int missed;

  /// Bytes: see [ProcessUsage]. [images] is the decoded picture cache.
  final int footprint;
  final int peak;
  final int? dartHeap;
  final MemoryParts? parts;
  final int images;

  /// Percent of one core, over the time since the reading before.
  final double? cpu;
  final PerfApp app;

  Map<String, Object?> toJson() => {
    'screen': app.screen.name,
    'frames': frames,
    'build_ms': [_round(build.p50), _round(build.p99), _round(build.worst)],
    'raster_ms': [_round(raster.p50), _round(raster.p99), _round(raster.worst)],
    'missed': missed,
    'footprint_mb': _mb(footprint),
    'peak_mb': _mb(peak),
    'dart_mb': dartHeap == null ? null : _mb(dartHeap!),
    ..._partsJson(parts),
    'images_mb': _mb(images),
    'cpu_pct': cpu == null ? null : _round(cpu!),
    'tabs': app.tabCount,
    'terminals': app.terminals,
    'agents': app.agents,
    'ssh': app.ssh,
  };
}

int _mb(int bytes) => (bytes / (1024 * 1024)).round();

/// What kind the memory is, in a tick's line and a jump's.
Map<String, Object?> _partsJson(MemoryParts? parts) {
  final graphics = parts?.graphics;
  return {
    'iosurface_mb': parts == null ? null : _mb(parts.surfaces),
    'graphics_mb': graphics == null ? null : _mb(graphics),
    'malloc_mb': parts == null ? null : _mb(parts.malloc),
  };
}

double _round(double value) => (value * 10).round() / 10;

/// Reads the app once a second, writes a line every [lineEvery] readings, one
/// at once for a slow frame or a jump in memory, and tells the overlay.
///
/// **At rest it draws nothing.** It changes its value only while the app has
/// drawn frames of its own, once more to say there are none, and when memory
/// moved by [moved]: a frame scheduled by nothing but the overlay is left out
/// of the count (see [drawn]), unless it was slow. A slow one of its own is
/// logged and counted beside the app's, and is never a reason to draw again.
class PerfMonitor extends ValueNotifier<PerfSnapshot?> {
  PerfMonitor({
    required this.app,
    this.log,
    ProcessUsage Function({bool heap})? read,
    DateTime Function()? clock,
    Duration Function()? elapsed,
    double Function()? refreshRate,
  }) : _read = read ?? readProcessUsage,
       _clock = clock ?? DateTime.now,
       _elapsed = elapsed ?? _monotonic(),
       _refreshRate = refreshRate ?? _screenRate,
       super(null);

  final PerfApp Function() app;
  PerfLog? log;
  final ProcessUsage Function({bool heap}) _read;

  /// The time of day, for a line's stamp only: it can be set back.
  final DateTime Function() _clock;

  /// The time that only goes forward, which spans are measured by.
  final Duration Function() _elapsed;

  static Duration Function() _monotonic() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final double Function() _refreshRate;

  /// A frame this long, from its start to on screen, gets a line of its own.
  static const slow = Duration(milliseconds: 50);

  /// Whether a frame met something that is not the app's doing, the stall of
  /// taking a profile (#1307): it is neither counted nor logged.
  bool Function(int frame)? leftOut;

  /// Told of each frame counted: [heavy] took over two of the screen's frame
  /// times to build or raster.
  void Function({required bool heavy, required bool slow})? counted;

  /// A line of the log that is not a reading's: numbers and fixed words only.
  void note(String event, Map<String, Object?> fields) => _line(event, fields);

  /// Memory growing this much within [_jumpReadings] seconds gets one too.
  static const jump = 100 * 1024 * 1024;
  static const _jumpReadings = 10;

  /// The peak since the start growing this much between two readings does too,
  /// though the memory may be back down (#1327).
  static const peakJump = 50 * 1024 * 1024;

  /// Memory this far from what the overlay shows has it drawn again at rest.
  static const moved = 10 * 1024 * 1024;

  /// What the overlay's numbers are over, and what a line's are.
  static const window = Duration(seconds: 5);
  static const lineEvery = 10;

  final _frames = <_Frame>[];
  final _recent = <({int footprint, Set<PerfKind> opened})>[];
  final _own = <int>{};
  var _causing = false;
  var _readings = 0;
  var _peak = 0;
  int? _heap;
  MemoryParts? _parts;
  Map<PerfKind, int>? _tabs;
  ({Duration? cpu, Duration at})? _lastReading;
  ({Duration? cpu, Duration at})? _lastLine;
  Timer? _timer;
  var _disposed = false;

  static double _screenRate() {
    final rate = SchedulerBinding
        .instance
        .platformDispatcher
        .views
        .firstOrNull
        ?.display
        .refreshRate;
    return rate == null || rate <= 0 ? 60 : rate;
  }

  Future<void> start() async {
    SchedulerBinding.instance.addTimingsCallback(addTimings);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => sample());
    if (log != null) return;
    try {
      final support = await getApplicationSupportDirectory();
      log = PerfLog(Directory('${support.path}/perf'));
    } catch (_) {
      // No folder, no log; the overlay still counts.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (_timer != null) {
      _timer!.cancel();
      SchedulerBinding.instance.removeTimingsCallback(addTimings);
    }
    super.dispose();
  }

  /// The overlay says it is being built: where that frame is its own doing,
  /// it is not one of the app's.
  void drawn() {
    if (!_causing) return;
    _causing = false;
    _own.add(
      SchedulerBinding.instance.platformDispatcher.frameData.frameNumber,
    );
  }

  void addTimings(List<FrameTiming> timings) {
    if (_disposed) return;
    final budget = 1000 / _refreshRate();
    for (final timing in timings) {
      final total = timing.totalSpan;
      // The overlay's own frame is not the app's. A slow one is kept: the app
      // had its part in it.
      final own = _own.remove(timing.frameNumber);
      if (own && total <= slow) continue;
      if (leftOut?.call(timing.frameNumber) ?? false) continue;
      final build = timing.buildDuration.inMicroseconds / 1000;
      final raster = timing.rasterDuration.inMicroseconds / 1000;
      // A slow one was late however short its build and raster were.
      final missed = build > budget || raster > budget || total > slow;
      _frames.add((
        at: _elapsed(),
        build: build,
        raster: raster,
        missed: missed,
        own: own,
      ));
      counted?.call(
        heavy: build > 2 * budget || raster > 2 * budget,
        slow: total > slow,
      );
      if (total > slow) {
        _line('slow', {
          'screen': app().screen.name,
          'total_ms': _round(total.inMicroseconds / 1000),
          'build_ms': _round(build),
          'raster_ms': _round(raster),
        });
      }
    }
  }

  /// One reading, as the timer takes each second.
  void sample() {
    if (_disposed) return;
    final now = _elapsed();
    final open = app();
    final ofLine = _readings % lineEvery == 0;
    _readings++;
    final usage = _read(heap: ofLine);
    _heap = usage.dartHeap ?? _heap;
    _parts = usage.parts ?? _parts;
    _watchMemory(open, usage);
    _frames.removeWhere((f) => now - f.at > const Duration(seconds: lineEvery));
    if (ofLine) {
      // The first reading only starts the clock of the first line.
      if (_lastLine != null) {
        _line('tick', {
          'overlay': hasListeners,
          ..._snapshot(
            _frames,
            open,
            usage,
            _cpu(_lastLine, usage, now),
          ).toJson(),
        });
      }
      _lastLine = (cpu: usage.cpu, at: now);
    }
    final cpu = _cpu(_lastReading, usage, now);
    _lastReading = (cpu: usage.cpu, at: now);
    final recent = [
      for (final f in _frames)
        if (now - f.at < window) f,
    ];
    // Where only its own late frames are left, the app has drawn nothing: a
    // drawing for them would be the next frame, late as they were, and cause
    // another (#1391).
    if (recent.every((f) => f.own)) recent.clear();
    // At rest, and already saying so: drawn again only for memory that moved.
    final shown = value;
    if (recent.isEmpty &&
        shown != null &&
        shown.frames == 0 &&
        (usage.footprint - shown.footprint).abs() < moved &&
        usage.peak - shown.peak < moved) {
      return;
    }
    _causing = hasListeners && !SchedulerBinding.instance.hasScheduledFrame;
    value = _snapshot(recent, open, usage, cpu);
  }

  PerfSnapshot _snapshot(
    List<_Frame> frames,
    PerfApp open,
    ProcessUsage usage,
    double? cpu,
  ) => PerfSnapshot(
    frames: frames.length,
    build: _times([for (final f in frames) f.build]),
    raster: _times([for (final f in frames) f.raster]),
    missed: frames.where((f) => f.missed).length,
    footprint: usage.footprint,
    peak: usage.peak,
    dartHeap: _heap,
    parts: _parts,
    images: PaintingBinding.instance.imageCache.currentSizeBytes,
    cpu: cpu,
    app: open,
  );

  static double? _cpu(
    ({Duration? cpu, Duration at})? before,
    ProcessUsage usage,
    Duration now,
  ) {
    final from = before?.cpu;
    final to = usage.cpu;
    if (from == null || to == null) return null;
    final wall = (now - before!.at).inMicroseconds;
    return wall <= 0 ? null : 100 * (to - from).inMicroseconds / wall;
  }

  /// A line at once where memory grew by more than [jump] within the last
  /// readings, or the peak by [peakJump] since the last one, naming the kinds of
  /// tab opened meanwhile and what kind of memory is held now.
  void _watchMemory(PerfApp open, ProcessUsage usage) {
    final before = _tabs ?? open.tabs;
    _tabs = open.tabs;
    // A spike between two readings shows in the kernel's peak alone.
    final risen = _peak > 0 && usage.peak > _peak ? usage.peak - _peak : 0;
    final high = risen > 0 ? usage.peak : usage.footprint;
    _peak = usage.peak;
    _recent.add((
      footprint: usage.footprint,
      opened: {
        for (final kind in open.tabs.keys)
          if (open.tabs[kind]! > (before[kind] ?? 0)) kind,
      },
    ));
    if (_recent.length > _jumpReadings + 1) _recent.removeAt(0);
    final low = _recent.map((r) => r.footprint).reduce((a, b) => a < b ? a : b);
    if (high - low <= jump && risen < peakJump) return;
    // Not every reading walks the regions: this one is walked for its line.
    final parts = usage.parts ?? _read(heap: true).parts;
    _line('memory', {
      'screen': open.screen.name,
      'grew_mb': _mb(high - low),
      'opened': {for (final r in _recent) ...r.opened.map((k) => k.name)}
          .toList(),
      'footprint_mb': _mb(usage.footprint),
      'peak_mb': _mb(usage.peak),
      ..._partsJson(parts),
      'tabs': open.tabCount,
    });
    // Counted once: what follows is measured from here.
    _recent
      ..clear()
      ..add((footprint: usage.footprint, opened: const {}));
  }

  void _line(String event, Map<String, Object?> fields) {
    log?.add({
      't': _clock().toUtc().toIso8601String(),
      'event': event,
      ...fields,
    });
  }
}
