import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/ai/db_identity.dart';
import 'package:sshbox/src/db/ai/db_result.dart';
import 'package:sshbox/src/db/safety/safety_gate.dart';
import 'package:sshbox/src/ui/agent/db_access_cards.dart';
import 'package:sshbox/src/ui/agent/db_result_cards.dart';
import 'package:sshbox/src/ui/agent/permission_card.dart' show AskGate;
import 'package:sshbox/src/ui/tui.dart';

/// The database cards' Allow waits as a permission card's does (#1151): a
/// double click allows one card, never the next one too.

const _phone = Size(390, 1400);
const _wide = Size(900, 1400);

const _orders = DbCardChoice(
  fp: 'o',
  name: 'orders',
  engine: 'postgres',
  via: 'bastion',
  env: DbEnvironment.staging,
);

final _grant = DbGrant.parse(const {
  'fp': 'f',
  'name': 'orders',
  'engine': 'postgres',
  'host': 'db.example.com',
  'database': 'shop',
})!;

/// Each card that asks, saying [allowed] its own number.
final _cards =
    <String, Widget Function(int i, VoidCallback allowed, bool phone)>{
      'a write': (i, allowed, phone) => DbAskCard(
        name: 'orders',
        engine: 'postgres',
        env: DbEnvironment.staging,
        statement: 'UPDATE orders SET a = 1',
        state: DbAskState.asking,
        wide: !phone,
        onAllow: allowed,
        onDeny: () {},
        onCancel: () {},
        onOpen: () {},
      ),
      'the picker': (i, allowed, phone) => DbPickerCard(
        agent: 'main',
        workspace: 'edot',
        host: 'dev-box',
        choices: const [_orders],
        wanted: const {'o'},
        phone: phone,
        onAllow: (_, _) => allowed(),
        onNotNow: () {},
      ),
      'a database set up otherwise': (i, allowed, phone) => DbDiffersCard(
        workspace: 'edot',
        host: 'dev-box',
        granted: _grant,
        here: _grant,
        phone: phone,
        onAllow: allowed,
        onNotNow: () {},
      ),
    };

String _label(String card) =>
    card == 'a database set up otherwise' ? 'Allow this one' : 'Allow';

/// Two of [card], one over the other; an allowed one leaves, so the next
/// takes its place to the pixel.
Future<List<int>> _two(WidgetTester tester, String card, Size size) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final allowed = <int>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, redraw) => SingleChildScrollView(
            child: Column(
              children: [
                for (final i in [1, 2])
                  if (!allowed.contains(i))
                    KeyedSubtree(
                      key: ValueKey(i),
                      child: _cards[card]!(
                        i,
                        () => redraw(() => allowed.add(i)),
                        size == _phone,
                      ),
                    ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return allowed;
}

Future<void> _rest(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(AskGate.settles);
  await tester.pump();
}

void main() {
  for (final card in _cards.keys) {
    for (final (where, size, kind) in [
      ('a computer', _wide, PointerDeviceKind.mouse),
      ('a phone', _phone, PointerDeviceKind.touch),
    ]) {
      testWidgets('$card on $where: two clicks 140 ms apart at one point '
          'allow one', (tester) async {
        final allowed = await _two(tester, card, size);
        await _rest(tester);
        final label = find.text(_label(card)).first;
        final at = tester.getCenter(label);

        await tester.tapAt(at, kind: kind);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        expect(allowed, [1]);
        // The next card's Allow is where the first one's was.
        expect(tester.getCenter(find.text(_label(card))), at);
        await tester.tapAt(at, kind: kind);
        await tester.pump();
        expect(allowed, [1], reason: 'the second click allowed the next card');

        // Seen for long enough, it is allowed.
        await _rest(tester);
        await tester.tapAt(at, kind: kind);
        await tester.pump();
        expect(allowed, [1, 2]);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('$card: a click as it arrives does nothing and reads as not '
        'ready', (tester) async {
      final allowed = await _two(tester, card, _wide);
      TuiButton button() => tester.widget<TuiButton>(
        find
            .byWidgetPredicate((w) => w is TuiButton && w.label == _label(card))
            .first,
      );
      expect(button().unready, isFalse);
      await tester.tap(find.text(_label(card)).first);
      await tester.pump();
      expect(allowed, isEmpty);
      expect(button().unready, isTrue);
      await _rest(tester);
      expect(button().unready, isFalse);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Deny and Not now answer at once', (tester) async {
    var said = 0;
    for (final (button, card) in [
      (
        'Deny',
        DbAskCard(
          name: 'orders',
          engine: 'postgres',
          env: DbEnvironment.none,
          statement: 'DELETE FROM orders',
          state: DbAskState.asking,
          onAllow: () {},
          onDeny: () => said++,
          onCancel: () {},
          onOpen: () {},
        ),
      ),
      (
        'Not now',
        DbPickerCard(
          agent: 'main',
          workspace: 'edot',
          host: 'dev-box',
          choices: const [_orders],
          onAllow: (_, _) {},
          onNotNow: () => said++,
        ),
      ),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(body: SingleChildScrollView(child: card)),
        ),
      );
      await tester.tap(find.text(button));
      await tester.pumpWidget(const SizedBox());
    }
    expect(said, 2);
  });

  testWidgets('a write asked again waits again', (tester) async {
    var allowed = 0;
    Future<void> show(DbAskState state) => tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: SingleChildScrollView(
            child: DbAskCard(
              name: 'orders',
              engine: 'postgres',
              env: DbEnvironment.none,
              statement: 'DELETE FROM orders',
              state: state,
              onAllow: () => allowed++,
              onDeny: () {},
              onCancel: () {},
              onOpen: () {},
            ),
          ),
        ),
      ),
    );
    await show(DbAskState.asking);
    await _rest(tester);
    // Safe mode asked, and was closed: back to asking.
    await show(DbAskState.allowed);
    await show(DbAskState.asking);
    await tester.tap(find.text('Allow'));
    await tester.pump();
    expect(allowed, 0);
    await _rest(tester);
    await tester.tap(find.text('Allow'));
    expect(allowed, 1);
    await tester.pumpWidget(const SizedBox());
  });
}
