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
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_install.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/termul/tui_dialog.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';
import 'package:sshbox/src/windows/windows.dart';
import 'package:xterm2/xterm.dart';

import 'fake_agent_host.dart';
import 'fake_file_browser.dart';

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
  FileBrowser openFileBrowser() => FakeFileBrowser();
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

Future<void> _openRow(WidgetTester tester, String name) async {
  await tester.tap(
    find.byWidgetPredicate(
      (w) => w is SidebarRow && w.logName == 'Agent' && w.label == name,
    ),
  );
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

    Widget shellOf(WindowSet set, AppWindow window) => MaterialApp(
      home: TabsShell(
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

    testWidgets("a sub-agent's tab goes with its agent's, and not alone", (
      tester,
    ) async {
      final runner = _Runner();
      await _startApp(tester, runner);
      await _openRow(tester, 'two');
      await _openRow(tester, 'one');
      final first = _tabsOf(tester, 0);
      final mine = first.activeAgent!;
      final sub = first.openAgent(
        mine.host,
        workspaceId: mine.workspaceId,
        agentTabId: mine.agentTabId,
        title: 'Explore',
        chain: ['s1'],
      );
      await _settle(tester);
      first.select(null, agent: mine);
      await _settle(tester);

      final shell = tester.widget<TabsShell>(find.byType(TabsShell));
      final entries = [
        for (final e in shell.controller!.menuOf('agent:${sub.id}')) e.$1,
      ];
      expect(entries, isNot(contains('Move to new window')));

      await _chipMenu(tester, 'one', 'Move to new window');
      runner.say.add(const WindowOpened(1, 1));
      await _settle(tester);

      expect(_agents(first), ['two']);
      final moved = _tabsOf(tester, 1);
      expect(moved.agentTabs, [mine, sub]);
      expect(moved.activeAgent, same(mine));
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

    testWidgets('an Agent mode window is no place to move one to', (
      tester,
    ) async {
      final runner = _Runner();
      await _startApp(tester, runner);
      await _openRow(tester, 'one');
      await _chipMenu(tester, 'one', 'Open in new window');
      runner.say.add(const WindowOpened(1, 1));
      await _settle(tester);

      final shell = tester.widget<TabsShell>(find.byType(TabsShell));
      final id = 'agent:${_tabsOf(tester, 0).agentTabs.single.id}';
      final entries = [for (final e in shell.controller!.menuOf(id)) e.$1];
      expect(entries, contains('Move to new window'));
      expect(entries, isNot(contains('Move to window…')));
    }, variant: linux);
  });
}
