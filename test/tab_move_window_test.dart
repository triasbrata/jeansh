import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_install.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/draft_store.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent/sub_agent_view.dart';
import 'package:sshbox/src/ui/file_editor_page.dart'
    show FileEditorPage, unkeptFiles;
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';
import 'package:sshbox/src/windows/windows.dart';
import 'package:xterm2/xterm.dart';

import 'fake_agent_host.dart';
import 'fake_file_browser.dart';
import 'tui_finders.dart';

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String? value) async {}

  @override
  Future<void> purgeHost(String hostId) async {}
}

/// A shell that is up the moment it is asked for, and counts how often it
/// was connected and let go.
class _Shell implements SessionTransport, TerminalSession, FileBrowseCapable {
  _Shell([this.browser]);

  final FileBrowser Function()? browser;

  int disposed = 0;
  int connects = 0;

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
    connects++;
    return this;
  }

  @override
  final status = ValueNotifier(SessionStatus.connected);

  @override
  Stream<String> get output => const Stream.empty();

  @override
  String? get failure => null;

  @override
  void send(String data) {}

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}

  @override
  Future<void> dispose() async => disposed++;

  @override
  FileBrowser openFileBrowser() => browser?.call() ?? FakeFileBrowser();
}

/// A runner that opens windows, numbering them from 1.
class _Runner implements WindowBackend {
  final activated = <int>[];
  final closed = <int>[];
  final say = StreamController<WindowEvent>.broadcast();
  int _next = 1;

  @override
  Future<bool> get supported async => true;

  @override
  Future<int> get firstView async => 0;

  @override
  Stream<WindowEvent> get events => say.stream;

  @override
  Future<int?> open({WindowFrame? frame}) async => _next++;

  @override
  Future<void> close(int id) async => closed.add(id);

  @override
  Future<void> activate(int id) async => activated.add(id);

  @override
  Future<void> place(int id, WindowFrame frame) async {}

  @override
  Future<void> hide(int id) async {}
}

HostProfile _host(String id) =>
    HostProfile(id: id, label: id, host: '10.0.2.2', username: 'me');

AppWindow _make(String key, WindowFrame? frame) => AppWindow(
  id: -1,
  key: key,
  sessions: SessionManager(savedKey: key),
  frame: frame,
);

WindowSet _set(_Runner runner) => WindowSet(
  backend: runner,
  first: _make(SessionManager.defaultSavedKey, null),
  make: _make,
  restore: (window) => window.sessions.restoreTabs(
    hosts: [_host('one'), _host('two')],
    databases: [],
  ),
);

/// A shell open in [manager] on host [id], connected.
Future<(LiveSession, _Shell)> _open(SessionManager manager, String id) async {
  final shell = _Shell();
  final session = manager.open(_host(id), transport: (_, _) => shell);
  await session.connect(secrets: _NoSecrets());
  return (session, shell);
}

String _idOf(LiveSession s) => 'terminal:${s.id}:';

Future<String?> _pref(String key) async =>
    (await SharedPreferences.getInstance()).getString(key);

/// [_Shell] whose host has a jeansh-agent with one workspace: [FakeAgentHost]
/// answers what the agent view runs, and an attach just stays open. Every
/// window's connection is this one, so what it is asked is all in one place.
class _AgentShell extends _Shell implements ChannelCapable {
  final host = FakeAgentHost()
    ..files['shop'] = {
      'v': 2,
      'id': 'shop',
      'name': 'shop',
      'projects': [_apiProject()],
      'updated': 'u0',
      'by': 'x',
    };

  @override
  Future<CommandChannel> open(String command) async {
    final output = StreamController<Uint8List>();
    final answer = host.run(command);
    if (!command.contains(' attach ')) {
      unawaited(
        answer.then((out) {
          output.add(utf8.encode(out));
          return output.close();
        }),
      );
    }
    return (output: output.stream, write: (_) {}, close: () {});
  }

  /// The commands since [from] that have [verb] and name the tab [tab].
  Iterable<String> asked(String verb, String tab, {int from = 0}) => host
      .commands
      .skip(from)
      .where((c) => c.contains(' $verb ') && c.contains("--tab '$tab'"));
}

/// A project with the agents `one` and `two`.
Map<String, dynamic> _apiProject() => {
  'id': 'api',
  'name': 'api',
  'path': '/srv/api',
  'tabs': [
    {'id': 'one', 'name': 'one', 'session': 'a'},
    {'id': 'two', 'name': 'two', 'session': 'b'},
  ],
};

/// A second view, for the second window.
class _ExtraView extends TestFlutterView {
  _ExtraView(FlutterView view)
    : super(
        view: view,
        platformDispatcher: view.platformDispatcher as TestPlatformDispatcher,
        display: view.display as TestDisplay,
      );

  @override
  int get viewId => 1;

  @override
  void render(Scene scene, {Size? size}) {}

  @override
  void updateSemantics(SemanticsUpdate update) {}
}

class _BareNotifications extends FlutterLocalNotificationsPlatform {}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The whole app on a host in Agent mode, its workspace as last read, with
/// [runner] to open windows.
Future<_AgentShell> _startApp(WidgetTester tester, _Runner runner) async {
  const host = HostProfile(
    id: 'box',
    label: 'box',
    host: '127.0.0.1',
    port: 1,
    username: 'me',
    agentMode: true,
  );
  FlutterSecureStorage.setMockInitialValues({});
  final shell = _AgentShell();
  SharedPreferences.setMockInitialValues({
    'sshbox.telemetry.notice': true,
    'sshbox.hosts.v1': jsonEncode([host.toJson()]),
    HomeStore.key: jsonEncode({
      'picked': <String, String>{},
      'hosts': {
        host.id: {
          'ws': 'shop',
          'open': <String, String>{},
          'cache': [shell.host.files['shop']],
        },
      },
    }),
  });
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  FlutterLocalNotificationsPlatform.instance = _BareNotifications();
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('com.llfbandit.app_links/messages'),
    (_) async => null,
  );
  messenger.setMockStreamHandler(
    const EventChannel('com.llfbandit.app_links/events'),
    MockStreamHandler.inline(onListen: (_, _) {}),
  );
  final extra = _ExtraView(tester.view);
  await tester.pumpWidget(
    SshboxApp(
      windows: runner,
      multiWindow: true,
      transport: (_, _) => shell,
      viewOf: (id) => id == 0 ? tester.view : (id == 1 ? extra : null),
      agentEnsure: (_, _) async => const AgentInstall.installed(
        path: '/h/jeansh-agent',
        version: '1.0.1',
      ),
    ),
    wrapWithView: false,
  );
  await _settle(tester);
  // An agent's rows are drawn over the sidebar's own connection.
  final home = tester.widget<V2Shell>(find.byType(V2Shell)).home;
  unawaited(home.ensureConnected(tester.element(find.byType(V2Shell))));
  await _settle(tester);
  // On the machine, not on Home, which lists no agents.
  tester.widget<V2Shell>(find.byType(V2Shell)).controller!.showPlace();
  await _settle(tester);
  return shell;
}

/// Window [window]'s tabs, in the order the windows were opened.
SessionManager _tabsOf(WidgetTester tester, int window) => tester
    .widgetList<V2Shell>(find.byType(V2Shell, skipOffstage: false))
    .elementAt(window)
    .sessions;

List<String> _agents(SessionManager sessions) => [
  for (final tab in sessions.agentTabs) tab.agentTabId,
];

Finder _agentRowOf(String name) => find.byWidgetPredicate(
  (w) => w is SidebarRow && w.logName == 'Agent' && w.label == name,
);

Future<void> _openRow(WidgetTester tester, String name) async {
  await tester.tap(_agentRowOf(name));
  await _settle(tester);
}

/// The first window's strip: right-click the chip [name], then [entry].
Future<void> _chipMenu(WidgetTester tester, String name, String entry) async {
  await tester.tapAt(
    tester.getCenter(
      find.descendant(
        of: find.byType(TabStrip).first,
        matching: find.text(name),
      ),
    ),
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await _settle(tester);
  await tester.tap(find.text(entry));
  await _settle(tester);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('SessionManager', () {
    test('releases a session alive and another manager takes it in', () async {
      final from = SessionManager();
      final to = SessionManager(savedKey: 'sshbox.tabs.v1.w1');
      addTearDown(from.closeAll);
      addTearDown(to.closeAll);
      final (one, shell) = await _open(from, 'one');
      final (two, _) = await _open(from, 'two');

      expect(from.release(one.id), same(one));
      expect(from.sessions, [two]);
      to.adopt(one);
      expect(to.sessions, [one]);
      expect(to.active, same(one));
      expect(to.activeId, one.id);
      // Nothing was closed, disconnected or made again.
      expect(shell.disposed, 0);
      expect(shell.connects, 1);
      expect(one.isConnected, isTrue);
      expect(from.release(one.id), isNull, reason: 'it is no longer here');
    });

    test('the tab left lands on the one shown before it, else Home', () async {
      final m = SessionManager();
      addTearDown(m.closeAll);
      final (a, _) = await _open(m, 'a');
      final (b, _) = await _open(m, 'b');
      final (c, _) = await _open(m, 'c');
      m
        ..select(a.id)
        ..select(c.id);
      // b sits beside c, but a was the one shown before.
      m.release(c.id);
      expect(m.activeId, a.id);
      m.select(b.id);
      m.release(b.id);
      expect(m.activeId, a.id);
      // The only tab: the window stays, on its host list.
      m.release(a.id);
      expect(m.activeId, isNull);
      expect(m.sessions, isEmpty);
    });

    test('a tab that is not showing leaves the showing one alone', () async {
      final m = SessionManager();
      addTearDown(m.closeAll);
      final (a, _) = await _open(m, 'a');
      final (b, _) = await _open(m, 'b');
      m.select(b.id);
      m.release(a.id);
      expect(m.activeId, b.id);
    });

    test('a moved session reports to the window that has it', () async {
      final from = SessionManager();
      var refused = 0;
      final to = SessionManager(onOpenRefused: () => refused++);
      addTearDown(from.closeAll);
      addTearDown(to.closeAll);
      final (one, _) = await _open(from, 'one');
      to.adopt(from.release(one.id)!);
      one.onOpenRefused!();
      expect(refused, 1);
      // A file `jeansh` opens goes to the tab list it is in now.
      one.onOpenPath!('/etc/a.c');
      expect(one.openFiles, ['/etc/a.c']);
      expect(from.sessions, isEmpty);
    });
  });

  group('a database tab', () {
    const db = DbConnection(
      id: 'db1',
      kind: DbKind.postgres,
      hostId: 'one',
      name: 'orders',
      port: 5432,
    );

    test(
      'moves to another window, and meets its own twin as one tab',
      () async {
        final set = _set(_Runner());
        await set.start();
        final first = set.windows.single;
        final second = (await set.openNew())!;
        first.sessions.openDb(db, 'orders');
        second.sessions.openDb(db, 'orders');
        final mine = first.sessions.dbTabs.single;
        await set.moveTabs(
          first,
          TabMove(
            databases: [mine],
            show: (
              id: null,
              kind: TabKind.terminal,
              path: null,
              web: null,
              db: mine,
            ),
          ),
          to: second,
        );
        expect(first.sessions.dbTabs, isEmpty);
        expect(
          second.sessions.dbTabs,
          hasLength(1),
          reason: 'one tab, not two',
        );
        expect(second.sessions.activeDb, same(second.sessions.dbTabs.single));
        expect(first.sessions.activeId, isNull);
      },
    );

    test('is what its window is called while it shows', () async {
      final m = SessionManager();
      addTearDown(m.closeAll);
      expect(activeTabName(m), 'Home');
      m.openDb(db, 'orders');
      expect(activeTabName(m), 'orders');
      final (one, _) = await _open(m, 'one');
      expect(activeTabName(m), one.title);
      m.showTransfers(select: true);
      expect(activeTabName(m), 'Transfers');
    });
  });

  test('a forward is kept for a session of the window it is in', () async {
    final from = SessionManager();
    final to = SessionManager();
    addTearDown(from.closeAll);
    addTearDown(to.closeAll);
    final (one, _) = await _open(from, 'one');
    final before = one.forwarder.forwardedElsewhere;
    to.adopt(from.release(one.id)!);
    expect(one.forwarder.forwardedElsewhere, isNot(same(before)));
    expect(one.forwarder.forwardedElsewhere!(8080), isFalse);
    to.beginSaving();
    to.beginSaving();
  });

  group('windowNames', () {
    test('keeps a name no other shares, and numbers those that are shared', () {
      expect(windowNames(['Home', 'box', 'box', 'Home', 'x']), [
        'Home (1)',
        'box (1)',
        'box (2)',
        'Home (2)',
        'x',
      ]);
      expect(windowNames([]), isEmpty);
    });
  });

  group('WindowSet.moveTabs', () {
    test('to a new window: the live session, shown, in front', () async {
      final runner = _Runner();
      final set = _set(runner);
      await set.start();
      final first = set.windows.single;
      final (one, shell) = await _open(first.sessions, 'one');
      final (two, _) = await _open(first.sessions, 'two');

      final target = await set.moveTabs(
        first,
        TabMove(
          sessionIds: [one.id],
          show: (
            id: one.id,
            kind: TabKind.terminal,
            path: null,
            web: null,
            db: null,
          ),
        ),
      );
      expect(target, isNotNull);
      expect(set.windows, hasLength(2));
      expect(target!.sessions.sessions.single, same(one));
      expect(target.sessions.activeId, one.id);
      expect(first.sessions.sessions, [two]);
      expect(first.sessions.activeId, two.id);
      expect(set.focused, same(target));
      expect(runner.activated, [target.id]);
      expect(shell.disposed, 0);
      expect(shell.connects, 1);
    });

    test('to a window that is open: at the end of its strip', () async {
      final set = _set(_Runner());
      await set.start();
      final first = set.windows.single;
      final second = (await set.openNew())!;
      final (one, _) = await _open(first.sessions, 'one');
      final (two, _) = await _open(second.sessions, 'two');

      await set.moveTabs(first, TabMove(sessionIds: [one.id]), to: second);
      expect(second.sessions.sessions, [two, one]);
      expect(second.sessions.activeId, one.id);
      expect(first.sessions.sessions, isEmpty);
      // The window it left stays, on its host list.
      expect(set.windows, hasLength(2));
      expect(first.sessions.activeId, isNull);
      expect(set.focused, same(second));
    });

    test('moves nothing for a window not in the set, or to itself', () async {
      final set = _set(_Runner());
      await set.start();
      final first = set.windows.single;
      final stranger = _make('sshbox.tabs.v1.w9', null)..id = 7;
      final (one, _) = await _open(first.sessions, 'one');
      final move = TabMove(sessionIds: [one.id]);
      expect(await set.moveTabs(first, move, to: first), isNull);
      expect(await set.moveTabs(first, move, to: stranger), isNull);
      expect(await set.moveTabs(stranger, move), isNull);
      expect(first.sessions.sessions, [one]);
      expect(set.windows, hasLength(1));
    });

    test('with a runner that opens no window there is nowhere to go', () async {
      final set = WindowSet(
        backend: const SingleWindow(),
        first: _make(SessionManager.defaultSavedKey, null),
        make: _make,
        restore: (_) async {},
      );
      await set.start();
      final first = set.windows.single;
      final (one, _) = await _open(first.sessions, 'one');
      expect(await set.moveTabs(first, TabMove(sessionIds: [one.id])), isNull);
      expect(first.sessions.sessions, [one]);
    });

    test('a group moves as one, with its layout', () async {
      final set = _set(_Runner());
      await set.start();
      final first = set.windows.single;
      final (a, _) = await _open(first.sessions, 'a');
      final (b, _) = await _open(first.sessions, 'b');
      final (c, _) = await _open(first.sessions, 'c');
      first.groups
        ..join(_idOf(b), _idOf(a))
        ..join(_idOf(c), _idOf(a));
      final group = first.groups.of(_idOf(a))!
        ..stacked = true
        ..weights[_idOf(b)] = 2;

      final target = (await set.moveTabs(
        first,
        TabMove(
          sessionIds: [a.id, b.id, c.id],
          groups: [
            group.copyOnly({_idOf(a), _idOf(b), _idOf(c)}),
          ],
        ),
      ))!;
      final moved = target.groups.of(_idOf(a))!;
      expect(moved.ids, [_idOf(a), _idOf(b), _idOf(c)]);
      expect(moved.stacked, isTrue);
      expect(moved.weightOf(_idOf(b)), 2);
      expect(moved, isNot(same(group)), reason: 'the view keeps its own key');
      expect(first.groups.of(_idOf(a)), isNull);
      expect(first.sessions.sessions, isEmpty);
    });

    test('a copy of a group keeps only the tabs it is told to', () {
      final set = _set(_Runner());
      final window = set.windows.single;
      window.groups
        ..join('b', 'a')
        ..join('c', 'a');
      final group = window.groups.of('a')!
        ..noteFocus('b')
        ..noteFocus('c')
        ..weights['a'] = 3;
      final copy = group.copyOnly({'a', 'b'});
      expect(copy.ids, ['a', 'b']);
      expect(copy.weights, {'a': 3});
      expect(copy.focused, isNull, reason: 'c did not come');
      expect(copy.recent, ['b']);
      // Fewer than two is no group.
      final lone = _make('sshbox.tabs.v1.w1', null).groups;
      lone.adopt(group.copyOnly({'a'}));
      expect(lone.of('a'), isNull);
    });

    test('tabs are saved in the window that holds them', () async {
      final set = _set(_Runner());
      await set.start();
      final first = set.windows.single;
      final (one, _) = await _open(first.sessions, 'one');
      await _open(first.sessions, 'two');
      final target = (await set.moveTabs(
        first,
        TabMove(sessionIds: [one.id]),
      ))!;
      await pumpEventQueue();
      final registry = jsonDecode((await _pref(WindowRegistry.prefsKey))!);
      expect(
        [for (final w in registry['windows']) w['key']],
        [first.key, target.key],
      );
      expect(await _pref(target.key), contains('"one"'));
      expect(await _pref(first.key), isNot(contains('"one"')));
      expect(await _pref(first.key), contains('"two"'));
    });
  });

  group('the strip', () {
    Future<(WindowSet, AppWindow, AppWindow)> twoWindows(
      WidgetTester tester,
    ) async {
      late WindowSet set;
      late AppWindow first;
      late AppWindow second;
      await tester.runAsync(() async {
        set = _set(_Runner());
        await set.start();
        first = set.windows.single;
        second = (await set.openNew())!;
      });
      return (set, first, second);
    }

    Widget shellOf(
      WindowSet set,
      AppWindow window, {
      Widget Function(HostProfile host)? agentCard,
    }) => MaterialApp(
      home: TabsShell(
        agentCard: agentCard,
        repository: HostRepository(_NoSecrets()),
        secrets: _NoSecrets(),
        sessions: window.sessions,
        groups: window.groups,
        onOpenHost: (_) async {},
        moveTargets: () => [
          for (final other in set.windows)
            if (!identical(other, window))
              (window: other, name: activeTabName(other.sessions)),
        ],
        onMove: (move, to) async {
          await set.moveTabs(window, move, to: to?.window);
        },
      ),
    );

    Future<void> closeAll(WidgetTester tester, WindowSet set) =>
        tester.runAsync(() async {
          for (final w in set.windows) {
            await w.sessions.closeAll();
          }
        });

    testWidgets('a lone window offers only a new window', (tester) async {
      late WindowSet set;
      await tester.runAsync(() async {
        set = _set(_Runner());
        await set.start();
        await _open(set.windows.single.sessions, 'one');
      });
      await tester.pumpWidget(shellOf(set, set.windows.single));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('one'));
      await tester.pumpAndSettle();
      expect(find.text('Move to new window'), findsOneWidget);
      expect(find.text('Move to window…'), findsNothing);
      await closeAll(tester, set);
    });

    testWidgets('a files-only connection moves with its file', (tester) async {
      late WindowSet set;
      late LiveSession one;
      await tester.runAsync(() async {
        set = _set(_Runner());
        await set.start();
        final sessions = set.windows.single.sessions;
        one = sessions.create(
          _host('one'),
          transport: (_, _) => _Shell(),
          filesOnly: true,
        );
        await one.connect(secrets: _NoSecrets());
        sessions
          ..add(one)
          ..openFile(one.id, '/home/me/notes.txt');
      });
      final first = set.windows.single;
      await tester.pumpWidget(shellOf(set, first));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.longPress(find.textContaining('notes.txt').first);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(find.text('Move to new window'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(first.sessions.sessions, isEmpty);
      expect(set.windows.last.sessions.sessions, [one]);
      await closeAll(tester, set);
    });

    testWidgets('no entry where tabs cannot move', (tester) async {
      final manager = SessionManager();
      await tester.runAsync(() => _open(manager, 'one'));
      await tester.pumpWidget(
        MaterialApp(
          home: TabsShell(
            repository: HostRepository(_NoSecrets()),
            secrets: _NoSecrets(),
            sessions: manager,
            onOpenHost: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.longPress(find.text('one'));
      await tester.pumpAndSettle();
      expect(find.text('Duplicate session'), findsOneWidget);
      expect(find.textContaining('Move to'), findsNothing);
      await tester.runAsync(manager.closeAll);
    });

    testWidgets('picks a window, and the shell arrives live in it', (
      tester,
    ) async {
      final (set, first, second) = await twoWindows(tester);
      late LiveSession one;
      late _Shell shell;
      await tester.runAsync(() async {
        (one, shell) = await _open(first.sessions, 'one');
        await _open(first.sessions, 'two');
        await _open(second.sessions, 'three');
      });
      await tester.pumpWidget(
        Row(
          textDirection: TextDirection.ltr,
          children: [
            Expanded(child: shellOf(set, first)),
            Expanded(child: shellOf(set, second)),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final terminal = one.terminal;
      Iterable<TerminalView> views() => tester
          .widgetList<TerminalView>(find.byType(TerminalView))
          .where((v) => v.terminal == terminal);

      // The tab's name, then its machine's tag.
      await tester.longPress(find.text('one').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move to window…'));
      await tester.pumpAndSettle();
      // The other window, named by what it shows; and a new one.
      expect(find.text('three'), findsWidgets);
      expect(find.text('New window'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(TuiDialog),
          matching: find.text('three'),
        ),
      );
      await tester.pumpAndSettle();

      expect(second.sessions.sessions.map((s) => s.id), contains(one.id));
      expect(first.sessions.sessions.map((s) => s.id), isNot(contains(one.id)));
      expect(second.sessions.activeId, one.id);
      expect(set.focused, same(second));
      expect(shell.disposed, 0);
      expect(shell.connects, 1);
      expect(one.isConnected, isTrue);
      // The same terminal, scrollback and all, now drawn in the other window.
      expect(identical(one.terminal, terminal), isTrue);
      expect(views(), hasLength(1));
      await closeAll(tester, set);
    });

    testWidgets('a new window from the list, and the source stays', (
      tester,
    ) async {
      final (set, first, second) = await twoWindows(tester);
      late LiveSession one;
      await tester.runAsync(() async {
        (one, _) = await _open(first.sessions, 'one');
      });
      await tester.pumpWidget(shellOf(set, first));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('one'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move to window…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New window'));
      await tester.pumpAndSettle();
      expect(set.windows, hasLength(3));
      expect(set.windows.last.sessions.sessions, [one]);
      expect(first.sessions.sessions, isEmpty);
      expect(set.windows.contains(first), isTrue, reason: 'does not close');
      expect(second.sessions.sessions, isEmpty);
      await closeAll(tester, set);
    });

    testWidgets('a tab of a group takes the whole group along', (tester) async {
      final (set, first, second) = await twoWindows(tester);
      late LiveSession a;
      late LiveSession b;
      await tester.runAsync(() async {
        (a, _) = await _open(first.sessions, 'aaa');
        (b, _) = await _open(first.sessions, 'bbb');
        await _open(first.sessions, 'ccc');
      });
      first.groups.join(_idOf(b), _idOf(a));
      await tester.pumpWidget(shellOf(set, first));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('bbb').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move to window…'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(TuiDialog),
          matching: find.text('Home'),
        ),
      );
      await tester.pumpAndSettle();
      expect(second.sessions.sessions.map((s) => s.id), [a.id, b.id]);
      expect(second.sessions.activeId, b.id);
      expect(second.groups.of(_idOf(a))!.ids, [_idOf(a), _idOf(b)]);
      expect(first.groups.of(_idOf(a)), isNull);
      expect(first.sessions.sessions, hasLength(1));
      await closeAll(tester, set);
    });

    group('moving a tab keeps or asks about an edit no draft keeps', () {
      setUp(() => DraftStore.shared = DraftStore(InMemorySecretStore()));

      const path = '/home/me/notes.txt';
      const asRead = 'first line\nsecond line\n';
      // Past what a draft holds.
      final big = 'x' * (256 * 1024 + 1);
      final linux = TargetPlatformVariant.only(TargetPlatform.linux);

      CodeLineEditingController editor(WidgetTester tester) =>
          tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!;

      Future<void> type(WidgetTester tester, String text) async {
        editor(tester).text = text;
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      }

      Widget both(WidgetTester tester, List<Widget> shells) {
        tester.view.physicalSize = const Size(1600, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        return Row(
          textDirection: TextDirection.ltr,
          children: [for (final shell in shells) Expanded(child: shell)],
        );
      }

      /// The long press menu of the chip saying [chip], then [to] in the
      /// list of windows.
      Future<void> move(WidgetTester tester, Finder chip, String to) async {
        await tester.longPress(chip.first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Move to window…'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: find.byType(TuiDialog), matching: find.text(to)),
        );
        await tester.pumpAndSettle();
      }

      final chip = find.textContaining('notes.txt');

      /// Two windows, the first with the file open on the host `one` and the
      /// second with a shell on `three`, both on screen.
      Future<(WindowSet, AppWindow, AppWindow, LiveSession)> opened(
        WidgetTester tester, {
        FileBrowser Function()? browser,
      }) async {
        final (set, first, second) = await twoWindows(tester);
        late LiveSession one;
        await tester.runAsync(() async {
          final shell = _Shell(browser);
          one = first.sessions.open(_host('one'), transport: (_, _) => shell);
          await one.connect(secrets: _NoSecrets());
          first.sessions.openFile(one.id, path);
          await _open(second.sessions, 'three');
        });
        await tester.pumpWidget(
          both(tester, [shellOf(set, first), shellOf(set, second)]),
        );
        await tester.pumpAndSettle();
        return (set, first, second, one);
      }

      testWidgets('it goes along, to a window already up or one to come', (
        tester,
      ) async {
        final (set, first, second, one) = await opened(tester);
        await type(tester, big);

        await move(tester, chip, 'three');
        expect(find.text('Discard changes?'), findsNothing);
        expect(second.sessions.sessions, contains(one));
        expect(editor(tester).text, big);
        expect(unkeptFiles(), ['notes.txt']);
        editor(tester).undo();
        expect(editor(tester).text, asRead, reason: 'the file as read');
        editor(tester).redo();

        // A window whose view is not up yet has no editor to hold it.
        await move(tester, chip, 'New window');
        final third = set.windows.last;
        expect(third.sessions.sessions, [one]);
        expect(find.byType(CodeEditor), findsNothing);
        expect(unkeptFiles(), ['notes.txt'], reason: 'a quit still asks');

        await tester.pumpWidget(both(tester, [shellOf(set, third)]));
        await tester.pumpAndSettle();
        expect(editor(tester).text, big);
        expect(unkeptFiles(), ['notes.txt']);
        await closeAll(tester, set);
      }, variant: linux);

      testWidgets('an older draft still waiting goes along with it', (
        tester,
      ) async {
        const Draft older = (text: 'older', modified: null, size: null);
        await DraftStore.shared.write('one:$path', older);
        final (set, _, _, _) = await opened(tester);
        await type(tester, 'newer');

        await move(tester, chip, 'three');
        expect(editor(tester).text, 'newer');
        await tester.pump(const Duration(seconds: 3));
        expect(find.textContaining('from last time'), findsOneWidget);
        expect((await DraftStore.shared.read('one:$path'))?.text, 'older');
        await closeAll(tester, set);
      }, variant: linux);

      testWidgets('one opened with sudo goes along, and into no draft', (
        tester,
      ) async {
        final (set, _, _, _) = await opened(
          tester,
          browser: () => SudoFakeFileBrowser()
            ..sudoPassword = null
            ..failReadWith = const FileBrowserException(
              'Could not open: permission denied.',
              fault: FileBrowserFault.permissionDenied,
            ),
        );
        await tester.tap(find.text('Open with sudo'));
        await tester.pumpAndSettle();
        await type(tester, 'root edit');

        await move(tester, chip, 'three');
        expect(editor(tester).text, 'root edit');
        expect(unkeptFiles(), ['notes.txt']);
        await tester.pump(const Duration(seconds: 3));
        expect(await DraftStore.shared.read('one:$path'), isNull);
        await closeAll(tester, set);
      }, variant: linux);

      testWidgets('asks where the connection is down', (tester) async {
        final (set, first, second, one) = await opened(tester);
        await type(tester, big);
        await tester.runAsync(one.disconnect);
        await tester.pumpAndSettle();

        await move(tester, chip, 'three');
        expect(find.textContaining('notes.txt have not been'), findsOneWidget);
        await tester.tap(findTuiButton('Keep editing'));
        await tester.pumpAndSettle();
        expect(first.sessions.sessions, [one]);
        expect(editor(tester).text, big);

        await move(tester, chip, 'three');
        await tester.tap(findTuiButton('Discard'));
        await tester.pumpAndSettle();
        expect(second.sessions.sessions, contains(one));
        expect(unkeptFiles(), isEmpty);
        await closeAll(tester, set);
      }, variant: linux);

      testWidgets("asks where an agent view's edit would go with its tab", (
        tester,
      ) async {
        final (set, first, second) = await twoWindows(tester);
        late LiveSession one;
        await tester.runAsync(() async {
          (one, _) = await _open(first.sessions, 'one');
        });
        await tester.pumpWidget(
          shellOf(
            set,
            first,
            agentCard: (host) => FileEditorPage(
              browser: FakeFileBrowser(),
              path: path,
              draftKey: '${host.id}:$path',
              onClose: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        first.sessions.openAgent(
          one.host,
          workspaceId: 'shop',
          agentTabId: 'a',
          title: 'helper',
        );
        await tester.pumpAndSettle();
        await type(tester, big);

        await move(tester, find.text('helper'), 'Home');
        expect(find.textContaining('notes.txt have not been'), findsOneWidget);
        await tester.tap(findTuiButton('Keep editing'));
        await tester.pumpAndSettle();
        expect(first.sessions.agentTabs, hasLength(1));
        expect(second.sessions.agentTabs, isEmpty);

        await move(tester, find.text('helper'), 'Home');
        await tester.tap(findTuiButton('Discard'));
        await tester.pumpAndSettle();
        expect(first.sessions.agentTabs, isEmpty);
        expect(second.sessions.agentTabs, hasLength(1));
        await closeAll(tester, set);
      }, variant: linux);
    });
  });

  group('an agent tab', () {
    final linux = TargetPlatformVariant.only(TargetPlatform.linux);

    testWidgets('an agent tab moves to a new window without restarting', (
      tester,
    ) async {
      final runner = _Runner();
      final shell = await _startApp(tester, runner);
      await _openRow(tester, 'two');
      await _openRow(tester, 'one');
      // It has stopped on the host since: only a start would bring it back.
      shell.host.states.remove('shop/one');
      final ran = shell.host.commands.length;

      await _chipMenu(tester, 'one', 'Move to new window');
      runner.say.add(const WindowOpened(1, 1));
      await _settle(tester);

      final moved = _tabsOf(tester, 1);
      expect(_agents(moved), ['one']);
      expect(moved.activeAgent?.agentTabId, 'one');
      expect(runner.activated, [1]);
      // The same view, on its own connection, and the agent left as it was.
      expect(shell.asked('start', 'one', from: ran), isEmpty);
      expect(shell.asked('stop', 'one', from: ran), isEmpty);
      expect(
        find.byType(AgentWorkspaceView, skipOffstage: false),
        findsNWidgets(2),
      );
      // Negative: nothing was typed into anything on the way.
      expect(shell.asked('attach', 'one', from: ran), isEmpty);
    }, variant: linux);

    testWidgets('its siblings stay', (tester) async {
      final runner = _Runner();
      final shell = await _startApp(tester, runner);
      await _openRow(tester, 'two');
      await _openRow(tester, 'one');
      final view = tester.state(find.byType(AgentWorkspaceView));

      await _chipMenu(tester, 'one', 'Move to new window');
      runner.say.add(const WindowOpened(1, 1));
      await _settle(tester);

      // The first window keeps the other agent, in the view it had.
      final first = _tabsOf(tester, 0);
      expect(_agents(first), ['two']);
      expect(first.activeAgent?.agentTabId, 'two');
      expect(tester.state(find.byType(AgentWorkspaceView).first), same(view));
      // A running agent is attached to from the window it went to, and the
      // one that stayed is not attached to a second time.
      expect(shell.asked('attach', 'one'), hasLength(2));
      expect(shell.asked('attach', 'two'), hasLength(1));
      expect(shell.host.commands.where((c) => c.contains(' stop ')), isEmpty);

      // The last one to the window that is open now: the first window stays,
      // on its host list, and the one taking it starts nothing either.
      shell.host.states.remove('shop/two');
      final ran = shell.host.commands.length;
      await _chipMenu(tester, 'two', 'Move to window…');
      await tester.tap(
        find.descendant(of: find.byType(TuiDialog), matching: find.text('one')),
      );
      await _settle(tester);

      expect(first.agentTabs, isEmpty);
      expect(first.activeAgent, isNull);
      expect(first.activeId, isNull);
      expect(runner.closed, isEmpty);
      final second = _tabsOf(tester, 1);
      expect(_agents(second), ['one', 'two']);
      expect(second.activeAgent?.agentTabId, 'two');
      expect(shell.asked('start', 'two', from: ran), isEmpty);
    }, variant: linux);

    testWidgets("a sub-agent shown goes with its agent's tab, and one whose "
        'agent has stopped says so, with ways back that start nothing', (
      tester,
    ) async {
      final runner = _Runner();
      final shell = await _startApp(tester, runner);
      await _openRow(tester, 'two');
      await _openRow(tester, 'one');
      final first = _tabsOf(tester, 0);
      final mine = first.activeAgent!;
      first.openAgent(
        mine.host,
        workspaceId: mine.workspaceId,
        agentTabId: mine.agentTabId,
        title: mine.title,
        chain: ['s1'],
      );
      await _settle(tester);
      expect(find.byType(SubAgentTabView), findsOneWidget);
      // It has stopped on the host since: only a start would bring it back.
      shell.host.states.remove('shop/one');
      final ran = shell.host.commands.length;
      int starts() => shell.asked('start', 'one', from: ran).length;

      await _chipMenu(tester, 'one', 'Move to new window');
      runner.say.add(const WindowOpened(1, 1));
      await _settle(tester);

      expect(_agents(first), ['two']);
      final moved = _tabsOf(tester, 1);
      expect(moved.agentTabs, [mine]);
      expect(mine.chain, ['s1']);
      expect(moved.activeAgent, same(mine));

      // The second window: what it shows.
      Finder there(Finder what) => find.descendant(
        of: find.byType(V2Shell, skipOffstage: false).at(1),
        matching: what,
      );
      final back = there(find.byKey(const ValueKey('sub-crumb-agent')));
      final stopped = there(find.text('This agent is not running.'));
      expect(back, findsOneWidget);
      expect(stopped, findsOneWidget);
      expect(
        there(find.text('Start it to go on with the conversation.')),
        findsOneWidget,
      );
      expect(
        there(find.text('Opening it from a search does not start it.')),
        findsNothing,
      );
      expect(there(findTuiButton('Start one')), findsOneWidget);
      expect(starts(), 0);

      Future<void> subAgain() async {
        moved.openAgent(
          mine.host,
          workspaceId: mine.workspaceId,
          agentTabId: mine.agentTabId,
          title: mine.title,
          chain: ['s1'],
        );
        await _settle(tester);
        expect(back, findsOneWidget);
      }

      // Every way back shows the same words for the conversation, and no one
      // of them starts the agent.
      final ways = <String, Future<void> Function()>{
        'the button': () async {
          tester.widget<TuiButton>(back).onPressed!();
        },
        'the close shortcut': () => moved.closeSmallest!(),
        "the agent's chip": () async {
          final chip = there(
            find.descendant(
              of: find.byType(TabStrip),
              matching: find.text('one'),
            ),
          );
          await tester.tap(chip);
        },
        "the agent's row": () async {
          await tester.tap(there(_agentRowOf('one')));
        },
      };
      for (final MapEntry(key: name, value: way) in ways.entries) {
        await way();
        await _settle(tester);
        expect(mine.showsSubAgent, isFalse, reason: name);
        expect(moved.agentTabs, [mine], reason: name);
        expect(back, findsNothing, reason: name);
        expect(stopped, findsOneWidget, reason: name);
        expect(starts(), 0, reason: name);
        await subAgain();
      }

      // A start from here that the host refuses is said in the sub-agent's
      // place too, with Retry, which starts it again.
      shell.host.failNextStart = 'start: no room left';
      tester.widget<TuiButton>(there(findTuiButton('Start one'))).onPressed!();
      await _settle(tester);
      expect(starts(), 1);
      expect(back, findsOneWidget);
      expect(there(find.byKey(const ValueKey('start-error'))), findsOneWidget);
      expect(there(find.text('start: no room left')), findsOneWidget);

      // A start that finds no claude: the card that installs it stands there
      // too, and typing the installer goes to the conversation's terminal.
      // Kept failing: the view asks again by itself on what the host says.
      shell.host.failStarts = 'Claude Code is not installed on this host';
      tester.widget<TuiButton>(there(findTuiButton('Retry'))).onPressed!();
      await _settle(tester);
      expect(starts(), greaterThan(1));
      expect(back, findsOneWidget);
      expect(there(find.byKey(const ValueKey('install-card'))), findsOneWidget);
      tester
          .widget<TuiButton>(there(findTuiButton('Install Claude Code')))
          .onPressed!();
      await _settle(tester);
      await tester.tap(findTuiButton('Install'));
      await _settle(tester);
      expect(mine.showsSubAgent, isFalse);
      await subAgain();

      shell.host.failStarts = null;
      final tried = starts();
      tester.widget<TuiButton>(there(findTuiButton('Retry'))).onPressed!();
      await _settle(tester);
      expect(starts(), greaterThan(tried));
      expect(there(find.byKey(const ValueKey('start-error'))), findsNothing);
      // Started, its conversation is read and the sub-agent shown over it.
      expect(there(find.byType(SubAgentTabView)), findsOneWidget);
    }, variant: linux);

    testWidgets('with a sub-agent showing, opening another stopped agent '
        'from search starts nothing', (tester) async {
      final runner = _Runner();
      final shell = await _startApp(tester, runner);
      shell.host.files['shop']!['projects'] = [
        _apiProject(),
        {
          'id': 'web',
          'name': 'web',
          'path': '/srv/web',
          'tabs': [
            {'id': 'web-first', 'name': 'web-first', 'session': 'wf'},
            {'id': 'web-two', 'name': 'web-two', 'session': 'wt'},
          ],
        },
      ];
      await _openRow(tester, 'one');
      final tabs = _tabsOf(tester, 0);
      final mine = tabs.activeAgent!;
      shell.host.states.remove('shop/two');
      shell.host.states.remove('shop/web-first');
      shell.host.states.remove('shop/web-two');

      Future<void> showSub() async {
        tabs.openAgent(
          mine.host,
          workspaceId: mine.workspaceId,
          agentTabId: mine.agentTabId,
          title: mine.title,
          chain: ['s1'],
        );
        await _settle(tester);
        expect(find.byType(SubAgentTabView), findsOneWidget);
      }

      // Same project: picking stopped agent `two` while `one`'s sub-agent shows
      // leaves every agent stopped.
      await showSub();
      final beforeSame = shell.host.commands.length;
      final view = tester.state(find.byType(AgentWorkspaceView));
      (view as dynamic).openAgent('shop', 'two', 'u-1');
      await _settle(tester);
      expect(
        shell.host.commands
            .skip(beforeSame)
            .where((c) => c.contains(' start ')),
        isEmpty,
      );
      expect(find.text('This agent is not running.'), findsOneWidget);
      expect(
        find.text('Start it to go on with the conversation.'),
        findsOneWidget,
      );
      expect(findTuiButton('Start two'), findsOneWidget);
      expect(find.byType(SubAgentTabView), findsNothing);

      // Different project with a stopped first tab (`web-first`) ahead of the
      // hit (`web-two`): neither starts.
      await showSub();
      final beforeOther = shell.host.commands.length;
      (view as dynamic).openAgent('shop', 'web-two', 'u-2');
      await _settle(tester);
      expect(
        shell.host.commands
            .skip(beforeOther)
            .where((c) => c.contains(' start ')),
        isEmpty,
      );
      expect(find.text('This agent is not running.'), findsOneWidget);
      expect(
        find.text('Start it to go on with the conversation.'),
        findsOneWidget,
      );
      expect(findTuiButton('Start web-two'), findsOneWidget);
      expect(find.byType(SubAgentTabView), findsNothing);
    }, variant: linux);

    test('one the other window has already is one tab there', () async {
      final set = _set(_Runner());
      await set.start();
      final first = set.windows.single;
      final second = (await set.openNew())!;
      OpenAgentTab open(SessionManager sessions) => sessions.openAgent(
        _host('one'),
        workspaceId: 'shop',
        agentTabId: 'one',
        title: 'one',
      );
      final mine = open(first.sessions);
      final theirs = open(second.sessions);
      second.sessions.select(null);

      await set.moveTabs(first, TabMove(agents: [mine]), to: second);

      expect(first.sessions.agentTabs, isEmpty);
      expect(second.sessions.agentTabs, [theirs]);
      expect(second.sessions.activeAgent, same(theirs));
      // It was there all along: picking it starts it, as a tap does.
      expect(theirs.takeArrived(), isFalse);
    });

    test('moved onto a window that has the agent, what was moved is what '
        'shows', () async {
      final set = _set(_Runner());
      await set.start();
      final first = set.windows.single;
      final second = (await set.openNew())!;
      OpenAgentTab open(SessionManager sessions, List<String> chain) =>
          sessions.openAgent(
            _host('one'),
            workspaceId: 'shop',
            agentTabId: 'one',
            title: 'one',
            chain: chain,
          );
      var told = 0;
      for (final (moved, there) in [
        // A sub-agent onto the conversation, and the conversation onto one.
        (['s1'], <String>[]),
        (<String>[], ['s2']),
        (['s1'], ['s2']),
      ]) {
        final mine = open(first.sessions, moved);
        final theirs = open(second.sessions, there);
        void count() => told++;
        second.sessions.addListener(count);
        told = 0;

        await set.moveTabs(first, TabMove(agents: [mine]), to: second);

        expect(second.sessions.agentTabs, [theirs]);
        expect(theirs.chain, moved);
        // Also where its tab was the one showing already.
        expect(told, greaterThan(0));
        second.sessions.removeListener(count);
        second.sessions.closeAgent(theirs);
      }
    });

    testWidgets('Open in new window, on an agent with no tab, gives a window '
        "like any other, with the agent's tab in it", (tester) async {
      final runner = _Runner();
      await _startApp(tester, runner);
      await tester.tapAt(
        tester.getCenter(_agentRowOf('one')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await tester.tap(find.text('Open in new window'));
      await _settle(tester);
      runner.say.add(const WindowOpened(1, 1));
      await _settle(tester);

      expect(find.byType(V2Shell, skipOffstage: false), findsNWidgets(2));
      expect(_agents(_tabsOf(tester, 1)), ['one']);
      expect(_tabsOf(tester, 1).activeAgent?.agentTabId, 'one');
      // No tab of it was opened in the first.
      expect(_tabsOf(tester, 0).agentTabs, isEmpty);
    }, variant: linux);

    testWidgets("an open agent tab's chip offers Move to new window and no "
        'second way to a window', (tester) async {
      final runner = _Runner();
      await _startApp(tester, runner);
      await _openRow(tester, 'one');
      final id = 'agent:${_tabsOf(tester, 0).agentTabs.single.id}';
      final entries = [
        for (final e
            in tester
                .widget<TabsShell>(find.byType(TabsShell))
                .controller!
                .menuOf(id))
          e.$1,
      ];
      expect(entries, contains('Move to new window'));
      expect(entries, isNot(contains('Open in new window')));
    }, variant: linux);
  });
}
