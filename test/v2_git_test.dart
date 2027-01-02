import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_install.dart';
import 'package:sshbox/src/agent/agent_files.dart' show ChangedFile;
import 'package:sshbox/src/agent/agent_layout.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/git/git_repo.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/local_process.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/session/tmux.dart';
import 'package:sshbox/src/ui/v2/terminal_git.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/terminal_page.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/agent_tab.dart';
import 'package:sshbox/src/ui/v2/files_mode.dart' show FilesMode;
import 'package:sshbox/src/ui/v2/shell_scope.dart';
import 'package:sshbox/src/ui/v2/files_body.dart';
import 'package:sshbox/src/ui/v2/files_controller.dart';
import 'package:sshbox/src/ui/v2/followed_shell.dart';
import 'package:sshbox/src/ui/v2/git_body.dart';
import 'package:sshbox/src/ui/v2/git_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/machine_picker.dart';
import 'package:sshbox/src/ui/v2/palette.dart';
import 'package:sshbox/src/ui/v2/right_panel.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'fake_agent_host.dart';
import 'fake_file_browser.dart';
import 'support/panel_tab.dart';

const mine = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
  agentMode: true,
);

/// A host whose git is this machine's, in a folder of the test's own, behind
/// a real shell, so what the sidebar asks is what git would be asked.
class _Host extends ChangeNotifier {
  _Host(this.sandbox)
    : env = {
        'HOME': sandbox.path,
        'XDG_CONFIG_HOME': sandbox.path,
        'GIT_CONFIG_NOSYSTEM': '1',
      };

  final Directory sandbox;
  final Map<String, String> env;
  final agent = FakeAgentHost();
  final asked = <String>[];
  bool up = true;

  /// The git commands under way, held ones among them, and the most at once.
  int live = 0;
  int most = 0;

  /// Run ahead of each command, to hold or to fail some of them.
  Future<void> Function(String command)? before;

  /// Keeps a push from finishing until it is completed.
  Completer<void>? holdPush;

  /// The same, for a read of the status.
  Completer<void>? holdStatus;

  /// The same, for a content search.
  Completer<void>? holdSearch;

  /// The folder a terminal's shell says it is in, by terminal; none where the
  /// host cannot say.
  final cwd = <_Term, String>{};

  /// Keeps a shell from saying where it is until it is completed.
  Completer<void>? holdCwd;

  /// Whether a folder can be listed.
  bool unreadable = false;

  Stream<String> lines(String command) async* {
    asked.add(command);
    final counted = command.contains('git ') ? 1 : 0;
    live += counted;
    if (live > most) most = live;
    try {
      yield* _lines(command);
    } finally {
      live -= counted;
    }
  }

  Stream<String> _lines(String command) async* {
    await before?.call(command);
    if (command.contains("'push'")) await holdPush?.future;
    if (command.contains("'status'")) await holdStatus?.future;
    if (command.contains('--exclude=.git')) await holdSearch?.future;
    _running++;
    try {
      final process = await Process.start(
        'sh',
        ['-c', command],
        workingDirectory: sandbox.path,
        environment: env,
      );
      yield* process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter());
    } finally {
      _running--;
    }
  }

  void drop() {
    up = false;
    notifyListeners();
  }

  void back() {
    up = true;
    notifyListeners();
  }

  String path(String name) => '${sandbox.path}/$name';

  /// Git, for the test's own setting up; plain Dart IO, so call it from
  /// `tester.runAsync` once the widgets are up.
  String git(String dir, List<String> args) {
    final result = Process.runSync(
      'git',
      args,
      workingDirectory: path(dir),
      environment: env,
    );
    if (result.exitCode != 0) {
      // The exit code too: git has once failed here saying nothing, which
      // only a signal (a code below 0) would explain.
      fail(
        'git ${args.join(' ')}: exit ${result.exitCode} '
        '${result.stdout}${result.stderr}',
      );
    }
    return (result.stdout as String).trim();
  }

  void write(String file, String text) => File(path(file))
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  String read(String file) => File(path(file)).readAsStringSync();

  void commit(String dir, String file, String text) {
    write('$dir/$file', text);
    git(dir, ['add', '--all']);
    git(dir, ['commit', '--quiet', '-m', 'edit $file']);
  }

  /// [count] more commits on [dir]'s main, each a line in `n.txt`, made by
  /// one fast-import: a commit at a time is two git processes each, which a
  /// busy machine does not finish within a test's time.
  void history(String dir, int count) {
    final stream = StringBuffer();
    for (var i = 1; i <= count; i++) {
      final message = 'edit n.txt $i\n';
      final text = '$i\n';
      stream
        ..write('commit refs/heads/main\n')
        ..write('committer Ada <ada@example.com> ${1700000000 + i} +0000\n')
        ..write('data ${message.length}\n$message')
        ..write(i == 1 ? 'from refs/heads/main^0\n' : '')
        ..write('M 100644 inline n.txt\n')
        ..write('data ${text.length}\n$text\n');
    }
    write('history', stream.toString());
    final result = Process.runSync(
      'sh',
      ['-c', 'git fast-import --quiet < ../history'],
      workingDirectory: path(dir),
      environment: env,
    );
    if (result.exitCode != 0) {
      fail('git fast-import: exit ${result.exitCode} ${result.stderr}');
    }
    // fast-import moves the branch alone.
    git(dir, ['reset', '--quiet', '--hard']);
  }

  void repository(String name) {
    Directory(path(name)).createSync(recursive: true);
    git(name, ['init', '--quiet', '--initial-branch=main']);
    git(name, ['config', 'user.name', 'Ada']);
    git(name, ['config', 'user.email', 'ada@example.com']);
    commit(name, 'limiter.go', 'one\ntwo\n');
  }

  /// `api`, a clone of a bare `origin.git`, and `theirs`, another.
  void cloned() {
    repository('seed');
    git('seed', ['clone', '--quiet', '--bare', '.', path('origin.git')]);
    for (final name in ['api', 'theirs']) {
      git('seed', ['clone', '--quiet', path('origin.git'), path(name)]);
      git(name, ['config', 'user.name', 'Ada']);
      git(name, ['config', 'user.email', 'ada@example.com']);
    }
  }

  /// The workspace read from the host, with a project of each name at its
  /// folder.
  void projects(Map<String, String> folders) {
    agent.files['shop'] = {
      'v': 2,
      'id': 'shop',
      'name': 'shop',
      'projects': [
        for (final MapEntry(:key, :value) in folders.entries)
          {'id': key, 'name': key, 'path': value, 'tabs': <Object>[]},
      ],
      'updated': 'u0',
      'by': 'x',
    };
  }

  /// The workspace read from the host: one project, at [folder].
  void workspace({String? folder, bool project = true}) {
    agent.files['shop'] = {
      'v': 2,
      'id': 'shop',
      'name': 'shop',
      'projects': [
        if (project)
          {
            'id': 'api',
            'name': 'svc',
            'path': folder ?? path('api'),
            'tabs': <Object>[],
          },
      ],
      'updated': 'u0',
      'by': 'x',
    };
  }
}

/// A terminal whose host runs commands, so its Git button is alive.
class _Term implements SessionTransport, TerminalSession, CommandCapable {
  _Term(this.host);

  final _Host host;

  /// What was run over this terminal's own connection.
  final ran = <String>[];

  @override
  final status = ValueNotifier(SessionStatus.connected);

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
  Stream<String> get output => const Stream.empty();

  @override
  Stream<String> run(String command, {bool pty = false}) async* {
    ran.add(command);
    // The script asking a shell where it is, which wants a /proc.
    if (command.contains('SSH_CONNECTION')) {
      await host.holdCwd?.future;
      if (host.cwd[this] case final folder?) {
        yield 'sshbox\t1\t1\tzsh\t$folder';
      }
      return;
    }
    yield* host.lines(command);
  }

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// The same host's folders, read as they are on disk.
class _Disk extends FakeFileBrowser {
  _Disk(this.host);

  final _Host host;

  @override
  Future<String> resolveHome() async => host.sandbox.path;

  @override
  Future<List<RemoteEntry>> list(String path) async {
    if (host.unreadable) {
      throw const FileBrowserException('Permission denied.');
    }
    final found = Directory(path).listSync()
      ..sort((a, b) {
        final folders = (a is Directory ? 0 : 1) - (b is Directory ? 0 : 1);
        return folders != 0 ? folders : a.path.compareTo(b.path);
      });
    return [
      for (final entity in found)
        RemoteEntry(
          name: RemotePath.basename(entity.path),
          path: entity.path,
          kind: entity is Directory
              ? RemoteEntryKind.directory
              : RemoteEntryKind.file,
        ),
    ];
  }
}

/// A terminal whose host can be browsed too.
class _Browsing extends _Term implements FileBrowseCapable {
  _Browsing(super.host);

  @override
  FileBrowser openFileBrowser() => _Disk(host);
}

/// A shell whose folder is free to ask for, counting how it was asked.
class _Free extends LiveSession {
  _Free({this.inTmux = false}) : super(host: mine);

  final bool inTmux;
  String where = '/a';
  int folders = 0;
  int asked = 0;

  @override
  bool get folderReadsFree => true;

  @override
  TmuxSession? get tmux => inTmux ? _FakeTmux() : null;

  @override
  Future<Foreground?> foreground() async {
    folders++;
    return (shellInForeground: true, program: 'zsh', cwd: where);
  }

  @override
  Future<ForegroundCommand?> foregroundCommand() async {
    asked++;
    return (
      shellInForeground: true,
      program: 'zsh',
      cwd: where,
      argv: null,
      exact: true,
    );
  }
}

class _FakeTmux extends Fake implements TmuxSession {}

/// A shell that is up and says nothing, for a tab to sit beside.
class _Up implements SessionTransport {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Rig {
  _Rig(this.host);

  final _Host host;
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final shell = V2ShellController();
  final opened = <GitDiff>[];

  /// What Git's terminal button asked for, and the tab answered with.
  final terminals = <(String host, String folder, int? tab)>[];
  bool reachable = true;
  int connects = 0;

  /// Whether this computer is a host here, as on a desktop.
  bool machine = false;

  /// Keeps a connection from being made until it is completed.
  Completer<void>? holdConnect;

  late final home = HomeStore(
    machine: (id) => machine ? localAgentHost() : null,
    connect: (context, profile) async {
      connects++;
      await holdConnect?.future;
      if (!reachable) return null;
      host.up = true;
      return HomeLink(
        run: host.agent.run,
        changes: host,
        isConnected: () => host.up,
        close: () {},
        device: 'here',
        commands: host.lines,
        browser: _Disk(host),
      );
    },
  );

  /// The window, its sidebar on the machine rather than on Home.
  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: V2Shell(
          controller: shell,
          repository: repository,
          secrets: secrets,
          sessions: sessions,
          tabs: tabs,
          onOpenHost: (_) async {},
          onDeleteProfile: (_) async {},
          home: home,
          onOpenFile: (_, _, {line, highlight}) {},
          onOpenDiff: (_, diff) => opened.add(diff),
          onOpenGitTerminal: (host, folder, tab) async {
            terminals.add((host.id, folder, tab));
            return tab ?? terminals.length * 7;
          },
          onOpenAgent: (_, _) {},
          child: TabsShell(
            controller: tabs,
            repository: repository,
            secrets: secrets,
            sessions: sessions,
            onOpenHost: (_) async {},
          ),
        ),
      ),
    );
    shell.showPlace();
    await tester.pump();
  }
}

/// Commands started and not yet done.
int _running = 0;

/// Lets the host's commands run, which take real time, until none has for
/// [quiet] rounds and the widgets have caught up with what they said.
Future<void> _settle(WidgetTester tester, [int quiet = 20]) async {
  var still = 0;
  for (var i = 0; i < 1500 && still < quiet; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    still = _running == 0 ? still + 1 : 0;
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _settle(tester);
}

Finder _in(String text) => find.descendant(
  of: find.byKey(GitModeBody.bodyKey),
  matching: find.text(text),
);

Finder _named(Pattern label) => find.bySemanticsLabel(label);

/// [text] in the sidebar's Home, the terminal's header aside.
Finder _inHome(String text) =>
    find.descendant(of: find.byType(HomeMode), matching: find.text(text));

/// A button of the dialog open over the page.
Finder _dialogButton(String label) => find.descendant(
  of: find.byType(TuiDialog),
  matching: find.bySemanticsLabel(label),
);

Finder _row(String label) => find.byWidgetPredicate(
  (w) => w is SidebarRow && w.label == label,
  description: 'row $label',
);

bool _enabled(WidgetTester tester, String label) =>
    tester
        .widget<TuiButton>(
          find.byWidgetPredicate((w) => w is TuiButton && w.label == label),
        )
        .onPressed !=
    null;

/// The window made a phone's, on its Git mode.
Future<void> _phone(WidgetTester tester) async {
  // Off the tab the panel stood beside: a phone's modes are Home's.
  tester.widget<V2Shell>(find.byType(V2Shell)).sessions.select(null);
  tester.view.physicalSize = const Size(400, 800);
  await _settle(tester);
  await _tap(tester, _named('Git mode'));
}

Finder _button(String label) =>
    find.byWidgetPredicate((w) => w is TuiButton && w.label == label);

Finder _action(String tooltip) =>
    find.byWidgetPredicate((w) => w is SidebarAction && w.tooltip == tooltip);

/// How tall a button is, all of it taking the tap: a finger needs 44.
double _height(WidgetTester tester, Finder finder) =>
    tester.getSize(finder).height;

Finder _inSheet(String text) =>
    find.descendant(of: find.byType(BottomSheet), matching: find.text(text));

Future<void> _rightClick(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  final mouse = await tester.startGesture(
    tester.getCenter(finder),
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await mouse.up();
  await mouse.removePointer();
  await _settle(tester, 15);
}

/// Opens a section's ⋮ menu, the [at]th, and picks [item] from it, on a
/// desktop or a phone.
Future<void> _menu(WidgetTester tester, String item, {int at = 0}) async {
  await _tap(tester, _action('Git actions').at(at));
  await _tap(tester, find.text(item));
}

/// The row of the change to [path]; the last, what is not staged, where both
/// lists have one.
Finder _change(String path) {
  final cut = path.lastIndexOf('/');
  return find
      .byWidgetPredicate(
        (w) =>
            w is SidebarRow &&
            w.git != null &&
            w.tree == null &&
            w.label == path.substring(cut + 1) &&
            w.detail == (cut > 0 ? path.substring(0, cut) : null),
        description: 'change $path',
      )
      .last;
}

/// Taps [tooltip] on the row of [path], which the pointer on the row shows.
Future<void> _onRow(WidgetTester tester, String path, String tooltip) async {
  await tester.ensureVisible(_change(path));
  await tester.pump();
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: tester.getCenter(_change(path)));
  await tester.pump();
  await tester.tap(_action(tooltip));
  await mouse.removePointer();
  await _settle(tester);
}

Future<void> _stage(WidgetTester tester, String path) =>
    _onRow(tester, path, 'Stage $path');

/// The [at]th Sync button, as what it shows: `↑ahead ↓behind`.
String _counts(WidgetTester tester, {int at = 0}) {
  final button = tester.widget<TuiSyncButton>(
    find.byType(TuiSyncButton).at(at),
  );
  return '↑${button.ahead} ↓${button.behind}';
}

/// The header of the section called [name], among several.
Finder _section(String name) => find.byWidgetPredicate(
  (w) => w is TuiRepoHeader && w.name == name,
  description: 'section $name',
);

bool _opened(WidgetTester tester, String name) =>
    tester.widget<TuiRepoHeader>(_section(name)).open;

Finder _inSection(String name, Finder what) =>
    find.descendant(of: _section(name), matching: what);

/// Folds or unfolds the section called [name].
Future<void> _fold(WidgetTester tester, String name) =>
    _tap(tester, _inSection(name, find.text(name)));

/// The diff tab's own command, run.
Future<String> _read(WidgetTester tester, GitDiff diff) async =>
    (await tester.runAsync(diff.read))!;

/// The window on the sidebar's Git mode, over a sandbox [before] fills.
Future<_Rig> _open(
  WidgetTester tester, {
  required void Function(_Host host) before,
  bool connect = true,
  bool hosts = true,
  bool holdConnect = false,
  bool reachable = true,
  HostProfile Function(_Host host)? saved,
  bool machine = false,
  bool all = false,
}) async {
  tester.view.physicalSize = const Size(1200, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  // The panel opens on Git, so that Files reads nothing a test did not ask.
  SharedPreferences.setMockInitialValues({
    'sshbox.telemetry.notice': true,
    // A tablet, as a test is by default, keeps its sidebar open.
    V2Shell.dockedKey: true,
    RightPanelController.tabKey: 'git',
  });
  // A host that has had jeansh-agent put on it, as one in use.
  await agentConsent.load();
  await agentConsent.record('mine', '1.2.3');
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  final temp = Directory.systemTemp.createTempSync('v2-git');
  final sandbox = Directory(temp.resolveSymbolicLinksSync());
  addTearDown(() => sandbox.deleteSync(recursive: true));
  final host = _Host(sandbox);
  _running = 0;
  before(host);
  final rig = _Rig(host);
  addTearDown(rig.sessions.closeAll);
  if (hosts) await rig.repository.upsert(saved?.call(host) ?? mine);
  if (holdConnect) rig.holdConnect = Completer<void>();
  rig.reachable = reachable;
  rig.machine = machine;
  await rig.show(tester);
  await _settle(tester, 5);
  if (connect) {
    // The sidebar's button connects and reads the workspace.
    await _tap(tester, find.text('Open folder'));
  }
  if (hosts) {
    aTabBeside(rig.sessions, mine);
    await _settle(tester);
    await _side(tester, 'Git');
    await _settle(tester);
  }
  if (all) {
    // The sidebar's All projects, which is every repository.
    rig.home.pickAllProjects();
    await _settle(tester);
  }
  return rig;
}

Finder _inPanel(Finder matching) =>
    find.descendant(of: find.byKey(RightPanel.panelKey), matching: matching);

Finder _inGit(Finder matching) =>
    find.descendant(of: find.byKey(GitModeBody.bodyKey), matching: matching);

Finder _panelTab(String label) =>
    find.descendant(of: find.byType(TuiPanelTabs), matching: _button(label));

/// Opens the right panel, where it is shut, on [tab].
Future<void> _side(WidgetTester tester, String tab) async {
  final open = _named(RightPanelButton.open);
  if (open.evaluate().isNotEmpty) await _tap(tester, open);
  await _tap(tester, _panelTab(tab));
}

/// Takes the window down and lets go of the connection and its timer.
Future<void> _end(WidgetTester tester, _Rig rig) async {
  await tester.pumpWidget(const SizedBox());
  rig.home.dispose();
  await tester.pump(const Duration(seconds: 40));
}

/// A project with one file staged and one changed, in a clone of a remote.
void _changes(_Host host) {
  host.cloned();
  host.write('api/limiter_test.go', 'a\nb\nc\n');
  host.git('api', ['add', 'limiter_test.go']);
  host.write('api/limiter.go', 'one\ntwo!\nthree\n');
  host.workspace(folder: '~/api');
}

/// The sidebar's field, saying [words].
Finder _at(String words) => find.byWidgetPredicate(
  (w) => w is PlaceField && [w.machine, ?w.workspace].join(' › ') == words,
  description: 'field $words',
);

/// The lists of an agent that changed `limiter.go` in [root] and read
/// `notes.md`.
class _Pane implements AgentPaneSource {
  _Pane(this.root);

  final String root;
  final opened = <String>[];

  @override
  final ValueNotifier<int> paneChanges = ValueNotifier(0);

  @override
  bool hasAgent(String wsId, String tabId) => true;

  @override
  AgentPane? agentPane(String workspaceId, String tabId) => AgentPane(
    subAgents: const [],
    changed: [ChangedFile(path: '$root/limiter.go')],
    read: ['$root/notes.md'],
    root: root,
    onOpenSub: (_) {},
    onStop: (_) {},
    onOpenAgent: (_) {},
    onOpenPeer: (_) {},
    onDiff: (_) {},
    onOpen: opened.add,
  );
}

void main() {
  testWidgets('a squeezed branch chip gives up its pictures before the '
      'name', (tester) async {
    Future<(int, int)> pictures(double width) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: const TuiBranchChip(
                  name: 'main',
                  marks: '*',
                  label: 'Branch main',
                  style: TuiBranchChipStyle.compact,
                ),
              ),
            ),
          ),
        ),
      );
      return (
        find.byIcon(Icons.account_tree_outlined).evaluate().length,
        find.byIcon(Icons.keyboard_arrow_down).evaluate().length,
      );
    }

    expect(await pictures(120), (1, 1));
    expect(await pictures(80), (0, 1));
    // A folded header's room in a sidebar 256 wide.
    expect(await pictures(58), (0, 0));
  });

  testWidgets('shows the branch, what is staged and changed with their lines, '
      'and the history; a change opens its diff', (tester) async {
    final rig = await _open(tester, before: _changes);

    expect(_in('Git · svc'), findsOneWidget);
    expect(_named('Branch main'), findsOneWidget);
    // A screen reader can open the menu too.
    expect(
      tester.getSemantics(_named('Branch main')),
      isSemantics(hasTapAction: true, isButton: true),
    );
    // In step with the remote: the arrows alone, no count of nothing.
    expect(_counts(tester), '↑0 ↓0');
    expect(find.text('0↑'), findsNothing);
    expect(find.text('0↓'), findsNothing);
    expect(_named('Push'), findsNothing);
    expect(_named('Pull'), findsNothing);
    expect(_action('Refresh'), findsNothing);
    expect(_row('Staged Changes (1)'), findsOneWidget);
    expect(_row('Changes (1)'), findsOneWidget);
    expect(_row('limiter_test.go'), findsOneWidget);
    expect(_in('+3'), findsOneWidget);
    expect(find.textContaining('+2 -1', findRichText: true), findsOneWidget);
    expect(_named(RegExp('Added')), findsOneWidget);
    expect(_named(RegExp('Modified')), findsOneWidget);
    // History is the menu's.
    expect(_in('HISTORY'), findsNothing);
    await _menu(tester, 'History');
    expect(_in('HISTORY'), findsOneWidget);
    expect(_row('edit limiter.go'), findsOneWidget);
    expect(find.textContaining('· you ·'), findsOneWidget);

    await _tap(tester, _row('limiter.go'));
    expect(rig.opened.last.title, 'limiter.go · diff');
    expect(await _read(tester, rig.opened.last), contains('+two!'));
    await _tap(tester, _row('limiter_test.go'));
    expect(rig.opened.last.title, 'limiter_test.go · staged diff');
    await _tap(tester, _row('edit limiter.go'));
    expect(rig.opened.last.title, matches(r'^[0-9a-f]{7,} · diff$'));
    expect(rig.opened.last.subtitle, 'edit limiter.go · 1 file · +2 −0');
    expect(await _read(tester, rig.opened.last), contains('+two'));

    // A section shuts and opens.
    // By its name: Stage All has the right of the row.
    await _tap(tester, _in('Changes (1)'));
    expect(_row('limiter.go'), findsNothing);
    await _tap(tester, _in('Changes (1)'));
    expect(_row('limiter.go'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('an agent’s Open in Git shows the mode on its project, with the '
      'file’s diff', (tester) async {
    final rig = await _open(tester, before: _changes);
    // From a shut panel, as the agent's window leaves the tabs window.
    await _tap(tester, _named(RightPanelButton.shut));
    expect(find.byKey(GitModeBody.bodyKey).hitTestable(), findsNothing);

    Future<bool> ask(String project, String? file) async {
      bool? shown;
      unawaited(
        rig.shell.openGit('mine', 'shop', project, file).then((v) => shown = v),
      );
      await _settle(tester);
      return shown!;
    }

    expect(await ask('api', 'limiter.go'), isTrue);
    expect(find.byKey(GitModeBody.bodyKey).hitTestable(), findsOneWidget);
    expect(rig.opened.map((d) => d.title), ['limiter.go · diff']);
    // One only staged shows what is staged.
    expect(await ask('api', 'limiter_test.go'), isTrue);
    expect(rig.opened.last.title, 'limiter_test.go · staged diff');
    // Nothing left to show of it: the mode alone.
    expect(await ask('api', 'gone.go'), isTrue);
    expect(await ask('api', null), isTrue);
    expect(rig.opened, hasLength(2));
    // A new folder, which the agent's list names, is opened.
    rig.host.write('api/fresh/inside.go', 'new\n');
    expect(await ask('api', 'fresh'), isTrue);
    expect(_row('inside.go'), findsOneWidget);
    // And a file in one, which a host listing every file names itself.
    rig.host.write('api/newer/deep/made.go', 'new\n');
    expect(await ask('api', 'newer/deep/made.go'), isTrue);
    expect(_change('deep/made.go'), findsOneWidget);
    expect(rig.opened.last.title, 'made.go · diff');
    // A project this host's workspace no longer has.
    expect(await ask('other', 'limiter.go'), isFalse);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('an untracked folder is one row with its number of files, whose '
      'files are asked for when it is opened', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.write('api/my deps/a.js', 'a\n');
        host.write('api/my deps/lib/b.js', 'b\n');
        host.write('api/new.go', 'new\n');
        host.workspace();
      },
    );
    // The command that lists a folder's files, as against counting them.
    bool listed() => rig.host.asked.any((c) => c.contains("'ls-files' '-z'"));
    int badge() => tester
        .widget<TuiCountBadge>(
          find.descendant(
            of: _row('my deps/'),
            matching: find.byType(TuiCountBadge),
          ),
        )
        .count;

    expect(badge(), 2);
    expect(_row('Changes (3)'), findsOneWidget);
    expect(_row('a.js'), findsNothing);
    expect(listed(), isFalse);

    await _tap(tester, _row('my deps/'));
    expect(listed(), isTrue);
    expect(_row('a.js'), findsOneWidget);
    expect(_change('lib/b.js'), findsOneWidget);
    // A file in it is a change like any other.
    await _tap(tester, _row('a.js'));
    expect(rig.opened.single.title, 'a.js · diff');

    // A refresh asks again, and the folder is still open.
    rig.host.write('api/my deps/c.js', 'c\n');
    await _tap(tester, _action('Git actions'));
    await _tap(tester, find.text('Refresh'));
    expect(badge(), 3);
    expect(_row('c.js'), findsOneWidget);
    expect(_row('Changes (4)'), findsOneWidget);

    // So is it when the mode has been away.
    await _side(tester, 'Files');
    await _side(tester, 'Git');
    expect(_row('c.js'), findsOneWidget);

    await _tap(tester, _row('my deps/'));
    expect(_row('c.js'), findsNothing);
    expect(badge(), 3);

    // The question names the folder and how much is in it.
    await _rightClick(tester, _row('my deps/'));
    await _tap(tester, find.text('Discard my deps/ (3 files)…'));
    expect(find.text('Discard my deps/ (3 files)?'), findsOneWidget);
    await _tap(tester, _named('Cancel'));
    expect(File(rig.host.path('api/my deps/a.js')).existsSync(), isTrue);

    await _rightClick(tester, _row('my deps/'));
    await _tap(tester, find.text('Stage my deps/ (3 files)'));
    expect(_row('Staged Changes (3)'), findsOneWidget);
    expect(_row('my deps/'), findsNothing);
    expect(
      rig.host.git('api', ['diff', '--staged', '--name-only']).split('\n'),
      hasLength(3),
    );

    // Another folder, thrown away whole.
    rig.host.write('api/tmp/x', 'x');
    await _tap(tester, _action('Git actions'));
    await _tap(tester, find.text('Refresh'));
    await _rightClick(tester, _row('tmp/'));
    await _tap(tester, find.text('Discard tmp/ (1 file)…'));
    await _tap(tester, _named('Discard'));
    expect(_row('tmp/'), findsNothing);
    expect(Directory(rig.host.path('api/tmp')).existsSync(), isFalse);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a name of one letter is listed, changed, staged, new or in an '
      'opened folder', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.commit('api', 't', 't\n');
        host.commit('api', 's', 's\n');
        host.write('api/t', 'edited\n');
        host.write('api/s', 'edited\n');
        host.git('api', ['add', 's']);
        host.write('api/x', 'x\n');
        host.write('api/d/y', 'y\n');
        host.workspace();
      },
    );
    await _tap(tester, _row('d/'));
    for (final name in ['t', 's', 'x', 'y']) {
      expect(_row(name), findsOneWidget, reason: name);
    }
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a folder is counted as the question is asked, again as it is '
      'answered, and as it is opened', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.write('api/out/aa', 'a');
        host.workspace();
      },
    );
    Future<void> ask() async {
      await _rightClick(tester, _row('out/'));
      await _tap(tester, find.textContaining('Discard out/ ('));
    }

    rig.host.write('api/out/later', 'precious');
    await ask();
    expect(find.text('Discard out/ (2 files)?'), findsOneWidget);
    rig.host.write('api/out/while-asked', 'precious');
    await _tap(tester, _named('Discard'));
    // Nothing went, and it is asked again.
    expect(find.text('Discard out/ (3 files)?'), findsOneWidget);
    expect(find.textContaining('has changed since'), findsOneWidget);
    expect(File(rig.host.path('api/out/aa')).existsSync(), isTrue);
    await _tap(tester, _named('Cancel'));
    expect(_row('Changes (3)'), findsOneWidget);

    rig.host.write('api/out/more', 'm');
    await _tap(tester, _row('out/'));
    expect(_row('Changes (4)'), findsOneWidget);

    await ask();
    await _tap(tester, _named('Discard'));
    expect(Directory(rig.host.path('api/out')).existsSync(), isFalse);
    expect(_row('out/'), findsNothing);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a discard says which repositories it keeps, and names those it '
      'deletes', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.write('api/out/aa', 'a');
        host.repository('api/out/inner');
        host.git('api/out', ['init', '--quiet', '--bare', 'mirror.git']);
        host.write('api/out/wt/.git', 'gitdir: /gone/x\n');
        host.repository('api/only/inner');
        host.workspace();
      },
    );
    shownToasts.clear();
    await _rightClick(tester, _row('only/'));
    await _tap(tester, find.text('Discard only/ (1 repository)…'));
    expect(
      shownToasts.single,
      'Nothing to discard in only/. Kept, as repositories of their own: '
      'only/inner/.',
    );
    expect(_named('Discard'), findsNothing);

    await _rightClick(tester, _row('out/'));
    await _tap(tester, find.textContaining('Discard out/ ('));
    for (final said in [
      'Kept, as repositories of their own: out/inner/.',
      'a bare repository: out/mirror.git/.',
      'git cannot read: out/wt/.',
    ]) {
      expect(find.textContaining(said), findsOneWidget, reason: said);
    }
    await _tap(tester, _named('Discard'));
    expect(File(rig.host.path('api/out/aa')).existsSync(), isFalse);
    expect(
      Directory(rig.host.path('api/out/mirror.git')).existsSync(),
      isFalse,
    );
    expect(Directory(rig.host.path('api/out/inner')).existsSync(), isTrue);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a discard confirmed after Git has moved to another repository '
      'does nothing', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.repository('web');
        for (final repo in ['api', 'web']) {
          host.write('$repo/loose', 'l');
          host.write('$repo/out/aa', 'a');
        }
        host.workspace();
      },
    );
    final git = tester
        .widget<GitMode>(find.byType(GitMode))
        .projects
        .first
        .controller;
    bool all() => [
      for (final file in ['api/loose', 'api/out/aa', 'web/loose', 'web/out/aa'])
        File(rig.host.path(file)).existsSync(),
    ].every((there) => there);

    for (final (row, item) in [
      ('loose', 'Discard changes…'),
      ('out/', 'Discard out/ (1 file)…'),
    ]) {
      shownToasts.clear();
      await _rightClick(tester, _row(row));
      await _tap(tester, find.text(item));
      git.moveTo(rig.host.path('web'));
      await _settle(tester);
      await _tap(tester, _named('Discard'));
      expect(shownToasts, [GitModeController.moved], reason: row);
      expect(all(), isTrue, reason: row);
      git.moveTo(rig.host.path('api'));
      await _settle(tester);
    }
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('stages, unstages and commits; the message is kept when the mode '
      'is left, and the new commit is marked in History', (tester) async {
    final rig = await _open(tester, before: _changes);
    await _menu(tester, 'History');

    await _tap(tester, _named('Unstage limiter_test.go'));
    expect(_row('Staged Changes (1)'), findsNothing);
    expect(_row('Changes (2)'), findsOneWidget);
    expect(_enabled(tester, 'Commit'), isFalse);
    await _stage(tester, 'limiter.go');
    await _stage(tester, 'limiter_test.go');
    expect(_row('Staged Changes (2)'), findsOneWidget);
    expect(_row('Changes (2)'), findsNothing);
    expect(_enabled(tester, 'Commit 2 files'), isFalse);

    await tester.enterText(find.byType(TextField), 'Add a limiter');
    await tester.pump();
    expect(_enabled(tester, 'Commit 2 files'), isTrue);

    // Away, where there is no panel (#1138), and back.
    await _tap(tester, _named('Home').first);
    expect(find.byKey(RightPanel.panelKey), findsNothing);
    aTabBeside(rig.sessions, mine);
    await _settle(tester);
    expect(find.text('Add a limiter'), findsOneWidget);

    shownToasts.clear();
    await _tap(tester, _named('Commit 2 files'));
    final sha = await tester.runAsync(
      () async => rig.host.git('api', ['rev-parse', '--short', 'HEAD']),
    );
    expect(shownToasts, ['Committed $sha']);
    expect(_in('No changes'), findsOneWidget);
    expect(_counts(tester), '↑1 ↓0');
    expect(find.text('1↑'), findsOneWidget);
    expect(find.text('0↓'), findsNothing);
    expect(_enabled(tester, 'Commit'), isFalse);
    expect(tester.widget<SidebarRow>(_row('Add a limiter')).selected, isTrue);

    await _tap(tester, _named('Sync'));
    expect(_counts(tester), '↑0 ↓0');
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Sync pulls then pushes; a push the remote refuses says so, and '
      'the next Sync brings it through', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.cloned();
        host.workspace();
      },
    );
    await tester.runAsync(() async {
      rig.host.commit('theirs', 'theirs.txt', 't\n');
      rig.host.git('theirs', ['push', '--quiet']);
      rig.host.commit('api', 'mine.txt', 'm\n');
    });
    await _menu(tester, 'Refresh');
    expect(_counts(tester), '↑1 ↓1');
    expect(find.text('1↑'), findsOneWidget);
    expect(find.text('1↓'), findsOneWidget);

    // The remote moves after the pull and before the push.
    final held = rig.host.holdPush = Completer<void>();
    await _tap(tester, _named('Sync'));
    expect(_in('Syncing main…'), findsOneWidget);
    expect(
      tester.widget<TuiSyncButton>(find.byType(TuiSyncButton)).onPressed,
      isNull,
    );
    await tester.runAsync(() async {
      rig.host.commit('theirs', 'later.txt', 'l\n');
      rig.host.git('theirs', ['push', '--quiet']);
    });
    held.complete();
    rig.host.holdPush = null;
    await _settle(tester);
    const said = 'Push rejected: the remote has new commits. Pull first.';
    expect(_in(said), findsOneWidget);
    expect(_in('Syncing main…'), findsNothing);

    // The card's own button.
    await _tap(tester, _button('Sync'));
    expect(_in(said), findsNothing);
    expect(_counts(tester), '↑0 ↓0');
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a pull that conflicts says how many files and marks them, and '
      'discarding one is not offered', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.cloned();
        host.commit('theirs', 'limiter.go', 'theirs\n');
        host.git('theirs', ['push', '--quiet']);
        host.commit('api', 'limiter.go', 'mine\n');
        host.workspace();
      },
    );

    await _tap(tester, _named('Sync'));
    expect(_in('Pull stopped: conflicts in 1 file'), findsOneWidget);
    expect(rig.host.asked.where((c) => c.contains("'push'")), isEmpty);
    expect(_named(RegExp('Conflicted')), findsOneWidget);
    expect(_row('Changes (1)'), findsOneWidget);
    expect(rig.host.read('api/limiter.go'), contains('<<<<<<<'));

    await _rightClick(tester, _row('limiter.go'));
    final discard = tester.widget<PopupMenuItem<VoidCallback>>(
      find.ancestor(
        of: find.text('Discard changes…'),
        matching: find.byWidgetPredicate(
          (w) => w is PopupMenuItem<VoidCallback>,
        ),
      ),
    );
    expect(discard.enabled, isFalse);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a change’s menu opens its diff, stages it, and discards it '
      'once confirmed', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.commit('api', 'a/kept', 'k\n');
        host.commit('api', 'b/kept', 'k\n');
        host.write('api/limiter.go', 'edited\n');
        host.write('api/a/note.txt', 'new\n');
        host.write('api/b/note.txt', 'new\n');
        host.workspace();
      },
    );
    // No remote, and two files of one name told apart by their folders.
    final sync = tester.widget<TuiSyncButton>(find.byType(TuiSyncButton));
    expect((sync.label, sync.onPressed), ('No remote', null));
    expect(_row('note.txt'), findsNWidgets(2));
    expect(_in('a'), findsOneWidget);
    expect(_in('b'), findsOneWidget);

    await _rightClick(tester, _row('limiter.go'));
    await _tap(tester, find.text('Open diff'));
    expect(rig.opened.single.title, 'limiter.go · diff');

    await _rightClick(tester, _row('limiter.go'));
    await _tap(tester, find.text('Discard changes…'));
    expect(find.text('Discard changes to limiter.go?'), findsOneWidget);
    expect(find.text('This cannot be undone.'), findsOneWidget);
    await _tap(tester, _named('Cancel'));
    expect(rig.host.read('api/limiter.go'), 'edited\n');

    await _rightClick(tester, _row('limiter.go'));
    await _tap(tester, find.text('Discard changes…'));
    await _tap(tester, _named('Discard'));
    expect(rig.host.read('api/limiter.go'), 'one\ntwo\n');
    expect(_row('limiter.go'), findsNothing);

    // An untracked file is deleted, and the question says so.
    await _rightClick(tester, _row('note.txt').first);
    await _tap(tester, find.text('Discard changes…'));
    expect(
      find.text('The file is deleted. This cannot be undone.'),
      findsOneWidget,
    );
    await _tap(tester, _named('Discard'));
    expect(_row('note.txt'), findsOneWidget);
    expect(File(rig.host.path('api/a/note.txt')).existsSync(), isFalse);

    // A long press opens the same menu, for a touch screen.
    await tester.longPress(_row('note.txt'));
    await _settle(tester, 15);
    expect(find.text('Open diff'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester, 15);

    // What git will not do is said.
    shownToasts.clear();
    rig.host.write('api/.git/index.lock', '');
    await _stage(tester, 'b/note.txt');
    expect(shownToasts.single, contains('index.lock'));
    File(rig.host.path('api/.git/index.lock')).deleteSync();

    // Stage, from the menu; a staged row has none.
    await _rightClick(tester, _row('note.txt'));
    await _tap(tester, find.text('Stage'));
    expect(_row('Staged Changes (1)'), findsOneWidget);
    await _rightClick(tester, _row('note.txt'));
    expect(find.text('Open diff'), findsNothing);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('the branch menu asks before it switches a clean checkout, '
      'refuses one with changes in the repository\'s words, and makes a new '
      'branch', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.git('api', ['branch', 'other']);
        host.write('api/limiter.go', 'edited\n');
        host.workspace();
      },
    );

    await _tap(tester, _named('Branch main'));
    expect(find.text('CURRENT & RECENT'), findsOneWidget);
    expect(find.text('✓'), findsOneWidget);
    await _tap(tester, find.text('other'));
    // Asked first, naming both branches; Cancel changes nothing.
    expect(find.text('Switch from main to other?'), findsOneWidget);
    await _tap(tester, _dialogButton('Cancel'));
    expect(find.text('Switch from main to other?'), findsNothing);
    expect(_named('Branch main'), findsOneWidget);
    expect(rig.host.asked.where((c) => c.contains("'switch'")), isEmpty);
    // Confirmed, the repository refuses with the changes counted, as v1's
    // toast said it.
    await _tap(tester, _named('Branch main'));
    await _tap(tester, find.text('other'));
    await _tap(tester, _dialogButton('Switch'));
    const refused =
        'Cannot switch: 1 uncommitted change — commit or discard it before '
        'switching branches.';
    expect(_in(refused), findsOneWidget);
    expect(_named('Branch main'), findsOneWidget);
    // The next change takes the refusal away: its count is out of date.
    await _stage(tester, 'limiter.go');
    expect(_in(refused), findsNothing);
    await _tap(tester, _named('Unstage limiter.go'));

    // New branch, cancelled by Escape and by the button, refused for a name
    // taken, then made, the change coming along.
    await _tap(tester, _named('Branch main'));
    await _tap(tester, find.text('New branch…'));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester, 3);
    expect(_named('Branch main'), findsOneWidget);
    await _tap(tester, _named('Branch main'));
    await _tap(tester, find.text('New branch…'));
    await _tap(tester, _named('Cancel'));
    expect(_named('Branch main'), findsOneWidget);

    await _tap(tester, _named('Branch main'));
    await _tap(tester, find.text('New branch…'));
    final field = find.widgetWithText(TuiInput, 'Branch name');
    await tester.enterText(
      find.descendant(of: field, matching: find.byType(TextField)),
      'other',
    );
    await _tap(tester, _named('Create'));
    expect(find.textContaining("already exists"), findsOneWidget);
    await tester.enterText(
      find.descendant(of: field, matching: find.byType(TextField)),
      'feature/x',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(_named('Branch feature/x'), findsOneWidget);
    expect(_row('Changes (1)'), findsOneWidget);

    // Clean, the switch goes, and the refusal is gone.
    await tester.runAsync(
      () async => rig.host.git('api', ['checkout', '--', 'limiter.go']),
    );
    await _menu(tester, 'Refresh');
    await _tap(tester, _named('Branch feature/x'));
    await _tap(tester, find.text('other'));
    expect(_named('Branch feature/x'), findsOneWidget, reason: 'not yet asked');
    await _tap(tester, _dialogButton('Switch'));
    expect(_named('Branch other'), findsOneWidget);
    expect(_in(refused), findsNothing);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a switch is refused, once confirmed, while a merge is half '
      'done', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.git('api', ['branch', 'other']);
        // What git leaves behind for a merge not finished.
        host.write(
          'api/.git/MERGE_HEAD',
          '${host.git('api', ['rev-parse', 'HEAD']).trim()}\n',
        );
        host.workspace();
      },
    );
    await _tap(tester, _named('Branch main'));
    await _tap(tester, find.text('other'));
    await _tap(tester, _dialogButton('Switch'));
    expect(
      _in(
        'Cannot switch: A merge is in progress — finish or abort it before '
        'switching branches.',
      ),
      findsOneWidget,
    );
    expect(_named('Branch main'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a commit git refuses says why in a line, keeping the message '
      'and what is staged', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.git('api', ['config', '--unset', 'user.name']);
        host.git('api', ['config', '--unset', 'user.email']);
        host.git('api', ['config', 'user.useConfigOnly', 'true']);
        host.write('api/limiter.go', 'edited\n');
        host.git('api', ['add', 'limiter.go']);
        host.workspace();
      },
    );
    await tester.enterText(find.byType(TextField), 'Try');
    await _settle(tester, 3);
    await _tap(tester, _named('Commit 1 file'));

    expect(_in('Commit failed: user.name is not set'), findsOneWidget);
    expect(find.text('Try'), findsOneWidget);
    expect(_row('Staged Changes (1)'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a folder under no version control offers Initialize', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.write('api/readme', 'hello\n');
        host.workspace();
      },
    );
    expect(_in('Not a Git repository'), findsOneWidget);
    expect(_in('svc is not under version control.'), findsOneWidget);
    expect(_in('HISTORY'), findsNothing);

    await _tap(tester, _named('Initialize'));
    expect(_in('Not a Git repository'), findsNothing);
    expect(_row('readme'), findsOneWidget);
    await _menu(tester, 'History');
    expect(_in('No commits yet'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a search cut short says so, and another folder can be picked '
      'to look from', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('mono/one');
        host.repository('mono/two');
        host.git('mono/two', ['switch', '--quiet', '-c', 'side']);
        // A find that stands still in the one folder, after one repository.
        host.write(
          'bin/find',
          '#!/bin/sh\n'
              'case \$1 in */mono) echo "\$1/one"; exec sleep 60 ;; esac\n'
              'exec /usr/bin/find "\$@"\n',
        );
        Process.runSync('chmod', ['+x', host.path('bin/find')]);
        host.env['PATH'] =
            '${host.path('bin')}:${Platform.environment['PATH']}';
        host.workspace(folder: host.path('mono'));
      },
    );
    expect(_in('The search for repositories was cut short.'), findsOneWidget);
    expect(_named('Branch main'), findsOneWidget);

    await _tap(tester, _named('Pick a folder'));
    await _tap(tester, find.text('▸ two'));
    await _tap(tester, find.bySemanticsLabel('Use this folder'));
    await _settle(tester);

    expect(_in('The search for repositories was cut short.'), findsNothing);
    expect(_named('Branch side'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a folder picked with nothing in it is the one named and '
      'acted on, and leads back', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.write('api/sub/readme', 'hello\n');
        host.workspace();
      },
    );
    final picked = rig.host.path('api/sub');

    await _tap(tester, _named('Pick a folder'));
    await _tap(tester, find.text('▸ sub'));
    await _tap(tester, find.bySemanticsLabel('Use this folder'));
    await _settle(tester);
    expect(_in('$picked is not under version control.'), findsOneWidget);
    expect(_in('svc is not under version control.'), findsNothing);
    expect(_named('Pick a folder'), findsOneWidget);

    await _tap(tester, _named('Back to svc'));
    await _settle(tester);
    expect(_in('svc is not under version control.'), findsOneWidget);
    expect(_named('Back to svc'), findsNothing);

    await _tap(tester, _named('Pick a folder'));
    await _tap(tester, find.text('▸ sub'));
    await _tap(tester, find.bySemanticsLabel('Use this folder'));
    await _settle(tester);
    await _tap(tester, _named('Initialize'));
    await _settle(tester);
    expect(Directory('$picked/.git').existsSync(), isTrue);
    expect(Directory(rig.host.path('api/.git')).existsSync(), isFalse);
    // With a repository there, which folder it is and the way back stay.
    expect(_in('Looking in $picked'), findsOneWidget);
    await _tap(tester, _named('Back to svc'));
    await _settle(tester);
    // The project's own search finds it too now, as one inside its folder.
    expect(_in('Looking in $picked'), findsNothing);
    expect(_named('Back to svc'), findsNothing);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a Mac\'s home with nothing found says what was not searched', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.write('bin/uname', '#!/bin/sh\necho Darwin\n');
        Process.runSync('chmod', ['+x', host.path('bin/uname')]);
        host.env['PATH'] =
            '${host.path('bin')}:${Platform.environment['PATH']}';
        host.workspace(folder: host.sandbox.path);
      },
    );

    expect(
      _in(
        'svc is not under version control. Documents, Desktop and similar '
        'folders were not searched.',
      ),
      findsOneWidget,
    );
    expect(_named('Pick a folder'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a folder holding several repositories picks between them', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('mono/one');
        host.repository('mono/two');
        host.git('mono/two', ['switch', '--quiet', '-c', 'side']);
        host.git('mono/one', [
          'worktree',
          'add',
          '--quiet',
          '-b',
          'wt',
          host.path('mono/three'),
        ]);
        host.workspace(folder: host.path('mono'));
      },
    );
    expect(_in('Git · one'), findsOneWidget);
    expect(_named('Branch main'), findsOneWidget);

    await _tap(tester, _named(RegExp('^Repository')));
    expect(find.text('Worktrees (1)'), findsOneWidget);
    expect(find.text('three'), findsOneWidget);
    expect(find.text('three (worktree of one)'), findsNothing);
    await _tap(tester, find.text('two'));
    expect(_in('Git · two'), findsOneWidget);
    expect(_named('Branch side'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a host not connected says so, and Retry connects and reads', (
    tester,
  ) async {
    final rig = await _open(tester, before: _changes);
    rig.host.drop();
    await _settle(tester);
    expect(_in('Could not read Git status'), findsOneWidget);
    expect(
      _in(
        'my box is not connected. Retry reconnects, then reads the status '
        'again.',
      ),
      findsOneWidget,
    );
    // The sidebar's own word of it aside.
    expect(_inGit(find.textContaining('is disconnected')), findsNothing);
    expect(_row('limiter.go'), findsNothing);

    await _tap(tester, _named('Retry'));
    expect(rig.connects, 2);
    expect(_in('Could not read Git status'), findsNothing);
    expect(_row('limiter.go'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a repository git cannot read says what git said, and Retry '
      'reads again', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.write('api/.git/index', 'not an index');
        host.workspace();
      },
    );
    expect(_in('Could not read Git status'), findsOneWidget);
    expect(find.textContaining('index file'), findsOneWidget);

    File(rig.host.path('api/.git/index')).deleteSync();
    await _tap(tester, _named('Retry'));
    expect(_in('Could not read Git status'), findsNothing);
    expect(_named('Branch main'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a rename and a deletion have their letters, and the row whose '
      'diff tab is showing is marked', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.commit('api', 'old.txt', 'a\nb\nc\n');
        host.git('api', ['mv', 'old.txt', 'new.txt']);
        File(host.path('api/limiter.go')).deleteSync();
        host.workspace();
      },
    );
    expect(_named(RegExp('Renamed')), findsOneWidget);
    expect(_named(RegExp('Deleted')), findsOneWidget);
    bool marked() => tester.widget<SidebarRow>(_row('new.txt')).selected;
    expect(marked(), isFalse);

    final session = rig.sessions.open(mine, transport: (_, _) => _Up());
    rig.sessions.openDiff(
      session.id,
      GitDiff(
        key: '${rig.host.path('api')}:new.txt:staged',
        title: 'new.txt · staged diff',
        subtitle: 'new.txt · api',
        read: () async => '',
      ),
    );
    await _settle(tester);
    expect(marked(), isTrue);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('with no host offers to add one, and with no workspace to make '
      'one, which reads the one the host has', (tester) async {
    var rig = await _open(tester, before: (_) {}, connect: false, hosts: false);
    // No host, so no tab and no panel (#1138): a phone's Git mode says it.
    expect(_named(RightPanelButton.open), findsNothing);
    await _phone(tester);
    expect(_in('No workspace yet'), findsOneWidget);
    await _tap(tester, _named('Add host').last);
    expect(find.byType(HostEditPage), findsOneWidget);
    await _end(tester, rig);
    tester.view.physicalSize = const Size(1200, 1100);

    // The host's own workspace, read when the mode is shown: nothing to ask
    // for.
    rig = await _open(tester, before: _changes, connect: false);
    expect(_in('No workspace yet'), findsNothing);
    expect(_row('limiter.go'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('opened right after a start, with the host not connected yet, '
      'says it is connecting, then shows the project, and never offers a '
      'workspace the host has', (tester) async {
    final rig = await _open(
      tester,
      before: _changes,
      connect: false,
      holdConnect: true,
    );
    expect(rig.connects, 1);
    expect(_in('Connecting to my box…'), findsOneWidget);
    expect(_in('Git status loads once the host is connected.'), findsOneWidget);
    expect(_in('Create a workspace'), findsNothing);
    expect(_in('Could not read Git status'), findsNothing);

    rig.holdConnect!.complete();
    await _settle(tester);
    expect(_in('Connecting to my box…'), findsNothing);
    expect(_named('Branch main'), findsOneWidget);
    expect(_row('limiter.go'), findsOneWidget);
    // Once: a later build does not connect again.
    expect(rig.connects, 1);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('opened right after a start with the host out of reach, says '
      'Git could not be read and Retry connects it, not offering a workspace', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      before: _changes,
      connect: false,
      reachable: false,
    );
    expect(rig.connects, 1);
    expect(_in('Could not read Git status'), findsOneWidget);
    expect(
      _in(
        'my box is not connected. Retry reconnects, then reads the status '
        'again.',
      ),
      findsOneWidget,
    );
    expect(_in('Create a workspace'), findsNothing);
    expect(_in('Connecting to my box…'), findsNothing);

    rig.reachable = true;
    await _tap(tester, _named('Retry'));
    expect(rig.connects, 2);
    expect(_in('Could not read Git status'), findsNothing);
    expect(_row('limiter.go'), findsOneWidget);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Stage All stages every change', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.write('api/limiter.go', 'edited\n');
        host.write('api/new.txt', 'new\n');
        host.workspace();
      },
    );
    expect(_row('Changes (2)'), findsOneWidget);
    await _tap(tester, _named('Stage All'));
    expect(_row('Staged Changes (2)'), findsOneWidget);
    expect(_row('Changes (2)'), findsNothing);
    expect(_action('Stage All'), findsNothing);
    final staged = await tester.runAsync(
      () async => rig.host.git('api', ['diff', '--cached', '--name-only']),
    );
    expect(staged, 'limiter.go\nnew.txt');
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('the header’s terminal button asks for the repository picked, '
      'and again for the tab it got', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('mono/one');
        host.repository('mono/two');
        host.workspace(folder: host.path('mono'));
      },
    );
    await _tap(tester, _named('Open in terminal'));
    await _tap(tester, _named(RegExp('^Repository')));
    await _tap(tester, find.text('two'));
    await _tap(tester, _named('Open in terminal'));
    expect(rig.terminals, [
      ('mine', rig.host.path('mono/one'), null),
      ('mine', rig.host.path('mono/two'), 7),
    ]);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  /// A clone whose remote has a branch, `release/1.4`, it has no copy of.
  void released(_Host host) {
    host.cloned();
    host.git('theirs', ['switch', '--quiet', '-c', 'release/1.4']);
    host.commit('theirs', 'release.txt', '1.4\n');
    host.git('theirs', ['push', '--quiet', '-u', 'origin', 'release/1.4']);
    host.git('api', ['fetch', '--quiet']);
    host.workspace();
  }

  testWidgets('the branch menu lists the remote’s branches, and one picked is '
      'checked out as a local branch tracking it', (tester) async {
    final rig = await _open(tester, before: released);
    await _menu(tester, 'History');
    await _tap(tester, _named('Branch main'));
    expect(find.text('CURRENT & RECENT'), findsOneWidget);
    expect(find.text('Remote (1)'), findsOneWidget);
    expect(find.text('origin/release/1.4'), findsNothing);
    await _tap(tester, find.text('Remote (1)'));
    shownToasts.clear();
    await _tap(tester, find.text('origin/release/1.4'));
    expect(
      find.text('Switch from main to origin/release/1.4?'),
      findsOneWidget,
    );
    await _tap(tester, _dialogButton('Switch'));

    expect(_named('Branch release/1.4'), findsOneWidget);
    expect(shownToasts, ['Switched to release/1.4']);
    expect(_row('edit release.txt'), findsOneWidget);
    final upstream = await tester.runAsync(
      () async => rig.host.git('api', ['rev-parse', '--abbrev-ref', '@{u}']),
    );
    expect(upstream, 'origin/release/1.4');

    // Refused with a change not committed, and no toast says otherwise.
    await tester.runAsync(
      () async => rig.host.write('api/limiter.go', 'edited\n'),
    );
    await _menu(tester, 'Refresh');
    shownToasts.clear();
    await _tap(tester, _named('Branch release/1.4'));
    await _tap(tester, find.text('main'));
    await _tap(tester, _dialogButton('Switch'));
    expect(find.textContaining('Cannot switch: 1 uncommitted'), findsOneWidget);
    expect(_named('Branch release/1.4'), findsOneWidget);
    expect(shownToasts, isEmpty);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('History lists another branch without switching to it, offers '
      'what it changed, and switches to it once asked', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        released(host);
        host.git('api', ['switch', '--quiet', '-c', 'other']);
        host.commit('api', 'other.txt', 'o\n');
        host.git('api', ['switch', '--quiet', 'main']);
      },
    );
    await _menu(tester, 'History');
    expect(_named('History of main'), findsOneWidget);
    expect(_row('edit other.txt'), findsNothing);
    expect(_row('Switch to main'), findsNothing);

    await _tap(tester, _named('History of main'));
    expect(find.text('Remote (1)'), findsOneWidget);
    await _tap(tester, find.text('other'));
    expect(_named('History of other'), findsOneWidget);
    expect(_named('Branch main'), findsOneWidget);
    expect(_row('edit other.txt'), findsOneWidget);
    expect(_in('since it parted from main'), findsOneWidget);
    expect(rig.host.asked.where((c) => c.contains("'switch'")), isEmpty);
    // A refresh keeps looking at it.
    await _menu(tester, 'Refresh');
    expect(_row('edit other.txt'), findsOneWidget);

    await _tap(tester, _row('Changes on other'));
    final diff = rig.opened.last;
    expect(diff.title, 'other · diff');
    expect(diff.subtitle, 'since it parted from main');
    expect(diff.key, '${rig.host.path('api')}:HEAD...refs/heads/other');
    expect(await _read(tester, diff), contains('other.txt'));
    expect(
      tester.widget<SidebarRow>(_row('Changes on other')).selected,
      isFalse,
    );
    final session = rig.sessions.open(mine, transport: (_, _) => _Up());
    rig.sessions.openDiff(session.id, diff);
    await _settle(tester);
    expect(
      tester.widget<SidebarRow>(_row('Changes on other')).selected,
      isTrue,
    );

    // Back to the checkout's own.
    await _tap(tester, _named('History of other'));
    // The branch row says main too.
    await _tap(
      tester,
      find.descendant(
        of: find.byKey(tuiPickerMenuKey),
        matching: find.text('main'),
      ),
    );
    expect(_row('Changes on other'), findsNothing);
    expect(_row('edit other.txt'), findsNothing);

    // A remote branch's too, and one deleted since is no longer looked at.
    await _tap(tester, _named('History of main'));
    await _tap(tester, find.text('Remote (1)'));
    await _tap(tester, find.text('origin/release/1.4'));
    expect(_row('edit release.txt'), findsOneWidget);
    await tester.runAsync(
      () async => rig.host.git('api', [
        'update-ref',
        '-d',
        'refs/remotes/origin/release/1.4',
      ]),
    );
    await _menu(tester, 'Refresh');
    expect(_named('History of main'), findsOneWidget);
    expect(_row('edit release.txt'), findsNothing);

    await _tap(tester, _named('History of main'));
    await _tap(tester, find.text('other'));
    await _tap(tester, _row('Switch to other'));
    expect(find.text('Switch from main to other?'), findsOneWidget);
    await _tap(tester, _dialogButton('Switch'));
    expect(_named('Branch other'), findsOneWidget);
    expect(_named('History of other'), findsOneWidget);
    expect(_row('Switch to other'), findsNothing);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('on a detached head the history comes back to what is checked '
      'out', (tester) async {
    late String sha;
    final rig = await _open(
      tester,
      before: (host) {
        released(host);
        host.git('api', ['switch', '--quiet', '-c', 'other']);
        host.commit('api', 'other.txt', 'o\n');
        host.git('api', ['switch', '--quiet', 'main']);
        host.git('api', ['switch', '--quiet', '--detach']);
        sha = host.git('api', ['rev-parse', '--short', 'HEAD']);
      },
    );
    await _menu(tester, 'History');
    await _tap(tester, _named('History of $sha'));
    await _tap(tester, find.text('other'));
    expect(_row('edit other.txt'), findsOneWidget);

    await _tap(tester, _named('History of other'));
    await _tap(tester, find.text('$sha (checked out)'));
    expect(_named('History of $sha'), findsOneWidget);
    expect(_row('edit other.txt'), findsNothing);
    expect(rig.host.asked.where((c) => c.contains("'switch'")), isEmpty);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('on a phone a detached head has the checkout’s history in the '
      'picker too, marked while it shows', (tester) async {
    late String sha;
    final rig = await _open(
      tester,
      before: (host) {
        released(host);
        host.git('api', ['switch', '--quiet', '-c', 'other']);
        host.commit('api', 'other.txt', 'o\n');
        host.git('api', ['switch', '--quiet', '--detach', 'main']);
        sha = host.git('api', ['rev-parse', '--short', 'HEAD']);
      },
    );
    await _phone(tester);
    await _menu(tester, 'History');
    bool marked(String label) => find
        .descendant(
          of: find.ancestor(
            of: _inSheet(label),
            matching: find.byType(InkWell),
          ),
          matching: find.text('✓'),
        )
        .evaluate()
        .isNotEmpty;

    await _tap(tester, _named('History of $sha'));
    expect(marked('$sha (checked out)'), isTrue);
    await _tap(tester, _inSheet('other'));
    expect(_row('edit other.txt'), findsOneWidget);

    await _tap(tester, _named('History of other'));
    expect(marked('$sha (checked out)'), isFalse);
    await _tap(tester, _inSheet('$sha (checked out)'));
    expect(_named('History of $sha'), findsOneWidget);
    expect(_row('edit other.txt'), findsNothing);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('History in the sidebar runs down to the 50th commit, and no '
      'further', (tester) async {
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        host.history('api', 52);
        host.workspace();
      },
    );
    await _menu(tester, 'History');

    // Newest first, so 3 is the 50th and 2 the first left out.
    await tester.scrollUntilVisible(
      _row('edit n.txt 3'),
      400,
      scrollable: find
          .descendant(
            of: find.byKey(GitModeBody.bodyKey),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(_row('edit n.txt 2'), findsNothing);
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('on a phone the history picker and its rows take a thumb', (
    tester,
  ) async {
    final rig = await _open(tester, before: released);
    await _phone(tester);
    await _menu(tester, 'History');
    expect(
      tester.getSize(_named('History of main')).height,
      greaterThanOrEqualTo(44),
    );
    await _tap(tester, _named('History of main'));
    await _tap(tester, _inSheet('Remote (1)'));
    await _tap(tester, _inSheet('origin/release/1.4'));
    for (final label in [
      'Changes on origin/release/1.4',
      'Switch to origin/release/1.4',
    ]) {
      expect(
        tester.getSize(_row(label)).height,
        greaterThanOrEqualTo(44),
        reason: label,
      );
    }
    expect(tester.getSize(_action('Open in terminal')), const Size(44, 44));
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  group('a terminal’s Git button', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    const other = HostProfile(
      id: 'theirs',
      label: 'work box',
      host: '10.0.0.6',
      username: 'me',
    );

    /// The last terminal [terminal] opened.
    late _Term term;

    /// The window with a terminal of [on] showing and the sidebar on Home, its
    /// shell in `web`, a repository no project is at.
    Future<_Rig> terminal(
      WidgetTester tester, {
      HostProfile on = mine,
      bool project = true,
      bool connect = true,
    }) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.repository('api');
          host.repository('web');
          host.workspace(project: project);
        },
        connect: connect,
      );
      await _tap(tester, _named(RightPanelButton.shut));
      term = _Term(rig.host);
      rig.host.cwd[term] = rig.host.path('web');
      final session = rig.sessions.open(on, transport: (_, _) => term);
      await tester.runAsync(() => session.connect(secrets: rig.secrets));
      await _settle(tester);
      return rig;
    }

    /// The shared list is up for the terminal's own machine and folder, read
    /// over that terminal's connection.
    void onTerminal(WidgetTester tester, _Rig rig, String machine) {
      final list = find.descendant(
        of: find.byType(TerminalGit),
        matching: find.byType(GitMode),
      );
      expect(tester.widget<GitMode>(list).hostName, machine);
      expect(find.text('Git · web'), findsOneWidget);
      expect(
        term.ran.where((c) => c.contains('--show-toplevel')).single,
        contains("w='\\''${rig.host.path('web')}'\\''"),
      );
    }

    // Beside the sidebar a desktop's Git button is under the header's ⋮.
    Future<void> press(WidgetTester tester) async {
      Finder onPage(String tooltip) => find.descendant(
        of: find.byType(TerminalPage),
        matching: find.byTooltip(tooltip),
      );
      if (onPage('Terminal menu').evaluate().isEmpty) {
        return _tap(tester, onPage('Git'));
      }
      await _tap(tester, onPage('Terminal menu'));
      await _tap(tester, find.text('Git').last);
    }

    testWidgets('opens the panel on Git for the sidebar’s own host, the '
        'sidebar left a rail, and no tab', (tester) async {
      final rig = await terminal(tester);
      expect(find.byKey(GitModeBody.bodyKey), findsNothing);
      await _tap(tester, _named('Hide sidebar'));

      await press(tester);

      expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);
      expect(_named('Branch main'), findsOneWidget);
      expect(find.byType(TerminalGit), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('does so where Settings has the panel in a drawer too', (
      tester,
    ) async {
      final rig = await terminal(tester);
      gitInDrawer.value = true;
      addTearDown(() => gitInDrawer.value = false);

      await press(tester);

      expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);
      expect(find.byType(TerminalGit), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('connects the sidebar where it is not, saying so rather than '
        'that Git could not be read', (tester) async {
      final rig = await terminal(tester);
      rig.host.drop();
      await _settle(tester);
      final held = rig.holdConnect = Completer<void>();

      await press(tester);
      expect(_in('Connecting to my box…'), findsOneWidget);
      expect(_in('Could not read Git status'), findsNothing);

      held.complete();
      await _settle(tester);
      expect(rig.connects, 2);
      expect(_named('Branch main'), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('opens the shared list on the terminal’s machine and folder '
        'for another host, and does not switch the sidebar to it', (
      tester,
    ) async {
      final rig = await terminal(tester, on: other);

      await press(tester);

      onTerminal(tester, rig, 'work box');
      expect(find.byKey(GitModeBody.bodyKey), findsNothing);
      expect(rig.home.host!.id, mine.id);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('opens the shared list on the terminal’s folder with no '
        'project picked, in the tab Settings asks for', (tester) async {
      final rig = await terminal(tester, project: false);

      await press(tester);

      onTerminal(tester, rig, 'my box');
      expect(find.byType(Drawer), findsNothing);
      expect(rig.sessions.activeKind, TabKind.git);
      expect(find.byKey(GitModeBody.bodyKey), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('opens it in a drawer with no project picked, where Settings '
        'asks for one', (tester) async {
      final rig = await terminal(tester, project: false);
      gitInDrawer.value = true;
      addTearDown(() => gitInDrawer.value = false);

      await press(tester);

      expect(
        find.descendant(
          of: find.byType(Drawer),
          matching: find.byType(TerminalGit),
        ),
        findsOneWidget,
      );
      onTerminal(tester, rig, 'my box');
      expect(rig.sessions.activeKind, TabKind.terminal);
      expect(find.byKey(GitModeBody.bodyKey), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets(
      'opens the shared list on the terminal’s folder in a window with no '
      'sidebar beside',
      (tester) async {
        final rig = await terminal(tester);
        tester.view.physicalSize = const Size(500, 900);
        await _settle(tester);

        await press(tester);

        onTerminal(tester, rig, 'my box');
        await _end(tester, rig);
      },
      variant: mac,
    );
  });

  group('on a phone', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

    testWidgets('a narrow window lays Git out for a thumb', (tester) async {
      final rig = await _open(tester, before: _changes);
      bool phone() => tester.widget<GitMode>(find.byType(GitMode)).phone;
      expect(phone(), isFalse);
      // The sidebar stays as it was, its field naming where this is.
      expect(tester.getSize(_action('Git actions')), const Size(24, 24));
      expect(tester.getSize(_row('limiter.go')).height, lessThan(44));
      expect(_at('my box › shop'), findsOneWidget);
      expect(_row('shop · my box'), findsNothing);

      await _phone(tester);
      await _menu(tester, 'History');

      expect(phone(), isTrue);
      // The workspace row above the lists is a thumb's too.
      expect(
        tester.getSize(_row('shop · my box')).height,
        greaterThanOrEqualTo(44),
      );
      for (final tooltip in [
        'Git actions',
        'Stage limiter.go',
        'Unstage limiter_test.go',
      ]) {
        expect(
          tester.getSize(_action(tooltip)),
          const Size(44, 44),
          reason: tooltip,
        );
      }
      for (final label in [
        'Staged Changes (1)',
        'Changes (1)',
        'limiter.go',
        'edit limiter.go',
      ]) {
        expect(
          tester.getSize(_row(label)).height,
          greaterThanOrEqualTo(44),
          reason: label,
        );
      }
      expect(
        _height(tester, _button('Commit 1 file')),
        greaterThanOrEqualTo(44),
      );
      expect(tester.getSize(find.byType(TuiSyncButton)), const Size(44, 44));
      expect(
        tester
            .getSize(
              find.ancestor(of: _in('main'), matching: find.byType(InkWell)),
            )
            .height,
        greaterThanOrEqualTo(44),
      );

      // The header is as tall while it reads.
      final held = rig.host.holdStatus = Completer<void>();
      final header = tester.getTopLeft(_named('Branch main'));
      await _menu(tester, 'Refresh');
      expect(find.byType(SidebarSpinner), findsOneWidget);
      expect(tester.getTopLeft(_named('Branch main')), header);
      held.complete();
      await _settle(tester);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('headings are small capitals and a change’s letter is past '
        'its button', (tester) async {
      final rig = await _open(tester, before: _changes);
      Finder inRow(String row, Finder what) =>
          find.descendant(of: _row(row), matching: what);
      double x(Finder f) => tester.getCenter(f).dx;
      final letter = inRow('limiter_test.go', find.text('A'));
      final unstage = _action('Unstage limiter_test.go');
      // In the sidebar, as before.
      expect(_in('STAGED CHANGES (1)'), findsNothing);
      expect(x(letter), greaterThan(x(unstage)));
      expect(_in('+3'), findsOneWidget);

      await _phone(tester);

      expect(_in('STAGED CHANGES (1)'), findsOneWidget);
      expect(_in('CHANGES (1)'), findsOneWidget);
      // A screen reader is not given capitals to spell out.
      expect(_named(RegExp(r'Staged Changes \(1\)')), findsOneWidget);
      expect(x(letter), greaterThan(x(unstage)));
      final icon = find.byIcon(Icons.insert_drive_file_outlined);
      expect(inRow('limiter_test.go', icon), findsOneWidget);
      expect(_in('+3'), findsNothing);
      // A chevron only where there is something shut to say so.
      final shut = inRow(
        'Staged Changes (1)',
        find.byIcon(Icons.keyboard_arrow_right),
      );
      expect(shut, findsNothing);
      await _tap(tester, _in('STAGED CHANGES (1)'));
      expect(shut, findsOneWidget);
      expect(_row('limiter_test.go'), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('the branch menu, the repository picker and a new branch', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.repository('api');
          host.git('api', ['branch', 'other']);
          host.repository('api/sub');
          host.write('api/.git/info/exclude', 'sub/\n');
          host.workspace();
        },
      );
      await _phone(tester);

      await _tap(tester, _named('Branch main'));
      expect(_inSheet('CURRENT & RECENT'), findsOneWidget);
      // The branch checked out is marked.
      bool marked(String branch) => find
          .descendant(
            of: find.ancestor(
              of: _inSheet(branch),
              matching: find.byType(InkWell),
            ),
            matching: find.text('✓'),
          )
          .evaluate()
          .isNotEmpty;
      expect([marked('main'), marked('other')], [true, false]);
      await _tap(tester, _inSheet('other'));
      expect(find.text('Switch from main to other?'), findsOneWidget);
      await _tap(tester, _dialogButton('Switch'));
      expect(rig.host.git('api', ['branch', '--show-current']), 'other');

      await _tap(tester, _named('Branch other'));
      await _tap(tester, _inSheet('New branch…'));
      for (final label in ['Cancel', 'Create']) {
        expect(
          _height(tester, _button(label)),
          greaterThanOrEqualTo(44),
          reason: label,
        );
      }
      await _tap(tester, _named('Cancel'));

      final picker = find.ancestor(
        of: _in('Git · api'),
        matching: find.byType(InkWell),
      );
      expect(_height(tester, picker), greaterThanOrEqualTo(44));
      await _tap(tester, picker);
      expect(_inSheet('REPOSITORIES'), findsOneWidget);
      await _tap(tester, _inSheet('sub'));
      expect(_in('Git · sub'), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('a long press opens a change’s sheet, and discarding asks in '
        'one', (tester) async {
      final rig = await _open(tester, before: _changes);
      await _phone(tester);

      Future<void> press() async {
        await tester.longPress(_row('limiter.go'));
        await _settle(tester, 15);
      }

      await press();
      await _tap(tester, _inSheet('Open diff'));
      expect(rig.opened.single.title, 'limiter.go · diff');

      await press();
      await _tap(tester, _inSheet('Discard changes…'));
      expect(_inSheet('This cannot be undone.'), findsOneWidget);
      await _tap(tester, _named('Cancel'));
      expect(rig.host.read('api/limiter.go'), 'one\ntwo!\nthree\n');

      await press();
      await _tap(tester, _inSheet('Discard changes…'));
      await _tap(tester, _named('Discard'));
      expect(rig.host.read('api/limiter.go'), 'one\ntwo\n');
      expect(_row('limiter.go'), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('the sheet does not offer to discard a conflict', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.cloned();
          host.commit('theirs', 'limiter.go', 'theirs\n');
          host.git('theirs', ['push', '--quiet']);
          host.commit('api', 'limiter.go', 'mine\n');
          host.workspace();
        },
      );
      await _phone(tester);
      await _tap(tester, _named('Sync'));

      await tester.longPress(_row('limiter.go'));
      await _settle(tester, 15);

      final option = tester.widget<TuiSheetOption>(
        find.ancestor(
          of: find.text('Discard changes…'),
          matching: find.byType(TuiSheetOption),
        ),
      );
      expect(option.enabled, isFalse);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('a card’s button takes a thumb: a push rejected, a host lost '
        'and no repository', (tester) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.cloned();
          host.workspace();
        },
      );
      await _phone(tester);
      await tester.runAsync(() async {
        rig.host.commit('theirs', 'theirs.txt', 't\n');
        rig.host.git('theirs', ['push', '--quiet']);
        rig.host.commit('api', 'mine.txt', 'm\n');
      });
      await _menu(tester, 'Refresh');
      // The remote moves between the pull and the push.
      final held = rig.host.holdPush = Completer<void>();
      await _tap(tester, _named('Sync'));
      await tester.runAsync(() async {
        rig.host.commit('theirs', 'later.txt', 'l\n');
        rig.host.git('theirs', ['push', '--quiet']);
      });
      held.complete();
      rig.host.holdPush = null;
      await _settle(tester);
      expect(_height(tester, _button('Sync')), greaterThanOrEqualTo(44));

      Directory(rig.host.path('api/.git')).renameSync(rig.host.path('gone'));
      await _menu(tester, 'Refresh');
      expect(_height(tester, _button('Initialize')), greaterThanOrEqualTo(44));

      rig.reachable = false;
      rig.host.drop();
      await _settle(tester);
      expect(_height(tester, _button('Retry').last), greaterThanOrEqualTo(44));
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('a section shut and the place in the list are kept while the '
        'body is away', (tester) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.repository('api');
          for (var i = 0; i < 30; i++) {
            host.write('api/new$i.txt', 'x\n');
          }
          host.write('api/staged.txt', 'x\n');
          host.git('api', ['add', 'staged.txt']);
          host.workspace();
        },
      );
      await _phone(tester);
      ScrollPosition place() => tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(GitMode),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      await _tap(tester, _row('Staged Changes (1)'));
      place().jumpTo(300);
      await tester.pump();

      await _tap(tester, _named('Home mode'));
      expect(find.byType(GitMode), findsNothing);
      await _tap(tester, _named('Git mode'));

      expect(place().pixels, 300);
      place().jumpTo(0);
      await tester.pump();
      expect(_row('Staged Changes (1)'), findsOneWidget);
      expect(_row('staged.txt'), findsNothing);
      await _end(tester, rig);
    }, variant: mac);
  });

  testWidgets('with no host, no workspace or no project, says which', (
    tester,
  ) async {
    var rig = await _open(
      tester,
      before: (host) => host.workspace(project: false),
    );
    expect(_in('Git shows the repository of a project.'), findsOneWidget);
    await _tap(tester, _inPanel(_named('New project')));
    expect(find.text('New project'), findsWidgets);
    await _end(tester, rig);

    // Each button is a thumb's on a phone.
    rig = await _open(tester, before: (host) => host.workspace(project: false));
    await _phone(tester);
    expect(_height(tester, _button('New project')), greaterThanOrEqualTo(44));
    await _end(tester, rig);

    rig = await _open(tester, before: (_) {}, connect: false);
    expect(_inPanel(_named('Create a workspace')), findsOneWidget);
    await _phone(tester);
    expect(
      _height(tester, _button('Create a workspace')),
      greaterThanOrEqualTo(44),
    );
    await _end(tester, rig);

    rig = await _open(tester, before: (_) {}, hosts: false, connect: false);
    await _phone(tester);
    expect(_height(tester, _button('Add host')), greaterThanOrEqualTo(44));
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a change’s row is coloured as the file tree has it, its path '
      'gives way before its name, and the bin asks first', (tester) async {
    const deep = 'a/very/long/way/down/to/where/the/limiter/keeps/its/state';
    final rig = await _open(
      tester,
      before: (host) {
        host.repository('api');
        // Something tracked beside it, so that it is not a new folder's.
        host.commit('api', '$deep/kept', 'k\n');
        host.write('api/limiter.go', 'edited\n');
        host.write('api/$deep/bucket.go', 'b\n');
        host.workspace();
      },
    );
    final p = TermulThemeData.of(tester.element(find.byType(GitMode))).palette;
    Color? letter(String path, String text) => tester
        .widget<Text>(
          find.descendant(of: _change(path), matching: find.text(text)),
        )
        .style
        ?.color;
    Color? icon(String path) => tester
        .widget<Icon>(
          find.descendant(
            of: _change(path),
            matching: find.byIcon(Icons.insert_drive_file_outlined),
          ),
        )
        .color;
    expect(
      (letter('limiter.go', 'M'), icon('limiter.go')),
      (p.yellow, p.yellow),
    );
    expect(
      (letter('$deep/bucket.go', 'A'), icon('$deep/bucket.go')),
      (p.green, p.green),
    );

    bool cut(Finder text) => tester
        .renderObject<RenderParagraph>(
          find.descendant(of: text, matching: find.byType(RichText)),
        )
        .didExceedMaxLines;
    final shown = _change('$deep/bucket.go');
    expect(cut(find.descendant(of: shown, matching: find.text(deep))), isTrue);
    expect(
      tester
          .renderObject<RenderParagraph>(
            find.descendant(
              of: shown,
              matching: find.byWidgetPredicate(
                (w) => w is RichText && w.text.toPlainText() == 'bucket.go',
              ),
            ),
          )
          .didExceedMaxLines,
      isFalse,
    );

    // Out of the way until the row is pointed at.
    expect(_action('Discard limiter.go'), findsNothing);
    await _onRow(tester, 'limiter.go', 'Discard limiter.go');
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    expect(find.text('Discard changes to limiter.go?'), findsOneWidget);
    expect(rig.host.read('api/limiter.go'), 'edited\n');
    await _tap(tester, _named('Discard'));
    expect(rig.host.read('api/limiter.go'), 'one\ntwo\n');
    await _end(tester, rig);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  group('several projects', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

    /// `backend`, three changes; `web`, one commit ahead of its remote and one
    /// behind; `infra`, clean.
    void three(_Host host) {
      host.cloned();
      Directory(host.path('api')).renameSync(host.path('web'));
      host.commit('theirs', 'theirs.txt', 't\n');
      host.git('theirs', ['push', '--quiet']);
      host.commit('web', 'mine.txt', 'm\n');
      host.git('web', ['fetch', '--quiet']);
      host.repository('backend');
      host.write('backend/limiter.go', 'edited\n');
      host.write('backend/staged.txt', 's\n');
      host.git('backend', ['add', 'staged.txt']);
      host.write('backend/new.txt', 'n\n');
      host.repository('infra');
      host.projects({
        for (final name in ['backend', 'web', 'infra']) name: host.path(name),
      });
    }

    testWidgets('one project picked in the sidebar shows its repository and '
        'its root alone, and All projects every one', (tester) async {
      final rig = await _open(tester, before: three);
      Finder sidebar(String label) => find.descendant(
        of: find.byType(HomeMode),
        matching: find.byWidgetPredicate(
          (w) => w is SidebarRow && w.label == label,
        ),
      );
      expect(find.textContaining('Git · backend'), findsOneWidget);
      expect(find.byType(TuiRepoHeader), findsNothing);

      await _tap(tester, sidebar('web'));
      expect(find.textContaining('Git · web'), findsOneWidget);
      await _tap(tester, _panelTab('Files'));
      expect(_inPanel(_row('mine.txt')), findsOneWidget);
      expect(_inPanel(_row('infra')), findsNothing);

      await _tap(tester, sidebar('All projects'));
      expect(_inPanel(_row('backend')), findsOneWidget);
      expect(_inPanel(_row('infra')), findsOneWidget);
      await _tap(tester, _panelTab('Git'));
      expect(find.byType(TuiRepoHeader), findsNWidgets(3));
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('Files\' folder menu offers All projects only with two or more '
        'projects', (tester) async {
      final rig = await _open(tester, before: three);
      await _tap(tester, _panelTab('Files'));
      final head = find.byKey(const ValueKey('files-root'));
      await _tap(tester, head);
      // The sidebar's row and the menu's.
      expect(find.text('All projects'), findsNWidgets(2));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);

      final context = tester.element(find.byType(V2Shell));
      for (final project in const ['web', 'infra']) {
        unawaited(rig.home.archive(context, project));
        await _settle(tester);
      }
      await _tap(tester, head);
      // The menu is open, on the one project left.
      expect(
        find.textContaining(RegExp('projects in shop', caseSensitive: false)),
        findsOneWidget,
      );
      expect(find.text('All projects'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('each has a section, the one picked open; a folded one says '
        'its branch, what to sync and how much changed, and no count of '
        'nothing', (tester) async {
      final rig = await _open(tester, before: three, all: true);
      Finder name(String text) => _inSection(text, find.text(text));
      expect(find.byType(TuiRepoHeader), findsNWidgets(3));
      // In the workspace's order.
      expect(
        tester.getTopLeft(name('backend')).dy,
        lessThan(tester.getTopLeft(name('web')).dy),
      );
      expect(
        tester.getTopLeft(name('web')).dy,
        lessThan(tester.getTopLeft(name('infra')).dy),
      );
      // No header of one repository above them.
      expect(find.textContaining('Git · '), findsNothing);
      expect(
        [
          for (final n in ['backend', 'web', 'infra']) _opened(tester, n),
        ],
        [true, false, false],
      );
      // The open one has its commit box and its lists.
      expect(find.widgetWithText(TuiButton, 'Commit 1 file'), findsOneWidget);
      expect(_row('Staged Changes (1)'), findsOneWidget);
      expect(_row('Changes (2)'), findsOneWidget);

      expect(
        tester
            .widget<TuiBranchChip>(
              _inSection('web', find.byType(TuiBranchChip)),
            )
            .name,
        'main',
      );
      expect(_inSection('web', find.text('1↑')), findsOneWidget);
      expect(_inSection('web', find.text('1↓')), findsOneWidget);
      // Clean and with no remote: no arrows, no count.
      expect(_inSection('infra', find.textContaining('↑')), findsNothing);
      expect(_inSection('infra', find.textContaining('↓')), findsNothing);
      expect(_inSection('infra', find.text('0')), findsNothing);
      // Folding the open one, its count and marks show.
      await _fold(tester, 'backend');
      expect(_inSection('backend', find.text('3')), findsOneWidget);
      expect(_inSection('backend', find.text('*+')), findsOneWidget);
      expect(_row('Changes (2)'), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('what is folded and unfolded is kept while the mode is away', (
      tester,
    ) async {
      final rig = await _open(tester, before: three, all: true);
      await _fold(tester, 'backend');
      await _fold(tester, 'web');
      expect(_row('edit mine.txt'), findsNothing);

      await _tap(tester, _named(RightPanelButton.shut));
      expect(find.byType(GitMode), findsNothing);
      await _side(tester, 'Git');

      expect(
        [
          for (final n in ['backend', 'web', 'infra']) _opened(tester, n),
        ],
        [false, true, false],
      );
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('a folded one syncs where it is, and opens when the sync '
        'stops', (tester) async {
      final rig = await _open(tester, before: three, all: true);
      final button = _inSection('web', find.byType(TuiSyncButton));

      await _tap(tester, button);

      expect(_opened(tester, 'web'), isFalse);
      expect(tester.widget<TuiSyncButton>(button).ahead, 0);
      expect(tester.widget<TuiSyncButton>(button).behind, 0);

      await tester.runAsync(() async {
        rig.host.git('web', ['remote', 'set-url', 'origin', '/nowhere']);
      });
      await _tap(tester, button);

      expect(_opened(tester, 'web'), isTrue);
      expect(find.textContaining('Pull failed: '), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('two in one repository share a section, named for it', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.repository('mono');
          host.write('mono/app/main.go', 'a\n');
          host.write('mono/lib/util.go', 'b\n');
          host.repository('web');
          host.projects({
            'app': host.path('mono/app'),
            'lib': host.path('mono/lib'),
            'web': host.path('web'),
          });
        },
        all: true,
      );

      expect(find.byType(TuiRepoHeader), findsNWidgets(2));
      expect(_section('mono'), findsOneWidget);
      expect(_section('web'), findsOneWidget);
      expect(_opened(tester, 'mono'), isTrue);
      expect(_row('Changes (2)'), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('one that fails or is slow holds up no other', (tester) async {
      final held = Completer<void>();
      final rig = await _open(
        tester,
        before: (host) {
          for (final name in ['good', 'slow', 'broken']) {
            host.repository(name);
          }
          host.write('good/limiter.go', 'edited\n');
          Directory(host.path('bare')).createSync();
          host.projects({
            for (final name in ['good', 'slow', 'broken', 'bare'])
              name: host.path(name),
          });
          host.before = (command) async {
            if (!command.contains("'status'")) return;
            if (command.contains("/slow'")) await held.future;
            if (command.contains("/broken'")) {
              throw const GitException('the disk is on fire');
            }
          };
        },
        all: true,
      );

      expect(_row('Changes (1)'), findsOneWidget);
      expect(_inSection('broken', find.text('Could not read')), findsOneWidget);
      expect(_inSection('bare', find.text('Not a repository')), findsOneWidget);
      expect(_inSection('slow', find.byType(SidebarSpinner)), findsOneWidget);
      expect(_inSection('slow', find.byType(TuiBranchChip)), findsNothing);

      // Today's offers, once opened.
      await _fold(tester, 'broken');
      expect(_in('the disk is on fire'), findsOneWidget);
      await _fold(tester, 'bare');
      expect(_button('Initialize'), findsOneWidget);

      held.complete();
      await _settle(tester);
      expect(_inSection('slow', find.byType(TuiBranchChip)), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('twelve are read no more at a time than Files searches, and a '
        'slow one stops none of the rest', (tester) async {
      final held = Completer<void>();
      final rig = await _open(
        tester,
        before: (host) {
          for (var i = 0; i < 12; i++) {
            host.repository('p$i');
          }
          host.projects({for (var i = 0; i < 12; i++) 'p$i': host.path('p$i')});
          host.before = (command) async {
            if (command.contains("/p1'") && command.contains("'status'")) {
              await held.future;
            }
          };
        },
        all: true,
      );

      expect(rig.host.most, FilesModeController.parallel);
      // The other eleven are read, the held one keeping its place.
      expect(find.byType(TuiBranchChip), findsNWidgets(11));
      expect(_inSection('p1', find.byType(SidebarSpinner)), findsOneWidget);

      held.complete();
      await _settle(tester);
      expect(find.byType(TuiBranchChip), findsNWidgets(12));
      expect(rig.host.most, FilesModeController.parallel);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('each menu reads and branches its own repository', (
      tester,
    ) async {
      final rig = await _open(tester, before: three, all: true);
      await _fold(tester, 'web');
      await tester.runAsync(() async => rig.host.write('web/later.txt', 'l\n'));
      expect(_row('later.txt'), findsNothing);

      // The second open section's ⋮.
      await _menu(tester, 'Refresh', at: 1);
      expect(_row('later.txt'), findsOneWidget);

      await _menu(tester, 'New branch…', at: 1);
      await tester.enterText(
        find.widgetWithText(TuiInput, 'Branch name'),
        'topic',
      );
      await _tap(tester, _named('Create'));
      expect(rig.host.git('web', ['branch', '--show-current']), 'topic');
      expect(rig.host.git('backend', ['branch', '--show-current']), 'main');
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('one project has no section to fold', (tester) async {
      final rig = await _open(tester, before: _changes);
      expect(find.byType(TuiRepoHeader), findsNothing);
      expect(_in('Git · svc'), findsOneWidget);
      expect(_named('Branch main'), findsOneWidget);
      expect(_row('Changes (1)'), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('on a phone a header and its buttons take a thumb', (
      tester,
    ) async {
      final rig = await _open(tester, before: three, all: true);
      await _phone(tester);
      for (final name in ['backend', 'web', 'infra']) {
        expect(
          tester.getSize(_section(name)).height,
          greaterThanOrEqualTo(44),
          reason: name,
        );
      }
      expect(
        tester.getSize(_inSection('web', find.byType(TuiSyncButton))).height,
        greaterThanOrEqualTo(44),
      );
      expect(tester.takeException(), isNull);
      await _end(tester, rig);
    }, variant: mac);
  });

  group('the controller', () {
    late _Host host;
    late Directory sandbox;

    setUp(() {
      sandbox = Directory(
        Directory.systemTemp
            .createTempSync('v2-git-ctl')
            .resolveSymbolicLinksSync(),
      );
      host = _Host(sandbox)..repository('api');
    });
    tearDown(() => sandbox.deleteSync(recursive: true));

    GitModeController controller({GitRunner? run}) {
      final git = GitModeController(
        run: run ?? host.lines,
        folder: host.path('api'),
      );
      addTearDown(git.dispose);
      return git;
    }

    test('asked to read again while it is still looking, does not say there '
        'is no repository', () async {
      final git = controller();
      final said = <bool>[];
      git.addListener(() => said.add(git.notRepository));

      await Future.wait([git.refresh(), git.refresh()]);

      expect(said, everyElement(isFalse));
      expect(git.branch, 'main');
      expect(git.reading, isFalse);
    });

    test('lists the last 50 commits, as v1 does', () async {
      host.history('api', 52);
      final git = controller();

      await git.refresh();

      expect(git.log, hasLength(50));
    });

    test('a change made while it is reading leaves nothing spinning', () async {
      final git = controller();
      await git.refresh();
      host.write('api/limiter.go', 'edited\n');

      final reading = git.refresh();
      await git.stage('limiter.go', root: git.repo!.root);
      await reading;

      expect(git.reading, isFalse);
      expect(git.acting, isFalse);
      expect(git.staged.single.path, 'limiter.go');
    });

    test(
      'a search for repositories that fails is a read that failed',
      () async {
        for (final thrown in <Object>[
          const GitException('git: not found'),
          StateError('the channel closed'),
        ]) {
          final git = controller(run: (_) => throw thrown);
          await git.refresh();
          expect(
            git.readError,
            contains(switch (thrown) {
              GitException() => 'git: not found',
              _ => 'the channel closed',
            }),
          );
          expect(git.notRepository, isFalse);
        }
      },
    );

    test('says which way a change, a read, a push or a pull failed', () async {
      String? failing;
      Object thrown = const GitException('fatal: no\nhint: try');
      final git = controller(
        run: (command) {
          if (failing != null && command.contains(failing)) throw thrown;
          return host.lines(command);
        },
      );
      await git.refresh();

      await git.pullThenPush(root: git.repo!.root);
      expect(
        git.syncError,
        'Push failed: There is no remote to push this branch to.',
      );
      host.git('api', ['clone', '--quiet', '--bare', '.', host.path('o.git')]);
      host.git('api', ['remote', 'add', 'origin', host.path('o.git')]);
      host.git('api', ['fetch', '--quiet', 'origin']);
      host.git('api', ['branch', '--quiet', '-u', 'origin/main']);
      failing = "'pull'";
      await git.pullThenPush(root: git.repo!.root);
      expect(git.syncError, 'Pull failed: no');

      failing = "'commit'";
      thrown = const GitException('*** Please tell me who you are.');
      git.draft(git.repo!.root).text = 'Try';
      expect(await git.commit(git.repo!.root), (null, null));
      expect(git.commitError, 'Commit failed: user.name is not set');

      // Whatever else a transport throws is said too.
      failing = "'add'";
      thrown = StateError('the channel closed');
      expect(
        await git.stage('limiter.go', root: git.repo!.root),
        contains('the channel closed'),
      );

      // A read that fails after a change is the card's to say.
      failing = "'status'";
      await git.stage('limiter.go', root: git.repo!.root);
      expect(git.readError, contains('the channel closed'));
      failing = null;
      await git.refresh();
      expect(git.readError, isNull);

      // A diff is still offered when its counts cannot be read.
      failing = "'--numstat'";
      thrown = const GitException('no');
      final diff = await git.commitDiff(git.repo!, git.log.first);
      expect(diff.subtitle, 'edit limiter.go');

      // A binary-only commit omits +0 −0 from its diff subtitle.
      failing = null;
      File(host.path('api/logo.png'))
          .writeAsBytesSync([0x89, 0x50, 0x4e, 0x47, 0x00, 0x01]);
      host.git('api', ['add', 'logo.png']);
      host.git('api', ['commit', '--quiet', '-m', 'add logo']);
      await git.refresh();
      final binaryDiff = await git.commitDiff(git.repo!, git.log.first);
      expect(binaryDiff.subtitle, 'add logo · 1 file');

      // Branches that cannot be listed leave the rest.
      failing = "'for-each-ref'";
      await git.refresh();
      expect(git.branches, isEmpty);
      expect(git.branch, 'main');
    });

    test(
      'moved to another folder mid-read, keeps only the new folder’s',
      () async {
        host.repository('web');
        final git = controller();
        host.holdStatus = Completer<void>();
        final first = git.refresh();
        while (!host.asked.any((c) => c.contains("'status'"))) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        git.moveTo(host.path('web'));
        host.holdStatus!.complete();
        await first;
        while (git.reading) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(git.repo!.name, 'web');
        expect(git.status, isEmpty);
        expect(git.readError, isNull);
      },
    );

    group('sync', () {
      /// `api` and `theirs`, clones of one remote.
      Future<GitModeController> cloned() async {
        Directory(host.path('api')).deleteSync(recursive: true);
        host.cloned();
        final git = controller();
        await git.refresh();
        return git;
      }

      void theirs(String file, String text) {
        host.commit('theirs', file, text);
        host.git('theirs', ['push', '--quiet']);
      }

      String head(String dir) => host.git(dir, ['rev-parse', 'main']);
      Iterable<String> pushes() =>
          host.asked.where((c) => c.contains("'push'"));

      test('ahead only pushes', () async {
        final git = await cloned();
        host.commit('api', 'mine.txt', 'm\n');

        await git.pullThenPush(root: git.repo!.root);

        expect(head('origin.git'), head('api'));
        expect((git.sync!.ahead, git.sync!.behind), (0, 0));
        expect(git.syncError, isNull);
      });

      test('behind only pulls, and pushes nothing', () async {
        final git = await cloned();
        theirs('theirs.txt', 't\n');

        await git.pullThenPush(root: git.repo!.root);

        expect(head('api'), head('theirs'));
        expect(pushes(), isEmpty);
        expect(git.syncError, isNull);
      });

      test('ahead and behind pulls, then pushes', () async {
        final git = await cloned();
        theirs('theirs.txt', 't\n');
        host.commit('api', 'mine.txt', 'm\n');

        await git.pullThenPush(root: git.repo!.root);

        expect(head('origin.git'), head('api'));
        expect(host.read('api/theirs.txt'), 't\n');
        expect((git.sync!.ahead, git.sync!.behind), (0, 0));
      });

      test('a pull that conflicts pushes nothing', () async {
        final git = await cloned();
        theirs('limiter.go', 'theirs\n');
        host.commit('api', 'limiter.go', 'mine\n');
        final remote = head('origin.git');

        await git.pullThenPush(root: git.repo!.root);

        expect(git.syncError, 'Pull stopped: conflicts in 1 file');
        expect(pushes(), isEmpty);
        expect(head('origin.git'), remote);
        expect(git.status.single.worktree, GitChange.conflicted);
      });

      test('a pull git refuses pushes nothing', () async {
        final git = await cloned();
        host.commit('api', 'mine.txt', 'm\n');
        final remote = head('origin.git');
        // It cannot be pulled from, though it could be pushed to.
        host.git('api', ['config', 'remote.origin.url', host.path('nowhere')]);
        host.git('api', [
          'config',
          'remote.origin.pushurl',
          host.path('origin.git'),
        ]);

        await git.pullThenPush(root: git.repo!.root);

        expect(git.syncError, startsWith('Pull failed: '));
        expect(pushes(), isEmpty);
        expect(head('origin.git'), remote);
        expect(git.progress, isNull);
      });

      test('a branch with no upstream is published', () async {
        final git = await cloned();
        host.git('api', ['switch', '--quiet', '-c', 'topic']);
        host.commit('api', 'topic.txt', 'x\n');
        await git.refresh();
        expect(git.sync!.upstream, isFalse);
        expect(git.sync!.publishTo, 'origin');

        await git.pullThenPush(root: git.repo!.root);

        expect(
          host.git('origin.git', ['rev-parse', 'topic']),
          host.git('api', ['rev-parse', 'topic']),
        );
        expect(git.sync!.upstream, isTrue);
        expect(git.syncError, isNull);
      });

      test(
        'a pull that conflicts after moving says nothing on the new repository',
        () async {
          host.repository('web');
          final git = await cloned();
          final apiRoot = git.repo!.root;
          theirs('limiter.go', 'theirs\n');
          host.commit('api', 'limiter.go', 'mine\n');
          final held = Completer<void>();
          final pulling = Completer<void>();
          host.before = (command) async {
            if (command.contains("'pull'") && !pulling.isCompleted) {
              pulling.complete();
              await held.future;
            }
          };

          final syncing = git.pullThenPush(root: apiRoot);
          await pulling.future;
          expect(git.progress, 'Syncing main…');

          git.moveTo(host.path('web'));
          while (git.reading || git.repo?.name != 'web') {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(git.progress, isNull);

          held.complete();
          final why = await syncing;
          expect(why, 'Pull stopped: conflicts in 1 file');
          expect(git.syncError, isNull);
          expect(git.rejected, isFalse);
          expect(git.progress, isNull);
        },
      );

      test(
        'a push rejected after moving says nothing on the new repository',
        () async {
          host.repository('web');
          final git = await cloned();
          final apiRoot = git.repo!.root;
          host.commit('api', 'mine.txt', 'm\n');
          final held = Completer<void>();
          final pushing = Completer<void>();
          host.before = (command) async {
            if (command.contains("'push'") && !pushing.isCompleted) {
              theirs('later.txt', 'l\n');
              pushing.complete();
              await held.future;
            }
          };

          final syncing = git.pullThenPush(root: apiRoot);
          await pushing.future;
          expect(git.progress, 'Syncing main…');

          git.moveTo(host.path('web'));
          while (git.reading || git.repo?.name != 'web') {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(git.progress, isNull);

          final askedBefore = host.asked.length;
          held.complete();
          final why = await syncing;
          expect(why, const GitPushRejected().message);
          expect(git.rejected, isFalse);
          expect(git.syncError, isNull);
          expect(git.progress, isNull);
          final fetchesAfter = host.asked
              .skip(askedBefore)
              .where((c) => c.contains("'fetch'"))
              .toList();
          expect(fetchesAfter, isNotEmpty);
          expect(
            fetchesAfter.every((c) => c.contains(host.path('api'))),
            isTrue,
          );
          expect(
            fetchesAfter.any((c) => c.contains(host.path('web'))),
            isFalse,
          );
        },
      );
    });

    test('words typed while a commit runs are kept', () async {
      host.write('api/limiter.go', 'one\ntwo\nthree\n');
      final git = controller();
      await git.refresh();
      final root = git.repo!.root;
      await git.stage('limiter.go', root: root);
      git.draft(root).text = 'first';
      final held = Completer<void>();
      final committing = Completer<void>();
      host.before = (command) async {
        if (command.contains("'commit'") && !committing.isCompleted) {
          committing.complete();
          await held.future;
        }
      };

      final done = git.commit(root);
      await committing.future;
      git.draft(root).text = 'next';
      held.complete();
      final (sha, why) = await done;

      expect(sha, isNotNull);
      expect(why, isNull);
      expect(git.draft(root).text, 'next');
      expect(host.git('api', ['log', '-1', '--pretty=%s']), 'first');
    });

    test(
      'what was asked about one repository is not done to another',
      () async {
        host.repository('other');
        for (final repo in ['api', 'other']) {
          host.git(repo, ['branch', 'side']);
          host.write('$repo/loose', 'l');
          host.write('$repo/build/out', 'o');
        }
        final git = controller();
        await git.refresh();
        final root = git.repo!.root;
        final loose = git.status.singleWhere((e) => e.path == 'loose');
        final side = git.branches.firstWhere((b) => b.name == 'side');
        final (told, _) = await git.lookAtFolder(root, 'build/');

        git.moveTo(host.path('other'));
        while (git.reading || git.repo?.name != 'other') {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        const moved = GitModeController.moved;
        expect(await git.discard(loose, root: root), moved);
        expect(await git.discardFolder(root, 'build/', told!), (null, moved));
        expect(await git.lookAtFolder(root, 'build/'), (null, moved));
        expect(await git.switchTo(side, root: root), isFalse);
        expect(git.branchError, 'Cannot switch: $moved');
        expect(await git.pullThenPush(root: root), moved);
        git.branchName.text = 'stale-branch';
        expect(await git.createBranch(root: root), moved);
        expect(git.nameError, isNull);
        for (final file in ['loose', 'build/out']) {
          expect(File(host.path('other/$file')).existsSync(), isTrue);
          expect(File(host.path('api/$file')).existsSync(), isTrue);
        }
        expect(host.git('other', ['branch', '--show-current']).trim(), 'main');
        expect(host.git('other', ['branch', '--list', 'stale-branch']), '');
      },
    );

    testWidgets('a folded multi-project header turns off its repository menu '
        'when not connected', (tester) async {
      host.repository('web');
      host.git('api', ['worktree', 'add', '-b', 'wt', host.path('api-wt')]);
      final api = controller();
      final web = GitModeController(run: host.lines, folder: host.path('web'));
      addTearDown(web.dispose);
      await tester.runAsync(() async {
        await api.refresh();
        await web.refresh();
      });
      final view = GitViewState();
      addTearDown(view.dispose);
      view.setOpen(api.checkout ?? api, true);
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: GitMode(
              projects: [
                (
                  controller: api,
                  title: 'api',
                  picked: true,
                  onOpenTerminal: null,
                ),
                (
                  controller: web,
                  title: 'web',
                  picked: false,
                  onOpenTerminal: null,
                ),
              ],
              view: view,
              hostName: 'box',
              connected: false,
              keepsList: true,
              onRetry: () async {},
              onOpenDiff: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.widget<TuiRepoHeader>(_section('api')).onPickName, isNull);
    });

    test('a discard whose answer is lost says so and reads the list '
        'again', () async {
      host.write('api/build/a', 'a');
      final git = controller(
        run: (command) async* {
          final answer = await host.lines(command).toList();
          if (!command.contains('clean --force')) {
            yield* Stream.fromIterable(answer);
          }
        },
      );
      await git.refresh();
      final root = git.repo!.root;
      final (told, _) = await git.lookAtFolder(root, 'build/');

      final (now, why) = await git.discardFolder(root, 'build/', told!);

      expect(now, isNull);
      expect(why, contains('not known whether the files were deleted'));
      expect(git.folders, isEmpty);
    });

    test('a switch git refuses says why, and an init that fails too', () async {
      var fail = false;
      final git = controller(
        run: (command) {
          if (fail && command.contains("'switch'")) {
            throw const GitException('error: a merge is in progress');
          }
          if (fail && command.contains("'init'")) {
            throw const GitException('read-only file system');
          }
          return host.lines(command);
        },
      );
      host.git('api', ['branch', 'other']);
      await git.refresh();
      final other = git.branches.firstWhere((b) => b.name == 'other');
      fail = true;

      await git.switchTo(other, root: git.repo!.root);
      expect(git.branchError, 'Cannot switch: a merge is in progress');
      await git.init();
      expect(git.readError, 'read-only file system');
      expect(git.acting, isFalse);
    });
  });

  group('with no workspace, an open terminal', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    final noWorkspace = _inPanel(find.text('No workspace yet'));

    /// A terminal of the host's, in [folder] under the sandbox.
    Future<(LiveSession, _Term)> shell(
      WidgetTester tester,
      _Rig rig,
      String? folder,
    ) async {
      final term = _Term(rig.host);
      if (folder != null) rig.host.cwd[term] = rig.host.path(folder);
      final session = rig.sessions.open(mine, transport: (_, _) => term);
      await tester.runAsync(() => session.connect(secrets: rig.secrets));
      await _settle(tester);
      return (session, term);
    }

    /// Two repositories with a change each, and no workspace.
    void two(_Host host) {
      for (final name in ['api', 'web']) {
        host.repository(name);
        host.write('$name/limiter.go', 'changed in $name\n');
      }
      host.write('api/sub/.keep', '');
    }

    testWidgets('is where Git looks: its repository, as v1 did, and the next '
        'one after a cd and Refresh', (tester) async {
      final rig = await _open(tester, before: two, connect: false);
      expect(noWorkspace, findsOneWidget);
      final (session, term) = await shell(tester, rig, 'api/sub');

      expect(noWorkspace, findsNothing);
      expect(_in('Git · api'), findsOneWidget);
      expect(_row('limiter.go'), findsOneWidget);
      await _tap(tester, _action('Open in terminal'));
      expect(rig.terminals, [('mine', rig.host.path('api'), null)]);
      await _tap(tester, _row('limiter.go'));
      expect(await _read(tester, rig.opened.single), contains('in api'));

      await tester.enterText(find.byType(TextField), 'half a message');
      rig.host.cwd[term] = rig.host.path('web');
      await _settle(tester);
      // Nothing tells of a cd: Refresh asks.
      expect(_in('Git · api'), findsOneWidget);
      await _menu(tester, 'Refresh');
      expect(_in('Git · web'), findsOneWidget);
      // The message is the repository's it was typed for.
      expect(find.text('half a message'), findsNothing);
      rig.host.cwd[term] = rig.host.path('api');
      await _menu(tester, 'Refresh');
      expect(find.text('half a message'), findsOneWidget);
      rig.host.cwd[term] = rig.host.path('web');
      await _menu(tester, 'Refresh');
      await _tap(tester, _action('Open in terminal'));
      expect(rig.terminals.last, ('mine', rig.host.path('web'), 7));

      // A phone's tab has the screen to itself: Hosts has the bar of modes.
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await _tap(tester, find.byTooltip('Home'));
      await _tap(tester, _named('Git mode'));
      expect(_in('CHANGES (1)'), findsOneWidget);

      // Closed, there is nothing to follow, and a diff has no way to the
      // host.
      final diff = rig.opened.single;
      rig.sessions.close(session.id);
      await _settle(tester);
      await _tap(tester, _named('Git mode'));
      expect(find.text('No workspace yet'), findsOneWidget);
      expect(await _read(tester, diff), 'Not connected.');
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('is the one showing, and no files-only connection', (
      tester,
    ) async {
      final rig = await _open(tester, before: two, connect: false);
      final (first, _) = await shell(tester, rig, 'api');
      final (second, _) = await shell(tester, rig, 'web');
      expect(_in('Git · web'), findsOneWidget);
      rig.sessions.select(first.id);
      await _settle(tester);
      expect(_in('Git · api'), findsOneWidget);

      final files = rig.sessions.create(
        mine,
        transport: (_, _) => _Term(rig.host),
        filesOnly: true,
      );
      await tester.runAsync(() => files.connect(secrets: rig.secrets));
      rig.sessions.add(files);
      // Another host's shell showing: the newest of this one's is followed.
      rig.sessions.open(
        mine.copyWith(id: 'theirs'),
        transport: (_, _) => _Term(rig.host),
      );
      await _settle(tester);
      expect(followedShell(rig.sessions, mine), second);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('is followed where the sidebar cannot reach the host, and '
        'where the shell cannot say where it is, from home, late as it may '
        'be', (tester) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.repository('api');
          host.holdCwd = Completer<void>();
        },
        connect: false,
        reachable: false,
      );
      await shell(tester, rig, null);
      expect(find.byType(GitHostCard), findsNothing);
      expect(_in('Git · api'), findsNothing);
      // The host is given three seconds to say.
      await tester.pump(const Duration(seconds: 4));
      await _settle(tester);
      expect(_in('Git · api'), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('is followed too where the workspace has no project, New '
        'project kept as a row over it', (tester) async {
      final rig = await _open(
        tester,
        before: (host) {
          two(host);
          host.workspace(project: false);
        },
      );
      final whole = find.text('Git shows the repository of a project.');
      expect(whole, findsOneWidget);
      await shell(tester, rig, 'api');

      expect(whole, findsNothing);
      expect(_in('Git · api'), findsOneWidget);
      await _tap(tester, _row('New project'));
      expect(find.text('New project'), findsWidgets);
      await _tap(tester, _dialogButton('Cancel'));

      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await _tap(tester, find.byTooltip('Home'));
      await _tap(tester, _named('Git mode'));
      expect(_height(tester, _row('New project')), greaterThanOrEqualTo(44));
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('in no repository says so, offering none', (tester) async {
      final rig = await _open(
        tester,
        before: (host) => host.write('notes/a.txt', 'a'),
        connect: false,
      );
      await shell(tester, rig, 'notes');
      expect(find.text('Not a Git repository'), findsOneWidget);
      expect(find.text('notes is not under version control.'), findsOneWidget);
      expect(_button('Initialize'), findsNothing);
      await _end(tester, rig);
    }, variant: mac);
  });

  /// Picks [label] from the ⋮ of Files' head.
  Future<void> filesAction(WidgetTester tester, String label) async {
    await _tap(tester, find.byTooltip('Tree actions'));
    await _tap(tester, find.text(label));
  }

  group('with no workspace, Files', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    final noWorkspace = _inPanel(find.text('No workspace yet'));

    Finder files(String text) => find.descendant(
      of: find.byKey(FilesModeBody.bodyKey),
      matching: find.text(text),
    );
    bool selected(WidgetTester tester, String label) =>
        tester.widget<SidebarRow>(_row(label)).selected;
    // The folder the head says it hangs from; it draws the name alone.
    String? hungFrom(WidgetTester tester) => tester
        .widget<TuiSectionLabel>(find.byKey(const ValueKey('files-root')))
        .tooltip;

    Future<(LiveSession, _Term)> shell(
      WidgetTester tester,
      _Rig rig,
      String folder,
    ) async {
      final term = _Browsing(rig.host);
      rig.host.cwd[term] = rig.host.path(folder);
      final session = rig.sessions.open(mine, transport: (_, _) => term);
      await tester.runAsync(() => session.connect(secrets: rig.secrets));
      await _settle(tester);
      return (session, term);
    }

    /// The sidebar on Files, with no connection of its own to the host.
    Future<_Rig> open(
      WidgetTester tester,
      void Function(_Host host) before,
    ) async {
      final rig = await _open(tester, before: before, connect: false);
      await _tap(tester, _panelTab('Files'));
      return rig;
    }

    void two(_Host host) {
      host.write('api/sub/deep.go', 'needle\n');
      host.write('web/page.ts', 'x\n');
    }

    testWidgets('is the tree from home, opened down to the terminal\'s folder '
        'and drawn there, and follows a cd at Refresh', (tester) async {
      final rig = await open(tester, two);
      expect(noWorkspace, findsOneWidget);
      final (_, term) = await shell(tester, rig, 'api/sub');

      expect(noWorkspace, findsNothing);
      // The folder is the header: there is no project to pick.
      expect(files('~'), findsOneWidget);
      expect(_row('web'), findsOneWidget);
      expect(_row('deep.go'), findsOneWidget);
      expect(selected(tester, 'sub'), isTrue);
      expect(selected(tester, 'api'), isFalse);

      // Shut, it stays shut while the terminal stays where it is.
      await _tap(tester, _row('sub'));
      await filesAction(tester, 'Refresh');
      expect(_row('deep.go'), findsNothing);

      rig.host.cwd[term] = rig.host.path('web');
      await _settle(tester);
      expect(_row('page.ts'), findsNothing);
      await filesAction(tester, 'Refresh');
      expect(_row('page.ts'), findsOneWidget);
      expect(selected(tester, 'web'), isTrue);
      expect(selected(tester, 'sub'), isFalse);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('waits for the host\'s first connection before it follows the '
        'terminal', (tester) async {
      // Git, shown first, could not reach the host.
      final rig = await _open(
        tester,
        before: two,
        connect: false,
        reachable: false,
      );
      await shell(tester, rig, 'web');
      expect(rig.connects, 1);

      await tester.tap(_panelTab('Files'));
      await tester.pump();
      // Its workspaces may yet say the terminal is not what to show.
      expect(
        find.descendant(
          of: find.byKey(FilesModeBody.bodyKey),
          matching: find.byType(ShellFolder),
        ),
        findsNothing,
      );
      await _settle(tester);
      expect(rig.connects, 2);
      expect(_row('page.ts'), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('is read again when another tab is shown, and goes with the '
        'last terminal, coming back with the next', (tester) async {
      final rig = await open(tester, two);
      final (session, term) = await shell(tester, rig, 'api');
      rig.host.cwd[term] = rig.host.path('web');
      openLooseFile(rig.sessions, mine);
      await _settle(tester);
      expect(_row('page.ts'), findsOneWidget);

      // A folder that could not be read is read again with the next shell.
      rig.host.unreadable = true;
      await filesAction(tester, 'Refresh');
      expect(find.text('Could not read ~'), findsOneWidget);
      rig.sessions.close(session.id);
      await _settle(tester);
      expect(noWorkspace, findsOneWidget);
      rig.host.unreadable = false;
      await shell(tester, rig, 'web');
      expect(find.text('Could not read ~'), findsNothing);
      expect(_row('page.ts'), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    /// What a network that goes takes with it: the terminal's connection and
    /// the sidebar's.
    Future<void> dropAll(WidgetTester tester, _Rig rig, _Term term) async {
      rig.host.drop();
      (term.status as ValueNotifier<SessionStatus>).value =
          SessionStatus.failed;
      await _settle(tester);
    }

    const notConnected =
        'my box is not connected. Retry reconnects, then reads the folder '
        'again.';

    testWidgets('a dropped host keeps a card that says so, and Retry connects '
        'and reads the tree over the sidebar\'s connection', (tester) async {
      final rig = await open(tester, two);
      final (session, term) = await shell(tester, rig, 'api');
      final connects = rig.connects;
      await dropAll(tester, rig, term);

      expect(noWorkspace, findsNothing);
      expect(files('Could not read ~'), findsOneWidget);
      expect(files(notConnected), findsOneWidget);
      expect(_row('api'), findsNothing);
      // Another tab, another mode and back: it is still there.
      openLooseFile(rig.sessions, mine);
      await _tap(tester, _panelTab('Git'));
      await _tap(tester, _panelTab('Files'));
      expect(files('Could not read ~'), findsOneWidget);

      await _tap(tester, _named('Retry'));
      expect(rig.connects, connects + 1);
      expect(files('Could not read ~'), findsNothing);
      expect(_row('deep.go'), findsNothing);
      expect(_row('sub'), findsOneWidget);
      expect(session.isConnected, isFalse);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('a terminal back up is followed again, and one closed while '
        'down leaves no card', (tester) async {
      final rig = await open(tester, two);
      final (session, term) = await shell(tester, rig, 'api');
      await dropAll(tester, rig, term);
      expect(files(notConnected), findsOneWidget);

      (term.status as ValueNotifier<SessionStatus>).value =
          SessionStatus.connected;
      await _settle(tester);
      expect(files(notConnected), findsNothing);
      expect(_row('sub'), findsOneWidget);
      // The terminal's connection alone, the sidebar's still up.
      rig.host.back();
      await _settle(tester);
      final status = term.status as ValueNotifier<SessionStatus>;
      status.value = SessionStatus.failed;
      await _settle(tester);
      expect(files(notConnected), findsOneWidget);
      status.value = SessionStatus.connected;
      await _settle(tester);
      expect(files(notConnected), findsNothing);
      status.value = SessionStatus.failed;
      await _settle(tester);
      expect(files(notConnected), findsOneWidget);

      rig.sessions.close(session.id);
      await _settle(tester);
      expect(files(notConnected), findsNothing);
      expect(noWorkspace, findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('a drop during a content search says so, and Retry searches '
        'again', (tester) async {
      final rig = await open(tester, two);
      final (_, term) = await shell(tester, rig, 'api');
      expect(rig.shell.searchFiles(), isTrue);
      await _settle(tester);
      final held = rig.host.holdSearch = Completer<void>();
      await tester.enterText(find.byType(TextField), 'needle');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Searching…'), findsOneWidget);

      await dropAll(tester, rig, term);
      expect(noWorkspace, findsNothing);
      expect(files('Search stopped'), findsOneWidget);
      expect(files('my box dropped during the search.'), findsOneWidget);
      expect(find.text('Searching…'), findsNothing);

      // The answer of the dropped search changes nothing.
      held.complete();
      rig.host.holdSearch = null;
      await _settle(tester);
      expect(files('Search stopped'), findsOneWidget);

      await _tap(tester, _named('Retry'));
      expect(files('Search stopped'), findsNothing);
      expect(find.text('1 result'), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('hangs from the host\'s root, and from a folder outside it '
        'with a way back', (tester) async {
      final rig = await _open(
        tester,
        before: two,
        connect: false,
        saved: (host) => mine.copyWith(fileRoot: host.path('api')),
      );
      await _tap(tester, _panelTab('Files'));
      final (_, term) = await shell(tester, rig, 'web');

      expect(hungFrom(tester), '~/web');
      expect(_row('page.ts'), findsOneWidget);
      // A filter names the folder the tree is on.
      await tester.enterText(find.byType(TextField), 'zzz');
      await _settle(tester);
      expect(find.text("No files match 'zzz' in ~/web"), findsOneWidget);
      await tester.enterText(find.byType(TextField), '');
      await _settle(tester);
      // Within the root again, the tree is the root's own.
      rig.host.cwd[term] = rig.host.path('api/sub');
      await filesAction(tester, 'Refresh');
      expect(hungFrom(tester), '~/api');
      expect(selected(tester, 'sub'), isTrue);

      rig.host.cwd[term] = rig.host.path('web');
      await filesAction(tester, 'Refresh');
      await _tap(tester, find.byKey(const ValueKey('files-root')));
      await _tap(tester, find.text('Back to the previous folder'));
      expect(hungFrom(tester), '~/api');
      // Back where the user put it, and not taken away again.
      await filesAction(tester, 'Refresh');
      expect(hungFrom(tester), '~/api');
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('scrolls to a folder far down the tree', (tester) async {
      final rig = await open(tester, (host) {
        for (var i = 0; i < 80; i++) {
          host.write('d${'$i'.padLeft(2, '0')}/f', 'x');
        }
      });
      await shell(tester, rig, 'd70');
      expect(_row('d70').hitTestable(), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('searches and filters the folder, naming no project', (
      tester,
    ) async {
      final rig = await open(tester, two);
      await shell(tester, rig, 'api');

      await tester.enterText(find.byType(TextField), 'zzz');
      await _settle(tester);
      expect(find.text("No files match 'zzz' in ~"), findsOneWidget);

      // What ⌘⇧F asks, as with a workspace.
      expect(rig.shell.searchFiles(), isTrue);
      await _settle(tester);
      expect(
        find.text('Search runs across ~ as you type, ignoring case.'),
        findsOneWidget,
      );

      await tester.enterText(find.byType(TextField), 'needle');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Searching…'), findsOneWidget);
      await _settle(tester);
      expect(find.text('1 result'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'nothing here');
      await tester.pump(const Duration(milliseconds: 300));
      await _settle(tester);
      expect(find.text("Nothing matches 'nothing here' in ~."), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('waits for the host\'s workspaces to be read before it follows '
        'a terminal', (tester) async {
      final rig = await _open(
        tester,
        before: two,
        connect: false,
        holdConnect: true,
      );
      await shell(tester, rig, 'api');
      await _tap(tester, _panelTab('Files'));
      expect(_row('api'), findsNothing);

      rig.holdConnect!.complete();
      await _settle(tester);
      expect(_row('api'), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('follows the terminal where a workspace has no project too, '
        'New project staying over it', (tester) async {
      final rig = await _open(
        tester,
        before: (host) {
          two(host);
          host.workspace(project: false);
        },
      );
      await _tap(tester, _panelTab('Files'));
      // With no terminal, the workspace says it has none.
      expect(find.text('This workspace has no project.'), findsOneWidget);
      expect(_row('New project'), findsNothing);
      await shell(tester, rig, 'api');
      expect(find.text('This workspace has no project.'), findsNothing);
      expect(selected(tester, 'api'), isTrue);
      expect(_row('New project'), findsOneWidget);
      await _tap(tester, _row('New project'));
      expect(find.byType(TuiDialog), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('on a phone has the same in its sheet', (tester) async {
      final rig = await open(tester, two);
      final (_, term) = await shell(tester, rig, 'api');
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await _tap(tester, find.byTooltip('Home'));
      await _tap(tester, _named('Files mode'));
      expect(selected(tester, 'api'), isTrue);

      rig.host.cwd[term] = rig.host.path('web');
      await _tap(tester, find.byTooltip('Tree actions'));
      await _tap(tester, _inSheet('Refresh'));
      expect(selected(tester, 'web'), isTrue);
      await _end(tester, rig);
    }, variant: mac);
  });

  group('This machine', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    final noWorkspace = _inPanel(find.text('No workspace yet'));

    // The rows with a ✕, which a desktop's shows only once pointed at.
    final closes = find.byWidgetPredicate(
      (w) => w is SidebarRow && w.close != null,
    );

    // Its folder is asked of the stand-in shell, not of this computer's kernel.
    setUp(() => localForegroundAvailable = false);
    tearDown(
      () => localForegroundAvailable = Platform.isMacOS || Platform.isLinux,
    );

    Future<LiveSession> shell(
      WidgetTester tester,
      _Rig rig,
      String folder,
    ) async {
      final term = _Browsing(rig.host);
      rig.host.cwd[term] = folder;
      final session = rig.sessions.open(localHost(), transport: (_, _) => term);
      await tester.runAsync(() => session.connect(secrets: rig.secrets));
      rig.home.opened(localHostId);
      await _settle(tester);
      return session;
    }

    testWidgets('is a host of its own with no host saved: its shells in the '
        'sidebar, Files and Git on their folder, and nothing connected', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        before: (host) => host.repository('api'),
        connect: false,
        hosts: false,
        machine: true,
      );
      await _tap(tester, _named('Home').first);
      // The sidebar's row, then the Home page's button: no tab, no panel
      // (#1138).
      expect(_row('Add host'), findsOneWidget);
      expect(_button('Add host'), findsOneWidget);
      await shell(tester, rig, rig.host.path('api'));

      expect(find.text('This machine'), findsOneWidget);
      // The page's alone, under the shell's tab.
      expect(_button('Add host'), findsNothing);
      expect(closes, findsOneWidget);
      expect(_inHome(rig.host.path('api')), findsOneWidget);
      // The sidebar is on this machine, which has no project yet: the panel
      // follows the shell's folder.
      expect(_row('Open folder'), findsOneWidget);

      await _side(tester, 'Files');
      expect(_row('limiter.go'), findsOneWidget);
      expect(noWorkspace, findsNothing);
      await _tap(tester, _panelTab('Git'));
      expect(_in('Git · api'), findsOneWidget);
      // A database needs no saved host: one with none is dialled from here.
      await _tap(tester, _named('Home').first);
      expect(_row('Add database'), findsOneWidget);
      expect(rig.connects, 0);

      // Closed from its row, there is nothing left to follow.
      rig.shell.showPlace();
      await _settle(tester);
      // Pointed at, the row shows its ✕.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(closes.first));
      await _settle(tester);
      await tester.tap(
        find.descendant(of: closes.first, matching: find.byIcon(Icons.close)),
      );
      await mouse.removePointer();
      await _settle(tester);
      expect(closes, findsNothing);
      // The last tab gone, the panel goes with it (#1138).
      expect(find.byKey(RightPanel.panelKey), findsNothing);
      expect(_named(RightPanelButton.open), findsNothing);
      expect(_named(RightPanelButton.shut), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('has its folder said from home, and a shell that is down '
        'listed with none', (tester) async {
      final rig = await _open(
        tester,
        before: (_) {},
        connect: false,
        machine: true,
      );
      await _tap(tester, _named('Home').first);
      final home = Platform.environment['HOME']!;
      await shell(tester, rig, '$home/code');
      expect(_inHome('~/code'), findsOneWidget);
      final other = _Browsing(rig.host);
      rig.host.cwd[other] = rig.host.path('api');
      final down = rig.sessions.open(localHost(), transport: (_, _) => other);
      await _settle(tester);
      expect(down.isConnected, isFalse);
      expect(closes, findsNWidgets(2));
      expect(_inHome('~/code'), findsOneWidget);
      // Up, it says its folder at once, not at the next look.
      await tester.runAsync(() => down.connect(secrets: rig.secrets));
      await _settle(tester);
      expect(_inHome('~/code'), findsOneWidget);
      expect(_inHome(rig.host.path('api')), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('is picked from the switcher unconnected, left for a host '
        'opened, and connected for its workspaces alone', (tester) async {
      final rig = await _open(
        tester,
        before: (_) {},
        connect: false,
        machine: true,
      );
      await _tap(tester, _named('Home').first);
      expect(rig.home.host?.id, 'mine');
      final before = rig.connects;
      await tester.runAsync(
        () => rig.home.pickHost(
          tester.element(find.byType(V2Shell)),
          localHostId,
        ),
      );
      await _settle(tester);
      expect(rig.home.onMachine, isTrue);
      expect(rig.connects, before);
      expect(rig.home.otherHosts.map((h) => h.id), ['mine']);
      // Nor by showing Files, which stands beside a tab of this machine
      // (#1138), one that no shell of its own is behind.
      openLooseFile(rig.sessions, localHost());
      await _settle(tester);
      await _tap(tester, _panelTab('Files'));
      expect(rig.connects, before);
      expect(_inPanel(_button('Create a workspace')), findsOneWidget);
      await _tap(tester, _named('Home').first);

      // A shell opened on a saved host takes the sidebar back; after that,
      // another's does not move it.
      rig.home.opened('mine');
      expect(rig.home.host?.id, 'mine');
      expect(rig.home.otherHosts.map((h) => h.id), [localHostId]);
      await tester.runAsync(
        () => rig.repository.upsert(mine.copyWith(id: 'two', label: 'Two')),
      );
      rig.home.show(profileStore.activeId, [
        mine,
        mine.copyWith(id: 'two', label: 'Two'),
      ]);
      // Only the switcher moves between saved hosts.
      rig.home.opened('two');
      expect(rig.home.host?.id, 'mine');
      rig.home.show(profileStore.activeId, [mine]);
      rig.home.opened(localHostId);

      openLooseFile(rig.sessions, localHost());
      await _settle(tester);
      // The setup card asks first: nothing is connected until it is told to.
      await _tap(tester, _inPanel(_button('Create a workspace')));
      expect(rig.connects, before);
      await _tap(tester, _button('Set up'));
      expect(rig.connects, before + 1);
      await _tap(tester, _button('Cancel'));
      expect(rig.home.known, isTrue);
      expect(rig.home.connectsUnasked, isTrue);
      // Named alone, asked and found without one.
      expect(find.text('This machine'), findsOneWidget);

      // Saved nowhere, and kept all the same.
      rig.home.prune(const {});
      await _settle(tester);
      expect(rig.home.linkTo(localHostId), isNotNull);
      expect(rig.home.onMachine, isTrue);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('has its agents in the palette with no host saved', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.workspace();
          final project =
              (host.agent.files['shop']!['projects']! as List).single as Map;
          project['tabs'] = [
            {'id': 't1', 'name': 'backend'},
          ];
        },
        connect: false,
        hosts: false,
        machine: true,
      );
      rig.home.opened(localHostId);
      await tester.runAsync(
        () => rig.home.ensureConnected(tester.element(find.byType(V2Shell))),
      );
      await _settle(tester);
      expect(rig.shell.openPalette(), isTrue);
      await _settle(tester);
      expect(
        find.descendant(
          of: find.byKey(paletteKey),
          matching: find.text('backend'),
        ),
        findsOneWidget,
      );
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('is no host where there are no shells of its own', (
      tester,
    ) async {
      final rig = await _open(tester, before: (_) {}, connect: false);
      rig.home.opened(localHostId);
      await _settle(tester);
      expect(rig.home.host?.id, 'mine');
      expect(rig.home.onMachine, isFalse);
      await _end(tester, rig);
    }, variant: mac);
  });

  group('a followed shell\'s folder', () {
    Future<List<String>> follow(WidgetTester tester, _Free shell) async {
      final read = <String>[];
      addTearDown(shell.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ShellFolder(
            shell: shell,
            tab: 1,
            onFolder: read.add,
            builder: (_, _) => const SizedBox(),
          ),
        ),
      );
      await tester.pump();
      return read;
    }

    testWidgets('is read every few seconds where asking is free, and not '
        'while the app is away', (tester) async {
      final shell = _Free();
      final read = await follow(tester, shell);
      expect(read, ['/a']);
      shell.where = '/b';
      await tester.pump(ShellFolder.every);
      expect(read, ['/a', '/b']);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      shell.where = '/c';
      await tester.pump(ShellFolder.every);
      expect(read, hasLength(2));
      // Back, it is asked for at once.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(read, ['/a', '/b', '/c']);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      // Off screen, nothing asks.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ShellFolder.every);
      expect(shell.asked, 3);
    });

    testWidgets('in tmux is asked for alone, its program left be', (
      tester,
    ) async {
      final shell = _Free(inTmux: true);
      expect(await follow(tester, shell), ['/a']);
      expect((shell.folders, shell.asked), (1, 0));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('over plain SSH is read once, and not polled', (tester) async {
      final temp = Directory.systemTemp.createTempSync('v2-cwd');
      addTearDown(() => temp.deleteSync(recursive: true));
      final host = _Host(temp);
      final term = _Term(host);
      host.cwd[term] = '/srv';
      final session = LiveSession(host: mine, transport: (_, _) => term);
      addTearDown(session.dispose);
      await tester.runAsync(
        () => session.connect(secrets: InMemorySecretStore()),
      );
      expect(session.folderReadsFree, isFalse);
      final read = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ShellFolder(
            shell: session,
            onFolder: read.add,
            builder: (_, _) => const SizedBox(),
          ),
        ),
      );
      await tester.pump();
      host.cwd[term] = '/var';
      await tester.pump(ShellFolder.every * 2);
      expect(read, ['/srv']);
      await tester.pumpWidget(const SizedBox());
    });

    test('is free to ask for on this machine', () {
      final local = LiveSession(host: localHost());
      addTearDown(local.dispose);
      expect(local.folderReadsFree, localForegroundAvailable);
    });
  });

  group('with a host and no workspace', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    final title = find.text('No workspace yet');
    final detail = find.text('Create a workspace on my box.');

    /// The button asks for the workspace's name, in the setup card.
    Future<void> asks(WidgetTester tester, Finder button) async {
      await _tap(tester, button);
      expect(find.text('Name your workspace'), findsOneWidget);
      await _tap(
        tester,
        find.byWidgetPredicate((w) => w is TuiButton && w.label == 'Cancel'),
      );
      expect(find.text('Name your workspace'), findsNothing);
    }

    testWidgets('the sidebar says so in Home, Files and Git, its field '
        'naming the host alone', (tester) async {
      final rig = await _open(tester, before: (_) {}, connect: false);
      // A database needs no workspace: Home has the way to add one.
      await _tap(tester, _named(RightPanelButton.shut));
      await _tap(tester, _named('Home').first);
      expect(title, findsNothing);
      expect(_row('Add database'), findsOneWidget);
      rig.shell.showPlace();
      await _settle(tester);
      expect(_at('my box'), findsOneWidget);
      // The sidebar's: the page beside it says so too.
      expect(
        find.descendant(
          of: find.byType(HomeMode),
          matching: find.text('No projects yet'),
        ),
        findsOneWidget,
      );
      await asks(tester, _row('Open folder'));
      // Home has no panel (#1138): beside a tab again.
      aTabBeside(rig.sessions, mine);
      await _settle(tester);
      for (final tab in ['Git', 'Files']) {
        await _side(tester, tab);
        expect(_inPanel(title), findsOneWidget, reason: tab);
        expect(_inPanel(detail), findsOneWidget, reason: tab);
        final panel = tester.getTopLeft(find.byKey(RightPanel.panelKey));
        expect(
          tester.getTopLeft(_inPanel(title)).dx - panel.dx,
          lessThan(40),
          reason: tab,
        );
        await asks(tester, _inPanel(_button('Create a workspace')));
      }
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('a phone says it in the middle of Files and Git, and in '
        'Home\'s list, the switcher saying No workspace alone', (tester) async {
      final rig = await _open(tester, before: (_) {}, connect: false);
      await _phone(tester);
      for (final mode in ['Git mode', 'Files mode', 'Home mode']) {
        await _tap(tester, _named(mode));
        expect(_row('No workspace'), findsOneWidget, reason: mode);
        expect(title, findsOneWidget, reason: mode);
        expect(detail, findsOneWidget, reason: mode);
        expect(
          _height(tester, _button('Create a workspace')),
          greaterThanOrEqualTo(44),
          reason: mode,
        );
        if (mode == 'Home mode') {
          expect(tester.getTopLeft(title).dx, lessThan(40));
        } else {
          expect(tester.getCenter(title).dx, closeTo(200, 1), reason: mode);
          expect(
            tester.getCenter(_button('Create a workspace')).dx,
            closeTo(200, 1),
            reason: mode,
          );
          // In the middle of the room under the switcher, not at its head.
          expect(tester.getTopLeft(title).dy, greaterThan(200), reason: mode);
        }
        await asks(tester, _button('Create a workspace'));
      }
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('a host that was never read is not said to have none', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        before: (_) {},
        connect: false,
        reachable: false,
      );
      await _tap(tester, _panelTab('Files'));
      expect(_at('my box'), findsOneWidget);
      expect(_inPanel(title), findsNothing);
      expect(_inPanel(detail), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('with no host, a phone\'s Files and Git offer to add one, in '
        'the middle', (tester) async {
      final rig = await _open(
        tester,
        before: (_) {},
        hosts: false,
        connect: false,
      );
      // No host, so no tab and, on a wide window, no panel (#1138).
      expect(find.byKey(RightPanel.panelKey), findsNothing);
      expect(_named(RightPanelButton.open), findsNothing);
      final add = find.text('Add a host, then create a workspace on it.');
      await _phone(tester);
      for (final mode in ['Git mode', 'Files mode']) {
        await _tap(tester, _named(mode));
        expect(add, findsOneWidget, reason: mode);
        expect(tester.getCenter(title).dx, closeTo(200, 1), reason: mode);
        expect(tester.getTopLeft(title).dy, greaterThan(200), reason: mode);
      }
      await _tap(tester, _button('Add host'));
      expect(find.byType(HostEditPage), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);
  });

  group('what a phone is shown of a change that is no plain file (#1284)', () {
    testWidgets('a submodule is a row, its diff the commit it is at', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.repository('dep');
          host.repository('api');
          host.git('api', [
            '-c',
            'protocol.file.allow=always',
            'submodule',
            'add',
            '--quiet',
            host.path('dep'),
            'libs/dep',
          ]);
          host.git('api', ['commit', '--quiet', '-am', 'with a submodule']);
          host.git('api/libs/dep', ['config', 'user.name', 'Ada']);
          host.git('api/libs/dep', ['config', 'user.email', 'ada@example.com']);
          host.commit('api/libs/dep', 'limiter.go', 'moved on\n');
          host.workspace(folder: '~/api');
        },
      );
      await _phone(tester);
      expect(_change('libs/dep'), findsOneWidget);
      await _tap(tester, _change('libs/dep'));
      expect(
        await tester.runAsync(rig.opened.single.read),
        contains('Subproject commit'),
      );
      await _end(tester, rig);
    });

    testWidgets('an untracked folder is one row that opens to its files', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.repository('api');
          host.write('api/new folder/a.md', 'a\n');
          host.write('api/new folder/sub/b.md', 'b\n');
          host.workspace(folder: '~/api');
        },
      );
      await _phone(tester);
      // A finger's row has its button showing, which says what it takes.
      expect(_action('Stage new folder/ (2 files)'), findsOneWidget);
      expect(_row('a.md'), findsNothing);
      await _tap(tester, _row('new folder/'));
      expect(_row('a.md'), findsOneWidget);
      expect(_change('sub/b.md'), findsOneWidget);
      // The same question, in a phone's sheet.
      await tester.longPress(_row('new folder/'));
      await _settle(tester, 15);
      await _tap(tester, _inSheet('Discard new folder/ (2 files)…'));
      expect(_inSheet('Discard new folder/ (2 files)?'), findsOneWidget);
      await _tap(tester, _named('Cancel'));
      await _end(tester, rig);
    });

    testWidgets('a clean work tree says so', (tester) async {
      final rig = await _open(
        tester,
        before: (host) {
          host.repository('api');
          host.workspace(folder: '~/api');
        },
      );
      await _phone(tester);
      expect(_in('No changes'), findsOneWidget);
      await _end(tester, rig);
    });
  });

  group('the right panel', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    setUp(agentLayout.reset);
    tearDown(agentLayout.reset);

    final panel = find.byKey(RightPanel.panelKey);
    Finder show() => _named(RightPanelButton.open);
    Finder hide() => _named(RightPanelButton.shut);
    double wide(WidgetTester tester) => tester.getSize(panel).width;

    Future<void> resize(WidgetTester tester, double width) async {
      tester.view.physicalSize = Size(width, 1100);
      await _settle(tester);
    }

    /// The numbers beside the panel's tabs: none (#1142).
    Finder numbers() => find.descendant(
      of: find.byType(TuiPanelTabs),
      matching: find.textContaining(RegExp(r'\d')),
    );

    /// A terminal tab of the host's, showing.
    Future<LiveSession> terminal(WidgetTester tester, _Rig rig) async {
      final session = rig.sessions.open(
        mine,
        transport: (_, _) => _Term(rig.host),
      );
      await tester.runAsync(() => session.connect(secrets: rig.secrets));
      await _settle(tester);
      return session;
    }

    testWidgets('the strip\'s button opens and shuts it, and the next window '
        'finds it open, on its tab and as wide', (tester) async {
      final rig = await _open(tester, before: _changes);
      expect(panel, findsOneWidget);
      expect(tester.getTopRight(panel).dx, closeTo(1192, 1));
      expect(wide(tester), 336);

      await _tap(tester, hide());
      expect(panel, findsNothing);
      await _tap(tester, show());
      expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);
      await tester.drag(
        find.byKey(TuiSidePanelFrame.gripKey),
        const Offset(-40, 0),
      );
      await _settle(tester);

      await tester.pumpWidget(const SizedBox());
      await rig.show(tester);
      await _settle(tester);
      expect(wide(tester), 376);
      expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('is dragged no narrower than 280, and no wider than leaves '
        'the card 480', (tester) async {
      final rig = await _open(tester, before: _changes);
      final grip = find.byKey(TuiSidePanelFrame.gripKey);

      await tester.drag(grip, const Offset(600, 0));
      await _settle(tester);
      expect(wide(tester), 280);
      await tester.drag(grip, const Offset(-600, 0));
      await _settle(tester);
      // The card is 1200 less the sidebar's 256 and its own inset of 8.
      expect(wide(tester), 1200 - 256 - 8 - 480);

      // A smaller card takes the room from the panel, not from the page.
      await resize(tester, 1080);
      expect(wide(tester), 1080 - 256 - 8 - 480);
      await resize(tester, 1200);
      expect(wide(tester), 1200 - 256 - 8 - 480);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('Git\'s tab has no number for the files changed, and its own '
        'page keeps them', (tester) async {
      final rig = await _open(tester, before: _changes);
      expect(_row('limiter.go'), findsOneWidget);
      expect(numbers(), findsNothing);
      expect(
        tester
            .widget<TuiPanelTabs>(find.byType(TuiPanelTabs))
            .tabs
            .map((tab) => tab.label),
        ['Files', 'Git'],
      );
      await _tap(tester, _panelTab('Files'));
      expect(numbers(), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('the palette\'s modes, a search in files and an agent\'s Open '
        'in Git open it on their tab', (tester) async {
      final rig = await _open(tester, before: _changes);
      await _tap(tester, hide());
      Future<void> pick(String text) async {
        expect(rig.shell.openPalette(), isTrue);
        await _settle(tester);
        await tester.enterText(
          find.descendant(
            of: find.byKey(paletteKey),
            matching: find.byType(TextField),
          ),
          text,
        );
        await _settle(tester);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await _settle(tester);
      }

      await pick('Files mode');
      expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);
      await _tap(tester, hide());
      await pick('Git mode');
      expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);
      await _tap(tester, hide());

      expect(rig.shell.searchFiles(), isTrue);
      await _settle(tester);
      expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);
      final box = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(FilesModeBody.bodyKey),
          matching: find.byType(TextField),
        ),
      );
      expect(box.focusNode!.hasFocus, isTrue);
      await _tap(tester, hide());

      rig.shell.openGit('mine', 'shop', 'api', 'limiter.go');
      await _settle(tester);
      expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);
      expect(rig.opened.single.title, contains('limiter.go'));
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('a change of tab keeps it built, with what was typed, folded '
        'and scrolled', (tester) async {
      final rig = await _open(
        tester,
        before: (host) {
          _changes(host);
          for (var i = 0; i < 80; i++) {
            host.write('api/more_$i.go', '$i\n');
          }
        },
      );
      final one = await terminal(tester, rig);
      final two = await terminal(tester, rig);
      final message = find.descendant(
        of: find.byKey(GitModeBody.bodyKey),
        matching: find.byType(TextField),
      );
      await tester.enterText(message, 'half a message');
      // In view already: scrolling to it would leave the list bouncing.
      await tester.tap(_row('Staged Changes (1)'));
      await _settle(tester);
      expect(_row('limiter_test.go'), findsNothing);
      final list = find
          .descendant(
            of: find.byKey(GitModeBody.bodyKey),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.drag(list, const Offset(0, -300));
      await _settle(tester);
      double scrolled() => tester.state<ScrollableState>(list).position.pixels;
      final at = scrolled();
      expect(at, greaterThan(0));
      final state = tester.state(find.byType(GitMode));

      rig.sessions.select(one.id);
      await _settle(tester);
      rig.sessions.select(two.id);
      await _settle(tester);
      expect(tester.state(find.byType(GitMode)), same(state));

      // And to Files and back.
      await _tap(tester, _panelTab('Files'));
      await _tap(tester, _panelTab('Git'));
      expect(tester.state(find.byType(GitMode)), same(state));
      expect(scrolled(), at);
      tester.state<ScrollableState>(list).position.jumpTo(0);
      await tester.pump();
      expect(
        tester.widget<TextField>(message).controller!.text,
        'half a message',
      );
      expect(_row('limiter_test.go'), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('with no room beside the page it opens over it, and only when '
        'asked; with room again it is docked', (tester) async {
      final rig = await _open(tester, before: _changes);
      await tester.enterText(
        find.descendant(
          of: find.byKey(GitModeBody.bodyKey),
          matching: find.byType(TextField),
        ),
        'half a message',
      );
      final state = tester.state(find.byType(GitMode));
      final page = find.byType(TabsShell);
      final scrim = find.byKey(TuiSidePanelFrame.scrimKey);

      // Docked and no longer fitting: shut, to its button. 748 dp leaves a
      // 736 dp card (< 760 dp), even with the sidebar hidden.
      await resize(tester, 748);
      expect(panel, findsNothing);
      expect(show(), findsOneWidget);
      // With room it is back.
      await resize(tester, 1200);
      expect(panel, findsOneWidget);
      expect(scrim, findsNothing);

      await resize(tester, 748);
      await _tap(tester, show());
      expect(panel, findsOneWidget);
      expect(scrim, findsOneWidget);
      expect(tester.getTopRight(panel).dx, closeTo(742, 1));
      expect(tester.getSize(page).width, greaterThan(700));
      await tester.tapAt(tester.getTopLeft(scrim) + const Offset(40, 200));
      await _settle(tester);
      expect(panel, findsNothing);

      await _tap(tester, show());
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(panel, findsNothing);

      // Over the page when the room comes: docked, as it was left.
      await _tap(tester, show());
      await resize(tester, 1200);
      expect(scrim, findsNothing);
      expect(panel, findsOneWidget);
      expect(
        tester.state(find.byType(GitMode)),
        isNot(same(state)),
        reason: 'it was shut in between',
      );
      expect(_in('half a message'), findsOneWidget, reason: 'text is kept');
      final over = tester.state(find.byType(GitMode));
      await resize(tester, 748);
      await _tap(tester, show());
      await resize(tester, 1200);
      expect(tester.state(find.byType(GitMode)), isNot(same(over)));
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('over the page or beside it, it is the same panel', (
      tester,
    ) async {
      final rig = await _open(tester, before: _changes);
      await resize(tester, 748);
      await _tap(tester, show());
      final state = tester.state(find.byType(GitMode));

      await resize(tester, 1200);

      expect(tester.state(find.byType(GitMode)), same(state));
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('while an agent\'s tab shows, Git marks what it changed and '
        'Files lists what it used under the tree; a shell tab has neither', (
      tester,
    ) async {
      final rig = await _open(tester, before: _changes);
      // Room for three tabs and a count in the test's wide font.
      await tester.drag(
        find.byKey(TuiSidePanelFrame.gripKey),
        const Offset(-80, 0),
      );
      await _settle(tester);
      final pane = _Pane('${rig.host.sandbox.path}/api');
      addTearDown(pane.paneChanges.dispose);
      ShellScope.agentPanesOf(tester.element(find.byType(TabsShell)))!
          .add(mine.id, pane);
      await _settle(tester);
      Finder mark(String file) => find.descendant(
        of: _change(file),
        matching: find.byTooltip(SidebarRow.byAgentTip),
      );
      final used = find.descendant(
        of: panel,
        matching: find.byType(AgentUsedSection),
      );
      Finder panelTab(String label) => find.descendant(
        of: panel,
        matching: find.byWidgetPredicate(
          (w) => w is TuiButton && w.label == label,
        ),
      );
      Future<void> nothing() async {
        expect(find.byTooltip(SidebarRow.byAgentTip), findsNothing);
        await _tap(tester, panelTab('Files'));
        expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);
        expect(used, findsNothing);
        await _tap(tester, panelTab('Git'));
      }

      await nothing();
      rig.sessions.openAgent(
        mine,
        workspaceId: 'shop',
        agentTabId: 'a',
        title: 'a',
      );
      await _settle(tester);
      await _tap(tester, panelTab('Git'));
      expect(mark('limiter.go'), findsOneWidget);
      expect(mark('limiter_test.go'), findsNothing);
      await _tap(tester, panelTab('Files'));
      expect(used, findsOneWidget);
      final tree = find.descendant(
        of: find.byKey(FilesModeBody.bodyKey),
        matching: find.byType(FilesMode),
      );
      // At the foot of the panel, inside the tree's own widget.
      expect(find.descendant(of: tree, matching: used), findsOneWidget);
      expect(
        tester.getBottomLeft(used).dy,
        closeTo(tester.getBottomLeft(tree).dy, 1),
      );
      await _tap(tester, _row('notes.md'));
      expect(pane.opened, ['${pane.root}/notes.md']);
      await _tap(tester, panelTab('Git'));

      await terminal(tester, rig);
      await nothing();
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('an agent of a host that is not saved shows no other '
        'machine’s Files or Git', (tester) async {
      final rig = await _open(tester, before: _changes);
      expect(find.byType(GitMode), findsOneWidget);
      rig.sessions.openAgent(
        const HostProfile(
          id: 'gone',
          label: 'gone box',
          host: '127.0.0.9',
          port: 1,
          username: 'me',
        ),
        workspaceId: 'shop',
        agentTabId: 'a',
        title: 'a',
      );
      await _settle(tester);
      expect(
        find.descendant(
          of: panel,
          matching: find.text('Files and Git are not on this agent’s machine.'),
        ),
        findsOneWidget,
      );
      expect(find.byType(GitMode), findsNothing);
      await _end(tester, rig);
    }, variant: mac);

    testWidgets('the sidebar has Home and Database alone; a phone keeps Files '
        'and Git as screens', (tester) async {
      final rig = await _open(tester, before: _changes);
      expect(_named('Git mode'), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is Tooltip && w.message == 'Files'),
        findsNothing,
      );
      await _phone(tester);
      expect(panel, findsNothing);
      expect(show(), findsNothing);
      expect(hide(), findsNothing);
      expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);
      await _tap(tester, _named('Files mode'));
      expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);
      await _end(tester, rig);
    }, variant: mac);
  });
}
