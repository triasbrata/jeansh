import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/chat/claude_chat.dart' show chatNow;
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_ensure.dart';
import 'package:sshbox/src/agent/agent_focus.dart';
import 'package:sshbox/src/agent/agent_wake_hooks.dart';
import 'package:sshbox/src/agent/agent_install.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/app_name.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/models/project_colour.dart';
import 'package:sshbox/src/platform.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_button.dart';
import 'package:sshbox/src/ui/termul/tui_chip.dart';
import 'package:sshbox/src/ui/chat_page.dart' show FolderPicker;
import 'package:sshbox/src/ui/file_editor_page.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/termul/tui_home.dart';
import 'package:sshbox/src/ui/termul/tui_on_colour.dart';
import 'package:sshbox/src/ui/termul/tui_search_box.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart' show jeanshTheme;
import 'package:sshbox/src/ui/termul/tui_menu.dart';
import 'package:sshbox/src/ui/v2/right_panel.dart';
import 'package:sshbox/src/ui/v2/no_workspace.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/title_bar.dart';
import 'package:sshbox/src/ui/v2/files_body.dart';
import 'package:sshbox/src/ui/v2/files_mode.dart';
import 'package:sshbox/src/ui/v2/home_list.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/machine_picker.dart';
import 'package:sshbox/src/ui/v2/profile_bar.dart';
import 'package:sshbox/src/ui/v2/palette.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'fake_agent_host.dart';
import 'fake_file_browser.dart';
import 'support/terminal_programs.dart';
import 'support/panel_tab.dart';
import 'support/pointer.dart';

const mine = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
  agentMode: true,
);

const other = HostProfile(
  id: 'other',
  label: 'far box',
  host: '10.0.0.9',
  username: 'me',
);

Map<String, dynamic> _workspace(String id, {List<String>? projects}) => {
  'v': 2,
  'id': id,
  'name': id,
  'projects': [
    for (final p in projects ?? const ['api', 'web'])
      {
        'id': p,
        'name': p,
        'path': '/srv/$p',
        'tabs': [
          if (p == 'api')
            for (final t in const [
              'busy',
              'asks',
              'idle',
              'old',
              'asleep',
              'gone',
              'new',
            ])
              {'id': 'api-$t', 'name': t},
        ],
      },
  ],
  'updated': 'u0',
  'by': 'x',
};

/// An agent of each kind the list can tell apart.
void _agents(FakeAgentHost host, String ws) {
  host.states.addAll({
    '$ws/api-busy': 'running',
    '$ws/api-asks': 'running',
    '$ws/api-idle': 'running',
    '$ws/api-old': 'running',
    '$ws/api-asleep': 'sleeping',
    '$ws/api-gone': 'exited',
  });
  host.holds.addAll({
    '$ws/api-busy': {'turn': true},
    '$ws/api-asks': {'turn': true, 'asking': 1},
    '$ws/api-idle': {'turn': false},
  });
}

/// A host's folders, as far as the picker looks.
class _Folders implements FileBrowser {
  @override
  Future<String> resolveHome() async => '/home/me';

  @override
  Future<List<RemoteEntry>> list(String path) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// A host where every project's folder is there.
class _Directories extends _Folders {
  @override
  Future<RemoteEntryKind> stat(String path) async => RemoteEntryKind.directory;
}

/// A shell that is up at once, with files.
class _FileShell extends _Shell implements FileBrowseCapable, CommandCapable {
  _FileShell() : super(null, null);

  @override
  FileBrowser openFileBrowser() => FakeFileBrowser();

  @override
  Stream<String> run(String command, {bool pty = false}) =>
      Stream.value(command);
}

/// The projects' folders on a host.
class _Tree extends _Folders {
  /// Set to have every listing fail, as a connection gone does.
  bool gone = false;

  @override
  Future<List<RemoteEntry>> list(String path) async {
    if (gone) throw const FileBrowserException('gone');
    final name = switch (path) {
      '/srv/api' => 'main.go',
      '/srv/web' => 'app.ts',
      _ => null,
    };
    return [
      if (name != null)
        RemoteEntry(
          name: name,
          path: '$path/$name',
          kind: RemoteEntryKind.file,
        ),
    ];
  }
}

/// [_Tree] with a folder in the api project.
class _Sub extends _Tree {
  @override
  Future<List<RemoteEntry>> list(String path) async => [
    if (path == '/srv/api')
      const RemoteEntry(
        name: 'pkg',
        path: '/srv/api/pkg',
        kind: RemoteEntryKind.directory,
      ),
    ...await super.list(path),
  ];
}

/// A host's side of one connection: jeansh-agent, and a tmux with its
/// sessions.
class _Box extends ChangeNotifier {
  final agent = FakeAgentHost();
  final tmux = <String>[];
  bool up = true;
  bool closed = false;
  bool refuses = false;
  bool noNewTerminal = false;

  /// The tmux sessions moved, and where; every command about a session; and
  /// what runs in the one asked about.
  final moves = <String, String>{};
  final renames = <String, String>{};
  final commands = <String>[];
  bool noMove = false;
  String busy = '';

  /// Set to have the question what runs fail, and a session kept when it is
  /// ended.
  bool busyFails = false;
  bool noKill = false;

  /// Set to have the question how the agents stand fail, as a host away does.
  bool noList = false;

  /// Set to have a search's commands fail, as a connection gone does.
  bool searchFails = false;

  /// The files each project holds, as a search by name reads them.
  var names = const ['main.go'];

  /// The commands Files mode reads line by line.
  Stream<String> lines(String command) {
    if (searchFails) return Stream.error(StateError('gone'));
    if (command.contains('status --porcelain')) return const Stream.empty();
    if (command.contains('find . ')) {
      return Stream.fromIterable([...names, 'JEND']);
    }
    return Stream.fromIterable(
      command.contains("sh '/srv/api' ")
          ? const ['./main.go:3:func needle()', 'JEND 1']
          : const ['JEND 0'],
    );
  }

  /// Set to hold the question how the agents stand, as a slow host does.
  Completer<void>? listGate;

  Future<String> run(String command) async {
    if (command.endsWith(' list') && !command.endsWith('ws list')) {
      await listGate?.future;
    }
    if (command.contains('list-sessions')) {
      return [
        for (final line in tmux)
          line.replaceFirstMapped(
            RegExp(r'^\S+'),
            (m) => '${m[0]}/${moves[m[0]] ?? ''}',
          ),
      ].join('\n');
    }
    if (command.contains('set-option') && command.contains('@jeansh-title')) {
      if (noMove) return 'no server here';
      final m = RegExp(r"sh '([^']+)' '([^']*)'$").firstMatch(command)!;
      renames[m[1]!] = m[2]!;
      final at = tmux.indexWhere((line) => line.split(' ').first == m[1]);
      tmux[at] = '${m[1]} ${m[2]}'.trim();
      return 'ok';
    }
    if (command.contains('@jeansh-project')) {
      if (noMove) return 'no server here';
      commands.add(command);
      final m = RegExp(r"sh '([^']+)' '([^']*)'$").firstMatch(command)!;
      m[2]!.isEmpty ? moves.remove(m[1]) : moves[m[1]!] = m[2]!;
      return 'ok';
    }
    if (command.contains('list-panes')) {
      if (busyFails) throw StateError('gone');
      return busy;
    }
    if (command.contains('kill-session')) {
      commands.add(command);
      if (noKill) return 'no server here';
      final name = RegExp(r"sh '([^']+)'$").firstMatch(command)![1];
      tmux.removeWhere((line) => line.split(' ').first == name);
      return 'ok';
    }
    if (command.contains('new-session')) {
      commands.add(command);
      if (noNewTerminal) return 'no server here';
      tmux.add(RegExp(r"'(ade_[^']+)'").firstMatch(command)!.group(1)!);
      return 'ok';
    }
    if (refuses) return 'nonsense';
    if (noList && command.endsWith(' list') && !command.endsWith('ws list')) {
      throw StateError('gone');
    }
    return agent.run(command);
  }

  void drop() {
    up = false;
    notifyListeners();
  }

  void back() {
    up = true;
    notifyListeners();
  }
}

class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final controller = V2ShellController();
  final boxes = <String, _Box>{'mine': _Box(), 'other': _Box()};
  final connects = <String>[];
  final opened = <({String host, AgentFocus focus})>[];
  final files = <String>[];

  /// The hosts the Home page asked to open.
  final hostOpens = <String>[];

  /// What New Tab, "New terminal" and a terminal of no project's row asked
  /// for.
  final newTabs = <String>[];
  final newTerminals = <String>[];
  final sessionOpens = <(String, String)>[];

  /// A computer, whose own shell the app can open.
  bool local = false;
  bool reachable = true;
  bool tmux = true;
  FileBrowser? browser;
  Completer<void>? gate;
  SidebarFileActions? actions;

  /// A host with no jeansh-agent: connecting asks to install it first, in a
  /// dialog, or in the setup card where one is up.
  bool asks = false;

  _Box get box => boxes['mine']!;

  HomeStore newStore() => HomeStore(
    connect: (context, host) async {
      if (asks &&
          await askAgentInstall(
                context,
                hostName: host.displayName,
                target: AgentTarget.linuxAmd64,
                size: null,
              ) !=
              true) {
        return null;
      }
      return _link(host);
    },
    connectUi: (context, host, ui) async {
      if (asks &&
          !await ui.ask(
            hostName: host.displayName,
            target: AgentTarget.linuxAmd64,
            size: null,
          )) {
        return null;
      }
      return _link(host);
    },
  );

  Future<HomeLink?> _link(HostProfile host) async {
    connects.add(host.id);
    await gate?.future;
    if (!reachable) return null;
    final box = boxes[host.id]!;
    box.closed = false;
    box.up = true;
    return HomeLink(
      run: box.run,
      changes: box,
      isConnected: () => box.up,
      close: () => box.closed = true,
      device: 'here',
      tmux: tmux,
      browser: browser,
      commands: box.lines,
    );
  }

  late HomeStore home = newStore();

  /// The window, its sidebar on the machine rather than on Home unless
  /// [atHome].
  Future<void> show(WidgetTester tester, {bool atHome = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: V2Shell(
          repository: repository,
          secrets: secrets,
          sessions: sessions,
          tabs: tabs,
          onOpenHost: (_) async {},
          onDeleteProfile: (_) async {},
          home: home,
          controller: controller,
          onOpenFile: (host, path, {line, highlight}) =>
              files.add('${host.id} $path $line $highlight'),
          onOpenDiff: (_, _) {},
          onOpenAgent: (host, focus) =>
              opened.add((host: host.id, focus: focus)),
          onNewTab: (host) => newTabs.add(host.id),
          onNewTerminal: (host) => newTerminals.add(host.id),
          onOpenSession: (host, session) =>
              sessionOpens.add((host.id, session)),
          fileActions: actions,
          child: TabsShell(
            controller: tabs,
            repository: repository,
            secrets: secrets,
            sessions: sessions,
            onOpenHost: (id) async => hostOpens.add(id),
            onOpenLocal: local ? () async {} : null,
          ),
        ),
      ),
    );
    if (!atHome) controller.showPlace();
    await _settle(tester);
  }

  /// Takes the window down and lets go of the connections and their timer.
  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    home.dispose();
    await tester.pump(const Duration(seconds: 6));
  }
}

Future<_Rig> _open(
  WidgetTester tester, {
  List<HostProfile> hosts = const [mine, other],
  Map<String, Object> prefs = const {},
  void Function(_Rig rig)? before,
  bool agent = true,
  bool atHome = false,
  bool local = false,
}) async {
  tester.view.physicalSize = const Size(1200, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'sshbox.telemetry.notice': true,
    // A tablet, as a test is by default, keeps its sidebar open.
    V2Shell.dockedKey: true,
    ...prefs,
  });
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  // Hosts that have had jeansh-agent put on them, as one that has been used.
  await agentConsent.load();
  for (final host in hosts) {
    if (agent) await agentConsent.record(host.id, '1.2.3');
  }
  final rig = _Rig()..local = local;
  addTearDown(rig.sessions.closeAll);
  for (final host in hosts) {
    await rig.repository.upsert(host);
  }
  before?.call(rig);
  await rig.show(tester, atHome: atHome);
  return rig;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

Finder _named(String label) => find.bySemanticsLabel(label);

Finder _inPanel(Finder matching) =>
    find.descendant(of: find.byKey(RightPanel.panelKey), matching: matching);

const _notClosed = 'The terminal could not be closed.';

/// Taps the ✕ named for [label]; a desktop's row shows it once pointed at.
Future<void> _x(WidgetTester tester, String label) async {
  final mouse = isDesktop
      ? await tester.createGesture(kind: PointerDeviceKind.mouse)
      : null;
  if (mouse != null) {
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(_row(label)));
    await tester.pump();
  }
  // The sidebar's, where the strip's chip may be named the same.
  await _tap(
    tester,
    find.descendant(
      of: find.byType(HomeMode),
      matching: find.byTooltip('Close $label'),
    ),
  );
  await mouse?.removePointer();
  await tester.pump();
}

/// Opens the right panel, on Files as it starts, beside a tab of [mine].
Future<void> _side(WidgetTester tester, _Rig rig) async {
  aTabBeside(rig.sessions, mine);
  await _settle(tester);
  await _tap(tester, _named(RightPanelButton.open));
}

Finder _in(String text) =>
    find.descendant(of: find.byType(HomeMode), matching: find.text(text));

Finder _row(String label) => find.byWidgetPredicate(
  (w) => w is SidebarRow && w.label == label,
  description: 'row $label',
);

/// The words under the label of the row [label].
Finder _under(String label, String words) =>
    find.descendant(of: _row(label), matching: find.text(words));

Future<void> _menu(WidgetTester tester, String row, String item) async {
  await tester.tapAt(
    // The sidebar's, the first, where the panel's tree names it too.
    tester.getCenter(_row(row).first),
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await _settle(tester);
  // The menu's own, last in the tree: a card under it may say the same.
  await _tap(tester, find.text(item).last);
}

/// Fills the name-and-folder dialog and confirms it.
Future<void> _fill(
  WidgetTester tester,
  String name,
  String path,
  String confirm,
) async {
  await tester.enterText(find.byType(TextField).first, name);
  await tester.enterText(find.byType(TextField).last, path);
  await _tap(tester, find.bySemanticsLabel(confirm));
}

final _newTabChevron = find.byWidgetPredicate(
  (w) => w is SidebarAction && w.logName == 'New tab menu',
);

/// Picks [item] from New Tab's menu.
Future<void> _newTab(WidgetTester tester, String item) async {
  await _tap(tester, _newTabChevron);
  await _tap(tester, find.text(item).last);
}

/// The setup card from its name step: [name], then a folder, then Create.
Future<void> _setup(WidgetTester tester, String name, String path) async {
  await tester.enterText(find.byType(TextField).first, name);
  await _tap(tester, find.text('Continue'));
  await tester.enterText(find.byType(TextField).first, path);
  await _tap(tester, find.text('Create project'));
}

Future<Map<String, dynamic>> _kept() async => jsonDecode(
  (await SharedPreferences.getInstance()).getString(HomeStore.key)!,
) as Map<String, dynamic>;

/// What an earlier run read of my box: one workspace.
Map<String, Object> _cached() => {
  HomeStore.key: jsonEncode({
    'picked': <String, String>{},
    'hosts': {
      'mine': {
        'ws': 'shop',
        'open': <String, String>{},
        'cache': [_workspace('shop')],
      },
    },
  }),
};

void _shop(_Rig rig) {
  rig.box.agent.files['shop'] = _workspace('shop');
  _agents(rig.box.agent, 'shop');
}

/// The sidebar's field, saying [words].
Finder _at(String words) => find.byWidgetPredicate(
  (w) =>
      w is PlaceField &&
      !w.atHome &&
      [w.machine, ?w.workspace].join(' › ') == words,
  description: 'field $words',
);

Finder _inPicker(String text) => find.descendant(
  of: find.byKey(machinePickerKey),
  matching: find.text(text),
);

/// The picker's row saying [words], a search's machine and all.
Finder _line(String words) => find.descendant(
  of: find.byKey(machinePickerKey),
  matching: find.byWidgetPredicate(
    (w) => w is TuiMenuRow && '${w.prefix ?? ''}${w.label}' == words,
    description: 'picker row $words',
  ),
);

/// Opens the picker from the sidebar's field.
Future<void> _picker(WidgetTester tester) =>
    _tap(tester, find.byType(PlaceField));

/// A right-click on the field: the current workspace's menu.
Future<void> _fieldMenu(WidgetTester tester) async {
  await tester.tapAt(
    tester.getCenter(find.byType(PlaceField)),
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await _settle(tester);
}

/// Picks [label] from the ⋮ of Files' head.
Future<void> _filesAction(WidgetTester tester, String label) async {
  await _tap(tester, find.byTooltip('Tree actions'));
  await _tap(tester, find.text(label));
}

/// The status dot under the machine row [label].
Color _dotOf(WidgetTester tester, String label) => tester
    .widget<SidebarStatus>(
      find.descendant(of: _row(label), matching: find.byType(SidebarStatus)),
    )
    .dot!;

SidebarRow _widget(WidgetTester tester, String label) =>
    tester.widget<SidebarRow>(_row(label));

/// Enter on the control [finder] holds, reached without a pointer.
Future<void> _enterOn(WidgetTester tester, Finder finder) async {
  Focus.of(tester.element(finder)).requestFocus();
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await _settle(tester);
}

void main() {
  group('the sidebar on Home', () {
    final list = find.byType(HomeList);
    Finder caption(String title) =>
        find.descendant(of: list, matching: find.text(title));
    TermulPalette palette(WidgetTester tester) =>
        TermulThemeData.of(tester.element(list)).palette;

    testWidgets('lists the machines and how each stands, an agent asking in '
        'amber, and the field says Home alone', (tester) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: _shop,
        atHome: true,
      );
      expect(list, findsOneWidget);
      expect(find.byType(HomeMode), findsNothing);
      expect(tester.widget<PlaceField>(find.byType(PlaceField)).atHome, isTrue);
      expect(
        find.descendant(
          of: find.byType(PlaceField),
          matching: find.byType(Text),
        ),
        findsOneWidget,
        reason: '⌂ Home, and no machine or workspace',
      );
      expect(caption('MACHINES'), findsOneWidget);
      expect(caption('DATABASES'), findsOneWidget);
      expect(find.byTooltip('Add host'), findsOneWidget);
      expect(_under('my box', 'Not connected'), findsOneWidget);
      expect(_dotOf(tester, 'my box'), palette(tester).dim);

      unawaited(
        rig.home.connectHost(tester.element(find.byType(V2Shell)), mine),
      );
      await _settle(tester);
      expect(_under('my box', '7 agents · 1 needs you'), findsOneWidget);
      expect(_dotOf(tester, 'my box'), palette(tester).yellow);
      expect(_under('far box', 'Not connected'), findsOneWidget);

      // Nothing asked: what works is said instead.
      rig.box.agent.holds['shop/api-asks'] = {'turn': false};
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
      expect(_under('my box', '1 agent working'), findsOneWidget);
      expect(_dotOf(tester, 'my box'), palette(tester).green);
      await rig.end(tester);
    });

    testWidgets('a machine\'s row moves to it and ⌂ comes back, by pointer and '
        'by keyboard, each said by name', (tester) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: _shop,
        atHome: true,
      );
      expect(_named('Home'), findsWidgets);
      await _enterOn(tester, _under('my box', 'Not connected'));
      expect(list, findsNothing);
      expect(_at('my box › shop'), findsOneWidget);
      expect(find.byTooltip('Go to Home'), findsOneWidget);
      expect(_named('Machine and workspace, my box › shop'), findsOneWidget);

      await _enterOn(
        tester,
        find.descendant(
          of: find.byType(PlaceField),
          matching: find.byIcon(Icons.home_outlined),
        ),
      );
      expect(list, findsOneWidget);

      await _tap(tester, _row('my box'));
      await _tap(tester, find.byTooltip('Go to Home'));
      expect(list, findsOneWidget);

      await tester.tapAt(
        tester.getCenter(_row('far box')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await _tap(tester, find.text('Open').last);
      expect(_at('far box'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('with nothing saved, the rows that add a host and a database, '
        'and no + beside them', (tester) async {
      final rig = await _open(tester, hosts: const [], atHome: true);
      expect(_row('Add host'), findsOneWidget);
      expect(_row('Add database'), findsOneWidget);
      expect(
        find.descendant(of: list, matching: find.byType(SidebarAction)),
        findsNothing,
      );
      await _tap(tester, _row('Add host'));
      expect(find.byType(HostEditPage), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('a machine clicked that has no helper asks to install it, and '
        'Not now leaves the folder to open and its setup card', (tester) async {
      final rig = await _open(
        tester,
        agent: false,
        atHome: true,
        before: (rig) => rig.asks = true,
      );
      expect(rig.connects, isEmpty, reason: 'nothing connects on Home');

      await _tap(tester, _row('my box'));
      expect(find.text('Install jeansh-agent on my box?'), findsOneWidget);
      await _tap(tester, find.bySemanticsLabel('Not now'));
      expect(find.byType(Dialog), findsNothing);
      expect(rig.connects, isEmpty);
      expect(_at('my box'), findsOneWidget);
      expect(_row('Open folder').hitTestable(), findsOneWidget);

      await _tap(tester, _row('Open folder'));
      expect(find.text('Set up my box for Agent mode'), findsOneWidget);
      await _tap(tester, find.text('Set up'));
      expect(find.text('Install jeansh-agent on my box?'), findsOneWidget);
      await _tap(tester, find.bySemanticsLabel('Install'));
      expect(rig.connects, ['mine']);
      expect(find.text('Name your workspace'), findsOneWidget);
      await rig.end(tester);
    });
  });

  group('the sidebar on a machine', () {
    testWidgets('with no project, says so and offers the folder to open', (
      tester,
    ) async {
      final empty = _workspace('shop', projects: const []);
      final rig = await _open(
        tester,
        prefs: {
          HomeStore.key: jsonEncode({
            'picked': <String, String>{},
            'hosts': {
              'mine': {
                'ws': 'shop',
                'open': <String, String>{},
                'cache': [empty],
              },
            },
          }),
        },
        before: (rig) => rig.box.agent.files['shop'] = empty,
      );
      expect(_in('PROJECTS'), findsOneWidget);
      expect(_in('No projects yet'), findsOneWidget);
      expect(find.byTooltip('New project'), findsNothing);
      await _tap(tester, _row('Open folder'));
      expect(find.byType(TextField), findsWidgets);
      await rig.end(tester);
    });

    testWidgets('the row of the tab showing is selected', (tester) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.box.tmux.addAll(['ade_shop_api_1', 'ade_shop_api_2']);
          rig.box.moves.addAll({
            'ade_shop_api_1': 'api',
            'ade_shop_api_2': 'api',
          });
        },
      );
      unawaited(
        rig.home.connectHost(tester.element(find.byType(V2Shell)), mine),
      );
      await _settle(tester);
      // The project picked is the one selected, and says it is the default.
      expect(_widget(tester, 'api').selected, isTrue);
      expect(_widget(tester, 'web').selected, isFalse);

      OpenAgentTab open(String tab) => rig.sessions.openAgent(
        mine,
        workspaceId: 'shop',
        agentTabId: 'api-$tab',
        title: tab,
      );
      open('busy');
      open('asks');
      await _settle(tester);
      expect(_widget(tester, 'busy').selected, isFalse);
      expect(_widget(tester, 'asks').selected, isTrue);
      // A shell attached to a project's terminal is its tab.
      final shell = rig.sessions.create(
        mine,
        tmuxName: 'ade_shop_api_2',
        transport: (_, _) => _Shell(null),
      );
      rig.sessions.add(shell);
      await _settle(tester);
      expect(_widget(tester, 'Terminal 2').selected, isTrue);
      await rig.end(tester);
    });
  });

  testWidgets('a connection of the sidebar is lent to Settings until the '
      'sidebar goes', (tester) async {
    final rig = await _open(tester);
    await rig.home.connectHost(tester.element(find.byType(V2Shell)), mine);
    await _settle(tester);
    expect(AgentWakeHooks.cliFor(mine.id), isNotNull);
    await rig.end(tester);
    expect(AgentWakeHooks.cliFor(mine.id), isNull);
  });

  testWidgets('a host never read asks to create a workspace: the button '
      'opens the setup, connects, and what was made shows', (tester) async {
    final rig = await _open(tester, agent: false);
    expect(_at('my box'), findsOneWidget);
    expect(_in('PROJECTS'), findsOneWidget);
    expect(_in('No projects yet'), findsNothing, reason: 'not asked yet');
    expect(_row('Open folder'), findsOneWidget);
    expect(find.textContaining('is disconnected'), findsNothing);
    expect(rig.connects, isEmpty, reason: 'nothing connects by itself');

    await _tap(tester, find.text('Open folder'));
    expect(rig.connects, isEmpty, reason: 'the card asks first');
    expect(find.text('Set up my box for Agent mode'), findsOneWidget);
    await _tap(tester, find.text('Set up'));
    expect(rig.connects, ['mine']);
    expect(find.text('Name your workspace'), findsOneWidget);
    await _setup(tester, 'Shop', '/srv/shop');

    expect(rig.box.agent.files['shop']!['by'], 'here');
    expect(_at('my box › Shop'), findsOneWidget);
    expect(_in('PROJECTS'), findsOneWidget);
    expect(_row('shop'), findsOneWidget);
    expect(_row('All projects'), findsNothing, reason: 'one project');
    expect(_row('New Tab'), findsOneWidget);
    expect(_row('main'), findsNothing);
    await rig.end(tester);
    expect(rig.box.closed, isTrue);
  });

  testWidgets('when the host already has a workspace, the button only shows '
      'it', (tester) async {
    final rig = await _open(tester, before: _shop);
    await _tap(tester, find.text('Open folder'));
    expect(find.text('Name your workspace'), findsNothing);
    expect(_at('my box › shop'), findsOneWidget);
    await rig.end(tester);
  });

  testWidgets('a host with no agent known is set up first, and when it has '
      'a workspace already that is all', (tester) async {
    final rig = await _open(tester, agent: false, before: _shop);
    await _tap(tester, find.text('Open folder'));
    await _tap(tester, find.text('Set up'));
    expect(find.text('Name your workspace'), findsNothing);
    expect(_at('my box › shop'), findsOneWidget);
    await rig.end(tester);
  });

  testWidgets('an agent waiting for the usage limit says so in its row', (
    tester,
  ) async {
    chatNow = () => DateTime(2026, 6, 10, 20);
    addTearDown(() => chatNow = DateTime.now);
    final wait = {
      'limit': 'waiting',
      'limit_at': DateTime(2026, 6, 10, 23, 10).millisecondsSinceEpoch,
    };
    final rig = await _open(tester, prefs: _cached(), before: _shop);
    rig.box.agent.holds.addAll({
      'shop/api-idle': {'turn': false, ...wait},
      'shop/api-asleep': {...wait},
      // At work, and asking: said before any wait.
      'shop/api-busy': {'turn': true, ...wait},
      'shop/api-asks': {'turn': true, 'asking': 1, ...wait},
      // Held, not waiting: the line in the agent says why.
      'shop/api-old': {'limit': 'off'},
    });
    await _tap(tester, _in('Reconnect'));
    for (final (agent, words) in const [
      ('idle', 'Waiting for limit · 23:10'),
      ('asleep', 'Waiting for limit · 23:10'),
      ('busy', 'Working'),
      ('asks', 'Needs you'),
      ('old', 'Running'),
    ]) {
      expect(_under(agent, words), findsOneWidget, reason: agent);
    }
    await rig.end(tester);
  });

  testWidgets('a host not connected shows what was read before, dimmed, and '
      'Reconnect brings the agents with their states', (tester) async {
    final rig = await _open(tester, prefs: _cached(), before: _shop);
    expect(_in('my box is disconnected ·'), findsOneWidget);
    expect(_row('api'), findsOneWidget);
    expect(_in('Not available while my box is disconnected'), findsOneWidget);
    // The rows are faded; the sentence saying why is not.
    Finder faded(Finder of) => find.ancestor(
      of: of,
      matching: find.byWidgetPredicate((w) => w is Opacity && w.opacity < 1),
    );
    expect(faded(_row('api')), findsOneWidget);
    expect(
      faded(_in('Not available while my box is disconnected')),
      findsNothing,
    );
    expect(_row('busy'), findsNothing);
    expect(rig.connects, isEmpty);

    rig.reachable = false;
    await _tap(tester, _in('Reconnect'));
    expect(_in('my box is disconnected ·'), findsOneWidget);

    rig.reachable = true;
    await _tap(tester, _in('Reconnect'));
    expect(_in('my box is disconnected ·'), findsNothing);
    for (final (agent, words) in const [
      ('busy', 'Working'),
      ('asks', 'Needs you'),
      ('idle', 'Done'),
      ('old', 'Running'),
      ('asleep', 'Sleeping'),
      ('gone', 'Stopped'),
      ('new', 'Not started'),
    ]) {
      expect(_under(agent, words), findsOneWidget, reason: agent);
    }
    expect(find.byKey(const ValueKey('waiting-personal')), findsOneWidget);
    expect(_named('Profile Personal, an agent is waiting'), findsOneWidget);

    // The agent is answered; the next look shows it.
    rig.box.agent.holds['shop/api-asks'] = {'turn': false};
    await tester.pump(const Duration(seconds: 5));
    await _settle(tester);
    expect(_under('asks', 'Done'), findsOneWidget);
    expect(find.byKey(const ValueKey('waiting-personal')), findsNothing);

    // The connection drops, and comes back by itself.
    rig.box.drop();
    await _settle(tester);
    expect(_in('my box is disconnected ·'), findsOneWidget);
    rig.box.back();
    await _settle(tester);
    expect(_in('my box is disconnected ·'), findsNothing);
    await rig.end(tester);
  });

  testWidgets('an agent and a new agent open in the Agent mode window, and a '
      'terminal as a tab', (tester) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.box.tmux.add('ade_shop_api_1 server');
        rig.box.moves['ade_shop_api_1'] = 'api';
      },
    );
    await _tap(tester, _in('Reconnect'));

    await _tap(tester, _row('busy'));
    expect(rig.opened.single.host, 'mine');
    expect(rig.opened.single.focus.workspace, 'shop');
    expect(rig.opened.single.focus.project, 'api');
    expect(rig.opened.single.focus.tab, 'api-busy');

    await _newTab(tester, 'Agent');
    expect(rig.opened.last.focus.newAgent, isTrue);

    expect(_under('server', '/srv/api'), findsOneWidget);
    final window = rig.opened.length;
    await _tap(tester, _row('server'));
    expect(rig.sessionOpens, [('mine', 'ade_shop_api_1')]);
    expect(rig.opened, hasLength(window), reason: 'in no panel');

    // The menu's is of no project, which is the app's to make.
    await _newTab(tester, 'Terminal');
    expect(rig.newTerminals, ['mine']);
    expect(rig.box.tmux, hasLength(1));

    // A project's is a tab of its own: of no project by name, bound to it.
    await _menu(tester, 'api', 'New terminal here');
    expect(rig.box.tmux.last, 'ade_shop__1');
    expect(rig.box.commands.first, contains("'/srv/api'"));
    expect(rig.box.moves['ade_shop__1'], 'api');
    expect(rig.sessionOpens.last, ('mine', 'ade_shop__1'));
    expect(rig.opened, hasLength(window), reason: 'no panel');
    expect(_under('Terminal 1', '/srv/api'), findsOneWidget);

    // One the host will not bind is of no project, opened all the same.
    rig.box.noMove = true;
    await _menu(tester, 'api', 'New terminal here');
    expect(rig.sessionOpens.last, ('mine', 'ade_shop__2'));
    expect(
      shownToasts,
      contains('The terminal could not be listed under api.'),
    );
    rig.box.noMove = false;
    await tester.pump(const Duration(seconds: 6));

    rig.box.noNewTerminal = true;
    final opens = rig.sessionOpens.length;
    await _menu(tester, 'api', 'New terminal here');
    expect(rig.sessionOpens, hasLength(opens));
    expect(find.text('no server here'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await rig.end(tester);
  });

  testWidgets('All projects lists what is not open too, and a restart keeps '
      'it; a project picked then lists its own', (tester) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        final shop = _workspace('shop');
        (shop['projects'] as List)[1]['tabs'] = [
          {'id': 'web-lint', 'name': 'lint'},
        ];
        rig.box.agent.files['shop'] = shop;
        _agents(rig.box.agent, 'shop');
        rig.box.agent.states['shop/web-lint'] = 'running';
        rig.box.agent.holds['shop/web-lint'] = {'turn': true, 'asking': 1};
        rig.box.tmux.addAll(['ade_shop_api_1 server', 'ade_shop_web_1 vite']);
        rig.box.moves.addAll({
          'ade_shop_api_1': 'api',
          'ade_shop_web_1': 'web',
        });
      },
    );
    await _tap(tester, _in('Reconnect'));
    expect(_row('busy'), findsOneWidget);
    expect(_row('server'), findsOneWidget);
    expect(_row('lint'), findsNothing);
    expect(_row('vite'), findsNothing);

    await _tap(tester, _row('All projects'));
    for (final label in ['busy', 'server', 'lint', 'vite']) {
      expect(_row(label), findsOneWidget, reason: label);
    }
    expect((await _kept())['hosts']['mine']['all'], ['shop']);

    await rig.end(tester);
    rig.home = rig.newStore();
    await rig.show(tester);
    await _tap(tester, _in('Reconnect'));
    expect(rig.home.allProjects, isTrue);

    await _tap(tester, _row('web'));
    expect(_under('lint', 'Needs you'), findsOneWidget);
    expect(_row('vite'), findsOneWidget);
    expect(_row('busy'), findsNothing);
    expect(rig.home.project?.id, 'web');

    rig.box.tmux.add('ade_shop_web_2 logs');
    rig.box.moves['ade_shop_web_2'] = 'web';
    await rig.home.refresh();
    await _settle(tester);
    expect(_row('logs'), findsOneWidget);
    await rig.end(tester);
  });

  testWidgets('New Tab on a phone is a sheet, and starts an agent in the '
      'picked project', (tester) async {
    final rig = await _open(tester, prefs: _cached(), before: _shop);
    await _tap(tester, _in('Reconnect'));
    await _tap(tester, _row('web'));

    tester.view.physicalSize = const Size(400, 800);
    await _settle(tester);
    await _tap(tester, _named('Home mode'));
    await _newTab(tester, 'Agent');
    expect(rig.opened.last.focus.project, 'web');
    expect(rig.opened.last.focus.newAgent, isTrue);
    await rig.end(tester);
  });

  testWidgets("a project's menu opens it, renames it, makes it the default, "
      'archives it and brings it back; the picks outlive the app', (
    tester,
  ) async {
    final rig = await _open(tester, prefs: _cached(), before: _shop);
    await _tap(tester, _in('Reconnect'));
    expect(_row('busy'), findsOneWidget);

    await _tap(tester, _row('web'));
    expect(_row('busy'), findsNothing, reason: 'web alone');

    await _menu(tester, 'api', 'Open');
    expect(_row('busy'), findsOneWidget);
    await _menu(tester, 'web', 'New agent here');
    expect(rig.opened.last.focus.project, 'web');
    expect(rig.opened.last.focus.newAgent, isTrue);
    await _menu(tester, 'api', 'New terminal here');
    expect(rig.box.tmux, ['ade_shop__1']);
    expect(rig.box.moves, {'ade_shop__1': 'api'});
    expect(rig.sessionOpens, [('mine', 'ade_shop__1')]);

    await _menu(tester, 'web', 'Set as default');
    expect(_under('web', 'default'), findsOneWidget);
    expect(rig.box.agent.prefs['default_workspace'], 'shop');
    expect(rig.box.agent.prefs['default'], {'shop': 'web'});

    await _menu(tester, 'web', 'Rename…');
    await tester.enterText(find.byType(TextField), 'Site');
    await _tap(tester, find.bySemanticsLabel('Save'));
    expect(
      (rig.box.agent.files['shop']!['projects'] as List).last['name'],
      'Site',
    );
    expect(_row('Site'), findsOneWidget);

    await _menu(tester, 'Site', 'Archive project');
    expect(_row('Site'), findsNothing);
    expect(_row('Archived (1)'), findsOneWidget);
    expect(
      (rig.box.agent.files['shop']!['projects'] as List),
      hasLength(2),
      reason: 'the host keeps it',
    );
    await _tap(tester, _row('Archived (1)'));
    await _tap(tester, find.text('Restore Site'));
    expect(_row('Site'), findsOneWidget);
    expect(_row('Archived (1)'), findsNothing);

    // Started again: the default project is the one open, unless another
    // was.
    final kept = await _kept();
    expect(kept['hosts']['mine']['prefs']['default'], {'shop': 'web'});
    await rig.end(tester);
    final again = await _open(tester, prefs: {HomeStore.key: jsonEncode(kept)});
    expect(_under('Site', 'default'), findsOneWidget);
    expect(again.home.picked?.id, 'api', reason: 'the one picked last');
    await again.end(tester);
  });

  testWidgets('the picker picks a workspace or another machine, and makes a '
      'new workspace; + adds a project', (tester) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.box.agent.files['billing'] = _workspace(
          'billing',
          projects: ['inv'],
        );
        rig.boxes['other']!.agent.files['lab'] = _workspace(
          'lab',
          projects: ['bench'],
        );
      },
    );
    await _tap(tester, _in('Reconnect'));

    await _picker(tester);
    expect(_inPicker('WORKSPACES ON MY BOX'), findsOneWidget);
    expect(_inPicker('MACHINES'), findsOneWidget);
    await _tap(tester, _inPicker('billing'));
    expect(find.byKey(machinePickerKey), findsNothing);
    expect(_at('my box › billing'), findsOneWidget);
    expect(_row('inv'), findsOneWidget);

    await _tap(tester, _named('New project'));
    expect(find.text('New project'), findsOneWidget);
    await _fill(tester, 'tax', '/srv/tax', 'Add project');
    expect(_row('tax'), findsOneWidget);
    expect(rig.home.picked?.name, 'tax');

    await _picker(tester);
    await _tap(tester, _inPicker('far box'));
    expect(rig.connects.last, isNot('other'), reason: 'previewed only');
    await _tap(
      tester,
      find.descendant(
        of: find.byKey(machinePickerKey),
        matching: _named('Connect'),
      ),
    );
    expect(rig.connects.last, 'other');
    await _tap(tester, _inPicker('lab'));
    expect(_at('far box › lab'), findsOneWidget);
    expect(_row('bench'), findsOneWidget);
    expect(rig.box.closed, isFalse, reason: 'my box stays connected');

    await _picker(tester);
    await _tap(tester, _inPicker('New workspace'));
    await _setup(tester, 'attic', '~');
    expect(_at('far box › attic'), findsOneWidget);
    final kept = await _kept();
    await rig.end(tester);

    // The host picked is the one shown next time.
    final again = await _open(tester, prefs: {HomeStore.key: jsonEncode(kept)});
    expect(_at('far box › attic'), findsOneWidget);
    await again.end(tester);
  });

  testWidgets('a folder for a new project is picked from the host', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.browser = _Folders();
      },
    );
    await _tap(tester, _in('Reconnect'));
    await _tap(tester, _named('New project'));
    await _tap(tester, find.bySemanticsLabel('Choose folder…'));
    final picker = tester.widget<FolderPicker>(find.byType(FolderPicker));
    expect(picker.home, '/home/me');
    expect(picker.recent, ['/srv/api', '/srv/web']);
    await rig.end(tester);
  });

  testWidgets('a long press on a project opens its menu, and the sidebar says '
      'while it connects', (tester) async {
    final gate = Completer<void>();
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.gate = gate;
      },
    );
    await tester.longPress(_row('web'));
    await _settle(tester);
    expect(find.text('Archive project'), findsOneWidget);
    await _tap(tester, find.text('Open'));

    await tester.tap(_in('Reconnect'));
    await tester.pump();
    expect(_in('Connecting to my box…'), findsOneWidget);
    gate.complete();
    await _settle(tester);
    expect(_in('Connecting to my box…'), findsNothing);
    await rig.end(tester);
  });

  testWidgets('a connection that comes after the window is gone is closed', (
    tester,
  ) async {
    final gate = Completer<void>();
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.gate = gate;
      },
    );
    await tester.tap(_in('Reconnect'));
    await tester.pump();
    final context = tester.element(find.byType(HomeMode));
    final store = rig.home;
    final connecting = store.ensureConnected(context);
    await tester.pumpWidget(const SizedBox());
    store.dispose();
    gate.complete();
    await _settle(tester);
    expect(await connecting, isFalse);
    expect(rig.box.closed, isTrue);
  });

  testWidgets('a project added just after the agent window wrote the '
      'workspace is kept', (tester) async {
    final rig = await _open(tester, prefs: _cached(), before: _shop);
    await _tap(tester, _in('Reconnect'));

    // The card names a new agent, between two of the sidebar's reads.
    rig.box.agent.files['shop']!['updated'] = 'by the card';
    await _tap(tester, _named('New project'));
    await _fill(tester, 'late', '/srv/late', 'Add project');
    expect(_row('late'), findsOneWidget);
    expect(
      find.text('This workspace was changed from another device. Reloaded.'),
      findsNothing,
    );
    await rig.end(tester);
  });

  testWidgets('a change the host refuses is said, and so is a list that cannot '
      'be read', (tester) async {
    final rig = await _open(tester, prefs: _cached(), before: _shop);
    await _tap(tester, _in('Reconnect'));

    // Another device writes first.
    rig.box.agent.beforePut = () =>
        rig.box.agent.files['shop']!['updated'] = 'elsewhere';
    await _tap(tester, _named('New project'));
    await _fill(tester, 'late', '/srv/late', 'Add project');
    expect(
      find.text('This workspace was changed from another device. Reloaded.'),
      findsOneWidget,
    );
    expect(_row('late'), findsNothing);
    await tester.pump(const Duration(seconds: 6));

    rig.box.refuses = true;
    await _tap(tester, _named('New project'));
    await _fill(tester, 'late', '/srv/late', 'Add project');
    expect(find.textContaining('something unexpected'), findsWidgets);
    await tester.pump(const Duration(seconds: 6));
    await _settle(tester);
    expect(
      _in('jeansh-agent answered something unexpected: nonsense'),
      findsOneWidget,
    );
    expect(_row('api'), findsOneWidget, reason: 'what was read stays');
    await rig.end(tester);
  });

  testWidgets('a Windows host keeps its terminals to the agent window', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.tmux = false;
      },
    );
    await _tap(tester, _in('Reconnect'));
    expect(_in('Terminals are in the agent window'), findsOneWidget);
    await _newTab(tester, 'Terminal');
    expect(rig.newTerminals, ['mine'], reason: 'the app opens a plain shell');
    await _menu(tester, 'api', 'New terminal here');
    expect(rig.opened.single.focus.terminal, 1);
    await rig.end(tester);
  });

  testWidgets('New Tab opens the launcher, and its chevron the menu', (
    tester,
  ) async {
    final rig = await _open(tester, prefs: _cached(), before: _shop);
    await _tap(tester, _in('Reconnect'));
    await _tap(tester, _row('New Tab'));
    expect(rig.newTabs, ['mine']);
    expect(find.text('Database'), findsNothing, reason: 'no menu');

    await _tap(tester, _newTabChevron);
    expect(find.text('Database'), findsOneWidget);
    expect(rig.newTabs, hasLength(1));
    await rig.end(tester);
  });

  testWidgets('a terminal of no project is listed under none, a project picked '
      'or not, and a tap opens its session', (tester) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.box.tmux.add('ade_shop__1 ');
      },
    );
    await _tap(tester, _in('Reconnect'));
    for (final project in ['api', 'web']) {
      await _tap(tester, _row(project));
      expect(_under('Terminal 1', '~'), findsOneWidget, reason: project);
    }
    await _tap(tester, _row('All projects'));
    expect(_under('Terminal 1', 'Terminal'), findsOneWidget);

    await _tap(tester, _row('Terminal 1'));
    expect(rig.sessionOpens, [('mine', 'ade_shop__1')]);
    expect(rig.opened, isEmpty, reason: 'no agent window for it');
    await rig.end(tester);
  });

  testWidgets('a terminal of the sidebar is called after its program; a name '
      'given stays, and a blank one gives it back', (tester) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.box.tmux.add('ade_shop__1 ');
      },
    );
    await _tap(tester, _in('Reconnect'));
    await hearPrograms('mine', {'ade_shop__1': 'npm'});
    await tester.pumpAndSettle();
    expect(_row('npm'), findsOneWidget);
    expect(_row('Terminal 1'), findsNothing);

    await _menu(tester, 'npm', 'Rename');
    expect(find.text('Name (blank: the program it runs)'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'build');
    await _tap(tester, find.bySemanticsLabel('Save'));
    expect(_row('build'), findsOneWidget);

    await _menu(tester, 'build', 'Rename');
    await tester.enterText(find.byType(TextField), '');
    await _tap(tester, find.bySemanticsLabel('Save'));
    expect(_row('npm'), findsOneWidget);
    await rig.end(tester);
  });

  testWidgets('a terminal of no project is renamed from its menu, for every '
      'device', (tester) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.box.tmux.addAll(['ade_shop__1', 'ade_shop_api_1 server']);
        rig.box.moves['ade_shop_api_1'] = 'api';
      },
    );
    await _tap(tester, _in('Reconnect'));

    // A project's tab of its own is renamed here too: no panel lists it.
    await _menu(tester, 'server', 'Rename');
    await tester.enterText(find.byType(TextField), 'web server');
    await _tap(tester, find.bySemanticsLabel('Save'));
    expect(rig.box.renames, {'ade_shop_api_1': 'web server'});
    expect(_row('web server'), findsOneWidget);
    rig.box.renames.clear();

    await _menu(tester, 'Terminal 1', 'Rename');
    expect(find.text('Name (blank: Terminal 1)'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'build');
    await _tap(tester, find.bySemanticsLabel('Save'));
    expect(rig.box.renames, {'ade_shop__1': 'build'});
    expect(_row('build'), findsOneWidget);
    expect(_row('Terminal 1'), findsNothing);

    rig.box.noMove = true;
    await _menu(tester, 'build', 'Rename');
    await tester.enterText(find.byType(TextField), 'other');
    await _tap(tester, find.bySemanticsLabel('Save'));
    expect(shownToasts, contains('The terminal could not be renamed.'));
    expect(_row('build'), findsOneWidget);
    await rig.end(tester);
  });

  testWidgets('with All projects picked and one project, a second one added '
      'keeps the pick', (tester) async {
    final rig = await _open(
      tester,
      prefs: {
        HomeStore.key: jsonEncode({
          'picked': <String, String>{},
          'hosts': {
            'mine': {
              'ws': 'shop',
              'all': ['shop'],
              'cache': [
                _workspace('shop', projects: ['api']),
              ],
            },
          },
        }),
      },
      before: (rig) =>
          rig.box.agent.files['shop'] = _workspace('shop', projects: ['api']),
    );
    await _tap(tester, _in('Reconnect'));
    expect(_row('All projects'), findsNothing);
    expect(rig.home.allProjects, isFalse);

    await _tap(tester, _named('New project'));
    await _fill(tester, 'tax', '/srv/tax', 'Add project');
    expect(rig.home.allProjects, isTrue);
    expect(_row('All projects'), findsOneWidget);
    await rig.end(tester);
  });

  testWidgets(
    'Move to project lists a terminal elsewhere, and leaves its shell '
    'running',
    (tester) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.box.tmux.addAll(['ade_shop__1 build', 'ade_shop_api_1 server']);
          rig.box.moves['ade_shop_api_1'] = 'api';
        },
      );
      await _tap(tester, _in('Reconnect'));
      await _tap(tester, _row('api'));

      // Where it is already, nothing is asked of the host.
      await _menu(tester, 'server', 'Move to project');
      await _tap(tester, find.text('api').last);
      await _menu(tester, 'build', 'Move to project');
      await _tap(tester, find.text('No project').last);
      expect(rig.box.commands, isEmpty);

      await _menu(tester, 'build', 'Move to project');
      await _tap(tester, find.text('web').last);
      expect(rig.box.moves, {'ade_shop__1': 'web', 'ade_shop_api_1': 'api'});
      expect(_row('build'), findsNothing, reason: 'api is picked');
      await _tap(tester, _row('web'));
      expect(_under('build', '/srv/web'), findsOneWidget);
      await _tap(tester, _row('build'));
      expect(rig.sessionOpens, [('mine', 'ade_shop__1')]);
      expect(rig.opened, isEmpty, reason: 'a tab, in no panel');
      // Nothing was made or ended: the session is where it was.
      expect(rig.box.commands, hasLength(1));

      await _menu(tester, 'build', 'Move to project');
      await _tap(tester, find.text('No project').last);
      expect(rig.box.moves, {'ade_shop_api_1': 'api'});
      expect(_under('build', '~'), findsOneWidget);

      // One made in a project leaves it the same way.
      await _tap(tester, _row('api'));
      await _menu(tester, 'server', 'Move to project');
      await _tap(tester, find.text('No project').last);
      expect(rig.box.moves, {'ade_shop_api_1': '_'});
      await _tap(tester, _row('web'));
      expect(_under('server', '~'), findsOneWidget);
      await _tap(tester, _row('server'));
      expect(rig.sessionOpens.last, ('mine', 'ade_shop_api_1'));
      expect(rig.box.tmux, ['ade_shop__1 build', 'ade_shop_api_1 server']);

      rig.box.noMove = true;
      await _menu(tester, 'server', 'Move to project');
      await _tap(tester, find.text('api').last);
      expect(find.text('The terminal could not be moved.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await rig.end(tester);
    },
  );

  testWidgets('Close terminal ends one of no project, asking while something '
      'runs in it', (tester) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.box.tmux.addAll([
          'ade_shop__1 build',
          'ade_shop__2 logs',
          'ade_shop_api_1 server',
        ]);
        rig.box.moves['ade_shop_api_1'] = 'api';
      },
    );
    await _tap(tester, _in('Reconnect'));
    await _tap(tester, _row('api'));

    rig.box.busy = 'vim\n';
    await _menu(tester, 'build', 'Close terminal…');
    await _tap(tester, find.text('Keep it'));
    expect(rig.box.tmux, hasLength(3));
    await _menu(tester, 'build', 'Close terminal…');
    await _tap(tester, find.text('Close'));
    expect(rig.box.tmux, ['ade_shop__2 logs', 'ade_shop_api_1 server']);
    expect(_row('build'), findsNothing);

    rig.box.busy = 'zsh\n';
    await _menu(tester, 'logs', 'Close terminal…');
    expect(rig.box.tmux, ['ade_shop_api_1 server']);
    // A project's too.
    await _menu(tester, 'server', 'Close terminal…');
    expect(rig.box.tmux, isEmpty);
    expect(_row('server'), findsNothing);
    await rig.end(tester);
  });

  testWidgets(
    "a terminal row's ✕ ends it, of a project or of none, asking while "
    'something runs in it',
    (tester) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.box.tmux.addAll(['ade_shop__1 build', 'ade_shop_api_1 server']);
          rig.box.moves['ade_shop_api_1'] = 'api';
        },
      );
      await _tap(tester, _in('Reconnect'));
      await _tap(tester, _row('api'));

      for (final (name, session) in [
        ('server', 'ade_shop_api_1'),
        ('build', 'ade_shop__1'),
      ]) {
        rig.box.busy = 'vim\n';
        await _x(tester, name);
        expect(find.text('Close $name?'), findsOneWidget);
        await _tap(tester, find.text('Keep it'));
        expect(_row(name), findsOneWidget);
        expect(rig.box.commands, isNot(contains(contains(session))));
        await _x(tester, name);
        await _tap(tester, find.text('Close'));
        expect(_row(name), findsNothing);
        expect(rig.box.commands.last, contains('kill-session'));
        expect(rig.box.commands.last, contains(session));
      }
      expect(rig.box.tmux, isEmpty);

      // An idle one goes without a word, of each.
      rig.box.busy = 'zsh\n';
      rig.box.tmux.addAll(['ade_shop__2 logs', 'ade_shop_api_2 web-server']);
      rig.box.moves['ade_shop_api_2'] = 'api';
      await rig.home.refresh();
      await _settle(tester);
      for (final name in ['logs', 'web-server']) {
        await _x(tester, name);
        expect(find.text('Close $name?'), findsNothing);
        expect(_row(name), findsNothing);
      }
      expect(rig.box.tmux, isEmpty);
      expect(shownToasts, isNot(contains(_notClosed)));
      await rig.end(tester);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );

  for (final layout in TabLayout.values) {
    testWidgets("a terminal row's ✕ closes its open tabs too, the tabs "
        '${layout.name}', (tester) async {
      tabLayout.value = layout;
      addTearDown(() => tabLayout.value = TabLayout.horizontal);
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.box.tmux.addAll(['ade_shop__1 build', 'ade_shop_api_1 server']);
          rig.box.moves['ade_shop_api_1'] = 'api';
        },
      );
      await _tap(tester, _in('Reconnect'));
      await _tap(tester, _row('api'));
      final ttys = [_Shell(null), _Shell(null), _Shell(null)];
      final shells = [
        for (final (i, name) in [
          'ade_shop__1',
          'ade_shop_api_1',
          'sshbox-1',
        ].indexed)
          rig.sessions.create(
            mine,
            tmuxName: name,
            transport: (_, _) => ttys[i],
          ),
      ];
      for (final shell in shells) {
        rig.sessions.add(shell);
        await shell.connect(secrets: rig.secrets);
      }
      await _settle(tester);

      // A lost tab keeps its Reconnect beside the ✕, where the row is the tab.
      (ttys.first.status as ValueNotifier<SessionStatus>).value =
          SessionStatus.failed;
      await _settle(tester);
      final again = find.descendant(
        of: _row('build'),
        matching: find.byWidgetPredicate(
          (w) => w is SidebarAction && w.icon == Icons.refresh,
        ),
      );
      expect(
        again,
        layout == TabLayout.vertical ? findsOneWidget : findsNothing,
      );
      expect(find.byTooltip('Close build'), findsOneWidget);

      rig.box.busy = 'vim\n';
      await _x(tester, 'server');
      await _tap(tester, find.text('Keep it'));
      expect(rig.sessions.sessions, shells);
      await _x(tester, 'server');
      await _tap(tester, find.text('Close'));
      expect(_row('server'), findsNothing);
      expect(rig.sessions.sessions, [shells[0], shells[2]]);

      rig.box.busy = 'zsh\n';
      await _x(tester, 'build');
      expect(_row('build'), findsNothing);
      expect(rig.sessions.sessions, [shells[2]]);
      expect(rig.box.tmux, isEmpty);

      // A row that is only a tab closes its tab, and ends nothing.
      final ended = rig.box.commands.length;
      await _x(tester, shells[2].host.displayName);
      expect(rig.sessions.sessions, isEmpty);
      expect(rig.box.commands, hasLength(ended));
      await rig.end(tester);
    });
  }

  testWidgets('a close that fails is said and leaves the row, and one not '
      'told what runs asks', (tester) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.box.tmux.addAll(['ade_shop__1 build', 'ade_shop_api_1 server']);
        rig.box.moves['ade_shop_api_1'] = 'api';
      },
    );
    await _tap(tester, _in('Reconnect'));
    await _tap(tester, _row('api'));
    final shell = rig.sessions.create(
      mine,
      tmuxName: 'ade_shop_api_1',
      transport: (_, _) => _Shell(null),
    );
    rig.sessions.add(shell);
    await _settle(tester);

    rig.box.noKill = true;
    for (final name in ['build', 'server']) {
      shownToasts.clear();
      await _x(tester, name);
      expect(shownToasts, contains(_notClosed), reason: name);
      expect(_row(name), findsOneWidget);
    }
    expect(rig.sessions.sessions, [shell], reason: 'its tab stays');

    rig.box.noKill = false;
    rig.box.busyFails = true;
    await _x(tester, 'server');
    expect(find.text('Close server?'), findsOneWidget);
    await _tap(tester, find.text('Keep it'));
    expect(rig.box.tmux, hasLength(2));

    // One ended elsewhere meanwhile has nothing left to fail.
    rig.box.busyFails = false;
    rig.box.noKill = true;
    rig.box.tmux.remove('ade_shop__1 build');
    shownToasts.clear();
    await _x(tester, 'build');
    expect(shownToasts, isNot(contains(_notClosed)));
    expect(_row('build'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await rig.end(tester);
  });

  testWidgets('a panel\'s terminal has no row, one of a project with no agent '
      'has, and opens as a tab', (tester) async {
    final rig = await _open(
      tester,
      prefs: _cached(),
      before: (rig) {
        _shop(rig);
        rig.box.tmux.addAll(['ade_shop_api_1 server', 'ade_shop_web_1 vite']);
      },
    );
    await _tap(tester, _in('Reconnect'));
    // api has agents, so a panel; web has none.
    await _tap(tester, _row('All projects'));
    expect(_row('server'), findsNothing);
    expect(_row('vite'), findsOneWidget);
    await _tap(tester, _row('vite'));
    expect(rig.sessionOpens, [('mine', 'ade_shop_web_1')]);
    expect(rig.opened, isEmpty, reason: 'it has no panel to open in');

    // The project's first agent: its terminals are the panel's again.
    final shop = rig.box.agent.files['shop']!;
    (shop['projects'] as List)[1]['tabs'] = [
      {'id': 'web-lint', 'name': 'lint'},
    ];
    shop['updated'] = 'u1';
    await rig.home.refresh();
    await _settle(tester);
    expect(_row('lint'), findsOneWidget);
    expect(_row('vite'), findsNothing);
    await rig.end(tester);
  });

  testWidgets('a host deleted is forgotten, its connection closed', (
    tester,
  ) async {
    final rig = await _open(tester, prefs: _cached(), before: _shop);
    await _tap(tester, _in('Reconnect'));
    await rig.repository.delete('mine');
    await _settle(tester);
    expect(rig.box.closed, isTrue);
    expect((await _kept())['hosts'], isNot(contains('mine')));
    expect(_at('far box'), findsOneWidget);
    await rig.end(tester);
  });

  testWidgets('a kept file that cannot be read is started over', (
    tester,
  ) async {
    final rig = await _open(tester, prefs: {HomeStore.key: 'not json'});
    expect(_at('my box'), findsOneWidget);
    await rig.end(tester);
  });

  test('prefs of any odd shape read as far as they make sense', () {
    final none = WorkspacePrefs.fromJson('no');
    expect(none.defaultWorkspace, isNull);
    expect(none.defaultProject, isEmpty);
    final odd = WorkspacePrefs.fromJson({
      'default_workspace': 3,
      'default': {'a': 1, 'b': 'p'},
      'archived': {
        'a': 'x',
        'b': ['q', 2],
      },
    });
    expect(odd.defaultWorkspace, isNull);
    expect(odd.toJson(), {
      'default': {'b': 'p'},
      'archived': {
        'b': ['q'],
      },
    });
    expect(
      AgentCommands.wsPref('shop', WorkspaceChange.restore, "a'b"),
      endsWith(r"""ws pref 'shop' restore 'a'\''b'"""),
    );
  });

  group('the machine and workspace picker', () {
    /// Both machines, read before: shop on my box, edot and edot-mobile on
    /// the other.
    Map<String, Object> read() => {
      HomeStore.key: jsonEncode({
        'picked': <String, String>{},
        'hosts': {
          for (final (id, names) in const [
            ('mine', ['shop']),
            ('other', ['edot', 'edot-mobile']),
          ])
            id: {
              'ws': names.first,
              'open': <String, String>{},
              'cache': [for (final name in names) _workspace(name)],
            },
        },
      }),
    };

    void both(_Rig rig) {
      _shop(rig);
      for (final name in const ['edot', 'edot-mobile']) {
        rig.boxes['other']!.agent.files[name] = _workspace(name);
      }
    }

    Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await _settle(tester);
    }

    Future<void> enter(WidgetTester tester) async {
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
    }

    testWidgets('the field reads machine › workspace', (tester) async {
      final rig = await _open(tester, prefs: read(), before: both);
      expect(_at('my box › shop'), findsOneWidget);
      expect(_named('Machine and workspace, my box › shop'), findsOneWidget);
      Finder inField(String text) => find.descendant(
        of: find.byType(PlaceField),
        matching: find.text(text),
      );
      expect(inField('Personal'), findsNothing);
      expect(inField(machinePickerChord), findsNothing);
      expect(
        find.descendant(
          of: find.byType(PlaceField),
          matching: find.byType(ProfileDot),
        ),
        findsNothing,
        reason: 'no profile dot in the breadcrumb',
      );
      expect(
        find.descendant(
          of: find.byType(PlaceField),
          matching: find.byIcon(Icons.home_outlined),
        ),
        findsOneWidget,
      );
      // The machine dropdown is gone from the sidebar.
      expect(_row('shop · my box'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(HostHeader),
          matching: find.byType(SidebarRow),
        ),
        findsNothing,
      );
      await rig.end(tester);
    });

    testWidgets('a long name is cut with an ellipsis, the workspace first', (
      tester,
    ) async {
      Future<(bool, bool)> cut(String machine, String workspace) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 236,
                  child: PlaceField(
                    machine: machine,
                    workspace: workspace,
                    onHome: () {},
                    onTap: () {},
                    onMenu: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        bool of(String text) => tester
            .renderObject<RenderParagraph>(
              find.descendant(
                of: find.text(text),
                matching: find.byType(RichText),
              ),
            )
            .didExceedMaxLines;
        return (of(machine), of(workspace));
      }

      expect(await cut('mac', 'edot-marketplace-and-everything-else'), (
        false,
        true,
      ));
      expect(
        await cut('the-build-machine-in-the-other-office', 'edot-marketplace'),
        (true, true),
        reason: 'the workspace keeps a little however long the machine is',
      );
      expect(tester.takeException(), isNull);
    });

    group('the path field\'s washes (#1340)', () {
      final theme = jeanshTheme(TermulPalette.paper);
      final washes = {
        TermulButtons.iconHover(TermulPalette.paper).toARGB32(),
        TermulButtons.iconPressed(TermulPalette.paper).toARGB32(),
        theme.focusColor.toARGB32(),
      };
      var taps = <String>[];

      Future<void> show(
        WidgetTester tester, {
        bool atHome = false,
        String? workspace = 'shop',
      }) async {
        taps = [];
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 236,
                  child: PlaceField(
                    atHome: atHome,
                    machine: 'my box',
                    workspace: workspace,
                    onHome: () => taps.add('home'),
                    onTap: () => taps.add('pick'),
                    onMenu: (_) => taps.add('menu'),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      /// [finder]'s place within the field.
      Rect within(WidgetTester tester, Finder finder) => tester
          .getRect(finder)
          .shift(-tester.getTopLeft(find.byType(PlaceField)));

      /// The washes drawn on the field, in its own space.
      List<Rect> drawn(WidgetTester tester) {
        final rects = <Rect>[];
        final ink = Material.of(
          tester.element(find.byIcon(Icons.home_outlined)),
        ) as RenderObject;
        expect(
          ink,
          paints..everything((method, args) {
            if (method == #drawRRect &&
                washes.contains((args.last as Paint).color.toARGB32())) {
              rects.add((args.first as RRect).outerRect);
            }
            return true;
          }),
        );
        return rects;
      }

      /// [wash] has as much room left of [words] as right, as much above the
      /// field's edge as below, and lies inside the field clear of its border.
      void even(WidgetTester tester, Rect wash, Rect words, String part) {
        final field = tester.getSize(find.byType(PlaceField));
        expect(
          words.left - wash.left,
          moreOrLessEquals(wash.right - words.right, epsilon: .01),
          reason: '$part: left and right of the words',
        );
        expect(words.left - wash.left, greaterThanOrEqualTo(6), reason: part);
        expect(
          wash.top,
          moreOrLessEquals(field.height - wash.bottom, epsilon: .01),
          reason: '$part: above and below',
        );
        expect(wash.left, greaterThanOrEqualTo(2), reason: part);
        expect(wash.top, greaterThanOrEqualTo(2), reason: part);
        expect(wash.right, lessThanOrEqualTo(field.width - 2), reason: part);
        for (final mark in find.text('›').evaluate()) {
          expect(
            wash
                .inflate(1)
                .overlaps(
                  within(tester, find.byElementPredicate((e) => e == mark)),
                ),
            isFalse,
            reason: '$part: clear of ›',
          );
        }
      }

      testWidgets('each part\'s wash is even round its words, inside the '
          'field, hovered, held and focused, and nothing moves', (
        tester,
      ) async {
        final parts = {
          'house': find.byIcon(Icons.home_outlined),
          'machine': find.text('my box'),
          'workspace': find.text('shop'),
        };
        await show(tester);
        final rest = {
          for (final MapEntry(:key, :value) in parts.entries)
            key: within(tester, value),
        };
        expect(drawn(tester), isEmpty);
        void held(String state, String part) {
          final wash = drawn(tester);
          expect(wash, hasLength(1), reason: '$part $state');
          even(tester, wash.single, rest[part]!, '$part $state');
          for (final MapEntry(:key, :value) in parts.entries) {
            expect(within(tester, value), rest[key], reason: '$part $state');
          }
        }

        final mouse = await mouseAt(tester, Offset.zero);
        for (final MapEntry(:key, :value) in parts.entries) {
          await mouse.moveTo(tester.getCenter(value));
          await tester.pumpAndSettle();
          held('hovered', key);
          await mouse.down(tester.getCenter(value));
          await tester.pump(const Duration(milliseconds: 150));
          await tester.pump(const Duration(milliseconds: 300));
          final both = drawn(tester);
          expect(both, hasLength(2), reason: '$key: hovered and held');
          expect(both.toSet(), hasLength(1), reason: '$key: the same box');
          even(tester, both.last, rest[key]!, '$key held');
          await mouse.cancel();
          await mouse.moveTo(Offset.zero);
          await tester.pumpAndSettle();
          expect(drawn(tester), isEmpty, reason: key);
        }

        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(
          () => FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic,
        );
        for (final part in parts.keys) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          held('focused', part);
        }
      });

      testWidgets('on Home, and with no workspace, the wash is the same box', (
        tester,
      ) async {
        await show(tester, atHome: true);
        final mouse = await mouseAt(tester, Offset.zero);
        final icon = within(tester, find.byIcon(Icons.home_outlined));
        await mouse.moveTo(tester.getCenter(find.text('Home')));
        await tester.pumpAndSettle();
        even(
          tester,
          drawn(tester).single,
          icon.expandToInclude(within(tester, find.text('Home'))),
          'Home',
        );
        await mouse.moveTo(Offset.zero);
        await tester.pumpAndSettle();

        await show(tester, workspace: null);
        // The house stays where it was.
        expect(within(tester, find.byIcon(Icons.home_outlined)), icon);
        await mouse.moveTo(tester.getCenter(find.text('my box')));
        await tester.pumpAndSettle();
        even(
          tester,
          drawn(tester).single,
          within(tester, find.text('my box')),
          'machine alone',
        );
      });

      testWidgets('every place along the field takes a click, the › too', (
        tester,
      ) async {
        for (final workspace in ['shop', null]) {
          await show(tester, workspace: workspace);
          final field = tester.getRect(find.byType(PlaceField));
          // The field's round corners aside.
          for (final y in [1.0, field.height / 2, field.height - 1]) {
            final edge = y == field.height / 2 ? 1 : 8;
            for (var x = edge; x <= field.width - edge; x++) {
              taps.clear();
              await tester.tapAt(field.topLeft + Offset(x.toDouble(), y));
              expect(taps, hasLength(1), reason: '$workspace $x, $y');
              // The house's as far as it was, at the least.
              if (x < 27) expect(taps, ['home'], reason: '$x, $y');
            }
          }
          await tester.pumpAndSettle();
        }
      });

      testWidgets('the house\'s tooltip opens clear of the field', (
        tester,
      ) async {
        await show(tester);
        final mouse = await mouseAt(tester, Offset.zero);
        // At the field's own foot, where a tooltip is nearest.
        final field = tester.getRect(find.byType(PlaceField));
        await mouse.moveTo(field.bottomLeft + const Offset(18, -1));
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        final card = tester.getRect(
          find
              .ancestor(
                of: find.text('Go to Home'),
                matching: find.byType(Container),
              )
              .first,
        );
        expect(card.top, greaterThanOrEqualTo(field.bottom));
      });
    });

    for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
      final phone = platform == TargetPlatform.android;
      testWidgets('the field and the rows are as tall as the tokens say, and '
          'each column has one left edge (${platform.name})', (tester) async {
        // Never read before and not connected, so offline.
        const away = HostProfile(
          id: 'away',
          label: 'old box',
          host: '10.0.0.11',
          username: 'me',
        );
        final rig = await _open(
          tester,
          hosts: const [mine, other, away],
          prefs: read(),
          before: both,
        );
        if (phone) {
          tester.view.physicalSize = const Size(412, 915);
          await _settle(tester);
          // A phone has no sidebar field: its keyboard chord opens it.
          expect(rig.controller.openPicker(), isTrue);
          await _settle(tester);
        } else {
          await _picker(tester);
        }
        final field = phone ? TermulInputs.phoneHeight : TermulInputs.height;
        final row = phone ? TermulInputs.phoneHeight : TermulInputs.rowHeight;
        final search = find.descendant(
          of: find.byKey(machinePickerKey),
          matching: find.byType(TuiSearchBox),
        );
        expect(tester.getSize(search).height, field);

        Rect rect(Finder finder) => tester.getRect(finder);
        Finder inRow(String words, Finder matching) =>
            find.descendant(of: _line(words), matching: matching);
        final machines = ['my box', 'far box', 'old box'];
        final workspaces = ['shop', 'New workspace'];
        for (final words in [...machines, ...workspaces]) {
          expect(rect(_line(words)).height, row, reason: words);
        }
        for (final (caption, rows) in [
          ('MACHINES', machines),
          ('WORKSPACES ON MY BOX', workspaces),
        ]) {
          final left = rect(_inPicker(caption)).left;
          for (final words in rows) {
            expect(
              left - rect(_line(words)).left,
              TuiMenuRow.inset,
              reason: words,
            );
            expect(
              rect(inRow(words, find.text(words))).left - left,
              rect(inRow(rows.first, find.text(rows.first))).left - left,
              reason: words,
            );
            // The dot and the icon stand in one square, at the caption's edge.
            final mark = rect(
              inRow(
                words,
                find.byWidgetPredicate(
                  (w) => w is TuiDot || w is Icon && w.size == null,
                ),
              ),
            );
            expect(mark.center.dx - left, 8, reason: words);
          }
        }
        // The tick ends as far from its row's edge as "offline" does.
        final tick = rect(inRow('my box', find.text('✓')));
        final offline = rect(inRow('old box', find.text('offline')));
        expect(rect(_line('my box')).right - tick.right, TuiMenuRow.inset);
        expect(rect(_line('old box')).right - offline.right, TuiMenuRow.inset);
        await rig.end(tester);
      }, variant: TargetPlatformVariant.only(platform));
    }

    testWidgets('a long machine name cuts its header and no words', (
      tester,
    ) async {
      final long = 'triasbrata@${'build.' * 12}local';
      final rig = await _open(
        tester,
        hosts: [
          mine.copyWith(label: long),
          other,
        ],
        prefs: read(),
        before: both,
      );
      await _picker(tester);
      final header = _inPicker('WORKSPACES ON ${long.toUpperCase()}');
      expect(
        tester.renderObject<RenderParagraph>(header).didExceedMaxLines,
        isTrue,
      );
      expect(
        find.ancestor(of: header, matching: find.byTooltip(long)),
        findsOneWidget,
      );
      expect(_line('New workspace'), findsOneWidget);

      // A search's row cuts the machine, not the workspace.
      await tester.enterText(
        find.descendant(
          of: find.byKey(machinePickerKey),
          matching: find.byType(TextField),
        ),
        'sho',
      );
      await _settle(tester);
      final row = _line('$long › shop');
      final name = find.descendant(of: row, matching: find.text('shop'));
      final machine = find.descendant(of: row, matching: find.text('$long › '));
      expect(
        tester.renderObject<RenderParagraph>(name).didExceedMaxLines,
        isFalse,
      );
      expect(
        tester.renderObject<RenderParagraph>(machine).didExceedMaxLines,
        isTrue,
      );
      expect(tester.getSize(row).height, TermulInputs.rowHeight);
      await rig.end(tester);
    });

    testWidgets('a search with no result has no row', (tester) async {
      final rig = await _open(tester, prefs: read(), before: both);
      await _picker(tester);
      await tester.enterText(
        find.descendant(
          of: find.byKey(machinePickerKey),
          matching: find.byType(TextField),
        ),
        'zzz',
      );
      await _settle(tester);
      expect(
        find.descendant(
          of: find.byKey(machinePickerKey),
          matching: find.byType(TuiMenuRow),
        ),
        findsNothing,
      );
      // ✕ brings them back.
      await _tap(
        tester,
        find.descendant(
          of: find.byKey(machinePickerKey),
          matching: find.byTooltip('Clear'),
        ),
      );
      expect(_line('shop'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('previewing a machine switches nothing', (tester) async {
      final rig = await _open(tester, prefs: read(), before: both);
      await _picker(tester);
      expect(_inPicker('WORKSPACES ON MY BOX'), findsOneWidget);
      expect(_line('shop'), findsOneWidget);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(1100, 1000));
      await mouse.moveTo(tester.getCenter(_inPicker('far box')));
      await _settle(tester);
      expect(_inPicker('WORKSPACES ON FAR BOX'), findsOneWidget);
      expect(_line('edot'), findsOneWidget);
      await mouse.moveTo(const Offset(1100, 1000));
      await _settle(tester);

      // And with the arrows: to the machines, and up to this one again.
      await key(tester, LogicalKeyboardKey.arrowLeft);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(_inPicker('WORKSPACES ON MY BOX'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(_inPicker('WORKSPACES ON FAR BOX'), findsOneWidget);
      expect(rig.connects, isEmpty);

      await key(tester, LogicalKeyboardKey.escape);
      expect(find.byKey(machinePickerKey), findsNothing);
      expect(_at('my box › shop'), findsOneWidget);
      expect(rig.home.host!.id, 'mine');
      expect(rig.connects, isEmpty);
      await rig.end(tester);
    });

    testWidgets('picking a workspace on another machine switches both', (
      tester,
    ) async {
      final rig = await _open(tester, prefs: read(), before: both);
      await _picker(tester);
      await _tap(tester, _inPicker('far box'));
      expect(rig.connects, isEmpty, reason: 'a click on a machine previews');
      await _tap(tester, _line('edot-mobile'));
      expect(find.byKey(machinePickerKey), findsNothing);
      expect(_at('far box › edot-mobile'), findsOneWidget);
      expect(rig.home.host!.id, 'other');
      expect(rig.connects, ['other'], reason: 'picked, so connected');

      // By keys: Enter on a machine goes to its workspaces, Enter there
      // switches. The one showing wears the check.
      await _picker(tester);
      expect(
        find.descendant(of: _line('edot-mobile'), matching: find.text('✓')),
        findsOneWidget,
      );
      await key(tester, LogicalKeyboardKey.arrowLeft);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await enter(tester);
      expect(_at('far box › edot-mobile'), findsOneWidget);
      await enter(tester);
      expect(_at('my box › shop'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('search finds dev-box › edot', (tester) async {
      final rig = await _open(
        tester,
        hosts: [
          mine,
          other.copyWith(label: 'dev-box'),
        ],
        prefs: read(),
        before: both,
      );
      await _picker(tester);
      await tester.enterText(
        find.descendant(
          of: find.byKey(machinePickerKey),
          matching: find.byType(TextField),
        ),
        'edo',
      );
      await _settle(tester);
      expect(_line('dev-box › edot'), findsOneWidget);
      expect(_line('dev-box › edot-mobile'), findsOneWidget);
      expect(_line('dev-box'), findsOneWidget, reason: 'the machine column');
      expect(_line('my box'), findsNothing);
      expect(_inPicker('WORKSPACES'), findsOneWidget);
      expect(rig.connects, isEmpty);

      await key(tester, LogicalKeyboardKey.arrowDown);
      await enter(tester);
      expect(_at('dev-box › edot-mobile'), findsOneWidget);
      await rig.end(tester);
    });

    /// Which of [labels]' rows are filled.
    List<String> filled(WidgetTester tester, List<String> labels) => [
      for (final label in labels)
        if (tester.widget<TuiMenuRow>(_line(label)).lit) label,
    ];

    testWidgets('the pointer picks the one lit row: Enter opens it and the '
        'arrows go on from it', (tester) async {
      final rig = await _open(
        tester,
        hosts: [
          mine,
          other.copyWith(label: 'dev-box'),
        ],
        prefs: read(),
        before: both,
      );
      await _picker(tester);
      final lit = TermulInputs.lit(
        TermulThemeData.of(tester.element(_line('shop'))).palette,
      );
      int washes(String label) => find
          .descendant(
            of: _line(label),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is DecoratedBox &&
                  w.decoration is BoxDecoration &&
                  (w.decoration as BoxDecoration).color == lit,
            ),
          )
          .evaluate()
          .length;
      final first = 'dev-box › edot';
      final second = 'dev-box › edot-mobile';
      // At rest where a row comes under it: nothing moves, nothing washes.
      await tester.enterText(
        find.descendant(
          of: find.byKey(machinePickerKey),
          matching: find.byType(TextField),
        ),
        'edo',
      );
      await _settle(tester);
      final at = tester.getCenter(_line(second));
      await key(tester, LogicalKeyboardKey.escape);
      final mouse = await mouseAt(tester, at);
      await _picker(tester);
      await tester.enterText(
        find.descendant(
          of: find.byKey(machinePickerKey),
          matching: find.byType(TextField),
        ),
        'edo',
      );
      await _settle(tester);
      expect(filled(tester, [first, second]), [first]);
      expect(washes(second), 0);
      expect(washes(first), 1);

      await mouse.moveTo(at + const Offset(8, 0));
      await _settle(tester);
      expect(filled(tester, [first, second]), [second]);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(filled(tester, [first, second]), [first]);
      // The pointer is still over the second: no wash of its own.
      expect(washes(second), 0);
      await mouse.moveTo(at);
      await _settle(tester);
      await enter(tester);
      expect(_at('dev-box › edot-mobile'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('the pointer picks New workspace too', (tester) async {
      final rig = await _open(tester, prefs: read(), before: both);
      await _picker(tester);
      expect(filled(tester, ['shop', 'New workspace']), ['shop']);
      final mouse = await mouseAt(tester, const Offset(1100, 1000));
      await mouse.moveTo(tester.getCenter(_line('New workspace')));
      await _settle(tester);
      expect(filled(tester, ['shop', 'New workspace']), ['New workspace']);
      await enter(tester);
      expect(find.byKey(machinePickerKey), findsNothing);
      // The setup card for a workspace.
      expect(find.text('Continue'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('an offline machine offers Connect', (tester) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.boxes['other']!.agent.files['lab'] = _workspace('lab');
        },
      );
      await _picker(tester);
      expect(_inPicker('offline'), findsOneWidget);
      await _tap(tester, _inPicker('far box'));
      expect(_inPicker('Connect to see its workspaces'), findsOneWidget);
      expect(rig.connects, isEmpty, reason: 'previewing connects nothing');

      await _tap(
        tester,
        find.descendant(
          of: find.byKey(machinePickerKey),
          matching: _named('Connect'),
        ),
      );
      expect(rig.connects, ['other']);
      expect(_line('lab'), findsOneWidget);
      expect(_inPicker('offline'), findsNothing);
      expect(rig.home.host!.id, 'mine', reason: 'connected, not switched');
      await rig.end(tester);
    });

    testWidgets('a machine with no workspace offers to create one', (
      tester,
    ) async {
      final rig = await _open(tester, prefs: _cached(), before: _shop);
      await _picker(tester);
      await _tap(tester, _inPicker('far box'));
      await _tap(
        tester,
        find.descendant(
          of: find.byKey(machinePickerKey),
          matching: _named('Connect'),
        ),
      );
      expect(_inPicker('No workspace yet'), findsOneWidget);
      await _tap(tester, _inPicker('Create a workspace'));
      expect(find.byKey(machinePickerKey), findsNothing);
      expect(find.text('Name your workspace'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets("a row's ⋯ opens that workspace's actions", (tester) async {
      final rig = await _open(tester, prefs: read(), before: both);
      await _picker(tester);
      expect(find.byTooltip('Actions for shop'), findsNothing);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(1100, 1000));
      await mouse.moveTo(tester.getCenter(_line('shop')));
      await _settle(tester);
      await _tap(tester, find.byTooltip('Actions for shop'));
      expect(find.text('Delete workspace…'), findsOneWidget);
      await _tap(tester, find.text('Rename workspace…'));
      expect(find.byKey(machinePickerKey), findsNothing);
      expect(rig.opened.single.host, 'mine');
      expect(rig.opened.single.focus.workspace, 'shop');
      expect(rig.opened.single.focus.action, AgentMenuAction.renameWorkspace);
      await rig.end(tester);
    });

    testWidgets('activating a tab on another machine moves the field', (
      tester,
    ) async {
      final rig = await _open(tester, prefs: read(), before: both);
      Future<int> shell(HostProfile host) async {
        final session = rig.sessions.open(
          host,
          transport: (_, _) => _FileShell(),
        );
        await session.connect(secrets: rig.secrets);
        await _settle(tester);
        return session.id;
      }

      final far = await shell(other);
      expect(_at('far box › edot'), findsOneWidget);
      expect(rig.home.host!.id, 'other', reason: 'the sidebar moves too');

      final near = await shell(mine);
      expect(_at('my box › shop'), findsOneWidget);

      rig.sessions.select(far);
      await _settle(tester);
      expect(_at('far box › edot'), findsOneWidget);
      expect(rig.connects, isEmpty, reason: 'following connects nothing');

      // Hosts is Home; the machine picked is kept for when it is gone back to.
      rig.sessions.select(null);
      await _settle(tester);
      expect(tester.widget<PlaceField>(find.byType(PlaceField)).atHome, isTrue);
      expect(rig.home.host!.id, 'other');
      rig.sessions.close(far);
      rig.sessions.close(near);
      await rig.end(tester);
    });

    testWidgets('a tab followed connects no host never read, until it is '
        'picked', (tester) async {
      final rig = await _open(tester, prefs: _cached(), before: both);
      await _side(tester, rig);
      expect(rig.connects, ['mine'], reason: 'read before');

      final session = rig.sessions.open(
        other,
        transport: (_, _) => _FileShell(),
      );
      await session.connect(secrets: rig.secrets);
      await _settle(tester);
      expect(_at('far box'), findsOneWidget);
      expect(rig.connects, ['mine']);

      await _picker(tester);
      await _tap(
        tester,
        find.descendant(
          of: find.byKey(machinePickerKey),
          matching: _named('Connect'),
        ),
      );
      expect(rig.connects, ['mine', 'other']);
      await _tap(tester, _line('edot'));
      expect(_at('far box › edot'), findsOneWidget);
      rig.sessions.close(session.id);
      await rig.end(tester);
    });
  });

  group("what the agent window's rail and header had", () {
    /// Picks [item] in the menu of the field's right-click.
    Future<void> pick(WidgetTester tester, String item) async {
      await _fieldMenu(tester);
      await _tap(tester, find.text(item));
    }

    testWidgets("the field's menu asks the agent window to rename, share, "
        'import, hook and delete the workspace, and reads it again after', (
      tester,
    ) async {
      final rig = await _open(tester, prefs: _cached(), before: _shop);
      await _tap(tester, _in('Reconnect'));
      for (final (item, action) in const [
        ('Rename workspace…', AgentMenuAction.renameWorkspace),
        ('Database access…', AgentMenuAction.databaseAccess),
        ('Import Claude sessions…', AgentMenuAction.importSessions),
        ('Wake sleeping agents…', AgentMenuAction.wakeHooks),
        ('Delete workspace…', AgentMenuAction.deleteWorkspace),
      ]) {
        await pick(tester, item);
        final asked = rig.opened.last;
        expect(asked.host, 'mine', reason: item);
        expect(asked.focus.action, action, reason: item);
        expect(asked.focus.workspace, 'shop', reason: item);
        expect(asked.focus.project, isNull, reason: item);
        expect(asked.focus.tab, isNull, reason: item);
      }
      // What the window did shows at once, not at the next poll.
      final doc = rig.box.agent.files['shop']!;
      rig.box.agent.files['shop'] = {...doc, 'name': 'Store', 'updated': 'u9'};
      expect(_at('my box › Store'), findsNothing);
      rig.opened.last.focus.done!();
      await _settle(tester);
      expect(_at('my box › Store'), findsOneWidget);
      // A terminal is the window's to offer, and this one has none; nor is
      // this host this machine.
      await _fieldMenu(tester);
      expect(find.text('SSH terminal'), findsNothing);
      expect(find.text('Reach from other devices…'), findsNothing);
      await rig.end(tester);
    });

    testWidgets('with no workspace read, there is none to act on', (
      tester,
    ) async {
      final rig = await _open(tester);
      await _fieldMenu(tester);
      expect(find.text('Rename workspace…'), findsNothing);
      await _picker(tester);
      expect(_inPicker('Connect to see its workspaces'), findsOneWidget);
      expect(find.text('Rename workspace…'), findsNothing);
      expect(find.text('Delete workspace…'), findsNothing);
      await rig.end(tester);
    });

    testWidgets("a project's menu changes its folder and removes it; a folder "
        'that is gone is said', (tester) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.browser = FakeFileBrowser();
        },
      );
      await _tap(tester, _in('Reconnect'));
      for (final (item, action) in const [
        ('Change folder…', AgentMenuAction.changeFolder),
        ('Remove project…', AgentMenuAction.removeProject),
      ]) {
        await _menu(tester, 'api', item);
        final asked = rig.opened.last.focus;
        expect(asked.action, action, reason: item);
        expect(asked.project, 'api', reason: item);
      }
      expect(
        _under('api', 'folder missing: change it from the menu'),
        findsOneWidget,
      );
      await rig.end(tester);
    });

    testWidgets('a folder that is there is not said to be missing', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.browser = _Directories();
        },
      );
      await _tap(tester, _in('Reconnect'));
      expect(
        find.text('folder missing: change it from the menu'),
        findsNothing,
      );
      await rig.end(tester);
    });

    testWidgets("an agent's menu asks the window to rename, rest and reload "
        'it; a tap still opens it', (tester) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.box.agent.oldRelays.add('shop/api-old');
        },
      );
      await _tap(tester, _in('Reconnect'));
      for (final (item, action) in const [
        ('Rename…', AgentMenuAction.renameAgent),
        ('Reset to automatic name', AgentMenuAction.resetAgentName),
        ('Sleep when idle…', AgentMenuAction.sleepWhenIdle),
        ('Restart agent', AgentMenuAction.restartAgent),
      ]) {
        await _menu(tester, 'busy', item);
        final asked = rig.opened.last.focus;
        expect(asked.action, action, reason: item);
        expect((asked.project, asked.tab), ('api', 'api-busy'), reason: item);
      }
      // Restart agent works from the sidebar for sleeping and stopped agents too.
      for (final name in const ['asleep', 'gone']) {
        await _menu(tester, name, 'Restart agent');
        final asked = rig.opened.last.focus;
        expect(asked.action, AgentMenuAction.restartAgent, reason: name);
        expect((asked.project, asked.tab), ('api', 'api-$name'), reason: name);
      }
      // Only an agent with an older helper has a reload to take.
      expect(find.text('Reload agent…'), findsNothing);
      await _menu(tester, 'old', 'Reload agent…');
      expect(rig.opened.last.focus.action, AgentMenuAction.reloadAgent);
      expect(rig.opened.last.focus.tab, 'api-old');
      await _menu(tester, 'busy', 'Open');
      expect(rig.opened.last.focus.action, isNull);
      expect(rig.opened.last.focus.tab, 'api-busy');
      await _tap(tester, _row('busy'));
      expect(rig.opened.last.focus.action, isNull);
      await rig.end(tester);
    });
  });

  group("an agent's ✕ closes the agent", () {
    /// The ids of the api project's tabs as the host has them.
    List<String> kept(_Rig rig) => [
      for (final t
          in rig.box.agent.files['shop']!['projects'][0]['tabs'] as List)
        (t as Map)['id'] as String,
    ];
    Map<String, dynamic> tabOf(_Rig rig, String id) =>
        (rig.box.agent.files['shop']!['projects'][0]['tabs'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((t) => t['id'] == id);

    Future<_Rig> shop(
      WidgetTester tester, {
      void Function(_Rig rig)? before,
    }) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          before?.call(rig);
        },
      );
      await _tap(tester, _in('Reconnect'));
      return rig;
    }

    OpenAgentTab view(_Rig rig, String name) => rig.sessions.openAgent(
      mine,
      workspaceId: 'shop',
      agentTabId: 'api-$name',
      title: name,
    );

    testWidgets(
      'open or not, one with nothing to lose closes at once, and Undo puts it '
      'back where it was, as it was',
      (tester) async {
        final rig = await shop(
          tester,
          before: (rig) =>
              rig.box.agent.files['shop']!['projects'][0]['tabs'][2].addAll({
                'session': 'sid-1',
                'model': 'opus',
                'permission': 'plan',
              }),
        );
        final all = kept(rig);
        final was = {...tabOf(rig, 'api-idle')};
        view(rig, 'idle');
        view(rig, 'busy');
        await _settle(tester);
        // Running and idle, asleep, exited and never started.
        for (final name in ['idle', 'asleep', 'gone', 'new']) {
          shownToasts.clear();
          await _x(tester, name);
          expect(find.text('Close agent'), findsNothing, reason: name);
          expect(_row(name), findsNothing, reason: name);
          expect(kept(rig), isNot(contains('api-$name')), reason: name);
          expect(shownToasts, ['Closed $name'], reason: name);
          await _tap(tester, find.text('Undo'));
          expect(kept(rig), all, reason: name);
          expect(_row(name), findsOneWidget, reason: name);
          await tester.pump(const Duration(seconds: 7));
          await _settle(tester);
        }
        expect(tabOf(rig, 'api-idle'), was);
        // Its tab went with it.
        expect(
          [for (final t in rig.sessions.agentTabs) t.agentTabId],
          ['api-busy'],
        );
        await rig.end(tester);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.linux,
      }),
    );

    testWidgets('one that would lose something is asked about first, the '
        'question saying what', (tester) async {
      const kept_ = 'Closing stops it. Its conversation is kept.';
      final rig = await shop(
        tester,
        before: (rig) => rig.box.agent.holds.addAll({
          'shop/api-idle': {'turn': false, 'jobs': 2},
          'shop/api-asleep': {'turn': false, 'next_run': 9},
          'shop/api-gone': {'turn': false, 'cron': 1},
          'shop/api-busy': {'turn': true, 'bg': 1, 'cron': 1},
        }),
      );
      for (final (name, says) in const [
        (
          'busy',
          'It is in the middle of a turn, has 1 job running and has a '
              'schedule.',
        ),
        ('asks', 'It is waiting for your answer.'),
        ('old', 'It may be in the middle of a turn.'),
        ('idle', 'It has 2 jobs running.'),
        ('asleep', 'It has a schedule.'),
        ('gone', 'It has a schedule.'),
      ]) {
        await _x(tester, name);
        expect(find.text('Close $name?'), findsOneWidget, reason: name);
        expect(find.text('$says $kept_'), findsOneWidget, reason: name);
        await _tap(tester, find.text('Keep it'));
        expect(kept(rig), contains('api-$name'), reason: name);
        expect(
          rig.box.agent.commands.where((c) => c.contains(' stop ')),
          isEmpty,
        );
      }
      shownToasts.clear();
      await _x(tester, 'busy');
      await _tap(tester, find.text('Close'));
      expect(_row('busy'), findsNothing);
      expect(kept(rig), isNot(contains('api-busy')));
      expect(
        rig.box.agent.commands.where((c) => c.contains(' stop ')),
        hasLength(1),
      );
      // Said yes to: no message, and nothing to undo.
      expect(shownToasts, isEmpty);
      await rig.end(tester);
    });

    testWidgets('a host that does not say how it stands: said, and the agent '
        'stays', (tester) async {
      final rig = await shop(tester);
      rig.box.noList = true;
      shownToasts.clear();
      await _x(tester, 'idle');
      expect(shownToasts, [
        'idle cannot be closed now: the host does not answer.',
      ]);
      expect(_row('idle'), findsOneWidget);
      expect(kept(rig), contains('api-idle'));
      rig.box.noList = false;
      await rig.end(tester);
    });

    testWidgets('of two of one name, the ✕ closes its own row’s', (
      tester,
    ) async {
      final rig = await shop(
        tester,
        before: (rig) =>
            rig.box.agent.files['shop']!['projects'][0]['tabs'][4]['name'] =
                'idle',
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(_row('idle').last));
      await tester.pump();
      await _tap(
        tester,
        find.descendant(
          of: _row('idle').last,
          matching: find.byTooltip('Close idle'),
        ),
      );
      await mouse.removePointer();
      expect(kept(rig), contains('api-idle'));
      expect(kept(rig), isNot(contains('api-asleep')));
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('its menu, open and not, item by item: Open only where there '
        'is no tab, one Rename, and no entry twice', (tester) async {
      addTearDown(() => tabLayout.value = TabLayout.horizontal);
      final rig = await shop(tester);
      view(rig, 'busy');
      await _settle(tester);
      Future<List<String>> menuOf(String name) async {
        await tester.tapAt(
          tester.getCenter(_row(name)),
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await _settle(tester);
        final labels = [
          for (final row in tester.widgetList<TuiMenuRow>(
            find.byType(TuiMenuRow),
          ))
            row.label,
        ];
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
        expect(find.byType(TuiMenuRow), findsNothing);
        expect(labels.toSet(), hasLength(labels.length), reason: name);
        return labels;
      }

      const own = [
        'Rename…',
        'Reset to automatic name',
        'Fork',
        'Sleep when idle…',
        'Restart agent',
      ];
      expect(await menuOf('idle'), ['Open', ...own, 'Close agent']);
      expect(await menuOf('busy'), [...own, 'Close agent']);
      // Tab layout Vertical: the open one's row carries its tab's entries.
      tabLayout.value = TabLayout.vertical;
      await _settle(tester);
      expect(await menuOf('idle'), ['Open', ...own, 'Close agent']);
      expect(await menuOf('busy'), [
        ...own,
        'Add to tag…',
        'Close view',
        'Close agent',
      ]);
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('closing the one on show shows the next row', (tester) async {
      final rig = await shop(tester);
      view(rig, 'busy');
      view(rig, 'idle');
      await _settle(tester);
      await _x(tester, 'idle');
      expect(rig.opened.last.focus.tab, 'api-old');
      expect(
        [for (final t in rig.sessions.agentTabs) t.agentTabId],
        ['api-busy'],
      );
      // Not on show, nothing moves.
      rig.opened.clear();
      await _x(tester, 'asleep');
      expect(rig.opened, isEmpty);
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    });

    testWidgets("its menu says Close agent, and its view's Close view", (
      tester,
    ) async {
      // The sidebar lists the tabs, so a row carries its view's menu.
      tabLayout.value = TabLayout.vertical;
      addTearDown(() => tabLayout.value = TabLayout.horizontal);
      final rig = await shop(tester);
      view(rig, 'busy');
      view(rig, 'idle');
      await _settle(tester);
      await tester.tapAt(
        tester.getCenter(_row('idle')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      expect(find.text('Remove agent…'), findsNothing);
      expect(find.text('Close tab'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Close view')).dy,
        lessThan(tester.getTopLeft(find.text('Close agent')).dy),
      );
      await _tap(tester, find.text('Close view'));
      expect(
        [for (final t in rig.sessions.agentTabs) t.agentTabId],
        ['api-busy'],
      );
      expect(kept(rig), contains('api-idle'));
      // None to close where there is no view.
      await _menu(tester, 'idle', 'Close agent');
      expect(kept(rig), isNot(contains('api-idle')));
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    });

    testWidgets("on a phone every agent's row has its ✕", (tester) async {
      final rig = await shop(tester);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await _tap(tester, _named('Home mode'));
      for (final name in ['busy', 'asks', 'idle', 'old']) {
        expect(
          find.descendant(
            of: _row(name),
            matching: find.byTooltip('Close $name'),
          ),
          findsOneWidget,
          reason: name,
        );
      }
      await _x(tester, 'idle');
      expect(_row('idle'), findsNothing);
      expect(kept(rig), isNot(contains('api-idle')));
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    });

    for (final layout in TabLayout.values) {
      testWidgets("the row's ✕ closes the agent and its view, the tabs "
          '${layout.name}', (tester) async {
        tabLayout.value = layout;
        addTearDown(() => tabLayout.value = TabLayout.horizontal);
        final rig = await shop(tester);
        view(rig, 'idle');
        await _settle(tester);
        await _x(tester, 'idle');
        expect(rig.sessions.agentTabs, isEmpty);
        expect(kept(rig), isNot(contains('api-idle')));
        await tester.pump(const Duration(seconds: 7));
        await rig.end(tester);
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
    }

    Iterable<String> stops(_Rig rig) =>
        rig.box.agent.commands.where((c) => c.contains(' stop '));

    testWidgets('every state but sleeping and stopped has a claude: a turn or '
        'a wake is asked about', (tester) async {
      final rig = await shop(
        tester,
        before: (rig) {
          rig.box.agent.states.addAll({
            'shop/api-idle': 'waking',
            'shop/api-old': 'starting',
          });
          rig.box.agent.holds['shop/api-idle'] = {'turn': false};
        },
      );
      for (final (name, says) in const [
        ('idle', 'It is waking up for a message.'),
        ('old', 'It may be in the middle of a turn.'),
      ]) {
        await _x(tester, name);
        expect(find.textContaining(says), findsOneWidget, reason: name);
        await _tap(tester, find.text('Keep it'));
      }
      expect(stops(rig), isEmpty);
      await rig.end(tester);
    });

    testWidgets('a turn begun since it was looked at: the host refuses the '
        'stop, and it is asked about', (tester) async {
      final rig = await shop(
        tester,
        before: (rig) => rig.box.agent.busy.add('shop/api-idle'),
      );
      shownToasts.clear();
      await _x(tester, 'idle');
      expect(find.text('Close idle?'), findsOneWidget);
      expect(find.textContaining('It has started working.'), findsOneWidget);
      expect(stops(rig).single, endsWith(' --if-idle'));
      await _tap(tester, find.text('Keep it'));
      expect(_row('idle'), findsOneWidget);
      expect(kept(rig), contains('api-idle'));
      expect(shownToasts, isEmpty);

      await _x(tester, 'idle');
      await _tap(tester, find.text('Close'));
      expect(kept(rig), isNot(contains('api-idle')));
      expect(stops(rig).last, isNot(contains('--if-idle')));
      // Said yes to what it would cut off: nothing to undo.
      expect(shownToasts, isEmpty);
      await rig.end(tester);
    });

    testWidgets('a helper with no --if-idle stops it as before', (
      tester,
    ) async {
      final rig = await shop(
        tester,
        before: (rig) => rig.box.agent.noIfIdle = true,
      );
      shownToasts.clear();
      await _x(tester, 'idle');
      expect(kept(rig), isNot(contains('api-idle')));
      expect(stops(rig).last, isNot(contains('--if-idle')));
      expect(shownToasts, ['Closed idle']);
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    });

    testWidgets('one that does not stop keeps its row, and that is said', (
      tester,
    ) async {
      final rig = await shop(
        tester,
        before: (rig) => rig.box.agent.unstoppable.add('shop/api-idle'),
      );
      view(rig, 'idle');
      await _settle(tester);
      shownToasts.clear();
      await _x(tester, 'idle');
      expect(shownToasts, ['idle could not be stopped, so it was not closed.']);
      expect(_row('idle'), findsOneWidget);
      expect(kept(rig), contains('api-idle'));
      expect(rig.sessions.agentTabs, hasLength(1));
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    });

    testWidgets('a second ✕ while the host still answers does nothing', (
      tester,
    ) async {
      final rig = await shop(tester);
      final gate = rig.box.listGate = Completer<void>();
      addTearDown(() {
        rig.box.listGate = null;
        if (!gate.isCompleted) gate.complete();
      });
      shownToasts.clear();
      await _x(tester, 'idle');
      expect(_under('idle', 'Closing…'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(HomeMode),
          matching: find.byTooltip('Close idle'),
        ),
        findsNothing,
      );
      final home = tester.widget<HomeMode>(find.byType(HomeMode));
      final idle = home.store.workspace!.allTabs.firstWhere(
        (tab) => tab.name == 'idle',
      );
      expect(
        await home.store.closeAgent(
          tester.element(find.byType(HomeMode)),
          idle,
        ),
        isFalse,
      );
      rig.box.listGate = null;
      gate.complete();
      await _settle(tester);
      expect(stops(rig), hasLength(1));
      expect(shownToasts, ['Closed idle']);
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    });

    testWidgets('a double-click closes one agent: the row that slides under '
        'the pointer is left alone', (tester) async {
      final rig = await shop(
        tester,
        // Nothing to ask about the one that slides under the pointer.
        before: (rig) => rig.box.agent.holds['shop/api-old'] = {'turn': false},
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(_row('idle')));
      await tester.pump();
      final at = tester.getCenter(
        find.descendant(
          of: find.byType(HomeMode),
          matching: find.byTooltip('Close idle'),
        ),
      );
      var time = const Duration(seconds: 10);
      Future<void> click(Duration after) async {
        time += after;
        await mouse.down(at, timeStamp: time);
        await mouse.up(timeStamp: time);
        await _settle(tester);
      }

      await mouse.moveTo(at);
      await tester.pump();
      await click(Duration.zero);
      expect(_row('idle'), findsNothing);
      // The next row is under the pointer now, its ✕ with it.
      expect(
        tester.getCenter(
          find.descendant(
            of: find.byType(HomeMode),
            matching: find.byTooltip('Close old'),
          ),
        ),
        at,
      );
      await click(const Duration(milliseconds: 150));
      await click(const Duration(milliseconds: 150));
      expect(_row('old'), findsOneWidget);
      expect(kept(rig), contains('api-old'));
      // A click of its own, later, is taken.
      await click(const Duration(seconds: 1));
      expect(kept(rig), isNot(contains('api-old')));
      await mouse.removePointer();
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('two of one name closed one after the other each have their '
        'Undo', (tester) async {
      final rig = await shop(
        tester,
        before: (rig) =>
            rig.box.agent.files['shop']!['projects'][0]['tabs'][4]['name'] =
                'idle',
      );
      final all = kept(rig);
      for (var i = 0; i < 2; i++) {
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(_row('idle').first));
        await tester.pump();
        await _tap(
          tester,
          find.descendant(
            of: _row('idle').first,
            matching: find.byTooltip('Close idle'),
          ),
        );
        await mouse.removePointer();
        await tester.pump();
      }
      expect(kept(rig), hasLength(all.length - 2));
      expect(find.text('Undo'), findsNWidgets(2));
      await _tap(tester, find.text('Undo').first);
      await _tap(tester, find.text('Undo'));
      expect(kept(rig), all);
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('Undo gives the database grants back', (tester) async {
      final grant = {
        'fp': 'f1',
        'name': 'orders',
        'engine': 'postgres',
        'env': 'staging',
      };
      final rig = await shop(
        tester,
        before: (rig) => rig.box.agent.grants['shop/api-idle'] = [grant],
      );
      await _x(tester, 'idle');
      expect(rig.box.agent.grants, isEmpty);
      await _tap(tester, find.text('Undo'));
      final back = rig.box.agent.grants['shop/api-idle']!.single;
      expect([back['fp'], back['name']], ['f1', 'orders']);
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    });

    testWidgets('Undo does not put a second agent on one conversation, or on '
        'an id taken since', (tester) async {
      final rig = await shop(
        tester,
        before: (rig) => rig.box.agent.holds['shop/api-old'] = {'turn': false},
      );
      rig.box.agent.files['shop']!['projects'][0]['tabs'][2]['session'] = 's1';
      List<Map<String, dynamic>> web() =>
          (rig.box.agent.files['shop']!['projects'][1]['tabs'] as List)
              .cast<Map<String, dynamic>>();
      shownToasts.clear();
      await _x(tester, 'idle');
      // Opened again meanwhile, in another project.
      rig.box.agent.otherDeviceWrites('shop', (doc) {
        doc['projects'][1]['tabs'] = [
          {'id': 'web-again', 'name': 'again', 'session': 's1'},
        ];
      });
      await _tap(tester, find.text('Undo'));
      expect(kept(rig), isNot(contains('api-idle')));
      expect(web(), hasLength(1));
      expect(
        shownToasts.last,
        'idle was not put back: its conversation is open already.',
      );
      await tester.pump(const Duration(seconds: 7));

      await _x(tester, 'old');
      rig.box.agent.otherDeviceWrites('shop', (doc) {
        doc['projects'][1]['tabs'] = [
          {'id': 'api-old', 'name': 'taken'},
        ];
      });
      await _tap(tester, find.text('Undo'));
      expect(kept(rig), isNot(contains('api-old')));
      expect(shownToasts.last, 'old could not be put back.');
      await tester.pump(const Duration(seconds: 7));
      await rig.end(tester);
    });
  });

  group('what the host keeps for every device', () {
    /// My box with two workspaces, `shop` first.
    void two(_Rig rig) {
      _shop(rig);
      rig.box.agent.files['zoo'] = _workspace('zoo', projects: ['cage', 'pen']);
    }

    testWidgets("another device's default and archived projects show here", (
      tester,
    ) async {
      final rig = await _open(
        tester,
        before: (rig) {
          two(rig);
          rig.box.agent.prefs.addAll({
            'default_workspace': 'zoo',
            'default': {'zoo': 'pen'},
            'archived': {
              'zoo': ['cage'],
            },
          });
        },
      );
      await _tap(tester, find.text('Open folder'));
      expect(_at('my box › zoo'), findsOneWidget);
      expect(_under('pen', 'default'), findsOneWidget);
      expect(_row('cage'), findsNothing);
      expect(_row('Archived (1)'), findsOneWidget);

      // Read again with the rest: the other device changes its mind.
      rig.box.agent.prefs['archived'] = <String, dynamic>{};
      await rig.home.refresh();
      await _settle(tester);
      expect(_row('cage'), findsOneWidget);

      // A workspace picked here stays, whatever the default.
      rig.home.pickWorkspace('shop');
      await _settle(tester);
      expect(_at('my box › shop'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('an archive made while disconnected connects first', (
      tester,
    ) async {
      final rig = await _open(tester, prefs: _cached(), before: _shop);
      await _menu(tester, 'web', 'Archive project');
      expect(rig.connects, ['mine']);
      expect(rig.box.agent.prefs['archived'], {
        'shop': ['web'],
      });
      expect(_row('web'), findsNothing);
      await rig.end(tester);
    });

    testWidgets('a host that cannot keep it says so, and nothing changes', (
      tester,
    ) async {
      final rig = await _open(tester, before: _shop);
      await _tap(tester, find.text('Open folder'));
      rig.box.refuses = true;
      await _menu(tester, 'web', 'Set as default');
      expect(find.textContaining('something unexpected'), findsOneWidget);
      expect(_under('web', 'default'), findsNothing);
      await rig.end(tester);
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('the ⌘K palette over a workspace', () {
    Finder inPalette(String text) =>
        find.descendant(of: find.byKey(paletteKey), matching: find.text(text));
    String crumbs(WidgetTester tester) => tester
        .getSemantics(find.bySemanticsLabel(RegExp('^Machine and workspace, ')))
        .label;

    Future<_Rig> open(WidgetTester tester) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.browser = _Tree();
        },
      );
      // Read from the host.
      await _tap(tester, _in('Reconnect'));
      return rig;
    }

    Future<void> palette(
      WidgetTester tester,
      _Rig rig, [
      String typed = '',
    ]) async {
      expect(rig.controller.openPalette(), isTrue);
      await _settle(tester);
      if (typed.isNotEmpty) {
        await tester.enterText(find.byType(TextField), typed);
        await _settle(tester);
      }
    }

    Future<void> go(WidgetTester tester) async {
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
    }

    testWidgets('lists its agents, projects and a new agent, five of a kind '
        'before anything is typed', (tester) async {
      final rig = await open(tester);
      await palette(tester, rig);
      for (final title in ['AGENTS', 'PROJECTS', 'HOSTS', 'COMMANDS']) {
        expect(inPalette(title), findsOneWidget, reason: title);
      }
      expect(inPalette('busy'), findsOneWidget);
      expect(inPalette('asleep'), findsOneWidget);
      expect(inPalette('gone'), findsNothing);
      expect(inPalette('main.go'), findsNothing);
      await _tap(tester, inPalette('New agent'));
      expect(rig.opened.single.focus.newAgent, isTrue);
      expect(rig.opened.single.focus.project, 'api');

      await palette(tester, rig, 'gone');
      expect(inPalette('HOSTS'), findsNothing);
      await go(tester);
      expect(rig.opened.last.focus.tab, 'api-gone');

      await palette(tester, rig, 'web my box');
      await go(tester);
      expect(rig.home.project!.id, 'web');
      await rig.end(tester);
    });

    testWidgets('finds a file of any project by name, opens it and picks its '
        'project; an open one is listed once, as recent', (tester) async {
      final rig = await open(tester);
      rig.box.names = const ['main.go', 'cmd/run.go'];
      await palette(tester, rig, 'run.go');
      // A file in a folder says where.
      expect(inPalette('api · cmd'), findsOneWidget);
      await _tap(tester, _named('Close'));
      await palette(tester, rig, 'main');
      expect(inPalette('FILES'), findsOneWidget);
      // Both projects' trees hold one.
      expect(inPalette('main.go'), findsNWidgets(2));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await go(tester);
      expect(rig.files, ['mine /srv/web/main.go null null']);
      expect(rig.home.project!.id, 'web');

      final session = rig.sessions.open(
        mine,
        transport: (_, _) => _FileShell(),
      );
      await session.connect(secrets: rig.secrets);
      rig.sessions.openFile(session.id, '/srv/api/main.go');
      await _settle(tester);
      // The field says the machine and workspace of the file showing.
      expect(crumbs(tester), 'Machine and workspace, my box › shop');
      await palette(tester, rig, 'main');
      expect(inPalette('recent · api'), findsOneWidget);
      expect(inPalette('main.go'), findsNWidgets(2));
      await _tap(tester, _named('Close'));

      rig.sessions.openFile(session.id, '/etc/hosts');
      await _settle(tester);
      expect(crumbs(tester), 'Machine and workspace, my box › shop');
      await palette(tester, rig);
      expect(inPalette('recent'), findsOneWidget);
      await _tap(tester, inPalette('hosts'));
      expect(rig.sessions.activePath, '/etc/hosts');
      await rig.end(tester);
    });

    testWidgets('a project under home is known by how its path ends', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) => rig.box.agent.files['shop'] = {
          ..._workspace('shop'),
          'projects': [
            {
              'id': 'dots',
              'name': 'dots',
              'path': '~/dots',
              'tabs': <Object>[],
            },
          ],
        },
      );
      await _tap(tester, _in('Reconnect'));
      expect(rig.home.placeOf('mine', '/home/me/dots/vimrc'), (
        workspace: 'shop',
        project: 'dots',
      ));
      expect(rig.home.placeOf('mine', '/home/me/other/vimrc'), isNull);
      expect(rig.home.placeOf('nobody', '/home/me/dots/vimrc'), isNull);
      await rig.end(tester);
    });
  });

  group('Files mode', () {
    Finder inFiles(String label) =>
        find.descendant(of: find.byType(FilesMode), matching: _row(label));

    /// The sidebar on the shop workspace, connected, the panel on Files.
    Future<_Rig> files(WidgetTester tester, {_Tree? tree}) async {
      final rig = await _open(
        tester,
        before: (rig) {
          _shop(rig);
          rig.browser = tree ?? _Tree();
        },
      );
      await _tap(tester, find.text('Open folder'));
      await _side(tester, rig);
      return rig;
    }

    testWidgets('with no host saved, offers to add one', (tester) async {
      final rig = await _open(tester, hosts: const []);
      await _side(tester, rig);
      // The panel's own, not the Hosts page's or the sidebar's beside it.
      final add = _inPanel(
        find.descendant(
          of: find.byType(NoWorkspace),
          matching: find.text('Add host'),
        ),
      );
      expect(add, findsOneWidget);
      expect(find.byType(FilesMode), findsNothing);
      expect(rig.controller.searchFiles(), isTrue);
      expect(rig.connects, isEmpty);
      await _tap(tester, add);
      expect(find.byType(FilesMode), findsNothing);
      await rig.end(tester);
    });

    testWidgets('connects a host never read, to say it has no workspace', (
      tester,
    ) async {
      final rig = await _open(tester);
      expect(rig.connects, isEmpty);
      await _side(tester, rig);
      expect(rig.connects, ['mine']);
      expect(_at('my box'), findsOneWidget);
      expect(_inPanel(find.text('No workspace yet')), findsOneWidget);
      await _tap(tester, _inPanel(find.text('Create a workspace')));
      expect(rig.connects, ['mine']);
      await rig.end(tester);
    });

    testWidgets(
      'says it is connecting, and not yet that there is no workspace',
      (tester) async {
        final gate = Completer<void>();
        final rig = await _open(tester, before: (rig) => rig.gate = gate);
        aTabBeside(rig.sessions, mine);
        await _settle(tester);
        await tester.tap(_named(RightPanelButton.open));
        // The frame before the connection is asked for, and the ones after.
        await tester.pump();
        expect(_inPanel(find.text('Create a workspace')), findsNothing);
        await _settle(tester);
        expect(
          _inPanel(find.textContaining('Connecting to my box')),
          findsOneWidget,
        );
        expect(_inPanel(find.text('Create a workspace')), findsNothing);
        gate.complete();
        await _settle(tester);
        expect(_inPanel(find.text('Create a workspace')), findsOneWidget);
        await rig.end(tester);
      },
    );

    testWidgets('its empty states have buttons for a thumb on a phone alone', (
      tester,
    ) async {
      // The last: the panel's beside the sidebar, the screen's on a phone.
      double height(String button) => tester
          .getSize(
            find
                .ancestor(
                  of: find.descendant(
                    of: find.byType(NoWorkspace),
                    matching: find.text(button),
                  ),
                  matching: find.byType(TuiButton),
                )
                .last,
          )
          .height;
      Future<void> narrow(_Rig rig) async {
        // Off the tab the panel stood beside: a phone's modes are Home's.
        rig.sessions.select(null);
        tester.view.physicalSize = const Size(400, 800);
        await _settle(tester);
        // The tabs stay over the mode screen until it is asked for.
        await _tap(tester, _named('Files mode'));
      }

      for (final (button, hosts) in [
        ('Add host', const <HostProfile>[]),
        ('Create a workspace', const [mine]),
      ]) {
        // A window of its own for each.
        await tester.pumpWidget(const SizedBox.shrink());
        final rig = await _open(tester, hosts: hosts);
        await _side(tester, rig);
        expect(height(button), lessThan(44), reason: button);

        await narrow(rig);

        expect(height(button), greaterThanOrEqualTo(44), reason: button);
        await rig.end(tester);
      }
    });

    testWidgets("shows the project's tree, opens a file, and follows the "
        'project picked in either mode', (tester) async {
      final rig = await files(tester);
      expect(_at('my box › shop'), findsOneWidget);
      await _tap(tester, inFiles('main.go'));
      expect(rig.files, ['mine /srv/api/main.go null null']);

      // Picked from the header's menu: Home has it too.
      await _tap(tester, find.byKey(const ValueKey('files-root')));
      await _tap(tester, find.text('web').last);
      expect(inFiles('app.ts'), findsOneWidget);
      expect(rig.home.project!.id, 'web');

      // And picked in Home, Files shows it.
      rig.home.openProject('api');
      await _settle(tester);
      expect(inFiles('main.go'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets("a folder wears its project's colour, a changed one at once", (
      tester,
    ) async {
      final rig = await files(tester, tree: _Sub());
      Color ink() => tester
          .widget<Icon>(
            find.descendant(
              of: inFiles('pkg'),
              matching: find.byIcon(Icons.folder_outlined),
            ),
          )
          .color!;
      Color worn(Color picked) =>
          tuiProjectInk(tester.element(inFiles('pkg')), picked);
      final given = rig.home
          .projectColourOf('mine', rig.home.workspace!, 'api')!
          .picked;
      expect(ink(), worn(given));

      const red = ProjectColour(0xFFE0407A);
      unawaited(
        rig.home.setProjectColour(
          tester.element(find.byType(FilesMode)),
          'mine',
          'shop',
          'api',
          red,
        ),
      );
      await _settle(tester);

      expect(ink(), worn(red.picked));
      expect(worn(red.picked), isNot(worn(given)));
      await rig.end(tester);
    });

    testWidgets('offers what only a window can do where the window says how, '
        'for the host shown', (tester) async {
      final asked = <String>[];
      final rig = await _open(
        tester,
        before: (rig) {
          _shop(rig);
          rig.browser = _Tree();
          rig.actions = (
            openTerminal: (host, folder) =>
                asked.add('terminal ${host.id} $folder'),
            typePath: (host, path) => asked.add('type ${host.id} $path'),
            openHtml: (host, path) => asked.add('html ${host.id} $path'),
            removed: (host, path) => asked.add('removed ${host.id} $path'),
            renamed: (host, from, to) =>
                asked.add('renamed ${host.id} $from $to'),
            saveRoot: (host, root) async => asked.add('root ${host.id} $root'),
          );
        },
      );
      await _tap(tester, find.text('Open folder'));
      await _side(tester, rig);
      final mode = tester.widget<FilesMode>(find.byType(FilesMode));
      mode.onOpenTerminal!('/srv/api');
      mode.onTypePath!('/srv/api/a');
      mode.onOpenHtml!('/srv/api/a.html');
      mode.onRemoved!('/srv/api/old');
      mode.onRenamed!('/srv/api/a', '/srv/api/b');
      unawaited(mode.onSaveRoot!('/srv/api/sub'));
      expect(asked, [
        'terminal mine /srv/api',
        'type mine /srv/api/a',
        'html mine /srv/api/a.html',
        'removed mine /srv/api/old',
        'renamed mine /srv/api/a /srv/api/b',
        'root mine /srv/api/sub',
      ]);
      await rig.end(tester);
    });

    testWidgets('without a window to say how, those are left out', (
      tester,
    ) async {
      final rig = await files(tester);
      final mode = tester.widget<FilesMode>(find.byType(FilesMode));
      expect(mode.onOpenTerminal, isNull);
      expect(mode.onTypePath, isNull);
      expect(mode.onOpenHtml, isNull);
      expect(mode.onSaveRoot, isNull);
      expect(mode.onRemoved, isNull);
      expect(mode.onRenamed, isNull);
      await rig.end(tester);
    });

    testWidgets('is laid out for a thumb in a narrow window alone', (
      tester,
    ) async {
      final rig = await files(tester);
      bool phone() => tester.widget<FilesMode>(find.byType(FilesMode)).phone;
      double workspace() => tester.getSize(_row('shop · my box')).height;
      expect(phone(), isFalse);
      // Beside the sidebar the field says it, with no row of its own.
      expect(_row('shop · my box'), findsNothing);

      // Off the tab the panel stood beside: a phone's modes are Home's.
      rig.sessions.select(null);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      // The tabs stay over the mode screen until it is asked for.
      await _tap(tester, _named('Files mode'));

      expect(phone(), isTrue);
      expect(workspace(), greaterThanOrEqualTo(44));
      await rig.end(tester);
    });

    testWidgets("knows the host's default project, and hears of a new one", (
      tester,
    ) async {
      final rig = await files(tester);
      String? known() => tester
          .widget<FilesMode>(find.byType(FilesMode))
          .controller
          .defaultProjectId;
      expect(known(), isNull);
      await _menu(tester, 'web', 'Set as default');
      await _settle(tester);
      expect(known(), 'web');
      await rig.end(tester);
    });

    testWidgets('marks the file the tab showing holds', (tester) async {
      final rig = await files(tester);
      bool marked() => tester.widget<SidebarRow>(inFiles('main.go')).selected;
      expect(marked(), isFalse);
      final session = rig.sessions.open(
        mine,
        transport: (_, _) => _FileShell(),
      );
      await session.connect(secrets: rig.secrets);
      rig.sessions.openFile(session.id, '/srv/api/main.go');
      await _settle(tester);
      expect(marked(), isTrue);
      // A result's line and word go to the tab's editor, and the next tab
      // shown drops them.
      rig.sessions.openFile(
        session.id,
        '/srv/api/main.go',
        line: 3,
        highlight: 'needle',
      );
      await _settle(tester);
      final page = tester.widget<FileEditorPage>(find.byType(FileEditorPage));
      expect(page.line, 3);
      expect(page.highlight, 'needle');
      rig.sessions.select(session.id);
      expect(rig.sessions.activeHighlight, isNull);
      await rig.end(tester);
    });

    testWidgets('searches every project and opens a result at its line, the '
        'word marked', (tester) async {
      final rig = await files(tester);
      await _tap(tester, _named(RightPanelButton.shut));
      expect(rig.controller.searchFiles(), isTrue);
      await _settle(tester);
      expect(find.byType(FilesMode), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(FilesMode),
          matching: find.byType(TextField),
        ),
        'needle',
      );
      await _settle(tester);
      await _tap(tester, inFiles('main.go'));
      expect(rig.files, ['mine /srv/api/main.go 3 needle']);
      await rig.end(tester);
    });

    testWidgets('a connection gone dots the header, and coming back reads '
        'again', (tester) async {
      final tree = _Tree();
      final rig = await files(tester, tree: tree);
      tree.gone = true;
      rig.box.drop();
      await _settle(tester);
      await _filesAction(tester, 'Refresh');
      expect(find.textContaining('Could not read'), findsOneWidget);
      expect(_inPanel(find.text('my box is disconnected ·')), findsOneWidget);

      // Retry connects again from here.
      tree.gone = false;
      await _tap(tester, _inPanel(_named('Retry')));
      expect(rig.connects, ['mine', 'mine']);
      expect(inFiles('main.go'), findsOneWidget);
      expect(_inPanel(find.text('my box is disconnected ·')), findsNothing);
      await rig.end(tester);
    });

    testWidgets('what went wrong while away is read again once the host is '
        'back', (tester) async {
      final tree = _Tree();
      final rig = await files(tester, tree: tree);
      tree.gone = true;
      rig.box.drop();
      await _settle(tester);
      await _filesAction(tester, 'Refresh');
      tree.gone = false;
      rig.box.back();
      await _settle(tester);
      expect(inFiles('main.go'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('connects a host read before when it is first shown', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.browser = _Tree();
        },
      );
      await _side(tester, rig);
      expect(rig.connects, ['mine']);
      expect(inFiles('main.go'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('a host that could not be reached says so, is not asked again '
        'by showing Files, and Retry connects', (tester) async {
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.browser = _Tree();
          rig.reachable = false;
        },
      );
      await _side(tester, rig);
      expect(rig.connects, ['mine']);
      expect(find.textContaining('Could not read'), findsOneWidget);
      await _tap(tester, _named(RightPanelButton.shut));
      await _side(tester, rig);
      expect(rig.connects, ['mine']);
      rig.reachable = true;
      await _tap(tester, _named('Retry'));
      expect(inFiles('main.go'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('its own search does nothing with no host to search', (
      tester,
    ) async {
      final host = FilesModeBody(
        store: HomeStore(connect: (_, _) async => null),
        sessions: SessionManager(),
        noHosts: () => false,
        onAddHost: () {},
        onOpenFile: (_, _, {line, highlight}) {},
      );
      expect(host.search(), isFalse);
      host.dispose();
      host.store.dispose();
    });
  });

  group('the connection the app makes', () {
    Future<HomeLink?> connect(
      WidgetTester tester,
      AgentInstall install, {
      bool cancel = false,
      bool signIn = false,
      bool full = false,
      HostProfile host = mine,
      TransportMaker? Function()? machine,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final sessions = SessionManager();
      addTearDown(sessions.closeAll);
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              context = c;
              return const Scaffold();
            },
          ),
        ),
      );
      final made = homeConnect(
        () => sessions,
        InMemorySecretStore(),
        transportFor: (h) => h.id == localHostId
            ? machine?.call()
            : (_, banner) => full
                  ? _FileShell()
                  : _Shell(cancel || signIn ? Completer<void>() : null, () {
                      if (signIn) {
                        banner(
                          'To authenticate, visit: https://login.tailscale.com/a/abc',
                        );
                      }
                    }),
        ensure: (_, _) async => install,
      )(context, host);
      await _settle(tester);
      // The sheet put away while it is still connecting.
      if (cancel) {
        Navigator.of(context).pop();
        await _settle(tester);
      }
      // Open link puts the sheet away with the sign-in still to do.
      if (signIn) await _tap(tester, find.bySemanticsLabel('Open link'));
      final link = await made;
      await _settle(tester);
      expect(sessions.sessions, isEmpty, reason: 'never a tab');
      return link;
    }

    testWidgets('is a session of its own with jeansh-agent on the host', (
      tester,
    ) async {
      final link = await connect(
        tester,
        const AgentInstall.installed(path: '/a', version: '1'),
      );
      expect(link!.isConnected(), isTrue);
      expect(link.tmux, isTrue);
      expect(link.browser, isNull);
      expect(link.commands, isNull);
      link.close();
      await _settle(tester);
    });

    testWidgets('reads files and runs commands where the session can', (
      tester,
    ) async {
      final link = await connect(
        tester,
        const AgentInstall.installed(path: '/a', version: '1'),
        full: true,
      );
      expect(link!.browser, isA<FakeFileBrowser>());
      expect(await link.commands!('echo').toList(), ['echo']);
      link.close();
      await _settle(tester);
    });

    testWidgets('to this computer goes over its own transport, with no sheet, '
        'and says why when its shell cannot start', (tester) async {
      final link = await connect(
        tester,
        const AgentInstall.installed(path: '/a', version: '1'),
        host: localAgentHost(),
        machine: () =>
            (_, _) => _FileShell(),
      );
      // The stand-in for SSH has no files to read.
      expect(link!.browser, isA<FakeFileBrowser>());
      link.close();
      await _settle(tester);

      final sessions = SessionManager();
      addTearDown(sessions.closeAll);
      final refused = homeConnect(
        () => sessions,
        InMemorySecretStore(),
        transportFor: (_) =>
            (_, _) => const RefusedTransport('No shell here.'),
      )(tester.element(find.byType(Scaffold)), localAgentHost());
      await tester.pump(const Duration(milliseconds: 300));
      expect(await refused, isNull);
      expect(find.text('No shell here.'), findsOneWidget);
      expect(sessions.sessions, isEmpty);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('is nothing when the sheet is closed first', (tester) async {
      expect(
        await connect(
          tester,
          const AgentInstall.installed(path: '/a', version: '1'),
          cancel: true,
        ),
        isNull,
      );
    });

    testWidgets('is nothing while a sign-in is still to be done', (
      tester,
    ) async {
      expect(
        await connect(
          tester,
          const AgentInstall.installed(path: '/a', version: '1'),
          signIn: true,
        ),
        isNull,
      );
    });

    testWidgets('is nothing when jeansh-agent is declined', (tester) async {
      expect(await connect(tester, const AgentInstall.declined()), isNull);
    });

    testWidgets('is nothing when jeansh-agent fails, and says why', (
      tester,
    ) async {
      expect(await connect(tester, const AgentInstall.failed('no room')), null);
      expect(find.text('no room'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
    });
  });

  // The page beside the sidebar (#1071), which repeats what the sidebar knows.
  group('the Home page beside the sidebar', () {
    Finder page(Finder matching) =>
        find.descendant(of: find.byType(HostsPage), matching: matching);
    Finder words(String text) => page(find.text(text));
    Finder empty(String label) => find.descendant(
      of: find.byType(TuiEmptyCard),
      matching: find.bySemanticsLabel(label),
    );

    Future<void> connect(_Rig rig, WidgetTester tester) async {
      unawaited(
        rig.home.connectHost(tester.element(find.byType(V2Shell)), mine),
      );
      await _settle(tester);
    }

    testWidgets('a machine with no project has the No projects yet card: '
        'Terminal opens it, Open folder sets one up', (tester) async {
      final rig = await _open(tester);
      expect(words('No projects yet'), findsNothing, reason: 'not asked');
      await connect(rig, tester);

      expect(words('No projects yet'), findsOneWidget);
      expect(
        words('Open a folder on my box. Agents and terminals run inside it.'),
        findsOneWidget,
      );
      expect(page(find.byType(TuiMachineCard)), findsNothing);

      await _tap(tester, empty('Terminal'));
      expect(rig.hostOpens, ['mine']);
      await _tap(tester, empty('Open folder'));
      expect(find.text('Name your workspace'), findsOneWidget);
      await rig.end(tester);
    });

    testWidgets(
      'a workspace with no project: the card\'s Open folder adds one, '
      'by the keyboard too',
      (tester) async {
        final bare = _workspace('shop', projects: const []);
        final rig = await _open(
          tester,
          before: (rig) => rig.box.agent.files['shop'] = bare,
        );
        await connect(rig, tester);

        expect(words('No projects yet'), findsOneWidget);
        await _enterOn(tester, empty('Open folder'));
        expect(find.byType(TextField), findsWidgets);
        await rig.end(tester);
      },
    );

    testWidgets('a machine with projects shows the cards, and so does Home '
        'with a bare machine picked', (tester) async {
      final rig = await _open(tester, prefs: _cached(), before: _shop);
      expect(words('No projects yet'), findsNothing);
      expect(page(find.byType(TuiMachineCard)), findsNWidgets(2));
      await rig.end(tester);

      final bare = await _open(tester);
      await connect(bare, tester);
      expect(words('No projects yet'), findsOneWidget);
      await _tap(tester, find.byTooltip('Go to Home'));
      expect(words('No projects yet'), findsNothing);
      expect(page(find.byType(TuiMachineCard)), findsNWidgets(2));
      await bare.end(tester);
    });

    testWidgets('a machine\'s card says what its sidebar row says, as it comes '
        'in', (tester) async {
      final gate = Completer<void>();
      final rig = await _open(
        tester,
        prefs: _cached(),
        before: (rig) {
          _shop(rig);
          rig.gate = gate;
        },
      );
      await connect(rig, tester);
      // Still on its way, with the projects an earlier run read.
      expect(words('Connecting…'), findsOneWidget);
      expect(words('7 agents · 1 needs you'), findsNothing);

      gate.complete();
      await _settle(tester);
      expect(words('7 agents · 1 needs you'), findsOneWidget);
      expect(words('Connecting…'), findsNothing);
      await rig.end(tester);
    });

    testWidgets('with nothing saved, the welcome\'s Open folder sets this '
        'machine up', (tester) async {
      final rig = await _open(
        tester,
        hosts: const [],
        atHome: true,
        local: true,
        before: (rig) => rig.boxes[localHostId] = _Box(),
      );

      expect(words('Open a folder'), findsOneWidget);
      await _tap(tester, empty('Open folder'));
      await _tap(tester, find.text('Set up'));
      expect(find.text('Name your workspace'), findsOneWidget);
      await _setup(tester, 'Shop', '/srv/shop');
      // Saved now: the cards, and the sidebar on this machine.
      expect(words('Open a folder'), findsNothing);
      expect(_at('This machine › Shop'), findsOneWidget);
      await rig.end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    // The page at the two widths a hidden sidebar leaves it, on a Mac: the
    // narrow window keeps its buttons over the strip, the wide one has none.
    // An overflow fails the test by itself.
    Future<void> fitsHidden(WidgetTester tester, String title) async {
      for (final size in const [Size(720, 450), Size(1200, 800)]) {
        tester.view.physicalSize = size;
        await _settle(tester);
        expect(find.byType(PlaceField), findsNothing);
        // The page's own colours: the on-colour set is the sidebar's alone.
        expect(
          find.ancestor(
            of: find.byType(HostsPage),
            matching: find.byType(TuiOnColour),
          ),
          findsNothing,
        );
        expect(
          tester.getTopLeft(_named('Show sidebar')).dx,
          size.width < 880 ? greaterThanOrEqualTo(78) : lessThan(78),
        );
        // Under the strip, so nothing of it is under those buttons.
        expect(
          tester.getTopLeft(find.byType(HostsPage)).dy,
          greaterThanOrEqualTo(40),
        );
        final said = tester.getRect(words(title));
        expect(said.left, greaterThanOrEqualTo(0));
        expect(said.right, lessThanOrEqualTo(size.width));
      }
    }

    void macButtons() {
      titleBar.value = (inset: 78, height: 28);
      addTearDown(() => titleBar.value = (inset: 0, height: 0));
    }

    testWidgets('with the sidebar hidden, the cards fit and clear the Mac\'s '
        'window buttons', (tester) async {
      macButtons();
      final rig = await _open(
        tester,
        prefs: {..._cached(), V2Shell.collapsedKey: true},
        atHome: true,
        local: true,
        before: _shop,
      );
      await fitsHidden(tester, 'Home');
      expect(page(find.byType(TuiMachineCard)), findsNWidgets(3));
      await rig.end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('with the sidebar hidden, the welcome fits and clears the '
        'Mac\'s window buttons', (tester) async {
      macButtons();
      final rig = await _open(
        tester,
        hosts: const [],
        prefs: {V2Shell.collapsedKey: true},
        atHome: true,
        local: true,
      );
      await fitsHidden(tester, 'Welcome to $appName');
      await rig.end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('with the sidebar hidden, No projects yet stays, fits and '
        'clears the Mac\'s window buttons', (tester) async {
      macButtons();
      final rig = await _open(tester);
      await connect(rig, tester);
      await _tap(tester, _named('Hide sidebar'));
      await fitsHidden(tester, 'No projects yet');
      await rig.end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });
}

/// A connection with a shell and nothing else; [hold] keeps it connecting.
class _Shell implements SessionTransport, TerminalSession {
  _Shell(this.hold, [this.asking]);

  /// Says what the host says before it is signed in to.
  final VoidCallback? asking;

  final Completer<void>? hold;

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
  }) async {
    asking?.call();
    await hold?.future;
    return this;
  }

  @override
  Stream<String> get output => const Stream.empty();

  @override
  Future<void> dispose() async {}

  /// send, resize and failure: nothing to do, nothing to say.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
