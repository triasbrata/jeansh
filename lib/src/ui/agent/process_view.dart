import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_background.dart';
import '../../agent/agent_processes.dart';
import '../copy_on_select.dart';
import '../settings_page.dart' show terminalSettings;
import '../tui.dart';
import 'sub_agent_view.dart' show shortSpan;

/// The selected agent's processes, as the terminal dock shows them.
class DockProcesses {
  const DockProcesses({
    required this.agent,
    required this.list,
    required this.read,
    required this.cached,
    required this.onStop,
    required this.onDismiss,
  });

  /// The agent's name, over its processes.
  final String agent;
  final List<AgentProcess> list;

  /// The end of a process's output, read from the host; null where it cannot
  /// be.
  final Future<List<String>?> Function(AgentProcess process) read;

  /// What was last read of it, which an ended one keeps.
  final List<String> Function(String id) cached;

  final void Function(AgentProcess process) onStop;

  /// The × of an ended one.
  final void Function(AgentProcess process) onDismiss;
}

/// Green while it runs, red when it failed, grey otherwise.
Color processDot(TermulPalette p, BgStatus status) => switch (status) {
  BgStatus.running => p.green,
  BgStatus.failed => p.red,
  _ => p.muted,
};

/// A state in a word, for a tooltip and a screen reader.
String processState(BgStatus status) => switch (status) {
  BgStatus.running => 'Running',
  BgStatus.completed => 'Done',
  BgStatus.failed => 'Failed',
  BgStatus.stopped => 'Stopped',
  BgStatus.ended => 'Ended',
};

/// A process's mark wherever it is listed: a bolt in its state's colour,
/// filled while it runs and outlined once it ended.
class ProcessMark extends StatelessWidget {
  const ProcessMark(this.status, {super.key});
  final BgStatus status;

  @override
  Widget build(BuildContext context) => Icon(
    status == BgStatus.running ? Icons.bolt : Icons.bolt_outlined,
    size: 15,
    color: processDot(TermulThemeData.of(context).palette, status),
    semanticLabel: processState(status),
  );
}

/// `running · 41s`, ticking while it runs, with [after] behind it.
class ProcessOutcome extends StatefulWidget {
  const ProcessOutcome(this.process, {super.key, this.after = ''});
  final AgentProcess process;
  final String after;

  @override
  State<ProcessOutcome> createState() => _ProcessOutcomeState();
}

class _ProcessOutcomeState extends State<ProcessOutcome> {
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final process = widget.process;
    if (process.running) {
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _tick?.cancel();
      _tick = null;
    }
    return TuiText(
      '${process.outcome(DateTime.now(), shortSpan)}${widget.after}',
      key: const ValueKey('process-outcome'),
      size: 11,
      tone: process.status == BgStatus.failed
          ? TuiTextTone.red
          : TuiTextTone.muted,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// A process's output, read only: no cursor, nothing to type into.
class ProcessOutput extends StatefulWidget {
  const ProcessOutput({
    super.key,
    required this.process,
    required this.processes,
    required this.active,
    this.every = const Duration(seconds: 2),
  });

  final AgentProcess process;
  final DockProcesses processes;

  /// On screen: one that is not asks the host nothing.
  final bool active;
  final Duration every;

  @override
  State<ProcessOutput> createState() => _ProcessOutputState();
}

class _ProcessOutputState extends State<ProcessOutput> {
  Timer? _poll;
  bool _reading = false;

  /// How the last read went: null before the first.
  bool? _readWell;
  late List<String> _lines = widget.processes.cached(widget.process.id);
  final _scroll = _FollowsEnd();

  @override
  void initState() {
    super.initState();
    _follow(first: true);
  }

  @override
  void didUpdateWidget(ProcessOutput old) {
    super.didUpdateWidget(old);
    // Once more when it ends, for what it wrote last.
    final ended = old.process.running && !widget.process.running;
    _follow(first: ended || (!old.active && widget.active));
  }

  @override
  void dispose() {
    _poll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _follow({bool first = false}) {
    if (!widget.active) {
      _poll?.cancel();
      _poll = null;
      return;
    }
    if (widget.process.running) {
      _poll ??= Timer.periodic(widget.every, (_) => unawaited(_read()));
    } else {
      _poll?.cancel();
      _poll = null;
    }
    if (first) unawaited(_read());
  }

  Future<void> _read() async {
    if (_reading) return;
    _reading = true;
    final lines = await widget.processes.read(widget.process);
    _reading = false;
    if (!mounted) return;
    setState(() {
      _readWell = lines != null;
      if (lines != null) _lines = lines;
    });
  }

  @override
  Widget build(BuildContext context) {
    return CopyOnSelect(
      child: SelectionArea(
        // From the top, as a terminal does; [_FollowsEnd] keeps the end in
        // sight once there is more than the view holds.
        child: SingleChildScrollView(
          key: const ValueKey('process-output'),
          controller: _scroll,
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TuiText(
                '\$ ${widget.process.command}',
                key: const ValueKey('process-command'),
                size: 11,
                tone: TuiTextTone.muted,
              ),
              const SizedBox(height: 8),
              if (_lines.isEmpty)
                TuiText(
                  _readWell == null
                      ? 'Reading its output…'
                      : _readWell == false
                      ? 'Its output could not be read.'
                      : widget.process.running
                      ? 'Nothing printed yet. Some commands print only when '
                            'they end.'
                      : 'It printed nothing.',
                  size: 11,
                  tone: TuiTextTone.dim,
                )
              else
                Text(
                  _lines.join('\n'),
                  style: TextStyle(
                    fontFamily: terminalSettings.value.fontFamily,
                    fontFamilyFallback:
                        terminalSettings.value.fontFamilyFallback,
                    fontSize: 12,
                    color: TermulThemeData.of(context).palette.text,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A view that is at its end stays there as its content or its height
/// changes; one scrolled up stays where it is. Content shorter than the view
/// is at its end already, so it starts at the top.
class _FollowsEnd extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _EndPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _EndPosition extends ScrollPositionWithSingleContext {
  _EndPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // Told before the new sizes are taken: was the view at its end?
    final atEnd = !hasContentDimensions || pixels >= this.maxScrollExtent - .5;
    final settled = super.applyContentDimensions(
      minScrollExtent,
      maxScrollExtent,
    );
    if (!atEnd || pixels == maxScrollExtent) return settled;
    // Moved while the view is laid out, so no frame shows the old place.
    correctPixels(maxScrollExtent);
    return false;
  }
}
