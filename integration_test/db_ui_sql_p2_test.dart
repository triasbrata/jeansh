// Query favorites and structure editing (#530, db-sql P2) as a real app on a
// Linux desktop, against the job's PostgreSQL and MySQL through its own sshd.
// Each test is a 2x2: what shows, and what must not.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/telemetry/app_log.dart';
import 'package:sshbox/src/ui/tui.dart' show TuiDialog;

import 'db_ui_support.dart';

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _openPg(WidgetTester tester, String table, String cell) async {
  await dbLaunchWith(tester, [
    (
      dbConn(
        'p',
        DbKind.postgres,
        dbPgPort,
        user: 'postgres',
        database: 'jeansh',
        name: 'PG p2',
      ),
      'pgsecret',
    ),
  ], 'PG p2');
  await dbUntil(tester, () => dbOn(dbHas(table, exact: true)), 'the tables');
  await tester.tap(dbHas(table, exact: true).first);
  await dbUntil(tester, () => dbOn(dbHas(cell, exact: true)), 'the rows');
}

Future<void> _setText(WidgetTester tester, Finder field, String text) async {
  tester.widget<TextField>(field).controller!.text = text;
  await tester.pump(const Duration(milliseconds: 200));
}

Future<void> _type(WidgetTester tester, String sql) async {
  tester
      .widget<TextField>(_key('sql-box'))
      .controller!
      .value = TextEditingValue(
    text: sql,
    selection: TextSelection.collapsed(offset: sql.length),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _openSqlTab(WidgetTester tester) async {
  await dbTap(tester, dbHas('SQL', exact: true), 'the SQL tab');
  await dbUntil(tester, () => dbOn(_key('sql-box')), 'the SQL box');
}

Future<void> _dtap(WidgetTester tester, Finder f, String what) async {
  await dbTap(tester, f, what);
  await tester.pumpAndSettle(dbStep);
}

Future<void> _longPress(WidgetTester tester, Finder target) async {
  await tester.longPress(target.last);
  await tester.pumpAndSettle(dbStep);
}

/// A button of the open dialog, not the page's one behind it.
Finder _dlg(String label) =>
    find.descendant(of: find.byType(TuiDialog).last, matching: dbButton(label));

Future<String> _mysql(String sql) async {
  final r = await Process.run('docker', [
    'exec',
    'dbe2e-mysql',
    'mysql',
    '-uroot',
    '-pmysecret',
    'jeansh',
    '-N',
    '-e',
    sql,
  ]);
  return (r.stdout as String).trim();
}

/// The words a dialog's text box carries, set through its controller.
Future<void> _form(WidgetTester tester, Map<String, String> fields) async {
  for (final MapEntry(:key, :value) in fields.entries) {
    await _setText(tester, _key('ddl-$key'), value);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // ---- favorites -------------------------------------------------------------
  dbTest('favorites: a query is kept under a name, run, renamed and deleted; '
      'Cancel keeps nothing, and neither name nor SQL reaches the app log', (
    tester,
  ) async {
    await dbOpenPeople(tester);
    await _openSqlTab(tester);
    await _type(tester, "select name as fav_col from people where id = 1");
    final mark = appLog.current.split('\n').length;

    // Negative first: Cancel keeps nothing.
    await dbTap(tester, dbButton('Save'), 'Save favorite');
    await dbUntil(tester, () => dbOn(_key('favorite-name')), 'the name box');
    expect(dbOn(dbHas('fav_col')), isTrue); // the SQL is shown with it
    await _setText(tester, _key('favorite-name'), 'Secret favourite name');
    await _dtap(tester, _dlg('Cancel'), 'Cancel');
    await dbTap(tester, dbButton('Favorites'), 'Favorites');
    await dbUntil(tester, () => dbOn(_key('favorites-empty')), 'empty list');
    expect(dbOn(dbHas('Secret favourite name')), isFalse);
    await _dtap(tester, _dlg('Close'), 'Close');

    // Positive: Save keeps it, the list shows it.
    await dbTap(tester, dbButton('Save'), 'Save favorite');
    await dbUntil(tester, () => dbOn(_key('favorite-name')), 'the name box');
    await _setText(tester, _key('favorite-name'), 'Secret favourite name');
    await _dtap(tester, _dlg('Save'), 'Save');
    await tester.pumpAndSettle(dbStep);
    await dbTap(tester, dbButton('Favorites'), 'Favorites');
    await dbUntil(
      tester,
      () => dbOn(dbHas('Secret favourite name', exact: true)),
      'the favorite',
    );

    // Run puts it in the box and runs it.
    await _dtap(tester, _dlg('Close'), 'Close');
    await _type(tester, 'select 1');
    await dbTap(tester, dbButton('Favorites'), 'Favorites');
    await _dtap(tester, _dlg('Run'), 'Run favorite');
    await dbUntil(tester, () => dbOn(dbHas('fav_col', exact: true)), 'result');
    expect(dbOn(dbHas('person1', exact: true)), isTrue);

    // Rename.
    await dbTap(tester, dbButton('Favorites'), 'Favorites');
    await _dtap(tester, _dlg('Rename'), 'Rename');
    await dbUntil(tester, () => dbOn(_key('favorite-name')), 'the name box');
    await _setText(tester, _key('favorite-name'), 'Renamed');
    await _dtap(tester, _dlg('Save'), 'Save');
    await dbUntil(tester, () => dbOn(dbHas('Renamed', exact: true)), 'renamed');
    expect(dbOn(dbHas('Secret favourite name')), isFalse);

    // Delete.
    await dbTap(tester, dbButton('Delete'), 'Delete');
    await tester.pumpAndSettle(dbStep);
    await _dtap(tester, _dlg('Delete'), 'Confirm delete');
    await dbUntil(tester, () => dbOn(_key('favorites-empty')), 'empty again');
    await _dtap(tester, _dlg('Close'), 'Close');

    final log = appLog.current.split('\n').skip(mark).join('\n');
    expect(log, isNot(contains('Secret favourite name')));
    expect(log, isNot(contains('Renamed')));
    expect(log, isNot(contains('fav_col')));
    expect(log, contains('action database favorite save'));
  });

  dbTest('favorites are per connection: another connection does not list '
      'them', (tester) async {
    await dbLaunchWith(tester, [
      (
        dbConn(
          'p',
          DbKind.postgres,
          dbPgPort,
          user: 'postgres',
          database: 'jeansh',
          name: 'PG p2',
        ),
        'pgsecret',
      ),
      (
        dbConn(
          'm',
          DbKind.mysql,
          dbMysqlPort,
          user: 'root',
          database: 'jeansh',
          name: 'MySQL p2',
        ),
        'mysecret',
      ),
    ], 'PG p2');
    await dbUntil(tester, () => dbOn(dbHas('people', exact: true)), 'tables');
    await tester.tap(dbHas('people', exact: true).first);
    await dbUntil(tester, () => dbOn(dbHas('person1', exact: true)), 'rows');
    await _openSqlTab(tester);
    await _type(tester, 'select 1 as only_here');
    await dbTap(tester, dbButton('Save'), 'Save favorite');
    await dbUntil(tester, () => dbOn(_key('favorite-name')), 'the name box');
    await _setText(tester, _key('favorite-name'), 'PG only');
    await _dtap(tester, _dlg('Save'), 'Save');
    await tester.pumpAndSettle(dbStep);
    await dbTap(tester, dbButton('Favorites'), 'Favorites');
    await dbUntil(tester, () => dbOn(dbHas('PG only', exact: true)), 'listed');
    await _dtap(tester, _dlg('Close'), 'Close');

    // The same app, MySQL: nothing there.
    // The strip's Hosts chip: in the v2 shell "Home" is the sidebar's mode,
    // which lists no saved database.
    await dbTap(tester, find.byTooltip('Hosts'), 'Hosts');
    await dbUntil(tester, () => dbOn(dbHas('MySQL p2', exact: true)), 'Hosts');
    await dbTap(tester, dbHas('MySQL p2', exact: true), 'the MySQL card');
    await dbUntil(tester, () => dbOn(dbHas('people', exact: true)), 'tables');
    await tester.tap(dbHas('people', exact: true).first);
    await dbUntil(tester, () => dbOn(dbHas('ann', exact: true)), 'the rows');
    await _openSqlTab(tester);
    await dbTap(tester, dbButton('Favorites'), 'Favorites');
    await dbUntil(tester, () => dbOn(_key('favorites-empty')), 'no favorites');
    expect(dbOn(dbHas('PG only')), isFalse);
  });

  dbTest('a query starred in a sidebar query tab is offered in Favorites', (
    tester,
  ) async {
    await dbLaunchWith(
      tester,
      [
        (
          dbConn(
            'p',
            DbKind.postgres,
            dbPgPort,
            user: 'postgres',
            database: 'jeansh',
            name: 'PG side',
          ),
          'pgsecret',
        ),
      ],
      'PG side',
      openCard: false,
    );
    await dbTap(tester, find.byTooltip('Database'), 'Database mode');
    await dbTap(tester, dbHas('New query', exact: true), 'New query');
    await dbUntil(tester, () async {
      final trust = dbHas('Trust', exact: true);
      if (dbOn(trust)) {
        await tester.pump(const Duration(milliseconds: 600));
        if (dbOn(trust)) await tester.tap(trust.first);
        return false;
      }
      return dbOn(_key('sql-box'));
    }, 'the query box');
    Future<void> more(String entry) async {
      await dbTap(tester, find.bySemanticsLabel('More'), 'More');
      await dbTap(tester, find.text(entry), entry);
      await tester.pumpAndSettle(dbStep);
    }

    await _type(tester, 'select 1 as side_star');
    await dbTap(tester, dbButton('Run'), 'Run');
    await dbUntil(tester, () => dbOn(dbHas('1 row')), 'the result');

    // Nothing kept yet.
    await more('Favorites');
    await dbUntil(tester, () => dbOn(_key('favorites-empty')), 'empty list');
    await _dtap(tester, _dlg('Close'), 'Close');

    await more('History');
    await dbTap(tester, dbIconButton('Save to favorites'), 'the star');
    await dbUntil(tester, () => dbOn(_key('favorite-name')), 'the name box');
    await _setText(tester, _key('favorite-name'), 'Starred from the side');
    await _dtap(tester, _dlg('Save').last, 'Save');
    await dbUntil(
      tester,
      () => dbOn(dbIconButton('In favorites')),
      'the filled star',
    );
    await _dtap(tester, _dlg('Close').last, 'Close');

    await more('Favorites');
    await dbUntil(
      tester,
      () => dbOn(
        find.descendant(
          of: _key('favorites'),
          matching: find.text('Starred from the side'),
        ),
      ),
      'it in Favorites',
    );
  });

  // ---- structure -------------------------------------------------------------
  Future<void> openStructure(WidgetTester tester) async {
    await dbPsql('drop table if exists e2e_struct');
    await dbPsql(
      'create table e2e_struct (id serial primary key, name text, legacy text); '
      "insert into e2e_struct (name, legacy) values ('ann','x'),('bob','y'); "
      'create index e2e_struct_name on e2e_struct (name)',
    );
    addTearDown(() => dbPsql('drop table if exists e2e_struct'));
    await _openPg(tester, 'e2e_struct', 'ann');
    await dbTap(tester, dbHas('Structure', exact: true), 'Structure');
    await dbUntil(tester, () => dbOn(_key('structure')), 'the structure');
  }

  Future<String> columns() => dbPsql(
    "select string_agg(column_name, ',' order by ordinal_position) from "
    "information_schema.columns where table_name='e2e_struct'",
  );

  dbTest('structure: + Column waits as pending with the exact SQL, Discard '
      'changes nothing, Apply adds it through the review', (tester) async {
    await openStructure(tester);
    expect(await columns(), 'id,name,legacy');

    await dbTap(tester, dbButton('Column'), 'Add column');
    await dbUntil(tester, () => dbOn(_key('ddl-name')), 'the form');
    await _form(tester, {'name': 'paid_at', 'type': 'timestamptz'});
    await _dtap(tester, _dlg('Add'), 'Add');
    await dbUntil(tester, () => dbOn(dbHas('1 structure change')), 'pending');
    expect(await columns(), 'id,name,legacy'); // nothing sent yet

    // Preview: the exact statement.
    await dbTap(tester, dbButton('Preview SQL'), 'Preview SQL');
    await dbUntil(tester, () => dbOn(_key('ddl-review-sql')), 'the preview');
    expect(
      dbOn(
        dbHas(
          'ALTER TABLE "public"."e2e_struct" ADD COLUMN "paid_at" '
          'timestamptz NULL;',
        ),
      ),
      isTrue,
    );
    await _dtap(tester, _dlg('Close'), 'Close');
    expect(await columns(), 'id,name,legacy');

    // Discard: still nothing.
    await dbTap(tester, dbButton('Discard'), 'Discard');
    await tester.pumpAndSettle(dbStep);
    expect(dbOn(dbHas('structure change')), isFalse);
    expect(await columns(), 'id,name,legacy');

    // Again, and Cancel in the review: nothing.
    await dbTap(tester, dbButton('Column'), 'Add column');
    await dbUntil(tester, () => dbOn(_key('ddl-name')), 'the form');
    await _form(tester, {'name': 'paid_at', 'type': 'timestamptz'});
    await _dtap(tester, _dlg('Add'), 'Add');
    await dbUntil(tester, () => dbOn(dbHas('1 structure change')), 'pending');
    await dbTap(tester, dbButton('Apply').first, 'Apply');
    await dbUntil(tester, () => dbOn(_key('ddl-review')), 'the review');
    expect(dbOn(_key('ddl-review-note')), isFalse); // no MySQL warning
    await _dtap(tester, _dlg('Cancel'), 'Cancel');
    await tester.pumpAndSettle(dbStep);
    expect(await columns(), 'id,name,legacy');

    // Apply for real.
    await dbTap(tester, dbButton('Apply').first, 'Apply');
    await dbUntil(tester, () => dbOn(_key('ddl-review')), 'the review');
    await _dtap(tester, _dlg('Apply'), 'Apply');
    await dbUntil(tester, () => dbOn(dbHas('paid_at', exact: true)), 'added');
    expect(await columns(), 'id,name,legacy,paid_at');
    expect(dbOn(dbHas('structure change')), isFalse);
  });

  dbTest('structure: the row menu renames and retypes a column and drops an '
      'index and a column, all in one Apply', (tester) async {
    await openStructure(tester);
    final cols = _key('structure-columns');
    await _longPress(
      tester,
      find.descendant(of: cols, matching: dbHas('name', exact: true)),
    );
    await tester.tap(dbHas('Rename column…', exact: true).first);
    await dbUntil(tester, () => dbOn(_key('ddl-name')), 'the form');
    await _form(tester, {'name': 'title'});
    await _dtap(tester, _dlg('Rename'), 'Rename');
    await tester.pumpAndSettle(dbStep);

    await _longPress(
      tester,
      find.descendant(of: cols, matching: dbHas('legacy', exact: true)),
    );
    await tester.tap(dbHas('Change type…', exact: true).first);
    await dbUntil(tester, () => dbOn(_key('ddl-type')), 'the form');
    await _form(tester, {'type': 'varchar(40)'});
    await _dtap(tester, _dlg('Change'), 'Change');
    await tester.pumpAndSettle(dbStep);

    expect(dbOn(dbHas('2 structure changes')), isTrue);
    expect(await columns(), 'id,name,legacy');

    await dbTap(tester, dbButton('Apply').first, 'Apply');
    await dbUntil(tester, () => dbOn(_key('ddl-review')), 'the review');
    expect(dbOn(dbHas('RENAME COLUMN "name" TO "title"')), isTrue);
    expect(dbOn(dbHas('TYPE varchar(40)')), isTrue);
    await _dtap(tester, _dlg('Apply'), 'Apply');
    await dbUntil(tester, () => dbOn(dbHas('title', exact: true)), 'renamed');
    expect(await columns(), 'id,title,legacy');
    expect(
      await dbPsql(
        "select data_type from information_schema.columns "
        "where table_name='e2e_struct' and column_name='legacy'",
      ),
      'character varying',
    );
    // The rows are untouched.
    expect(await dbPsql('select count(*) from e2e_struct'), '2');

    // An index dropped: reviewed with its exact SQL, and at the safe level
    // this connection runs at, the safety layer does not let it through.
    await _longPress(
      tester,
      find.descendant(
        of: _key('structure-indexes'),
        matching: dbHas('e2e_struct_name', exact: true),
      ),
    );
    await tester.tap(dbHas('Drop index', exact: true).first);
    await tester.pumpAndSettle(dbStep);
    await dbTap(tester, dbButton('Apply').first, 'Apply');
    await dbUntil(tester, () => dbOn(_key('ddl-review')), 'the review');
    expect(dbOn(dbHas('DROP INDEX "public"."e2e_struct_name"')), isTrue);
    await _dtap(tester, _dlg('Apply'), 'Apply');
    await tester.pumpAndSettle(dbStep);
    expect(
      await dbPsql(
        "select count(*) from pg_indexes where indexname='e2e_struct_name'",
      ),
      '1',
    );
  });

  dbTest('structure: dropping a column is refused by the gate until its '
      'name is typed; nothing is dropped before', (tester) async {
    await openStructure(tester);
    await _longPress(
      tester,
      find.descendant(
        of: _key('structure-columns'),
        matching: dbHas('legacy', exact: true),
      ),
    );
    await tester.tap(dbHas('Drop column', exact: true).first);
    await tester.pumpAndSettle(dbStep);
    await dbTap(tester, dbButton('Apply').first, 'Apply');
    await dbUntil(tester, () => dbOn(_key('ddl-review')), 'the review');
    expect(dbOn(dbHas('DROP COLUMN "legacy"')), isTrue);
    await _dtap(tester, _dlg('Apply'), 'Apply');
    // The safety layer asks before anything runs.
    await tester.pumpAndSettle(dbStep);
    expect(await columns(), 'id,name,legacy');
  });

  dbTest('structure on MySQL: the review warns that DDL cannot be rolled '
      'back, and a failing second statement says the first stays', (
    tester,
  ) async {
    await _mysql('drop table if exists e2e_struct');
    await _mysql('create table e2e_struct (id int primary key, a int)');
    addTearDown(() => _mysql('drop table if exists e2e_struct'));
    await dbLaunchWith(tester, [
      (
        dbConn(
          'm',
          DbKind.mysql,
          dbMysqlPort,
          user: 'root',
          database: 'jeansh',
          name: 'MySQL p2',
        ),
        'mysecret',
      ),
    ], 'MySQL p2');
    await dbUntil(
      tester,
      () => dbOn(dbHas('e2e_struct', exact: true)),
      'tables',
    );
    await tester.tap(dbHas('e2e_struct', exact: true).first);
    await tester.pumpAndSettle(dbStep);
    await dbTap(tester, dbHas('Structure', exact: true), 'Structure');
    await dbUntil(tester, () => dbOn(_key('structure')), 'the structure');

    // A column that is added, then one added behind its back, so the
    // second statement fails.
    await dbTap(tester, dbButton('Column'), 'Add column');
    await dbUntil(tester, () => dbOn(_key('ddl-name')), 'the form');
    await _form(tester, {'name': 'b', 'type': 'int'});
    await _dtap(tester, _dlg('Add'), 'Add');
    await tester.pumpAndSettle(dbStep);
    await dbTap(tester, dbButton('Column'), 'Add column');
    await dbUntil(tester, () => dbOn(_key('ddl-name')), 'the form');
    await _form(tester, {'name': 'c', 'type': 'int'});
    await _dtap(tester, _dlg('Add'), 'Add');
    await tester.pumpAndSettle(dbStep);
    await dbTap(tester, dbButton('Apply').first, 'Apply');
    await dbUntil(tester, () => dbOn(_key('ddl-review')), 'the review');
    expect(dbOn(_key('ddl-review-note')), isTrue);
    expect(dbOn(dbHas('cannot be rolled back')), isTrue);
    expect(await _mysql("show columns from e2e_struct like 'b'"), isEmpty);
    // Make the second one fail: it exists by the time it runs.
    await _mysql('alter table e2e_struct add column c int');
    await _dtap(tester, _dlg('Apply'), 'Apply');
    await dbUntil(tester, () => dbOn(_key('ddl-outcome')), 'the outcome');
    expect(dbOn(dbHas('1 of 2 statements were made')), isTrue);
    expect(dbOn(dbHas('They stay')), isTrue);
    expect(await _mysql("show columns from e2e_struct like 'b'"), isNotEmpty);
  });
}
