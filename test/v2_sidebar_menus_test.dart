import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/tab_groups.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/shell_scope.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';
import 'package:sshbox/src/ui/termul/tui_sheet.dart';

import 'fake_agent_host.dart';
import 'fake_file_browser.dart';

const _host = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
);

/// A shell that says where it is when asked.
class _Shell implements SessionTransport, TerminalSession, CommandCapable {
  _Shell(this.folder);

  final String folder;

  @override
  final ValueNotifier<SessionStatus> status = ValueNotifier(
    SessionStatus.connected,
  );

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async => this;

  @override
  Stream<String> get output =>
      StreamController<String>(onCancel: () async {}).stream;

  @override
  Stream<String> run(String command, {bool pty = false}) =>
      command.startsWith('sh -c ')
      ? Stream.value('sshbox\t42\t1\tbash\t$folder')
      : const Stream.empty();

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

const _workspaces = [
  Workspace(
    id: 'shop',
    name: 'shop',
    projects: [AgentProject(id: 'api', name: 'svc', path: '/home/me/api')],
  ),
];

class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final groups = TabGroups();
  final agent = FakeAgentHost();
  final changes = ValueNotifier(0);
  late final home = HomeStore(
    connect: (_, _) async => HomeLink(
      run: agent.run,
      changes: changes,
      isConnected: () => true,
      close: () {},
      browser: FakeFileBrowser(),
      commands: (_) => const Stream.empty(),
    ),
  );
  final shells = <LiveSession>[];
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A window with a shell in each of [folders] on one host, whose sidebar has
/// read [workspaces].
Future<_Rig> _open(
  WidgetTester tester, {
  Size size = const Size(1200, 800),
  List<Workspace> workspaces = _workspaces,
  List<String> folders = const ['/home/me/api/lib', '/tmp'],
  HostProfile host = _host,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    ProfileStore.storageKey: jsonEncode({
      'active': defaultProfileId,
      'profiles': [Profile.personal.toJson()],
    }),
    'sshbox.telemetry.notice': true,
    HomeStore.key: jsonEncode({
      'picked': <String, String>{},
      'hosts': {
        host.id: {
          'open': <String, String>{},
          'prefs': <String, Object>{},
          'cache': [for (final w in workspaces) w.toJson()],
        },
      },
    }),
  });
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  final rig = _Rig();
  for (final w in workspaces) {
    rig.agent.files[w.id] = w.toJson();
  }
  addTearDown(rig.sessions.closeAll);
  await rig.repository.upsert(host);
  await tester.pumpWidget(
    MaterialApp(
      home: V2Shell(
        repository: rig.repository,
        secrets: rig.secrets,
        sessions: rig.sessions,
        tabs: rig.tabs,
        home: rig.home,
        onOpenHost: (_) async {},
        onOpenFile: (_, _, {line, highlight}) {},
        onOpenDiff: (_, _) {},
        onOpenAgent: (_, _) {},
        onDeleteProfile: (_) async {},
        child: TabsShell(
          controller: rig.tabs,
          repository: rig.repository,
          secrets: rig.secrets,
          sessions: rig.sessions,
          groups: rig.groups,
          onOpenHost: (_) async {},
        ),
      ),
    ),
  );
  await _settle(tester);
  for (final folder in folders) {
    final session = rig.sessions.open(
      host,
      transport: (_, _) => _Shell(folder),
    );
    await session.connect(secrets: rig.secrets);
    rig.shells.add(session);
    await _settle(tester);
  }
  return rig;
}

/// Takes the window down and lets go of the connection and its timers.
Future<void> _end(WidgetTester tester, _Rig rig) async {
  await tester.pumpWidget(const SizedBox());
  rig.home.dispose();
  await tester.pump(const Duration(seconds: 40));
}

final _rows = find.descendant(
  of: find.byType(HomeMode),
  matching: find.byType(SidebarRow),
);

/// The sidebar's rows from TERMINALS on, as label and second line.
List<String> _listed(WidgetTester tester) {
  final texts = [
    for (final text in tester.widgetList<Text>(
      find.descendant(of: find.byType(HomeMode), matching: find.byType(Text)),
    ))
      text.data ?? text.textSpan!.toPlainText(),
  ];
  final from = texts.indexWhere((t) => t.startsWith('TERMINALS'));
  return from < 0 ? const [] : texts.sublist(from + 1);
}

Finder _held(LiveSession session) =>
    find.byKey(ValueKey('held:terminal:${session.id}:'));

Future<void> _rightClick(WidgetTester tester, Finder finder) async {
  await tester.tap(
    finder,
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await _settle(tester);
}

void main() {
  final desk = TargetPlatformVariant.only(TargetPlatform.macOS);
  final phone = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets('every shell of the host is under Terminals with its folder, one '
      'outside every project too', (tester) async {
    final rig = await _open(tester);
    final heading = find.text('TERMINALS · SVC');
    expect(heading, findsOneWidget, reason: 'a project is open');
    expect(find.text('TERMINALS'), findsNothing);
    // After the project's own line, which says the workspace is not reached.
    expect(_listed(tester).skip(1), ['my box', '~/api/lib', 'my box', '/tmp']);
    await _end(tester, rig);
  }, variant: desk);

  testWidgets('a host with no workspace lists its shells under Terminals', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      workspaces: const [],
      folders: ['/root/app'],
      host: _host.copyWith(username: 'root'),
    );
    // Root's home is not under /home.
    expect(find.text('TERMINALS'), findsOneWidget);
    expect(_listed(tester).take(2), ['my box', '~/app']);
    await _end(tester, rig);
  }, variant: desk);

  testWidgets('a right-click on a terminal row or an Open tabs row opens the '
      'menu its chip does', (tester) async {
    final rig = await _open(tester);
    await _rightClick(tester, _held(rig.shells.first));
    for (final label in [
      'Duplicate session',
      'Edit session…',
      'Group with…',
      'Rename tab…',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('Ungroup'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('Rename tab…'));
    await _settle(tester);
    expect(find.byType(TextField), findsOneWidget);
    await tester.tapAt(const Offset(1100, 700));
    await _settle(tester);

    rig.sessions.showPage(AppPage.settings, select: true);
    await _settle(tester);
    await _rightClick(tester, find.byKey(const ValueKey('held:settings')));
    expect(find.text('Group with…'), findsOneWidget);
    expect(find.text('Duplicate session'), findsNothing);
    await _end(tester, rig);
  }, variant: desk);

  testWidgets('a grouped row has the group and pane items on a desktop', (
    tester,
  ) async {
    final rig = await _open(tester);
    final ids = [for (final s in rig.shells) 'terminal:${s.id}:'];
    rig.groups.join(ids[1], ids[0]);
    await _settle(tester);
    await _rightClick(tester, _held(rig.shells.first));
    for (final label in [
      'Close pane',
      'Move pane right',
      'Ungroup',
      'Take out of group',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await tester.tap(find.text('Ungroup'));
    await _settle(tester);
    expect(rig.groups.of(ids[0]), isNull);
    await _end(tester, rig);
  }, variant: desk);

  testWidgets('a phone holds a row for a sheet named for the tab, with no '
      'pane or window items', (tester) async {
    final rig = await _open(tester, size: const Size(400, 800));
    final ids = [for (final s in rig.shells) 'terminal:${s.id}:'];
    rig.groups.join(ids[1], ids[0]);
    ShellScope.showModes(tester.element(find.byType(TabsShell)));
    await _settle(tester);
    // Listed once, under Terminals: not under Open tabs too.
    expect(find.text('Open tabs'), findsNothing);
    expect(_rows.evaluate(), isNotEmpty);

    await tester.longPress(_held(rig.shells.first));
    await _settle(tester);
    expect(
      find.descendant(
        of: find.byType(TuiSheet),
        matching: find.text('my box'),
      ),
      findsOneWidget,
    );
    expect(find.text('Ungroup'), findsOneWidget);
    expect(find.text('Close pane'), findsNothing);
    expect(find.textContaining('Move '), findsNothing);
    await tester.tap(find.text('Ungroup'));
    await _settle(tester);
    expect(rig.groups.of(ids[0]), isNull);
    await _end(tester, rig);
  }, variant: phone);
}
