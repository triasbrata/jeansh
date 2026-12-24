import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/ai/db_ai_policy.dart';
import 'package:sshbox/src/db/ai/db_bridge.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/settings_rows.dart';

bool _never({DbAiAccess own = DbAiAccess.ask, String host = 'h'}) => DbLocal(
  db: DbConnection(
    id: 'orders',
    kind: DbKind.postgres,
    hostId: host,
    port: 5432,
    address: 'db.example.com',
    database: 'orders',
    user: 'app',
    aiAccess: own,
  ),
  name: 'orders',
  fp: 'f',
).never;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await dbAiPolicy.load();
  });
  tearDown(() async {
    SharedPreferences.setMockInitialValues({});
    await dbAiPolicy.load();
  });

  test('a host\'s own answer beats the general one, and a database\'s own '
      'Never wins over both', () async {
    expect(_never(), isFalse);
    await dbAiPolicy.setGeneral(DbAiAccess.never);
    expect(_never(), isTrue);
    await dbAiPolicy.setHost('h', DbAiAccess.ask);
    expect(_never(), isFalse);
    expect(_never(host: 'other'), isTrue);
    expect(_never(own: DbAiAccess.never), isTrue);
    await dbAiPolicy.setGeneral(DbAiAccess.ask);
    await dbAiPolicy.setHost('h', DbAiAccess.never);
    expect(_never(), isTrue);
    expect(_never(host: 'other'), isFalse);
  });

  test('both are read back, and an answer that is not one is Never', () async {
    await dbAiPolicy.setGeneral(DbAiAccess.never);
    await dbAiPolicy.setHost('h', DbAiAccess.ask);
    final back = DbAiPolicy();
    await back.load();
    expect(back.general, DbAiAccess.never);
    expect(back.of('h'), DbAiAccess.ask);
    expect(back.of('x'), DbAiAccess.never);

    SharedPreferences.setMockInitialValues({
      'sshbox.db.aiHosts': '{"h": "always", "i": 3}',
    });
    await back.load();
    expect(back.general, DbAiAccess.ask);
    expect(back.of('h'), DbAiAccess.never);
    expect(back.of('i'), DbAiAccess.never);

    SharedPreferences.setMockInitialValues({'sshbox.db.aiHosts': 'not json'});
    await back.load();
    expect(back.of('h'), DbAiAccess.ask);
  });

  testWidgets('Settings › Database asks or refuses for every host, and each '
      'saved host has its own', (tester) async {
    await HostRepository(InMemorySecretStore()).upsert(
      const HostProfile(
        id: 'prod',
        label: 'prod-api',
        host: '10.0.0.1',
        username: 'me',
      ),
    );
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const MaterialApp(home: SettingsPage(initialSection: 'database')),
    );
    await tester.pumpAndSettle();

    expect(find.text('AI database access'), findsOneWidget);
    final row = find.byKey(const ValueKey('ai-host:prod'));
    Finder choice(Finder of, String label) =>
        find.descendant(of: of, matching: find.text(label));
    expect(choice(row, 'prod-api'), findsOneWidget);

    await tester.tap(choice(row, 'Never'));
    await tester.pumpAndSettle();
    expect(dbAiPolicy.general, DbAiAccess.ask);
    expect(dbAiPolicy.of('prod'), DbAiAccess.never);
    expect(dbAiPolicy.of('other'), DbAiAccess.ask);

    // The general one is the first box on the page.
    await tester.tap(
      choice(find.byType(SegmentedChoice<DbAiAccess>).first, 'Never'),
    );
    await tester.pumpAndSettle();
    expect(dbAiPolicy.general, DbAiAccess.never);
    expect(dbAiPolicy.of('other'), DbAiAccess.never);
  });
}
