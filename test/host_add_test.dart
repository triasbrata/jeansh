import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/secret_ask.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/host_actions.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'fake_web_view.dart';
import 'tui_finders.dart';

const _fingerprint = 'SHA256:q1w2e3r4t5y6u7i8o9p0';

/// A host as a connect meets it: it asks about its key until that was
/// trusted once, then refuses while [refuse] says so.
class _Sshd implements SessionTransport, TerminalSession {
  _Sshd({this.refuse = false, this.asks = true, this.needsPassword = false});

  /// Stops for a password that is not saved, before it dials.
  final bool needsPassword;

  bool refuse;
  bool asks;

  /// Held, after the key was answered, until a test lets it go.
  Completer<void>? hold;

  /// A Tailscale sign-in it stops at.
  Completer<void>? signIn;

  Future<bool> Function(HostKeyCheck check)? confirm;
  void Function(String banner) banner = (_) {};

  /// Every host connected to, and the password it could read.
  final hosts = <HostProfile>[];
  final passwords = <String?>[];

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
    hosts.add(host);
    passwords.add(await secrets.read(SecretKeys.password(host.id)));
    if (needsPassword && (passwords.last ?? '').isEmpty) {
      throw SecretException(
        'Needs its password.',
        host: host,
        kind: SecretKind.password,
      );
    }
    if (asks) {
      final trusted = await confirm!((
        host: host,
        address: host.host,
        fingerprint: _fingerprint,
        keyType: 'ssh-ed25519',
        pinned: null,
        otherAddress: null,
      ));
      if (!trusted) {
        throw const SshSessionException('The host key was not trusted.');
      }
      asks = false;
    }
    if (signIn case final signIn?) {
      banner('To authenticate, visit: https://login.tailscale.com/a/1a2b');
      await signIn.future;
    }
    await hold?.future;
    if (refuse) throw const SshSessionException('Connection refused.');
    status.value = SessionStatus.connected;
    return this;
  }

  @override
  final ValueNotifier<SessionStatus> status = ValueNotifier(
    SessionStatus.connecting,
  );

  @override
  Stream<String> get output =>
      StreamController<String>(onCancel: () async {}).stream;

  @override
  String? get failure => null;

  @override
  void send(String data) {}

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}

  @override
  Future<void> dispose() async {}
}

class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final opened = <String>[];
  bool done = false;

  Future<List<HostProfile>> get saved => repository.load();
  Future<String?> password(String id) => secrets.read(SecretKeys.password(id));
}

void _size(WidgetTester tester, {required bool narrow}) {
  tester.view.physicalSize = narrow
      ? const Size(412, 915)
      : const Size(1000, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Presses a button that starts "Add host" over [sshd].
Future<_Rig> _add(
  WidgetTester tester,
  _Sshd sshd, {
  bool narrow = false,
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  WebViewPlatform.instance = FakeWebViewPlatform();
  _size(tester, narrow: narrow);
  final rig = _Rig();
  addTearDown(rig.sessions.closeAll);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => unawaited(
              addHostAndConnect(
                context,
                repository: rig.repository,
                secrets: rig.secrets,
                sessions: rig.sessions,
                open: (id) async => rig.opened.add(id),
                transport: (confirm, banner) => sshd
                  ..confirm = confirm
                  ..banner = banner,
              ).whenComplete(() => rig.done = true),
            ),
            child: const Text('add'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('add'));
  await tester.pumpAndSettle();
  return rig;
}

Future<void> _tap(WidgetTester tester, String button) async {
  final found = find.bySemanticsLabel(button);
  await tester.ensureVisible(found);
  await tester.tap(found);
  await tester.pumpAndSettle();
}

/// The fields a connect needs, in the dialog, then "Add & connect".
Future<void> _fill(WidgetTester tester, {String host = 'me@10.0.0.9'}) async {
  await tester.enterText(findTuiField('Host'), host);
  await openHostTab(tester, 'Sign-in');
  await tester.enterText(findTuiField('Password'), 'hunter2');
  await _tap(tester, 'Add & connect');
}

/// A new host has Agent mode on (#1339): off, for a test whose host is to open
/// in a terminal tab.
Future<void> _agentModeOff(WidgetTester tester) async {
  await openHostTab(tester, 'Session');
  await tester.tap(findTuiSwitchTrack('Agent mode'));
  await openHostTab(tester, 'General');
}

void main() {
  testWidgets('trusting the key saves the host and its password while the '
      'connect goes on, and the tab opens once it is up', (tester) async {
    final sshd = _Sshd()..hold = Completer();
    final rig = await _add(tester, sshd);
    await _agentModeOff(tester);
    await _fill(tester);

    expect(find.byType(Dialog), findsOneWidget);
    expect(find.textContaining('discards the host'), findsOneWidget);
    // The connect reads the password typed, though nothing is saved yet.
    expect(sshd.passwords, ['hunter2']);
    expect(await rig.saved, isEmpty);
    expect(await rig.password(sshd.hosts.single.id), isNull);

    await tester.tap(find.bySemanticsLabel('Trust & connect'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final host = (await rig.saved).single;
    expect(
      (host.host, host.username, host.environment),
      ('10.0.0.9', 'me', HostEnvironment.dev),
    );
    expect(await rig.password(host.id), 'hunter2');
    expect(rig.sessions.sessions, isEmpty);

    sshd.hold!.complete();
    await tester.pumpAndSettle();
    expect(rig.sessions.sessions.single.host.id, host.id);
    expect(rig.done, isTrue);
    expect(rig.opened, isEmpty);
  });

  testWidgets('Cancel on the trust prompt discards the host', (tester) async {
    final sshd = _Sshd();
    final rig = await _add(tester, sshd);
    await _fill(tester);

    await _tap(tester, 'Cancel');

    expect(await rig.saved, isEmpty);
    expect(await rig.password(sshd.hosts.single.id), isNull);
    expect(rig.sessions.sessions, isEmpty);
    expect(find.byType(Dialog), findsNothing);
    expect(rig.done, isTrue);
  });

  testWidgets('a tap beside the trust prompt throws nothing away, and the '
      "system's back cancels it", (tester) async {
    final rig = await _add(tester, _Sshd(), narrow: true);
    await tester.enterText(findTuiField('Host'), 'me@10.0.0.9');
    await _tap(tester, 'Add & connect');
    expect(find.text('First connection to me@10.0.0.9'), findsOneWidget);
    // The phone's board says what Cancel does under the button, not above.
    expect(
      tester.getTopLeft(find.textContaining('discards the host')).dy,
      greaterThan(tester.getBottomLeft(find.bySemanticsLabel('Cancel').last).dy),
    );

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('First connection to me@10.0.0.9'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('First connection to me@10.0.0.9'), findsNothing);
    expect(await rig.saved, isEmpty);
    expect(rig.done, isTrue);
  });

  for (final narrow in [false, true]) {
    testWidgets('a host that cannot be reached can be saved without '
        'connecting, on a ${narrow ? 'phone' : 'desktop'}', (tester) async {
      final sshd = _Sshd(refuse: true, asks: false);
      final rig = await _add(tester, sshd, narrow: narrow);
      await tester.enterText(findTuiField('Host'), 'me@10.0.0.9');
      await _tap(tester, 'Add & connect');

      expect(find.text("Couldn't connect"), findsOneWidget);
      expect(find.textContaining('Connection refused.'), findsOneWidget);
      expect(find.textContaining('discards the host'), findsOneWidget);
      await _tap(tester, narrow ? 'Retry' : 'Try again');
      expect(sshd.hosts, hasLength(2));
      expect(await rig.saved, isEmpty);

      await _tap(tester, 'Save without connecting');
      expect((await rig.saved).single.host, '10.0.0.9');
      expect(rig.sessions.sessions, isEmpty);
      expect(rig.done, isTrue);
    });
  }

  for (final narrow in [false, true]) {
    for (final pinned in [false, true]) {
      testWidgets('Cancel on the password question leaves a new host to be '
          'saved without connecting, on a ${narrow ? 'phone' : 'desktop'}'
          '${pinned ? ', its key pinned before' : ''}', (tester) async {
        final sshd = _Sshd(needsPassword: true);
        final rig = await _add(
          tester,
          sshd,
          narrow: narrow,
          prefs: {
            if (pinned)
              'sshbox.knownhosts.v2': jsonEncode({
                '10.0.0.9:22': {'ssh-ed25519': _fingerprint},
              }),
          },
        );
        await tester.enterText(findTuiField('Host'), 'me@10.0.0.9');
        await tester.enterText(findTuiField('Name'), 'bare');
        await _tap(tester, 'Add & connect');
        expect(find.text('Password for bare'), findsOneWidget);

        await _tap(tester, 'Cancel');
        expect(find.text("Couldn't connect"), findsOneWidget);
        expect(await rig.saved, isEmpty);

        // The next try asks again.
        await _tap(tester, narrow ? 'Retry' : 'Try again');
        expect(find.text('Password for bare'), findsOneWidget);
        await _tap(tester, 'Cancel');

        await _tap(tester, 'Save without connecting');
        final host = (await rig.saved).single;
        expect(host.label, 'bare');
        expect(await rig.password(host.id), isNull);
        expect(rig.sessions.sessions, isEmpty);
        expect(rig.done, isTrue);
      });
    }
  }

  testWidgets('Cancel on the password question, then Cancel, discards a new '
      'host', (tester) async {
    final rig = await _add(tester, _Sshd(needsPassword: true));
    await tester.enterText(findTuiField('Host'), 'me@10.0.0.9');
    await _tap(tester, 'Add & connect');
    await _tap(tester, 'Cancel');

    await _tap(tester, 'Cancel');

    expect(await rig.saved, isEmpty);
    expect(rig.sessions.sessions, isEmpty);
    expect(find.byType(Dialog), findsNothing);
    expect(rig.done, isTrue);
  });

  testWidgets('Cancel after a failed connect discards the host', (
    tester,
  ) async {
    final rig = await _add(tester, _Sshd(refuse: true, asks: false));
    await _fill(tester);

    await _tap(tester, 'Cancel');

    expect(await rig.saved, isEmpty);
    expect(rig.done, isTrue);
  });

  testWidgets('Edit host after a failed connect goes back to the unsaved host '
      'with what was typed, and connects the new address', (tester) async {
    final sshd = _Sshd(refuse: true, asks: false);
    final rig = await _add(tester, sshd);
    await _agentModeOff(tester);
    await _fill(tester);

    await _tap(tester, 'Edit host');
    // Still adding: nothing saved, the password kept.
    expect(find.text('Add host'), findsOneWidget);
    expect(await rig.saved, isEmpty);
    expect(
      tester.widget<TextField>(findTuiField('Host')).controller!.text,
      '10.0.0.9',
    );
    sshd.refuse = false;
    await tester.enterText(findTuiField('Host'), '10.0.0.10');
    await _tap(tester, 'Add & connect');

    expect(sshd.passwords.last, 'hunter2');
    expect(sshd.hosts.last.id, sshd.hosts.first.id);
    final host = (await rig.saved).single;
    expect(host.host, '10.0.0.10');
    // Turned off before the failed connect, and off still (#1339).
    expect(host.agentMode, isFalse);
    expect(await rig.password(host.id), 'hunter2');
    expect(rig.sessions.sessions, hasLength(1));
  });

  testWidgets('a failure after the key was trusted keeps the host: no discard, '
      'and Edit host edits the saved one', (tester) async {
    final sshd = _Sshd(refuse: true);
    final rig = await _add(tester, sshd);
    await _fill(tester);
    await _tap(tester, 'Trust & connect');

    expect((await rig.saved), hasLength(1));
    expect(find.bySemanticsLabel('Save without connecting'), findsNothing);
    expect(find.textContaining('discards the host'), findsNothing);
    expect(find.bySemanticsLabel('Close'), findsOneWidget);

    await _tap(tester, 'Edit host');
    expect(find.textContaining('Edit host · '), findsOneWidget);
    await tester.enterText(findTuiField('Name'), 'renamed');
    await _tap(tester, 'Save');
    expect((await rig.saved).single.label, 'renamed');
    expect(rig.sessions.sessions, isEmpty);
    expect(rig.done, isTrue);
  });

  testWidgets('a key pinned by an earlier connect counts as trusted', (
    tester,
  ) async {
    final rig = await _add(
      tester,
      _Sshd(refuse: true, asks: false),
      prefs: {
        'sshbox.knownhosts.v2': jsonEncode({
          '10.0.0.9:22': {'ssh-ed25519': _fingerprint},
        }),
      },
    );
    await _fill(tester);

    expect((await rig.saved), hasLength(1));
    expect(find.bySemanticsLabel('Save without connecting'), findsNothing);
    await _tap(tester, 'Close');
    expect((await rig.saved), hasLength(1));
    expect(rig.done, isTrue);
  });

  testWidgets('an Agent mode host, as a new one is, is opened in its own way '
      'once up', (tester) async {
    final sshd = _Sshd();
    final rig = await _add(tester, sshd);
    await _fill(tester);
    await _tap(tester, 'Trust & connect');

    final host = (await rig.saved).single;
    expect(host.agentMode, isTrue);
    expect(rig.opened, [host.id]);
    expect(rig.sessions.sessions, isEmpty);
  });

  testWidgets('a sign-in keeps the host and gives it its tab', (tester) async {
    final sshd = _Sshd(asks: false)..signIn = Completer();
    final rig = await _add(tester, sshd);
    await tester.enterText(findTuiField('Host'), 'me@10.0.0.9');
    await tester.tap(find.bySemanticsLabel('Add & connect'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.bySemanticsLabel('Open link'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect((await rig.saved), hasLength(1));
    expect(rig.sessions.sessions, hasLength(1));
    expect(rig.done, isTrue);
    sshd.signIn!.complete();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('closing the editor adds nothing', (tester) async {
    final sshd = _Sshd();
    final rig = await _add(tester, sshd);
    await _tap(tester, 'Cancel');
    expect(sshd.hosts, isEmpty);
    expect(await rig.saved, isEmpty);
    expect(rig.done, isTrue);
  });

  test(
    'a draft holds secrets until committed, then is the real store',
    () async {
      SharedPreferences.setMockInitialValues({});
      final real = InMemorySecretStore();
      final draft = DraftSecrets(real);
      final repository = HostRepository(real);
      const host = HostProfile(id: 'a', label: 'a', host: 'h', username: 'u');
      final password = SecretKeys.password('a');
      final key = SecretKeys.privateKey('a');

      await draft.write(password, 'one');
      await draft.write(key, 'two');
      await draft.write(key, null);
      expect(await draft.read(password), 'one');
      expect(await real.read(password), isNull);
      await draft.purgeHost('a');
      expect(await draft.read(password), isNull);
      expect(draft.committed, isFalse);

      await draft.write(password, 'three');
      await draft.commit(repository, host);
      await draft.commit(repository, host);
      expect(await real.read(password), 'three');
      expect((await repository.load()).single.id, 'a');
      await draft.write(password, 'four');
      expect(await real.read(password), 'four');
      await draft.purgeHost('a');
      expect(await real.read(password), isNull);
    },
  );

  testWidgets('deleteHost asks, then removes the host and its secrets', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    _size(tester, narrow: false);
    final rig = _Rig();
    addTearDown(rig.sessions.closeAll);
    const host = HostProfile(id: 'a', label: 'box', host: 'h', username: 'u');
    await rig.repository.upsert(host);
    await rig.secrets.write(SecretKeys.password('a'), 'pw');
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));

    Future<bool> delete() => deleteHost(
      context,
      repository: rig.repository,
      sessions: rig.sessions,
      host: host,
    );
    var asked = delete();
    await tester.pumpAndSettle();
    await _tap(tester, 'Cancel');
    expect(await asked, isFalse);
    expect(await rig.saved, hasLength(1));

    asked = delete();
    await tester.pumpAndSettle();
    await _tap(tester, 'Delete');
    expect(await asked, isTrue);
    expect(await rig.saved, isEmpty);
    expect(await rig.password('a'), isNull);
  });

  testWidgets('a shell tab\'s Edit session… opens its host in the editor, '
      'saves to the open tab, and deletes it', (tester) async {
    SharedPreferences.setMockInitialValues({});
    _size(tester, narrow: false);
    final rig = _Rig();
    addTearDown(rig.sessions.closeAll);
    const host = HostProfile(id: 'a', label: 'box', host: 'h', username: 'u');
    await rig.repository.upsert(host);
    await tester.pumpWidget(
      MaterialApp(
        home: TabsShell(
          repository: rig.repository,
          secrets: rig.secrets,
          sessions: rig.sessions,
          onOpenHost: (_) async {},
        ),
      ),
    );
    final session = rig.sessions.create(
      host,
      transport: (confirm, banner) => _Sshd(asks: false),
    );
    rig.sessions.add(session);
    await tester.pumpAndSettle();

    Future<void> edit() async {
      await tester.longPress(find.text('box').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit session…'));
      await tester.pumpAndSettle();
    }

    await edit();
    expect(find.text('Edit host · box'), findsOneWidget);
    await tester.enterText(findTuiField('Name'), 'renamed');
    await tester.tap(find.bySemanticsLabel('Save'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(session.host.label, 'renamed');

    await tester.longPress(find.text('renamed').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit session…'));
    await tester.pumpAndSettle();
    await _tap(tester, 'Delete host…');
    await _tap(tester, 'Delete');
    expect(await rig.saved, isEmpty);
    expect(rig.sessions.sessions, isEmpty);
    expect(find.byType(HostEditPage), findsNothing);
  });

  testWidgets('deleteHost offers to forget the host key', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sshbox.knownhosts.v2': jsonEncode({
        'h:22': {'ssh-ed25519': _fingerprint},
      }),
    });
    _size(tester, narrow: false);
    final rig = _Rig();
    addTearDown(rig.sessions.closeAll);
    const host = HostProfile(id: 'a', label: 'box', host: 'h', username: 'u');
    await rig.repository.upsert(host);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final asked = deleteHost(
      tester.element(find.byType(Scaffold)),
      repository: rig.repository,
      sessions: rig.sessions,
      host: host,
    );
    await tester.pumpAndSettle();
    await _tap(tester, 'Delete');
    expect(find.text('Forget its host key too?'), findsOneWidget);
    await _tap(tester, 'Forget');
    expect(await asked, isTrue);
    expect(await KnownHostStore().pinnedKey('h', 22), isNull);
  });
}
