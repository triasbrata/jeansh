import 'package:flutter/material.dart';

import '../perf/perf.dart';
import '../perf/perf_monitor.dart';
import 'termul/tui_box.dart';
import 'termul/tui_text.dart';

/// [child] with the dev build's performance overlay in its bottom right
/// corner (#1306). Only the overlay's own box takes a click.
class PerfLayer extends StatelessWidget {
  const PerfLayer({super.key, required this.monitor, required this.child});

  final PerfMonitor monitor;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    children: [
      child,
      Positioned(
        right: 8,
        bottom: 8,
        width: 250,
        child: ValueListenableBuilder(
          valueListenable: perfOverlay,
          builder: (context, shown, _) => shown
              // Its own layer, so its numbers changing repaints it alone.
              ? RepaintBoundary(child: PerfPanel(monitor: monitor))
              : const SizedBox.shrink(),
        ),
      ),
    ],
  );
}

class PerfPanel extends StatelessWidget {
  const PerfPanel({super.key, required this.monitor});

  final PerfMonitor monitor;

  static String lines(PerfSnapshot? s) {
    if (s == null) return 'reading…';
    final j = s.toJson();
    String times(Object? list) => (list! as List).join(' / ');
    String known(Object? value) => value == null ? '–' : '$value';
    return '${s.frames} frames in 5 s, ${s.missed} missed\n'
        'ms     p50 / p99 / worst\n'
        'build  ${times(j['build_ms'])}\n'
        'raster ${times(j['raster_ms'])}\n'
        'memory ${j['footprint_mb']} MB, peak ${j['peak_mb']}\n'
        'dart ${known(j['dart_mb'])} MB, pictures ${j['images_mb']}\n'
        'cpu ${known(j['cpu_pct'])}%\n'
        'tabs ${j['tabs']}, terminals ${j['terminals']}\n'
        'agents ${j['agents']}, ssh ${j['ssh']}';
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: monitor,
    builder: (context, snapshot, _) {
      monitor.drawn();
      // A Material, for text to be drawn as text outside any page.
      return Material(
        type: MaterialType.transparency,
        child: TuiBox(
          title: 'perf',
          expanded: false,
          child: TuiText(lines(snapshot), size: 10, code: true),
        ),
      );
    },
  );
}
