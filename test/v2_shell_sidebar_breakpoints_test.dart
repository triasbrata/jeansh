import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/chat_page.dart';
import 'package:sshbox/src/ui/db_browser_page.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/machine_picker.dart';
import 'package:sshbox/src/ui/v2/shell.dart';

const _host = HostProfile(
  id: 'box',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
);

const _sweepWidths = <double>[
  760,
  771,
  772,
  780,
  800,
  820,
  839,
  840,
  860,
  879,
  880,
  900,
  903,
  904,
  920,
  940,
  960,
  980,
  1000,
  1015,
  1016,
  1020,
  1023,
  1024,
  1025,
  1040,
  1060,
  1080,
  1100,
];

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String? value) async {}

  @override
  Future<void> purgeHost(String hostId) async {}
}

class _ChatShell implements SessionTransport, TerminalSession, ChannelCapable {
  @override
  final status = ValueNotifier(SessionStatus.connected);

  @override
  Stream<String> get output => const Stream.empty();

  @override
  String? get failure => null;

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
  Future<CommandChannel> open(String command) async {
    final stream = StreamController<Uint8List>();
    scheduleMicrotask(() {
      if (!stream.isClosed) {
        stream.add(Uint8List.fromList(utf8.encode('[]')));
        unawaited(stream.close());
      }
    });
    return (
      output: stream.stream,
      write: (_) {},
      close: () => unawaited(stream.close()),
    );
  }

  @override
  void send(String data) {}

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}

  @override
  Future<void> dispose() async {}
}

class _FakeDbSession extends DbSession {
  @override
  String get hint => 'query';

  @override
  Future<Map<String, List<DbObject>>> objects(
    String filter, {
    String? type,
  }) async => const {
    'public': [(name: 'orders', type: 'BASE TABLE')],
  };

  @override
  Future<String> queryFor(String group, String name) async =>
      'SELECT * FROM $group.$name LIMIT 100;';

  @override
  Future<DbResult> run(String query) async =>
      const DbResult(columns: [], rows: []);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpInShell(
  WidgetTester tester, {
  required Widget child,
  required Size size,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'sshbox.telemetry.notice': true,
    V2Shell.dockedKey: true,
  });
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  final secrets = _NoSecrets();
  final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final home = HomeStore(connect: (_, _) async => null);
  addTearDown(home.dispose);
  addTearDown(sessions.closeAll);
  await repository.upsert(_host);

  await tester.pumpWidget(
    MaterialApp(
      home: V2Shell(
        repository: repository,
        secrets: secrets,
        sessions: sessions,
        tabs: tabs,
        controller: V2ShellController(),
        home: home,
        onOpenHost: (_) async {},
        onOpenFile: (_, _, {line, highlight}) {},
        onOpenDiff: (_, _) {},
        onOpenAgent: (_, _) {},
        onDeleteProfile: (_) async {},
        child: Scaffold(body: child),
      ),
    ),
  );
  await _settle(tester);
}

void main() {
  test('V2Shell.roomyFrom leaves room for ChatPage.wideFrom', () {
    expect(V2Shell.roomyFrom, V2Shell.width + 8.0 + ChatPage.wideFrom);
    expect(V2Shell.roomyFrom, 1024.0);
  });

  testWidgets('chat sessions sidebar stays visible monotonically across '
      '800–1100 dp inside V2Shell', (tester) async {
    final shell = _ChatShell();
    final session = LiveSession(host: _host, transport: (_, _) => shell);
    addTearDown(session.dispose);
    await session.connect(secrets: _NoSecrets());

    await _pumpInShell(
      tester,
      size: const Size(760, 720),
      child: ChatPage(session: session),
    );

    double? firstVisibleWidth;
    final states = <double, bool>{};
    for (final w in _sweepWidths) {
      tester.view.physicalSize = Size(w, 720);
      await _settle(tester);
      final sessionsVisible = find
          .byType(TuiChatSessionList)
          .evaluate()
          .isNotEmpty;
      final shellDocked = find.byType(PlaceField).evaluate().isNotEmpty;
      states[w] = sessionsVisible;

      if (w < V2Shell.roomyFrom) {
        expect(
          shellDocked,
          isFalse,
          reason: 'V2Shell sidebar should stay hidden at $w dp',
        );
      } else {
        expect(
          shellDocked,
          isTrue,
          reason: 'V2Shell sidebar should dock at $w dp',
        );
      }

      if (firstVisibleWidth != null) {
        expect(
          sessionsVisible,
          isTrue,
          reason:
              'chat sessions sidebar was visible at $firstVisibleWidth dp '
              'but disappeared at $w dp ($states)',
        );
      } else if (sessionsVisible) {
        firstVisibleWidth = w;
      }
    }

    expect(
      firstVisibleWidth,
      772.0,
      reason: 'chat sessions sidebar should appear once card reaches 760 dp',
    );
    expect(states[880], isTrue);
    expect(states[1023], isTrue);
    expect(states[1024], isTrue);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('database side list stays visible monotonically across '
      '800–1100 dp inside V2Shell', (tester) async {
    final dbSession = _FakeDbSession();
    await _pumpInShell(
      tester,
      size: const Size(800, 720),
      child: DbBrowserPage(
        db: const DbConnection(
          id: 'db',
          kind: DbKind.postgres,
          hostId: 'box',
          port: 5432,
          name: 'orders',
        ),
        title: 'orders',
        open: (
          db, {
          required confirmHostKey,
          required onSignIn,
          required askSecret,
        }) async => dbSession,
      ),
    );

    double? firstVisibleWidth;
    final states = <double, bool>{};
    for (final w in _sweepWidths.where((w) => w >= 800)) {
      tester.view.physicalSize = Size(w, 720);
      await _settle(tester);
      final sideListVisible =
          find.byKey(const ValueKey('phone-engine')).evaluate().isEmpty &&
          find.byType(VerticalDivider).evaluate().isNotEmpty &&
          find.text('orders').evaluate().isNotEmpty;
      states[w] = sideListVisible;

      if (firstVisibleWidth != null) {
        expect(
          sideListVisible,
          isTrue,
          reason:
              'database side list was visible at $firstVisibleWidth dp '
              'but disappeared at $w dp ($states)',
        );
      } else if (sideListVisible) {
        firstVisibleWidth = w;
      }
    }

    expect(firstVisibleWidth, 800.0);
    expect(states[880], isTrue);
    expect(states[903], isTrue);
    expect(states[904], isTrue);
    expect(states[1024], isTrue);

    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.desktop());
}
