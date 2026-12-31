import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/auth_prompt.dart';
import 'package:sshbox/src/session/isolate_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/connect_sheet.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/terminal_page.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/web_page.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'fake_web_view.dart';
import 'support/dialog_frame.dart';
import 'tui_finders.dart';

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String? value) async {}

  @override
  Future<void> purgeHost(String hostId) async {}
}

/// Notifications as a desktop's plugin gives them: nothing to say.
class _BareNotifications extends FlutterLocalNotificationsPlatform {}

/// Opens every link it is asked to, and keeps them.
class _Launcher extends UrlLauncherPlatform {
  final tried = <(String, PreferredLaunchMode)>[];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    tried.add((url, options.mode));
    return true;
  }
}

/// A host as SSH meets it, a step at a time: its key goes through the
/// pinning every connect does, then it may hold the connection at a
/// Tailscale sign-in until [signIn] completes, and it refuses while
/// [refuse] says so. Each connect hands back this one shell.
class _Host implements SessionTransport, TerminalSession {
  _Host({this.fingerprint, this.signIn, this.refuse = false});

  /// The key it shows. Null for a host whose key is not asked about.
  String? fingerprint;

  /// The address that answers, when it is not the saved one.
  String? answering;

  /// Replaced by a test to hold the next connect at a sign-in of its own.
  Completer<void>? signIn;
  bool refuse;

  /// This attempt's, as the session hands them to SSH.
  Future<bool> Function(HostKeyCheck check)? confirm;
  void Function(String banner) banner = (_) {};

  int attempts = 0;
  bool disposed = false;

  /// Every size the shell was opened at, or told since.
  final sizes = <(int, int)>[];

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
    attempts++;
    final key = fingerprint;
    if (key != null &&
        !await KnownHostStore().trust(
          host,
          answering ?? host.host,
          key,
          confirm,
        )) {
      throw const SshSessionException('The host key was not trusted.');
    }
    if (signIn case final signIn?) {
      banner('To authenticate, visit: $_signInUrl');
      await signIn.future;
    }
    if (refuse) throw const SshSessionException('Connection refused.');
    sizes.add((columns, rows));
    disposed = false;
    status.value = SessionStatus.connected;
    return this;
  }

  @override
  final ValueNotifier<SessionStatus> status = ValueNotifier(
    SessionStatus.connecting,
  );

  /// Let go of on a reconnect, and its cancel answers in the test's own zone:
  /// `Stream.empty()`'s answers in the root zone, which a widget test's
  /// clock never runs, so the reconnect would wait on it for good.
  @override
  Stream<String> get output =>
      StreamController<String>(onCancel: () async {}).stream;

  @override
  String? get failure => null;

  @override
  void send(String data) {}

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) =>
      sizes.add((columns, rows));

  @override
  Future<void> dispose() async => disposed = true;
}

/// [_Host] with tmux on it: it lists [sessions] as `list-sessions` would,
/// and keeps what each tmux client it is asked for would have run — then
/// refuses it, so the tab falls back to a plain shell and is connected all
/// the same.
class _TmuxHost extends _Host implements CommandCapable, ChannelCapable {
  _TmuxHost(this.sessions);

  final List<String> sessions;
  final opened = <String>[];

  /// Every command asked of the host over the connection.
  final ran = <String>[];

  @override
  Stream<String> run(String command, {bool pty = false}) {
    ran.add(command);
    if (command.contains('kill-session')) {
      sessions.removeWhere(
        (row) => command.endsWith("sh '${row.split(' ').skip(4).join(' ')}'"),
      );
      return const Stream.empty();
    }
    return Stream.fromIterable(
      command.contains('list-sessions') ? List.of(sessions) : [],
    );
  }

  @override
  Future<CommandChannel> open(String command) async {
    opened.add(command);
    throw const SshSessionException('not in this test');
  }
}

/// A tmux host whose session listing fails.
class _ThrowingList extends _TmuxHost {
  _ThrowingList() : super([]);

  @override
  Stream<String> run(String command, {bool pty = false}) =>
      Stream.error(const SshSessionException('boom'));
}

const _box = HostProfile(
  id: 'host-1',
  label: 'box',
  host: '10.0.2.2',
  username: 'me',
);
const _key = 'SHA256:q1w2e3r4t5y6u7i8o9p0';
const _signInUrl = 'https://login.tailscale.com/a/1a2b3c';

void main() {
  late SessionManager manager;
  late Future<LiveSession?> opening;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // What a sign-in's web tab is drawn by.
    WebViewPlatform.instance = FakeWebViewPlatform();
    manager = SessionManager();
  });

  tearDown(() => manager.closeAll());

  /// The app's one screen over [manager], and a tap on the box's card:
  /// another shell on [host], connecting in its sheet. [opening] is the
  /// session once it has its tab, or null.
  Future<void> openBox(WidgetTester tester, _Host host) async {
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
    opening = openInSheet(
      tester.element(find.byType(TabsShell)),
      manager,
      _box,
      secrets: _NoSecrets(),
      transport: (confirm, banner) => host
        ..confirm = confirm
        ..banner = banner,
    );
    await tester.pumpAndSettle();
  }

  Future<String?> pinned() => KnownHostStore().pinnedKey('10.0.2.2', 22);

  // A new key and a changed one in one test, because only one widget test
  // here can pin a key: KnownHostStore chains its writes on a static future,
  // bound to the zone of the test that wrote first, and a later test's write
  // would wait on that zone for good.
  testWidgets('a session disposed before its sheet is built throws nothing '
      'and closes the sheet', (tester) async {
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
    final session = LiveSession(host: _box, transport: (_, _) => _Host());
    session.dispose();
    expect(session.isDisposed, isTrue);

    final shown = connectInSheet(
      tester.element(find.byType(TabsShell)),
      session,
      secrets: _NoSecrets(),
      inTab: (_) {},
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(await shown, isFalse);
    expect(find.text('me@10.0.2.2:22'), findsNothing);
  });

  testWidgets('a session disposed while its host key is being asked closes '
      'the sheet, answered no', (tester) async {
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
    final host = _Host(fingerprint: _key);
    final session = LiveSession(
      host: _box,
      transport: (confirm, banner) => host
        ..confirm = confirm
        ..banner = banner,
    );
    final shown = connectInSheet(
      tester.element(find.byType(TabsShell)),
      session,
      secrets: _NoSecrets(),
      inTab: (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('Trust box?'), findsOneWidget);

    bool? result;
    unawaited(shown.then((v) => result = v));
    session.dispose();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // Read without waiting: a sheet left open fails here, null, rather than
    // hanging the run.
    expect(result, isFalse);
    expect(find.text('Trust box?'), findsNothing);
  });

  testWidgets("a new host's key is asked about in the sheet; Trust opens its "
      'tab at the size it is shown at, and a changed key on Reconnect is '
      'asked about the same way', (tester) async {
    final host = _Host(fingerprint: _key);
    await openBox(tester, host);

    // Named, with the key to check against the server's own, and no tab
    // while it waits.
    expect(find.text('Trust box?'), findsOneWidget);
    expect(
      find.textContaining('First connection to box (10.0.2.2).'),
      findsOneWidget,
    );
    // A key of no known type names none.
    expect(find.text('key fingerprint'), findsOneWidget);
    expect(find.text(_key), findsOneWidget);
    // A saved host: nothing to discard.
    expect(find.textContaining('discards the host'), findsNothing);
    expect(manager.sessions, isEmpty);

    await tester.tap(find.bySemanticsLabel('Trust & connect'));
    await tester.pumpAndSettle();

    final session = (await opening)!;
    expect(manager.sessions, [session]);
    expect(manager.activeId, session.id);
    expect(find.byType(TerminalPage), findsOneWidget);
    expect(find.text(_key), findsNothing);
    expect(await pinned(), _key);
    // Opened before its page was laid out, then told what that came to.
    final terminal = session.terminal;
    expect(host.sizes.first, (80, 24));
    expect(host.sizes.last, (terminal.viewWidth, terminal.viewHeight));
    expect(host.sizes.last, isNot((80, 24)));

    // The server is rebuilt, and the shell drops.
    host
      ..fingerprint = 'SHA256:rebuilt'
      ..status.value = SessionStatus.closed;
    await tester.pump();
    await tester.tap(find.byTooltip('Reconnect'));
    await tester.pumpAndSettle();

    expect(find.text('Host key of 10.0.2.2 changed'), findsOneWidget);
    expect(find.text(_key), findsOneWidget);
    expect(find.text('SHA256:rebuilt'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Replace key'));
    await tester.pumpAndSettle();

    expect(session.isConnected, isTrue);
    expect(find.bySemanticsLabel('Replace key'), findsNothing);
    expect(await pinned(), 'SHA256:rebuilt');
  });

  group('on a phone', () {
    void phone(WidgetTester tester) {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('a new key names the address that answered', (tester) async {
      phone(tester);
      await openBox(
        tester,
        _Host(fingerprint: _key)..answering = '192.168.1.20',
      );

      expect(find.text('First connection to box'), findsOneWidget);
      expect(
        find.textContaining('its alternative address, 192.168.1.20'),
        findsOneWidget,
      );
      expect(find.textContaining('10.0.2.2'), findsNothing);
      expect(find.text(_key), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pumpAndSettle();
      expect(await opening, isNull);
    });

    testWidgets('a changed key shows old and new', (tester) async {
      phone(tester);
      SharedPreferences.setMockInitialValues({
        'sshbox.knownhosts.v1': jsonEncode({'10.0.2.2:22': 'SHA256:old'}),
      });
      await openBox(tester, _Host(fingerprint: _key));

      expect(find.text('Host key of 10.0.2.2 changed'), findsOneWidget);
      expect(find.textContaining('First connection'), findsNothing);
      expect(find.text('SHA256:old'), findsOneWidget);
      expect(find.text(_key), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pumpAndSettle();
      expect(await opening, isNull);
      expect(await pinned(), 'SHA256:old');
    });

    testWidgets('Cancel saves no key', (tester) async {
      phone(tester);
      await openBox(tester, _Host(fingerprint: _key));

      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pumpAndSettle();

      expect(await opening, isNull);
      expect(manager.sessions, isEmpty);
      expect(find.byType(TerminalPage), findsNothing);
      expect(await pinned(), isNull);
    });

    testWidgets('a failure offers Retry and Edit host', (tester) async {
      phone(tester);
      final edited = <HostProfile>[];
      editSavedHost = (_, host) async => edited.add(host);
      addTearDown(() => editSavedHost = null);
      final host = _Host(refuse: true);
      await openBox(tester, host);

      expect(find.text("Couldn't connect"), findsOneWidget);
      expect(find.text('me@10.0.2.2 · Connection refused.'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Retry'));
      await tester.pumpAndSettle();
      expect(host.attempts, 2);
      expect(edited, isEmpty);

      await tester.tap(find.bySemanticsLabel('Edit host'));
      await tester.pumpAndSettle();
      expect(edited.single.id, _box.id);
      expect(find.byType(BottomSheet), findsNothing);
      expect(await opening, isNull);
      expect(manager.sessions, isEmpty);
    });

    testWidgets("Edit host opens the saved host's editor in the app", (
      tester,
    ) async {
      phone(tester);
      SharedPreferences.setMockInitialValues({
        'sshbox.hosts.v1': jsonEncode([_box.toJson()]),
        'sshbox.telemetry.notice': true,
      });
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
      await profileStore.load();
      final host = _Host(refuse: true);
      await tester.pumpWidget(SshboxApp(transport: (_, _) => host));
      await tester.pumpAndSettle();
      await tester.tap(find.text('me@10.0.2.2'));
      await tester.pumpAndSettle();

      await tester.tap(find.bySemanticsLabel('Edit host'));
      await tester.pumpAndSettle();

      expect(find.byType(HostEditPage), findsOneWidget);
      expect(
        tester.widget<HostEditPage>(find.byType(HostEditPage)).existing?.id,
        _box.id,
      );
    });
  });

  testWidgets("a sign-in's Open link closes the sheet and carries on: the "
      'session gets its tab and the link a web tab beside it, shown, which '
      'closes once through; on Reconnect it opens beside the same tab', (
    tester,
  ) async {
    final launcher = _Launcher();
    UrlLauncherPlatform.instance = launcher;
    final host = _Host(signIn: Completer());
    await openBox(tester, host);

    expect(find.text('This host wants you to sign in'), findsOneWidget);
    expect(find.text(_signInUrl), findsOneWidget);
    expect(manager.sessions, isEmpty);

    await tester.tap(find.bySemanticsLabel('Open link'));
    await tester.pumpAndSettle();

    final session = (await opening)!;
    expect(find.byType(BottomSheet), findsNothing);
    expect(session.connecting, isTrue);
    expect(manager.sessions, [session]);
    final page = session.webTabs.single;
    expect(page.url, Uri.parse(_signInUrl));
    expect(manager.activeWeb, same(page));
    expect(find.byType(WebPage), findsOneWidget);
    // In a tab of the app's own, not the phone's browser: the tab's Open in
    // browser is there for a provider that refuses a web view.
    expect(launcher.tried, isEmpty);

    host.signIn!.complete();
    await tester.pumpAndSettle();

    // Back in the shell it was signing in for, which is told the size its
    // page was laid out at while it waited.
    expect(session.isConnected, isTrue);
    expect(session.webTabs, isEmpty);
    expect(manager.activeId, session.id);
    expect(manager.activeKind, TabKind.terminal);
    expect(find.text('This host wants you to sign in'), findsNothing);
    final terminal = session.terminal;
    expect(host.sizes.first, (80, 24));
    expect(host.sizes.last, (terminal.viewWidth, terminal.viewHeight));
    expect(host.sizes.last, isNot((80, 24)));

    // The shell drops, and the host asks again.
    host
      ..signIn = Completer()
      ..status.value = SessionStatus.closed;
    await tester.pump();
    await tester.tap(find.byTooltip('Reconnect'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Open link'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsNothing);
    expect(manager.sessions, [session]);
    expect(manager.activeWeb, same(session.webTabs.single));

    host.signIn!.complete();
    await tester.pumpAndSettle();
    expect(session.isConnected, isTrue);
    expect(session.webTabs, isEmpty);
    expect(manager.activeKind, TabKind.terminal);
  });

  testWidgets('closing the sign-in tab does not give the connect up: the '
      'shell shows the sign-in, and its Open link opens the tab again', (
    tester,
  ) async {
    final signIn = Completer<void>();
    await openBox(tester, _Host(signIn: signIn));
    await tester.tap(find.bySemanticsLabel('Open link'));
    await tester.pumpAndSettle();
    final session = (await opening)!;

    await tester.tap(find.byTooltip('Close login.tailscale.com'));
    await tester.pumpAndSettle();

    expect(session.webTabs, isEmpty);
    expect(session.connecting, isTrue);
    expect(manager.activeId, session.id);
    expect(manager.activeKind, TabKind.terminal);
    expect(find.text('This host wants you to sign in'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Open link'));
    await tester.pumpAndSettle();
    expect(manager.activeWeb, same(session.webTabs.single));

    signIn.complete();
    await tester.pumpAndSettle();
    expect(session.isConnected, isTrue);
    expect(session.webTabs, isEmpty);
    expect(manager.activeKind, TabKind.terminal);
    expect(find.text('This host wants you to sign in'), findsNothing);
  });

  testWidgets('closing the shell tab while it waits on a sign-in disposes '
      'the session, and the connection that comes through after is let go', (
    tester,
  ) async {
    final signIn = Completer<void>();
    final host = _Host(signIn: signIn);
    await openBox(tester, host);
    await tester.tap(find.bySemanticsLabel('Open link'));
    await tester.pumpAndSettle();
    final session = (await opening)!;

    await tester.tap(find.byTooltip('Close box'));
    await tester.pumpAndSettle();
    expect(manager.sessions, isEmpty);
    expect(
      () => ChangeNotifier.debugAssertNotDisposed(session),
      throwsFlutterError,
    );

    signIn.complete();
    await tester.pump();
    expect(host.attempts, 1);
    expect(host.disposed, isTrue);
  });

  testWidgets('closed while it waits on a sign-in, it gets no tab, and the '
      'connection that comes through after is let go', (tester) async {
    final signIn = Completer<void>();
    final host = _Host(signIn: signIn);
    await openBox(tester, host);

    // The scrim above the sheet, as a swipe down would.
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(await opening, isNull);
    expect(manager.sessions, isEmpty);

    signIn.complete();
    await tester.pump();
    expect(host.attempts, 1);
    expect(host.disposed, isTrue);
  });

  testWidgets("Attach lists the host's tmux sessions in the sheet once "
      'connected: Cancel gives it up with no tab, and a pick joins that '
      'session, by its name, in a tab of its own', (tester) async {
    const tmuxBox = HostProfile(
      id: 'host-1',
      label: 'box',
      host: '10.0.2.2',
      username: 'me',
      useTmux: true,
    );
    final host = _TmuxHost([
      '0 1 1789000000 1789000100 sshbox-abc',
      "1 2 1789000000 1789000200 my build; it's",
    ]);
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
    Future<LiveSession?> attach() {
      final opening = openInSheet(
        tester.element(find.byType(TabsShell)),
        manager,
        tmuxBox,
        secrets: _NoSecrets(),
        transport: (_, _) => host,
        pickTmux: true,
      );
      return opening;
    }

    var opening = attach();
    await tester.pumpAndSettle();
    expect(find.text('Resume a tmux session'), findsOneWidget);
    expect(find.text('sshbox-abc'), findsOneWidget);
    expect(find.textContaining('attached elsewhere'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Cancel'));
    await tester.pumpAndSettle();
    expect(await opening, isNull);
    expect(manager.sessions, isEmpty);
    expect(host.opened, isEmpty);

    opening = attach();
    await tester.pumpAndSettle();
    await tester.tap(find.text("my build; it's"));
    await tester.pumpAndSettle();
    final session = (await opening)!;
    expect(manager.sessions, [session]);
    expect(session.tmuxName, "my build; it's");
    expect(
      host.opened.single,
      allOf(
        isNot(contains('new-session')),
        contains('attach-session -t "=\$n"'),
        endsWith("sh 'my build; it'\\''s'"),
      ),
    );
  });

  testWidgets(
    'Resume on a host with tmux off joins the session for that tab '
    'alone: no new session, the saved host unchanged, a new tab still plain',
    (tester) async {
      expect(_box.useTmux, isFalse);
      final host = _TmuxHost(['0 1 1789000000 1789000100 work']);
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
      final resuming = openInSheet(
        tester.element(find.byType(TabsShell)),
        manager,
        _box,
        secrets: _NoSecrets(),
        transport: (_, _) => host,
        pickTmux: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('Resume a tmux session'), findsOneWidget);
      await tester.tap(find.text('work'));
      await tester.pumpAndSettle();
      final session = (await resuming)!;
      expect(session.tmuxName, 'work');
      expect(
        host.opened.single,
        allOf(
          isNot(contains('new-session')),
          contains('attach-session -t "=\$n"'),
        ),
      );
      expect(_box.useTmux, isFalse);
      // A new tab on the same saved host is a plain shell, as before.
      final plain = manager.create(_box, transport: (_, _) => _Host());
      expect(plain.host.useTmux, isFalse);
    },
  );

  testWidgets('Resume on a host with no tmux session says so and offers a '
      'New session, which makes one in the same tab', (tester) async {
    const tmuxBox = HostProfile(
      id: 'host-1',
      label: 'box',
      host: '10.0.2.2',
      username: 'me',
      useTmux: true,
    );
    final host = _TmuxHost([]);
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
    final opening = openInSheet(
      tester.element(find.byType(TabsShell)),
      manager,
      tmuxBox,
      secrets: _NoSecrets(),
      transport: (_, _) => host,
      pickTmux: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('No tmux sessions are running on box.'), findsOneWidget);
    expect(find.text('Resume a tmux session'), findsNothing);
    expect(host.opened, isEmpty);

    await tester.tap(find.bySemanticsLabel('New session'));
    await tester.pumpAndSettle();
    // The new one is the app's own, made rather than joined.
    expect(host.opened.single, isNot(contains('attach-session -t "=\$n"')));
    // Same tab, and the app's own session, not a joined one.
    final session = await opening;
    expect(manager.sessions, [session]);
    expect(LiveSession.tmuxNamePattern.hasMatch(session!.tmuxName), isTrue);
  });

  testWidgets('a session is ended from the Resume list after a confirm: it '
      'asks the host to kill that one by exact name, and the list shrinks', (
    tester,
  ) async {
    const tmuxBox = HostProfile(
      id: 'host-1',
      label: 'box',
      host: '10.0.2.2',
      username: 'me',
      useTmux: true,
    );
    final host = _TmuxHost([
      '0 1 1789000000 1789000100 sshbox-abc',
      '0 1 1789000000 1789000200 work',
    ]);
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
    final resuming = openInSheet(
      tester.element(find.byType(TabsShell)),
      manager,
      tmuxBox,
      secrets: _NoSecrets(),
      transport: (_, _) => host,
      pickTmux: true,
    );
    await tester.pumpAndSettle();
    expect(
      find.byTooltip(RegExp('^End session on the host')),
      findsNWidgets(2),
    );

    // Kept: nothing is sent.
    await tester.tap(find.byTooltip(RegExp('^End session on the host')).last);
    await tester.pumpAndSettle();
    expect(find.textContaining('End the tmux session'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Keep it'));
    await tester.pumpAndSettle();
    expect(host.ran.where((c) => c.contains('kill-session')), isEmpty);
    expect(find.text('work'), findsOneWidget);

    // Ended: that name alone, quoted as one argument, and the list is read
    // again.
    final ending = find.byTooltip(RegExp('^End session on the host'));
    final workRow = find.ancestor(
      of: find.text('work'),
      matching: find.byType(TuiSheetOption),
    );
    await tester.tap(find.descendant(of: workRow, matching: ending));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(TuiDialog),
        matching: findTuiButton('End session'),
      ),
    );
    await tester.pumpAndSettle();
    final kills = host.ran.where((c) => c.contains('kill-session')).toList();
    expect(kills, hasLength(1));
    expect(
      kills.single,
      allOf(contains('kill-session -t "=\$1"'), endsWith("sh 'work'")),
    );
    expect(find.text('work'), findsNothing);
    expect(find.text('sshbox-abc'), findsOneWidget);

    // The last one ended leaves nothing to resume: the sheet closes.
    await tester.tap(find.byTooltip(RegExp('^End session on the host')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(TuiDialog),
        matching: findTuiButton('End session'),
      ),
    );
    await tester.pumpAndSettle();
    expect(await resuming, isNull);
    expect(manager.sessions, isEmpty);
  });

  group('Open all in the Resume list', () {
    const tmuxBox = HostProfile(
      id: 'host-1',
      label: 'box',
      host: '10.0.2.2',
      username: 'me',
      useTmux: true,
    );
    setUp(shownToasts.clear);

    /// What was said, but for the stand-in refusing each tmux client.
    List<String> said() => [
      for (final toast in shownToasts)
        if (!toast.startsWith('Not using tmux')) toast,
    ];

    /// A row as the host's list prints it, the last written [wrote] seconds on.
    String row(
      String name, {
      int wrote = 0,
      int attached = 0,
      String program = 'zsh',
      String folder = '/home/me',
    }) => '$attached 1 1789000000 ${1789000100 + wrote} $program|$folder|$name';

    Future<Future<LiveSession?>> resume(
      WidgetTester tester,
      _TmuxHost host,
    ) async {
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
      final opening = openInSheet(
        tester.element(find.byType(TabsShell)),
        manager,
        tmuxBox,
        secrets: _NoSecrets(),
        transport: (_, _) => host,
        pickTmux: true,
      );
      await tester.pumpAndSettle();
      return opening;
    }

    /// Which session each tmux client asked for would have joined.
    List<String> joined(_TmuxHost host) => [
      for (final command in host.opened)
        RegExp(r"sh '([^']*)'$").firstMatch(command)![1]!,
    ];

    testWidgets('counts the ones not open here and gives each a tab in the '
        'order listed, attaching only the one shown', (tester) async {
      // A tab already on one of them.
      manager.add(
        manager.create(
          tmuxBox,
          tmuxName: 'sshbox-open',
          transport: (_, _) => _Host(),
        ),
      );
      final host = _TmuxHost([
        '@home /home/me',
        row('work é', wrote: 50, program: 'vim', folder: '/srv/two words'),
        row(
          'sshbox-abc',
          wrote: 40,
          program: 'claude',
          folder: '/home/me/dev/app',
        ),
        row('sshbox-def', wrote: 30, attached: 1),
        row('sshbox-open', wrote: 20),
        // tmux cannot be asked for it by name: listed, never opened.
        row(r'$1', wrote: 10),
      ]);
      final opening = await resume(tester, host);
      expect(find.text('claude · ~/dev/app'), findsOneWidget);
      expect(find.text('vim · /srv/two words'), findsOneWidget);
      // The name, small and last, on the line of the facts.
      expect(find.textContaining(RegExp(r'^1 window .* · work é$')), findsOne);
      expect(find.textContaining('attached elsewhere'), findsOneWidget);
      expect(findTuiButton('Open all (3)'), findsOneWidget);

      await tester.tap(findTuiButton('Open all (3)'));
      await tester.pumpAndSettle();
      final first = (await opening)!;
      expect(manager.sessions.map((s) => s.tmuxName), [
        'sshbox-open',
        'sshbox-abc',
        'sshbox-def',
        'work é',
      ]);
      expect(manager.active, first);
      expect(joined(host), ['sshbox-abc']);
      // Until it attaches, a tab is called by what runs in it.
      final waiting = manager.sessions.elementAt(2);
      expect(waiting.title, 'zsh · ~');
      expect(manager.sessions.last.title, 'vim · /srv/two words');

      // Shown, it joins its own session and makes none.
      manager.select(waiting.id);
      await tester.pumpAndSettle();
      expect(joined(host), ['sshbox-abc', 'sshbox-def']);
      expect(host.opened.last, isNot(contains('new-session')));
      expect(waiting.error, isNull);
      expect(said(), isEmpty);
    });

    testWidgets('the tabs come back after a restart, saved as joined', (
      tester,
    ) async {
      await manager.restoreTabs(hosts: [tmuxBox], databases: []);
      final host = _TmuxHost([row('one', wrote: 2), row('two', wrote: 1)]);
      final opening = await resume(tester, host);
      await tester.tap(findTuiButton('Open all (2)'));
      await tester.pumpAndSettle();
      await opening;

      final prefs = await SharedPreferences.getInstance();
      final saved = jsonDecode(prefs.getString('sshbox.tabs.v1')!) as Map;
      expect(
        [
          for (final tab in saved['sessions'] as List)
            ((tab as Map)['tmux'], tab['joined']),
        ],
        [('one', true), ('two', true)],
      );
      final restarted = SessionManager();
      addTearDown(restarted.dispose);
      await restarted.restoreTabs(hosts: [tmuxBox], databases: []);
      expect(restarted.sessions.map((s) => s.tmuxName), ['one', 'two']);
      // The one never shown is still called by what runs in it.
      expect(restarted.sessions.last.title, 'zsh · /home/me');
      expect(restarted.sessions.last.openedByResume, isFalse);
    });

    testWidgets('one that ended meanwhile gets no tab and is named, and the '
        'others open', (tester) async {
      final host = _TmuxHost([
        row('one', wrote: 3),
        row('gone one', wrote: 2),
        row('three', wrote: 1),
      ]);
      final opening = await resume(tester, host);
      host.sessions.removeAt(1);
      await tester.tap(findTuiButton('Open all (3)'));
      await tester.pumpAndSettle();
      await opening;
      expect(manager.sessions.map((s) => s.tmuxName), ['one', 'three']);
      expect(said(), ['Not opened, ended meanwhile: gone one.']);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('all of them ended meanwhile closes the sheet with no tab', (
      tester,
    ) async {
      final host = _TmuxHost([row('one', wrote: 2), row('two', wrote: 1)]);
      final opening = await resume(tester, host);
      host.sessions.clear();
      await tester.tap(findTuiButton('Open all (2)'));
      await tester.pumpAndSettle();
      expect(await opening, isNull);
      expect(manager.sessions, isEmpty);
      expect(shownToasts, ['Not opened, ended meanwhile: one, two.']);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("the app's own relays and Agent terminals are neither listed "
        'nor opened', (tester) async {
      final host = _TmuxHost([
        row('jeansh-relay-w-t', wrote: 4),
        row('ade_shop_web_1', wrote: 3),
        // The user's own, whatever it starts with.
        row('ade_notes', wrote: 5),
        row('one', wrote: 2),
        row('two', wrote: 1),
      ]);
      final opening = await resume(tester, host);
      expect(find.textContaining('jeansh-relay-'), findsNothing);
      expect(find.textContaining('ade_shop_web_1'), findsNothing);
      expect(find.textContaining('ade_notes'), findsOne);
      await tester.tap(findTuiButton('Open all (3)'));
      await tester.pumpAndSettle();
      await opening;
      expect(manager.sessions.map((s) => s.tmuxName), [
        'ade_notes',
        'one',
        'two',
      ]);
    });

    testWidgets('a host with only those has no session to resume', (
      tester,
    ) async {
      final opening = await resume(
        tester,
        _TmuxHost([row('jeansh-relay-w-t'), row('ade_w_p_1')]),
      );
      expect(find.text('Resume a tmux session'), findsNothing);
      expect(
        find.textContaining('No tmux sessions are running on box.'),
        findsOneWidget,
      );
      expect(findTuiButton('New session'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel(RegExp('^(Close|Cancel)\$')));
      await tester.pumpAndSettle();
      expect(await opening, isNull);
    });

    testWidgets('the End question names what runs and where, and who else is '
        'on it, and each ✕ says which', (tester) async {
      final host = _TmuxHost([
        row('one', attached: 1, program: 'claude', folder: '/home/me/app'),
        row('two'),
      ]);
      final opening = await resume(tester, host);
      final one = find.byTooltip(
        'End session on the host: claude · /home/me/app, one',
      );
      expect(one, findsOneWidget);
      expect(
        find.byTooltip('End session on the host: zsh · /home/me, two'),
        findsOneWidget,
      );
      await tester.tap(one);
      await tester.pumpAndSettle();
      expect(
        find.text('End claude · /home/me/app, the tmux session one?'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Everything running in it stops. Another device is attached to it.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel('Keep it'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pumpAndSettle();
      expect(await opening, isNull);
    });

    for (final width in const [375.0, 1100.0]) {
      testWidgets('at $width wide rows stand in line with their heading, and '
          'a long name is cut, not the facts before it', (tester) async {
        tester.view.physicalSize = Size(width, 760);
        tester.view.devicePixelRatio = 1;
        // The test font's letters are squares, twice as wide as the app's.
        tester.platformDispatcher.textScaleFactorTestValue = width > 600
            ? .5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final long = 'a-very-long-session-name-' * 9;
        final opening = await resume(
          tester,
          _TmuxHost([row(long, attached: 1), row('two')]),
        );
        expect(
          tester.getTopLeft(find.text('zsh · /home/me').first).dx,
          tester.getTopLeft(find.text('Resume a tmux session')).dx,
        );
        final line = find.textContaining('attached elsewhere');
        final said = tester.widget<Text>(line).data!;
        expect(said, endsWith('attached elsewhere · $long'));
        // Laid out whole up to the name, which is what is cut.
        final drawn = tester.renderObject<RenderParagraph>(
          find.descendant(of: line, matching: find.byType(RichText)),
        );
        bool shown(int at) => drawn
            .getBoxesForSelection(
              TextSelection(baseOffset: at, extentOffset: at + 1),
            )
            .isNotEmpty;
        expect(shown(said.indexOf(long) - 4), isTrue);
        expect(shown(said.length - 1), isFalse);
        // One line wherever the facts fit on one, with a short name too.
        final short = tester.widget<Text>(
          find.textContaining(RegExp(r' · two$')),
        );
        final wide = width > 600;
        expect(short.maxLines, wide ? 1 : greaterThan(1));
        await tester.tap(find.bySemanticsLabel('Cancel'));
        await tester.pumpAndSettle();
        expect(await opening, isNull);
      });
    }

    for (final window in const [Size(740, 360), Size(320, 480)]) {
      testWidgets('at text size 2 in a ${window.width.toInt()} by '
          '${window.height.toInt()} window, Open all can still be reached', (
        tester,
      ) async {
        tester.view.physicalSize = window;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final host = _TmuxHost([row('one', wrote: 2), row('two', wrote: 1)]);
        final opening = await resume(tester, host);
        final button = findTuiButton('Open all (2)');
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(button.hitTestable(), findsOneWidget);
        await tester.tap(button);
        await tester.pumpAndSettle();
        await opening;
        expect(manager.sessions, hasLength(2));
      });
    }

    testWidgets('one session to open offers no Open all', (tester) async {
      final host = _TmuxHost([row('only')]);
      final opening = await resume(tester, host);
      expect(find.text('Resume a tmux session'), findsOneWidget);
      expect(find.textContaining('Open all'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pumpAndSettle();
      expect(await opening, isNull);
    });

    testWidgets('30 sessions scroll under a title and buttons that stay, and '
        'all 30 open with one attach', (tester) async {
      final host = _TmuxHost([
        for (var i = 0; i < 30; i++) row('s$i', wrote: 30 - i),
      ]);
      final opening = await resume(tester, host);
      final title = find.text('Resume a tmux session');
      final button = findTuiButton('Open all (30)');
      final at = (tester.getTopLeft(title), tester.getTopLeft(button));
      expect(
        find.textContaining(RegExp(r' · s29$')).hitTestable(),
        findsNothing,
      );
      await tester.ensureVisible(find.textContaining(RegExp(r' · s29$')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(RegExp(r' · s29$')).hitTestable(),
        findsOneWidget,
      );
      expect((tester.getTopLeft(title), tester.getTopLeft(button)), at);
      expect(button.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(button);
      await tester.pumpAndSettle();
      await opening;
      expect(manager.sessions.map((s) => s.tmuxName), [
        for (var i = 0; i < 30; i++) 's$i',
      ]);
      expect(joined(host), ['s0']);
    });
  });

  group('the reminder for many tmux sessions', () {
    const tmuxBox = HostProfile(
      id: 'host-1',
      label: 'box',
      host: '10.0.2.2',
      username: 'me',
      useTmux: true,
    );
    final told = <(String, int)>[];

    setUp(() {
      told.clear();
      LiveSession.resetReminders();
      LiveSession.onManyTmuxSessions = (s, n) => told.add((s.host.id, n));
    });
    tearDown(() {
      LiveSession.onManyTmuxSessions = null;
      LiveSession.tmuxSessionLimit = () => 0;
    });

    Future<void> connect(
      _TmuxHost host, {
      HostProfile profile = tmuxBox,
    }) async {
      final session = manager.create(profile, transport: (_, _) => host);
      await session.connect(secrets: _NoSecrets());
      await Future<void>.delayed(Duration.zero);
    }

    _TmuxHost sessions(int n) => _TmuxHost([
      for (var i = 0; i < n; i++) '0 1 1789000000 1789000100 s$i',
    ]);

    test(
      'more than the limit is told once per host, attached or not',
      () async {
        LiveSession.tmuxSessionLimit = () => 2;
        await connect(sessions(3));
        expect(told, [('host-1', 3)]);
        // A second connect to the same host is not told again.
        await connect(sessions(4));
        expect(told, hasLength(1));
        // Another host is.
        await connect(
          sessions(3),
          profile: tmuxBox.copyWith(id: 'host-2', label: 'other'),
        );
        expect(told.map((t) => t.$1), ['host-1', 'host-2']);
      },
    );

    test('an Agent mode window never says it', () async {
      LiveSession.tmuxSessionLimit = () => 2;
      final session = manager.create(
        tmuxBox,
        transport: (_, _) => sessions(15),
        agentWindow: true,
      );
      await session.connect(secrets: _NoSecrets());
      await Future<void>.delayed(Duration.zero);
      expect(told, isEmpty);
    });

    test('the Agent mode window\'s own sessions (ade_*, jeansh-relay-*) do '
        'not count, the user\'s do', () async {
      LiveSession.tmuxSessionLimit = () => 2;
      final host = _TmuxHost([
        '0 1 1789000000 1789000100 ade_dev_dev_1',
        '0 1 1789000000 1789000100 ade_dev_dev_2',
        '0 1 1789000000 1789000100 jeansh-relay-dev-main',
        '0 1 1789000000 1789000100 jeansh-relay-dev-two',
        '0 1 1789000000 1789000100 work',
        '0 1 1789000000 1789000100 logs',
      ]);
      await connect(host);
      expect(told, isEmpty, reason: 'two of the user\'s are not over 2');
      LiveSession.resetReminders();
      await connect(
        _TmuxHost([
          '0 1 1789000000 1789000100 ade_dev_dev_1',
          '0 1 1789000000 1789000100 jeansh-relay-dev-main',
          '0 1 1789000000 1789000100 a',
          '0 1 1789000000 1789000100 b',
          '0 1 1789000000 1789000100 c',
        ]),
      );
      expect(told, [('host-1', 3)]);
    });

    test('at the limit, or under it, or with 0, says nothing', () async {
      LiveSession.tmuxSessionLimit = () => 3;
      await connect(sessions(3));
      expect(told, isEmpty);
      LiveSession.tmuxSessionLimit = () => 0;
      await connect(sessions(30));
      expect(told, isEmpty);
    });

    test('a host that is not using tmux is not counted', () async {
      LiveSession.tmuxSessionLimit = () => 1;
      final host = sessions(5);
      await connect(host, profile: tmuxBox.copyWith(useTmux: false));
      expect(told, isEmpty);
      expect(host.ran.where((c) => c.contains('list-sessions')), isEmpty);
    });

    test(
      'a failed count says nothing and is tried again next connect',
      () async {
        LiveSession.tmuxSessionLimit = () => 1;
        await connect(_ThrowingList());
        expect(told, isEmpty);
        await connect(sessions(2));
        expect(told, [('host-1', 2)]);
      },
    );
  });

  test('closing ends the session unless Settings keeps it running, and '
      'never ends one the app did not start', () {
    final own = manager.create(
      _box.copyWith(useTmux: true),
      transport: (_, _) => _Host(),
    );
    expect(own.ownTmux, isTrue);
    addTearDown(() => LiveSession.keepTmuxOnClose = () => false);
    expect(own.killsTmuxOnClose, isTrue);
    LiveSession.keepTmuxOnClose = () => true;
    expect(own.killsTmuxOnClose, isFalse);
  });

  test('the two tmux settings are saved and read back', () async {
    SharedPreferences.setMockInitialValues({});
    expect(closeKeepsTmux.value, isFalse);
    expect(tmuxSessionLimit.value, 5);
    await closeKeepsTmux.choose(true);
    await tmuxSessionLimit.choose(9);
    closeKeepsTmux.value = false;
    tmuxSessionLimit.value = 5;
    await closeKeepsTmux.load();
    await tmuxSessionLimit.load();
    expect(closeKeepsTmux.value, isTrue);
    expect(tmuxSessionLimit.value, 9);
    await tmuxSessionLimit.choose(-3);
    expect(tmuxSessionLimit.value, 0);
    await closeKeepsTmux.choose(false);
    await tmuxSessionLimit.choose(5);
  });

  testWidgets('a failure says why in the sheet, with Try again and Close; '
      'Close leaves no tab', (tester) async {
    final host = _Host(refuse: true);
    await openBox(tester, host);

    expect(find.text('Connection refused.'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Try again'));
    await tester.pumpAndSettle();
    expect(host.attempts, 2);
    expect(find.text('Connection refused.'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Close'));
    await tester.pumpAndSettle();
    expect(await opening, isNull);
    expect(manager.sessions, isEmpty);
    expect(find.byType(TerminalPage), findsNothing);
  });

  // #1161: the connect dialogs are the shared card on the theme's scrim.
  for (final MapEntry(key: theme, value: palette) in dialogPalettes.entries) {
    Future<BuildContext> wide(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(theme: jeanshTheme(palette), home: const Scaffold()),
      );
      return tester.element(find.byType(Scaffold));
    }

    testWidgets('the trust question, $theme: the card on the scrim; its title '
        'and buttons stay in a short window', (tester) async {
      final asked = confirmHostKey(await wide(tester), (
        host: _box,
        address: '10.0.2.2',
        fingerprint: _key,
        keyType: 'ssh-ed25519',
        pinned: 'SHA256:pinned',
        otherAddress: (address: '10.0.2.3', fingerprint: 'SHA256:other'),
      ));
      await tester.pumpAndSettle();
      expectDialogCard(tester, palette);

      tester.view.physicalSize = const Size(1200, 360);
      await tester.pumpAndSettle();
      await expectBodyScrolls(tester, [
        find.text('Host key of 10.0.2.2 changed'),
        find.bySemanticsLabel('Cancel'),
        find.bySemanticsLabel('Replace key'),
      ]);
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pumpAndSettle();
      expect(await asked, isFalse);
    });

    testWidgets('the connecting step, $theme: the card on the scrim; its title '
        'and Cancel stay over a long list of sessions', (tester) async {
      final host = _TmuxHost([
        for (var i = 0; i < 12; i++) '0 1 1789000000 1789000100 sshbox-$i',
      ]);
      final opening = openInSheet(
        await wide(tester),
        manager,
        _box.copyWith(useTmux: true),
        secrets: _NoSecrets(),
        transport: (_, _) => host,
        pickTmux: true,
      );
      await tester.pumpAndSettle();
      expectDialogCard(tester, palette);

      tester.view.physicalSize = const Size(1200, 420);
      await tester.pumpAndSettle();
      await expectBodyScrolls(tester, [
        find.text('Connect'),
        find.bySemanticsLabel('Cancel'),
      ]);
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pumpAndSettle();
      expect(await opening, isNull);
    });
  }

  testWidgets("a port forward's key is asked about in a sheet of its own, "
      'and closing it is a no', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    const HostKeyCheck check = (
      host: _box,
      address: '10.0.2.2',
      fingerprint: _key,
      keyType: 'ssh-ed25519',
      pinned: null,
      otherAddress: null,
    );

    var trusted = confirmHostKey(context, check);
    await tester.pumpAndSettle();
    expect(find.text(_key), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Trust & connect'));
    await tester.pumpAndSettle();
    expect(await trusted, isTrue);

    trusted = confirmHostKey(context, check);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(await trusted, isFalse);
  });

  testWidgets('a key reached over the alternative address is asked about '
      'under that address, and a disagreeing one is a warning', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    const alternative = '192.168.1.20';

    var trusted = confirmHostKey(context, (
      host: _box,
      address: alternative,
      fingerprint: _key,
      keyType: 'ssh-ed25519',
      pinned: null,
      otherAddress: null,
    ));
    await tester.pumpAndSettle();
    // The address that answered, never the saved 10.0.2.2 nothing was
    // reached at.
    expect(find.text('Trust box?'), findsOneWidget);
    expect(find.textContaining('10.0.2.2'), findsNothing);
    expect(
      find.textContaining('at its alternative address, $alternative'),
      findsOneWidget,
    );
    await tester.tap(find.bySemanticsLabel('Cancel'));
    await tester.pumpAndSettle();
    expect(await trusted, isFalse);

    // The same address, but the host's saved one is pinned to another key:
    // still a first connection here, so never "the host key has changed" —
    // and still said out loud, because this is what a squatted address looks
    // like.
    trusted = confirmHostKey(context, (
      host: _box,
      address: alternative,
      fingerprint: _key,
      keyType: 'ssh-ed25519',
      pinned: null,
      otherAddress: (address: '10.0.2.2', fingerprint: 'SHA256:other'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Trust box?'), findsOneWidget);
    expect(find.text('ED25519 key fingerprint'), findsOneWidget);
    expect(find.textContaining('changed'), findsNothing);
    expect(
      find.textContaining(
        'The other address of box, 10.0.2.2, is pinned to a different key',
      ),
      findsOneWidget,
    );
    expect(find.text('SHA256:other'), findsOneWidget);
    await tester.ensureVisible(find.bySemanticsLabel('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Cancel'));
    await tester.pumpAndSettle();
    expect(await trusted, isFalse);
  });

  testWidgets('a server\'s keyboard-interactive questions open a sheet in the '
      'tab shell, and its answers go back; the shell lets go on dispose', (
    tester,
  ) async {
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
    final prompt = IsolateTransport.onPrompt;
    expect(prompt, isNotNull);
    final answers = prompt!(
      const AuthPromptRequest(
        name: 'Two-factor',
        instruction: '',
        prompts: [AuthPromptField('Code: ', echo: true)],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AuthPromptForm), findsOneWidget);
    expect(find.text('Two-factor'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '314159');
    await tester.tap(find.bySemanticsLabel('Continue'));
    await tester.pumpAndSettle();
    expect(await answers, ['314159']);
    expect(find.byType(AuthPromptForm), findsNothing);

    // A second round, given up on: Cancel is null, and the sheet is gone.
    final second = prompt(
      const AuthPromptRequest(
        name: '',
        instruction: '',
        prompts: [AuthPromptField('Code: ', echo: true)],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Cancel'));
    await tester.pumpAndSettle();
    expect(await second, isNull);

    await tester.pumpWidget(const SizedBox());
    expect(IsolateTransport.onPrompt, isNull);
  });
}
