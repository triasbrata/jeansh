import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/mysql.dart';
import 'package:sshbox/src/db/mysql_engine.dart';
import 'package:sshbox/src/db/postgres.dart';
import 'package:sshbox/src/db/postgres_engine.dart';
import 'package:sshbox/src/db/sql_ddl.dart';
import 'package:sshbox/src/db/sql_engine.dart';
import 'package:sshbox/src/db/sqlite.dart';
import 'package:sshbox/src/db/wire.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// The structure changes sent to real servers: a throwaway PostgreSQL on
/// 55432, MySQL on 53307, MariaDB on 53308 (each test skips itself when
/// nothing listens) and the `sqlite3` of this machine.
Future<Tunnel?> _dial(int port) async {
  try {
    final s = await Socket.connect(
      '127.0.0.1',
      port,
      timeout: const Duration(seconds: 2),
    );
    return (output: s, input: s);
  } on SocketException {
    return null;
  }
}

Future<SqliteProcess> _localExec(String command) async {
  final process = await Process.start('sh', ['-c', command]);
  return (
    output: () async {
      final text = await process.stdout.transform(utf8.decoder).join();
      await process.exitCode;
      return text;
    }(),
    cancel: process.kill,
  );
}

Future<SqlTableInfo> _people(SqlEngine e, String schema) =>
    e.describe(schema, 'people');

List<String> _names(SqlTableInfo i) => [for (final c in i.columns) c.name];

Future<void> _structure(SqlEngine e, String schema, SqlDialect d) async {
  // Rename, retype, add, drop a column and drop an index, in one plan.
  var info = await _people(e, schema);
  expect(_names(info), ['id', 'name', 'legacy']);
  final plan = buildDdl(d, info, [
    RenameColumn('name', 'title'),
    ChangeType('legacy', 'varchar(40)'),
    AddColumn('paid_at', 'integer', nullable: false, defaultValue: '0'),
    DropIndex('idx_name'),
  ]);
  final outcome = await applyDdl(e, plan);
  expect(outcome.ok, isTrue, reason: outcome.message);
  info = await _people(e, schema);
  expect(_names(info), containsAll(['id', 'title', 'legacy', 'paid_at']));
  expect(_names(info), isNot(contains('name')));
  expect(info.indexes.where((i) => i.name == 'idx_name'), isEmpty);
  final legacy = info.columns.firstWhere((c) => c.name == 'legacy');
  expect(legacy.type.toLowerCase(), matches('varchar|character varying'));
  final paid = info.columns.firstWhere((c) => c.name == 'paid_at');
  expect(paid.nullable, isFalse);
  // The rows survived whatever the engine had to do to change the type.
  final rows = (await e.run(
    'SELECT ${d.quote('id')}, ${d.quote('title')}, '
    '${d.quote('legacy')} FROM ${d.qualified(schema, 'people')} '
    'ORDER BY 1',
  )).single.rows;
  expect(rows, [
    ['1', 'ann', 'x'],
    ['2', 'bob', 'y'],
  ]);

  final drop = await applyDdl(
    e,
    buildDdl(d, info, [DropColumn('legacy'), DropColumn('paid_at')]),
  );
  expect(drop.ok, isTrue, reason: drop.message);
  expect(_names(await _people(e, schema)), ['id', 'title']);
}

Future<void> _failure(SqlEngine e, String schema, SqlDialect d) async {
  // The second statement fails: an engine with transactional DDL leaves
  // nothing, one without keeps the first and says so.
  final info = await _people(e, schema);
  final plan = DdlPlan(
    statements: [
      'ALTER TABLE ${d.qualified(schema, 'people')} '
          'ADD COLUMN ${d.quote('first_ok')} integer',
      'ALTER TABLE ${d.qualified(schema, 'people')} '
          'ADD COLUMN ${d.quote('id')} integer',
    ],
    dialect: d,
  );
  final outcome = await applyDdl(e, plan);
  expect(outcome.ok, isFalse);
  final names = _names(await _people(e, schema));
  if (d.transactionalDdl) {
    expect(outcome.rolledBack, isTrue);
    expect(outcome.message, contains('Nothing was changed'));
    expect(names, isNot(contains('first_ok')));
  } else {
    expect(outcome.rolledBack, isFalse);
    expect(outcome.message, contains('1 of 2 statements were made'));
    expect(names, contains('first_ok'));
  }
  expect(info, isNotNull);
}

void main() {
  test(
    'PostgreSQL: structure changes and a failure that leaves nothing',
    () async {
      final tunnel = await _dial(55432);
      if (tunnel == null) return markTestSkipped('no server on 55432');
      final client = await PostgresClient.connect(
        tunnel,
        user: 'postgres',
        password: 'pgsecret',
      );
      final e = PostgresEngine(
        client,
        redial: () async => (await _dial(55432))!,
      );
      addTearDown(e.close);
      await e.run(
        'DROP SCHEMA IF EXISTS dbsql CASCADE; CREATE SCHEMA dbsql; '
        'CREATE TABLE dbsql.people (id bigint PRIMARY KEY, name text, legacy text); '
        "INSERT INTO dbsql.people VALUES (1,'ann','x'),(2,'bob','y'); "
        'CREATE INDEX idx_name ON dbsql.people (name)',
      );
      addTearDown(() => e.run('DROP SCHEMA IF EXISTS dbsql CASCADE'));
      await _structure(e, 'dbsql', SqlDialect.postgres);
      await _failure(e, 'dbsql', SqlDialect.postgres);
    },
  );

  for (final (label, port, d) in [
    ('MySQL', 53307, SqlDialect.mysql),
    ('MariaDB', 53308, SqlDialect.mariadb),
  ]) {
    test(
      '$label: structure changes and a failure that keeps the first',
      () async {
        final tunnel = await _dial(port);
        if (tunnel == null) return markTestSkipped('no server on $port');
        final client = await MysqlClient.connect(
          tunnel,
          user: 'root',
          password: 'mysecret',
        );
        final e = MysqlEngine(
          client,
          redial: () async => (await _dial(port))!,
          credentials: (user: 'root', password: 'mysecret', database: ''),
        );
        addTearDown(e.close);
        await e.run(
          'DROP DATABASE IF EXISTS dbsql; CREATE DATABASE dbsql; '
          'CREATE TABLE dbsql.people (id bigint PRIMARY KEY AUTO_INCREMENT, '
          'name varchar(30), legacy text, KEY idx_name (name)); '
          "INSERT INTO dbsql.people (name, legacy) VALUES ('ann','x'),('bob','y')",
        );
        addTearDown(() => e.run('DROP DATABASE IF EXISTS dbsql'));
        await _structure(e, 'dbsql', d);
        // The id column kept AUTO_INCREMENT through nothing touching it, and a
        // type change of it keeps it too.
        var info = await _people(e, 'dbsql');
        final keep = await applyDdl(
          e,
          buildDdl(d, info, [ChangeType('id', 'bigint')]),
        );
        expect(keep.ok, isTrue, reason: keep.message);
        await e.run("INSERT INTO dbsql.people (title) VALUES ('cy')");
        info = await _people(e, 'dbsql');
        await _failure(e, 'dbsql', d);
      },
    );
  }

  test('SQLite: add, rename, drop in place; a type change is a rebuild that '
      'keeps rows and indexes', () async {
    final probe = await Process.run('which', ['sqlite3']);
    if (probe.exitCode != 0) return markTestSkipped('no sqlite3');
    final dir = await Directory.systemTemp.createTemp('dbsql-');
    addTearDown(() => dir.delete(recursive: true));
    final e = await SqliteEngine.connect(
      _localExec,
      '${dir.path}/t.db',
      readOnly: false,
      create: true,
    );
    addTearDown(e.close);
    await e.run(
      'CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT, legacy TEXT); '
      "INSERT INTO people VALUES (1,'ann','x'),(2,'bob','y'); "
      'CREATE INDEX idx_name ON people (name); '
      'CREATE INDEX idx_legacy ON people (legacy)',
    );
    final info = await _people(e, 'main');
    final plan = buildDdl(SqlDialect.sqlite, info, [
      ChangeType('legacy', 'integer'),
    ]);
    expect(plan.rebuild, isTrue);
    final out = await applyDdl(e, plan);
    expect(out.ok, isTrue, reason: out.message);
    final after = await _people(e, 'main');
    expect(
      after.columns.firstWhere((c) => c.name == 'legacy').type.toLowerCase(),
      'integer',
    );
    expect({
      for (final i in after.indexes) i.name,
    }, containsAll(['idx_name', 'idx_legacy']));
    final rows = (await e.run('SELECT id, name FROM people ORDER BY id'))
        .single
        .rows;
    expect(rows, [
      ['1', 'ann'],
      ['2', 'bob'],
    ]);

    // The rest in place, then a failure that leaves nothing.
    await _structure2(e);
    await _failure(e, 'main', SqlDialect.sqlite);
  });
}

Future<void> _structure2(SqlEngine e) async {
  final d = SqlDialect.sqlite;
  var info = await _people(e, 'main');
  final out = await applyDdl(
    e,
    buildDdl(d, info, [
      RenameColumn('name', 'title'),
      AddColumn('paid_at', 'integer'),
      DropIndex('idx_legacy'),
      DropColumn('legacy'),
    ]),
  );
  expect(out.ok, isTrue, reason: out.message);
  info = await _people(e, 'main');
  expect(_names(info), ['id', 'title', 'paid_at']);
}
