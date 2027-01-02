import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/ai/db_result.dart';
import 'package:sshbox/src/db/safety/safety_gate.dart';
import 'package:sshbox/src/ui/agent/db_result_cards.dart';
import 'package:sshbox/src/ui/agent/permission_card.dart' show AskGate;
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
      'Wren refused: orders is read-only',
    ]) {
      expect(DbAiResult.parse(text), isNull, reason: text);
    }

    String bigPayload(int count, int got, {bool truncated = false}) =>
        jsonEncode({
          'name': 'orders',
          'engine': 'postgres',
          'statement': 'SELECT id, payload FROM payments',
          'class': 'read',
          'columns': [
            {'name': 'id', 'type': 'int4'},
            {'name': 'payload', 'type': 'text'},
          ],
          'rows': [
            for (var i = 0; i < got; i++) [i, 'row_${i}_${'x' * 40}'],
          ],
          'row_count': count,
          'truncated': truncated,
          'ms': 1900,
        });

    final raw120 = bigPayload(120, 120);
    expect(raw120.length, greaterThan(4000));
    final parsed120 = DbAiResult.parse(raw120)!;
    expect(parsed120.rows, hasLength(dbCardMaxRows));
    expect(parsed120.rowCount, 120);
    expect(parsed120.got, 120);
    expect(dbSize(parsed120), '120 rows');

    final raw200 = bigPayload(4812, 200, truncated: true);
    expect(raw200.length, greaterThan(4000));
    final parsed200 = DbAiResult.parse(raw200)!;
    expect(parsed200.rows, hasLength(dbCardMaxRows));
    expect(parsed200.rowCount, 4812);
    expect(parsed200.got, 200);
    expect(parsed200.truncated, isTrue);
    expect(dbSize(parsed200), '4,812 rows');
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
    expect(
      tester.widget<TuiAskFrame>(find.byType(TuiAskFrame)).waiting,
      isFalse,
    );
    expect(
      [
        for (final b in tester.widgetList<TuiBadge>(find.byType(TuiBadge)))
          (b.label, b.tone),
      ],
      [('PostgreSQL', TuiTextTone.muted), ('STAGING', TuiTextTone.yellow)],
    );
    expect(find.byType(TuiBlock), findsOneWidget);
    expect(find.text('orders · postgres'), findsOneWidget);
    expect(
      find.textContaining(
        'SELECT id, status, token FROM orders',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(find.text('2 rows · 34 ms'), findsOneWidget);
    expect(
      tester.widget<TuiButton>(_button('Show result ›')).variant,
      TuiButtonVariant.link,
    );
    await tester.tap(_button('Show result ›'));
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
      find.text(
        'First 50 of 4,812 rows · Claude got the first 200, long values cut',
      ),
      findsOneWidget,
    );
    expect(find.text('Ran on another connected device'), findsOneWidget);
    expect(
      tester.widget<TuiDataGrid>(find.byType(TuiDataGrid)).rows,
      hasLength(50),
    );
    await show(_big(120, 120));
    expect(
      find.text('First 50 of 120 rows · Claude got them all, long values cut'),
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
    expect(
      tester.widget<TuiAskFrame>(find.byType(TuiAskFrame)).waiting,
      isFalse,
    );
    expect(find.byType(TuiBlock), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byType(TuiBlock).first,
        matching: find.byType(SelectableText),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(TuiBlock).last,
        matching: find.byType(SelectableText),
      ),
      findsOneWidget,
    );
    expect(find.text('ERROR: column "state" does not exist'), findsOneWidget);
    await tester.tap(_button('Open in Database tab'));
    expect(opened, 1);
  });

  testWidgets('a write card asks with the statement and the estimate, then '
      'says what came of it', (tester) async {
    var allowed = 0, denied = 0, cancelled = 0, opened = 0;
    Future<void> show(
      DbAskState state, {
      String blocked = '',
      DbAiResult? result,
    }) => _pump(
      tester,
      DbAskCard(
        name: 'orders',
        engine: 'postgres',
        env: DbEnvironment.staging,
        statement: "UPDATE orders SET status = 'cancelled'",
        impact: 'About 1,204 rows in orders',
        state: state,
        blocked: blocked,
        result: result,
        error: 'ERROR: deadlock',
        onAllow: () => allowed++,
        onDeny: () => denied++,
        onCancel: () => cancelled++,
        onOpen: () => opened++,
      ),
    );
    await show(DbAskState.asking);
    expect(
      tester.widget<TuiAskFrame>(find.byType(TuiAskFrame)).waiting,
      isTrue,
    );
    expect(find.byType(TuiBlock), findsNWidgets(2));
    expect(find.text('About 1,204 rows in orders'), findsOneWidget);
    expect(find.text('Estimated; the real count can differ.'), findsOneWidget);
    await tester.pump(AskGate.settles);
    await tester.tap(_button('Allow'));
    await tester.tap(_button('Deny'));
    expect((allowed, denied), (1, 1));

    await show(DbAskState.asking, blocked: 'Answer on another device.');
    expect(tester.widget<TuiButton>(_button('Allow')).onPressed, isNull);
    expect(find.textContaining('Answer on another device'), findsOneWidget);
    await tester.tap(_button('Deny'));
    expect(denied, 2);

    await show(DbAskState.running);
    expect(
      tester.widget<TuiAskFrame>(find.byType(TuiAskFrame)).waiting,
      isFalse,
    );
    expect(_button('Allow'), findsNothing);
    await tester.tap(_button('Cancel'));
    expect(cancelled, 1);

    await show(
      DbAskState.done,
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

    await show(DbAskState.failed);
    expect(find.text('ERROR: deadlock'), findsOneWidget);
    for (final (state, words) in [
      (DbAskState.denied, 'You denied this. Nothing was changed.'),
      (DbAskState.elsewhere, 'Answered on another device.'),
      (DbAskState.gone, 'No longer needed.'),
    ]) {
      await show(state);
      expect(find.text(words), findsOneWidget);
      expect(_button('Allow'), findsNothing);
    }
    expect(allowed, 1);
  });

  Future<void> wide(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Center(child: SizedBox(width: 640, child: child)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  int gridRows(WidgetTester tester) =>
      tester.widget<TuiDataGrid>(find.byType(TuiDataGrid)).rows.length;

  testWidgets('a desktop shows the rows in the chat, a few first and then all '
      'a device shows', (tester) async {
    var opened = 0;
    await wide(
      tester,
      DbResultPanel(
        result: _big(4812, 200),
        device: 'mine',
        onOpen: () => opened++,
      ),
    );
    expect(find.text('4,812 rows · 1.9 s'), findsOneWidget);
    expect(gridRows(tester), dbFoldedRows);
    final folded = tester.getSize(find.byType(TuiDataGrid)).height;
    expect(
      find.text(
        'First 50 of 4,812 rows · Claude got the first 200, long values cut',
      ),
      findsOneWidget,
    );
    expect(find.text('Ran on another connected device'), findsOneWidget);
    expect(
      tester.widget<TuiButton>(_button('Show all 50')).variant,
      TuiButtonVariant.link,
    );
    await tester.tap(_button('Show all 50'));
    await tester.pumpAndSettle();
    expect(gridRows(tester), dbShownRows);
    expect(
      tester.getSize(find.byType(TuiDataGrid)).height,
      greaterThan(folded),
    );
    expect(find.text('Show all 50'), findsNothing);
    await tester.ensureVisible(_button('Open in Database tab'));
    await tester.tap(_button('Open in Database tab'));
    expect(opened, 1);
    expect(
      find.text('Results are sent to the model with this conversation.'),
      findsOneWidget,
    );

    // A short answer is all there is: nothing to unfold.
    await wide(
      tester,
      DbResultPanel(result: _sql, device: 'mine', onOpen: () {}),
    );
    expect(gridRows(tester), 2);
    expect(find.textContaining('Show all'), findsNothing);
    expect(find.text('Ran on another connected device'), findsNothing);
    expect(tester.takeException(), isNull);

    // A large parsed result (capped to 50 rows) still shows the real count,
    // the "only part is shown" line, and "Open in Database tab".
    final parsedLarge = DbAiResult.parse(
      jsonEncode(_big(4812, 200).toJson()..['truncated'] = true),
    )!;
    expect(parsedLarge.rows, hasLength(dbShownRows));
    await wide(
      tester,
      DbResultPanel(result: parsedLarge, device: 'mine', onOpen: () {}),
    );
    expect(find.text('4,812 rows · 1.9 s'), findsOneWidget);
    expect(
      find.text(
        'First 50 of 4,812 rows · Claude got the first 200, long values cut',
      ),
      findsOneWidget,
    );
    expect(_button('Open in Database tab'), findsOneWidget);

    // A truncated result with <= 50 rows still says only part is shown.
    await wide(
      tester,
      DbResultPanel(
        result: const DbAiResult(
          name: 'orders',
          engine: 'postgres',
          statement: 'SELECT * FROM orders',
          columns: [('id', 'int4')],
          rows: [
            [1],
          ],
          rowCount: 1,
          truncated: true,
        ),
        device: 'mine',
        onOpen: () {},
      ),
    );
    expect(find.text('Only part of the result is shown'), findsOneWidget);
  });

  testWidgets('Redis commands together are fields and values, the time to live '
      'by name; documents stay a tree', (tester) async {
    await wide(
      tester,
      DbResultPanel(
        result: const DbAiResult(
          name: 'sessions',
          engine: 'redis',
          statement: 'HGETALL session:4411\nTTL session:4411\n',
          value: [
            {'user_id': '4411', 'token': maskedValue},
            1284,
          ],
        ),
        device: 'mine',
        onOpen: () {},
      ),
    );
    for (final text in [
      'field',
      'user_id',
      maskedValue,
      'ttl (seconds)',
      '1284',
    ]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }

    await wide(
      tester,
      DbResultPanel(
        result: const DbAiResult(
          name: 'n',
          engine: 'redis',
          statement: 'GET a\nGET b',
          value: ['1', '2'],
        ),
        device: 'mine',
        onOpen: () {},
      ),
    );
    expect(find.text('GET a'), findsOneWidget);
    expect(find.text('GET b'), findsOneWidget);

    await wide(
      tester,
      DbResultPanel(
        result: const DbAiResult(
          name: 'events',
          engine: 'mongodb',
          statement: 'db.events.find()',
          docs: [
            {'gateway': 'xendit'},
          ],
        ),
        device: 'mine',
        onOpen: () {},
      ),
    );
    expect(find.byType(TuiJsonTree), findsOneWidget);
    expect(find.byType(TuiDataGrid), findsNothing);
  });

  testWidgets('a desktop asks with where it stands, what a write would change '
      'and how it ended', (tester) async {
    var allowed = 0, denied = 0, opened = 0;
    const done = DbAiResult(
      name: 'orders',
      engine: 'postgres',
      statement: 'UPDATE orders',
      columns: [],
      affected: 1198,
      ms: 57,
    );
    Future<void> show(
      DbAskState state, {
      bool read = false,
      String impact = 'About 1,204 rows in orders',
      DbAiResult? result,
      DbOutcome? outcome,
    }) => wide(
      tester,
      DbAskCard(
        name: 'orders',
        engine: 'postgres',
        env: DbEnvironment.staging,
        statement: 'UPDATE orders SET a = 1',
        state: state,
        wide: true,
        read: read,
        impact: impact,
        result: result,
        outcome: outcome,
        onAllow: () => allowed++,
        onDeny: () => denied++,
        onCancel: () {},
        onOpen: () => opened++,
      ),
    );
    await show(DbAskState.asking);
    expect(
      tester.widget<TuiAskFrame>(find.byType(TuiAskFrame)).waiting,
      isTrue,
    );
    expect(find.text('waiting for you'), findsOneWidget);
    expect(
      find.text('Changes data · about 1,204 rows in orders'),
      findsOneWidget,
    );
    expect(find.textContaining('Estimated by the database'), findsOneWidget);
    expect(
      find.text('Writes always ask, even in Auto or Bypass.'),
      findsOneWidget,
    );
    // Beside each other on one line, not across the card.
    expect(tester.getSize(_button('Allow')).width, lessThan(120));
    await tester.pump(AskGate.settles);
    await tester.tap(_button('Allow'));
    await tester.tap(_button('Deny'));
    expect((allowed, denied), (1, 1));

    await show(DbAskState.asking, impact: '');
    expect(find.text('Changes data'), findsOneWidget);
    expect(find.textContaining('Estimated'), findsNothing);

    await show(DbAskState.asking, read: true);
    expect(
      find.text('Safe mode: allow reading for this agent session?'),
      findsOneWidget,
    );
    expect(find.textContaining('Changes data'), findsNothing);
    expect(find.textContaining('sent to the model'), findsOneWidget);
    expect(
      tester.widget<TuiButton>(_button('Allow')).variant,
      TuiButtonVariant.primary,
    );

    await show(DbAskState.running);
    expect(find.text('running'), findsOneWidget);
    await show(DbAskState.done, result: done);
    expect(find.text('done · 57 ms'), findsOneWidget);
    expect(find.text('1,198 rows updated · 57 ms'), findsOneWidget);
    await tester.tap(_button('Open in Database tab'));
    await show(DbAskState.denied);
    expect(find.text('denied'), findsOneWidget);
    await tester.tap(_button('Open in Database tab'));
    expect(opened, 2);
    await show(DbAskState.denied, read: true);
    expect(find.text('You denied reading. Nothing was sent.'), findsOneWidget);
    expect(_button('Open in Database tab'), findsNothing);

    await show(
      DbAskState.elsewhere,
      outcome: (allowed: true, affected: 1198, error: ''),
    );
    expect(find.text('answered'), findsOneWidget);
    expect(
      find.text('Answered on another device: allowed · 1,198 rows updated'),
      findsOneWidget,
    );
    expect(find.byType(TuiButton), findsNothing);
    await show(
      DbAskState.elsewhere,
      outcome: (allowed: false, affected: null, error: ''),
    );
    expect(find.text('Answered on another device: denied'), findsOneWidget);
    expect(find.byType(TuiButton), findsNothing);
    await show(
      DbAskState.elsewhere,
      outcome: (allowed: true, affected: null, error: 'It may have run.'),
    );
    expect(find.text('Answered on another device: allowed'), findsOneWidget);
    expect(find.text('It may have run.'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsNothing);
    await show(
      DbAskState.elsewhere,
      read: true,
      outcome: (allowed: true, affected: 0, error: ''),
    );
    expect(find.text('Answered on another device: allowed'), findsOneWidget);
    expect(find.textContaining('affected'), findsNothing);
    await show(DbAskState.elsewhere);
    expect(find.text('Answered on another device.'), findsOneWidget);
  });

  testWidgets('a desktop says a failed query on one header line', (
    tester,
  ) async {
    await wide(
      tester,
      DbFailedCard(
        name: 'orders',
        engine: 'postgres',
        env: DbEnvironment.development,
        statement: 'SELECT nope',
        error: 'ERROR: no such column',
        wide: true,
        onOpen: () {},
      ),
    );
    expect(find.text('failed'), findsOneWidget);
    expect(
      tester.getCenter(find.text('DEV')).dy,
      closeTo(tester.getCenter(find.text('orders · postgres')).dy, 6),
    );
  });

  testWidgets('a phone says a write another device allowed on two lines', (
    tester,
  ) async {
    await _pump(
      tester,
      DbAskCard(
        name: 'orders',
        engine: 'postgres',
        env: DbEnvironment.staging,
        statement: 'UPDATE orders SET status = 1',
        state: DbAskState.elsewhere,
        read: false,
        outcome: (allowed: true, affected: 1198, error: ''),
        onAllow: () {},
        onDeny: () {},
        onOpen: () {},
        onCancel: () {},
      ),
    );
    expect(find.text('Answered on another device: allowed'), findsOneWidget);
    expect(find.text('1,198 rows updated'), findsOneWidget);
    expect(find.byType(TuiButton), findsNothing);
  });

  testWidgets('a failed query shows its duration when known and compacts on '
      'phone', (tester) async {
    await wide(
      tester,
      DbFailedCard(
        name: 'orders',
        engine: 'postgres',
        env: DbEnvironment.production,
        statement: 'SELECT * FROM nope',
        error: 'ERROR: relation "nope" does not exist',
        ms: 41,
        wide: true,
        onOpen: () {},
      ),
    );
    expect(find.text('failed in 41 ms'), findsOneWidget);
    expect(find.text('PRODUCTION'), findsOneWidget);

    await _pump(
      tester,
      DbFailedCard(
        name: 'orders',
        engine: 'postgres',
        env: DbEnvironment.staging,
        statement: 'SELECT * FROM nope',
        error: 'ERROR: relation "nope" does not exist',
        ms: 41,
        wide: false,
        onOpen: () {},
      ),
    );
    expect(find.text('failed in 41 ms'), findsOneWidget);
    expect(
      tester.getCenter(find.text('STAGING')).dy,
      greaterThan(tester.getCenter(find.text('orders · postgres')).dy),
    );

    await _pump(
      tester,
      DbFailedCard(
        name: 'orders',
        engine: '',
        env: DbEnvironment.none,
        statement: 'SELECT * FROM nope',
        error: 'ERROR: relation "nope" does not exist',
        onOpen: () {},
      ),
    );
    expect(find.text('orders'), findsOneWidget);
    expect(find.text('orders · '), findsNothing);
  });
}
