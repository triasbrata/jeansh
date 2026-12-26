import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/notifications/agent_notices.dart';
import 'package:sshbox/src/notifications/notification_gateway.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent_window.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';

import 'fake_agent_host.dart';

const _box = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
  agentMode: true,
);

/// What would be shown and taken down, in place of the plugin.
class _Gateway extends NotificationGateway {
  _Gateway() : super(onOpenLink: (_) async {});

  final shown = <({int id, String title, String body, Uri open})>[];
  final cancelled = <int>[];

  @override
  Future<void> showAgentWaiting({
    required int id,
    required String title,
    required String body,
    required Uri open,
  }) async => shown.add((id: id, title: title, body: body, open: open));

  @override
  Future<void> cancelAgentWaiting(int id) async => cancelled.add(id);
}

/// A host with one workspace of two agents, `api` first and `ui` after it.
FakeAgentHost _host() {
  final host = FakeAgentHost();
  host.files['shop'] = {
    'v': 2,
    'id': 'shop',
    'name': 'shop',
    'projects': [
      {
        'id': 'web',
        'name': 'web',
        'path': '/srv/web',
        'tabs': [
          {'id': 'api', 'name': 'api', 'session': 'sa'},
          {'id': 'ui', 'name': 'ui', 'session': 'sb'},
        ],
      },
    ],
    'updated': 'u0',
    'by': 'x',
  };
  host.states['shop/api'] = 'running';
  host.states['shop/ui'] = 'running';
  return host;
}

/// A reader of [host], as the sidebar or an agent window is.
Future<AgentWorkspaces> _reader(FakeAgentHost host) async {
  final ws = AgentWorkspaces(AgentCli(host.run));
  ws.onStates = (reading) => agentNotices.read(_box, ws, reading);
  await ws.load();
  return ws;
}

void main() {
  late _Gateway gateway;

  setUp(() async {
    // Nothing saved: the switch was never touched, so it is on.
    SharedPreferences.setMockInitialValues({});
    await agentDefaults.load();
    agentNotices.reset();
    gateway = _Gateway();
    agentNotices.gateway = gateway;
  });
  tearDown(() async {
    agentNotices.reset();
    await agentDefaults.setNotify(true);
  });

  test('a hidden agent that starts waiting notifies once', () async {
    final host = _host();
    final ws = await _reader(host);
    expect(gateway.shown, isEmpty);

    host.holds['shop/ui'] = {'asking': 1};
    await ws.refreshStates();
    await ws.refreshStates();
    await ws.load();
    final said = gateway.shown.single;
    expect((said.title, said.body), ('ui needs you', 'On dev box'));
    expect(said.open, Uri.parse('sshbox://agent/box/shop/ui'));
    expect(gateway.cancelled, isEmpty);

    // Answered: its notice goes, and the next wait is a new one.
    host.holds.clear();
    await ws.refreshStates();
    expect(gateway.cancelled, [said.id]);
    host.holds['shop/ui'] = {'asking': 2};
    await ws.refreshStates();
    expect(gateway.shown, hasLength(2));
    ws.dispose();
  });

  test('two readers of one host say a wait once', () async {
    final host = _host()..holds['shop/ui'] = {'asking': 1};
    final sidebar = await _reader(host);
    final window = await _reader(host);
    await sidebar.refreshStates();
    expect(gateway.shown, hasLength(1));
    sidebar.dispose();
    window.dispose();
  });

  test(
    'a reading asked before the one already taken changes nothing',
    () async {
      final host = _host()..holds['shop/ui'] = {'asking': 1};
      final ws = await _reader(host);
      host.holds.clear();
      final old = AgentWorkspaces(AgentCli(host.run));
      await old.load();
      agentNotices.read(_box, old, 0);
      expect(gateway.cancelled, isEmpty);
      ws.dispose();
      old.dispose();
    },
  );

  test('with the switch off nothing is shown', () async {
    await agentDefaults.setNotify(false);
    final host = _host();
    final ws = await _reader(host);
    host.holds['shop/ui'] = {'asking': 1};
    await ws.refreshStates();
    expect(gateway.shown, isEmpty);
    // Turned on while it still waits: that wait has already begun.
    await agentDefaults.setNotify(true);
    await ws.refreshStates();
    expect(gateway.shown, isEmpty);
    ws.dispose();
  });

  test('the notification never holds the question\'s text', () async {
    const asked = 'May I delete /srv/web/secret.txt?';
    final host = _host();
    final ws = await _reader(host);
    host.holds['shop/ui'] = {
      'asking': 1,
      'question': asked,
      'permission': {'tool': 'Bash', 'input': asked},
    };
    await ws.refreshStates();
    final said = gateway.shown.single;
    expect(
      '${said.title}\n${said.body}\n${said.open}',
      isNot(contains('secret')),
    );
    expect((said.title, said.body), ('ui needs you', 'On dev box'));
    ws.dispose();
  });

  testWidgets('the tab on show says nothing, coming on show takes the notice '
      'down, and behind another app it speaks', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    final host = _host();
    final ws = AgentWorkspaces(AgentCli(host.run));
    // The window opens on `api`, which already waits.
    host.holds['shop/api'] = {'asking': 1};
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: AgentWorkspaceView(
          session: SessionManager().create(_box),
          onClose: () {},
          workspaces: ws,
          pollEvery: const Duration(days: 1),
          tabView: (context, t) => Text('VIEW ${t.tab.name}'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('VIEW api'), findsOneWidget);
    expect(gateway.shown, isEmpty);

    host.holds['shop/ui'] = {'asking': 1};
    await ws.refreshStates();
    await tester.pumpAndSettle();
    final ui = gateway.shown.single;
    expect(ui.title, 'ui needs you');

    ws.selectTab('ui');
    await tester.pumpAndSettle();
    expect(gateway.cancelled, [ui.id]);

    // In the background, the tab that is selected is not on show.
    host.holds.clear();
    await ws.refreshStates();
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    host.holds['shop/ui'] = {'asking': 1};
    await ws.refreshStates();
    expect(gateway.shown, hasLength(2));
    gateway.cancelled.clear();
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(gateway.cancelled, [ui.id]);

    // A page over the agents hides the tab as well.
    host.holds.clear();
    await ws.refreshStates();
    Navigator.of(tester.element(find.byType(AgentWorkspaceView)))
        .push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    host.holds['shop/ui'] = {'asking': 1};
    await ws.refreshStates();
    expect(gateway.shown, hasLength(3));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('what the sidebar reads of a host notifies too', (tester) async {
    final host = _host();
    final home = HomeStore(
      pollEvery: const Duration(days: 1),
      connect: (_, _) async => HomeLink(
        run: host.run,
        changes: ValueNotifier(0),
        isConnected: () => true,
        close: () {},
      ),
    );
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    );
    await home.connectHost(context, _box);
    host.holds['shop/ui'] = {'asking': 1};
    await home.refresh();
    expect(gateway.shown.single.title, 'ui needs you');
    home.dispose();
  });

  group('leave to post', () {
    const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
    late List<String> calls;
    // Whether the system takes notices, and what its dialog is answered.
    late bool enabled;
    late bool answer;
    // Held open by a test that answers the dialog later.
    Completer<void>? dialog;

    setUp(() {
      calls = [];
      enabled = false;
      answer = true;
      dialog = null;
      TestWidgetsFlutterBinding.ensureInitialized();
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(plugin, (call) async {
            if (call.method == 'areNotificationsEnabled') return enabled;
            if (call.method == 'initialize') return true;
            calls.add(call.method);
            if (call.method != 'requestNotificationsPermission') return null;
            await dialog?.future;
            return enabled = answer;
          });
    });
    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(plugin, null),
    );

    Future<void> wait(NotificationGateway gateway, int id) =>
        gateway.showAgentWaiting(
          id: id,
          title: 'ui needs you',
          body: 'On dev box',
          open: Uri.parse('sshbox://agent/box/shop/ui'),
        );

    testWidgets('never asked, the first wait asks and then posts', (_) async {
      final gateway = NotificationGateway(onOpenLink: (_) async {});
      await wait(gateway, 1);
      expect(calls, ['requestNotificationsPermission', 'show']);
      await wait(gateway, 2);
      expect(calls.skip(2), ['show']);
    });

    testWidgets('refused, nothing is posted and nobody is asked twice', (
      _,
    ) async {
      answer = false;
      final gateway = NotificationGateway(onOpenLink: (_) async {});
      await wait(gateway, 1);
      await wait(gateway, 2);
      expect(calls, ['requestNotificationsPermission']);
    });

    testWidgets('behind another app nothing is asked; the next wait in front '
        'asks', (tester) async {
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final gateway = NotificationGateway(onOpenLink: (_) async {});
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await wait(gateway, 1);
      expect(calls, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await wait(gateway, 2);
      expect(calls, ['requestNotificationsPermission', 'show']);
    });

    testWidgets('answered while the system asks, it is not posted', (_) async {
      dialog = Completer<void>();
      final gateway = NotificationGateway(onOpenLink: (_) async {});
      final shown = wait(gateway, 1);
      await gateway.cancelAgentWaiting(1);
      dialog!.complete();
      await shown;
      expect(calls, isNot(contains('show')));
    });

    testWidgets('asked at start, a wait does not ask again', (tester) async {
      const share = MethodChannel('sshbox/share');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        share,
        (_) async => '2131165312',
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          share,
          null,
        ),
      );
      answer = false;
      final gateway = NotificationGateway(onOpenLink: (_) async {});
      await gateway.initialize();
      expect(calls, contains('requestNotificationsPermission'));
      await wait(gateway, 1);
      expect(
        calls.where((c) => c == 'requestNotificationsPermission'),
        hasLength(1),
      );
      expect(calls, isNot(contains('show')));
    });
  });

  // The tap, as the system hands it to an app it starts and then to one that
  // is up, and the same address from outside.
  for (final own in [true, false]) {
    testWidgets(
      own
          ? 'a tapped agent notification opens that agent, in the one page'
          : 'an agent link from outside opens nothing',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'sshbox.hosts.v1':
              '[{"id":"box","label":"dev box","host":"127.0.0.1","port":1,'
              '"username":"me","agentMode":true}]',
          'sshbox.telemetry.notice': true,
        });
        const link = 'sshbox://agent/box/shop/ui';
        const plugin = 'dexterous.com/flutter/local_notifications';
        final messenger = tester.binding.defaultBinaryMessenger;
        AndroidFlutterLocalNotificationsPlugin.registerWith();
        messenger.setMockMethodCallHandler(
          const MethodChannel(plugin),
          (call) async => switch (call.method) {
            'initialize' => true,
            'getNotificationAppLaunchDetails' when own => {
              'notificationLaunchedApp': true,
              'notificationResponse': {
                'notificationId': 1,
                'notificationResponseType': 0,
                'payload': link,
              },
            },
            'getActiveNotifications' => const <Object>[],
            _ => null,
          },
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('sshbox/share'),
          (call) async =>
              call.method == 'notificationIcon' ? '2131165312' : null,
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('com.llfbandit.app_links/messages'),
          (call) async => !own && call.method == 'getInitialLink' ? link : null,
        );
        messenger.setMockStreamHandler(
          const EventChannel('com.llfbandit.app_links/events'),
          MockStreamHandler.inline(onListen: (_, _) {}),
        );
        Future<void> settle() async {
          for (var i = 0; i < 20; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        await tester.pumpWidget(SshboxApp());
        await settle();
        final pages = find.byType(AgentWindowPage, skipOffstage: false);
        if (!own) {
          expect(pages, findsNothing);
        } else {
          AgentWindowPage page() => tester.widget<AgentWindowPage>(pages);
          expect(page().host.id, 'box');
          var asked = page().focus!.value!;
          expect((asked.workspace, asked.tab), ('shop', 'ui'));

          await messenger.handlePlatformMessage(
            plugin,
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('didReceiveNotificationResponse', {
                'notificationId': 2,
                'notificationResponseType': 0,
                'payload': 'sshbox://agent/box/shop/api',
              }),
            ),
            (_) {},
          );
          await settle();
          expect(pages, findsOneWidget);
          asked = page().focus!.value!;
          expect(asked.tab, 'api');
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 30));
      },
    );
  }
}
