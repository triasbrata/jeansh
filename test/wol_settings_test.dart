import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/net/mac_discovery.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'tui_finders.dart';

const _box = HostProfile(
  id: 'box',
  label: 'box',
  host: '192.168.1.50',
  username: 'me',
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<HostRepository> open(WidgetTester tester, HostProfile host) async {
    await tester.binding.setSurfaceSize(const Size(800, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final secrets = InMemorySecretStore();
    final repo = HostRepository(secrets);
    await repo.upsert(host);
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: HostEditPage(repository: repo, secrets: secrets, existing: host),
      ),
    );
    await tester.pumpAndSettle();
    return repo;
  }

  Future<void> tapSwitch(WidgetTester tester) =>
      tester.tap(findTuiSwitchTrack('Wake-on-LAN'));

  bool switchOn(WidgetTester tester) =>
      tester.widget<TuiSwitch>(find.byKey(const ValueKey('wol-switch'))).value;
  bool switchEnabled(WidgetTester tester) =>
      tester
          .widget<TuiSwitch>(find.byKey(const ValueKey('wol-switch')))
          .onChanged !=
      null;

  testWidgets('auto discovery, no MAC yet: the option is greyed and says why', (
    tester,
  ) async {
    await open(tester, _box);
    expect(find.text('Wake-on-LAN'.toUpperCase()), findsWidgets);
    expect(
      find.text('No MAC address yet. Connect once, and Jeansh finds it.'),
      findsOneWidget,
    );
    expect(
      find.text('No MAC address yet. Connect once, or enter it.'),
      findsOneWidget,
    );
    expect(switchEnabled(tester), isFalse);
    expect(switchOn(tester), isFalse);
    // Greyed means a tap does nothing.
    await tapSwitch(tester);
    await tester.pump();
    expect(switchOn(tester), isFalse);
  });

  testWidgets('a found MAC is shown read-only with its date, and the option '
      'turns on and is saved', (tester) async {
    final repo = await open(
      tester,
      _box.copyWith(wolMac: 'a8:bb:cc:dd:ee:f0', wolFound: '2026-12-14'),
    );
    expect(find.text('a8:bb:cc:dd:ee:f0 · found 2026-12-14'), findsOneWidget);
    expect(find.byKey(const ValueKey('wol-mac')), findsNothing);
    expect(switchEnabled(tester), isTrue);
    await tapSwitch(tester);
    await tester.pump();
    expect(switchOn(tester), isTrue);
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    final saved = (await repo.load()).single;
    expect(
      (saved.wol, saved.wolAuto, saved.wolMac, saved.wolFound),
      (true, true, 'a8:bb:cc:dd:ee:f0', '2026-12-14'),
    );
  });

  testWidgets('manual: a typed MAC is validated, any separator, saved '
      'normalised, and enables the option', (tester) async {
    final repo = await open(tester, _box);
    await tester.tap(find.text('MANUAL', findRichText: true));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wol-mac')), findsOneWidget);
    expect(switchEnabled(tester), isFalse);
    await tester.enterText(findTuiField('MAC address'), 'not a mac');
    await tester.pump();
    expect(switchEnabled(tester), isFalse);
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(find.text('That is not a MAC address.'), findsOneWidget);
    expect((await repo.load()).single.wolMac, '', reason: 'not saved');

    await tester.enterText(findTuiField('MAC address'), 'A8-BB-CC-DD-EE-F0');
    await tester.pump();
    expect(switchEnabled(tester), isTrue);
    await tapSwitch(tester);
    await tester.pump();
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    final saved = (await repo.load()).single;
    expect(
      (saved.wol, saved.wolAuto, saved.wolMac, saved.wolFound),
      (true, false, 'a8:bb:cc:dd:ee:f0', ''),
    );
  });

  testWidgets('a MAC cleared turns the option off when saved', (tester) async {
    final repo = await open(
      tester,
      _box.copyWith(wol: true, wolAuto: false, wolMac: 'a8:bb:cc:dd:ee:f0'),
    );
    expect(switchOn(tester), isTrue);
    await tester.enterText(findTuiField('MAC address'), '');
    await tester.pump();
    expect(switchEnabled(tester), isFalse);
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    final saved = (await repo.load()).single;
    expect((saved.wol, saved.wolMac), (false, ''));
  });

  group('the repository', () {
    test(
      'keeps a found MAC with the date, only for auto, only on change',
      () async {
        final repo = HostRepository(InMemorySecretStore());
        await repo.upsert(_box);
        await repo.upsert(
          _box.copyWith(
            id: 'typed',
            wolAuto: false,
            wolMac: 'a8:00:00:00:00:01',
          ),
        );
        final day = DateTime.utc(2026, 12, 15, 3);
        expect(
          await repo.saveFoundMac('box', 'a8:bb:cc:dd:ee:f0', day),
          isTrue,
        );
        expect(
          await repo.saveFoundMac('box', 'a8:bb:cc:dd:ee:f0', day),
          isFalse,
        );
        expect(
          await repo.saveFoundMac('gone', 'a8:bb:cc:dd:ee:f0', day),
          isFalse,
        );
        expect(
          await repo.saveFoundMac('typed', 'a8:bb:cc:dd:ee:f0', day),
          isFalse,
          reason: 'a typed MAC is never overwritten',
        );
        final hosts = {for (final h in await repo.load()) h.id: h};
        expect(hosts['box']!.wolMac, 'a8:bb:cc:dd:ee:f0');
        expect(hosts['box']!.wolFound, '2026-12-15');
        expect(hosts['typed']!.wolMac, 'a8:00:00:00:00:01');
        // And it changes when the card does.
        expect(
          await repo.saveFoundMac('box', 'a8:bb:cc:dd:ee:f1', day),
          isTrue,
        );
      },
    );
  });

  group('after a connect', () {
    Future<(HostRepository, _Sshd)> connect(
      HostProfile host, {
      String hostMac = 'linux',
    }) async {
      final secrets = InMemorySecretStore();
      final repo = HostRepository(secrets);
      await repo.upsert(host);
      final sshd = _Sshd(hostMac);
      final session = LiveSession(host: host, transport: (_, _) => sshd);
      await session.connect(secrets: secrets);
      // The discovery runs beside the connect, never waited on.
      for (var i = 0; i < 40 && !sshd.done; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return (repo, sshd);
    }

    test(
      'auto: the host is asked and the card it answered on is saved',
      () async {
        final (repo, sshd) = await connect(_box);
        expect(sshd.asked.any((c) => c.contains('@@conn')), isTrue);
        final h = (await repo.load()).single;
        expect(h.wolMac, '52:54:00:12:34:56');
        expect(h.wolFound, isNotEmpty);
        expect(
          h.wol,
          isFalse,
          reason: 'the option stays the user\'s to turn on',
        );
      },
    );

    test('a Windows host is asked with getmac', () async {
      final (repo, sshd) = await connect(_box, hostMac: 'windows');
      expect(sshd.asked.last, windowsMacCommand);
      expect((await repo.load()).single.wolMac, 'a8:a1:59:12:34:56');
    });

    test('manual: the host is not asked at all', () async {
      final (repo, sshd) = await connect(
        _box.copyWith(wolAuto: false, wolMac: 'a8:00:00:00:00:01'),
      );
      expect(sshd.asked.where((c) => c.contains('@@conn')), isEmpty);
      expect((await repo.load()).single.wolMac, 'a8:00:00:00:00:01');
    });

    test('a host that says nothing leaves the profile as it was', () async {
      final (repo, _) = await connect(_box, hostMac: 'none');
      expect((await repo.load()).single.wolMac, '');
    });
  });
}

/// A host that answers [macDiscoveryScript] or `getmac` the way [kind] does.
class _Sshd implements SessionTransport, TerminalSession, CommandCapable {
  _Sshd(this.kind);
  final String kind;
  final asked = <String>[];
  bool done = false;

  @override
  Stream<String> run(String command, {bool pty = false}) {
    asked.add(command);
    done = true;
    if (command == windowsMacCommand && kind == 'windows') {
      return Stream.fromIterable([
        '"Connection Name","Network Adapter","Physical Address","Transport Name"',
        '"Ethernet","Intel","A8-A1-59-12-34-56","\\Device\\Tcpip_{1}"',
      ]);
    }
    if (command.contains('@@conn') && kind == 'linux') {
      return Stream.fromIterable(_linux.split('\n'));
    }
    return const Stream.empty();
  }

  static const _linux = '''
@@conn 10.0.0.99 51234 10.0.0.5 22
@@uname
Linux
@@addr
2: eth0    inet 10.0.0.5/24 brd 10.0.0.255 scope global eth0\\       valid_lft forever
@@link
2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc fq_codel state UP\\    link/ether 52:54:00:12:34:56 brd ff:ff:ff:ff:ff:ff
@@route
default via 10.0.0.1 dev eth0 proto dhcp src 10.0.0.5
@@end''';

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
