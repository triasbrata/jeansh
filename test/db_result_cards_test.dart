import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/ai/db_result.dart';
import 'package:sshbox/src/db/safety/safety_gate.dart';
import 'package:sshbox/src/ui/agent/db_result_cards.dart';
import 'package:sshbox/src/ui/tui.dart';

const _sql = DbAiResult(
  name: 'orders',
  engine: 'postgres',
  env: DbEnvironment.staging,
  statement: 'SELECT id, status, token\nFROM orders',
  connection: 'abc',
  columns: [('id', 'int4'), ('status', 'text'), ('token', 'text')],
  rows: [
    [91233, 'failed', maskedValue],
    [91208, null, maskedValue],
  ],
  rowCount: 2,
  masked: ['token'],
  ms: 34,
  ranOn: 'mine',
);

DbAiResult _big(int count, int got) => DbAiResult(
  name: 'orders',
  engine: 'postgres',
  statement: 'SELECT * FROM payments',
  columns: const [('id', 'int4')],
  rows: [
    for (var i = 0; i < got; i++) [i],
  ],
  rowCount: count,
  ms: 1900,
  ranOn: 'other',
);

Finder _button(String label) =>
    find.byWidgetPredicate((w) => w is TuiButton && w.label == label);

Future<void> _pump(WidgetTester tester, Widget child, {double? height}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: height == null
            ? SingleChildScrollView(child: child)
            : SizedBox(height: height, child: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('a result reads back as it was sent, and a refusal is not one', () {
    final read = DbAiResult.parse(jsonEncode(_sql.toJson()))!;
    expect(read.toJson(), _sql.toJson());
    expect(read.env, DbEnvironment.staging);
    expect(read.label, 'orders · postgres');
    expect(_sql.toJson()['env'], 'STAGING');
    expect(_sql.toJson()['class'], 'read');
    const mongo = DbAiResult(
      name: 'events',
      engine: 'mongodb',
      statement: 'db.events.find()',
      docs: [
        {'a': 1},
      ],
      write: true,
      affected: 1,
      truncated: true,
    );
    final again = DbAiResult.parse(jsonEncode(mongo.toJson()))!;
    expect(again.toJson(), mongo.toJson());
    expect(again.columns, isNull);
    expect(mongo.toJson()['env'], '');
    for (final text in [
      'Denied by the user',
      '[]',
      '{"name": "x"}',
      'Jeansh refused: orders is read-only',
    ]) {
      expect(DbAiResult.parse(text), isNull, reason: text);
    }
  });

  test('sizes and times are said in words', () {
    DbAiResult r({Object? value, List<Object?>? docs, Object? schema}) =>
        DbAiResult(
          name: 'n',
          engine: 'redis',
          statement: 's',
          value: value,
          docs: docs,
          schema: schema,
        );
    expect(dbSize(_big(4812, 200)), '4,812 rows');
    expect(dbSize(_big(1, 1)), '1 row');
    expect(dbSize(r(docs: [1, 2])), '2 documents');
    expect(dbSize(r(value: {'a': 1, 'b': 2})), '2 fields');
    expect(dbSize(r(value: [1])), '1 item');
    expect(dbSize(r(value: 'x')), '1 value');
    expect(dbSize(r()), 'No value');
    expect(dbSize(r(schema: {})), 'Schema');
    expect(took(34), '34 ms');
    expect(took(1900), '1.9 s');
    for (final (statement, word) in [
      ('update t set a=1', 'updated'),
      ('DELETE FROM t', 'deleted'),
      ('  Insert into t values (1)', 'inserted'),
      ('DROP TABLE t', 'affected'),
    ]) {
      expect(
        dbAffected(
          DbAiResult(
            name: 'n',
            engine: 'postgres',
            statement: statement,
            columns: const [],
            affected: 1198,
          ),
        ),
        '1,198 rows $word',
      );
    }
    expect(dbAffected(r()), 'Done');
    for (final (engine, said) in [
      ('redis', '2 items affected'),
      ('mongodb', '2 documents affected'),
    ]) {
      expect(
        dbAffected(
          DbAiResult(name: 'n', engine: engine, statement: 'x', affected: 2),
        ),
        said,
      );
    }
  });

  testWidgets('the compact card: whose, one line of the query, size and time', (
    tester,
  ) async {
    var shown = 0;
    await _pump(tester, DbResultCard(result: _sql, onShow: () => shown++));
    expect(find.text('orders · postgres'), findsOneWidget);
    expect(find.text('PostgreSQL'), findsOneWidget);
    expect(find.text('STAGING'), findsOneWidget);
    expect(
      find.textContaining(
        'SELECT id, status, token FROM orders',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(find.text('2 rows · 34 ms'), findsOneWidget);
    await tester.tap(find.text('Show result ›'));
    expect(shown, 1);
  });

  testWidgets('the sheet: the rows as Claude got them, masked and NULL, and '
      'the way to the tab', (tester) async {
    var opened = 0;
    await _pump(
      tester,
      DbResultSheet(result: _sql, device: 'mine', onOpen: () => opened++),
      height: 700,
    );
    expect(find.byType(TuiDataGrid), findsOneWidget);
    expect(find.text(maskedValue), findsNWidgets(2));
    expect(find.text('NULL'), findsOneWidget);
    expect(find.textContaining('First '), findsNothing);
    expect(find.text('Ran on another connected device'), findsNothing);
    await tester.tap(_button('Open in Database tab'));
    expect(opened, 1);
  });

  testWidgets('a big answer says what is on show and what Claude got, and who '
      'ran it', (tester) async {
    Future<void> show(DbAiResult result) => _pump(
      tester,
      DbResultSheet(result: result, device: 'mine', onOpen: () {}),
      height: 700,
    );
    await show(_big(4812, 200));
    expect(
      find.text('First 50 of 4,812 rows · Claude got the first 200'),
      findsOneWidget,
    );
    expect(find.text('Ran on another connected device'), findsOneWidget);
    expect(
      tester.widget<TuiDataGrid>(find.byType(TuiDataGrid)).rows,
      hasLength(50),
    );
    await show(_big(120, 120));
    expect(
      find.text('First 50 of 120 rows · Claude got them all'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('documents are a tree; a hash is fields; a list is numbered; a '
      'plain value is text; a schema is a tree', (tester) async {
    Future<void> show({List<Object?>? docs, Object? value, Object? schema}) =>
        _pump(
          tester,
          DbResultSheet(
            result: DbAiResult(
              name: 'n',
              engine: docs == null ? 'redis' : 'mongodb',
              statement: 'x',
              docs: docs,
              value: value,
              schema: schema,
            ),
            device: 'mine',
            onOpen: () {},
          ),
          height: 700,
        );
    await show(
      docs: [
        {'gateway': 'xendit'},
      ],
    );
    expect(find.byType(TuiJsonTree), findsOneWidget);
    await show(value: {'user_id': '4411'});
    expect(find.text('field'), findsOneWidget);
    expect(find.text('4411'), findsOneWidget);
    await show(
      value: [
        'a',
        {'b': 1},
      ],
    );
    expect(find.text('#'), findsOneWidget);
    expect(find.text('{"b":1}'), findsOneWidget);
    await show(value: 'PONG');
    expect(find.text('PONG'), findsOneWidget);
    await show();
    expect(find.text('(nil)'), findsOneWidget);
    await show(
      schema: {
        'orders': ['id'],
      },
    );
    expect(find.byType(TuiJsonTree), findsOneWidget);
  });

  testWidgets('a failed query is shown as the server said it', (tester) async {
    var opened = 0;
    await _pump(
      tester,
      DbFailedCard(
        name: 'orders',
        engine: 'postgres',
        env: DbEnvironment.none,
        statement: 'SELECT state FROM orders',
        error: 'ERROR: column "state" does not exist',
        onOpen: () => opened++,
      ),
    );
    expect(find.text('ERROR: column "state" does not exist'), findsOneWidget);
    await tester.tap(_button('Open in Database tab'));
    expect(opened, 1);
  });

  testWidgets('a write card asks with the statement and the estimate, then '
      'says what came of it', (tester) async {
    var allowed = 0, denied = 0, cancelled = 0, opened = 0;
    Future<void> show(
      DbWriteState state, {
      bool here = true,
      DbAiResult? result,
    }) => _pump(
      tester,
      DbWriteCard(
        name: 'orders',
        engine: 'postgres',
        env: DbEnvironment.staging,
        statement: "UPDATE orders SET status = 'cancelled'",
        impact: 'About 1,204 rows in orders',
        state: state,
        here: here,
        result: result,
        error: 'ERROR: deadlock',
        onAllow: () => allowed++,
        onDeny: () => denied++,
        onCancel: () => cancelled++,
        onOpen: () => opened++,
      ),
    );
    await show(DbWriteState.asking);
    expect(find.text('About 1,204 rows in orders'), findsOneWidget);
    expect(find.text('Estimated; the real count can differ.'), findsOneWidget);
    await tester.tap(_button('Allow'));
    await tester.tap(_button('Deny'));
    expect((allowed, denied), (1, 1));

    await show(DbWriteState.asking, here: false);
    expect(tester.widget<TuiButton>(_button('Allow')).onPressed, isNull);
    expect(find.textContaining('Answer on another device'), findsOneWidget);
    await tester.tap(_button('Deny'));
    expect(denied, 2);

    await show(DbWriteState.running);
    expect(_button('Allow'), findsNothing);
    await tester.tap(_button('Cancel'));
    expect(cancelled, 1);

    await show(
      DbWriteState.done,
      result: const DbAiResult(
        name: 'orders',
        engine: 'postgres',
        statement: 'UPDATE orders',
        columns: [],
        affected: 1198,
        ms: 57,
      ),
    );
    expect(find.text('1,198 rows updated · 57 ms'), findsOneWidget);
    await tester.tap(_button('Open in Database tab'));
    expect(opened, 1);

    await show(DbWriteState.failed);
    expect(find.text('ERROR: deadlock'), findsOneWidget);
    for (final (state, words) in [
      (DbWriteState.denied, 'Denied. Nothing was run.'),
      (DbWriteState.elsewhere, 'Answered on another device.'),
      (DbWriteState.gone, 'No longer needed.'),
    ]) {
      await show(state);
      expect(find.text(words), findsOneWidget);
      expect(_button('Allow'), findsNothing);
    }
    expect(allowed, 1);
  });
}
