import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_attach.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_draft_store.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_composer_extras.dart'
    show ComposerAttachment;
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/agent/close_agent.dart';
import 'package:sshbox/src/ui/agent/sub_agent_view.dart';
import 'package:sshbox/src/ui/chat_page.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_agent_host.dart';

const _hostA = HostProfile(
  id: 'host-a',
  label: 'Host A',
  host: 'a.example',
  username: 'me',
  agentMode: true,
);

const _hostB = HostProfile(
  id: 'host-b',
  label: 'Host B',
  host: 'b.example',
  username: 'me',
  agentMode: true,
);

// 1x1 PNG pixel.
const _px =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

class _Wire {
  final out = StreamController<Uint8List>();
  final written = <Map<String, dynamic>>[];
  int seq = 0;

  CommandChannel get channel => (
    output: out.stream,
    write: (data) {
      for (final l in utf8.decode(data).split('\n')) {
        if (l.trim().isNotEmpty) written.add(jsonDecode(l));
      }
    },
    close: () {},
  );

  void ev(Map<String, dynamic> event) =>
      out.add(utf8.encode('${jsonEncode({'seq': ++seq, 'ev': event})}\n'));

  void relay(String kind, [Map<String, dynamic> more = const {}]) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind, ...more},
      })}\n',
    ),
  );

  void subAgent(String id, String type, String description) {
    ev({
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'tool_use',
            'id': id,
            'name': 'Agent',
            'input': {'subagent_type': type, 'description': description},
          },
        ],
      },
    });
    ev({
      'type': 'system',
      'subtype': 'task_started',
      'task_id': 't-$id',
      'tool_use_id': id,
      'description': description,
      'task_type': 'local_agent',
      'accepts_messages': true,
    });
  }

  List<Map<String, dynamic>> get sentUsers => [
    for (final m in written)
      if (m['type'] == 'user') m,
  ];
}

Future<(AgentChat, _Wire)> _makeChat({
  String ws = 'w',
  String tab = 't-main',
  bool attached = true,
}) async {
  final wire = _Wire();
  final chat = AgentChat(
    ws: ws,
    tab: tab,
    device: 'mac',
    open: (_) async => wire.channel,
    reconnectDelay: const Duration(hours: 1),
  );
  await chat.connect();
  if (attached) {
    wire
      ..relay('attached')
      ..relay('live');
  }
  return (chat, wire);
}

Widget _agentView({
  required AgentDraftStore drafts,
  required HostProfile host,
  required String wsId,
  required String tabId,
  required String tabName,
  required AgentChat chat,
  Future<List<({String path, String name})>> Function()? pickFiles,
}) {
  final session = SessionManager().create(host);
  final tab = AgentTab(id: tabId, name: tabName);
  final project = AgentProject(
    id: 'p',
    name: 'svc',
    path: '/srv/svc',
    tabs: [tab],
  );
  return MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: AgentDraftScope(
      store: drafts,
      child: Scaffold(
        body: AgentTabView(
          key: ValueKey('${host.id}/$wsId/$tabId'),
          tabContext: AgentTabContext(
            session: session,
            workspace: Workspace(id: wsId, name: wsId, projects: [project]),
            project: project,
            tab: tab,
            chat: chat,
            pickFiles: pickFiles,
          ),
        ),
      ),
    ),
  );
}

EditableText _editable(WidgetTester tester, {Key? of}) {
  final finder = of == null
      ? find.byType(EditableText)
      : find.descendant(
          of: find.byKey(of),
          matching: find.byType(EditableText),
        );
  return tester.widget<EditableText>(finder);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AgentDraftStore unit tests', () {
    test('keys strictly by (hostId, workspaceId, agentId)', () {
      final store = AgentDraftStore();
      const keyA = (hostId: 'host-a', workspaceId: 'w', agentId: 'a1');
      const keyB = (hostId: 'host-b', workspaceId: 'w', agentId: 'a1');
      store.setAgent(
        keyA,
        SavedAgentDraft(
          text: 'alpha secret',
          selection: const TextSelection(baseOffset: 2, extentOffset: 5),
          attached: const [],
        ),
      );
      store.setAgent(
        keyB,
        SavedAgentDraft(
          text: 'beta secret',
          selection: const TextSelection.collapsed(offset: 4),
          attached: const [],
        ),
      );

      expect(store.getAgent(keyA)?.text, 'alpha secret');
      expect(
        store.getAgent(keyA)?.selection,
        const TextSelection(baseOffset: 2, extentOffset: 5),
      );
      expect(store.getAgent(keyB)?.text, 'beta secret');

      store.dropAgent('host-a', 'w', 'a1');
      expect(store.getAgent(keyA), isNull);
      expect(store.getAgent(keyB)?.text, 'beta secret');
    });

    test('toString redacts draft contents', () {
      final agent = SavedAgentDraft(
        text: 'sk-super-secret-token',
        selection: const TextSelection.collapsed(offset: 0),
        attached: const [],
      );
      const sub = SavedSubAgentDraft(
        text: 'sub-secret',
        selection: TextSelection.collapsed(offset: 0),
      );
      final chat = SavedChatDraft(
        text: 'chat-secret',
        selection: const TextSelection.collapsed(offset: 0),
        pictures: const [],
      );
      expect(agent.toString(), isNot(contains('sk-super-secret-token')));
      expect(sub.toString(), isNot(contains('sub-secret')));
      expect(chat.toString(), isNot(contains('chat-secret')));
    });

    test(
      'dropAgent and dropWorkspace drop sub-agent drafts scoped to host',
      () {
        final store = AgentDraftStore();
        const subA = (
          hostId: 'host-a',
          workspaceId: 'w1',
          agentId: 'a1',
          subAgentId: 's1',
        );
        const subAOtherWs = (
          hostId: 'host-a',
          workspaceId: 'w2',
          agentId: 'a1',
          subAgentId: 's1',
        );
        const subB = (
          hostId: 'host-b',
          workspaceId: 'w1',
          agentId: 'a1',
          subAgentId: 's1',
        );
        const draft = SavedSubAgentDraft(
          text: 'keep',
          selection: TextSelection.collapsed(offset: 4),
        );
        store
          ..setSubAgent(subA, draft)
          ..setSubAgent(subAOtherWs, draft)
          ..setSubAgent(subB, draft);

        store.dropAgent('host-a', 'w1', 'a1');
        expect(store.getSubAgent(subA), isNull);
        expect(store.getSubAgent(subAOtherWs)?.text, 'keep');
        expect(store.getSubAgent(subB)?.text, 'keep');

        store.dropWorkspace('host-a', 'w2');
        expect(store.getSubAgent(subAOtherWs), isNull);
        expect(store.getSubAgent(subB)?.text, 'keep');
      },
    );

    test(
      'giveBackAgent drops uploading attachments and keeps completed ones',
      () {
        final store = AgentDraftStore();
        const key = (hostId: 'host-a', workspaceId: 'w', agentId: 'a1');
        final done = ComposerAttachment.picture(
          AttachedImage(
            name: 'pic.png',
            mediaType: 'image/png',
            bytes: base64Decode(_px),
          ),
        )..number = 1;
        final uploading = ComposerAttachment.file(
          name: 'big.bin',
          size: 100,
          uploading: true,
          localPath: '/tmp/big.bin',
        );
        store.giveBackAgent(key, (
          text: '[image1] hello',
          attached: [done, uploading],
        ));
        final restored = store.getAgent(key)!;
        expect(restored.text, '[image1] hello');
        expect(restored.attached, [done]);
      },
    );
  });

  group('AgentTabView draft preservation', () {
    testWidgets(
      'preserves text, caret/selection, and quote across switching A -> B -> A',
      (tester) async {
        final drafts = AgentDraftStore();
        final (chatA, _) = await _makeChat(ws: 'w', tab: 'a');
        final (chatB, _) = await _makeChat(ws: 'w', tab: 'b');
        addTearDown(chatA.dispose);
        addTearDown(chatB.dispose);

        await tester.pumpWidget(
          _agentView(
            drafts: drafts,
            host: _hostA,
            wsId: 'w',
            tabId: 'a',
            tabName: 'main',
            chat: chatA,
          ),
        );
        await _settle(tester);

        const textA = '> quoted line\n\nunsent words for A';
        await tester.enterText(find.byType(EditableText), textA);
        _editable(tester).controller.selection = const TextSelection(
          baseOffset: 15,
          extentOffset: 27,
        );
        await _settle(tester);

        // Switch to agent B.
        await tester.pumpWidget(
          _agentView(
            drafts: drafts,
            host: _hostA,
            wsId: 'w',
            tabId: 'b',
            tabName: 'other',
            chat: chatB,
          ),
        );
        await _settle(tester);
        expect(_editable(tester).controller.text, isEmpty);

        await tester.enterText(find.byType(EditableText), 'draft for B');
        await _settle(tester);

        // Switch back to agent A.
        await tester.pumpWidget(
          _agentView(
            drafts: drafts,
            host: _hostA,
            wsId: 'w',
            tabId: 'a',
            tabName: 'main',
            chat: chatA,
          ),
        );
        await _settle(tester);
        expect(_editable(tester).controller.text, textA);
        expect(
          _editable(tester).controller.selection,
          const TextSelection(baseOffset: 15, extentOffset: 27),
        );
      },
    );

    testWidgets(
      'preserves attachment together with its [image1] token across switch',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('t1143-pic-');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final pic = File('${dir.path}/shot.png')
          ..writeAsBytesSync(base64Decode(_px));

        final drafts = AgentDraftStore();
        final (chatA, _) = await _makeChat(ws: 'w', tab: 'a');
        final (chatB, _) = await _makeChat(ws: 'w', tab: 'b');
        addTearDown(chatA.dispose);
        addTearDown(chatB.dispose);

        await tester.pumpWidget(
          _agentView(
            drafts: drafts,
            host: _hostA,
            wsId: 'w',
            tabId: 'a',
            tabName: 'main',
            chat: chatA,
            pickFiles: () async => [(path: pic.path, name: 'shot.png')],
          ),
        );
        await _settle(tester);

        await tester.tap(find.byKey(const ValueKey('attach-button')));
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump(const Duration(milliseconds: 50));
          if (_editable(tester).controller.text.contains('[image1]')) break;
        }

        expect(_editable(tester).controller.text, contains('[image1]'));
        expect(find.byKey(const ValueKey('attach-image1')), findsOneWidget);

        await tester.enterText(
          find.byType(EditableText),
          'Look at [image1] carefully',
        );
        await _settle(tester);

        // Switch to B, verify neither token nor chip leaks.
        await tester.pumpWidget(
          _agentView(
            drafts: drafts,
            host: _hostA,
            wsId: 'w',
            tabId: 'b',
            tabName: 'other',
            chat: chatB,
          ),
        );
        await _settle(tester);
        expect(_editable(tester).controller.text, isEmpty);
        expect(find.byKey(const ValueKey('attach-image1')), findsNothing);

        // Switch back to A, verify BOTH token and chip return together.
        await tester.pumpWidget(
          _agentView(
            drafts: drafts,
            host: _hostA,
            wsId: 'w',
            tabId: 'a',
            tabName: 'main',
            chat: chatA,
          ),
        );
        await _settle(tester);
        expect(_editable(tester).controller.text, 'Look at [image1] carefully');
        expect(find.byKey(const ValueKey('attach-image1')), findsOneWidget);
      },
    );

    testWidgets('same tab name and id on two different hosts do not collide', (
      tester,
    ) async {
      final drafts = AgentDraftStore();
      final (chatA, _) = await _makeChat(ws: 'same-ws', tab: 'same-id');
      final (chatB, _) = await _makeChat(ws: 'same-ws', tab: 'same-id');
      addTearDown(chatA.dispose);
      addTearDown(chatB.dispose);

      await tester.pumpWidget(
        _agentView(
          drafts: drafts,
          host: _hostA,
          wsId: 'same-ws',
          tabId: 'same-id',
          tabName: 'main',
          chat: chatA,
        ),
      );
      await _settle(tester);
      await tester.enterText(find.byType(EditableText), 'draft on host A');
      await _settle(tester);

      await tester.pumpWidget(
        _agentView(
          drafts: drafts,
          host: _hostB,
          wsId: 'same-ws',
          tabId: 'same-id',
          tabName: 'main',
          chat: chatB,
        ),
      );
      await _settle(tester);
      expect(_editable(tester).controller.text, isEmpty);

      await tester.enterText(find.byType(EditableText), 'draft on host B');
      await _settle(tester);

      await tester.pumpWidget(
        _agentView(
          drafts: drafts,
          host: _hostA,
          wsId: 'same-ws',
          tabId: 'same-id',
          tabName: 'main',
          chat: chatA,
        ),
      );
      await _settle(tester);
      expect(_editable(tester).controller.text, 'draft on host A');
    });

    testWidgets('sending clears draft; failed send keeps draft', (
      tester,
    ) async {
      final drafts = AgentDraftStore();
      final (detached, _) = await _makeChat(ws: 'w', tab: 'a', attached: false);
      final (live, wire) = await _makeChat(ws: 'w', tab: 'a', attached: true);
      addTearDown(detached.dispose);
      addTearDown(live.dispose);

      // Start unattached: send fails and keeps draft.
      await tester.pumpWidget(
        _agentView(
          drafts: drafts,
          host: _hostA,
          wsId: 'w',
          tabId: 'a',
          tabName: 'main',
          chat: detached,
        ),
      );
      await _settle(tester);
      await tester.enterText(find.byType(EditableText), 'important message');
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await _settle(tester);
      expect(_editable(tester).controller.text, 'important message');
      expect(
        drafts.getAgent((
          hostId: _hostA.id,
          workspaceId: 'w',
          agentId: 'a',
        ))?.text,
        'important message',
      );

      // Reconnect with a live chat: draft survives reconnect!
      await tester.pumpWidget(
        _agentView(
          drafts: drafts,
          host: _hostA,
          wsId: 'w',
          tabId: 'a',
          tabName: 'main',
          chat: live,
        ),
      );
      await _settle(tester);
      expect(_editable(tester).controller.text, 'important message');

      // Send succeeds: clears draft both in the box and in the store.
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await _settle(tester);
      expect(wire.sentUsers, hasLength(1));
      expect(_editable(tester).controller.text, isEmpty);
      expect(
        drafts.getAgent((hostId: _hostA.id, workspaceId: 'w', agentId: 'a')),
        isNull,
      );

      // Remounting after send must NOT bring sent words back.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _agentView(
          drafts: drafts,
          host: _hostA,
          wsId: 'w',
          tabId: 'a',
          tabName: 'main',
          chat: live,
        ),
      );
      await _settle(tester);
      expect(_editable(tester).controller.text, isEmpty);
    });

    testWidgets(
      'standalone views without AgentDraftScope do not leak across tests',
      (tester) async {
        final (chat, _) = await _makeChat(ws: 'leak-ws', tab: 'leak-tab');
        addTearDown(chat.dispose);
        final session = SessionManager().create(_hostA);
        const tab = AgentTab(id: 'leak-tab', name: 'main');
        const project = AgentProject(
          id: 'p',
          name: 'svc',
          path: '/srv/svc',
          tabs: [tab],
        );

        Widget bare() => MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: AgentTabView(
              tabContext: AgentTabContext(
                session: session,
                workspace: const Workspace(
                  id: 'leak-ws',
                  name: 'w',
                  projects: [project],
                ),
                project: project,
                tab: tab,
                chat: chat,
              ),
            ),
          ),
        );

        await tester.pumpWidget(bare());
        await _settle(tester);
        await tester.enterText(find.byType(EditableText), 'ephemeral secret');
        await _settle(tester);

        // Dispose and mount a brand-new standalone view with no shared scope.
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(bare());
        await _settle(tester);
        expect(_editable(tester).controller.text, isEmpty);
      },
    );
  });

  group('SubAgentView draft preservation', () {
    testWidgets(
      'preserves text and selection, clears on send, isolates hosts',
      (tester) async {
        final drafts = AgentDraftStore();
        final (chatA, wireA) = await _makeChat(ws: 'same-ws', tab: 'same-tab');
        final (chatB, wireB) = await _makeChat(ws: 'same-ws', tab: 'same-tab');
        addTearDown(chatA.dispose);
        addTearDown(chatB.dispose);

        wireA.subAgent('sub1', 'Explore', 'Exploring');
        wireB.subAgent('sub1', 'Explore', 'Exploring');
        await _settle(tester);

        Widget subView(String hostId, AgentChat chat) => MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: AgentDraftScope(
            store: drafts,
            child: Scaffold(
              body: SubAgentView(
                key: ValueKey('$hostId/sub1'),
                hostId: hostId,
                chat: chat,
                id: 'sub1',
                onTapLink: (_, _, _) {},
                onOpenSub: (_) {},
              ),
            ),
          ),
        );

        await tester.pumpWidget(subView('host-a', chatA));
        await _settle(tester);
        await tester.enterText(
          find.byKey(const ValueKey('sub-field')),
          'sub draft A',
        );
        _editable(
          tester,
          of: const ValueKey('sub-field'),
        ).controller.selection = const TextSelection(
          baseOffset: 4,
          extentOffset: 9,
        );
        await _settle(tester);

        // Host B with same ws/tab/sub id must be empty.
        await tester.pumpWidget(subView('host-b', chatB));
        await _settle(tester);
        expect(
          _editable(tester, of: const ValueKey('sub-field')).controller.text,
          isEmpty,
        );

        // Back to host A: text + selection preserved.
        await tester.pumpWidget(subView('host-a', chatA));
        await _settle(tester);
        expect(
          _editable(tester, of: const ValueKey('sub-field')).controller.text,
          'sub draft A',
        );
        expect(
          _editable(
            tester,
            of: const ValueKey('sub-field'),
          ).controller.selection,
          const TextSelection(baseOffset: 4, extentOffset: 9),
        );

        // Send clears sub-agent draft.
        await tester.tap(find.byKey(const ValueKey('sub-send')));
        await _settle(tester);
        expect(wireA.sentUsers, hasLength(1));
        expect(
          _editable(tester, of: const ValueKey('sub-field')).controller.text,
          isEmpty,
        );
        expect(
          drafts.getSubAgent((
            hostId: 'host-a',
            workspaceId: 'same-ws',
            agentId: 'same-tab',
            subAgentId: 'sub1',
          )),
          isNull,
        );
      },
    );
  });

  group('ChatPage draft preservation', () {
    testWidgets(
      'preserves text and selection across close/reopen and isolates hosts',
      (tester) async {
        final drafts = AgentDraftStore();
        final sessions = SessionManager();
        final sessionA = sessions.create(_hostA);
        final sessionB = sessions.create(_hostB);
        addTearDown(sessions.dispose);

        Widget chatPage(LiveSession session) => MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: AgentDraftScope(
            store: drafts,
            child: ChatPage(key: ValueKey(session.host.id), session: session),
          ),
        );

        await tester.pumpWidget(chatPage(sessionA));
        await _settle(tester);
        await tester.enterText(find.byType(TextField), 'unsent chat A');
        _editable(tester).controller.selection = const TextSelection(
          baseOffset: 7,
          extentOffset: 11,
        );
        await _settle(tester);

        // Host B must not see Host A's draft.
        await tester.pumpWidget(chatPage(sessionB));
        await _settle(tester);
        expect(_editable(tester).controller.text, isEmpty);

        // Reopen Host A: text + selection restored.
        await tester.pumpWidget(chatPage(sessionA));
        await _settle(tester);
        expect(_editable(tester).controller.text, 'unsent chat A');
        expect(
          _editable(tester).controller.selection,
          const TextSelection(baseOffset: 7, extentOffset: 11),
        );
      },
    );
  });

  group('AgentWorkspaceView close drops draft', () {
    testWidgets('closing an agent drops its draft and sub-agent draft and does '
        'not resurrect it on dispose', (tester) async {
      tester.view
        ..physicalSize = const Size(1280, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final host = FakeAgentHost()
        ..files['w'] = {
          'v': 2,
          'id': 'w',
          'name': 'work',
          'projects': [
            {
              'id': 'p',
              'name': 'svc',
              'path': '/srv/svc',
              'tabs': [
                {'id': 'a', 'name': 'alpha', 'session': 'sa'},
                {'id': 'b', 'name': 'beta', 'session': 'sb'},
              ],
            },
          ],
          'updated': 'u0',
          'by': 'x',
        }
        ..states['w/a'] = 'sleeping'
        ..states['w/b'] = 'sleeping';
      final drafts = AgentDraftStore();
      final ws = AgentWorkspaces(AgentCli(host.run));
      await ws.load();
      addTearDown(ws.dispose);
      final tabA = ws.workspaces.single.allTabs.first;
      late BuildContext ctx;

      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: AgentDraftScope(
            store: drafts,
            child: Builder(
              builder: (c) {
                ctx = c;
                return const Scaffold(body: SizedBox.shrink());
              },
            ),
          ),
        ),
      );

      // Simulate an unsent draft on agent a (not currently mounted) plus a
      // sub-agent draft under agent a.
      drafts.setAgent(
        (hostId: _hostA.id, workspaceId: 'w', agentId: 'a'),
        SavedAgentDraft(
          text: 'do not resurrect me',
          selection: const TextSelection.collapsed(offset: 19),
          attached: const [],
        ),
      );
      drafts.setSubAgent(
        (hostId: _hostA.id, workspaceId: 'w', agentId: 'a', subAgentId: 's1'),
        const SavedSubAgentDraft(
          text: 'sub draft to drop',
          selection: TextSelection.collapsed(offset: 17),
        ),
      );

      // Close agent a via the real closeAgent flow.
      final closing = closeAgent(
        ctx,
        ws,
        hostId: _hostA.id,
        workspace: 'w',
        tab: tabA,
      );
      await _settle(tester);

      // Prompt warns about unsent words even though agent a is not on screen.
      expect(
        find.text(
          'It has a message you have not sent. Closing stops it. Its '
          'conversation is kept.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Close'));
      await _settle(tester);
      expect(await closing, isTrue);

      expect(
        drafts.getAgent((hostId: _hostA.id, workspaceId: 'w', agentId: 'a')),
        isNull,
      );
      expect(
        drafts.getSubAgent((
          hostId: _hostA.id,
          workspaceId: 'w',
          agentId: 'a',
          subAgentId: 's1',
        )),
        isNull,
      );
    });
  });
}
