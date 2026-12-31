// Database UI P2 (#530) as a real app on the Linux job: MongoDB's Schema tab
// and per-stage preview, and the Redis stream viewer, through the job's own
// sshd and the dbe2e-* containers. Each test is a 2x2.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/safety/safety_settings.dart';
import 'package:sshbox/src/ui/tui.dart' show TuiBlock, TuiButton, TuiField;

import 'db_ui_support.dart';

Future<String> redisCli(List<String> args) async =>
    ((await Process.run('docker', [
              'exec',
              'dbe2e-redis',
              'redis-cli',
              ...args,
            ])).stdout
            as String)
        .trim();

Future<void> mongosh(String js) => Process.run('docker', [
  'exec',
  'dbe2e-mongo',
  'mongosh',
  '--quiet',
  '--eval',
  js,
]);

/// 20 users: email missing on 2, plan free on 14 and pro on 6, createdAt a
/// date on 19 and a string on 1.
const _seedUsers = '''
const s = db.getSiblingDB('shop');
s.users.drop(); s.empty.drop(); s.createCollection('empty');
const d = [];
for (let i = 1; i <= 20; i++) {
  const u = {name: 'U' + i, plan: i <= 14 ? 'free' : 'pro', visits: NumberInt(i),
             createdAt: i == 1 ? 'yesterday' : new Date('2026-01-' + (i < 10 ? '0' + i : i) + 'T00:00:00Z')};
  if (i % 10 != 0) u.email = 'u' + i + '@x.id';
  d.push(u);
}
s.users.insertMany(d);
s.orders.deleteMany({});
const o = [];
for (let i = 1; i <= 60; i++) o.push({n: i, status: i % 2 ? 'done' : 'pending', total: NumberInt(i * 10)});
s.orders.insertMany(o);
''';

Future<void> openMongo(WidgetTester tester, String collection) async {
  await mongosh(_seedUsers);
  await dbLaunchWith(tester, [
    (
      dbConn('mg', DbKind.mongo, 57017, database: 'admin', name: 'Mongo p2'),
      '',
    ),
  ], 'Mongo p2');
  await dbUntil(
    tester,
    () => dbOn(find.byKey(const ValueKey('mongo-db-shop'))),
    'the databases',
  );
  final coll = find.byKey(ValueKey('mongo-coll-shop.$collection'));
  for (var j = 0; j < 20 && !dbOn(coll); j++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  for (var i = 0; i < 4 && !dbOn(coll); i++) {
    await tester.tap(find.byKey(const ValueKey('mongo-db-shop')));
    for (var j = 0; j < 20 && !dbOn(coll); j++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
  await dbTap(tester, coll, 'the $collection collection');
}

Finder _tab(String label) => find.widgetWithText(TuiButton, label);

const _entries = 120;

Future<void> seedStream() async {
  await redisCli(['DEL', 'jobsq']);
  final script = StringBuffer();
  for (var i = 1; i <= _entries; i++) {
    script.writeln(
      'XADD jobsq 1700000000000-$i job ${i.isEven ? 'refund' : 'invoice'} n $i',
    );
  }
  script
    ..writeln('XGROUP CREATE jobsq workers 0')
    ..writeln('XREADGROUP GROUP workers worker-1 COUNT 3 STREAMS jobsq >')
    ..writeln('XREADGROUP GROUP workers worker-2 COUNT 2 STREAMS jobsq >');
  final p = await Process.start('docker', [
    'exec',
    '-i',
    'dbe2e-redis',
    'redis-cli',
  ]);
  p.stdin.write(script);
  await p.stdin.close();
  await p.exitCode;
}

Future<void> openStream(WidgetTester tester, {DbSafety? safety}) async {
  await seedStream();
  await dbLaunchWith(tester, [
    (
      dbConn(
        'r',
        DbKind.redis,
        dbRedisPort,
        database: '0',
        name: 'Redis p2',
        safety: safety ?? const DbSafety(),
      ),
      '',
    ),
  ], 'Redis p2');
  await dbUntil(tester, () => dbOn(dbHas('jobsq', exact: true)), 'the keys');
  await dbTap(tester, dbHas('jobsq', exact: true), 'the stream key');
  await dbUntil(
    tester,
    () => dbOn(find.byKey(const ValueKey('stream-entries'))),
    'the entries',
  );
}

Future<void> typeInto(WidgetTester tester, Finder field, String text) async {
  await tester.enterText(field, text);
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // ---- MongoDB schema analysis (DB-DOC-08) -----------------------------------
  dbTest('Mongo schema: types, values and missing from a sample; a slice '
      'fills the filter and finds exactly those', (tester) async {
    await openMongo(tester, 'users');
    await dbTap(tester, _tab('Schema'), 'the Schema tab');
    await dbUntil(
      tester,
      () => dbOn(find.byKey(const ValueKey('schema-report'))),
      'the report',
    );
    expect(dbOn(dbHas('Sample of 20 random documents')), isTrue);
    expect(dbOn(dbHas('missing 10%')), isTrue);
    expect(dbOn(dbHas('"free" 70%')), isTrue);
    expect(dbOn(dbHas('"pro" 30%')), isTrue);
    expect(dbOn(dbHas('date 95%')), isTrue);
    // The opposite: no error, no empty message.
    expect(dbOn(find.byKey(const ValueKey('schema-error'))), isFalse);
    expect(dbOn(find.byKey(const ValueKey('schema-empty'))), isFalse);
    await dbTap(
      tester,
      find.byKey(const ValueKey('schema-email-missing')),
      'email missing',
    );
    // Back on Documents with the filter, finding the two that lack it.
    await dbUntil(
      tester,
      () => dbOn(find.byKey(const ValueKey('mongo-range'))),
      'the documents',
    );
    await dbUntil(
      tester,
      () =>
          (find.byKey(const ValueKey('mongo-range')).evaluate().first.widget
                  as Text)
              .data!
              .startsWith('1–2'),
      'two documents',
    );
    expect(dbOn(find.byKey(const ValueKey('schema-report'))), isFalse);
    expect(dbOn(dbHas(r'$exists')), isTrue);
  });

  dbTest('Mongo schema: an empty collection says so, and shows no bars', (
    tester,
  ) async {
    await openMongo(tester, 'empty');
    await dbTap(tester, _tab('Schema'), 'the Schema tab');
    await dbUntil(
      tester,
      () => dbOn(find.byKey(const ValueKey('schema-empty'))),
      'the empty message',
    );
    expect(dbOn(find.byKey(const ValueKey('schema-report'))), isFalse);
    expect(dbOn(find.byKey(const ValueKey('schema-error'))), isFalse);
  });

  // ---- Aggregation builder with previews (DB-DOC-10) -------------------------
  dbTest('Mongo aggregate: each stage shows how many documents it gives, '
      'turned off it drops out, a failing stage shows its error', (
    tester,
  ) async {
    await openMongo(tester, 'orders');
    await dbTap(tester, _tab('Aggregate'), 'the Aggregate tab');
    Finder stage(int n) => find.descendant(
      of: find.byWidgetPredicate((w) => w is TuiField && w.label == 'Stage $n'),
      matching: find.byType(TextField),
    );
    Future<void> add(String json, int n) async {
      await dbTap(
        tester,
        find.byKey(const ValueKey('mongo-add-stage')),
        'Add stage',
      );
      await dbTap(tester, dbHas(r'$match', exact: true).last, 'the template');
      await typeInto(tester, stage(n), json);
    }

    await add(r'{"$match": {"status": "done"}}', 1);
    await dbUntil(tester, () => dbOn(dbHas('→ 20+ docs')), 'stage 1');
    await add(r'{"$limit": 5}', 2);
    await dbUntil(tester, () => dbOn(dbHas('→ 5 docs')), 'stage 2');
    expect(dbOn(dbHas('failed')), isFalse);
    expect(dbOn(dbHas('STAGE 2 RESULT')), isTrue);

    // Stage 2 off: it drops out, stage 1 still gives its 20 (a preview reads 20 at most).
    await dbTap(
      tester,
      find.byKey(const ValueKey('stage-on-1')),
      'stage 2 off',
    );
    await dbUntil(
      tester,
      () => dbOn(dbHas('Off: left out of the pipeline.')),
      'stage 2 off',
    );
    expect(dbOn(dbHas('→ 20+ docs')), isTrue);
    await dbTap(tester, find.byKey(const ValueKey('stage-on-1')), 'stage 2 on');
    await dbUntil(tester, () => dbOn(dbHas('→ 5 docs')), 'stage 2 on');
    expect(dbOn(dbHas('Off: left out')), isFalse);

    // A stage the server refuses: its own error; the one after is not run.
    await add(r'{"$nope": 1}', 3);
    await dbUntil(
      tester,
      () => dbOn(find.byKey(const ValueKey('stage-why-2'))),
      'the stage error',
    );
    expect(dbOn(dbHas(r'$nope')), isTrue);
    // The panel names the failed stage and says what did not run; the green
    // case above never shows it.
    expect(dbOn(dbHas('Stage 3 failed')), isTrue);
    expect(dbOn(find.byKey(const ValueKey('stage-failed'))), isTrue);
    await add(r'{"$limit": 2}', 4);
    await dbUntil(tester, () => dbOn(dbHas('not run')), 'the stage after');
    expect(dbOn(dbHas('→ 2 docs')), isFalse);
  });

  // ---- Query history and suggestions (DB-DOC-04) -----------------------------
  dbTest('Mongo history: what ran is kept per collection, a card fills the '
      'bar and a second tap runs it; suggestions narrow by the typed text', (
    tester,
  ) async {
    await openMongo(tester, 'orders');
    final filter = find.descendant(
      of: find.byWidgetPredicate((w) => w is TuiField && w.label == 'Filter'),
      matching: find.byType(TextField),
    );
    String typed() => (tester.widget<TextField>(filter).controller!.text);
    String range() =>
        (find.byKey(const ValueKey('mongo-range')).evaluate().first.widget
                as Text)
            .data!;
    Future<void> find_(String json) async {
      // A click into the bar first, as a person does: Find had the focus.
      await tester.tap(filter);
      await tester.pump(const Duration(milliseconds: 300));
      await typeInto(tester, filter, json);
      expect(typed(), json, reason: 'the bar holds what was typed');
      await dbTap(tester, find.byKey(const ValueKey('mongo-find')), 'find');
      await dbUntil(
        tester,
        () => dbOn(find.byKey(const ValueKey('mongo-range'))),
        'the documents',
      );
    }

    await find_('{"status":"pending"}');
    await find_('{"n":{"\$gt":50}}');
    await dbUntil(tester, () => range().startsWith('1–10'), 'ten documents');

    // The panel lists both, newest first, with the collection in its title.
    await dbTap(tester, find.byKey(const ValueKey('mongo-history')), 'History');
    expect(dbOn(dbHas('Queries in shop.orders')), isTrue);
    expect(dbOn(dbHas('just now')), isTrue);
    expect(dbOn(find.byKey(const ValueKey('history-empty'))), isFalse);
    final cards = find.byWidgetPredicate(
      (w) => w is TuiBlock && w.key.toString().contains('history-card-'),
    );
    expect(cards.evaluate().length, greaterThanOrEqualTo(2));
    // The card of the pending query, found by what it shows.
    final pendingCard = find.ancestor(
      of: find.byWidgetPredicate(
        (w) =>
            w is RichText &&
            w.text.toPlainText().contains('"status": "pending"'),
      ),
      matching: cards,
    );
    expect(
      pendingCard.evaluate().length,
      1,
      reason:
          'cards: ${[for (final e in cards.evaluate()) e.widget.key].join(' ')}',
    );
    // The older card (pending) fills the bar on one tap and does not run.
    final olderRange = range();
    await tester.ensureVisible(pendingCard);
    await tester.pump(const Duration(milliseconds: 300));
    await dbTap(tester, pendingCard, 'the older card');
    expect(typed(), '{"status":"pending"}');
    expect(range(), olderRange, reason: 'one tap only fills');
    // A second tap runs it: thirty pending-or-done documents is a page of 25.
    await tester.ensureVisible(pendingCard);
    await dbTap(tester, pendingCard, 'the same card');
    await dbUntil(tester, () => range().startsWith('1–25'), 'its documents');
    expect(dbOn(find.byKey(const ValueKey('history-title'))), isFalse);

    // Suggestions: cleared, the field offers both; typed, it narrows.
    await tester.tap(filter);
    await typeInto(tester, filter, '');
    expect(dbOn(find.byKey(const ValueKey('suggestions'))), isTrue);
    expect(dbOn(dbHas('{ status: "pending" }', exact: true)), isTrue);
    expect(dbOn(dbHas('{ n: { \$gt: 50 } }', exact: true)), isTrue);
    await typeInto(tester, filter, '{"sta');
    expect(dbOn(dbHas('{ status: "pending" }', exact: true)), isTrue);
    expect(dbOn(dbHas('{ n: { \$gt: 50 } }', exact: true)), isFalse);
    await typeInto(tester, filter, 'zzz');
    expect(dbOn(find.byKey(const ValueKey('suggestions'))), isFalse);

    // Another collection has none of them.
    await dbTap(
      tester,
      find.byKey(const ValueKey('mongo-coll-shop.users')),
      'the users collection',
    );
    await dbTap(tester, find.byKey(const ValueKey('mongo-history')), 'History');
    expect(dbOn(dbHas('Queries in shop.users')), isTrue);
    expect(dbOn(find.byKey(const ValueKey('history-empty'))), isTrue);
    expect(dbOn(dbHas('{ status: "pending" }', exact: true)), isFalse);
  });

  // ---- Redis stream viewer (DB-REDIS-09) -------------------------------------
  dbTest('Redis stream: entries with ID and fields, 100 to a page, paged', (
    tester,
  ) async {
    await openStream(tester);
    expect(dbOn(dbHas('1700000000000-1', exact: true)), isTrue);
    expect(dbOn(dbHas('refund', exact: true)), isTrue);
    expect(dbOn(dbHas('1 / 2', exact: true)), isTrue);
    expect(dbOn(dbHas('XRANGE per 100 entries · 120 entries')), isTrue);
    expect(
      dbOn(find.byKey(const ValueKey('stream-row-1700000000000-101'))),
      isFalse,
    );
    await tester.tap(find.byKey(const ValueKey('stream-next')));
    await dbUntil(
      tester,
      () => dbOn(find.byKey(const ValueKey('stream-row-1700000000000-101'))),
      'page 2',
    );
    expect(dbOn(dbHas('2 / 2', exact: true)), isTrue);
    expect(
      dbOn(find.byKey(const ValueKey('stream-row-1700000000000-1'))),
      isFalse,
    );
    // The last page has no next.
    expect(
      tester
          .widget<TuiButton>(find.byKey(const ValueKey('stream-next')))
          .onPressed,
      isNull,
    );
  });

  dbTest('Redis stream: XDEL shows its command and wants the ID typed; '
      'Cancel and a wrong ID delete nothing', (tester) async {
    await openStream(tester);
    const id = '1700000000000-2';
    final xdel = find.byKey(const ValueKey('stream-xdel-$id'));
    final send = find.byKey(const ValueKey('stream-send'));
    final typed = find.descendant(
      of: find.byKey(const ValueKey('stream-typed')),
      matching: find.byType(TextField),
    );
    await dbTap(tester, xdel, 'XDEL');
    await dbUntil(tester, () => dbOn(dbHas('XDEL jobsq $id')), 'the command');
    expect(tester.widget<TuiButton>(send).onPressed, isNull);
    await typeInto(tester, typed, '1700000000000-3');
    expect(tester.widget<TuiButton>(send).onPressed, isNull);
    await dbTap(tester, find.byKey(const ValueKey('stream-cancel')), 'Cancel');
    expect(await redisCli(['XLEN', 'jobsq']), '$_entries');
    // The right ID sends it.
    await dbTap(tester, xdel, 'XDEL again');
    await typeInto(tester, typed, id);
    expect(tester.widget<TuiButton>(send).onPressed, isNotNull);
    await tester.tap(send);
    await dbUntil(
      tester,
      () => !dbOn(find.byKey(ValueKey('stream-row-$id'))),
      'the entry gone',
    );
    expect(await redisCli(['XLEN', 'jobsq']), '${_entries - 1}');
    expect(await redisCli(['XRANGE', 'jobsq', id, id]), isEmpty);
    expect(
      dbOn(find.byKey(const ValueKey('stream-row-1700000000000-1'))),
      isTrue,
    );
  });

  dbTest('Redis stream: groups show consumers and pending; XACK clears an '
      'entry, XCLAIM gives it to another consumer', (tester) async {
    await openStream(tester);
    await dbTap(
      tester,
      dbHas('Consumer groups', exact: true),
      'the groups tab',
    );
    await dbUntil(
      tester,
      () => dbOn(find.byKey(const ValueKey('stream-consumer-worker-1'))),
      'the consumers',
    );
    expect(dbOn(dbHas('pending 3', exact: true)), isTrue);
    expect(dbOn(dbHas('pending 2', exact: true)), isTrue);
    expect(dbOn(find.byKey(const ValueKey('stream-stuck'))), isFalse);
    final pending = (await redisCli([
      'XPENDING',
      'jobsq',
      'workers',
      '-',
      '+',
      '10',
    ])).split('\n');
    expect(pending.where((l) => l.startsWith('1700000000000-')), hasLength(5));

    // XACK 1700000000000-1.
    await dbTap(
      tester,
      find.byKey(const ValueKey('stream-xack-1700000000000-1')),
      'XACK',
    );
    await dbUntil(
      tester,
      () => dbOn(dbHas('XACK jobsq workers 1700000000000-1')),
      'the command',
    );
    await tester.tap(find.byKey(const ValueKey('stream-send')));
    await dbUntil(
      tester,
      () => !dbOn(find.byKey(const ValueKey('stream-pending-1700000000000-1'))),
      'it acknowledged',
    );
    expect(await redisCli(['XPENDING', 'jobsq', 'workers']), startsWith('4'));
    expect(
      dbOn(find.byKey(const ValueKey('stream-pending-1700000000000-2'))),
      isTrue,
    );

    // XCLAIM 1700000000000-2 (worker-1's) to worker-2.
    await dbTap(
      tester,
      find.byKey(const ValueKey('stream-xclaim-1700000000000-2')),
      'XCLAIM',
    );
    await dbUntil(tester, () => dbOn(dbHas('Consumer that takes it')), 'who');
    await dbTap(tester, dbButton('Next'), 'Next');
    await dbUntil(
      tester,
      () => dbOn(dbHas('XCLAIM jobsq workers worker-2 0 1700000000000-2')),
      'the command',
    );
    await tester.tap(find.byKey(const ValueKey('stream-send')));
    await dbUntil(
      tester,
      () => !dbOn(find.byKey(const ValueKey('stream-send'))),
      'it closing',
    );
    final owner = await redisCli([
      'XPENDING',
      'jobsq',
      'workers',
      '1700000000000-2',
      '1700000000000-2',
      '1',
    ]);
    expect(owner, contains('worker-2'));
    expect(owner, isNot(contains('worker-1')));
  });

  dbTest('Redis stream, Production: XDEL is refused by read-only and the '
      'entry stays; a plain connection deletes it', (tester) async {
    await openStream(
      tester,
      safety: DbSafety.defaultsFor(DbEnvironment.production),
    );
    const id = '1700000000000-4';
    await dbTap(tester, find.byKey(const ValueKey('stream-xdel-$id')), 'XDEL');
    await typeInto(
      tester,
      find.descendant(
        of: find.byKey(const ValueKey('stream-typed')),
        matching: find.byType(TextField),
      ),
      id,
    );
    await tester.tap(find.byKey(const ValueKey('stream-send')));
    await dbUntil(
      tester,
      () => dbOn(dbButton('keep read-only')),
      'the read-only question',
    );
    await dbTap(tester, dbButton('keep read-only'), 'Keep read-only');
    await dbUntil(
      tester,
      () => !dbOn(dbButton('keep read-only')),
      'it closing',
    );
    expect(await redisCli(['XLEN', 'jobsq']), '$_entries');
    expect(dbOn(find.byKey(ValueKey('stream-row-$id'))), isTrue);
  });
}
