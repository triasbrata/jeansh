import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/ui/agent/ade_db_access.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/ai/ade_databases.dart';
import 'package:sshbox/src/db/ai/db_ai_policy.dart';
import 'package:sshbox/src/db/ai/db_bridge.dart';
import 'package:sshbox/src/db/ai/db_identity.dart';
import 'package:sshbox/src/db/ai/db_result.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/db/safety/safety_gate.dart';
import 'package:sshbox/src/db/sql_engine.dart' as engines;
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/ade_db_card.dart';
import 'package:sshbox/src/ui/agent/db_access_cards.dart';
import 'package:sshbox/src/ui/agent/db_add_connection.dart';
import 'package:sshbox/src/ui/agent/db_result_cards.dart';
import 'package:sshbox/src/ui/agent/permission_card.dart' show AskGate;
import 'package:sshbox/src/ui/toast.dart' show shownToasts;
import 'package:sshbox/src/ui/tui.dart'
    show
        TuiDialog,
        TuiDropdown,
        TuiField,
        TuiIconButton,
        TuiSpinner,
        jeanshTheme;

import 'support/dialog_frame.dart';

const _box = HostProfile(
  id: 'mine',
  label: 'dev-box',
  host: '10.0.0.5',
  username: 'me',
);

DbConnection _db(
  String id, {
  String address = 'db.example.com',
  String host = 'mine',
  String database = 'shop',
}) => DbConnection(
  id: id,
  kind: DbKind.postgres,
  hostId: host,
  port: 5432,
  name: id,
  address: address,
  database: database,
);

class _Channel {
  final out = StreamController<Uint8List>();
  final written = <Map<String, dynamic>>[];
  var closed = false;

  CommandChannel get channel => (
    output: out.stream,
    write: (data) => written.addAll([
      for (final line in const LineSplitter().convert(utf8.decode(data)))
        jsonDecode(line) as Map<String, dynamic>,
    ]),
    close: () => closed = true,
  );

  void say(Map<String, dynamic> line) =>
      out.add(utf8.encode('${jsonEncode(line)}\n'));
}

class _Engine implements engines.SqlEngine {
  final sent = <String>[];

  @override
  engines.SqlDialect get dialect => engines.SqlDialect.postgres;

  @override
  Future<List<engines.SqlResultSet>> run(
    String sql, {
    int maxRows = 1000,
  }) async {
    if (sql != 'ROLLBACK' && sql != 'COMMIT') sent.add(sql);
    return const [
      engines.SqlResultSet(
        columns: ['id'],
        rows: [
          ['1'],
        ],
        note: 'SELECT 1',
      ),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements DbSession {
  _Session(this.db);

  final DbConnection db;
  final status = ValueNotifier(SessionStatus.connected);
  var closed = false;

  @override
  ValueNotifier<SessionStatus> get sshStatus => status;
  @override
  engines.SqlEngine? get sql => _Engine();
  @override
  Future<void> close() async => closed = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The hub over fakes: what it opened, what it dialled.
class _Rig {
  final secrets = InMemorySecretStore();
  final channels = <_Channel>[];
  final commands = <String>[];
  final sessions = <_Session>[];
  var up = true;
  var grantsSay = '{"path":"p","workspace":[],"agents":{}}';
  Object? refuses;
  Object? channelRefuses;

  /// What a dial does before it answers: pins the SSH host, say.
  Future<void> Function()? onDial;

  late final hub = AdeDatabases(
    host: _box,
    open: (command) async {
      commands.add(command);
      if (channelRefuses case final error?) {
        channelRefuses = null;
        throw error;
      }
      final channel = _Channel();
      channels.add(channel);
      return channel.channel;
    },
    cli: AgentCli((command) async {
      commands.add(command);
      return grantsSay;
    }),
    secrets: secrets,
    label: 'mac',
    connected: () => up,
    dial: (db) async {
      await onDial?.call();
      if (refuses case final error?) throw error;
      final session = _Session(db);
      sessions.add(session);
      return session;
    },
    confirm: (db, statement) async => true,
    retry: const Duration(milliseconds: 10),
  );

  _Channel get channel => channels.last;
  Map<String, dynamic> get last => channel.written.last;

  Future<void> save(List<DbConnection> databases) async {
    await HostRepository(secrets).upsert(_box);
    await saveDatabases(databases);
  }
}

Future<void> _pin() async => (await SharedPreferences.getInstance()).setString(
  'sshbox.knownhosts.v2',
  jsonEncode({
    '10.0.0.5:22': {'ssh-ed25519': 'SHA256:pin'},
  }),
);

Future<void> _wait([int ms = 60]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

final _openButton = find.textContaining(
  RegExp('open in database tab', caseSensitive: false),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a Never picked for the database\'s host in Settings reaches the '
      'helper at once', () async {
    addTearDown(() async {
      SharedPreferences.setMockInitialValues({});
      await dbAiPolicy.load();
    });
    await dbAiPolicy.load();
    final rig = _Rig();
    await rig.save([_db('orders')]);
    await rig.hub.start();
    await _wait();
    expect(rig.channel.written.first['connections'], hasLength(1));

    await dbAiPolicy.setHost(_box.id, DbAiAccess.never);
    await _wait();
    expect(rig.last['t'], 'connections');
    expect(rig.last['connections'], isEmpty);
    expect(rig.last['never'], hasLength(1));

    rig.hub.dispose();
    await dbAiPolicy.setHost(_box.id, DbAiAccess.ask);
    await _wait();
    expect(rig.channel.written, hasLength(2));
  });

  test(
    'a connection with no host is offered too, this profile\'s only',
    () async {
      final rig = _Rig();
      // Never connected anywhere, so no host key is pinned.
      await rig.save([
        _db('here', host: '', address: 'localhost'),
        const DbConnection(
          id: 'theirs',
          kind: DbKind.postgres,
          hostId: '',
          port: 5432,
          profileId: 'work',
        ),
      ]);
      await rig.hub.start();
      await _wait();
      final offered = rig.channel.written.first['connections'] as List;
      expect([for (final c in offered) c['name']], ['here']);
    },
  );

  test('it opens the bridge, offers this profile\'s connections and says so '
      'again when they change', () async {
    final rig = _Rig();
    await rig.save([
      _db('orders'),
      _db('local', address: 'localhost'),
      _db('orphan', host: 'gone'),
    ]);
    await rig.hub.start();
    await _wait();
    expect(rig.commands.single, endsWith(" db-bridge --label 'mac'"));
    final hello = rig.channel.written.first;
    expect(hello['t'], 'hello');
    expect(hello['device'], await dbDeviceId());
    expect(hello['device'], hasLength(32));
    expect(
      [for (final c in hello['connections'] as List) c['name']],
      ['orders'],
    );
    await _pin();
    await saveDatabases([_db('orders'), _db('local', address: 'localhost')]);
    await _wait();
    expect(rig.last['t'], 'connections');
    expect(
      [for (final c in rig.last['connections'] as List) c['name']],
      ['orders', 'local'],
    );
    expect(rig.hub.hosts['mine']!.displayName, 'dev-box');
    rig.hub.dispose();
    expect(rig.channel.closed, true);
    await saveDatabases(const []);
    await _wait();
    expect(rig.channel.written, hasLength(2));
  });

  test('a lost channel is opened again and its unanswered questions go; a '
      'helper without the bridge is tried three times', () async {
    final rig = _Rig();
    await rig.save([_db('orders')]);
    rig.up = false;
    await rig.hub.start();
    await _wait();
    expect(rig.channels, isEmpty);
    rig.up = true;
    await _wait();
    expect(rig.channels, hasLength(1));

    rig.channel.say({'t': 'welcome', 'v': 1});
    rig.channel.say({'t': 'pick', 'id': 'p', 'ws': 'w', 'tab': 't'});
    await _wait();
    expect(rig.hub.bridge!.welcomed, true);
    expect(rig.hub.bridge!.request('p'), isNotNull);
    await rig.channel.out.close();
    await _wait();
    expect(rig.hub.bridge!.request('p'), isNull);
    expect(rig.channels, hasLength(2));
    expect(rig.channel.written.first['t'], 'hello');

    // No welcome, again and again: an old helper.
    for (var i = 0; i < 3; i++) {
      await rig.channel.out.close();
      await _wait();
    }
    expect(rig.channels, hasLength(4));
    rig.hub.dispose();

    final other = _Rig()..channelRefuses = StateError('no channel');
    await other.hub.start();
    await _wait(120);
    expect(other.channels, hasLength(1));
    other.hub.dispose();
  });

  test('a session is opened once, again after an edit or a loss, and what '
      'opening said stays on this device', () async {
    final rig = _Rig();
    await rig.hub.start();
    final first = await rig.hub.session(_db('a'));
    expect(identical(await rig.hub.session(_db('a')), first), true);
    final edited = await rig.hub.session(_db('a', database: 'other'));
    expect(rig.sessions.first.closed, true);
    (edited as _Session).status.value = SessionStatus.closed;
    await rig.hub.session(_db('a', database: 'other'));
    expect(rig.sessions, hasLength(3));

    rig.refuses = StateError('db.example.com:5432 refused');
    await expectLater(
      rig.hub.session(_db('b')),
      throwsA(
        predicate(
          (e) =>
              '$e'.contains('could not connect') &&
              !'$e'.contains('example.com'),
        ),
      ),
    );
    rig.hub.dispose();
    expect(rig.sessions.last.closed, true);
    rig.refuses = null;
    await expectLater(rig.hub.session(_db('c')), throwsA(anything));
    expect(rig.sessions.last.closed, true);
  });

  test('picking one not pinned yet connects it first, then tells its '
      'fingerprint', () async {
    final rig = _Rig();
    final local = _db('local', address: 'localhost');
    final broken = _db('broken', address: 'localhost', database: 'two');
    await rig.save([local, broken]);
    await rig.hub.start();
    await _wait();
    rig.channel.say({'t': 'pick', 'id': 'p', 'ws': 'w', 'tab': 't'});
    await _wait();
    rig.onDial = _pin;
    await rig.hub.pick('p', {dbUnpinnedKey(local)}, whole: true);
    final picked = rig.last;
    expect(picked['t'], 'picked');
    expect(picked['scope'], 'workspace');
    final sent = (picked['connections'] as List).single as Map;
    expect(sent['name'], 'local');
    expect(sent['via'], 'SHA256:pin');
    expect(sent['fp'], dbFingerprint(local, hostPin: 'SHA256:pin'));

    // One that will not connect stays out; the rest goes.
    await (await SharedPreferences.getInstance()).remove(
      'sshbox.knownhosts.v2',
    );
    await rig.hub.bridge!.refresh();
    rig.channel.say({'t': 'pick', 'id': 'q', 'ws': 'w', 'tab': 't'});
    await _wait();
    rig.onDial = null;
    rig.refuses = StateError('no');
    await rig.hub.pick('q', {dbUnpinnedKey(broken)}, whole: false);
    expect(rig.hub.bridge!.request('q')!.state.name, 'asking');
    rig.hub.dispose();
  });

  test('the grants commands', () async {
    final sent = <String>[];
    var answer = '{"path":"/h/db/w.json","workspace":[],"agents":{}}';
    final cli = AgentCli((command) async {
      sent.add(command);
      return answer;
    });
    expect((await cli.dbGrants('w s')).path, '/h/db/w.json');
    expect(sent.last, endsWith(" db grants --ws 'w s'"));
    answer = '';
    await cli.dbGrant(
      'w',
      't',
      const DbGrant(
        fp: 'f',
        name: 'n',
        engine: 'redis',
        env: DbEnvironment.none,
      ),
    );
    expect(sent.last, startsWith("printf %s '{"));
    expect(sent.last, endsWith(" db grant --ws 'w' --tab 't'"));
    await cli.dbRevoke('w', null, 'f');
    expect(sent.last, endsWith(" db revoke --ws 'w' --fp 'f'"));
    answer = '{"error":"no such workspace"}';
    await expectLater(
      cli.dbRevoke('w', 't', 'f'),
      throwsA(isA<AgentCliException>()),
    );
    await expectLater(
      cli.dbGrant(
        'w',
        null,
        const DbGrant(
          fp: 'f',
          name: 'n',
          engine: 'redis',
          env: DbEnvironment.none,
        ),
      ),
      throwsA(isA<AgentCliException>()),
    );
  });

  testWidgets('a write card in the chat: Allow answers over the bridge, Open '
      'fills in without running', (tester) async {
    final rig = _Rig();
    final opened = <(String, String, bool)>[];
    await rig.save([_db('orders')]);
    await rig.hub.start();
    await tester.pumpAndSettle();
    final entry = ChatDbRequest('a', const {'name': 'orders'});
    Future<void> show({
      AdeDatabases? databases,
      String tab = 't',
      String id = 'a',
    }) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AdeDbCard(
              key: ValueKey('$id-$tab-${databases == null}'),
              entry: id == 'a' ? entry : ChatDbRequest(id, const {}),
              databases: databases,
              agent: 'main',
              workspace: 'edot',
              tab: tab,
              onOpen: (db, statement, {required run}) =>
                  opened.add((db.id, statement, run)),
            ),
          ),
        ),
      ),
    );
    await show();
    expect(
      find.text('Database: orders · waiting for an answer on another device'),
      findsOneWidget,
    );
    entry.answered = true;
    await show(databases: rig.hub);
    expect(find.text('Database: orders · answered'), findsOneWidget);
    entry.cancelled = true;
    await show();
    expect(
      find.text('Database: orders · no longer waited for'),
      findsOneWidget,
    );

    final fp = dbFingerprint(_db('orders'), hostPin: null)!;
    await const DbOwnGrants().add('mine', 'w', 't', [fp]);
    await show(databases: rig.hub);
    const update = 'UPDATE orders SET a = 1';
    rig.channel.say({
      't': 'ask',
      'id': 'a',
      'ws': 'w',
      'tab': 't',
      'session': 's',
      'kind': 'write',
      'fp': fp,
      'name': 'orders',
      'statement': update,
    });
    await tester.pumpAndSettle();
    expect(find.byType(DbAskCard), findsOneWidget);
    // Another agent's tab does not get this agent's card.
    await show(databases: rig.hub, tab: 'other');
    expect(find.byType(DbAskCard), findsNothing);
    await show(databases: rig.hub);
    await tester.pump(AskGate.settles);
    await tester.tap(find.bySemanticsLabel('Allow'));
    await tester.pumpAndSettle();
    expect(rig.channel.written.where((l) => l['t'] == 'answer').single, {
      't': 'answer',
      'id': 'a',
      'allow': true,
    });
    rig.channel.say({'t': 'go', 'id': 'a'});
    await tester.pumpAndSettle();
    await tester.ensureVisible(_openButton);
    await tester.tap(_openButton);
    expect(opened, [('orders', update, false)]);

    // A second write, tapped on another device: what it did is said here.
    rig.channel.say({
      't': 'ask',
      'id': 'z',
      'ws': 'w',
      'tab': 't',
      'session': 's',
      'kind': 'write',
      'fp': fp,
      'name': 'orders',
      'statement': update,
    });
    await show(databases: rig.hub, id: 'z');
    rig.channel.say({'t': 'answered', 'id': 'z'});
    rig.channel.say({
      't': 'outcome',
      'id': 'z',
      'allowed': true,
      'affected': 3,
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('3 rows updated'), findsOneWidget);
    rig.hub.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a pick, a changed connection and a setup card answer over the '
      'bridge', (tester) async {
    final rig = _Rig();
    await rig.save([_db('orders'), _db('other')]);
    await rig.hub.start();
    await tester.pumpAndSettle();
    Future<void> show(String id) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AdeDbCard(
              key: ValueKey(id),
              entry: ChatDbRequest(id, const {}),
              databases: rig.hub,
              agent: 'main',
              workspace: 'edot',
              tab: 't',
            ),
          ),
        ),
      ),
    );
    Map<String, dynamic> pick(String id, [Map<String, dynamic>? more]) => {
      't': 'pick',
      'id': id,
      'ws': 'w',
      'tab': 't',
      'wanted': ['orders'],
      ...?more,
    };
    final fp = dbFingerprint(_db('orders'), hostPin: null)!;

    await show('p');
    rig.channel.say(pick('p'));
    await tester.pumpAndSettle();
    expect(find.byType(DbPickerCard), findsOneWidget);
    expect(dbChoices(rig.hub).first.via, 'dev-box');
    await tester.ensureVisible(find.bySemanticsLabel('Allow'));
    await tester.pumpAndSettle();
    await tester.pump(AskGate.settles);
    await tester.tap(find.bySemanticsLabel('Allow'));
    await tester.pumpAndSettle();
    expect(rig.last['t'], 'picked');
    expect((rig.last['connections'] as List).single['fp'], fp);
    expect(find.text('Database: allowed'), findsOneWidget);
    rig.channel.say({'t': 'answered', 'id': 'p'});
    await tester.pumpAndSettle();
    expect(find.text('Database: answered on another device'), findsOneWidget);

    await show('q');
    rig.channel.say(pick('q'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.bySemanticsLabel('Not now'));
    await tester.tap(find.bySemanticsLabel('Not now'));
    await tester.pumpAndSettle();
    expect(rig.last['allow'], false);
    expect(find.text('Database: not now'), findsOneWidget);
    await show('r');
    rig.channel.say(pick('r'));
    rig.channel.say({'t': 'cancelled', 'id': 'r'});
    await tester.pumpAndSettle();
    expect(find.text('Database: no longer waited for'), findsOneWidget);

    await show('d');
    rig.channel.say(
      pick('d', {
        'differs': [
          {
            'name': 'orders',
            'granted': DbGrant.of(
              _db('orders', database: 'old'),
              fp: 'g',
              name: 'orders',
            ).toJson(),
          },
        ],
      }),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DbDiffersCard), findsOneWidget);
    expect(find.text('On this device'), findsOneWidget);
    // The same card in a phone's width.
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    await tester.pumpAndSettle();
    expect(find.text('This device'), findsOneWidget);
    tester.view.reset();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.bySemanticsLabel('Allow this one'));
    await tester.pumpAndSettle();
    await tester.pump(AskGate.settles);
    await tester.tap(find.bySemanticsLabel('Allow this one'));
    await tester.pumpAndSettle();
    expect((rig.last['connections'] as List).single['fp'], fp);

    Map<String, dynamic> setup(String id) => {
      't': 'setup',
      'id': id,
      'ws': 'w',
      'tab': 't',
      'descriptor': DbGrant.of(
        _db('late'),
        fp: dbFingerprint(_db('late'), hostPin: null)!,
        name: 'late',
      ).toJson(),
    };
    await show('n');
    rig.channel.say(setup('n'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Not now'));
    await tester.pumpAndSettle();
    expect(find.text('Database: not set up here'), findsOneWidget);
    await show('m');
    rig.channel.say(setup('m'));
    rig.channel.say({'t': 'answered', 'id': 'm'});
    await tester.pumpAndSettle();
    expect(find.text('Database: answered on another device'), findsOneWidget);
    rig.hub.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('set up now: the grant\'s fields, only the password typed, and '
      'the helper hears after the grant', (tester) async {
    HostProfile host(String id, String address) =>
        HostProfile(id: id, label: id, host: address, username: 'me');
    Future<void> pins(Map<String, String> keys) async =>
        (await SharedPreferences.getInstance()).setString(
          'sshbox.knownhosts.v2',
          jsonEncode({
            for (final e in keys.entries)
              '${e.key}:22': {'ssh-ed25519': e.value},
          }),
        );
    const known = {'10.0.0.5': 'SHA256:pin', '10.0.0.9': 'SHA256:db'};

    final rig = _Rig();
    await rig.save([_db('orders')]);
    await HostRepository(rig.secrets).upsert(host('db-box', '10.0.0.9'));
    await HostRepository(rig.secrets).upsert(host('fresh', '10.0.0.11'));
    await pins(known);
    await rig.hub.start();
    await tester.pumpAndSettle();

    DbConnection wanted(String address) => _db('late', address: address);
    String fpOf(String pin) =>
        dbFingerprint(wanted('localhost'), hostPin: pin)!;
    Future<void> show(
      String id, {
      String engine = 'postgres',
      String pin = 'SHA256:db',
      String address = 'localhost',
      AdeDatabases? hub,
      _Channel? channel,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AdeDbCard(
                key: ValueKey(id),
                entry: ChatDbRequest(id, const {}),
                databases: hub ?? rig.hub,
                agent: 'main',
                workspace: 'edot',
                tab: 't',
              ),
            ),
          ),
        ),
      );
      (channel ?? rig.channel).say({
        't': 'setup',
        'id': id,
        'ws': 'w',
        'tab': 't',
        'descriptor': {
          ...DbGrant.of(
            wanted(address),
            fp: dbFingerprint(wanted(address), hostPin: pin)!,
            name: 'late',
            hostPin: pin,
          ).toJson(),
          'engine': engine,
          'env': 'PRODUCTION',
        },
      });
      await tester.pumpAndSettle();
    }

    Finder field(String label) => find.descendant(
      of: find.byKey(ValueKey('db-add-$label')),
      matching: find.byType(TextField),
    );
    Future<void> open() async {
      await tester.tap(find.bySemanticsLabel('Set up now'));
      await tester.pumpAndSettle();
      expect(find.text('Add connection'), findsOneWidget);
    }

    Future<void> allow() async {
      await tester.tap(find.bySemanticsLabel('Save & allow'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
    }

    List<String> sent() => [
      for (final l in rig.channel.written) l['t'] as String,
    ];

    // Left either way, the card still asks.
    await show('s');
    shownToasts.clear();
    await open();
    await tester.tap(find.bySemanticsLabel('Cancel'));
    await tester.pumpAndSettle();
    await open();
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Set up now'), findsOneWidget);
    expect(sent(), isNot(contains('ready')));

    await open();
    expect(find.byType(TuiDialog), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(TuiDialog),
        matching: find.byType(TuiIconButton),
      ),
      findsOneWidget,
    );
    for (final e in {
      'Type': 'PostgreSQL',
      'Host': 'localhost',
      'Port': '5432',
      'Database': 'shop',
    }.entries) {
      expect(find.byKey(ValueKey('db-add-${e.key}')), findsOneWidget);
      final tuiField = tester.widget<TuiField>(
        find.byKey(ValueKey('db-add-${e.key}')),
      );
      expect(tuiField.readOnly, true, reason: e.key);
      final box = tester.widget<TextField>(field(e.key));
      expect(box.controller!.text, e.value, reason: e.key);
      expect(box.readOnly, true, reason: e.key);
    }
    expect(field('User'), findsNothing);
    expect(find.text('Through'), findsNothing);
    final passwordField = tester.widget<TuiField>(
      find.byKey(const ValueKey('db-add-Password')),
    );
    expect(passwordField.obscure, true);
    final passwordBox = tester.widget<TextField>(field('Password'));
    expect(passwordBox.obscureText, true);
    expect(passwordBox.autocorrect, false);
    expect(passwordBox.enableSuggestions, false);
    expect(passwordBox.enableIMEPersonalizedLearning, false);
    expect(
      find.text('Only the password is missing. It stays on this device.'),
      findsOneWidget,
    );
    expect(
      find.text(
        'The permission is saved on dev-box (your server), not on a Wren '
        'server.',
      ),
      findsOneWidget,
    );
    await tester.enterText(field('Password'), 'hunter2');
    final before = sent().length;
    await allow();
    final added = (await loadDatabases()).last;
    expect(added.hostId, 'db-box');
    expect(added.name, 'late');
    expect(added.maskedColumns, defaultMaskedColumns);
    expect(added.safety.env, DbEnvironment.production);
    expect(added.safety.readOnly, true);
    expect(
      await rig.secrets.read(DbConnection.passwordKey(added.id)),
      'hunter2',
    );
    // The grant first, then the connection, then the answer.
    expect(sent().sublist(before, before + 2), ['connections', 'ready']);
    expect(
      await const DbOwnGrants().has('mine', 'w', 't', fpOf('SHA256:db')),
      true,
    );
    expect(find.text('Database: late set up'), findsOneWidget);
    expect(shownToasts, isEmpty);

    // No saved host has the grant's key: it is asked which one, and that one
    // is connected to so there is a key to tell the database by.
    await saveDatabases([_db('orders')]);
    await tester.pumpAndSettle();
    await show('x', pin: 'SHA256:new');
    await open();
    expect(find.byType(TuiDropdown<String>), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('db-add-through')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('fresh').last);
    await tester.pumpAndSettle();
    rig.onDial = () => pins({...known, '10.0.0.11': 'SHA256:new'});
    await allow();
    expect((await loadDatabases()).last.hostId, 'fresh');
    expect(find.text('Database: late set up'), findsOneWidget);
    expect(shownToasts, isEmpty);

    // Left at the agents' own, which is another machine: saved, and said.
    await saveDatabases([_db('orders')]);
    await pins(known);
    await tester.pumpAndSettle();
    rig.onDial = () async => throw const DbException('No route to box.');
    await show('y', pin: 'SHA256:gone');
    await open();
    await allow();
    expect(shownToasts, [
      'Wren could not connect to this database on this device.',
      'Saved, but it is not the database that was allowed.',
    ]);
    expect(find.bySemanticsLabel('Set up now'), findsOneWidget);
    rig.onDial = null;
    await tester.pump(const Duration(seconds: 8));

    await show('o', engine: 'oracle');
    await tester.tap(find.bySemanticsLabel('Set up now'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(shownToasts.last, contains('cannot connect to oracle'));
    await tester.pump(const Duration(seconds: 8));

    // No host saved at all, as when the agents run on this machine.
    // (The saved hosts are the app's, so both rigs see them.)
    final bare = _Rig();
    await bare.hub.start();
    await tester.pumpAndSettle();
    await show('h', hub: bare.hub, channel: bare.channel);
    await tester.tap(find.bySemanticsLabel('Set up now'));
    await tester.pumpAndSettle();
    expect(find.text('Add connection'), findsOneWidget, reason: 'saved hosts');
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    // The agents' own is not a saved one: which host is asked, even for an
    // address that means the same from anywhere.
    await HostRepository(bare.secrets).delete('mine');
    await show(
      'l',
      address: 'db.example.com',
      hub: bare.hub,
      channel: bare.channel,
    );
    await open();
    expect(find.text('Through'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    for (final id in ['db-box', 'fresh']) {
      await HostRepository(bare.secrets).delete(id);
    }
    await tester.tap(find.bySemanticsLabel('Set up now'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(shownToasts.last, contains('Save the SSH host'));
    bare.hub.dispose();
    await tester.pump(const Duration(seconds: 8));

    // A phone's form is a page of its own.
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await rig.save([_db('orders')]);
    await show('p');
    expect(find.text('Not available'), findsOneWidget);
    await open();
    expect(find.byType(Dialog), findsNothing);
    expect(
      ModalRoute.of(tester.element(find.text('Add connection'))),
      isA<MaterialPageRoute<Object?>>(),
    );
    expect(find.text('The password stays on this device.'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Add connection'), findsNothing);
    rig.hub.dispose();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 8));
  });

  // #1161: the dialog is the shared card on the theme's scrim.
  for (final MapEntry(key: theme, value: palette) in dialogPalettes.entries) {
    testWidgets('database access, $theme: the card on the scrim; its title '
        'stays over a long list in a short window', (tester) async {
      tester.view.physicalSize = const Size(1200, 360);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final rig = _Rig();
      await rig.save([_db('orders')]);
      await rig.hub.start();
      rig.grantsSay = jsonEncode({
        'path': 'p',
        'workspace': [],
        'agents': {
          for (var i = 0; i < 8; i++)
            't$i': [DbGrant.of(_db('db$i'), fp: 'a$i', name: 'db$i').toJson()],
        },
      });
      await tester.pumpWidget(
        MaterialApp(theme: jeanshTheme(palette), home: const Scaffold()),
      );
      unawaited(
        showDbAccess(
          tester.element(find.byType(Scaffold)),
          rig.hub,
          const Workspace(id: 'w', name: 'edot', projects: []),
        ),
      );
      await tester.pumpAndSettle();
      expectDialogCard(tester, palette);
      await expectBodyScrolls(tester, [find.text('Database access · edot')]);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('database access: the workspace\'s list is read from the host, '
      'allowed and revoked there and on this device', (tester) async {
    final rig = _Rig();
    // Saved twice: one choice, the stricter.
    const strict = DbConnection(
      id: 'safe',
      kind: DbKind.postgres,
      hostId: 'mine',
      port: 5432,
      name: 'safe',
      address: 'db.example.com',
      database: 'shop',
      safety: DbSafety(readOnly: true),
    );
    await rig.save([_db('orders'), strict]);
    await rig.hub.start();
    await tester.pumpAndSettle();
    final fp = dbFingerprint(_db('orders'), hostPin: null)!;
    Map<String, dynamic> grant(String of, String name) =>
        DbGrant.of(_db(name), fp: of, name: name).toJson();
    String listing({bool whole = false}) => jsonEncode({
      'path': 'p',
      'workspace': [if (whole) grant(fp, 'orders')],
      'agents': {
        't1': [grant('a1', 'cache')],
        'gone': [grant('a2', 'old')],
      },
    });
    rig.grantsSay = listing();
    const workspace = Workspace(
      id: 'w',
      name: 'edot',
      projects: [
        AgentProject(
          id: 'p',
          name: 'svc',
          path: '/svc',
          tabs: [AgentTab(id: 't1', name: 'backend')],
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDbAccess(context, rig.hub, workspace),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('open'));
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('Database access · edot'), findsOneWidget);
    expect(rig.commands.last, endsWith(" db grants --ws 'w'"));
    expect(find.text('backend'), findsOneWidget);
    expect(find.text('A closed agent'), findsOneWidget);
    expect(
      find.text(
        'This list is saved on dev-box (your server), not on a Wren server.',
      ),
      findsOneWidget,
    );
    await tap(find.bySemanticsLabel('+ Add connection'));
    expect(find.byKey(ValueKey('db-choice-$fp')), findsOneWidget);
    expect(find.textContaining('safe'), findsOneWidget);
    expect(find.textContaining('orders'), findsNothing);

    await tap(find.byKey(ValueKey('db-choice-$fp')));
    final before = rig.commands.length;
    rig.grantsSay = listing(whole: true);
    await tap(find.bySemanticsLabel('Allow for workspace'));
    final ran = rig.commands.sublist(before);
    expect(ran.first, endsWith(" db grant --ws 'w'"));
    expect(ran.first, contains(fp));
    expect(ran.last, endsWith(" db grants --ws 'w'"));
    expect(await const DbOwnGrants().has('mine', 'w', 'any', fp), true);
    expect(find.byKey(ValueKey('db-grant--$fp')), findsOneWidget);

    // The host cannot be told: this device's own is gone all the same.
    shownToasts.clear();
    rig.grantsSay = '{"error":"disk full"}';
    await tap(
      find.descendant(
        of: find.byKey(ValueKey('db-grant--$fp')),
        matching: find.bySemanticsLabel('Revoke'),
      ),
    );
    expect(await const DbOwnGrants().has('mine', 'w', 'any', fp), false);
    expect(rig.commands, contains(endsWith(" db revoke --ws 'w' --fp '$fp'")));
    expect(shownToasts.single, contains('disk full'));
    expect(find.textContaining('disk full'), findsWidgets);
    await tester.pump(const Duration(seconds: 8));

    rig.grantsSay = listing();
    await tap(find.bySemanticsLabel('Try again'));
    expect(find.text('WHOLE WORKSPACE'), findsOneWidget);
    await const DbOwnGrants().add('mine', 'w', 't1', ['a1']);
    await tap(
      find.descendant(
        of: find.byKey(const ValueKey('db-grant-t1-a1')),
        matching: find.bySemanticsLabel('Revoke'),
      ),
    );
    expect(
      rig.commands,
      contains(endsWith(" db revoke --ws 'w' --tab 't1' --fp 'a1'")),
    );
    expect(await const DbOwnGrants().has('mine', 'w', 't1', 'a1'), false);
    await tap(find.byTooltip('Close'));
    expect(find.text('Database access · edot'), findsNothing);

    // A phone's list is a page of its own.
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    await tap(find.text('open'));
    expect(find.byType(Dialog), findsNothing);
    expect(
      ModalRoute.of(tester.element(find.text('Database access · edot'))),
      isA<MaterialPageRoute<Object?>>(),
    );
    await tap(find.byTooltip('Back'));
    expect(find.text('Database access · edot'), findsNothing);
    rig.hub.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('database access shows TuiSpinner while waiting for grants', (
    tester,
  ) async {
    final pending = Completer<String>();
    final hub = AdeDatabases(
      host: _box,
      open: (_) => throw UnimplementedError(),
      cli: AgentCli((_) => pending.future),
      secrets: InMemorySecretStore(),
      label: 'mac',
      connected: () => false,
      dial: (_) => throw UnimplementedError(),
      confirm: (_, _) async => false,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDbAccess(
                context,
                hub,
                const Workspace(id: 'w', name: 'edot', projects: []),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(TuiDialog), findsOneWidget);
    expect(find.byType(TuiIconButton), findsOneWidget);
    expect(find.byType(TuiSpinner), findsOneWidget);
    pending.complete('{"path":"p","workspace":[],"agents":{}}');
    await tester.pumpAndSettle();
    expect(find.byType(TuiSpinner), findsNothing);
    expect(find.text('WHOLE WORKSPACE'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    hub.dispose();
  });

  testWidgets('DbAddConnection: long through list filters in TuiDropdown and '
      'password stays obscured', (tester) async {
    final hosts = [
      for (var i = 0; i < 10; i++)
        HostProfile(
          id: 'h$i',
          label: 'jump-$i',
          host: '10.0.0.$i',
          username: 'me',
        ),
    ];
    DbAdded? added;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                added = await showDialog<DbAdded>(
                  context: context,
                  builder: (_) => DbAddConnection(
                    grant: const DbGrant(
                      fp: 'f',
                      name: 'orders',
                      engine: 'PostgreSQL',
                      env: DbEnvironment.development,
                      host: 'db',
                      port: 5432,
                      database: 'shop',
                      user: 'app',
                    ),
                    kind: 'PostgreSQL',
                    host: 'dev-box',
                    phone: false,
                    through: hosts,
                    initialThrough: 'h0',
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.byType(TuiDialog), findsOneWidget);
    expect(find.byType(TuiField), findsNWidgets(6));
    expect(find.byType(TuiDropdown<String>), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('db-add-through')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(CustomSingleChildLayout),
        matching: find.byType(TextField),
      ),
      'jump-9',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('jump-9').last);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('db-add-Password')),
        matching: find.byType(TextField),
      ),
      's3cr3t',
    );
    await tester.tap(find.bySemanticsLabel('Save & allow'));
    await tester.pumpAndSettle();
    expect(added, (password: 's3cr3t', through: 'h9'));
  });

  testWidgets('a result under its tool row: the panel on a desktop, the card '
      'and its sheet on a phone', (tester) async {
    final rig = _Rig();
    await rig.save([_db('orders')]);
    await rig.hub.start();
    await tester.pumpAndSettle();
    final fp = dbFingerprint(_db('orders'), hostPin: null)!;
    final opened = <(String, bool)>[];
    final run =
        ChatToolRun(id: '1', name: 'mcp__jeansh-db__query', input: const {})
          ..result = jsonEncode({
            'connection': fp.substring(0, 16),
            'name': 'orders',
            'engine': 'postgres',
            'env': '',
            'statement': 'SELECT 1',
            'class': 'read',
            'columns': [
              {'name': 'id', 'type': ''},
            ],
            'rows': [
              [1],
            ],
            'row_count': 1,
            'ran_on': 'elsewhere',
          });
    Widget? under(BuildContext context, ChatToolRun run) => adeDbResult(
      context,
      run,
      databases: rig.hub,
      onOpen: (db, statement, {required run}) => opened.add((statement, run)),
    );
    Future<void> show(ChatToolRun r) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Builder(
              builder: (context) => under(context, r) ?? const Text('row'),
            ),
          ),
        ),
      ),
    );
    await show(run);
    expect(find.byType(DbResultPanel), findsOneWidget);
    await tester.tap(_openButton);
    expect(opened, [('SELECT 1', true)]);

    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await show(run);
    expect(find.byType(DbResultCard), findsOneWidget);
    await tester.tap(find.text('Show result ›'));
    await tester.pumpAndSettle();
    expect(find.byType(DbResultSheet), findsOneWidget);
    await tester.tap(_openButton);
    expect(opened, hasLength(2));

    // Not here: the connection was removed since.
    await saveDatabases(const []);
    await tester.pumpAndSettle();
    await tester.tap(_openButton);
    await tester.pumpAndSettle(const Duration(seconds: 6));
    expect(opened, hasLength(2));

    for (final other in [
      ChatToolRun(id: '2', name: 'Bash', input: const {})..result = run.result,
      ChatToolRun(id: '3', name: run.name, input: const {})..result = 'Denied',
      ChatToolRun(id: '4', name: run.name, input: const {})
        ..result = run.result
        ..failed = true,
      ChatToolRun(id: '5', name: run.name, input: const {}),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await show(other);
      expect(find.text('row'), findsOneWidget, reason: other.id);
    }
    rig.hub.dispose();
  });

  testWidgets('a write already shown by its DbAskCard adds no second result; '
      'without the card it shows one affected line, never a grid (#1162)', (
    tester,
  ) async {
    final rig = _Rig();
    await rig.save([_db('orders')]);
    await rig.hub.start();
    await tester.pumpAndSettle();
    final fp = dbFingerprint(_db('orders'), hostPin: null)!;
    final writeJson = jsonEncode({
      'connection': fp.substring(0, 16),
      'name': 'orders',
      'engine': 'postgres',
      'env': 'dev',
      'statement': "UPDATE people SET city='Rome' WHERE id=1",
      'class': 'write',
      'columns': [
        {'name': 'id', 'type': 'int4'},
      ],
      'rows': [
        [1],
        [2],
      ],
      'row_count': 2,
      'affected': 1,
      'ms': 343,
      'ran_on': 'device-1',
    });
    final writeResult = DbAiResult.parse(writeJson)!;
    final run =
        ChatToolRun(
            id: 'w1',
            name: 'mcp__jeansh-db__query',
            input: {
              'connection': fp.substring(0, 16),
              'statement': writeResult.statement,
            },
          )
          ..result = writeJson
          ..dbResult = writeResult;

    Future<Widget?> buildResult({
      String tab = 't1',
      Iterable<ChatDbRequest> dbRequests = const [],
    }) async {
      Widget? built;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                built = adeDbResult(
                  context,
                  run,
                  databases: rig.hub,
                  tab: tab,
                  dbRequests: dbRequests,
                );
                return built ?? const Text('none');
              },
            ),
          ),
        ),
      );
      return built;
    }

    // No DbAskCard in conversation (history fallback): one concise line using
    // `affected` (1), never row_count (2), never a grid or "0 rows".
    final fallback = await buildResult();
    expect(fallback, isNotNull);
    expect(find.text('1 row updated · 343 ms'), findsOneWidget);
    expect(find.byType(DbResultPanel), findsNothing);
    expect(find.byType(DbResultCard), findsNothing);
    expect(find.textContaining('0 rows'), findsNothing);
    expect(find.textContaining('2 rows'), findsNothing);

    // Live DbAskCard in DbAskState.done with the matching result suppresses it.
    await rig.hub.bridge!.onLine(
      jsonEncode({
        't': 'ask',
        'id': 'ask-w1',
        'ws': 'w1',
        'tab': 't1',
        'session': 's1',
        'kind': 'write',
        'fp': fp,
        'name': 'orders',
        'statement': writeResult.statement,
        'mask': const <String>[],
        'max_rows': 200,
      }),
    );
    final ask = rig.hub.bridge!.request('ask-w1')! as DbAsk
      ..state = DbAskState.done
      ..result = writeResult;
    final req = ChatDbRequest('ask-w1', {
      'kind': 'write',
      'name': 'orders',
      'fp': fp,
      'statement': writeResult.statement,
    });
    expect(await buildResult(dbRequests: [req]), isNull);
    expect(find.text('none'), findsOneWidget);

    // Different tab or unlinked history request still shows the one-line
    // fallback.
    expect(await buildResult(tab: 'other', dbRequests: [req]), isNotNull);
    expect(find.text('1 row updated · 343 ms'), findsOneWidget);
    expect(
      await buildResult(
        dbRequests: [
          ChatDbRequest('missing-id', {'kind': 'write', 'name': 'orders'}),
        ],
      ),
      isNotNull,
    );
    expect(find.text('1 row updated · 343 ms'), findsOneWidget);

    // Answered on another device with matching outcome.affected also
    // suppresses the duplicate line.
    ask
      ..result = null
      ..state = DbAskState.elsewhere
      ..outcome = (allowed: true, affected: 1, error: '');
    expect(await buildResult(dbRequests: [req]), isNull);
    expect(find.text('none'), findsOneWidget);

    // Without outcome.affected, the card does not say what changed, so the
    // single affected line stays visible.
    ask.outcome = null;
    expect(await buildResult(dbRequests: [req]), isNotNull);
    expect(find.text('1 row updated · 343 ms'), findsOneWidget);

    rig.hub.dispose();
  });

  testWidgets('a failed database query renders DbFailedCard with opener '
      '(run: false) on desktop and phone, while refusals render nothing '
      '(#1163)', (tester) async {
    final db = DbConnection(
      id: 'orders',
      kind: DbKind.postgres,
      hostId: 'mine',
      port: 5432,
      name: 'orders',
      address: 'db.example.com',
      database: 'shop',
      safety: DbSafety.defaultsFor(DbEnvironment.staging),
    );
    final rig = _Rig();
    await rig.save([db]);
    await rig.hub.start();
    await tester.pumpAndSettle();
    final fp = dbFingerprint(db, hostPin: null)!;
    final opened = <(String, bool)>[];

    ChatToolRun failedRun(String id, String error, {String? statement}) =>
        ChatToolRun(
            id: id,
            name: 'mcp__jeansh-db__query',
            input: {
              'connection': fp.substring(0, 16),
              'statement': statement ?? 'select * from nope',
            },
          )
          ..result = error
          ..failed = true;

    Future<void> show(
      ChatToolRun run, {
      String tab = 't1',
      Iterable<ChatDbRequest> dbRequests = const [],
    }) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Builder(
              builder: (context) =>
                  adeDbResult(
                    context,
                    run,
                    databases: rig.hub,
                    tab: tab,
                    dbRequests: dbRequests,
                    onOpen: (conn, stmt, {required run}) =>
                        opened.add((stmt, run)),
                  ) ??
                  const Text('row'),
            ),
          ),
        ),
      ),
    );

    const pgError = 'ERROR: relation "nope" does not exist';
    await show(failedRun('f1', pgError));
    expect(find.byType(DbFailedCard), findsOneWidget);
    final wideCard = tester.widget<DbFailedCard>(find.byType(DbFailedCard));
    expect(wideCard.wide, isTrue);
    expect(wideCard.name, 'orders');
    expect(wideCard.engine, 'postgres');
    expect(wideCard.env, DbEnvironment.staging);
    expect(wideCard.statement, 'select * from nope');
    expect(wideCard.error, pgError);
    expect(find.text(pgError), findsOneWidget);
    expect(find.text('select * from nope'), findsOneWidget);
    expect(find.text('STAGING'), findsOneWidget);
    await tester.tap(_openButton);
    expect(opened, [('select * from nope', false)]);

    // Phone width uses the compact form (wide: false).
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await show(failedRun('f1-phone', pgError));
    expect(find.byType(DbFailedCard), findsOneWidget);
    expect(tester.widget<DbFailedCard>(find.byType(DbFailedCard)).wide, isFalse);
    await tester.tap(_openButton);
    expect(opened, hasLength(2));
    expect(opened.last, ('select * from nope', false));
    tester.view.reset();

    // Denied/refused/connection/missing-connection notices get no DbFailedCard.
    for (final msg in [
      'Wren is not connected',
      'Jeansh is not connected',
      'Wren refused: orders is read-only',
      'Wren refused: that database is set to Never for AI access',
      'No database called "nope" can be used. Call list_connections to see the ones you may use.',
      "Not available: this database's settings aren't on any connected device",
      'The user did not allow it',
      'Denied by the user',
      'Cancelled by the user',
      'Wren did not answer',
      'The device that allowed it disconnected before reporting a result.',
      'Unknown tool or a missing argument',
      '',
    ]) {
      await tester.pumpWidget(const SizedBox());
      await show(failedRun('refused', msg));
      expect(find.byType(DbFailedCard), findsNothing, reason: msg);
      expect(find.text('row'), findsOneWidget, reason: msg);
    }

    // Skipped and denied flags also get no DbFailedCard.
    for (final run in [
      failedRun('denied-flag', pgError)..denied = true,
      failedRun('skipped-flag', pgError)..skipped = true,
    ]) {
      await tester.pumpWidget(const SizedBox());
      await show(run);
      expect(find.byType(DbFailedCard), findsNothing, reason: run.id);
      expect(find.text('row'), findsOneWidget, reason: run.id);
    }

    // A live DbAskCard already showing the same failure avoids a duplicate.
    await rig.hub.bridge!.onLine(
      jsonEncode({
        't': 'ask',
        'id': 'ask-f1',
        'ws': 'w1',
        'tab': 't1',
        'session': 's1',
        'kind': 'write',
        'fp': fp,
        'name': 'orders',
        'statement': 'select * from nope',
        'mask': const <String>[],
        'max_rows': 200,
      }),
    );
    rig.hub.bridge!.request('ask-f1') as DbAsk
      ..state = DbAskState.failed
      ..error = pgError;
    final req = ChatDbRequest('ask-f1', {
      'kind': 'write',
      'name': 'orders',
      'fp': fp,
      'statement': 'select * from nope',
    });
    await tester.pumpWidget(const SizedBox());
    await show(failedRun('f1-dup', pgError), dbRequests: [req]);
    expect(find.byType(DbFailedCard), findsNothing);
    expect(find.text('row'), findsOneWidget);

    rig.hub.dispose();
  });
}
