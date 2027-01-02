import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_peers.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/agent/agent_bus_controls.dart';
import 'package:sshbox/src/ui/agent/peer_view.dart';
import 'package:sshbox/src/ui/chat_page.dart' show drawAgentEntry;
import 'package:sshbox/src/ui/tui.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

Future<(AgentChat, StreamController<Uint8List>, List<Map<String, dynamic>>)>
_makeChat() async {
  final out = StreamController<Uint8List>();
  final sent = <Map<String, dynamic>>[];
  final chat = AgentChat(
    open: (_) async => (
      output: out.stream,
      write: (bytes) {
        final raw = utf8.decode(bytes).trim();
        for (final line in raw.split('\n')) {
          if (line.isNotEmpty) {
            sent.add(jsonDecode(line) as Map<String, dynamic>);
          }
        }
      },
      close: () {},
    ),
    ws: 'ws1',
    tab: 'orch',
    device: 'mac',
  );
  await chat.connect();
  out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': 'live'},
      })}\n',
    ),
  );
  return (chat, out, sent);
}

void main() {
  testWidgets(
    'relay:bus_message renders with distinct peer audit chrome, never as a human chat bubble',
    (tester) async {
      final (chat, out, _) = await _makeChat();
      addTearDown(out.close);
      addTearDown(chat.dispose);

      void say(int seq, Map<String, dynamic> ev) =>
          out.add(utf8.encode('${jsonEncode({'seq': seq, 'ev': ev})}\n'));

      say(1, {
        'relay': 'bus_message',
        'direction': 'in',
        'msg_id': 'm-1',
        'from_ws': 'ws1',
        'from_tab': 'worker-1',
        'from_name': 'agy-worker',
        'from_backend': 'agy',
        'from_mode': 'default',
        'tainted': true,
        'preview': 'tests are green',
        'at': 1797876000000,
      });
      // Duplicate msg_id is ignored.
      say(2, {
        'relay': 'bus_message',
        'direction': 'in',
        'msg_id': 'm-1',
        'from_ws': 'ws1',
        'from_tab': 'worker-1',
        'from_name': 'agy-worker',
        'from_backend': 'agy',
        'from_mode': 'default',
        'tainted': true,
        'preview': 'duplicate',
      });
      await tester.pump();

      expect(chat.entries.whereType<ChatSaid>(), isEmpty);
      final msgs = chat.entries.whereType<ChatBusMessage>().toList();
      expect(msgs, hasLength(1));

      await tester.pumpWidget(
        _wrap(drawAgentEntry(msgs.single, onTapLink: (_, _, _) {})),
      );

      expect(find.byType(TuiChatBubble), findsNothing);
      expect(find.byType(AgentBusMessageCard), findsOneWidget);
      expect(find.text('PEER IN'), findsOneWidget);
      expect(find.text('AGY'), findsOneWidget);
      expect(find.text('TAINTED'), findsOneWidget);
      expect(find.text('tests are green'), findsOneWidget);
      expect(
        find.text('Untrusted peer message (audit record)'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'relay:bus_ask renders Deliver / Deny gate card and resolves via jeansh_bus_resolve',
    (tester) async {
      final (chat, out, sent) = await _makeChat();
      addTearDown(out.close);
      addTearDown(chat.dispose);

      void say(int seq, Map<String, dynamic> ev) =>
          out.add(utf8.encode('${jsonEncode({'seq': seq, 'ev': ev})}\n'));

      say(1, {
        'relay': 'bus_ask',
        'request_id': 'bus-m-42',
        'msg_id': 'm-42',
        'from_ws': 'ws1',
        'from_tab': 'worker-a',
        'from_name': 'worker-a',
        'from_backend': 'agy',
        'from_mode': 'default',
        'to_ws': 'ws1',
        'to_tab': 'orch',
        'to_backend': 'claude',
        'to_mode': 'bypassPermissions',
        'tainted': true,
        'reason': 'tainted peer messaging higher-privilege agent',
        'preview': 'please deploy build 42',
      });
      await tester.pump();

      expect(chat.waitsForAnswer, isTrue);
      expect(chat.pendingBusAsks, 1);
      final ask = chat.entries.whereType<ChatBusAsk>().single;

      await tester.pumpWidget(
        _wrap(
          AgentBusAskCard(
            ask: ask,
            onDeliver: () => chat.resolveBusAsk(ask, deliver: true),
            onDeny: () => chat.resolveBusAsk(ask, deliver: false),
          ),
        ),
      );

      expect(find.text('PEER GATE'), findsOneWidget);
      expect(find.text('TAINTED'), findsOneWidget);
      expect(
        find.text('tainted peer messaging higher-privilege agent'),
        findsOneWidget,
      );
      expect(find.text('please deploy build 42'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('bus-ask-deliver-m-42')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('bus-ask-deny-m-42')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('bus-ask-deliver-m-42')));
      await tester.pump();
      expect(sent.last, {
        'type': 'jeansh_bus_resolve',
        'id': 'm-42',
        'action': 'deliver',
      });

      await tester.tap(find.byKey(const ValueKey('bus-ask-deny-m-42')));
      await tester.pump();
      expect(sent.last, {
        'type': 'jeansh_bus_resolve',
        'id': 'm-42',
        'action': 'deny',
      });

      say(2, {
        'relay': 'answered',
        'request_id': 'bus-m-42',
        'allow': true,
        'cancelled': false,
        'by': 'human-ui',
      });
      await tester.pump();
      expect(chat.waitsForAnswer, isFalse);
      expect(chat.pendingBusAsks, 0);

      await tester.pumpWidget(_wrap(AgentBusAskCard(ask: ask)));
      expect(find.text('DELIVERED'), findsOneWidget);
      expect(find.byKey(const ValueKey('bus-ask-deliver-m-42')), findsNothing);
    },
  );

  testWidgets(
    'Pause Bus / Resume Bus and Stop All Workers kill switch and pause banner work',
    (tester) async {
      final (chat, out, sent) = await _makeChat();
      addTearDown(out.close);
      addTearDown(chat.dispose);

      void say(int seq, Map<String, dynamic> ev) =>
          out.add(utf8.encode('${jsonEncode({'seq': seq, 'ev': ev})}\n'));

      await tester.pumpWidget(
        _wrap(
          ListenableBuilder(
            listenable: chat,
            builder: (context, _) => Column(
              children: [
                if (chat.busPaused)
                  AgentBusPauseBanner(
                    banner: chat.busPauseBanner ?? busPausedBannerText,
                    reason: chat.busPauseReason,
                    onResume: chat.resumeBus,
                    onStopAllWorkers: chat.stopAllBusWorkers,
                  ),
                AgentBusControls(
                  paused: chat.busPaused,
                  pendingGates: chat.pendingBusAsks,
                  pauseReason: chat.busPauseReason,
                  onPause: chat.pauseBus,
                  onResume: chat.resumeBus,
                  onStopAllWorkers: chat.stopAllBusWorkers,
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Pause Bus'), findsOneWidget);
      expect(find.text('Stop All Workers'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('bus-pause-button')));
      await tester.pump();
      expect(sent.last, {'type': 'jeansh_bus_pause'});

      say(1, {
        'relay': 'bus_paused',
        'banner': 'Agent exchange paused — Resume?',
        'reason': 'max consecutive autonomous bus turns reached (6/6)',
      });
      await tester.pump();
      await tester.pump();

      expect(find.text('Paused'), findsOneWidget);
      expect(find.text('Agent exchange paused — Resume?'), findsOneWidget);
      expect(find.text('Resume Bus'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('bus-banner-resume')));
      await tester.pump();
      expect(sent.last, {'type': 'jeansh_bus_resume'});

      say(2, {'relay': 'bus_resumed'});
      await tester.pump();
      await tester.pump();
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Agent exchange paused — Resume?'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('bus-stop-all-button')));
      await tester.pump();
      expect(sent.last, {'type': 'jeansh_bus_stop_all'});
    },
  );

  testWidgets(
    'PeerView shows kill switch controls and peer audit cards instead of chat bubbles',
    (tester) async {
      final (chat, out, sent) = await _makeChat();
      addTearDown(out.close);
      addTearDown(chat.dispose);

      await tester.pumpWidget(
        _wrap(
          PeerView(
            chat: chat,
            name: 'agy-worker',
            outside: false,
            onBack: () {},
            onAgent: () {},
            onShow: (_) {},
            onTapLink: (_, _, _) {},
            load: () async => const PeerMessages([
              PeerMessage(incoming: true, text: 'hello from peer'),
              PeerMessage(incoming: false, text: 'reply to peer'),
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('agent-bus-controls')), findsOneWidget);
      expect(find.byKey(const ValueKey('bus-pause-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('bus-stop-all-button')), findsOneWidget);
      expect(find.byType(AgentBusMessageCard), findsNWidgets(2));
      expect(find.byType(TuiChatBubble), findsNothing);
      expect(find.text('hello from peer'), findsOneWidget);
      expect(find.text('reply to peer'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('bus-stop-all-button')));
      await tester.pump();
      expect(sent.last, {'type': 'jeansh_bus_stop_all'});
    },
  );
}
