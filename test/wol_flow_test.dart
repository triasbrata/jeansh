import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/net/wol.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/connect_sheet.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart';

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String? value) async {}
  @override
  Future<void> purgeHost(String hostId) async {}
}

/// A host that says [errors] one after another to a connect, then answers.
class _Sleeper implements SessionTransport, TerminalSession {
  _Sleeper(this.errors);
  final List<String> errors;
  int attempts = 0;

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
    if (attempts <= errors.length) {
      throw SshSessionException(errors[attempts - 1]);
    }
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
  void resize(int c, int r, int pw, int ph) {}
  @override
  Future<void> dispose() async {}
}

const _timeout = 'Timed out reaching the host.';
const _asleep = HostProfile(
  id: 'sleepy',
  label: 'nas',
  host: '192.168.1.50',
  username: 'me',
  wol: true,
  wolMac: 'a8:bb:cc:dd:ee:f0',
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late List<String> woke;
  WakeHooks hooks({bool lan = true, Duration pause = Duration.zero}) =>
      WakeHooks(
        onLan: () async => lan,
        send: (mac) async => woke.add(mac),
        pause: pause,
        window: const Duration(minutes: 2),
        resendAfter: const Duration(days: 1),
      );
  setUp(() => woke = []);

  Future<Future<bool>> open(
    WidgetTester tester,
    _Sleeper transport, {
    HostProfile host = _asleep,
    WakeHooks? wake,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        builder: (context, child) => ToastLayer(child: child!),
        home: const Scaffold(body: SizedBox()),
      ),
    );
    final session = LiveSession(host: host, transport: (_, _) => transport);
    final shown = connectInSheet(
      tester.element(find.byType(Scaffold)),
      session,
      secrets: _NoSecrets(),
      inTab: (_) {},
      wake: wake ?? hooks(),
    );
    await tester.pumpAndSettle();
    return shown;
  }

  testWidgets('a timed-out connect offers Wake and retry, sends nothing until '
      'it is pressed, then tries again until the host is up', (tester) async {
    final host = _Sleeper([_timeout, _timeout, _timeout]);
    final shown = await open(tester, host);
    expect(find.text(_timeout), findsOneWidget);
    expect(find.byKey(const ValueKey('wake-retry')), findsOneWidget);
    expect(woke, isEmpty, reason: 'nothing is sent by itself');
    await tester.tap(find.byKey(const ValueKey('wake-retry')));
    await tester.pumpAndSettle();
    expect(woke, ['a8:bb:cc:dd:ee:f0']);
    expect(await shown, isTrue, reason: 'the retry came up');
    expect(host.attempts, 4, reason: 'one try, three after the wake');
    await tester.pumpAndSettle();
  });

  testWidgets('Waking shows, and Cancel stops the retries and gives the error '
      'back', (tester) async {
    final gate = Completer<void>();
    final host = _Sleeper(List.filled(50, _timeout));
    final shown = await open(
      tester,
      host,
      wake: WakeHooks(
        onLan: () async => true,
        send: (mac) async => woke.add(mac),
        pause: const Duration(seconds: 3),
        window: const Duration(minutes: 2),
        resendAfter: const Duration(days: 1),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('wake-retry')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('waking')), findsOneWidget);
    expect(find.textContaining('Waking nas…'), findsOneWidget);
    await tester.tap(find.text('Cancel', findRichText: true));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('waking')), findsNothing);
    final tries = host.attempts;
    await tester.pump(const Duration(seconds: 30));
    expect(host.attempts, tries, reason: 'no more tries after Cancel');
    expect(find.text(_timeout), findsOneWidget);
    expect(woke, hasLength(1));
    gate.complete();
    await tester.tap(find.text('Close', findRichText: true));
    await tester.pumpAndSettle();
    expect(await shown, isFalse);
  });

  testWidgets('a refusal while waking stops the retries: the machine is up', (
    tester,
  ) async {
    final host = _Sleeper([_timeout, 'Connection refused.']);
    await open(tester, host);
    await tester.tap(find.byKey(const ValueKey('wake-retry')));
    await tester.pumpAndSettle();
    expect(find.text('Connection refused.'), findsOneWidget);
    expect(host.attempts, 2);
    expect(find.byKey(const ValueKey('wake-retry')), findsNothing);
  });

  testWidgets('no button without a MAC, off a local network, or for a '
      'failure that is not a sleeping machine\'s', (tester) async {
    await open(
      tester,
      _Sleeper([_timeout]),
      host: _asleep.copyWith(wolMac: ''),
    );
    expect(find.byKey(const ValueKey('wake-retry')), findsNothing);
    await tester.pumpWidget(const SizedBox());

    await open(tester, _Sleeper([_timeout]), wake: hooks(lan: false));
    expect(find.text(_timeout), findsOneWidget);
    expect(find.byKey(const ValueKey('wake-retry')), findsNothing);
    await tester.pumpWidget(const SizedBox());

    await open(
      tester,
      _Sleeper([
        'Authentication rejected. Check the username and credentials.',
      ]),
    );
    expect(find.byKey(const ValueKey('wake-retry')), findsNothing);
    await tester.pumpWidget(const SizedBox());

    await open(
      tester,
      _Sleeper([_timeout]),
      host: _asleep.copyWith(wol: false),
    );
    expect(find.byKey(const ValueKey('wake-retry')), findsNothing);
  });

  testWidgets('a packet that cannot be sent says so and stays on the error', (
    tester,
  ) async {
    await open(
      tester,
      _Sleeper([_timeout]),
      wake: WakeHooks(
        onLan: () async => true,
        send: (_) async => throw const WakeNotOnLan(),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('wake-retry')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('same network'), findsOneWidget);
    expect(find.text(_timeout), findsOneWidget);
  });

  group('Home\'s menu', () {
    Future<void> pump(
      WidgetTester tester,
      HostProfile host,
      WakeHooks wake,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = HostRepository(_NoSecrets());
      await repo.upsert(host);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          builder: (context, child) => ToastLayer(child: child!),
          home: HostsPage(
            repository: repo,
            secrets: _NoSecrets(),
            sessions: SessionManager(),
            onOpenHost: (_) async {},
            wake: wake,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('Wake sends the packet and says so; off a LAN it says it needs '
        'the same network and sends nothing', (tester) async {
      await pump(tester, _asleep, hooks());
      await tester.tap(find.byType(TuiMenuButton<VoidCallback>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wake'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(woke, ['a8:bb:cc:dd:ee:f0']);
      expect(find.text('Wake packet sent to nas.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpWidget(const SizedBox());

      woke.clear();
      await pump(tester, _asleep, hooks(lan: false));
      await tester.tap(find.byType(TuiMenuButton<VoidCallback>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wake'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(woke, isEmpty);
      expect(
        find.text('Wake-on-LAN needs the same network as nas.'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a host that cannot be woken has no Wake in its menu', (
      tester,
    ) async {
      await pump(tester, _asleep.copyWith(wol: false), hooks());
      await tester.tap(find.byType(TuiMenuButton<VoidCallback>).first);
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Wake'), findsNothing);
    });
  });
}
