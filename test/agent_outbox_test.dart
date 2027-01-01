import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/tui.dart';

const _host = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
);

class _Wire {
  final out = StreamController<Uint8List>();
  final written = <Map<String, dynamic>>[];
  int seq = 0;

  CommandChannel get channel => (
    output: out.stream,
    write: (data) {
      for (final l in utf8.decode(data).split('\n')) {
        if (l.trim().isNotEmpty) {
          written.add(jsonDecode(l) as Map<String, dynamic>);
        }
      }
    },
    close: () {},
  );

  void logged(String kind, [Map<String, dynamic> more = const {}]) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': ++seq,
        'ev': {'relay': kind, ...more},
      })}\n',
    ),
  );

  void relay(String kind, [Map<String, dynamic> more = const {}]) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind, ...more},
      })}\n',
    ),
  );
}

Future<(AgentChat, _Wire)> _connectChat() async {
  final wire = _Wire();
  final chat = AgentChat(
    open: (_) async => wire.channel,
    ws: 'w',
    tab: 'p-main',
    device: 'mac',
    reconnectDelay: const Duration(days: 1),
  );
  await chat.connect();
  wire.relay('attached', {
    'limit': true,
    'outbox': true,
    'switch_backend': true,
  });
  wire.relay('live');
  return (chat, wire);
}

Widget _tabView(AgentChat chat) {
  final session = SessionManager().create(_host);
  const project = AgentProject(id: 'p', name: 'svc', path: '/srv/svc');
  const tab = AgentTab(id: 'p-main', name: 'main');
  return MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: Scaffold(
      body: AgentTabView(
        tabContext: AgentTabContext(
          session: session,
          workspace: Workspace(
            id: 'w',
            name: 'w',
            projects: [
              AgentProject(id: 'p', name: 'svc', path: '/srv/svc', tabs: [tab]),
            ],
          ),
          project: project,
          tab: tab,
          chat: chat,
        ),
      ),
    ),
  );
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'composer stays enabled while rate-limited and shows queued-mode strip',
    (tester) async {
      final (chat, wire) = await _connectChat();
      addTearDown(() async {
        chat.dispose();
        await wire.out.close();
      });

      await tester.pumpWidget(_tabView(chat));
      await _flush(tester);

      final resetMs = DateTime.now()
          .add(const Duration(minutes: 30))
          .millisecondsSinceEpoch;
      wire.logged('limit', {
        'state': 'waiting',
        'at': resetMs,
        'reset': resetMs,
        'window': 'five_hour',
      });
      await _flush(tester);

      expect(find.byKey(const ValueKey('outbox-strip-empty')), findsOneWidget);

      // Composer remains enabled while rate-limited: user can type and submit.
      final field = find.byType(TextField).first;
      await tester.enterText(field, 'queue this thought');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();

      expect(
        wire.written.any(
          (m) =>
              m['type'] == 'user' &&
              (m['message'] as Map)['content'] == 'queue this thought',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'queued items render above composer and Edit / Delete / Send now dispatch relay commands',
    (tester) async {
      final (chat, wire) = await _connectChat();
      addTearDown(() async {
        chat.dispose();
        await wire.out.close();
      });

      await tester.pumpWidget(_tabView(chat));
      await _flush(tester);

      final resetMs = DateTime.now()
          .add(const Duration(minutes: 30))
          .millisecondsSinceEpoch;
      wire.logged('limit', {
        'state': 'waiting',
        'at': resetMs,
        'reset': resetMs,
        'window': 'five_hour',
      });
      wire.logged('outbox', {
        'items': [
          {
            'id': 'o1',
            'text': 'first queued prompt',
            'created_at': 1700000000000,
            'by': 'mac',
          },
          {
            'id': 'o2',
            'text': 'second queued prompt',
            'attachments': [
              {'type': 'image'},
            ],
            'created_at': 1700000001000,
            'by': 'mac',
          },
        ],
      });
      await _flush(tester);

      expect(find.byKey(const ValueKey('outbox-strip')), findsOneWidget);
      expect(find.text('2 queued'), findsOneWidget);
      expect(find.text('first queued prompt'), findsOneWidget);
      expect(find.text('second queued prompt'), findsOneWidget);
      expect(find.text('1 file'), findsOneWidget);

      // Edit first item via TuiDialog + TuiField.
      await tester.tap(find.byKey(const ValueKey('outbox-edit-o1')));
      await tester.pumpAndSettle();
      expect(find.text('Edit queued prompt'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('outbox-edit-field')),
        'updated first prompt',
      );
      await tester.tap(find.byKey(const ValueKey('outbox-edit-save')));
      await tester.pumpAndSettle();

      expect(
        wire.written.any(
          (m) =>
              m['type'] == 'jeansh_outbox_edit' &&
              m['id'] == 'o1' &&
              m['text'] == 'updated first prompt',
        ),
        isTrue,
      );

      // Delete second item.
      await tester.tap(find.byKey(const ValueKey('outbox-delete-o2')));
      await tester.pump();

      expect(
        wire.written.any(
          (m) => m['type'] == 'jeansh_outbox_remove' && m['id'] == 'o2',
        ),
        isTrue,
      );

      // Send now on first item.
      await tester.tap(find.byKey(const ValueKey('outbox-send-o1')));
      await tester.pump();

      expect(
        wire.written.any(
          (m) => m['type'] == 'jeansh_outbox_send_now' && m['id'] == 'o1',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'after backend switch, preserved outbox offers one-click Send queued messages now',
    (tester) async {
      final (chat, wire) = await _connectChat();
      addTearDown(() async {
        chat.dispose();
        await wire.out.close();
      });

      await tester.pumpWidget(_tabView(chat));
      await _flush(tester);

      wire.logged('outbox', {
        'items': [
          {
            'id': 'o1',
            'text': 'continue on agy',
            'created_at': 1700000000000,
            'by': 'mac',
          },
        ],
      });
      wire.logged('backend_switched', {
        'from': 'claude',
        'to': 'agy',
        'capabilities': {
          'backend': 'agy',
          'modes': ['default', 'auto'],
          'supports_bypass': false,
          'supports_ultracode': false,
          'supports_effort': true,
        },
      });
      await _flush(tester);

      expect(find.byKey(const ValueKey('outbox-strip')), findsOneWidget);
      expect(find.byKey(const ValueKey('outbox-send-all')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('outbox-send-all')));
      await tester.pump();

      expect(
        wire.written.any(
          (m) => m['type'] == 'jeansh_outbox_send_now' && !m.containsKey('id'),
        ),
        isTrue,
      );
    },
  );

  test('tail state banner restores persisted outbox snapshot', () async {
    final wire = _Wire();
    final chat = AgentChat(
      open: (_) async => wire.channel,
      ws: 'w',
      tab: 'p-main',
      device: 'mac',
      reconnectDelay: const Duration(days: 1),
    );
    addTearDown(() async {
      chat.dispose();
      await wire.out.close();
    });
    await chat.connect();
    wire.relay('attached', {'limit': true, 'outbox': true});
    wire.relay('state', {
      'working': false,
      'not_signed_in': false,
      'bg_refused': false,
      'settings': const {},
      'open': const [],
      'bg': const [],
      'calls': const [],
      'rows': const [],
      'usage': const {'input': 0, 'output': 0, 'window': 0},
      'outbox': {
        'relay': 'outbox',
        'items': [
          {
            'id': 'o-tail',
            'text': 'from tail state',
            'created_at': 1700000000000,
            'by': 'ipad',
          },
        ],
      },
    });
    wire.relay('live');
    await Future<void>.delayed(Duration.zero);

    expect(chat.outbox, hasLength(1));
    expect(chat.outbox.first.id, 'o-tail');
    expect(chat.outbox.first.text, 'from tail state');
  });
}
