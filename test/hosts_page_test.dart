import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/models/os_info.dart';
import 'package:sshbox/src/notifications/notify_key.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/sync/moved_gate.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/known_hosts_page.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_relay.dart';

/// A shell that is up the moment it is asked for.
class _Shell implements SessionTransport, TerminalSession {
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
  Future<void> dispose() async {}

  /// send, resize and failure: nothing to do, nothing to say.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  // A phone in portrait, and a tablet.
  for (final (width, columns) in [(400.0, 1), (1200.0, 4)]) {
    testWidgets('$columns host card(s) to a row at $width dp, all as tall', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({});
      final secrets = InMemorySecretStore();
      final repository = HostRepository(secrets);
      // Connected: it has said what it runs, and has two shells up.
      const connected = HostProfile(
        id: 'a',
        label: 'a',
        host: '10.0.0.1',
        username: 'me',
        os: OsInfo(
          id: 'ubuntu',
          prettyName: 'Ubuntu 22.04.5 LTS',
          arch: 'x86_64',
        ),
      );
      await repository.upsert(connected);
      // A short version.
      await repository.upsert(
        const HostProfile(
          id: 'b',
          label: 'b',
          host: '10.0.0.2',
          username: 'me',
          os: OsInfo(
            id: 'alpine',
            prettyName: 'Alpine Linux v3.20',
            kernel: 'Linux',
            arch: 'aarch64',
          ),
        ),
      );
      // Never connected.
      await repository.upsert(
        const HostProfile(
          id: 'c',
          label: 'c',
          host: '10.0.0.3',
          username: 'me',
        ),
      );
      // Far too long for any card, and a long version: they have to
      // ellipsize, not overflow. On a tablet it is alone in the second row.
      await repository.upsert(
        HostProfile(
          id: 'd',
          label: 'a very long host name ' * 4,
          host: 'build-${'x' * 80}.example.com',
          username: 'deploy',
          port: 2222,
          os: const OsInfo(
            id: 'fedora',
            prettyName: 'Fedora Linux 40 (Workstation Edition)',
            kernel: 'Linux',
            arch: 'x86_64',
          ),
        ),
      );

      final sessions = SessionManager();
      for (var i = 0; i < 2; i++) {
        await sessions
            .open(connected, transport: (_, _) => _Shell())
            .connect(secrets: secrets);
      }

      await tester.pumpWidget(
        MaterialApp(
          home: HostsPage(
            repository: repository,
            secrets: secrets,
            sessions: sessions,
            onOpenHost: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final cards = find.byType(HomeRow);
      expect(cards, findsNWidgets(4));
      final corners = [
        for (var i = 0; i < 4; i++) tester.getTopLeft(cards.at(i)),
      ];
      expect(corners.map((c) => c.dx).toSet(), hasLength(columns));
      expect(corners.map((c) => c.dy).toSet(), hasLength((4 / columns).ceil()));
      // Off the screen's edge.
      expect(corners.first.dx, greaterThan(0));
      // Whatever a host has said, and however long its version, its card
      // is as tall as the others, in its own row and the next...
      expect({
        for (var i = 0; i < 4; i++) tester.getSize(cards.at(i)).height,
      }, hasLength(1));
      // A wide card says the system before the login, its mark is in the
      // band, and its Connect or Open is as far down it as the others'. A
      // phone's line has neither, and no card says the version.
      if (width >= 600) {
        expect({
          for (var i = 0; i < 4; i++)
            tester
                    .getTopLeft(
                      find.descendant(
                        of: cards.at(i),
                        matching: find.byKey(const ValueKey('host-connect')),
                      ),
                    )
                    .dy -
                tester.getTopLeft(cards.at(i)).dy,
        }, hasLength(1));
        expect(find.text('Linux · me@10.0.0.1'), findsOneWidget);
        expect(find.text('me@10.0.0.3'), findsOneWidget);
        expect(
          find.descendant(
            of: find.widgetWithText(HomeRow, 'Linux · me@10.0.0.1'),
            matching: find.text(String.fromCharCode(0xf31b)),
          ),
          findsOneWidget,
        );
      }
      for (final name in ['Ubuntu', 'Alpine', 'Fedora']) {
        expect(find.textContaining(name), findsNothing);
      }

      // The arch is saved, but on no card.
      for (final arch in ['x86_64', 'aarch64']) {
        expect(
          find.descendant(of: cards, matching: find.textContaining(arch)),
          findsNothing,
        );
      }
      expect(find.text('2 active sessions'), findsOneWidget);
      expect(find.text('4 machines'), findsOneWidget);
      expect(find.text('OS not detected yet'), findsNothing);
      // The user and the OS are on the card once each, not again in an
      // `ssh, me, ubuntu` line.
      expect(find.textContaining('ssh,'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Known hosts opens from Home', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final secrets = InMemorySecretStore();
    await tester.pumpWidget(
      MaterialApp(
        home: HostsPage(
          repository: HostRepository(secrets),
          secrets: secrets,
          sessions: SessionManager(),
          onOpenHost: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byTooltip('Known hosts'));
    await tester.tap(find.byTooltip('Known hosts'));
    await tester.pumpAndSettle();
    expect(find.byType(KnownHostsPage), findsOneWidget);
    expect(find.text('Nothing trusted yet'), findsOneWidget);
  });

  testWidgets('deleting a host revokes its notification key', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final secrets = InMemorySecretStore();
    final repository = HostRepository(secrets);
    await repository.upsert(
      const HostProfile(
        id: 'box',
        label: 'box',
        host: '10.0.0.5',
        username: 'me',
      ),
    );
    final relay = FakeRelay();
    final notifyKeys = NotifyKeys(secrets, relay: relay);
    await notifyKeys.useFcmToken('fcm-token');
    final key = await notifyKeys.forConnect('box');
    await tester.pumpWidget(
      MaterialApp(
        home: HostsPage(
          repository: repository,
          secrets: secrets,
          sessions: SessionManager(notifyKeys: notifyKeys),
          onOpenHost: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Nothing of it on Home: a host's own is copied from its edit page.
    expect(find.byIcon(Icons.key_outlined), findsNothing);

    await tester.tap(find.byType(TuiMenuButton<VoidCallback>));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Delete'));
    await tester.pumpAndSettle();
    expect(find.textContaining('notification key is revoked'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Delete'));
    await tester.pumpAndSettle();

    expect(relay.revoked, [key!.split(':').first]);
    expect(await notifyKeys.valueFor('box'), isNull);
    expect(await repository.load(), isEmpty);
  });

  group('deleting a host and its trusted keys', () {
    Future<HostRepository> pumpWith(
      WidgetTester tester,
      List<HostProfile> hosts,
    ) async {
      SharedPreferences.setMockInitialValues({
        'sshbox.knownhosts.v2': jsonEncode({
          '10.0.0.5:22': {'ssh-ed25519': 'SHA256:five'},
          '10.0.0.9:22': {'ssh-ed25519': 'SHA256:nine'},
        }),
      });
      final secrets = InMemorySecretStore();
      final repository = HostRepository(secrets);
      for (final host in hosts) {
        await repository.upsert(host);
      }
      await tester.pumpWidget(
        MaterialApp(
          home: HostsPage(
            repository: repository,
            secrets: secrets,
            sessions: SessionManager(),
            onOpenHost: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      return repository;
    }

    Future<void> deleteFirst(WidgetTester tester) async {
      await tester.tap(find.byType(TuiMenuButton<VoidCallback>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete'));
      await tester.pumpAndSettle();
    }

    const box = HostProfile(
      id: 'box',
      label: 'a-box',
      host: '10.0.0.5',
      username: 'me',
    );

    testWidgets('offers to forget its key, and Forget drops that one only', (
      tester,
    ) async {
      await pumpWith(tester, [box]);
      await deleteFirst(tester);
      expect(find.text('Forget its host key too?'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Forget'));
      await tester.pumpAndSettle();
      final pins = await tester.runAsync(() => KnownHostStore().pins());
      expect(pins!.map((p) => p.host), ['10.0.0.9']);
    });

    testWidgets('Keep leaves the key pinned', (tester) async {
      await pumpWith(tester, [box]);
      await deleteFirst(tester);
      await tester.tap(find.bySemanticsLabel('Keep'));
      await tester.pumpAndSettle();
      final pins = await tester.runAsync(() => KnownHostStore().pins());
      expect(pins!.map((p) => p.host), ['10.0.0.5', '10.0.0.9']);
    });

    testWidgets('a key another saved host still uses is not offered', (
      tester,
    ) async {
      await pumpWith(tester, [
        box,
        const HostProfile(
          id: 'twin',
          label: 'b-twin',
          host: '10.0.0.5',
          username: 'root',
        ),
      ]);
      await deleteFirst(tester);
      expect(find.text('Forget its host key too?'), findsNothing);
      final pins = await tester.runAsync(() => KnownHostStore().pins());
      expect(pins!.map((p) => p.host), ['10.0.0.5', '10.0.0.9']);
    });

    testWidgets('no key pinned, nothing asked', (tester) async {
      await pumpWith(tester, [
        const HostProfile(
          id: 'new',
          label: 'a-new',
          host: '10.9.9.9',
          username: 'me',
        ),
      ]);
      await deleteFirst(tester);
      expect(find.text('Forget its host key too?'), findsNothing);
    });
  });

  testWidgets("every host's card offers Resume session…, tmux setting or not", (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final secrets = InMemorySecretStore();
    final repository = HostRepository(secrets);
    await repository.upsert(
      const HostProfile(id: 'a', label: 'a-plain', host: 'a', username: 'me'),
    );
    await repository.upsert(
      const HostProfile(
        id: 'b',
        label: 'b-tmux',
        host: 'b',
        username: 'me',
        useTmux: true,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: HostsPage(
          repository: repository,
          secrets: secrets,
          sessions: SessionManager(),
          onOpenHost: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<bool> offers(String label) async {
      await tester.tap(
        find.descendant(
          of: find.ancestor(
            of: find.text(label),
            matching: find.byType(HomeRow),
          ),
          matching: find.byType(TuiMenuButton<VoidCallback>),
        ),
      );
      await tester.pumpAndSettle();
      final found = find.text('Resume session…').evaluate().isNotEmpty;
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();
      return found;
    }

    expect(await offers('b-tmux'), isTrue);
    expect(await offers('a-plain'), isTrue);
  });

  group('a host with Agent mode on', () {
    Future<(List<String>, List<String>)> pumpAgent(
      WidgetTester tester, {
      bool withTerminal = true,
      bool agentMode = true,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final secrets = InMemorySecretStore();
      final repository = HostRepository(secrets);
      await repository.upsert(
        HostProfile(
          id: 'a',
          label: 'agent-box',
          host: 'a',
          username: 'me',
          agentMode: agentMode,
        ),
      );
      final agents = <String>[];
      final terminals = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: HostsPage(
            repository: repository,
            secrets: secrets,
            sessions: SessionManager(),
            onOpenHost: (id) async => agents.add(id),
            onOpenHostTerminal: withTerminal
                ? (id) async => terminals.add(id)
                : null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (agents, terminals);
    }

    Future<void> openMenu(WidgetTester tester) async {
      await tester.tap(find.byType(TuiMenuButton<VoidCallback>));
      await tester.pumpAndSettle();
    }

    testWidgets('a tap opens the agents, and the menu has both choices, each '
        'opening its own mode', (tester) async {
      final (agents, terminals) = await pumpAgent(tester);
      await tester.tap(find.text('agent-box'));
      await tester.pumpAndSettle();
      expect(agents, ['a']);
      expect(terminals, isEmpty);

      await openMenu(tester);
      expect(find.text('Open agents'), findsOneWidget);
      expect(find.text('Open terminal'), findsOneWidget);
      await tester.tap(find.text('Open terminal'));
      await tester.pumpAndSettle();
      expect(terminals, ['a']);
      expect(agents, ['a']);

      await openMenu(tester);
      await tester.tap(find.text('Open agents'));
      await tester.pumpAndSettle();
      expect(agents, ['a', 'a']);
    });

    testWidgets('the card has a button for each: Connect the terminal, '
        'Agent mode the agents', (tester) async {
      final (agents, terminals) = await pumpAgent(tester);
      await tester.tap(find.byKey(const ValueKey('host-connect')));
      await tester.pumpAndSettle();
      expect(terminals, ['a']);
      expect(agents, isEmpty);

      await tester.tap(find.byKey(const ValueKey('host-agent')));
      await tester.pumpAndSettle();
      expect(agents, ['a']);
      expect(terminals, ['a']);
    });

    testWidgets('a long press opens the menu, as on a phone', (tester) async {
      await pumpAgent(tester);
      await tester.longPress(find.text('agent-box'));
      await tester.pumpAndSettle();
      expect(find.text('Open terminal'), findsOneWidget);
    });

    testWidgets('a host without Agent mode has neither choice', (tester) async {
      await pumpAgent(tester, agentMode: false);
      expect(find.byKey(const ValueKey('host-agent')), findsNothing);
      await openMenu(tester);
      expect(find.text('Open terminal'), findsNothing);
      expect(find.text('Open agents'), findsNothing);
    });
  });

  testWidgets('Duplicate copies a host into one of its own, its secrets with '
      'it, and leaves the original as it was', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final secrets = InMemorySecretStore();
    final repository = HostRepository(secrets);
    // Every field the editor shows set to something other than its default,
    // so one left behind stands out.
    const original = HostProfile(
      id: 'box',
      label: 'wsl windows',
      host: '10.0.0.9',
      altHost: '192.168.1.20',
      username: 'me',
      port: 2222,
      authMethod: SshAuthMethod.privateKey,
      fileRoot: '/srv',
      forwardPorts: true,
      useTmux: true,
      jumpHostId: 'gate',
      os: OsInfo(
        id: 'ubuntu',
        prettyName: 'Ubuntu 22.04.5 LTS',
        arch: 'x86_64',
      ),
    );
    await repository.upsert(original);
    for (final key in SecretKeys.allFor('box')) {
      await secrets.write(key, 'secret at $key');
    }
    // Settings sync moved the original from an older address, not yet allowed.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      movedKey,
      jsonEncode({
        'h:box': {
          'old': {...placeOfHost(original), 'host': 'was.example'},
          'new': placeOfHost(original),
          'name': original.displayName,
        },
      }),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: HostsPage(
          repository: repository,
          secrets: secrets,
          sessions: SessionManager(),
          onOpenHost: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(TuiMenuButton<VoidCallback>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Duplicate'));
    await tester.pumpAndSettle();

    final hosts = await repository.load();
    expect(hosts, hasLength(2));
    final copy = hosts.last;
    // A host of its own, under a name that says where it came from.
    expect(copy.id, isNot('box'));
    expect(copy.label, 'wsl windows (copy)');
    // The original is untouched.
    expect(hosts.first.toJson(), original.toJson());
    // A new connection starts in Agent mode; a copy keeps the choice (#1339).
    expect(copy.agentMode, isFalse);
    // Everything else comes along. Compared whole, so a field added to
    // HostProfile and not carried over fails here rather than going missing.
    expect(
      copy.toJson()
        ..remove('id')
        ..remove('label'),
      original.toJson()
        ..remove('id')
        ..remove('label'),
    );
    // The copy has the secrets, so it has the same question to answer.
    final note =
        (jsonDecode(prefs.getString(movedKey)!) as Map)['h:${copy.id}'] as Map;
    expect((note['old'] as Map)['host'], 'was.example');
    expect(note['new'], placeOfHost(copy));

    // The password, private key and passphrase are readable under the new id.
    final from = SecretKeys.allFor('box');
    final to = SecretKeys.allFor(copy.id);
    for (var i = 0; i < from.length; i++) {
      // Not the `jeansh` secret: it is the host's own, and a copy makes one.
      expect(
        await secrets.read(to[i]),
        from[i] == SecretKeys.openSecret('box')
            ? isNull
            : 'secret at ${from[i]}',
      );
    }

    // A second copy of the same host takes the next name free.
    await tester.tap(find.byType(TuiMenuButton<VoidCallback>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Duplicate'));
    await tester.pumpAndSettle();
    expect((await repository.load()).last.label, 'wsl windows (copy 2)');
  });
}
