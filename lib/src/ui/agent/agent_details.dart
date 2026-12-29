/// D10p: what a phone has in place of the desktop's right panel and dock. The
/// Details sheet, and the two read-only screens it opens.
library;

import 'package:flutter/material.dart';

import '../../agent/agent_chat.dart';
import '../../agent/agent_processes.dart';
import '../tui.dart';
import 'process_view.dart';
import 'schedules_view.dart';
import 'sub_agent_view.dart';

/// One sheet, scrolled as a whole: [working] (files, sub-agents, sessions,
/// Git changes),
/// then what runs in the background and what is scheduled, where there is any.
class AgentDetails extends StatelessWidget {
  const AgentDetails({
    super.key,
    required this.working,
    this.processes,
    this.schedules,
    required this.onProcess,
  });

  final Widget working;
  final DockProcesses? processes;
  final DockSchedules? schedules;
  final void Function(AgentProcess process) onProcess;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final running = processes?.list ?? const <AgentProcess>[];
    final planned = schedules;
    Widget title(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 6),
      child: TuiText(text, size: 11, tone: TuiTextTone.muted),
    );
    return ListView(
      key: const ValueKey('agent-details'),
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        working,
        if (running.isNotEmpty) ...[
          title('BACKGROUND'),
          for (final process in running)
            InkWell(
              key: ValueKey('details-process-${process.id}'),
              onTap: () => onProcess(process),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                  child: Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: processDot(p, process.status),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TuiText(
                          process.command,
                          size: 12,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      ProcessOutcome(process),
                    ],
                  ),
                ),
              ),
            ),
        ],
        if (planned != null &&
            (planned.jobs.isNotEmpty || planned.history.isNotEmpty)) ...[
          title('SCHEDULES'),
          SchedulesView(schedules: planned, embedded: true),
        ],
      ],
    );
  }
}

/// A screen of its own over the conversation: back, what it is, a line under
/// it and [body]. Nothing on it takes the keyboard.
class _ReadOnlyScreen extends StatelessWidget {
  const _ReadOnlyScreen({
    required this.title,
    this.line,
    required this.body,
    this.bottom,
  });

  final String title;
  final Widget? line;
  final Widget body;
  final Widget? bottom;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              color: p.sidebar,
              padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    icon: const Icon(Icons.arrow_back, size: 18),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TuiText(
                          title,
                          size: 13,
                          bold: true,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        ?line,
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: p.border),
            Expanded(child: body),
            if (bottom case final bar?)
              Padding(padding: const EdgeInsets.all(12), child: bar),
          ],
        ),
      ),
    );
  }
}

/// A background process's output, full screen: `running · 41s · backend`, no
/// keyboard or cursor, and Stop process at the bottom.
class ProcessScreen extends StatefulWidget {
  const ProcessScreen({
    super.key,
    required this.id,
    required this.listenable,
    required this.processes,
  });

  final String id;

  /// Told when the agent's processes may have changed.
  final Listenable listenable;
  final DockProcesses? Function() processes;

  @override
  State<ProcessScreen> createState() => _ProcessScreenState();
}

class _ProcessScreenState extends State<ProcessScreen> {
  // Kept for one that is no longer listed.
  AgentProcess? _process;
  DockProcesses? _all;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.listenable,
    builder: (context, _) {
      _all = widget.processes() ?? _all;
      _process =
          _all?.list.where((p) => p.id == widget.id).firstOrNull ?? _process;
      final process = _process;
      final all = _all;
      if (process == null || all == null) {
        return const _ReadOnlyScreen(
          title: 'Process',
          body: Center(
            child: TuiText('This process is gone.', tone: TuiTextTone.muted),
          ),
        );
      }
      return _ReadOnlyScreen(
        title: process.command,
        line: ProcessOutcome(process, after: ' · ${all.agent}'),
        body: ProcessOutput(process: process, processes: all, active: true),
        bottom: process.running
            ? TuiButton(
                key: const ValueKey('process-stop'),
                label: process.stopping ? 'Stopping…' : 'Stop process',
                logName: 'Agent stop process',
                onPressed: process.stopping ? null : () => all.onStop(process),
              )
            : null,
      );
    },
  );
}

/// A sub-agent's conversation, full screen and with no composer:
/// `backend › Explore`.
class SubAgentScreen extends StatelessWidget {
  const SubAgentScreen({
    super.key,
    required this.agent,
    required this.chat,
    required this.id,
    required this.onTapLink,
  });

  final String agent;
  final AgentChat chat;
  final String id;
  final void Function(String text, String? href, String title) onTapLink;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: chat,
    builder: (context, _) => _ReadOnlyScreen(
      title: '$agent › ${subNameOf(chat, id)}',
      body: SubAgentView(
        chat: chat,
        id: id,
        footer: true,
        onTapLink: onTapLink,
        onOpenSub: (inner) => Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => SubAgentScreen(
              agent: agent,
              chat: chat,
              id: inner,
              onTapLink: onTapLink,
            ),
          ),
        ),
      ),
    ),
  );
}
