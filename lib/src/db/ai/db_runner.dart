/// Running what an agent asked (#548): which statements need the user, and
/// what goes back, masked and cut down.
library;

import 'dart:convert';

import '../db_session.dart';
import '../redis.dart' show redisArgs;
import '../safety/safety_gate.dart';
import '../sql_engine.dart' hide SqlDialect;
// The classifier has a dialect of its own under the same name.
import '../sql_engine.dart' as engines show SqlDialect;
import '../sqlite.dart';
import '../wire.dart' show DbException;
import 'db_identity.dart';
import 'db_result.dart';

/// Rows Claude gets at most.
const dbMaxRows = 200;

/// A string longer than this is cut.
const dbMaxString = 2000;

/// Schema answers list at most this many names.
const dbMaxNames = 500;

SqlDialect _dialect(DbKind kind) => switch (kind) {
  DbKind.mysql || DbKind.mariadb => SqlDialect.mysql,
  DbKind.sqlite => SqlDialect.sqlite,
  _ => SqlDialect.postgres,
};

PlannedCommand dbPlanned(DbConnection db, String statement) =>
    switch (db.kind) {
      DbKind.mongo => PlannedCommand.mongo(statement),
      DbKind.redis => PlannedCommand.redis(statement),
      final kind => PlannedCommand.sql(statement, dialect: _dialect(kind)),
    };

/// Spaces, comments and opening parentheses before a statement's first word.
final _lead = RegExp(r'^(\s+|--[^\n]*(\n|$)|/\*.*?\*/|\()+', dotAll: true);

final _changes = RegExp(
  r'^(?:UPDATE|DELETE\s+FROM)\s+(?:ONLY\s+)?([^\s;]+)',
  caseSensitive: false,
);

final _planRows = RegExp(r'rows=(\d+)');

final _reading = RegExp(
  r'^(SELECT|VALUES|TABLE|WITH|SHOW|DESCRIBE|DESC|EXPLAIN|HELP|PRAGMA)\b',
  caseSensitive: false,
);

/// The app's own judgement of an agent's [statement]: the database pages'
/// classifier, and stricter in one place. That one counts BEGIN, COMMIT or SET
/// as reading, and any of them would walk a read out of its read-only
/// transaction, so here only a statement that asks for rows is a read.
CommandClass classifyForAgent(DbConnection db, String statement) {
  final verdict = classifyCommand(dbPlanned(db, statement));
  if (verdict.risk.isWrite ||
      db.kind == DbKind.mongo ||
      db.kind == DbKind.redis) {
    return verdict;
  }
  // MySQL runs what /*! … */ holds.
  final plain =
      !statement.contains('/*!') &&
      splitSqlStatements(statement).every((s) {
        final rest = s.replaceFirst(_lead, '');
        return rest.isEmpty || _reading.hasMatch(rest);
      });
  return plain
      ? verdict
      : const CommandClass(CommandRisk.data, unclassified: true);
}

/// Which names are hidden: any that holds one of the patterns, whatever the
/// case. Hiding too much is the safe side.
class DbMask {
  DbMask(Iterable<String> patterns)
    : _patterns = [
        for (final p in patterns)
          if (p.trim().isNotEmpty) p.trim().toLowerCase(),
      ];

  final List<String> _patterns;

  /// The names that were hidden.
  final found = <String>{};

  bool hides(String name) {
    final lower = name.toLowerCase();
    final hit = _patterns.any(lower.contains);
    if (hit) found.add(name);
    return hit;
  }

  /// [value] with what is under a hidden name replaced, and long strings cut.
  Object? apply(Object? value) => switch (value) {
    final Map map => {
      for (final e in map.entries)
        '${e.key}': e.value != null && hides('${e.key}')
            ? maskedValue
            : apply(e.value),
    },
    final List list => [for (final v in list) apply(v)],
    final String s => cut(s),
    _ => value,
  };

  /// Every string in [value] hidden.
  static Object? all(Object? value) => switch (value) {
    final Map map => {for (final e in map.entries) '${e.key}': all(e.value)},
    final List list => [for (final v in list) all(v)],
    final String _ => maskedValue,
    _ => value,
  };

  static String cut(String s) =>
      s.length > dbMaxString ? '${s.substring(0, dbMaxString)}…' : s;
}

/// Runs an agent's statements on connections of its own: the saved tunnel and
/// sign-in, and never a query tab's session, so a read's read-only transaction
/// cannot end one the user has open.
class DbRunner {
  DbRunner(this._session);

  /// The connected session for a database.
  final Future<DbSession> Function(DbConnection db) _session;

  Future<void> _tail = Future.value();
  SqlEngine? _running;

  /// Stops the statement running now, where the engine can.
  Future<void> cancel() async {
    final engine = _running;
    if (engine != null && engine.canCancel) await engine.cancel();
  }

  /// About how many rows a PostgreSQL UPDATE or DELETE would change, by its
  /// plan, which runs nothing: `About 1,204 rows in orders`. Blank for
  /// anything else, or when the server will not say.
  Future<String> impact(DbConnection db, String statement) => _one(() async {
    if (db.kind != DbKind.postgres) return '';
    final all = splitSqlStatements(statement);
    final table = all.length == 1
        ? _changes.firstMatch(all.single.replaceFirst(_lead, ''))?.group(1)
        : null;
    if (table == null) return '';
    try {
      final plan = await (await _session(db)).sql!.explain(all.single);
      // The first line is the write itself; the one under it, what it reads.
      final rows = _planRows.allMatches(plan).skip(1).firstOrNull?.group(1);
      if (rows == null) return '';
      final n = int.parse(rows);
      return 'About ${thousands(n)} row${n == 1 ? '' : 's'} in $table';
    } catch (_) {
      return '';
    }
  });

  /// One at a time: a session has one transaction and one read-only switch.
  Future<T> _one<T>(Future<T> Function() job) {
    final done = _tail.then((_) => job());
    _tail = done.then<void>((_) {}, onError: (_) {});
    return done;
  }

  /// [statement] run, as a read or as the write the user allowed. A read runs
  /// read-only where the engine can. Throws what the database says.
  Future<DbAiResult> run(
    DbConnection db,
    String statement, {
    required bool write,
    required String name,
    Iterable<String> mask = const [],
    String connection = '',
    String ranOn = '',
    int maxRows = dbMaxRows,
  }) => _one(() async {
    final rows = maxRows.clamp(1, dbMaxRows);
    final hide = DbMask([...db.maskedColumns, ...mask]);
    final watch = Stopwatch()..start();
    final session = await _session(db);
    DbAiResult result({
      List<(String, String)>? columns,
      List<List<Object?>> cells = const [],
      List<Object?>? docs,
      Object? value,
      int rowCount = 0,
      int affected = 0,
      bool truncated = false,
    }) => DbAiResult(
      connection: connection,
      name: name,
      engine: engineName(db.kind),
      env: db.safety.env,
      statement: statement,
      write: write,
      columns: columns,
      rows: cells,
      docs: docs,
      value: value,
      rowCount: rowCount,
      affected: affected,
      truncated: truncated,
      masked: [...hide.found],
      ms: watch.elapsedMilliseconds,
      ranOn: ranOn,
    );

    if (db.kind == DbKind.mongo) {
      final reply = await session.run(statement);
      var docs = [for (final d in reply.details ?? const []) jsonDecode(d)];
      if (write) {
        final first = docs.firstOrNull;
        final n = first is Map ? first['nModified'] ?? first['n'] : null;
        return result(affected: n is int ? n : 0);
      }
      final truncated =
          docs.length > rows || reply.note.contains('more on the server');
      final count = docs.length;
      docs = docs.take(rows).toList();
      return result(
        docs: hide.apply(docs) as List<Object?>,
        rowCount: count,
        truncated: truncated,
      );
    }

    if (db.kind == DbKind.redis) {
      final replies = <Object?>[];
      var short = false;
      for (final line in const LineSplitter().convert(statement)) {
        final args = redisArgs(line);
        if (args.isEmpty) continue;
        final (reply, cut) = _short(
          args,
          await session.redis!.client.command(args),
          rows,
        );
        short = short || cut;
        replies.add(_redisMasked(args, reply, hide));
      }
      final value = replies.length == 1 ? replies.single : replies;
      return result(
        value: value,
        affected: write && value is int ? value : 0,
        truncated: short,
      );
    }

    final engine = session.sql!;
    _running = engine;
    if (engine is SqliteEngine) engine.readOnly = !write;
    final sqlite = engine.dialect == engines.SqlDialect.sqlite;
    final begin = write || sqlite
        ? null
        : engine.dialect == engines.SqlDialect.mysql
        ? 'START TRANSACTION READ ONLY'
        : 'BEGIN READ ONLY';
    final List<SqlResultSet> sets;
    try {
      sets = await engine.run(
        begin == null ? statement : '$begin;\n$statement',
        maxRows: rows,
      );
      // A server with autocommit off would keep the write to itself.
      if (write && !sqlite) await engine.run('COMMIT');
    } finally {
      _running = null;
      // No transaction outlives the call, whether it failed or not.
      if (!sqlite) {
        await engine.run('ROLLBACK').then<void>((_) {}, onError: (_) {});
      }
    }
    // A write that returns rows says how many in its tag: `UPDATE 3`.
    final changed = sets.fold(
      0,
      (sum, s) =>
          sum +
          (s.affected ?? int.tryParse(s.note.split(' ').last) ?? s.rows.length),
    );
    final shown = sets.lastWhere(
      (s) => s.columns.isNotEmpty,
      orElse: () => const SqlResultSet(),
    );
    final origins = engine is SqlOrigins
        ? await (engine as SqlOrigins).originNames(shown)
        : shown.columnOrigins;
    final hidden = [
      for (final (i, column) in shown.columns.indexed)
        // Both are asked, so both are reported.
        [
          hide.hides(column),
          i < origins.length && origins[i].isNotEmpty && hide.hides(origins[i]),
        ].contains(true),
    ];
    final cells = [
      for (final row in shown.rows.take(rows))
        <Object?>[
          for (final (i, v) in row.indexed)
            v == null
                ? null
                : i < hidden.length && hidden[i]
                ? maskedValue
                : DbMask.cut(v),
        ],
    ];
    // PostgreSQL's tag says how many there were: `SELECT 4812`.
    final said = shown.note.startsWith('SELECT ')
        ? int.tryParse(shown.note.substring(7)) ?? 0
        : 0;
    final total = said > cells.length ? said : cells.length;
    return result(
      columns: [
        for (final (i, column) in shown.columns.indexed)
          (column, i < shown.columnTypes.length ? shown.columnTypes[i] : ''),
      ],
      cells: cells,
      rowCount: total,
      affected: write ? changed : 0,
      truncated: shown.truncated || total > cells.length,
    );
  });

  /// [reply] with no list longer than [rows] (or as many pairs), and whether
  /// anything was dropped. A SCAN's cursor and batch are both kept.
  static (Object?, bool) _short(List<String> args, Object? reply, int rows) {
    final command = args.first.toUpperCase();
    // Pairs come flat, two entries a row.
    final paired =
        const {'HGETALL', 'HSCAN', 'ZSCAN'}.contains(command) ||
        args.any((a) => a.toUpperCase() == 'WITHSCORES');
    final limit = paired ? rows * 2 : rows;
    var cut = false;
    Object? short(Object? value, {bool keep = false}) {
      if (value is! List) return value;
      if (!keep && value.length > limit) cut = true;
      return [for (final v in keep ? value : value.take(limit)) short(v)];
    }

    final shorter = short(reply, keep: command.endsWith('SCAN'));
    return (shorter, cut);
  }

  /// A Redis reply with what its command names as hidden taken out.
  static Object? _redisMasked(List<String> args, Object? capped, DbMask hide) {
    final command = args.first.toUpperCase();
    Map<String, Object?> pairs(List list) => {
      for (var i = 0; i + 1 < list.length; i += 2) '${list[i]}': list[i + 1],
    };
    if (capped is List) {
      if (command == 'HGETALL') return hide.apply(pairs(capped));
      if (command == 'HSCAN' && capped.length == 2 && capped[1] is List) {
        return [capped[0], hide.apply(pairs(capped[1] as List))];
      }
      if (command == 'HMGET') {
        return hide.apply({
          for (var i = 2; i < args.length && i - 2 < capped.length; i++)
            args[i]: capped[i - 2],
        });
      }
      if (command == 'MGET') {
        return hide.apply({
          for (var i = 1; i < args.length && i - 1 < capped.length; i++)
            args[i]: capped[i - 1],
        });
      }
      // A stream's entries are field and value in turn.
      if (command.startsWith('XR')) {
        Object? entry(Object? v) => v is List
            ? v.every((x) => x is String) && v.length.isEven
                  ? hide.apply(pairs(v))
                  : [for (final x in v) entry(x)]
            : v;
        return entry(capped);
      }
    }
    // HVALS names no field, so there is no telling which value is which.
    if (command == 'HVALS') {
      hide.found.add('hash values');
      return DbMask.all(capped);
    }
    // The key or field asked for names what comes back.
    if (args.skip(1).any(hide.hides)) return DbMask.all(capped);
    return hide.apply(capped);
  }

  /// The tables, collections or keys, or one table's columns. No rows are
  /// read.
  Future<DbAiResult> schema(
    DbConnection db, {
    required String name,
    String? table,
    String connection = '',
    String ranOn = '',
  }) => _one(() async {
    final watch = Stopwatch()..start();
    final session = await _session(db);
    final groups = await session.objects('');
    final wanted = table?.trim() ?? '';
    final all = [
      for (final MapEntry(key: group, value: objects) in groups.entries)
        for (final o in objects)
          (
            group: group,
            name: o.name,
            full: group.isEmpty ? o.name : '$group.${o.name}',
          ),
    ];
    final Object answer;
    if (wanted.isEmpty) {
      answer = {
        'names': [for (final o in all.take(dbMaxNames)) o.full],
        if (all.length > dbMaxNames) 'more': all.length - dbMaxNames,
      };
    } else {
      final found = all
          .where((o) => o.full == wanted || o.name == wanted)
          .firstOrNull;
      if (found == null) {
        throw DbException('There is no table or collection called $wanted.');
      }
      final engine = session.sql;
      if (engine == null) {
        answer = {'name': found.full};
      } else {
        final info = await engine.describe(found.group, found.name);
        answer = {
          'table': found.full,
          'columns': [
            for (final c in info.columns)
              {
                'name': c.name,
                'type': c.type,
                'nullable': c.nullable,
                if (c.primaryKey) 'primary_key': true,
              },
          ],
          'foreign_keys': [
            for (final k in info.foreignKeys)
              {
                'columns': k.columns,
                'references': '${k.refSchema}.${k.refTable}',
              },
          ],
        };
      }
    }
    return DbAiResult(
      connection: connection,
      name: name,
      engine: engineName(db.kind),
      env: db.safety.env,
      statement: wanted.isEmpty ? 'schema' : 'schema $wanted',
      schema: answer,
      ms: watch.elapsedMilliseconds,
      ranOn: ranOn,
    );
  });
}
