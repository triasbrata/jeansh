import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/ai/db_result.dart';
import 'package:sshbox/src/db/ai/db_runner.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/redis.dart';
import 'package:sshbox/src/db/redis_ops.dart';
import 'package:sshbox/src/db/safety/safety_gate.dart';
import 'package:sshbox/src/db/sql_engine.dart' hide SqlDialect;
import 'package:sshbox/src/db/sql_engine.dart' as engines show SqlDialect;
import 'package:sshbox/src/db/wire.dart' show DbException;

DbConnection _db(DbKind kind, {List<String>? mask}) => DbConnection(
  id: 'a',
  kind: kind,
  hostId: 'h',
  port: 1,
  maskedColumns: mask ?? defaultMaskedColumns,
);

class _Engine implements SqlEngine {
  _Engine(this.dialect, this.answer);

  @override
  final engines.SqlDialect dialect;
  FutureOr<List<SqlResultSet>> Function(String sql) answer;

  /// Every statement sent, in order, and when each call was made.
  final sent = <String>[];
  var maxRows = 0;

  @override
  Future<List<SqlResultSet>> run(String sql, {int maxRows = 1000}) async {
    sent.add(sql);
    if (sql == 'ROLLBACK' || sql == 'COMMIT') return [SqlResultSet(note: sql)];
    this.maxRows = maxRows;
    return answer(sql);
  }

  @override
  Future<SqlTableInfo> describe(String schema, String table) async =>
      SqlTableInfo(
        schema: schema,
        name: table,
        columns: const [
          SqlColumnInfo(
            name: 'id',
            type: 'int4',
            nullable: false,
            primaryKey: true,
          ),
          SqlColumnInfo(name: 'user_id', type: 'int4', nullable: true),
        ],
        foreignKeys: const [
          SqlForeignKey(
            name: 'fk',
            columns: ['user_id'],
            refSchema: 'public',
            refTable: 'users',
            refColumns: ['id'],
          ),
        ],
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// PostgreSQL's way: the names are asked for afterwards.
class _Asked extends _Engine implements SqlOrigins {
  _Asked(super.dialect, super.answer, this.names);

  final List<String> names;

  @override
  Future<List<String>> originNames(SqlResultSet result) async => names;
}

class _Redis implements RedisClient {
  _Redis(this.replies);

  final Map<String, Object?> replies;
  final sent = <String>[];

  @override
  Future<Object?> command(List<String> args) async {
    sent.add(args.join(' '));
    return replies[args.first];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements DbSession {
  _Session({this.engine, this.reply, _Redis? client, this.found = const {}})
    : ops = client == null ? null : RedisOps(client);

  final SqlEngine? engine;
  final DbResult? reply;
  final RedisOps? ops;
  final Map<String, List<DbObject>> found;

  @override
  SqlEngine? get sql => engine;

  @override
  RedisOps? get redis => ops;

  @override
  Future<DbResult> run(String query) async => reply!;

  @override
  Future<Map<String, List<DbObject>>> objects(
    String filter, {
    String? type,
  }) async => found;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DbRunner _runner(_Session session) => DbRunner((_) async => session);

void main() {
  test('only a statement that asks for rows is a read', () {
    final db = _db(DbKind.postgres);
    CommandRisk risk(String s) => classifyForAgent(db, s).risk;
    for (final read in [
      'SELECT 1',
      '  -- note\n/* more */ (select 1)',
      'SHOW tables',
      'EXPLAIN SELECT 1',
      'WITH a AS (SELECT 1) SELECT * FROM a',
      'SELECT 1; SELECT 2;',
    ]) {
      expect(risk(read), CommandRisk.read, reason: read);
    }
    for (final write in [
      // Each would leave the read-only transaction.
      'COMMIT; SELECT nextval(\'s\')',
      'BEGIN',
      'ROLLBACK',
      'SET statement_timeout = 0',
      'RESET ALL',
      'SELECT 1; /*!50000 DELETE FROM t */',
      'DELETE FROM t WHERE id = 1',
    ]) {
      expect(risk(write).isWrite, isTrue, reason: write);
    }
    expect(classifyForAgent(_db(DbKind.redis), 'GET a').risk, CommandRisk.read);
    expect(classifyForAgent(_db(DbKind.redis), 'SET a 1').risk.isWrite, isTrue);
    expect(
      classifyForAgent(_db(DbKind.mongo), '{"find": "a"}').risk,
      CommandRisk.read,
    );
  });

  test('a PostgreSQL read runs read-only, is rolled back, masked by name and '
      'by the column behind an alias, and counted by its tag', () async {
    final engine = _Asked(
      engines.SqlDialect.postgres,
      (_) => [
        const SqlResultSet(note: 'BEGIN'),
        SqlResultSet(
          columns: const ['id', 'p', 'Email_Address', 'note'],
          rows: [
            ['1', 'hunter2', 'a@b.c', 'x' * 3000],
            ['2', null, 'd@e.f', 'y'],
          ],
          note: 'SELECT 4812',
          truncated: true,
        ),
      ],
      ['id', 'password', 'email', ''],
    );
    final r = await _runner(_Session(engine: engine)).run(
      _db(DbKind.postgres),
      'SELECT id, password AS p, email_address AS "Email_Address", note '
      'FROM users',
      write: false,
      name: 'orders',
      connection: 'abc',
      ranOn: 'me',
      maxRows: 500,
    );
    expect(engine.sent.first, startsWith('BEGIN READ ONLY;\nSELECT id'));
    expect(engine.sent.last, 'ROLLBACK');
    expect(engine.maxRows, dbMaxRows);
    expect(r.rows[0][1], maskedValue);
    expect(r.rows[0][2], maskedValue);
    expect(r.rows[1][1], isNull);
    expect(r.rows[0][3], '${'x' * dbMaxString}…');
    expect(r.masked, containsAll(['password', 'email', 'Email_Address']));
    expect((r.rowCount, r.truncated, r.write), (4812, true, false));
    expect((r.connection, r.ranOn, r.engine), ('abc', 'me', 'postgres'));
    expect(jsonEncode(r.toJson()), isNot(contains('hunter2')));
  });

  test('MySQL reads in a read-only transaction and masks by the origin it '
      'sends; a write runs as it is and says how many', () async {
    final engine = _Engine(
      engines.SqlDialect.mysql,
      (sql) => sql.startsWith('UPDATE')
          ? const [SqlResultSet(affected: 12, note: 'OK, 12 rows affected')]
          : const [
              SqlResultSet(
                columns: ['t'],
                columnOrigins: ['api_token'],
                columnTypes: ['varchar'],
                rows: [
                  ['abc'],
                ],
                note: 'SELECT 1',
              ),
            ],
    );
    final runner = _runner(_Session(engine: engine));
    final db = _db(DbKind.mysql);
    final read = await runner.run(
      db,
      'SELECT api_token AS t FROM k',
      write: false,
      name: 'n',
    );
    expect(engine.sent.first, startsWith('START TRANSACTION READ ONLY;\n'));
    expect(read.rows.single.single, maskedValue);
    expect(read.columns, [('t', 'varchar')]);
    expect(read.rowCount, 1);
    engine.sent.clear();
    final write = await runner.run(
      db,
      'UPDATE k SET a = 1',
      write: true,
      name: 'n',
    );
    expect(engine.sent, ['UPDATE k SET a = 1', 'COMMIT', 'ROLLBACK']);
    expect((write.affected, write.write), (12, true));
  });

  test('SQLite has no transaction to add; a refused statement is still rolled '
      'back where there is one, and calls wait their turn', () async {
    final sqlite = _Engine(
      engines.SqlDialect.sqlite,
      (_) => const [
        SqlResultSet(columns: ['a'], note: 'SELECT 0'),
      ],
    );
    await _runner(_Session(engine: sqlite))
        .run(_db(DbKind.sqlite), 'SELECT a FROM t', write: false, name: 'n');
    expect(sqlite.sent, ['SELECT a FROM t']);

    final gate = Completer<List<SqlResultSet>>();
    final engine = _Engine(engines.SqlDialect.postgres, (_) => gate.future);
    final runner = _runner(_Session(engine: engine));
    final db = _db(DbKind.postgres);
    final first = runner.run(db, 'SELECT 1', write: false, name: 'n');
    final failed = expectLater(first, throwsA(isA<DbException>()));
    final second = runner.run(db, 'SELECT 2', write: false, name: 'n');
    await pumpEventQueue();
    // The second has not been sent while the first is out.
    expect(engine.sent, ['BEGIN READ ONLY;\nSELECT 1']);
    engine.answer = (_) => const [SqlResultSet()];
    gate.completeError(const DbException('column "state" does not exist'));
    await failed;
    await second;
    expect(engine.sent.sublist(1), [
      'ROLLBACK',
      'BEGIN READ ONLY;\nSELECT 2',
      'ROLLBACK',
    ]);

    // A write that gives rows back counts by its tag.
    engine.answer = (_) => const [
      SqlResultSet(
        columns: ['id'],
        rows: [
          ['1'],
        ],
        note: 'UPDATE 1198',
      ),
    ];
    final write = await runner.run(
      db,
      'UPDATE t SET a = 1 RETURNING id',
      write: true,
      name: 'n',
    );
    expect(write.affected, 1198);
  });

  test(
    'documents are masked at any depth, capped, and a write says how many',
    () async {
      final docs = [
        for (var i = 0; i < 3; i++)
          jsonEncode({
            '_id': i,
            'data': {'token': 'sk-1', 'gateway': 'x'},
            'secrets': [1],
            'email': null,
          }),
      ];
      final read =
          await _runner(
            _Session(
              reply: DbResult(
                details: docs,
                note: '3 documents, more on the server',
              ),
            ),
          ).run(
            _db(DbKind.mongo),
            '{"find": "events"}',
            write: false,
            name: 'events',
            maxRows: 2,
          );
      expect(read.docs, hasLength(2));
      expect((read.docs!.first as Map)['data'], {
        'token': maskedValue,
        'gateway': 'x',
      });
      expect((read.docs!.first as Map)['secrets'], maskedValue);
      expect((read.docs!.first as Map)['email'], isNull);
      expect((read.rowCount, read.truncated), (3, true));

      final write = await _runner(
        _Session(reply: const DbResult(details: ['{"n": 3, "nModified": 2}'])),
      ).run(_db(DbKind.mongo), '{"update": "a"}', write: true, name: 'n');
      expect((write.affected, write.docs), (2, null));
    },
  );

  test('Redis hides by the field or key that names the value', () async {
    final client = _Redis({
      'HGETALL': ['user_id', '4411', 'token', 'abc'],
      'HMGET': ['4411', 'abc'],
      'MGET': ['1', 'abc'],
      'HVALS': ['4411', 'abc'],
      'HSCAN': [
        '0',
        ['token', 'abc'],
      ],
      'XRANGE': [
        [
          '1-0',
          ['token', 'abc', 'kind', 'login'],
        ],
      ],
      'GET': 'abc',
      'TTL': 12,
      'LRANGE': ['a', 'b'],
      'DEL': 2,
    });
    final runner = _runner(_Session(client: client));
    Future<Object?> value(String line, {bool write = false}) async =>
        (await runner.run(
          _db(DbKind.redis),
          line,
          write: write,
          name: 'sessions',
        )).value;
    expect(await value('HGETALL session:1'), {
      'user_id': '4411',
      'token': maskedValue,
    });
    expect(await value('HMGET session:1 user_id token'), {
      'user_id': '4411',
      'token': maskedValue,
    });
    expect(await value('MGET a token:b'), {'a': '1', 'token:b': maskedValue});
    expect(await value('HVALS session:1'), [maskedValue, maskedValue]);
    expect(await value('HSCAN session:1 0'), [
      '0',
      {'token': maskedValue},
    ]);
    expect(await value('XRANGE s - +'), [
      [
        '1-0',
        {'token': maskedValue, 'kind': 'login'},
      ],
    ]);
    expect(await value('GET session:token'), maskedValue);
    expect(await value('GET plain'), 'abc');
    expect(await value('HGET session:1 token'), isNull);
    expect(await value('HGETALL a\n\nTTL a'), [
      {'user_id': '4411', 'token': maskedValue},
      12,
    ]);
    expect(await value('LRANGE l 0 -1'), ['a', 'b']);
    final gone = await runner.run(
      _db(DbKind.redis),
      'DEL a b',
      write: true,
      name: 'n',
    );
    expect((gone.affected, gone.value, gone.truncated), (2, 2, false));

    // No more rows of a reply than of a table, a row being a pair where the
    // pairs come flat, and a scan's cursor kept.
    client.replies.addAll({
      'LRANGE': ['a', 'b', 'c'],
      'HGETALL': ['a', '1', 'b', '2'],
      'SCAN': [
        '7',
        ['x', 'y'],
      ],
    });
    Future<(Object?, bool)> one(String line) async {
      final r = await runner.run(
        _db(DbKind.redis),
        line,
        write: false,
        name: 'n',
        maxRows: 1,
      );
      return (r.value, r.truncated);
    }

    for (final (line, value) in [
      ('LRANGE l 0 -1', ['a']),
      ('HGETALL h', {'a': '1'}),
      (
        'SCAN 0',
        [
          '7',
          ['x'],
        ],
      ),
    ]) {
      final (got, cut) = await one(line);
      expect(got, value, reason: line);
      expect(cut, isTrue, reason: line);
    }
  });

  test(
    'the schema is names, or one table\'s columns, and never rows',
    () async {
      final session = _Session(
        engine: _Engine(
          engines.SqlDialect.postgres,
          (_) => throw StateError('no query'),
        ),
        found: {
          'public': [
            (name: 'orders', type: 'table'),
            (name: 'users', type: 'table'),
          ],
        },
      );
      final runner = _runner(session);
      final db = _db(DbKind.postgres);
      final names = await runner.schema(db, name: 'n');
      expect(names.schema, {
        'names': ['public.orders', 'public.users'],
      });
      expect(names.statement, 'schema');
      final one = await runner.schema(db, name: 'n', table: 'orders');
      final answer = one.schema! as Map;
      expect(answer['table'], 'public.orders');
      expect((answer['columns'] as List).first, {
        'name': 'id',
        'type': 'int4',
        'nullable': false,
        'primary_key': true,
      });
      expect((answer['foreign_keys'] as List).single, {
        'columns': ['user_id'],
        'references': 'public.users',
      });
      await expectLater(
        runner.schema(db, name: 'n', table: 'nope'),
        throwsA(isA<DbException>()),
      );

      final many = _Session(
        found: {
          '': [
            for (var i = 0; i < dbMaxNames + 2; i++)
              (name: 'k$i', type: 'string'),
          ],
        },
      );
      final keys = await _runner(many).schema(_db(DbKind.redis), name: 'n');
      final listed = keys.schema! as Map;
      expect(listed['names'], hasLength(dbMaxNames));
      expect(listed['more'], 2);
      final key = await _runner(many)
          .schema(_db(DbKind.redis), name: 'n', table: 'k1');
      expect(key.schema, {'name': 'k1'});
    },
  );
}
