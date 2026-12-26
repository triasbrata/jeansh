import 'dart:async';

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/redis.dart';
import 'package:sshbox/src/db/redis_ops.dart';
import 'package:sshbox/src/db/redis_stream.dart';
import 'package:sshbox/src/db/safety/safety_gate.dart' hide SqlDialect;
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/ui/redis/redis_key_panel.dart';
import 'package:sshbox/src/ui/redis/redis_stream_view.dart';
import 'package:sshbox/src/ui/tui.dart';

/// A stream of [n] entries, ids `1000-0` … , with one group of three
/// consumers, one of which holds entries and has been idle a long time.
class _Client implements RedisClient {
  _Client({int n = 250}) {
    for (var i = 0; i < n; i++) {
      entries.add([
        '${1000 + i}-0',
        'job',
        i.isEven ? 'refund' : 'invoice',
        'n',
        '$i',
      ]);
    }
  }

  final entries = <List<String>>[];
  final pendingIds = <String>['1002-0', '1003-0'];
  final sent = <List<String>>[];
  bool failXinfo = false;
  bool groups = true;
  String? xlenError;
  Completer<void>? xlenGate;
  var stuckIdleMs = 47 * 60000;

  @override
  Future<Object?> command(List<String> a) async {
    switch (a.first) {
      case 'XLEN':
        await xlenGate?.future;
        if (xlenError != null) throw DbException(xlenError!);
        return entries.length;
      case 'XRANGE':
        final from = a[2] == '-' ? '0-0' : a[2];
        final count = int.parse(a[5]);
        bool ge(String x, String y) {
          final xs = x.split('-'), ys = y.split('-');
          final c = int.parse(xs[0]).compareTo(int.parse(ys[0]));
          return c != 0
              ? c > 0
              : int.parse(xs[1]) >= int.parse(ys.length > 1 ? ys[1] : '0');
        }

        return [
          for (final e in entries.where((e) => ge(e[0], from)).take(count))
            [e[0], e.sublist(1)],
        ];
      case 'XINFO':
        if (failXinfo) throw const DbException('NOGROUP No such key');
        if (a[1] == 'GROUPS') {
          return groups
              ? [
                  [
                    'name',
                    'workers',
                    'consumers',
                    3,
                    'pending',
                    414,
                    'last-delivered-id',
                    '1002-0',
                  ],
                ]
              : <Object?>[];
        }
        return [
          ['name', 'worker-1', 'pending', 0, 'idle', 400],
          ['name', 'worker-2', 'pending', 2, 'idle', 1100],
          ['name', 'worker-3', 'pending', 412, 'idle', stuckIdleMs],
        ];
      case 'XPENDING':
        return [
          for (final id in pendingIds) [id, 'worker-3', 2820000, 3],
        ];
    }
    throw StateError('unexpected $a');
  }

  @override
  Future<List<Object?>> transaction(List<List<String>> commands) async {
    sent.addAll(commands);
    for (final c in commands) {
      if (c.first == 'XDEL') entries.removeWhere((e) => c.contains(e[0]));
      if (c.first == 'XACK') pendingIds.removeWhere(c.contains);
    }
    return [for (final _ in commands) 1];
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Gate implements DbSafetyGate {
  bool allow = true;
  final checked = <String>[];
  @override
  DbConnection get connection =>
      DbConnection(id: 'c', kind: DbKind.redis, hostId: 'h', port: 6379);
  @override
  DbSafety get safety => const DbSafety();
  @override
  Future<GateResult> check(
    List<PlannedCommand> commands, {
    int? affectedRows,
  }) async {
    checked.addAll([for (final c in commands) c.text]);
    return allow
        ? GateResult.ok
        : const GateResult(GateOutcome.blockedReadOnly, 'Read-only');
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Future<void> _pump(
  WidgetTester t,
  _Client c,
  _Gate g, {
  void Function()? onChanged,
  Size size = const Size(1200, 900),
  bool settle = true,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: RedisStreamView(
          ops: RedisOps(c),
          gate: g,
          keyName: 'jobs',
          onChanged: onChanged ?? () {},
        ),
      ),
    ),
  );
  if (settle) await t.pumpAndSettle();
}

Future<void> _groups(WidgetTester t) async {
  await t.tap(find.text('Consumer groups'));
  await t.pumpAndSettle();
}

void main() {
  group('the reads', () {
    test('XRANGE pages by id and says where the next page starts', () async {
      final ops = RedisOps(_Client());
      final a = await ops.streamPage('jobs', count: 100);
      expect(a.entries, hasLength(100));
      expect(a.entries.first.id, '1000-0');
      expect(a.entries.first.fields, [('job', 'refund'), ('n', '0')]);
      expect(a.next, '1099-1');
      final b = await ops.streamPage('jobs', start: a.next!, count: 100);
      expect(b.entries.first.id, '1100-0');
      final c = await ops.streamPage('jobs', start: '1200-0', count: 100);
      expect(c.entries, hasLength(50));
      expect(c.next, isNull);
      expect(a.entries.first.time, DateTime.utc(1970, 1, 1, 0, 0, 1));
    });

    test(
      'groups, consumers and pending are read from XINFO and XPENDING',
      () async {
        final ops = RedisOps(_Client());
        final g = (await ops.streamGroups('jobs')).single;
        expect(
          (g.name, g.consumers, g.pending, g.lastDelivered),
          ('workers', 3, 414, '1002-0'),
        );
        final cs = await ops.streamConsumers('jobs', 'workers');
        expect(cs.map((c) => (c.name, c.pending)), [
          ('worker-1', 0),
          ('worker-2', 2),
          ('worker-3', 412),
        ]);
        final p = await ops.streamPending('jobs', 'workers');
        expect(p.first.id, '1002-0');
        expect((p.first.consumer, p.first.deliveries), ('worker-3', 3));
      },
    );

    test('the writes are built as the exact commands', () {
      expect(xackCommand('jobs', 'g', ['1-0', '2-0']), [
        'XACK',
        'jobs',
        'g',
        '1-0',
        '2-0',
      ]);
      expect(xclaimCommand('jobs', 'g', 'w2', ['1-0']), [
        'XCLAIM',
        'jobs',
        'g',
        'w2',
        '0',
        '1-0',
      ]);
      expect(xdelCommand('jobs', ['1-0']), ['XDEL', 'jobs', '1-0']);
      expect(nextStreamId('5-9'), '5-10');
      expect(nextStreamId('5'), '5-1');
    });
  });

  group('Entries', () {
    testWidgets('ID and fields as columns, a hundred to a page, paged', (
      t,
    ) async {
      final c = _Client();
      await _pump(t, c, _Gate());
      expect(find.text('id'), findsOneWidget);
      expect(find.text('job'), findsWidgets);
      expect(find.text('1000-0'), findsOneWidget);
      expect(find.text('1100-0'), findsNothing);
      expect(
        t.widget<Text>(find.byKey(const ValueKey('stream-pages'))).data,
        '1 / 3',
      );
      expect(
        t.widget<Text>(find.byKey(const ValueKey('stream-footer'))).data,
        'XRANGE per 100 entries · 250 entries',
      );
      expect(
        t
            .widget<TuiButton>(find.byKey(const ValueKey('stream-prev')))
            .onPressed,
        isNull,
      );
      await t.tap(find.byKey(const ValueKey('stream-next')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('stream-row-1100-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('stream-row-1000-0')), findsNothing);
      expect(
        t.widget<Text>(find.byKey(const ValueKey('stream-pages'))).data,
        '2 / 3',
      );
      await t.tap(find.byKey(const ValueKey('stream-next')));
      await t.pumpAndSettle();
      expect(
        t
            .widget<TuiButton>(find.byKey(const ValueKey('stream-next')))
            .onPressed,
        isNull,
      );
      await t.tap(find.byKey(const ValueKey('stream-prev')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('stream-prev')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('stream-row-1000-0')), findsOneWidget);
    });

    testWidgets('an empty stream says so', (t) async {
      await _pump(t, _Client(n: 0), _Gate());
      expect(find.byKey(const ValueKey('stream-empty')), findsOneWidget);
      expect(find.text('jobs has no entries'), findsOneWidget);
      // One group keeps its place in it.
      expect(
        find.text(
          'Length 0. Consumer groups keep their last delivered ID (1 group).',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('stream-entries')), findsNothing);
    });

    testWidgets('while XRANGE is read, the skeleton names the command', (
      t,
    ) async {
      final c = _Client()..xlenGate = Completer<void>();
      await _pump(t, c, _Gate(), settle: false);
      await t.pump();
      expect(find.byKey(const ValueKey('stream-loading')), findsOneWidget);
      expect(find.text('○ XRANGE jobs - + COUNT 100…'), findsOneWidget);
      c.xlenGate!.complete();
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('stream-loading')), findsNothing);
      expect(find.byKey(const ValueKey('stream-entries')), findsOneWidget);
    });

    testWidgets('a key that is no longer a stream says it changed type', (
      t,
    ) async {
      var changed = 0;
      await _pump(
        t,
        _Client()
          ..xlenError =
              'WRONGTYPE Operation against a key holding the wrong kind of '
              'value',
        _Gate(),
        onChanged: () => changed++,
      );
      expect(find.byKey(const ValueKey('stream-error')), findsOneWidget);
      expect(find.text('jobs changed type'), findsOneWidget);
      expect(find.textContaining('WRONGTYPE'), findsOneWidget);
      expect(find.byKey(const ValueKey('db-error-copy')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('stream-error-refresh')));
      expect(changed, 1);
      expect(find.byKey(const ValueKey('stream-empty')), findsNothing);
    });

    testWidgets('any other failure offers Try again, which reads once more', (
      t,
    ) async {
      final c = _Client()..xlenError = 'LOADING Redis is starting';
      await _pump(t, c, _Gate());
      expect(find.text('The entries could not be read'), findsOneWidget);
      expect(find.text('jobs changed type'), findsNothing);
      c.xlenError = null;
      await t.tap(find.byKey(const ValueKey('stream-error-retry')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('stream-entries')), findsOneWidget);
    });

    testWidgets('on a phone each entry is a card: its id, then its fields on '
        'one line', (t) async {
      await _pump(t, _Client(n: 3), _Gate(), size: const Size(400, 800));
      final card = find.byKey(const ValueKey('stream-row-1001-0'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.text('job invoice · n 1')),
        findsOneWidget,
      );
      // The second tab is named for the width it has.
      expect(find.text('Groups'), findsOneWidget);
      expect(find.text('Consumer groups'), findsNothing);
      // No table header on a phone.
      expect(find.text('id'), findsNothing);
      expect(t.getSize(card).width, greaterThan(360));
    });

    testWidgets('XDEL shows its exact command, wants the ID typed, then goes '
        'through the gate', (t) async {
      final c = _Client(n: 5);
      final g = _Gate();
      var changed = 0;
      await _pump(t, c, g, onChanged: () => changed++);
      await t.tap(find.byKey(const ValueKey('stream-xdel-1001-0')));
      await t.pumpAndSettle();
      expect(
        t
            .widget<SelectableText>(
              find.byKey(const ValueKey('stream-command')),
            )
            .data,
        'XDEL jobs 1001-0',
      );
      // Send waits for the ID.
      Finder send() => find.byKey(const ValueKey('stream-send'));
      expect(t.widget<TuiButton>(send()).onPressed, isNull);
      await t.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('stream-typed')),
          matching: find.byType(TextField),
        ),
        '1002-0',
      );
      await t.pump();
      expect(t.widget<TuiButton>(send()).onPressed, isNull);
      await t.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('stream-typed')),
          matching: find.byType(TextField),
        ),
        '1001-0',
      );
      await t.pump();
      expect(t.widget<TuiButton>(send()).onPressed, isNotNull);
      expect(c.sent, isEmpty);
      await t.tap(send());
      await t.pumpAndSettle();
      expect(g.checked, ['XDEL jobs 1001-0']);
      expect(c.sent, [
        ['XDEL', 'jobs', '1001-0'],
      ]);
      expect(changed, 1);
      // The list was read again without it.
      expect(find.byKey(const ValueKey('stream-row-1001-0')), findsNothing);
      expect(find.byKey(const ValueKey('stream-row-1002-0')), findsOneWidget);
    });

    testWidgets('Cancel sends nothing and asks nothing', (t) async {
      final c = _Client(n: 3);
      final g = _Gate();
      await _pump(t, c, g);
      await t.tap(find.byKey(const ValueKey('stream-xdel-1000-0')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('stream-cancel')));
      await t.pumpAndSettle();
      expect(g.checked, isEmpty);
      expect(c.sent, isEmpty);
    });

    testWidgets('a refusal by the gate sends nothing and leaves the entry', (
      t,
    ) async {
      final c = _Client(n: 3);
      final g = _Gate()..allow = false;
      await _pump(t, c, g);
      await t.tap(find.byKey(const ValueKey('stream-xdel-1000-0')));
      await t.pumpAndSettle();
      await t.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('stream-typed')),
          matching: find.byType(TextField),
        ),
        '1000-0',
      );
      await t.pump();
      await t.tap(find.byKey(const ValueKey('stream-send')));
      await t.pumpAndSettle();
      expect(g.checked, ['XDEL jobs 1000-0']);
      expect(c.sent, isEmpty);
      expect(find.byKey(const ValueKey('stream-row-1000-0')), findsOneWidget);
    });
  });

  group('Consumer groups', () {
    testWidgets('consumers with pending and idle, and the stuck one named', (
      t,
    ) async {
      await _pump(t, _Client(), _Gate());
      await _groups(t);
      expect(
        find.byKey(const ValueKey('stream-consumer-worker-3')),
        findsOneWidget,
      );
      expect(find.text('pending 412'), findsOneWidget);
      expect(find.text('idle 47 min'), findsOneWidget);
      expect(
        t.widget<Text>(find.byKey(const ValueKey('stream-stuck'))).data,
        'worker-3 has held 412 entries for 47 min: the queue is stuck here.',
      );
      expect(
        find.byKey(const ValueKey('stream-pending-1002-0')),
        findsOneWidget,
      );
    });

    testWidgets('a consumer idle only a moment is not called stuck', (t) async {
      final c = _Client()..stuckIdleMs = 20000;
      await _pump(t, c, _Gate());
      await _groups(t);
      expect(find.byKey(const ValueKey('stream-stuck')), findsNothing);
      expect(find.text('idle 20.0 s'), findsOneWidget);
    });

    testWidgets('no groups, and an error, are said', (t) async {
      await _pump(t, _Client()..groups = false, _Gate());
      await _groups(t);
      expect(find.byKey(const ValueKey('stream-no-groups')), findsOneWidget);
      expect(find.text('jobs has no consumer groups'), findsOneWidget);
    });

    testWidgets('a failing XINFO shows its error', (t) async {
      await _pump(t, _Client()..failXinfo = true, _Gate());
      await _groups(t);
      expect(find.textContaining('NOGROUP'), findsOneWidget);
      expect(find.byKey(const ValueKey('db-error-copy')), findsOneWidget);
    });

    testWidgets('XACK shows the exact command and goes through the gate', (
      t,
    ) async {
      final c = _Client();
      final g = _Gate();
      await _pump(t, c, g);
      await _groups(t);
      await t.tap(find.byKey(const ValueKey('stream-xack-1002-0')));
      await t.pumpAndSettle();
      expect(
        t
            .widget<SelectableText>(
              find.byKey(const ValueKey('stream-command')),
            )
            .data,
        'XACK jobs workers 1002-0',
      );
      // No ID to type for an acknowledge.
      expect(find.byKey(const ValueKey('stream-typed')), findsNothing);
      await t.tap(find.byKey(const ValueKey('stream-send')));
      await t.pumpAndSettle();
      expect(g.checked, ['XACK jobs workers 1002-0']);
      expect(c.sent, [
        ['XACK', 'jobs', 'workers', '1002-0'],
      ]);
      expect(find.byKey(const ValueKey('stream-pending-1002-0')), findsNothing);
      expect(
        find.byKey(const ValueKey('stream-pending-1003-0')),
        findsOneWidget,
      );
    });

    testWidgets('XCLAIM asks which consumer, shows the command, and is gated', (
      t,
    ) async {
      final c = _Client();
      final g = _Gate();
      await _pump(t, c, g);
      await _groups(t);
      await t.tap(find.byKey(const ValueKey('stream-xclaim-1003-0')));
      await t.pumpAndSettle();
      // The first consumer that is not the holder is suggested.
      expect(find.text('worker-1'), findsWidgets);
      await t.tap(find.widgetWithText(TuiButton, 'Next'));
      await t.pumpAndSettle();
      expect(
        t
            .widget<SelectableText>(
              find.byKey(const ValueKey('stream-command')),
            )
            .data,
        'XCLAIM jobs workers worker-1 0 1003-0',
      );
      await t.tap(find.byKey(const ValueKey('stream-send')));
      await t.pumpAndSettle();
      expect(g.checked, ['XCLAIM jobs workers worker-1 0 1003-0']);
      expect(c.sent.single, [
        'XCLAIM',
        'jobs',
        'workers',
        'worker-1',
        '0',
        '1003-0',
      ]);
    });

    testWidgets('a refused XACK sends nothing', (t) async {
      final c = _Client();
      final g = _Gate()..allow = false;
      await _pump(t, c, g);
      await _groups(t);
      await t.tap(find.byKey(const ValueKey('stream-xack-1002-0')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('stream-send')));
      await t.pumpAndSettle();
      expect(c.sent, isEmpty);
      expect(
        find.byKey(const ValueKey('stream-pending-1002-0')),
        findsOneWidget,
      );
    });
  });

  testWidgets('in the key panel a write refreshes the header and leaves the '
      'Consumer groups tab open', (t) async {
    final c = _Client();
    final ops = _Ops(c);
    await t.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RedisKeyPanel(
            ops: ops,
            gate: _Gate(),
            keyName: 'jobs',
            dirty: ValueNotifier(false),
            onChanged: () {},
            onGone: ({String? renamedTo}) {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(ops.infos, 1);
    expect(find.byKey(const ValueKey('stream-entries')), findsOneWidget);
    await _groups(t);
    await t.tap(find.byKey(const ValueKey('stream-xack-1002-0')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('stream-send')));
    await t.pumpAndSettle();
    expect(ops.infos, 2);
    // Still the groups tab, with the entry gone from pending.
    expect(find.byKey(const ValueKey('stream-groups')), findsOneWidget);
    expect(find.byKey(const ValueKey('stream-pending-1002-0')), findsNothing);
  });

  // Last: the fonts it loads stay for the rest of the run.
  testWidgets('a consumer row fits the narrowest pane beside the key list', (
    t,
  ) async {
    // The test font is far wider than any the app draws with: the terminal's
    // font for names and counts, Inter for the tabs and buttons.
    for (final (family, file) in const [
      ('monospace', 'jetbrains-mono/JetBrainsMono-Regular.ttf'),
      ('Inter', 'inter/Inter-Regular.ttf'),
      ('Inter', 'inter/Inter-SemiBold.ttf'),
      ('Inter', 'inter/Inter-Bold.ttf'),
    ]) {
      final bytes = File('assets/fonts/$file').readAsBytesSync();
      await (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
    t.view.physicalSize = const Size(1200, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              // A 640 page less the 300 key list and the divider.
              width: 339,
              child: RedisStreamView(
                ops: RedisOps(_Client()),
                gate: _Gate(),
                keyName: 'jobs',
                onChanged: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Consumer groups'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.textContaining('idle '), findsWidgets);
  });
}

class _Ops extends RedisOps {
  _Ops(super.client);
  var infos = 0;
  @override
  Future<RedisKeyInfo> info(String key) async {
    infos++;
    return (type: 'stream', ttlMs: null, bytes: 64, length: 250);
  }
}
