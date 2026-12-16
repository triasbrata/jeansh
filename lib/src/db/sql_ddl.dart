/// Changes to a table's structure and the exact DDL each engine runs for
/// them: add, drop, rename a column, change its type, add or drop an index.
/// Pure text in and out over [SqlDialect], so what the preview shows is what
/// is sent, proved without a database.
library;

import 'sql_browse.dart' show checkSqlFragment;
import 'sql_engine.dart';
import 'wire.dart' show DbException;

/// One change to a table, waiting to be applied.
sealed class DdlChange {
  const DdlChange();
}

class AddColumn extends DdlChange {
  const AddColumn(
    this.name,
    this.type, {
    this.nullable = true,
    this.defaultValue = '',
  });

  final String name;
  final String type;
  final bool nullable;

  /// As typed: blank for none; a number, `NULL`, `TRUE`, `FALSE`, a
  /// function call or a quoted string goes in as it is, any other text as
  /// a string literal.
  final String defaultValue;
}

class DropColumn extends DdlChange {
  const DropColumn(this.name);
  final String name;
}

class RenameColumn extends DdlChange {
  const RenameColumn(this.from, this.to);
  final String from;
  final String to;
}

class ChangeType extends DdlChange {
  const ChangeType(this.column, this.type);
  final String column;
  final String type;
}

class AddIndex extends DdlChange {
  const AddIndex(this.name, this.columns, {this.unique = false});
  final String name;
  final List<String> columns;
  final bool unique;
}

class DropIndex extends DdlChange {
  const DropIndex(this.name);
  final String name;
}

/// One line for a pending change, as the list of them reads.
String ddlLabel(DdlChange c) => switch (c) {
  AddColumn() =>
    'Add column ${c.name} ${c.type}${c.nullable ? '' : ' not null'}'
        '${c.defaultValue.trim().isEmpty ? '' : ' default ${c.defaultValue.trim()}'}',
  DropColumn() => 'Drop column ${c.name}',
  RenameColumn() => 'Rename column ${c.from} → ${c.to}',
  ChangeType() => 'Change ${c.column} to ${c.type}',
  AddIndex() =>
    'Add ${c.unique ? 'unique ' : ''}index ${c.name} on (${c.columns.join(', ')})',
  DropIndex() => 'Drop index ${c.name}',
};

/// What a list of changes comes to for one engine.
class DdlPlan {
  const DdlPlan({
    required this.statements,
    required this.dialect,
    this.rebuild = false,
    this.notes = const [],
  });

  /// What is sent, in order, each ending in `;`.
  final List<String> statements;
  final SqlDialect dialect;

  /// Whether the table is copied into a new one (SQLite, where a column's
  /// type cannot change in place).
  final bool rebuild;

  /// What the user is told beside the SQL.
  final List<String> notes;

  /// Whether a failure partway leaves the earlier statements made: MySQL
  /// and MariaDB commit at each DDL statement.
  bool get partial => !dialect.transactionalDdl && statements.length > 1;

  /// The SQL as the preview shows it: one statement a line, a rebuild led
  /// by a comment that says so.
  String get preview => [
    if (rebuild) '-- SQLite: the table is rebuilt (copy, drop, rename)',
    ...statements,
  ].join('\n');
}

/// A column as it stands while the changes are applied one by one: the
/// column, and the name it had when read (null for one added since).
class _Col {
  _Col(this.info, this.origin);
  SqlColumnInfo info;
  final String? origin;
}

SqlColumnInfo _renamed(SqlColumnInfo c, String name) => SqlColumnInfo(
  name: name,
  type: c.type,
  nullable: c.nullable,
  defaultValue: c.defaultValue,
  primaryKey: c.primaryKey,
  extra: c.extra,
);

SqlColumnInfo _retyped(SqlColumnInfo c, String type) => SqlColumnInfo(
  name: c.name,
  type: type,
  nullable: c.nullable,
  defaultValue: c.defaultValue,
  primaryKey: c.primaryKey,
  extra: c.extra,
);

/// [text] as a default clause: a number, `NULL`, `TRUE`, `FALSE`, a function
/// call, a keyword such as `CURRENT_TIMESTAMP` or a quoted string stands as
/// written; anything else is a string.
String ddlDefault(SqlDialect d, String text) {
  final t = text.trim();
  if (RegExp(r'^-?\d+(\.\d+)?$').hasMatch(t) ||
      RegExp(r'^(NULL|TRUE|FALSE)$', caseSensitive: false).hasMatch(t) ||
      RegExp(r'^CURRENT_\w+(\(\d*\))?$', caseSensitive: false).hasMatch(t) ||
      RegExp(r'^\w+\(.*\)$').hasMatch(t)) {
    checkSqlFragment(d, t, 'Default');
    return t;
  }
  if (t.length >= 2 && t.startsWith("'") && t.endsWith("'")) {
    checkSqlFragment(d, t, 'Default');
    return t;
  }
  return d.literal(t);
}

String _name(String what, String value) {
  final v = value.trim();
  if (v.isEmpty) throw DbException('$what needs a name.');
  if (v.contains('\u0000')) {
    throw DbException('$what cannot hold a NUL character.');
  }
  return v;
}

String _type(SqlDialect d, String value) {
  final v = value.trim();
  if (v.isEmpty) throw const DbException('A column needs a type.');
  checkSqlFragment(d, v, 'Type');
  return v;
}

/// The statements that make [changes] to [info]'s table, for [d].
/// Throws a [DbException] naming a change that makes no sense (a column
/// that is not there, a name taken, a type with a `;` in it).
DdlPlan buildDdl(SqlDialect d, SqlTableInfo info, List<DdlChange> changes) {
  final table = d.qualified(info.schema, info.name);
  String q(String n) => d.quote(n);
  // SQLite names the schema on the index, never on the table it is on.
  String createIndex(String name, bool unique, List<String> columns) =>
      'CREATE ${unique ? 'UNIQUE ' : ''}INDEX '
      '${d == SqlDialect.sqlite ? d.qualified(info.schema, name) : q(name)} '
      'ON ${d == SqlDialect.sqlite ? q(info.name) : table} '
      '(${columns.map(q).join(', ')});';
  final cols = [for (final c in info.columns) _Col(c, c.name)];
  var indexes = [...info.indexes];
  final added = <SqlIndexInfo>[];
  final statements = <String>[];
  final notes = <String>[];
  var rebuild = false;

  _Col find(String name) {
    final hit = cols.where((c) => c.info.name == name).firstOrNull;
    if (hit == null) throw DbException('There is no column "$name".');
    return hit;
  }

  String definition(SqlColumnInfo c, {bool mysqlExtras = false}) {
    final buf = StringBuffer('${q(c.name)} ${c.type}');
    buf.write(c.nullable ? ' NULL' : ' NOT NULL');
    if (c.defaultValue != null) buf.write(' DEFAULT ${c.defaultValue}');
    if (mysqlExtras && c.extra.toUpperCase().contains('AUTO_INCREMENT')) {
      buf.write(' AUTO_INCREMENT');
    }
    return buf.toString();
  }

  for (final change in changes) {
    switch (change) {
      case AddColumn():
        final name = _name('A column', change.name);
        if (cols.any((c) => c.info.name == name)) {
          throw DbException('There is already a column "$name".');
        }
        final type = _type(d, change.type);
        final fallback = change.defaultValue.trim().isEmpty
            ? null
            : ddlDefault(d, change.defaultValue);
        final col = SqlColumnInfo(
          name: name,
          type: type,
          nullable: change.nullable,
          defaultValue: fallback,
        );
        cols.add(_Col(col, null));
        statements.add('ALTER TABLE $table ADD COLUMN ${definition(col)};');
      case DropColumn():
        final c = find(change.name);
        if (cols.length == 1) {
          throw const DbException('A table keeps at least one column.');
        }
        cols.remove(c);
        indexes = [
          for (final i in indexes)
            if (!i.columns.contains(change.name)) i,
        ];
        statements.add('ALTER TABLE $table DROP COLUMN ${q(change.name)};');
      case RenameColumn():
        final c = find(change.from);
        final to = _name('A column', change.to);
        if (to != change.from && cols.any((x) => x.info.name == to)) {
          throw DbException('There is already a column "$to".');
        }
        if (to == change.from) {
          throw const DbException('The new name is the old one.');
        }
        c.info = _renamed(c.info, to);
        indexes = [
          for (final i in indexes)
            SqlIndexInfo(
              name: i.name,
              columns: [for (final x in i.columns) x == change.from ? to : x],
              unique: i.unique,
              primary: i.primary,
              method: i.method,
            ),
        ];
        statements.add(
          'ALTER TABLE $table RENAME COLUMN ${q(change.from)} TO ${q(to)};',
        );
      case ChangeType():
        final c = find(change.column);
        final type = _type(d, change.type);
        c.info = _retyped(c.info, type);
        switch (d) {
          case SqlDialect.postgres:
            statements.add(
              'ALTER TABLE $table ALTER COLUMN ${q(change.column)} '
              'TYPE $type USING ${q(change.column)}::$type;',
            );
          case SqlDialect.mysql || SqlDialect.mariadb:
            statements.add(
              'ALTER TABLE $table MODIFY COLUMN '
              '${definition(c.info, mysqlExtras: true)};',
            );
          case SqlDialect.sqlite:
            rebuild = true;
        }
      case AddIndex():
        final name = _name('An index', change.name);
        if (change.columns.isEmpty) {
          throw const DbException('An index needs a column.');
        }
        for (final x in change.columns) {
          find(x);
        }
        if (indexes.any((i) => i.name == name) ||
            added.any((i) => i.name == name)) {
          throw DbException('There is already an index "$name".');
        }
        final index = SqlIndexInfo(
          name: name,
          columns: change.columns,
          unique: change.unique,
        );
        added.add(index);
        statements.add(createIndex(name, change.unique, change.columns));
      case DropIndex():
        final hit = [
          ...indexes,
          ...added,
        ].where((i) => i.name == change.name).firstOrNull;
        if (hit == null) {
          throw DbException('There is no index "${change.name}".');
        }
        if (hit.primary) {
          throw const DbException(
            'The primary key is not dropped here: it names the rows.',
          );
        }
        indexes = [
          for (final i in indexes)
            if (i.name != change.name) i,
        ];
        added.removeWhere((i) => i.name == change.name);
        statements.add(switch (d) {
          SqlDialect.postgres =>
            'DROP INDEX ${d.qualified(info.schema, change.name)};',
          SqlDialect.mysql ||
          SqlDialect.mariadb => 'DROP INDEX ${q(change.name)} ON $table;',
          SqlDialect.sqlite => 'DROP INDEX ${q(change.name)};',
        });
    }
  }

  if (rebuild) {
    // SQLite changes a type only by making the table again: one rebuild
    // stands for every change in the list.
    final temp = '${info.name}__rebuild';
    final tempName = d.qualified(info.schema, temp);
    final keyed = [
      for (final c in cols)
        if (c.info.primaryKey) c.info.name,
    ];
    final lines = [
      for (final c in cols) definition(c.info),
      if (keyed.isNotEmpty) 'PRIMARY KEY (${keyed.map(q).join(', ')})',
      for (final f in info.foreignKeys)
        if (f.columns.every((x) => cols.any((c) => c.origin == x)) &&
            f.refTable.isNotEmpty)
          'FOREIGN KEY (${[for (final x in f.columns) q(cols.firstWhere((c) => c.origin == x).info.name)].join(', ')}) REFERENCES ${d.qualified(f.refSchema, f.refTable)} '
              '(${f.refColumns.map(q).join(', ')})'
              '${f.onDelete.isEmpty || f.onDelete == 'NO ACTION' ? '' : ' ON DELETE ${f.onDelete}'}'
              '${f.onUpdate.isEmpty || f.onUpdate == 'NO ACTION' ? '' : ' ON UPDATE ${f.onUpdate}'}',
    ];
    final carried = [
      for (final c in cols)
        if (c.origin != null) c,
    ];
    statements
      ..clear()
      ..addAll([
        'CREATE TABLE $tempName (${lines.join(', ')});',
        'INSERT INTO $tempName '
            '(${carried.map((c) => q(c.info.name)).join(', ')}) '
            'SELECT ${carried.map((c) => q(c.origin!)).join(', ')} '
            'FROM $table;',
        'DROP TABLE $table;',
        'ALTER TABLE $tempName RENAME TO ${q(info.name)};',
        for (final i in [
          ...indexes.where(
            (i) => !i.primary && !i.name.startsWith('sqlite_autoindex'),
          ),
          ...added.where((i) => !indexes.any((x) => x.name == i.name)),
        ])
          createIndex(i.name, i.unique, i.columns),
      ]);
    notes.add(
      'SQLite cannot change a column type in place, so the table is '
      'rebuilt: its rows are copied into a new table, the old one is '
      'dropped and the new one renamed. AUTOINCREMENT, CHECK constraints, '
      'triggers and views on it are not carried over.',
    );
  }
  if (!d.transactionalDdl) {
    notes.add(
      '${d.label}: DDL cannot be rolled back. Each statement is permanent '
      'at once; if one fails, the ones before it stay.',
    );
  }
  return DdlPlan(
    statements: statements,
    dialect: d,
    rebuild: rebuild,
    notes: notes,
  );
}

/// How an attempt to apply a plan went.
class DdlOutcome {
  const DdlOutcome({
    required this.applied,
    required this.total,
    this.error,
    this.rolledBack = false,
  });

  /// Statements made before it stopped.
  final int applied;
  final int total;
  final String? error;

  /// Whether the failure left nothing made: the engine undid it.
  final bool rolledBack;

  bool get ok => error == null;

  /// What the user reads.
  String get message {
    if (ok) return 'Applied $total statement${total == 1 ? '' : 's'}.';
    if (rolledBack) {
      return 'Nothing was changed: the statements were rolled back.\n$error';
    }
    if (applied == 0) {
      return 'Nothing was changed: statement 1 failed.\n$error';
    }
    return '$applied of $total statements were made before statement '
        '${applied + 1} failed. They stay.\n$error';
  }
}

/// Applies [plan] to [engine]: one transaction where the engine's DDL rolls
/// back (PostgreSQL, SQLite), one statement at a time where it cannot
/// (MySQL, MariaDB), so that a failure says exactly how far it got.
Future<DdlOutcome> applyDdl(SqlEngine engine, DdlPlan plan) async {
  final n = plan.statements.length;
  if (plan.dialect.transactionalDdl) {
    try {
      await engine.runInTransaction(plan.statements);
      return DdlOutcome(applied: n, total: n);
    } on Object catch (error) {
      return DdlOutcome(
        applied: 0,
        total: n,
        error: '$error',
        rolledBack: true,
      );
    }
  }
  var done = 0;
  for (final s in plan.statements) {
    try {
      await engine.run(s);
    } on Object catch (error) {
      return DdlOutcome(applied: done, total: n, error: '$error');
    }
    done++;
  }
  return DdlOutcome(applied: n, total: n);
}
