import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_background.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_processes.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/process_view.dart';
import 'package:sshbox/src/ui/tui.dart';

class _Attach {
  final out = StreamController<Uint8List>();
  final written = <Map<String, dynamic>>[];

  CommandChannel get channel => (
    output: out.stream,
    write: (data) {
      for (final line in utf8.decode(data).split('\n')) {
        if (line.trim().isNotEmpty) {
          written.add(jsonDecode(line) as Map<String, dynamic>);
        }
      }
    },
    close: () {},
  );

  int _seq = 0;
  void ev(Map<String, dynamic> ev) =>
      out.add(utf8.encode('${jsonEncode({'seq': ++_seq, 'ev': ev})}\n'));
  void relay(String kind, [Map<String, dynamic> more = const {}]) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind, ...more},
      })}\n',
    ),
  );
  Future<void> flush() => Future<void>.delayed(Duration.zero);
}

void main() {
  test(
    'agy background shell events populate and update AgentProcess list',
    () async {
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'mac',
        reconnectDelay: const Duration(milliseconds: 10),
      );
      await chat.connect();
      attach.relay('attached');
      attach.relay('live', {'upto': 0});
      await attach.flush();

      // Normalized tool_use + task_started + background_tasks_changed from acp_tasks.go.
      attach.ev({
        'type': 'assistant',
        'message': {
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'call_bg_daemon_1',
              'name': 'Bash',
              'input': {
                'command': 'npm run dev',
                'description': 'Start dev server',
              },
            },
          ],
        },
      });
      attach.ev({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 'sess_task-1_1234abcd',
        'task_type': 'local_bash',
        'tool_use_id': 'call_bg_daemon_1',
        'description': 'Start dev server',
        'start_time': 1797842248285,
      });
      attach.ev({
        'type': 'system',
        'subtype': 'background_tasks_changed',
        'tasks': [
          {
            'task_id': 'sess_task-1_1234abcd',
            'task_type': 'local_bash',
            'tool_use_id': 'call_bg_daemon_1',
            'description': 'Start dev server',
            'start_time': 1797842248285,
          },
        ],
      });
      await attach.flush();

      var procs = processesOf(chat);
      expect(procs, hasLength(1));
      expect(procs.single.id, 'sess_task-1_1234abcd');
      expect(procs.single.title, 'Start dev server');
      expect(procs.single.command, 'npm run dev');
      expect(procs.single.running, isTrue);

      // Stop from Wren UI sends stop_task control_request.
      expect(chat.stopBackground('sess_task-1_1234abcd'), isTrue);
      expect(
        attach.written.any(
          (m) =>
              m['type'] == 'control_request' &&
              (m['request'] as Map)['subtype'] == 'stop_task' &&
              (m['request'] as Map)['task_id'] == 'sess_task-1_1234abcd',
        ),
        isTrue,
      );

      // Backend emits task_updated, task_notification, empty background_tasks_changed,
      // and control_response success.
      attach.ev({
        'type': 'system',
        'subtype': 'task_updated',
        'task_id': 'sess_task-1_1234abcd',
        'patch': {'status': 'killed', 'end_time': 1797842260285},
      });
      attach.ev({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 'sess_task-1_1234abcd',
        'tool_use_id': 'call_bg_daemon_1',
        'status': 'stopped',
        'summary': 'Stopped background task',
        'duration_ms': 12000,
      });
      attach.ev({
        'type': 'system',
        'subtype': 'background_tasks_changed',
        'tasks': const [],
      });
      final stopId = attach.written.last['request_id'];
      attach.ev({
        'type': 'control_response',
        'response': {'subtype': 'success', 'request_id': stopId},
      });
      await attach.flush();

      procs = processesOf(chat);
      expect(procs, hasLength(1));
      expect(procs.single.running, isFalse);
      expect(procs.single.status, BgStatus.stopped);
      expect(procs.single.byUser, isTrue);
      expect(procs.single.span, const Duration(seconds: 12));

      chat.dispose();
      await attach.out.close();
    },
  );

  test('agy background failure exit code parses into AgentProcess outcome', () {
    final tasks = BackgroundTasks();
    tasks.apply({
      'type': 'system',
      'subtype': 'task_started',
      'task_id': 'bg-build-42',
      'task_type': 'local_bash',
      'tool_use_id': 'call_bg_async_1',
      'description': 'Build project',
      'start_time': 1797842248000,
    });
    tasks.apply({
      'type': 'system',
      'subtype': 'task_notification',
      'task_id': 'bg-build-42',
      'status': 'failed',
      'summary': 'Exited with exit code 2',
      'duration_ms': 5000,
    });
    final procs = agentProcesses(
      tasks.all,
      const [],
      commandOf: (id) => id == 'call_bg_async_1' ? 'make build' : null,
    );
    expect(procs, hasLength(1));
    expect(procs.single.status, BgStatus.failed);
    expect(procs.single.exit, 2);
    expect(
      procs.single.outcome(DateTime.now(), (d) => '${d.inSeconds}s'),
      'exit 2 · 5s',
    );
  });

  testWidgets(
    'Processes dock renders agy background shell task outcome updates',
    (tester) async {
      final started = DateTime.now().subtract(const Duration(seconds: 15));
      final runningProc = AgentProcess(
        id: 'bg-build-42',
        command: 'make build',
        said: 'Build project',
        status: BgStatus.running,
        startedAt: started,
      );
      final failedProc = AgentProcess(
        id: 'bg-build-42',
        command: 'make build',
        said: 'Build project',
        status: BgStatus.failed,
        exit: 2,
        span: const Duration(seconds: 5),
      );

      Widget buildView(AgentProcess p) => MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 180,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ProcessMark(p.status),
                ProcessOutcome(p),
                Expanded(
                  child: ProcessOutput(
                    process: p,
                    processes: DockProcesses(
                      agent: 'agy',
                      list: [p],
                      read: (_) async => const ['building...'],
                      cached: (_) => const ['building...'],
                      onStop: (_) {},
                      onDismiss: (_) {},
                    ),
                    active: true,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildView(runningProc));
      await tester.pump();
      expect(find.textContaining('running'), findsOneWidget);
      expect(find.text(r'$ make build'), findsOneWidget);

      await tester.pumpWidget(buildView(failedProc));
      await tester.pump();
      expect(find.text('exit 2 · 5s'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    },
  );
}
