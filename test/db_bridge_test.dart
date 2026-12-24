import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/db/ai/db_bridge.dart';
import 'package:sshbox/src/db/ai/db_identity.dart';
import 'package:sshbox/src/db/ai/db_result.dart';
import 'package:sshbox/src/db/ai/db_runner.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/safety/safety_gate.dart';
import 'package:sshbox/src/db/sql_engine.dart' hide SqlDialect;
import 'package:sshbox/src/db/sql_engine.dart' as engines show SqlDialect;
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/security/app_lock.dart';

class _Engine implements SqlEngine {
  final sent = <String>[];
  Object? failure;
  Completer<void>? hold;
  var cancelled = 0;
  var plan =
      'Update on orders  (cost=0.00..35.50 rows=0 width=6)\n'
      '  ->  Seq Scan on orders  (cost=0.00..35.50 rows=1204 width=6)';

  @override
  engines.SqlDialect get dialect => engines.SqlDialect.postgres;

  @override
  Future<List<SqlResultSet>> run(String sql, {int maxRows = 1000}) async {
    if (sql == 'ROLLBACK' || sql == 'COMMIT') return const [];
    sent.add(sql);
    await hold?.future;
    if (failure case final failure?) throw failure;
    return const [
      SqlResultSet(
        columns: ['id', 'email'],
        rows: [
          ['1', 'a@b.c'],
        ],
        note: 'SELECT 1',
      ),
    ];
  }

  @override
  Future<String> explain(String sql, {bool analyze = false}) async {
    if (failure case final failure?) throw failure;
    return plan;
  }

  @override
  bool get canCancel => true;

  @override
  Future<void> cancel() async => cancelled++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements DbSession {
  _Session(this.engine);

  final _Engine engine;

  @override
  SqlEngine? get sql => engine;

  @override
  Future<Map<String, List<DbObject>>> objects(
    String filter, {
    String? type,
  }) async => {
    'public': [(name: 'orders', type: 'table')],
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DbLocal _local(
  String name, {
  int level = 1,
  bool readOnly = false,
  bool never = false,
  String? fp,
  bool pinned = true,
}) => DbLocal(
  db: DbConnection(
    id: name,
    kind: DbKind.postgres,
    hostId: 'h',
    port: 5432,
    address: 'db.example.com',
    database: name,
    user: 'app',
    aiAccess: never ? DbAiAccess.never : DbAiAccess.ask,
    safety: DbSafety(
      env: DbEnvironment.staging,
      level: level,
      readOnly: readOnly,
    ),
  ),
  name: name,
  fp: pinned ? (fp ?? name).padRight(20, '0') : null,
);

String _fp(String name) => name.padRight(20, '0');

/// A bridge and what it sent.
class _Rig {
  _Rig() {
    bridge = DbBridge(
      host: 'h1',
      device: 'me',
      send: (line) {
        final json = jsonDecode(line) as Map<String, dynamic>;
        onSend?.call(json);
        sent.add(json);
      },
      connections: () async => locals,
      runner: DbRunner((_) async => _Session(engine)),
      grants: (ws) async {
        if (broken) throw StateError('no file');
        return file;
      },
      confirm: (local, statement) async {
        confirmed.add(statement);
        return gate();
      },
      now: () => clock,
    );
  }

  var locals = [
    _local('orders'),
    _local('safe', level: 2),
    _local('frozen', readOnly: true),
    _local('secret', never: true),
    _local('unpinned', pinned: false),
  ];
  late final DbBridge bridge;
  void Function(Map<String, dynamic> line)? onSend;
  final engine = _Engine();
  final sent = <Map<String, dynamic>>[];
  final confirmed = <String>[];
  var file = const DbGrants();
  var broken = false;
  var clock = DateTime(2026);
  Future<bool?> Function() gate = () async => true;

  Map<String, dynamic> get last => sent.last;

  Future<void> line(Map<String, dynamic> json) =>
      bridge.onLine(jsonEncode(json));

  Future<void> allowHere(String name, {String tab = 't'}) =>
      const DbOwnGrants().add('h1', 'w', tab, [_fp(name)]);

  Map<String, dynamic> call(
    String t,
    String id,
    String name,
    String statement, {
    String op = 'query',
    String session = 's1',
  }) => {
    't': t,
    'id': id,
    'ws': 'w',
    'tab': 't',
    'session': session,
    'fp': _fp(name),
    'name': name,
    'op': op,
    'statement': statement,
    'mask': <String>[],
    'max_rows': 200,
  };

  Future<void> ask(
    String id,
    String name,
    String statement, {
    String kind = 'write',
    String session = 's1',
  }) => line({
    ...call('ask', id, name, statement, session: session),
    'kind': kind,
  });
}

const _update = "UPDATE orders SET status = 'x' WHERE id = 1";

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('it says what it has: summaries only, a Never one by fingerprint, an '
      'unpinned one not at all', () async {
    final rig = _Rig();
    await rig.bridge.start();
    expect(rig.last['t'], 'hello');
    expect(rig.last['device'], 'me');
    expect(rig.last['never'], [_fp('secret')]);
    final offered = rig.last['connections'] as List;
    expect([for (final c in offered) c['name']], ['orders', 'safe', 'frozen']);
    expect(offered.first, {
      'fp': _fp('orders'),
      'name': 'orders',
      'engine': 'postgres',
      'env': 'STAGING',
      'read_only': false,
    });
    expect(jsonEncode(rig.sent), isNot(contains('db.example.com')));
    rig.locals = [_local('new')];
    await rig.bridge.refresh();
    expect(rig.last['t'], 'connections');
    expect(rig.bridge.locals.single.name, 'new');

    rig.bridge
      ..active()
      ..active();
    expect(rig.sent.where((l) => l['t'] == 'active'), hasLength(1));
    rig.clock = rig.clock.add(const Duration(seconds: 11));
    rig.bridge.active();
    expect(rig.sent.where((l) => l['t'] == 'active'), hasLength(2));
    for (final junk in ['nonsense', '[1]', '{"t":"future"}']) {
      await rig.bridge.onLine(junk);
    }
  });

  test('two saved connections to one database: offered once, and the '
      'stricter one answers', () async {
    final rig = _Rig()
      ..locals = [
        _local('open', fp: 'same'),
        _local('strict', level: 2, readOnly: true, fp: 'same'),
        _local('shown', fp: 'two'),
        _local('hidden', never: true, fp: 'two'),
      ];
    await rig.bridge.start();
    expect(
      [for (final c in rig.last['connections'] as List) c['name']],
      ['strict'],
    );
    expect(rig.last['never'], [_fp('two')]);
    await rig.line(rig.call('check', '1', 'same', _update));
    expect(rig.last['refused'], 'Jeansh refused: strict is read-only');
    await rig.line(rig.call('check', '2', 'two', 'SELECT 1'));
    expect(rig.last['refused'], 'Jeansh refused: hidden is hidden from agents');
  });

  test('a check: this device must have granted it itself; a write asks and is '
      'estimated; safe mode asks a read', () async {
    final rig = _Rig();
    await rig.bridge.start();
    await rig.line(rig.call('check', '1', 'orders', 'SELECT 1'));
    expect(rig.last['confirm'], true);
    expect(rig.last['ask'], false);
    // The host's file granting it changes nothing.
    rig.file = DbGrants(workspace: [rig.locals.first.descriptor]);
    await rig.line(rig.call('check', '2', 'orders', 'SELECT 1'));
    expect(rig.last['confirm'], true);

    await rig.allowHere('orders');
    await rig.line(rig.call('check', '3', 'orders', 'SELECT 1'));
    expect(rig.last, {
      't': 'checked',
      'id': '3',
      'class': 'read',
      'ask': false,
      'impact': '',
      'safe': '1 · STAGING',
      'danger': false,
    });
    await rig.line(rig.call('check', '4', 'orders', _update));
    expect(rig.last['class'], 'write');
    expect(rig.last['ask'], true);
    expect(rig.last['impact'], 'About 1,204 rows in orders');
    await rig.line(rig.call('check', '5', 'orders', 'DROP TABLE orders'));
    expect((rig.last['danger'], rig.last['impact']), (true, ''));

    await rig.allowHere('safe');
    await rig.line(rig.call('check', '6', 'safe', 'SELECT 1'));
    expect(rig.last['ask'], true);
    // Browsing the schema is never asked, at any level.
    await rig.line(rig.call('check', '7', 'safe', '', op: 'schema'));
    expect((rig.last['class'], rig.last['ask']), ('read', false));

    for (final (name, statement, said) in [
      ('frozen', _update, 'Jeansh refused: frozen is read-only'),
      ('secret', 'SELECT 1', 'Jeansh refused: secret is hidden from agents'),
      (
        'gone',
        'SELECT 1',
        "Not available: this database's settings aren't on this device.",
      ),
    ]) {
      await rig.line(rig.call('check', name, name, statement));
      expect(rig.last['refused'], said, reason: name);
      expect(rig.last['ask'], false);
      expect(rig.last.containsKey('confirm'), false);
    }
    expect(rig.engine.sent, isEmpty);
  });

  test('a run is a granted read that needs no tap, once; anything else is '
      'sent back to be asked', () async {
    final rig = _Rig();
    await rig.bridge.start();
    await rig.line(rig.call('run', '1', 'orders', 'SELECT 1'));
    expect(rig.last, {'t': 'needs_ask', 'id': '1'});
    await rig.allowHere('orders');
    await rig.line(rig.call('run', '2', 'orders', _update));
    expect(rig.last['t'], 'needs_ask');
    expect(rig.engine.sent, isEmpty);

    await rig.line(rig.call('run', '3', 'orders', 'SELECT id, email FROM u'));
    final result = DbAiResult.parse(jsonEncode(rig.last['result']))!;
    expect(rig.last['ok'], true);
    expect(result.rows, [
      ['1', maskedValue],
    ]);
    expect(
      (result.ranOn, result.connection),
      ('me', _fp('orders').substring(0, 16)),
    );
    final count = rig.sent.length;
    await rig.line(rig.call('run', '3', 'orders', 'SELECT id FROM u'));
    expect(rig.sent, hasLength(count));

    await rig.line(rig.call('run', '4', 'orders', 'orders', op: 'schema'));
    expect(rig.last['result']['schema'], isNotNull);

    await rig.allowHere('safe');
    await rig.line(rig.call('run', '5', 'safe', 'SELECT 1'));
    expect(rig.last['t'], 'needs_ask');
    await rig.line(rig.call('run', '6', 'frozen', _update));
    expect(rig.last['error'], 'Jeansh refused: frozen is read-only');

    rig.engine.failure = const DbException('column "nope" does not exist');
    await rig.line(rig.call('run', '7', 'orders', 'SELECT nope'));
    expect(rig.last['error'], 'column "nope" does not exist');
    rig.engine.failure = StateError('db.example.com:5432 refused');
    await rig.line(rig.call('run', '8', 'orders', 'SELECT 2'));
    expect(rig.last['error'], 'Jeansh could not run it on this device.');
  });

  test('a write runs only from a tap here, on the statement shown, and only '
      'after go', () async {
    final rig = _Rig();
    await rig.bridge.start();
    await rig.allowHere('orders');
    await rig.ask('a', 'orders', _update);
    final ask = rig.bridge.request('a')! as DbAsk;
    expect((ask.write, ask.blocked, ask.state), (true, '', DbAskState.asking));
    expect(ask.impact, 'About 1,204 rows in orders');
    // A go nobody tapped for does nothing.
    await rig.line({'t': 'go', 'id': 'a'});
    expect(rig.engine.sent, isEmpty);

    await rig.bridge.allow('a');
    expect(rig.confirmed, [_update]);
    expect(rig.last, {'t': 'answer', 'id': 'a', 'allow': true});
    expect(rig.engine.sent, isEmpty);
    // A second ask under the same id cannot swap the statement.
    await rig.ask('a', 'orders', 'DELETE FROM orders');
    await rig.line({'t': 'go', 'id': 'a'});
    expect(rig.engine.sent, [_update]);
    expect(ask.state, DbAskState.done);
    expect(rig.last['ok'], true);
    await rig.line({'t': 'go', 'id': 'a'});
    expect(rig.engine.sent, hasLength(1));

    // Nor can one arriving while the first is still being made.
    await Future.wait([
      rig.ask('z', 'orders', _update),
      rig.ask('z', 'orders', 'DELETE FROM orders'),
    ]);
    expect((rig.bridge.request('z')! as DbAsk).statement, _update);

    // The helper calling a write a read does not make it one.
    await rig.ask('b', 'orders', _update, kind: 'read');
    expect((rig.bridge.request('b')! as DbAsk).write, true);

    rig.engine.failure = const DbException('deadlock detected');
    await rig.bridge.allow('b');
    await rig.line({'t': 'go', 'id': 'b'});
    final b = rig.bridge.request('b')! as DbAsk;
    expect((b.state, b.error), (DbAskState.failed, 'deadlock detected'));
    expect(rig.last['error'], 'deadlock detected');
  });

  test('Allow is off without the connection or this device\'s own grant, and '
      'on a read-only one; Deny always works', () async {
    final rig = _Rig();
    await rig.bridge.start();
    await rig.allowHere('frozen');
    for (final (id, name, why) in [
      ('1', 'gone', "settings aren't on this device"),
      ('2', 'orders', "haven't allowed this database on this device"),
      ('3', 'frozen', 'frozen is read-only on this device.'),
      ('4', 'secret', "settings aren't on this device"),
    ]) {
      await rig.ask(id, name, _update);
      expect((rig.bridge.request(id)! as DbAsk).blocked, contains(why));
      final count = rig.sent.length;
      await rig.bridge.allow(id);
      expect(rig.sent, hasLength(count), reason: name);
      rig.bridge.deny(id);
      expect(rig.last, {'t': 'answer', 'id': id, 'allow': false});
      expect(rig.bridge.request(id)!.state, DbAskState.denied);
    }
    expect(rig.confirmed, isEmpty);
  });

  test('safe mode after the tap: backing out leaves the card, a refusal '
      'denies', () async {
    final rig = _Rig();
    await rig.bridge.start();
    await rig.allowHere('orders');
    await rig.ask('a', 'orders', _update);
    rig.gate = () async => null;
    await rig.bridge.allow('a');
    expect(rig.bridge.request('a')!.state, DbAskState.asking);
    rig.gate = () async => throw StateError('no context');
    await rig.bridge.allow('a');
    expect(rig.bridge.request('a')!.state, DbAskState.asking);
    rig.gate = () async => false;
    await rig.bridge.allow('a');
    expect(rig.last, {'t': 'answer', 'id': 'a', 'allow': false});

    // Answered elsewhere while safe mode was still asking.
    await rig.ask('b', 'orders', _update);
    final held = Completer<bool?>();
    rig.gate = () => held.future;
    final allowing = rig.bridge.allow('b');
    // A go while safe mode is still asking: nothing was answered yet.
    await rig.line({'t': 'go', 'id': 'b'});
    expect(rig.engine.sent, isEmpty);
    await rig.line({'t': 'answered', 'id': 'b'});
    final count = rig.sent.length;
    held.complete(true);
    await allowing;
    expect(rig.sent, hasLength(count));
    expect(rig.bridge.request('b')!.state, DbAskState.elsewhere);
  });

  test('a read asked once a session: allowed it stays allowed, refused it is '
      'not asked again', () async {
    final rig = _Rig();
    await rig.bridge.start();
    await rig.allowHere('safe');
    await rig.ask('a', 'safe', 'SELECT 1', kind: 'read');
    await rig.bridge.allow('a');
    await rig.line({'t': 'go', 'id': 'a'});
    await rig.line(rig.call('check', '1', 'safe', 'SELECT 2'));
    expect(rig.last['ask'], false);
    await rig.line(rig.call('run', '2', 'safe', 'SELECT 2'));
    expect(rig.last['ok'], true);
    await rig.line(rig.call('check', '3', 'safe', 'SELECT 2', session: 's2'));
    expect(rig.last['ask'], true);

    await rig.ask('b', 'safe', 'SELECT 1', kind: 'read', session: 's2');
    rig.bridge.deny('b');
    await rig.line(rig.call('check', '4', 'safe', 'SELECT 3', session: 's2'));
    expect(rig.last['refused'], 'Denied by the user');
    await rig.line(rig.call('run', '5', 'safe', 'SELECT 3', session: 's2'));
    expect(rig.last['error'], 'Denied by the user');
  });

  test('another device first, or claude giving up: the card says so, however '
      'early the word comes', () async {
    final rig = _Rig();
    await rig.bridge.start();
    await rig.allowHere('orders');
    await rig.ask('a', 'orders', _update);
    await rig.line({'t': 'answered', 'id': 'a'});
    expect(rig.bridge.request('a')!.state, DbAskState.elsewhere);
    await rig.bridge.allow('a');
    expect(rig.confirmed, isEmpty);

    await rig.ask('b', 'orders', _update);
    rig.bridge.deny('b');
    await rig.line({'t': 'answered', 'id': 'b'});
    expect(rig.bridge.request('b')!.state, DbAskState.elsewhere);

    // How it went there, said after.
    var told = 0;
    rig.bridge.addListener(() => told++);
    DbOutcome? of(String id) => (rig.bridge.request(id)! as DbAsk).outcome;
    await rig.line({'t': 'outcome', 'id': 'a', 'allowed': 'yes'});
    expect(of('a'), isNull);
    await rig.line({
      't': 'outcome',
      'id': 'a',
      'allowed': true,
      'affected': 1198,
      'ms': 40,
    });
    expect(of('a'), (allowed: true, affected: 1198, error: ''));
    expect(told, 1);
    await rig.line({
      't': 'outcome',
      'id': 'b',
      'allowed': false,
      'affected': 'x',
      'error': 'gone',
    });
    expect(of('b'), (allowed: false, affected: null, error: 'gone'));
    // Before the card: kept for it. For one still asking: not believed.
    await rig.line({'t': 'answered', 'id': 'early'});
    await rig.line({'t': 'outcome', 'id': 'early', 'allowed': true});
    await rig.ask('early', 'orders', _update);
    expect(of('early'), (allowed: true, affected: null, error: ''));
    await rig.ask('open', 'orders', _update);
    await rig.line({'t': 'outcome', 'id': 'open', 'allowed': true});
    expect(of('open'), isNull);
    expect(rig.bridge.request('open')!.state, DbAskState.asking);

    // Before the card was made.
    await rig.line({'t': 'cancelled', 'id': 'c'});
    await rig.ask('c', 'orders', _update);
    expect(rig.bridge.request('c')!.state, DbAskState.gone);

    // While running: cancel from here stops the statement.
    await rig.ask('d', 'orders', _update);
    await rig.bridge.allow('d');
    rig.engine.hold = Completer();
    final running = rig.line({'t': 'go', 'id': 'd'});
    await pumpEventQueue();
    await rig.bridge.cancel('d');
    expect(rig.last, {'t': 'cancel', 'id': 'd'});
    expect(rig.engine.cancelled, 1);
    await rig.line({'t': 'cancelled', 'id': 'd'});
    rig.engine.hold!.complete();
    await running;
    expect(rig.bridge.request('d')!.state, DbAskState.gone);
    await rig.bridge.cancel('d');
    expect(rig.engine.cancelled, 1);
  });

  test('a pick sends the descriptors and is remembered only on go', () async {
    final rig = _Rig();
    await rig.bridge.start();
    var changes = 0;
    rig.bridge.addListener(() => changes++);
    await rig.line({
      't': 'pick',
      'id': 'p',
      'ws': 'w',
      'tab': 't',
      'wanted': ['orders', 'secret', _fp('safe')],
      'differs': [
        {'name': 'orders', 'granted': rig.locals[1].descriptor.toJson()},
      ],
    });
    final pick = rig.bridge.request('p')! as DbPick;
    expect(pick.wanted, {_fp('orders'), _fp('safe')});
    expect(pick.differs.single.database, 'safe');
    expect(pick.confirming, isNull);
    rig.bridge.pick('p', {_fp('secret')}, whole: false);
    expect(pick.state, DbAskState.asking);

    rig.bridge.pick('p', {_fp('orders'), _fp('secret')}, whole: false);
    expect(rig.last['scope'], 'agent');
    final sent = (rig.last['connections'] as List).single as Map;
    expect(
      (sent['name'], sent['host'], sent['user']),
      ('orders', 'db.example.com', 'app'),
    );
    expect(sent['mask'], defaultMaskedColumns);
    Future<bool> mine(String tab) =>
        const DbOwnGrants().has('h1', 'w', tab, _fp('orders'));
    expect(await mine('t'), false);
    await rig.line({'t': 'go', 'id': 'p'});
    expect(pick.state, DbAskState.done);
    expect((await mine('t'), await mine('other')), (true, false));
    expect(changes, greaterThan(2));
    await const DbOwnGrants().remove('h1', 'w', 't', _fp('orders'));
    expect(await mine('t'), false);

    await rig.line({'t': 'pick', 'id': 'q', 'ws': 'w', 'tab': 't'});
    rig.bridge.deny('q');
    expect(rig.last, {
      't': 'picked',
      'id': 'q',
      'allow': false,
      'scope': 'agent',
      'connections': [],
    });
  });

  test('a grant made elsewhere is agreed to here in its own scope', () async {
    final rig = _Rig();
    await rig.bridge.start();
    Map<String, dynamic> pick(String id, List<String> wanted) => {
      't': 'pick',
      'id': id,
      'ws': 'w',
      'tab': 't',
      'wanted': wanted,
      'here': true,
    };
    rig.file = DbGrants(workspace: [rig.locals.first.descriptor]);
    await rig.line(pick('1', [_fp('orders')]));
    expect((rig.bridge.request('1')! as DbPick).confirming, true);
    await rig.line(pick('2', [_fp('safe')]));
    expect((rig.bridge.request('2')! as DbPick).confirming, false);
    rig.broken = true;
    await rig.line(pick('3', [_fp('orders')]));
    expect((rig.bridge.request('3')! as DbPick).confirming, false);
    await rig.line(pick('4', [_fp('gone')]));
    expect(rig.bridge.request('4'), isNull);
    rig.bridge.pick('1', {_fp('orders')}, whole: true);
    await rig.line({'t': 'go', 'id': '1'});
    expect(
      await const DbOwnGrants().has('h1', 'w', 'any', _fp('orders')),
      true,
    );
  });

  test(
    'set up now: ready only once the connection asked for is here',
    () async {
      final rig = _Rig();
      await rig.bridge.start();
      final wanted = _local('late').descriptor;
      await rig.line({
        't': 'setup',
        'id': 's',
        'ws': 'w',
        'tab': 't',
        'descriptor': wanted.toJson(),
      });
      expect((rig.bridge.request('s')! as DbSetup).descriptor.database, 'late');
      expect(await rig.bridge.setUp('s'), false);
      // Another window saw it first: this one's own setting up still stands.
      await rig.line({'t': 'answered', 'id': 's'});
      rig.locals = [...rig.locals, _local('late')];
      final prefs = await SharedPreferences.getInstance();
      final keptWhenTold = <bool>[];
      rig.onSend = (line) {
        if (line['t'] == 'connections') {
          keptWhenTold.add(
            (prefs.getStringList(DbOwnGrants.key) ?? const []).isNotEmpty,
          );
        }
      };
      expect(await rig.bridge.setUp('s'), true);
      expect(keptWhenTold, [true]);
      rig.onSend = null;
      expect(rig.last, {'t': 'ready', 'id': 's'});
      expect(rig.sent[rig.sent.length - 2]['t'], 'connections');
      expect(await const DbOwnGrants().has('h1', 'w', 't', _fp('late')), true);
      expect(await rig.bridge.setUp('s'), false);

      await rig.line({
        't': 'setup',
        'id': 'n',
        'ws': 'w',
        'tab': 't',
        'descriptor': wanted.toJson(),
      });
      rig.bridge.deny('n');
      expect(rig.last, {'t': 'answer', 'id': 'n', 'allow': false});
      await rig.line({'t': 'setup', 'id': 'bad'});
      expect(rig.bridge.request('bad'), isNull);
      var told = 0;
      rig.bridge.addListener(() => told++);
      await rig.line({'t': 'grants', 'ws': 'w'});
      expect(told, 1);
      rig.bridge.dispose();
      await rig.line({'t': 'grants', 'ws': 'w'});
      expect(told, 1);
    },
  );

  test('the tap stands for a plain confirmation; a name to type is still '
      'asked, and read-only is never lifted', () async {
    final prompter = _Prompter();
    Future<bool?> tap(DbConnection db, String statement, {bool bio = false}) =>
        dbTapGate(
          db,
          label: 'x',
          statement: statement,
          prompter: prompter,
          biometrics: _Biometrics(bio),
        );
    DbConnection db({int level = 3, bool readOnly = false}) => DbConnection(
      id: 'a',
      kind: DbKind.postgres,
      hostId: 'h',
      port: 1,
      safety: DbSafety(level: level, readOnly: readOnly),
    );
    expect(await tap(db(), _update), true);
    expect(prompter.confirms, 0);
    expect(await tap(db(), 'DROP TABLE orders'), isNull);
    expect(prompter.confirms, 1);
    prompter.answer = const GateAnswer(confirmed: true, typed: ['orders']);
    expect(await tap(db(), 'DROP TABLE orders'), true);
    prompter.answer = const GateAnswer(confirmed: true, typed: ['nope']);
    expect(await tap(db(), 'DROP TABLE orders'), false);
    expect(await tap(db(readOnly: true), _update), false);
    expect(prompter.lifts, 0);
    prompter.typed = false;
    expect(await tap(db(level: 5), _update), false);
  });
}

class _Prompter implements GatePrompter {
  GateAnswer answer = GateAnswer.cancel;
  var typed = true;
  var confirms = 0;
  var lifts = 0;

  @override
  Future<GateAnswer> confirm(GateRequest request) async {
    confirms++;
    return answer;
  }

  @override
  Future<bool> offerEnableWrites(ReadOnlyBlock block) async {
    lifts++;
    return true;
  }

  @override
  Future<bool> typedConfirmation(String expected, String reason) async => typed;
}

class _Biometrics implements BiometricAuth {
  _Biometrics(this.works);

  final bool works;

  @override
  Future<bool> available() async => works;

  @override
  Future<BiometricResult> authenticate(String reason) async =>
      BiometricResult.success;
}
