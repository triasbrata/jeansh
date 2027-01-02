import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/db/db_session.dart' show DbConnection, DbKind;
import 'package:sshbox/src/db/safety/safety_gate.dart' hide SqlDialect;
import 'package:sshbox/src/db/sql_engine.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/ui/sql/sql_workspace.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart';

/// A stand-in with a table `people (id pk, name, legacy)` and an index on
/// name; it keeps what it is asked and can refuse the statement at [failAt].
class _Engine implements SqlEngine {
  _Engine(this.dialect, {this.failAt});

  @override
  final SqlDialect dialect;
  final int? failAt;
  final runs = <String>[];
  final transactions = <List<String>>[];
  var describes = 0;

  @override
  Future<List<SqlResultSet>> run(String sql, {int maxRows = 1000}) async {
    final ddl = RegExp('^(ALTER|CREATE|DROP)').hasMatch(sql);
    if (ddl) {
      if (failAt != null && runs.where(_isDdl).length == failAt) {
        runs.add(sql);
        throw const DbException('ERROR: that column already exists');
      }
      runs.add(sql);
      return [const SqlResultSet(note: 'OK')];
    }
    runs.add(sql);
    return [
      const SqlResultSet(
        columns: ['id', 'name', 'legacy'],
        rows: [
          ['1', 'a', 'x'],
          ['2', 'b', 'y'],
        ],
      ),
    ];
  }

  static bool _isDdl(String s) => RegExp('^(ALTER|CREATE|DROP)').hasMatch(s);

  @override
  Future<SqlTableInfo> describe(String schema, String table) async {
    describes++;
    return SqlTableInfo(
      schema: schema,
      name: table,
      columns: const [
        SqlColumnInfo(
          name: 'id',
          type: 'bigint',
          nullable: false,
          primaryKey: true,
        ),
        SqlColumnInfo(name: 'name', type: 'text'),
        SqlColumnInfo(name: 'legacy', type: 'text'),
      ],
      indexes: const [
        SqlIndexInfo(
          name: 'people_pkey',
          columns: ['id'],
          unique: true,
          primary: true,
        ),
        SqlIndexInfo(name: 'idx_name', columns: ['name']),
      ],
    );
  }

  @override
  Future<List<SqlRelation>> relations({String? schema}) async => [
    const SqlRelation(schema: 'public', name: 'people'),
  ];

  @override
  Future<void> runInTransaction(List<String> statements) async {
    if (failAt != null) {
      throw const DbException('ERROR: that column already exists');
    }
    transactions.add(statements);
  }

  @override
  Future<String> serverVersion() async => '16';
  @override
  Future<List<String>> schemas() async => ['public'];
  @override
  Future<String> explain(String sql, {bool analyze = false}) async => '';
  @override
  bool get canCancel => false;
  @override
  Future<void> cancel() async {}
  @override
  Future<void> close() async {}
}

final _key = GlobalKey<SqlWorkspaceState>();

FakeSafetyGate _gate() => FakeSafetyGate(
  connection: const DbConnection(
    id: 'db',
    kind: DbKind.postgres,
    hostId: 'h',
    port: 5432,
  ),
);

Future<void> _open(WidgetTester tester, _Engine e, {DbSafetyGate? gate}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => ToastLayer(child: child!),
      home: Scaffold(
        body: SqlWorkspace(key: _key, engine: e, gate: gate),
      ),
    ),
  );
  await _key.currentState!.openTable('public', 'people');
  await tester.pumpAndSettle();
  await tester.tap(find.text('Structure'));
  await tester.pumpAndSettle();
}

Finder _btn(String label) =>
    find.byWidgetPredicate((w) => w is TuiButton && w.label == label);

Future<void> _form(WidgetTester tester, Map<String, String> fields) async {
  for (final MapEntry(:key, :value) in fields.entries) {
    await tester.enterText(find.byKey(ValueKey('ddl-$key')), value);
  }
  await tester.pump();
}

Future<void> _rightClick(WidgetTester tester, Finder target) async {
  await tester.longPress(target.last);
  await tester.pumpAndSettle();
}

String _reviewSql(WidgetTester tester) => (tester.widget(
  find.descendant(
    of: find.byKey(const ValueKey('ddl-review-sql')),
    matching: find.byType(SelectableText),
  ),
) as SelectableText).data!;

void main() {
  testWidgets('+ Column and + Index wait as pending; nothing is sent', (
    tester,
  ) async {
    final e = _Engine(SqlDialect.postgres);
    await _open(tester, e, gate: _gate());
    final before = e.runs.length;
    expect(find.byType(TuiPendingBar), findsNothing);

    await tester.tap(_btn('Column'));
    await tester.pumpAndSettle();
    await _form(tester, {'name': 'paid_at', 'type': 'timestamptz'});
    await tester.tap(_btn('Add'));
    await tester.pumpAndSettle();
    await tester.tap(_btn('Index'));
    await tester.pumpAndSettle();
    await _form(tester, {'name': 'idx_paid', 'columns': 'paid_at'});
    await tester.tap(_btn('Add'));
    await tester.pumpAndSettle();

    expect(find.text('2 structure changes'), findsOneWidget);
    expect(find.text('Add column paid_at timestamptz'), findsOneWidget);
    expect(find.text('Add index idx_paid on (paid_at)'), findsOneWidget);
    expect(e.runs.length, before);
    expect(e.transactions, isEmpty);
  });

  testWidgets('the row menu renames, retypes and drops a column and drops an '
      'index, as pending changes', (tester) async {
    final e = _Engine(SqlDialect.postgres);
    await _open(tester, e, gate: _gate());
    final cols = find.byKey(const ValueKey('structure-columns'));

    await _rightClick(
      tester,
      find.descendant(of: cols, matching: find.text('name')),
    );
    await tester.tap(find.text('Rename column…'));
    await tester.pumpAndSettle();
    await _form(tester, {'name': 'title'});
    await tester.tap(_btn('Rename'));
    await tester.pumpAndSettle();

    await _rightClick(
      tester,
      find.descendant(of: cols, matching: find.text('legacy')),
    );
    await tester.tap(find.text('Change type…'));
    await tester.pumpAndSettle();
    await _form(tester, {'type': 'varchar(40)'});
    await tester.tap(_btn('Change'));
    await tester.pumpAndSettle();

    await _rightClick(
      tester,
      find.descendant(of: cols, matching: find.text('legacy')),
    );
    await tester.tap(find.text('Drop column'));
    await tester.pumpAndSettle();

    final idx = find.byKey(const ValueKey('structure-indexes'));
    await _rightClick(
      tester,
      find.descendant(of: idx, matching: find.text('idx_name')),
    );
    await tester.tap(find.text('Drop index'));
    await tester.pumpAndSettle();

    expect(find.text('Rename column name → title'), findsOneWidget);
    expect(find.text('Change legacy to varchar(40)'), findsOneWidget);
    expect(find.text('Drop column legacy'), findsOneWidget);
    expect(find.text('Drop index idx_name'), findsOneWidget);
    expect(find.text('4 structure changes'), findsOneWidget);
    expect(e.transactions, isEmpty);

    // The primary key has no menu.
    await _rightClick(
      tester,
      find.descendant(of: idx, matching: find.text('people_pkey')),
    );
    expect(find.text('Drop index'), findsNothing);
  });

  testWidgets('Preview SQL shows the exact statements and sends none', (
    tester,
  ) async {
    final e = _Engine(SqlDialect.postgres);
    await _open(tester, e, gate: _gate());
    await tester.tap(_btn('Column'));
    await tester.pumpAndSettle();
    await _form(tester, {'name': 'note', 'type': 'text', 'default': 'none'});
    await tester.tap(find.byKey(const ValueKey('ddl-null')));
    await tester.tap(_btn('Add'));
    await tester.pumpAndSettle();
    await tester.tap(_btn('Preview SQL'));
    await tester.pumpAndSettle();
    expect(
      _reviewSql(tester),
      'ALTER TABLE "public"."people" ADD COLUMN "note" text NOT NULL DEFAULT E\'none\';',
    );
    expect(_btn('Apply'), findsOneWidget); // the bar's, not the dialog's
    await tester.tap(_btn('Close'));
    await tester.pumpAndSettle();
    expect(e.transactions, isEmpty);
    expect(find.text('1 structure change'), findsOneWidget);
  });

  group('Apply', () {
    Future<void> addOne(WidgetTester tester) async {
      await tester.tap(_btn('Column'));
      await tester.pumpAndSettle();
      await _form(tester, {'name': 'paid_at', 'type': 'timestamptz'});
      await tester.tap(_btn('Add'));
      await tester.pumpAndSettle();
    }

    testWidgets('PostgreSQL: review, the gate sees the exact DDL, one '
        'transaction, then the table is read again', (tester) async {
      final e = _Engine(SqlDialect.postgres);
      final g = _gate();
      await _open(tester, e, gate: g);
      await addOne(tester);
      final describes = e.describes;
      await tester.tap(_btn('Apply').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ddl-review')), findsOneWidget);
      expect(find.byKey(const ValueKey('ddl-review-note')), findsNothing);
      // Nothing is sent before the review is answered.
      expect(e.transactions, isEmpty);
      await tester.tap(_btn('Apply').last);
      await tester.pumpAndSettle();

      expect(
        [for (final c in g.checked.single) c.text],
        ['ALTER TABLE "public"."people" ADD COLUMN "paid_at" timestamptz NULL;'],
      );
      expect(e.transactions.single, [
        'ALTER TABLE "public"."people" ADD COLUMN "paid_at" timestamptz NULL;',
      ]);
      expect(find.byType(TuiPendingBar), findsNothing);
      expect(e.describes, greaterThan(describes));
    });

    testWidgets('Cancel in the review sends nothing and keeps the change', (
      tester,
    ) async {
      final e = _Engine(SqlDialect.postgres);
      final g = _gate();
      await _open(tester, e, gate: g);
      await addOne(tester);
      await tester.tap(_btn('Apply').first);
      await tester.pumpAndSettle();
      await tester.tap(_btn('Cancel'));
      await tester.pumpAndSettle();
      expect(g.checked, isEmpty);
      expect(e.transactions, isEmpty);
      expect(find.text('1 structure change'), findsOneWidget);
    });

    testWidgets('a gate that says no sends nothing, with its word', (
      tester,
    ) async {
      final e = _Engine(SqlDialect.postgres);
      final g = _gate()
        ..result = const GateResult(
          GateOutcome.blockedReadOnly,
          'This connection is read-only.',
        );
      await _open(tester, e, gate: g);
      await addOne(tester);
      await tester.tap(_btn('Apply').first);
      await tester.pumpAndSettle();
      await tester.tap(_btn('Apply').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('This connection is read-only.'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(e.transactions, isEmpty);
      expect(find.text('1 structure change'), findsOneWidget);
    });

    testWidgets('a failure on PostgreSQL says nothing was changed, and the '
        'change stays to be fixed', (tester) async {
      final e = _Engine(SqlDialect.postgres, failAt: 0);
      await _open(tester, e, gate: _gate());
      await addOne(tester);
      await tester.tap(_btn('Apply').first);
      await tester.pumpAndSettle();
      await tester.tap(_btn('Apply').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ddl-outcome')), findsOneWidget);
      expect(find.textContaining('Nothing was changed'), findsOneWidget);
      expect(find.textContaining('already exists'), findsOneWidget);
      await tester.tap(_btn('Close'));
      await tester.pumpAndSettle();
      expect(find.text('1 structure change'), findsOneWidget);
    });

    testWidgets('MySQL: the review warns, statements go one at a time, a '
        'failure says how far it got', (tester) async {
      final e = _Engine(SqlDialect.mysql, failAt: 1);
      await _open(tester, e, gate: _gate());
      await tester.tap(_btn('Column'));
      await tester.pumpAndSettle();
      await _form(tester, {'name': 'a', 'type': 'int'});
      await tester.tap(_btn('Add'));
      await tester.pumpAndSettle();
      await tester.tap(_btn('Column'));
      await tester.pumpAndSettle();
      await _form(tester, {'name': 'b', 'type': 'int'});
      await tester.tap(_btn('Add'));
      await tester.pumpAndSettle();
      await tester.tap(_btn('Apply').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ddl-review-note')), findsOneWidget);
      expect(find.textContaining('cannot be rolled back'), findsOneWidget);
      await tester.tap(_btn('Apply').last);
      await tester.pumpAndSettle();
      expect(e.transactions, isEmpty);
      expect(
        find.textContaining('1 of 2 statements were made'),
        findsOneWidget,
      );
      expect(find.textContaining('They stay'), findsOneWidget);
      await tester.tap(_btn('Close'));
      await tester.pumpAndSettle();
      // What was made is spent; the rest is not pending any more either.
      expect(find.byType(TuiPendingBar), findsNothing);
    });

    testWidgets('SQLite: a type change is shown as a rebuild', (tester) async {
      final e = _Engine(SqlDialect.sqlite);
      await _open(tester, e, gate: _gate());
      final cols = find.byKey(const ValueKey('structure-columns'));
      await _rightClick(
        tester,
        find.descendant(of: cols, matching: find.text('name')),
      );
      await tester.tap(find.text('Change type…'));
      await tester.pumpAndSettle();
      await _form(tester, {'type': 'integer'});
      await tester.tap(_btn('Change'));
      await tester.pumpAndSettle();
      await tester.tap(_btn('Preview SQL'));
      await tester.pumpAndSettle();
      final sql = _reviewSql(tester);
      expect(sql, startsWith('-- SQLite: the table is rebuilt'));
      expect(sql, contains('CREATE TABLE "public"."people__rebuild"'));
      expect(sql, contains('DROP TABLE'));
      expect(find.textContaining('is rebuilt'), findsWidgets);
    });
  });

  testWidgets('a change that makes no sense is refused with a word', (
    tester,
  ) async {
    final e = _Engine(SqlDialect.postgres);
    await _open(tester, e, gate: _gate());
    await tester.tap(_btn('Column'));
    await tester.pumpAndSettle();
    await _form(tester, {'name': 'name', 'type': 'text'});
    await tester.tap(_btn('Add'));
    await tester.pumpAndSettle();
    await tester.tap(_btn('Apply').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('There is already a column "name".'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ddl-review')), findsNothing);
    expect(e.transactions, isEmpty);
  });

  testWidgets('a type with a second statement in it is refused', (
    tester,
  ) async {
    final e = _Engine(SqlDialect.postgres);
    await _open(tester, e, gate: _gate());
    await tester.tap(_btn('Column'));
    await tester.pumpAndSettle();
    await _form(tester, {'name': 'x', 'type': 'int; DROP TABLE people'});
    await tester.tap(_btn('Add'));
    await tester.pumpAndSettle();
    await tester.tap(_btn('Preview SQL'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('Type: one expression only'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(e.transactions, isEmpty);
  });

  testWidgets('Discard drops the list; a pending change is asked about before '
      'another table opens', (tester) async {
    final e = _Engine(SqlDialect.postgres);
    await _open(tester, e, gate: _gate());
    await tester.tap(_btn('Column'));
    await tester.pumpAndSettle();
    await _form(tester, {'name': 'z', 'type': 'int'});
    await tester.tap(_btn('Add'));
    await tester.pumpAndSettle();
    await tester.tap(_btn('Discard'));
    await tester.pumpAndSettle();
    expect(find.byType(TuiPendingBar), findsNothing);

    await tester.tap(_btn('Column'));
    await tester.pumpAndSettle();
    await _form(tester, {'name': 'z', 'type': 'int'});
    await tester.tap(_btn('Add'));
    await tester.pumpAndSettle();
    unawaitedOpen() => _key.currentState!.openTable('public', 'people');
    final opened = unawaitedOpen();
    await tester.pumpAndSettle();
    expect(find.text('Discard 1 structure change?'), findsOneWidget);
    await tester.tap(_btn('Keep editing'));
    await tester.pumpAndSettle();
    await opened;
    expect(find.text('1 structure change'), findsOneWidget);
  });

  testWidgets('structure dialogs use TuiField with label above and TuiBlock '
      'around displayed SQL', (tester) async {
    final e = _Engine(SqlDialect.postgres);
    await _open(tester, e, gate: _gate());
    await tester.tap(_btn('Column'));
    await tester.pumpAndSettle();
    final nameField = find.byKey(const ValueKey('ddl-name'));
    expect(tester.widget<TuiField>(nameField).label, 'Name');
    final labelRect = tester.getRect(
      find.descendant(of: nameField, matching: find.text('Name')),
    );
    final inputRect = tester.getRect(
      find.descendant(of: nameField, matching: find.byType(TextFormField)),
    );
    expect(labelRect.bottom, lessThanOrEqualTo(inputRect.top));
    await _form(tester, {'name': 'z', 'type': 'int'});
    await tester.tap(_btn('Add'));
    await tester.pumpAndSettle();

    await tester.tap(_btn('Preview SQL'));
    await tester.pumpAndSettle();
    final reviewBlock = find.byKey(const ValueKey('ddl-review-sql'));
    expect(tester.widget<TuiBlock>(reviewBlock), isA<TuiBlock>());
    final box = tester.widget<Container>(
      find.descendant(of: reviewBlock, matching: find.byType(Container)).first,
    );
    expect(
      (box.decoration as BoxDecoration).borderRadius,
      const BorderRadius.all(Radius.circular(8)),
    );
  });
}
