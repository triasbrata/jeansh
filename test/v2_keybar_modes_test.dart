import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/file_browser_page.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/terminal_page.dart';
import 'package:sshbox/src/ui/v2/files_body.dart';
import 'package:sshbox/src/ui/v2/files_mode.dart';
import 'package:sshbox/src/ui/v2/git_body.dart';
import 'package:sshbox/src/ui/v2/git_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';
import 'package:sshbox/src/ui/v2/terminal_git.dart';

import 'fake_agent_host.dart';
import 'fake_file_browser.dart';

const _host = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
);

/// A shell that says where it is when asked, and has files and commands.
class _Shell
    implements
        SessionTransport,
        TerminalSession,
        CommandCapable,
        FileBrowseCapable {
  _Shell(this.folder);

  /// Null: the host cannot say.
  String? folder;

  /// The probe never answers.
  bool silent = false;
  int asked = 0;

  /// The searches for repositories, over this terminal's own connection.
  final searched = <String>[];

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
  Stream<String> run(String command, {bool pty = false}) {
    // The search for repositories finds none.
    if (command.contains('--show-toplevel')) {
      searched.add(command);
      return const Stream.empty();
    }
    if (!command.startsWith('sh -c ')) return const Stream.empty();
    asked++;
    if (silent) return StreamController<String>().stream;
    final at = folder;
    return at == null
        ? const Stream.empty()
        : Stream.value('sshbox\t42\t1\tbash\t$at');
  }

  @override
  FileBrowser openFileBrowser() => _Browser();

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Browser extends FakeFileBrowser {
  @override
  Future<String> resolveHome() async => '/home/me';

  static const _folders = {
    '/home/me': ['api'],
    '/home/me/api': ['lib', 'test', 'vendor'],
  };

  @override
  Future<List<RemoteEntry>> list(String path) async => [
    for (final name in _folders[path] ?? const <String>[])
      RemoteEntry(
        name: name,
        path: '$path/$name',
        kind: RemoteEntryKind.directory,
      ),
    RemoteEntry(
      name: 'in-${RemotePath.basename(path)}.txt',
      path: '$path/in.txt',
      kind: RemoteEntryKind.file,
    ),
  ];
}

const _workspaces = [
  Workspace(
    id: 'shop',
    name: 'shop',
    projects: [
      AgentProject(id: 'api', name: 'svc', path: '~/api'),
      AgentProject(id: 'deep', name: 'vendor', path: '/home/me/api/vendor'),
      AgentProject(id: 'web', name: 'web', path: '/srv/web'),
    ],
  ),
];

class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final agent = FakeAgentHost();
  final changes = ValueNotifier(0);
  late final home = HomeStore(
    connect: (_, _) async => HomeLink(
      run: agent.run,
      changes: changes,
      isConnected: () => true,
      close: () {},
      browser: _Browser(),
      commands: (_) => const Stream.empty(),
    ),
  );
  late final _Shell shell;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A phone with one terminal up, its shell in [folder]; [read] is whether the
/// sidebar has read the host's [workspaces] before.
Future<_Rig> _open(
  WidgetTester tester, {
  String? folder = '/home/me/api/lib',
  bool read = true,
  List<Workspace> workspaces = _workspaces,
}) async {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    ProfileStore.storageKey: jsonEncode({
      'active': defaultProfileId,
      'profiles': [Profile.personal.toJson()],
    }),
    'sshbox.telemetry.notice': true,
    // A tablet, as a test is by default, keeps its sidebar open.
    V2Shell.dockedKey: true,
    if (read)
      HomeStore.key: jsonEncode({
        'picked': <String, String>{},
        'hosts': {
          _host.id: {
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
  await rig.repository.upsert(_host);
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
          onOpenHost: (_) async {},
        ),
      ),
    ),
  );
  await _settle(tester);
  final shell = rig.shell = _Shell(folder);
  final session = rig.sessions.open(_host, transport: (_, _) => shell);
  await session.connect(secrets: rig.secrets);
  await _settle(tester);
  return rig;
}

/// Takes the window down and lets go of the connection and its timer.
Future<void> _end(WidgetTester tester, _Rig rig) async {
  await tester.pumpWidget(const SizedBox());
  rig.home.dispose();
  await tester.pump(const Duration(seconds: 40));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await _settle(tester);
}

final _files = find.byTooltip('Browse files');
final _git = find.byTooltip('Git');
final _filesMode = find.byKey(FilesModeBody.bodyKey);
final _gitMode = find.byKey(GitModeBody.bodyKey);
final _drawer = find.byType(FileBrowserPage);
final _fileDrawer = find.byTooltip('Open file drawer');
final _gitPanel = find.byWidgetPredicate(
  (w) => w is SidebarAction && w.tooltip == 'Open Git panel',
);

FilesMode _mode(WidgetTester tester) =>
    tester.widget<FilesMode>(find.byType(FilesMode));

void main() {
  testWidgets('a phone terminal\'s Files is the mode screen on its folder, '
      'which opens the drawer too and goes back to it', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _files);
    expect(_filesMode, findsOneWidget);
    expect(_drawer, findsNothing);
    expect(_mode(tester).controller.root, '/home/me/api/lib');
    expect(find.text('in-lib.txt'), findsOneWidget);

    // Back is the terminal it was opened from.
    await _back(tester);
    expect(_filesMode, findsNothing);
    expect(find.byType(TerminalPage).hitTestable(), findsOneWidget);

    // Another folder of the same project: the tree moves, and can go back.
    rig.shell.folder = '/home/me/api/test';
    await _tap(tester, _files);
    expect(_mode(tester).controller.root, '/home/me/api/test');
    expect(_mode(tester).controller.canGoBack, isTrue);

    await _tap(tester, _fileDrawer);
    expect(_filesMode, findsNothing);
    expect(_drawer, findsOneWidget);
    await _end(tester, rig);
  });

  testWidgets('a folder of another project switches the tree to it', (
    tester,
  ) async {
    final rig = await _open(tester);
    for (final (folder, project, file) in [
      ('/home/me/api/lib', 'api', 'in-lib.txt'),
      ('/srv/web/app', 'web', 'in-app.txt'),
      // Back to a tree already read, at the folder it hangs from.
      ('/home/me/api/lib', 'api', 'in-lib.txt'),
    ]) {
      rig.shell.folder = folder;
      await _tap(tester, _files);
      expect(_mode(tester).controller.project?.id, project);
      expect(_mode(tester).controller.root, folder);
      expect(find.text(file), findsOneWidget);
      await _back(tester);
    }
    await _end(tester, rig);
  });

  testWidgets('the deepest project holding the folder is shown', (
    tester,
  ) async {
    final rig = await _open(tester, folder: '/home/me/api/vendor');
    await _tap(tester, _files);
    expect(rig.home.project?.id, 'deep');
    expect(_mode(tester).controller.root, '/home/me/api/vendor');
    await _end(tester, rig);
  });

  testWidgets('a phone terminal\'s Git is the mode screen on its project, '
      'which opens the Git tab too', (tester) async {
    final rig = await _open(tester, folder: '/srv/web/app');
    await _tap(tester, _git);
    expect(_gitMode, findsOneWidget);
    expect(rig.home.project?.id, 'web');

    await _tap(tester, _gitPanel);
    expect(_gitMode, findsNothing);
    expect(rig.sessions.activeKind, TabKind.git);
    await _end(tester, rig);
  });

  testWidgets('a mode picked from the bar is no longer the terminal\'s', (
    tester,
  ) async {
    final rig = await _open(tester);
    await _tap(tester, _files);
    expect(_fileDrawer, findsOneWidget);
    await _tap(tester, find.bySemanticsLabel('Git mode'));
    expect(_gitPanel, findsNothing);
    await _tap(tester, find.bySemanticsLabel('Files mode'));
    expect(_fileDrawer, findsNothing);
    await _end(tester, rig);
  });

  testWidgets('a folder in no project keeps the drawer and the Git tab', (
    tester,
  ) async {
    final rig = await _open(tester, folder: '/etc');
    await _tap(tester, _files);
    expect(_filesMode, findsNothing);
    expect(_drawer, findsOneWidget);
    Navigator.of(tester.element(_drawer)).pop();
    await _settle(tester);

    await _tap(tester, _git);
    expect(_gitMode, findsNothing);
    expect(rig.sessions.activeKind, TabKind.git);
    // The shared list, on this terminal's machine and folder.
    final list = tester.widget<GitMode>(
      find.descendant(
        of: find.byType(TerminalGit),
        matching: find.byType(GitMode),
      ),
    );
    expect(list.hostName, 'my box');
    expect(list.projects.single.controller.folder, '/etc');
    expect(rig.shell.searched.single, contains("w='\\''/etc'\\''"));
    expect(find.text('Not a Git repository'), findsOneWidget);
    await _end(tester, rig);
  });

  testWidgets('a host with no workspace shows its terminal\'s folder on the '
      'mode screens', (tester) async {
    final rig = await _open(tester, workspaces: const []);
    await _tap(tester, _files);
    expect(_filesMode, findsOneWidget);
    expect(find.text('in-lib.txt'), findsOneWidget);
    await _tap(tester, _fileDrawer);
    expect(_drawer, findsOneWidget);
    Navigator.of(tester.element(_drawer)).pop();
    await _settle(tester);

    await _tap(tester, _git);
    expect(_gitMode, findsOneWidget);
    await _tap(tester, _gitPanel);
    expect(rig.sessions.activeKind, TabKind.git);
    await _end(tester, rig);
  });

  testWidgets('a host never read is not asked its folder', (tester) async {
    final rig = await _open(tester, read: false);
    // The tab's own title asks too, so what counts is what the tap adds.
    final before = rig.shell.asked;
    await _tap(tester, _files);
    expect(rig.shell.asked, before);
    expect(_filesMode, findsNothing);
    expect(_drawer, findsOneWidget);
    await _end(tester, rig);
  });

  testWidgets('a host that cannot say its folder keeps the drawer', (
    tester,
  ) async {
    final rig = await _open(tester, folder: null);
    await _tap(tester, _files);
    expect(_filesMode, findsNothing);
    expect(_drawer, findsOneWidget);
    await _end(tester, rig);
  });

  testWidgets('a folder probe that never answers gives the drawer', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.shell.silent = true;
    await _tap(tester, _files);
    await tester.pump(const Duration(seconds: 3));
    await _settle(tester);
    expect(_filesMode, findsNothing);
    expect(_drawer, findsOneWidget);
    await _end(tester, rig);
  });
}
