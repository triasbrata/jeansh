import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_idle.dart' show nextInWords;
import '../../agent/agent_schedules.dart';
import '../../agent/message_time.dart';
import '../tui.dart';

/// The selected agent's schedules, as the terminal dock shows them.
class DockSchedules {
  const DockSchedules({
    required this.jobs,
    required this.history,
    required this.cancelling,
    required this.onCancel,
    required this.onRun,
  });

  /// The ones that will run again, soonest first.
  final List<ScheduleJob> jobs;

  /// The runs made, newest first.
  final List<ScheduleRun> history;

  final bool Function(String id) cancelling;
  final void Function(String id) onCancel;

  /// Takes the conversation to the turn [ScheduleRun] began.
  final void Function(ScheduleRun run) onRun;
}

/// `every 15 min · next in 4 min`.
String scheduleLine(ScheduleJob job, DateTime now) {
  final how = job.human.isNotEmpty
      ? job.human[0].toLowerCase() + job.human.substring(1)
      : job.pattern.isNotEmpty
      ? job.pattern
      : 'once';
  final left = job.untilNext(now);
  return [how, if (left != null) nextInWords(left)].join(' · ');
}

/// `14:05`, with the day before it when it is not today.
String runTime(DateTime at, DateTime now) {
  final t = at.toLocal();
  String two(int n) => '$n'.padLeft(2, '0');
  final time = '${two(t.hour)}:${two(t.minute)}';
  return dayOf(at) == dayOf(now) ? time : '${dayLabel(at, now)} $time';
}

class SchedulesView extends StatefulWidget {
  const SchedulesView({
    super.key,
    required this.schedules,
    this.embedded = false,
  });

  final DockSchedules schedules;

  /// Inside a scroll of someone else's, as at the end of a phone's Agent tab.
  final bool embedded;

  @override
  State<SchedulesView> createState() => _SchedulesViewState();
}

class _SchedulesViewState extends State<SchedulesView> {
  // The countdowns move on by themselves.
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final all = widget.schedules;
    final now = DateTime.now();
    return ListView(
      key: const ValueKey('schedules-view'),
      shrinkWrap: widget.embedded,
      physics: widget.embedded ? const NeverScrollableScrollPhysics() : null,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      children: [
        for (final job in all.jobs)
          Container(
            key: ValueKey('schedule-${job.id}'),
            padding: const EdgeInsets.symmetric(vertical: 6),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: p.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TuiText(
                        job.prompt.replaceAll('\n', ' '),
                        size: 12,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      TuiText(
                        scheduleLine(job, now),
                        size: 11,
                        tone: TuiTextTone.muted,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (all.cancelling(job.id))
                  const TuiText(
                    'Cancelling…',
                    size: 11,
                    tone: TuiTextTone.muted,
                  )
                else
                  TuiButton(
                    key: ValueKey('schedule-cancel-${job.id}'),
                    label: 'Ask agent to cancel',
                    variant: TuiButtonVariant.secondary,
                    logName: 'Agent cancel schedule',
                    onPressed: () => all.onCancel(job.id),
                  ),
              ],
            ),
          ),
        const Padding(
          padding: EdgeInsets.only(top: 12, bottom: 4),
          child: TuiText('RUN HISTORY', size: 11, tone: TuiTextTone.muted),
        ),
        if (all.history.isEmpty)
          const TuiText('Nothing yet.', size: 11, tone: TuiTextTone.dim),
        for (final (i, run) in all.history.indexed)
          InkWell(
            key: ValueKey('schedule-run-$i'),
            onTap: () => all.onRun(run),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  TuiText(runTime(run.at, now), size: 11),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TuiText(
                      run.result,
                      size: 11,
                      tone: run.failed ? TuiTextTone.red : TuiTextTone.muted,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
