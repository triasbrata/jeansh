import 'package:flutter/material.dart';

import '../perf/perf.dart';
import '../perf/perf_monitor.dart';
import 'termul/tui_box.dart';
import 'termul/tui_button.dart';
import 'termul/tui_text.dart';

/// [child] with the dev build's performance overlay in its top right corner,
/// under the bar (#1306). Its numbers take no click: what is under them does.
class PerfLayer extends StatelessWidget {
  const PerfLayer({
    super.key,
    required this.monitor,
    required this.child,
    this.onSave,
  });

  final PerfMonitor monitor;
  final Widget child;

  /// "Save the last minute", in a build that can take a profile (#1307).
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    children: [
      child,
      Positioned(
        right: 8,
        // Clear of the tab strip and a page's own head row. The bottom is
        // where the message box's Send and the terminal dock are.
        top: MediaQuery.paddingOf(context).top + 88,
        width: 250,
        child: ValueListenableBuilder(
          valueListenable: perfOverlay,
          builder: (context, shown, _) => shown
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    IgnorePointer(
                      // Its own layer, so its numbers changing repaints it
                      // alone.
                      child: RepaintBoundary(
                        child: PerfPanel(monitor: monitor),
                      ),
                    ),
                    if (onSave != null)
                      Material(
                        type: MaterialType.transparency,
                        child: TuiButton(
                          label: 'Save the last minute',
                          logName: 'perf.save',
                          size: TuiButtonSize.small,
                          variant: TuiButtonVariant.secondary,
                          onPressed: onSave,
                        ),
                      ),
                  ],
                )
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
