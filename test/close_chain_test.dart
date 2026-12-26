import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/draft_store.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/file_editor_page.dart' show FileEditorPage;
import 'package:sshbox/src/ui/db_browser_page.dart' show DbOpener;
import 'package:sshbox/src/ui/pane_ops.dart';
import 'package:sshbox/src/ui/settings_page.dart'
    show AskBeforeClosingSetting, SettingsPage, askBeforeClosing;
import 'package:sshbox/src/ui/tab_order.dart' show TabPosition, tabPosition;
import 'package:sshbox/src/ui/pane_chrome.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/tui.dart' show TuiSwitch;
import 'package:xterm2/xterm.dart';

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

class _Shell implements SessionTransport, TerminalSession, FileBrowseCapable {
  _Shell([this.newBrowser = FakeFileBrowser.new]);

  final FakeFileBrowser Function() newBrowser;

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
  Future<void> dispose() async {}

  @override
  FileBrowser openFileBrowser() => newBrowser();
}

/// A host whose tmux answers every control-mode command with an empty reply.
class _TmuxShell extends _Shell implements ChannelCapable {
  final commands = <String>[];

  // Its cancel is awaited: the future has to be the test's own.
  @override
  Stream<String> get output =>
      StreamController<String>(onCancel: () async {}).stream;

  @override
  Future<CommandChannel> open(String command) async {
    final output = StreamController<Uint8List>();
    void say(String line) => output.add(utf8.encode('$line\n'));
    scheduleMicrotask(() => say(r'%session-changed $1 main'));
    var number = 0;
    return (
      output: output.stream,
      write: (Uint8List data) {
        for (final line in utf8.decode(data).trim().split('\n')) {
          commands.add(line);
          say('%begin 1 ${++number} 1');
          say('%end 1 $number 1');
        }
      },
      close: () {},
    );
  }
}

final _linux = TargetPlatformVariant.only(TargetPlatform.linux);

bool _chord(
  LogicalKeyboardKey key, {
  bool control = false,
  bool shift = false,
  bool alt = false,
  bool meta = false,
  TargetPlatform platform = TargetPlatform.linux,
}) => closeChord(
  key,
  control: control,
  shift: shift,
  alt: alt,
  meta: meta,
  platform: platform,
);

void main() {
  setUp(() => PaneChrome.debugAlwaysExpanded = true);
  tearDown(() => PaneChrome.debugAlwaysExpanded = false);
  late SessionManager manager;
  var windowCloses = 0;

  setUp(() => askBeforeClosing.value = false);
  tearDown(() => askBeforeClosing.value = false);

  Future<void> pump(
    WidgetTester tester, {
    int shells = 1,
    DbOpener? openDatabase,
    TabsShellController? controller,
    FakeFileBrowser Function() newBrowser = FakeFileBrowser.new,
    Widget Function(HostProfile host)? agentCard,
  }) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    windowCloses = 0;
    manager = SessionManager();
    addTearDown(manager.closeAll);
    final repository = HostRepository(_NoSecrets());
    const host = HostProfile(
      id: 'box',
      label: 'box',
      host: '10.0.2.2',
      username: 'me',
    );
    await repository.upsert(host);
    Future<void> open(String id) => manager
        .open(host, transport: (_, _) => _Shell(newBrowser))
        .connect(secrets: _NoSecrets());
    for (var i = 0; i < shells; i++) {
      await open('box');
    }
    await tester.pumpWidget(
      MaterialApp(
        home: TabsShell(
          repository: repository,
          secrets: _NoSecrets(),
          sessions: manager,
          onOpenHost: open,
          openDatabase: openDatabase,
          onCloseWindow: () async => windowCloses++,
          controller: controller,
          agentCard: agentCard,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// One step of the close chord.
  Future<void> step(WidgetTester tester) async {
    await manager.closeSmallest!();
    await tester.pumpAndSettle();
  }

  // The button, not the dialog's title, which may read the same.
  Finder button(String label) => findTuiButton(label);

  testWidgets("the chord on Hosts goes to no other profile's tab, and leaves "
      'their window open', (tester) async {
    await pump(tester);
    profileStore.reset();
    addTearDown(profileStore.reset);
    await profileStore.create('Work', ProfileColour.orange);
    await tester.pumpAndSettle();
    expect(manager.activeId, isNull, reason: 'Hosts: Work has no tabs');
    final work = profileStore.activeId;

    await step(tester);
    expect(profileStore.activeId, work);
    expect(manager.activeId, isNull);
    expect(manager.sessions, hasLength(1));
    expect(windowCloses, 0);

    // With a tab of its own, that is the one the chord brings back.
    manager.openDb(
      DbConnection(
        id: 'orders',
        kind: DbKind.redis,
        hostId: 'box',
        port: 6379,
        name: 'orders',
        profileId: work,
      ),
      'orders',
    );
    await tester.pump();
    manager.select(null);
    await tester.pump();
    // Its tab spins while it connects: nothing settles.
    await manager.closeSmallest!();
    await tester.pump(const Duration(milliseconds: 100));
    expect(manager.activeDb?.db.id, 'orders');

    // And back in Personal, Personal's, though Work's was shown last.
    await profileStore.select(defaultProfileId);
    await tester.pump();
    manager.select(null);
    await tester.pump();
    await step(tester);
    expect(manager.activeId, manager.sessions.single.id);

    // Personal's last tab gone, Work's database stays Work's.
    await step(tester);
    expect(manager.sessions, isEmpty);
    await step(tester);
    expect(manager.activeDb, isNull);
    expect(profileStore.activeId, defaultProfileId);
    expect(windowCloses, 0);
  }, variant: _linux);

  group('with the tabs in a side list', () {
    setUp(() => tabPosition.value = TabPosition.left);
    tearDown(() => tabPosition.value = TabPosition.top);

    testWidgets('its ✕ asks with the setting on, Keep it keeps, Close closes', (
      tester,
    ) async {
      askBeforeClosing.value = true;
      await pump(tester, shells: 2);
      // The tabs are one under another: a side list, not the top strip.
      final tooltips = find.byTooltip('Close box');
      expect(tooltips, findsNWidgets(2));
      expect(
        tester.getTopLeft(tooltips.first).dx,
        tester.getTopLeft(tooltips.last).dx,
      );
      await tester.tap(tooltips.last);
      await tester.pumpAndSettle();
      expect(find.text('Close this tab?'), findsOneWidget);
      await tester.tap(button('Keep it'));
      await tester.pumpAndSettle();
      expect(manager.sessions, hasLength(2));
      await tester.tap(find.byTooltip('Close box').last);
      await tester.pumpAndSettle();
      await tester.tap(button('Close tab'));
      await tester.pumpAndSettle();
      expect(manager.sessions, hasLength(1));
    }, variant: _linux);

    testWidgets('off, the ✕ closes at once', (tester) async {
      await pump(tester, shells: 2);
      await tester.tap(find.byTooltip('Close box').last);
      await tester.pumpAndSettle();
      expect(find.text('Close this tab?'), findsNothing);
      expect(manager.sessions, hasLength(1));
    }, variant: _linux);

    testWidgets('the chord closes a tab, then the window, ', (tester) async {
      await pump(tester, shells: 2);
      await step(tester);
      expect(manager.sessions, hasLength(1));
      await step(tester);
      expect(manager.sessions, isEmpty);
      await step(tester);
      expect(windowCloses, 1);
    }, variant: _linux);

    testWidgets('the chord asks when it is on, and Keep it keeps', (
      tester,
    ) async {
      askBeforeClosing.value = true;
      await pump(tester, shells: 2);
      final pending = manager.closeSmallest!();
      await tester.pumpAndSettle();
      expect(find.text('Close this tab?'), findsOneWidget);
      await tester.tap(button('Keep it'));
      await tester.pumpAndSettle();
      await pending;
      expect(manager.sessions, hasLength(2));
    }, variant: _linux);
  });

  group('a file edited and no draft to keep it (#885)', () {
    setUp(() => DraftStore.shared = DraftStore(InMemorySecretStore()));

    const path = '/home/me/notes.txt';
    // Past what a draft holds.
    final big = 'x' * (256 * 1024 + 1);
    final fileX = find.byTooltip('Close box · notes.txt');

    Future<void> edit(WidgetTester tester, String text) async {
      manager.openFile(manager.sessions.single.id, path);
      await tester.pumpAndSettle();
      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          text;
      await tester.pumpAndSettle(const Duration(seconds: 3));
    }

    List<String> files() => manager.sessions.single.openFiles;

    testWidgets('its tab ✕ asks, and Keep editing keeps it', (tester) async {
      await pump(tester);
      await edit(tester, big);
      await tester.tap(fileX);
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
      await tester.tap(button('Keep editing'));
      await tester.pumpAndSettle();
      expect(files(), [path]);
      await tester.tap(fileX);
      await tester.pumpAndSettle();
      await tester.tap(button('Discard'));
      await tester.pumpAndSettle();
      expect(files(), isEmpty);
    }, variant: _linux);

    testWidgets('an edit a draft keeps closes without asking', (tester) async {
      await pump(tester);
      await edit(tester, 'small edit');
      await tester.tap(fileX);
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsNothing);
      expect(files(), isEmpty);
      expect((await DraftStore.shared.read('box:$path'))?.text, 'small edit');
    }, variant: _linux);

    testWidgets('one opened with sudo asks however small', (tester) async {
      await pump(
        tester,
        newBrowser: () => SudoFakeFileBrowser()
          ..sudoPassword = null
          ..failReadWith = const FileBrowserException(
            'Could not open: permission denied.',
            fault: FileBrowserFault.permissionDenied,
          ),
      );
      manager.openFile(manager.sessions.single.id, path);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open with sudo'));
      await tester.pumpAndSettle();
      await edit(tester, 'root edit');
      await tester.tap(fileX);
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
    }, variant: _linux);

    testWidgets('its shell tab ✕, which takes it along, asks too', (
      tester,
    ) async {
      await pump(tester);
      await edit(tester, big);
      await tester.tap(find.byTooltip('Close box'));
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
      await tester.tap(button('Keep editing'));
      await tester.pumpAndSettle();
      expect(manager.sessions, hasLength(1));
      expect(files(), [path]);
    }, variant: _linux);

    testWidgets('detach asks, its file tabs going with it', (tester) async {
      await pump(tester, shells: 0);
      final shell = _TmuxShell();
      final session = manager.open(
        const HostProfile(
          id: 'box',
          label: 'box',
          host: '10.0.2.2',
          username: 'me',
          useTmux: true,
        ),
        transport: (_, _) => shell,
      );
      await session.connect(secrets: _NoSecrets());
      await tester.pumpAndSettle();
      expect(session.tmux, isNotNull);
      await edit(tester, big);

      Future<void> detach() async {
        await tester.longPress(find.text('box').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Detach'));
        await tester.pumpAndSettle();
      }

      await detach();
      expect(find.textContaining('notes.txt have not been'), findsOneWidget);
      await tester.tap(button('Keep editing'));
      await tester.pumpAndSettle();
      expect(files(), [path]);
      expect(shell.commands, isNot(contains('detach-client')));

      await detach();
      await tester.tap(button('Discard'));
      await tester.pumpAndSettle();
      expect(shell.commands, contains('detach-client'));
      expect(manager.sessions, isEmpty);
      // The toast that says it was detached.
      await tester.pump(const Duration(seconds: 10));
    }, variant: _linux);
  });

  testWidgets('closing an agent tab asks', (tester) async {
    DraftStore.shared = DraftStore(InMemorySecretStore());
    // The page a host's agent tabs share, with a file edited in it.
    await pump(
      tester,
      agentCard: (host) => FileEditorPage(
        browser: FakeFileBrowser(),
        path: '/home/me/notes.txt',
        draftKey: '${host.id}:/home/me/notes.txt',
        onClose: () {},
      ),
    );
    final host = manager.sessions.single.host;
    for (final name in ['one', 'two']) {
      manager.openAgent(host, workspaceId: 'w', agentTabId: name, title: name);
      await tester.pumpAndSettle();
    }
    tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
        'x' * (256 * 1024 + 1);
    await tester.pumpAndSettle(const Duration(seconds: 3));

    // The page stays for the other agent: nothing to lose, nothing asked.
    await step(tester);
    expect(find.text('Discard changes?'), findsNothing);
    expect(manager.agentTabs, hasLength(1));

    var pending = manager.closeSmallest!();
    await tester.pumpAndSettle();
    expect(find.textContaining('notes.txt have not been'), findsOneWidget);
    await tester.tap(button('Keep editing'));
    await tester.pumpAndSettle();
    await pending;
    expect(manager.agentTabs, hasLength(1));

    pending = manager.closeSmallest!();
    await tester.pumpAndSettle();
    await tester.tap(button('Discard'));
    await tester.pumpAndSettle();
    await pending;
    expect(manager.agentTabs, isEmpty);
  }, variant: _linux);

  group('closeChord', () {
    test('Ctrl+Shift+W on Linux and Windows, never Ctrl+W', () {
      for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
        bool chord({
          bool control = false,
          bool shift = false,
          bool alt = false,
          bool meta = false,
        }) => _chord(
          LogicalKeyboardKey.keyW,
          control: control,
          shift: shift,
          alt: alt,
          meta: meta,
          platform: platform,
        );
        expect(chord(control: true, shift: true), isTrue);
        // Ctrl+W is the terminal's: delete-word, vim's window commands.
        expect(chord(control: true), isFalse);
        expect(chord(shift: true), isFalse);
        expect(chord(), isFalse);
        expect(chord(control: true, shift: true, alt: true), isFalse);
        expect(chord(control: true, shift: true, meta: true), isFalse);
        expect(chord(meta: true), isFalse);
        expect(chord(meta: true, shift: true), isFalse);
      }
      expect(
        _chord(LogicalKeyboardKey.keyQ, control: true, shift: true),
        isFalse,
      );
    });

    test('⌘W and ⌘⇧W on a Mac, never Ctrl+W', () {
      bool chord({
        bool control = false,
        bool shift = false,
        bool alt = false,
        bool meta = false,
      }) => _chord(
        LogicalKeyboardKey.keyW,
        control: control,
        shift: shift,
        alt: alt,
        meta: meta,
        platform: TargetPlatform.macOS,
      );
      expect(chord(meta: true), isTrue);
      expect(chord(meta: true, shift: true), isTrue);
      expect(chord(control: true), isFalse);
      expect(chord(control: true, shift: true), isFalse);
      expect(chord(meta: true, control: true), isFalse);
      expect(chord(meta: true, alt: true), isFalse);
      expect(chord(), isFalse);
      expect(
        _chord(
          LogicalKeyboardKey.keyQ,
          meta: true,
          platform: TargetPlatform.macOS,
        ),
        isFalse,
      );
    });
  });

  group('the chain', () {
    testWidgets('a lone terminal tab closes, and the window stays', (
      tester,
    ) async {
      await pump(tester, shells: 2);
      expect(manager.sessions, hasLength(2));
      await step(tester);
      expect(manager.sessions, hasLength(1));
      expect(windowCloses, 0);
      // The last tab goes the same way; only then is the host list showing.
      await step(tester);
      expect(manager.sessions, isEmpty);
      expect(windowCloses, 0);
      expect(manager.activeId, isNull);
    }, variant: _linux);

    testWidgets(
      'with the host list showing and tabs open, the chord brings back the '
      'tab shown last; the window goes only once none is left',
      (tester) async {
        await pump(tester, shells: 3);
        final [a, b, c] = manager.sessions;
        manager.select(a.id);
        manager.select(c.id);
        manager.select(null);
        await tester.pumpAndSettle();
        await step(tester);
        expect(manager.activeId, c.id);
        expect(windowCloses, 0);
        expect(manager.sessions, hasLength(3));
        // Next press closes that tab, landing on the one before it, a.
        await step(tester);
        expect(manager.sessions.map((s) => s.id), [a.id, b.id]);
        expect(windowCloses, 0);
        manager.select(null);
        await tester.pumpAndSettle();
        await step(tester);
        expect(manager.activeId, a.id);
        await step(tester);
        await step(tester);
        expect(manager.sessions, isEmpty);
        expect(windowCloses, 0);
        // Home alone: the window.
        await step(tester);
        expect(windowCloses, 1);
      },
      variant: _linux,
    );

    testWidgets(
      'Home with only a Transfers tab open shows it, not the window',
      (tester) async {
        await pump(tester);
        await manager.closeAll();
        manager.showTransfers();
        await tester.pumpAndSettle();
        await step(tester);
        expect(manager.transfersActive, isTrue);
        expect(windowCloses, 0);
      },
      variant: _linux,
    );

    testWidgets('a file tab closes alone, landing on its shell', (
      tester,
    ) async {
      await pump(tester);
      final session = manager.sessions.single;
      manager.openFile(session.id, '/home/me/notes.txt');
      await tester.pumpAndSettle();
      expect(manager.activeKind, TabKind.file);
      await step(tester);
      expect(session.openFiles, isEmpty);
      expect(manager.sessions, hasLength(1));
      expect(manager.activeKind, TabKind.terminal);
      expect(windowCloses, 0);
    }, variant: _linux);

    testWidgets('a chat tab closes alone', (tester) async {
      await pump(tester);
      final session = manager.sessions.single;
      manager.openChat(session.id);
      await tester.pumpAndSettle();
      expect(manager.activeKind, TabKind.chat);
      await step(tester);
      expect(session.chatOpen, isFalse);
      expect(manager.sessions, hasLength(1));
      expect(windowCloses, 0);
    }, variant: _linux);

    testWidgets('the Transfers tab closes alone', (tester) async {
      await pump(tester);
      manager.showTransfers(select: true);
      await tester.pumpAndSettle();
      await step(tester);
      expect(manager.transfersTab, isFalse);
      expect(manager.sessions, hasLength(1));
      expect(windowCloses, 0);
    }, variant: _linux);

    testWidgets('a database tab closes alone', (tester) async {
      await pump(
        tester,
        openDatabase: (db, {required confirmHostKey, required onSignIn}) =>
            Future.error(StateError('no database here')),
      );
      manager.openDb(
        const DbConnection(
          id: 'db',
          kind: DbKind.redis,
          hostId: 'box',
          port: 6379,
        ),
        'The DB',
      );
      await tester.pumpAndSettle();
      await step(tester);
      expect(manager.dbTabs, isEmpty);
      expect(manager.sessions, hasLength(1));
      expect(windowCloses, 0);
    }, variant: _linux);

    testWidgets('a tab closed lands on the tab shown before it', (
      tester,
    ) async {
      await pump(tester, shells: 3);
      final [a, b, c] = manager.sessions;
      manager.select(a.id);
      manager.select(c.id);
      manager.select(b.id);
      await tester.pumpAndSettle();
      await step(tester);
      expect(manager.activeId, c.id);
      await step(tester);
      expect(manager.activeId, a.id);
    }, variant: _linux);

    testWidgets('a page over the tabs goes first, and nothing else does', (
      tester,
    ) async {
      await pump(tester, shells: 2);
      final context = tester.element(find.byType(TabsShell));
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('a page on top')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('a page on top'), findsOneWidget);
      await step(tester);
      expect(find.text('a page on top'), findsNothing);
      expect(manager.sessions, hasLength(2));
      expect(windowCloses, 0);
    }, variant: _linux);
  });

  group('a group', () {
    /// [count] shells side by side, each made by Split pane vertically from
    /// the focused one, the last made the focused.
    Future<void> grouped(WidgetTester tester, int count) async {
      await pump(tester);
      for (var i = 1; i < count; i++) {
        await tester.tapAt(
          tester.getCenter(find.byType(TerminalView).last),
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(
            PopupMenuItem<VoidCallback>,
            'Open a new session beside',
          ),
        );
        await tester.pumpAndSettle();
      }
      expect(find.byType(TerminalView), findsNWidgets(count));
    }

    testWidgets('closes the focused pane, not the tab beside it', (
      tester,
    ) async {
      await grouped(tester, 2);
      final [first, second] = manager.sessions;
      expect(manager.activeId, second.id);
      await step(tester);
      expect(manager.sessions.map((s) => s.id), [first.id]);
      expect(find.byType(TerminalView), findsOneWidget);
      expect(windowCloses, 0);
    }, variant: _linux);

    testWidgets('the pane focused most recently takes the focus', (
      tester,
    ) async {
      await grouped(tester, 3);
      final [a, b, c] = manager.sessions;
      // Focused c, then a, then b: closing b hands over to a, whom order
      // alone (the pane after b is c) would not pick.
      for (final id in [c.id, a.id]) {
        manager.select(id);
        await tester.pumpAndSettle();
      }
      // A tab outside the group, shown after them all, and then b again: the
      // tab shown before b is that one, which a pane's close must not land on.
      final outside = manager.open(
        const HostProfile(
          id: 'box',
          label: 'box',
          host: '10.0.2.2',
          username: 'me',
        ),
        transport: (_, _) => _Shell(),
      );
      await outside.connect(secrets: _NoSecrets());
      await tester.pumpAndSettle();
      manager.select(b.id);
      await tester.pumpAndSettle();
      await step(tester);
      expect(manager.sessions.map((s) => s.id), [a.id, c.id, outside.id]);
      expect(manager.activeId, a.id);
      // Then the pane before that: c.
      await step(tester);
      expect(manager.sessions.map((s) => s.id), [c.id, outside.id]);
      expect(manager.activeId, c.id);
      expect(windowCloses, 0);
    }, variant: _linux);
  });

  group('Ask before closing', () {
    Future<void> show(WidgetTester tester, AppPage page) async {
      manager.showPage(page, select: true);
      await tester.pumpAndSettle();
    }

    /// A long press on a tab's chip, then its menu's [item].
    Future<void> menu(WidgetTester tester, String chip, String item) async {
      await tester.longPress(find.text(chip).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(item));
      await tester.pumpAndSettle();
    }

    testWidgets('on never asks about Settings, which holds nothing to lose, '
        'while a terminal tab still asks', (tester) async {
      askBeforeClosing.value = true;
      final sidebar = TabsShellController();
      await pump(tester, shells: 2, controller: sidebar);
      const page = AppPage.settings;
      Future<void> closed(String by) async {
        await tester.pumpAndSettle();
        expect(find.text('Close this tab?'), findsNothing, reason: by);
        expect(manager.appPages, isEmpty, reason: by);
        await show(tester, page);
      }

      await show(tester, page);
      await tester.tap(find.byTooltip('Close Settings'));
      await closed('the ✕');
      await step(tester);
      await closed('the chord');
      // What the v2 sidebar's tab list closes through.
      unawaited(sidebar.close(page.name));
      await closed('the sidebar');
      expect(manager.sessions, hasLength(2));

      await tester.tap(find.byTooltip('Close box').last);
      await tester.pumpAndSettle();
      expect(find.text('Close this tab?'), findsOneWidget);
      await tester.tap(button('Keep it'));
      await tester.pumpAndSettle();
      expect(manager.sessions, hasLength(2));
    }, variant: _linux);

    testWidgets('on asks nothing of Settings in a split or a tag of its own', (
      tester,
    ) async {
      askBeforeClosing.value = true;
      await pump(tester);
      await show(tester, AppPage.settings);
      await menu(tester, 'Settings', 'Group with…');
      await tester.tap(find.text('box').last);
      await tester.pumpAndSettle();

      // The chord closes the focused pane.
      await step(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(manager.appPages, isEmpty);

      await show(tester, AppPage.settings);
      manager.newTag([AppPage.settings.name], 'Own', 'blue');
      await tester.pumpAndSettle();
      await menu(tester, 'Own', 'Close all tabs in tag');
      expect(find.byType(Dialog), findsNothing);
      expect(manager.appPages, isEmpty);
      expect(manager.sessions, hasLength(1));
    }, variant: _linux);

    testWidgets('off asks nothing of a tab or a pane at its prompt', (
      tester,
    ) async {
      await pump(tester, shells: 2);
      await step(tester);
      expect(find.text('Close this tab?'), findsNothing);
      expect(manager.sessions, hasLength(1));
    }, variant: _linux);

    testWidgets('on asks before a tab, and Keep it keeps it', (tester) async {
      askBeforeClosing.value = true;
      await pump(tester, shells: 2);
      final pending = manager.closeSmallest!();
      await tester.pumpAndSettle();
      expect(find.text('Close this tab?'), findsOneWidget);
      await tester.tap(button('Keep it'));
      await tester.pumpAndSettle();
      await pending;
      expect(manager.sessions, hasLength(2));

      final again = manager.closeSmallest!();
      await tester.pumpAndSettle();
      await tester.tap(button('Close tab'));
      await tester.pumpAndSettle();
      await again;
      expect(manager.sessions, hasLength(1));
    }, variant: _linux);

    testWidgets('on asks before a pane of a group, in words for a pane', (
      tester,
    ) async {
      await pump(tester);
      await tester.tapAt(
        tester.getCenter(find.byType(TerminalView)),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(
          PopupMenuItem<VoidCallback>,
          'Open a new session beside',
        ),
      );
      await tester.pumpAndSettle();
      askBeforeClosing.value = true;

      final pending = manager.closeSmallest!();
      await tester.pumpAndSettle();
      expect(find.text('Close this pane?'), findsOneWidget);
      expect(find.text('Close this tab?'), findsNothing);
      await tester.tap(button('Keep it'));
      await tester.pumpAndSettle();
      await pending;
      expect(manager.sessions, hasLength(2));

      final again = manager.closeSmallest!();
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: button('Close pane'),
        ),
      );
      await tester.pumpAndSettle();
      await again;
      expect(manager.sessions, hasLength(1));
    }, variant: _linux);

    testWidgets('a split chip\'s ✕ asks once, then closes every pane', (
      tester,
    ) async {
      await pump(tester);
      await tester.tapAt(
        tester.getCenter(find.byType(TerminalView)),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(
          PopupMenuItem<VoidCallback>,
          'Open a new session beside',
        ),
      );
      await tester.pumpAndSettle();
      expect(manager.sessions, hasLength(2));
      askBeforeClosing.value = true;

      await tester.tap(find.byKey(const ValueKey('split close')));
      await tester.pumpAndSettle();
      expect(find.text('Close this tab?'), findsOneWidget);
      await tester.tap(button('Keep it'));
      await tester.pumpAndSettle();
      expect(manager.sessions, hasLength(2));

      await tester.tap(find.byKey(const ValueKey('split close')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(Dialog), matching: button('Close tab')),
      );
      await tester.pumpAndSettle();
      expect(manager.sessions, isEmpty);
      expect(find.text('Close this tab?'), findsNothing);
    }, variant: _linux);

    testWidgets('the chord pressed again over the question keeps the tab', (
      tester,
    ) async {
      askBeforeClosing.value = true;
      await pump(tester, shells: 2);
      final pending = manager.closeSmallest!();
      await tester.pumpAndSettle();
      expect(find.text('Close this tab?'), findsOneWidget);
      // A second press goes to what is in front: the question, dismissed.
      await manager.closeSmallest!();
      await tester.pumpAndSettle();
      await pending;
      expect(find.text('Close this tab?'), findsNothing);
      expect(manager.sessions, hasLength(2));
    }, variant: _linux);

    testWidgets('on asks on the ✕ of a tab and its menu, off does not', (
      tester,
    ) async {
      await pump(tester, shells: 2);
      await tester.tap(find.byTooltip('Close box').last);
      await tester.pumpAndSettle();
      expect(find.text('Close this tab?'), findsNothing);
      expect(manager.sessions, hasLength(1));

      askBeforeClosing.value = true;
      await pump(tester, shells: 2);
      await tester.tap(find.byTooltip('Close box').last);
      await tester.pumpAndSettle();
      expect(find.text('Close this tab?'), findsOneWidget);
      await tester.tap(button('Keep it'));
      await tester.pumpAndSettle();
      expect(manager.sessions, hasLength(2));
      await tester.tap(find.byTooltip('Close box').last);
      await tester.pumpAndSettle();
      await tester.tap(button('Close tab'));
      await tester.pumpAndSettle();
      expect(manager.sessions, hasLength(1));
    }, variant: _linux);

    testWidgets('on asks on the ✕ of the Transfers tab and of a pane', (
      tester,
    ) async {
      askBeforeClosing.value = true;
      await pump(tester);
      manager.showTransfers(select: true);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Close Transfers').last);
      await tester.pumpAndSettle();
      expect(find.text('Close this tab?'), findsOneWidget);
      await tester.tap(button('Keep it'));
      await tester.pumpAndSettle();
      expect(manager.transfersTab, isTrue);

      // A group's pane ✕ says pane.
      manager.closeTransfers();
      await tester.pumpAndSettle();
      await tester.tapAt(
        tester.getCenter(find.byType(TerminalView)),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(
          PopupMenuItem<VoidCallback>,
          'Open a new session beside',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pane close')).last);
      await tester.pumpAndSettle();
      expect(find.text('Close this pane?'), findsOneWidget);
      await tester.tap(button('Keep it'));
      await tester.pumpAndSettle();
      expect(manager.sessions, hasLength(2));
      await tester.tap(find.byKey(const ValueKey('pane close')).last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: button('Close pane'),
        ),
      );
      await tester.pumpAndSettle();
      expect(manager.sessions, hasLength(1));
    }, variant: _linux);

    testWidgets('the host list asks nothing: the window asks, in the app', (
      tester,
    ) async {
      askBeforeClosing.value = true;
      await pump(tester, shells: 0);
      await step(tester);
      expect(find.text('Close this tab?'), findsNothing);
      expect(windowCloses, 1);
    }, variant: _linux);
  });

  testWidgets(
    'Settings has the switch, off to begin with, saved and read back',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(800, 3000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        const MaterialApp(home: SettingsPage(initialSection: 'keyboard')),
      );
      expect(askBeforeClosing.value, isFalse);
      await tester.tap(
        find
            .descendant(
              of: find.widgetWithText(TuiSwitch, 'Ask before closing'),
              matching: find.byType(GestureDetector),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(askBeforeClosing.value, isTrue);

      final next = AskBeforeClosingSetting();
      expect(next.value, isFalse);
      await next.load();
      expect(next.value, isTrue, reason: 'saved for the next start');
      await next.choose(false);
      await next.load();
      expect(next.value, isFalse);
    },
  );
}
