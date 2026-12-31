import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/ai/db_identity.dart';
import 'package:sshbox/src/db/safety/safety_gate.dart';
import 'package:sshbox/src/ui/agent/db_access_cards.dart';
import 'package:sshbox/src/ui/agent/permission_card.dart' show AskGate;
import 'package:sshbox/src/ui/tui.dart';

const _orders = DbCardChoice(
  fp: 'o',
  name: 'orders',
  engine: 'postgres',
  via: 'bastion-staging',
  env: DbEnvironment.staging,
);
const _auth = DbCardChoice(
  fp: 'a',
  name: 'auth',
  engine: 'postgres',
  via: 'dev-box',
  env: DbEnvironment.development,
);
const _prod = DbCardChoice(
  fp: 'p',
  name: 'orders-prod',
  engine: 'postgres',
  via: 'prod-api',
  env: DbEnvironment.production,
);
const _legacy = DbCardChoice(
  fp: 'l',
  name: 'legacy',
  engine: 'mysql',
  via: 'dev-box',
  env: DbEnvironment.none,
  never: true,
);

/// Ten more, to need the search.
final _many = [
  _orders,
  _auth,
  _prod,
  for (var i = 0; i < 10; i++)
    DbCardChoice(
      fp: 'x$i',
      name: 'extra$i',
      engine: 'redis',
      via: 'dev-box',
      env: DbEnvironment.none,
    ),
];

Finder _choice(String fp) => find.byKey(ValueKey('db-choice-$fp'));
Finder _button(String label) =>
    find.byWidgetPredicate((w) => w is TuiButton && w.label == label);
bool _enabled(WidgetTester tester, String label) =>
    tester.widget<TuiButton>(_button(label)).onPressed != null;
bool _ticked(WidgetTester tester, String fp) =>
    tester.widget<TuiCheckboxRow>(_choice(fp)).value!;

/// The list's rows are whole: each in view ends in view, and the last one ends
/// where the list does.
void _wholeRows(WidgetTester tester, int rows) {
  final list = tester.getRect(find.byType(ListView));
  final shown = [
    for (final row in find.byType(TuiCheckboxRow).evaluate())
      tester.getRect(find.byWidget(row.widget)),
  ].where((r) => r.top < list.bottom - 0.5).toList();
  expect(shown, hasLength(rows));
  for (final row in shown) {
    expect(row.height, shown.first.height);
  }
  expect(shown.last.bottom, moreOrLessEquals(list.bottom));
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(900, 1400),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  // Past the wait before an Allow counts.
  await tester.pump(AskGate.settles);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  (Set<String>, bool)? allowed;
  var notNow = 0;
  setUp(() {
    allowed = null;
    notNow = 0;
  });

  DbPickerCard picker(
    List<DbCardChoice> choices, {
    Set<String> wanted = const {},
    List<String> already = const [],
    bool phone = false,
  }) => DbPickerCard(
    agent: 'backend',
    workspace: 'edot',
    host: 'dev-box',
    choices: choices,
    wanted: wanted,
    already: already,
    phone: phone,
    onAllow: (fps, whole) => allowed = (fps, whole),
    onNotNow: () => notNow++,
  );

  testWidgets('the picker ticks what was asked, hides Never, and gives what '
      'was ticked for this agent', (tester) async {
    await _pump(
      tester,
      picker([_orders, _auth, _prod, _legacy], wanted: {'o'}),
    );
    expect(find.text('Let backend use a database?'), findsOneWidget);
    expect(
      find.textContaining('Passwords stay on this device'),
      findsOneWidget,
    );
    expect(find.text('via bastion-staging'), findsOneWidget);
    expect(find.text('STAGING'), findsOneWidget);
    expect(find.text('DEV'), findsOneWidget);
    expect(find.text('PRODUCTION'), findsOneWidget);
    expect(_choice('l'), findsNothing);
    expect(find.byKey(const ValueKey('db-search')), findsNothing);
    expect(_ticked(tester, 'o'), isTrue);
    expect(_ticked(tester, 'a'), isFalse);
    expect(find.byKey(const ValueKey('db-production-note')), findsNothing);
    expect(
      find.text(
        'Your choice is saved on dev-box (your server), not on a Wren '
        'server.',
      ),
      findsOneWidget,
    );

    await _tap(tester, _choice('p'));
    expect(
      find.text(
        'orders-prod is production. Claude will be able to read its data.',
      ),
      findsOneWidget,
    );
    await _tap(tester, _button('Allow'));
    expect(allowed!.$1, {'o', 'p'});
    expect(allowed!.$2, isFalse);
  });

  testWidgets('Allow waits for a tick, the workspace can be chosen, and Not '
      'now says so', (tester) async {
    await _pump(tester, picker([_orders, _auth]));
    expect(_enabled(tester, 'Allow'), isFalse);
    await _tap(tester, _choice('a'));
    expect(_enabled(tester, 'Allow'), isTrue);
    await _tap(tester, _choice('a'));
    expect(_enabled(tester, 'Allow'), isFalse);
    await _tap(tester, _choice('a'));
    await _tap(tester, find.text('This workspace (edot)'));
    await _tap(tester, _button('Allow'));
    expect(allowed!.$2, isTrue);
    await _tap(tester, find.text('This agent'));
    await _tap(tester, _button('Allow'));
    expect(allowed!.$2, isFalse);
    await _tap(tester, _button('Not now'));
    expect(notNow, 1);
  });

  testWidgets('one more connection asks to be allowed too', (tester) async {
    await _pump(
      tester,
      picker([_auth], wanted: {'a'}, already: ['orders · postgres']),
    );
    expect(find.text('Also allow auth · postgres?'), findsOneWidget);
    expect(
      find.text('backend can already use orders · postgres.'),
      findsOneWidget,
    );
    await _tap(tester, _button('Allow'));
    expect(allowed!.$1, {'a'});
  });

  testWidgets('past five there is a search, the ticked stay on top, and the '
      'rest scrolls', (tester) async {
    await _pump(tester, picker(_many, wanted: {'x9'}));
    expect(find.text('1 selected of 13 connections.'), findsOneWidget);
    expect(find.text('8 more — scroll'), findsOneWidget);
    expect(
      tester.getTopLeft(_choice('x9')).dy,
      lessThan(tester.getTopLeft(_choice('o')).dy),
    );
    await tester.enterText(find.byKey(const ValueKey('db-search')), 'bastion');
    await tester.pumpAndSettle();
    expect(_choice('x9'), findsOneWidget, reason: 'ticked');
    expect(_choice('o'), findsOneWidget);
    expect(_choice('a'), findsNothing);
    expect(find.textContaining('more — scroll'), findsNothing);
  });

  for (final (where, phone, size, rows, scale) in [
    ('a computer', false, const Size(900, 1400), 5, 1.0),
    ('a phone', true, const Size(390, 900), 4, 1.0),
    ('large text', false, const Size(900, 1400), 5, 1.3),
  ]) {
    testWidgets('on $where the list ends on a whole row', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _pump(
        tester,
        picker(_many, wanted: {'o'}, phone: phone),
        size: size,
      );
      _wholeRows(tester, rows);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the picker is the card of a question, drawn with the shared '
      'search box, rows, badges and block', (tester) async {
    await _pump(tester, picker(_many, wanted: {'p'}));
    final frame = tester.widget<TuiAskFrame>(find.byType(TuiAskFrame));
    expect(frame.waiting, isTrue);
    expect(find.byType(TuiSearchBox), findsOneWidget);
    expect(find.byType(TuiRadioRow), findsNWidgets(2));
    expect(
      [
        for (final badge in tester.widgetList<TuiBadge>(find.byType(TuiBadge)))
          (badge.label, badge.tone),
      ],
      [
        ('PRODUCTION', TuiTextTone.red),
        ('STAGING', TuiTextTone.yellow),
        ('DEV', TuiTextTone.green),
      ],
    );
    expect(
      find.ancestor(
        of: find.textContaining('is production'),
        matching: find.byType(TuiBlock),
      ),
      findsOneWidget,
    );
  });

  testWidgets('on a phone: four rows, short words, two wide buttons', (
    tester,
  ) async {
    await _pump(
      tester,
      picker(_many, wanted: {'p', 'o'}, phone: true),
      size: const Size(390, 900),
    );
    expect(find.text('9 more — scroll'), findsOneWidget);
    expect(find.text('This workspace'), findsOneWidget);
    expect(find.text('Allow for'), findsNothing);
    expect(
      find.text('orders-prod is production. Claude reads its data.'),
      findsOneWidget,
    );
    for (final label in ['Not now', 'Allow']) {
      expect(tester.getSize(_button(label)).height, 44);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('two production databases are named together, and a phone says '
      'who only results go back to', (tester) async {
    const billing = DbCardChoice(
      fp: 'b',
      name: 'billing',
      engine: 'mysql',
      via: 'prod-api',
      env: DbEnvironment.production,
    );
    await _pump(
      tester,
      picker([_prod, billing], wanted: {'p', 'b'}, phone: true),
      size: const Size(390, 900),
    );
    expect(
      find.text(
        'orders-prod and billing are production. Claude reads their data.',
      ),
      findsOneWidget,
    );
    expect(
      find.text('Passwords stay on this device; only results go back.'),
      findsOneWidget,
    );
  });

  testWidgets('the notes: not allowed offers the picker again, not connected '
      'offers nothing', (tester) async {
    var chosen = 0;
    await _pump(
      tester,
      Column(
        children: [
          DbNoticeCard.notAllowed(
            agent: 'backend',
            connection: 'orders · postgres',
            onChoose: () => chosen++,
          ),
          const DbNoticeCard.notConnected(),
        ],
      ),
    );
    expect(
      find.text("backend can't use orders · postgres. Nothing was sent."),
      findsOneWidget,
    );
    expect(find.text('Wren is not connected'), findsOneWidget);
    expect(find.byType(TuiButton), findsOneWidget);
    // Neither waits for an answer: a quiet card, not a question's.
    expect(
      tester
          .widgetList<TuiAskFrame>(find.byType(TuiAskFrame))
          .map((f) => f.waiting),
      [false, false],
    );
    await _tap(tester, _button('Choose databases…'));
    expect(chosen, 1);
  });

  group('the access list', () {
    final grants = DbGrants(
      agents: const {
        't1': [
          DbGrant(
            fp: 'o',
            name: 'orders',
            engine: 'postgres',
            env: DbEnvironment.staging,
          ),
          DbGrant(
            fp: 'gone',
            name: 'sessions',
            engine: 'redis',
            env: DbEnvironment.development,
            host: 'cache.internal',
          ),
        ],
      },
    );
    final revoked = <(String, String?)>[];
    Set<String>? added;
    setUp(() {
      revoked.clear();
      added = null;
    });

    DbAccessList list(DbGrants grants, {bool phone = false}) => DbAccessList(
      host: 'dev-box',
      grants: grants,
      choices: const [_orders, _auth, _prod, _legacy],
      agentName: (tab) => tab == 't1' ? 'backend' : tab,
      onAllow: (fps) => added = fps,
      onRevoke: (fp, tab) => revoked.add((fp, tab)),
      phone: phone,
    );

    testWidgets('one agent\'s grants are listed with who and via, and '
        'revoked', (tester) async {
      await _pump(tester, list(grants));
      expect(find.text('Nothing allowed for every agent.'), findsOneWidget);
      expect(find.text('ONLY ONE AGENT'), findsOneWidget);
      expect(find.byType(TuiSectionLabel), findsNWidgets(2));
      expect(find.text('backend'), findsNWidgets(2));
      expect(find.text('via bastion-staging'), findsOneWidget);
      // Not on this device: the address the grant holds.
      expect(find.text('via cache.internal'), findsOneWidget);
      await _tap(tester, _button('Revoke').first);
      expect(revoked, [('o', 't1')]);
    });

    testWidgets('adding allows for the workspace; Never cannot be ticked and '
        'production warns', (tester) async {
      await _pump(tester, list(grants));
      expect(_choice('a'), findsNothing);
      await _tap(tester, _button('+ Add connection'));
      for (final shown in ['dev-box', 'DEV']) {
        expect(
          find.descendant(of: _choice('a'), matching: find.text(shown)),
          findsOneWidget,
        );
      }
      expect(find.text('Never on this device'), findsOneWidget);
      await _tap(tester, _choice('l'));
      expect(_enabled(tester, 'Allow for workspace'), isFalse);
      await _tap(tester, _choice('a'));
      await _tap(tester, _choice('p'));
      expect(find.byKey(const ValueKey('db-production-note')), findsOneWidget);
      await _tap(tester, _button('Allow for workspace'));
      expect(added, {'a', 'p'});
      expect(_choice('a'), findsNothing, reason: 'the checklist closes');
    });

    testWidgets('what the workspace has is revoked from it and not offered '
        'again', (tester) async {
      await _pump(
        tester,
        list(
          const DbGrants(
            workspace: [
              DbGrant(
                fp: 'a',
                name: 'auth',
                engine: 'postgres',
                env: DbEnvironment.development,
              ),
            ],
          ),
          phone: true,
        ),
        size: const Size(390, 900),
      );
      expect(find.text('ONLY ONE AGENT'), findsNothing);
      expect(find.text('Nothing allowed for every agent.'), findsNothing);
      await _tap(tester, _button('+ Add connection'));
      expect(_choice('a'), findsNothing);
      expect(find.text('prod-api'), findsOneWidget);
      expect(_button('Allow for workspace'), findsOneWidget);
      // The list's own wide button is a button like the others, not 48 high.
      expect(
        tester.getSize(_button('Allow for workspace')),
        const Size(390, 44),
      );
      await _tap(tester, _button('Revoke'));
      expect(revoked, [('a', null)]);
    });
  });

  testWidgets('a database no device has is offered to set up here', (
    tester,
  ) async {
    var setUp = 0, later = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DbNoticeCard.notHere(
            granted: const DbGrant(
              fp: 'f',
              name: 'orders',
              engine: 'postgres',
              env: DbEnvironment.staging,
              host: 'bastion-staging',
              port: 5432,
              database: 'orders',
              user: 'app',
            ),
            onSetUp: () => setUp++,
            onNotNow: () => later++,
          ),
        ),
      ),
    );
    expect(
      find.text(
        "Not available: this database's settings aren't on this device.",
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'orders · postgres: orders on bastion-staging:5432 as app. No '
        'connected device has it either.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.bySemanticsLabel('Set up now'));
    await tester.tap(find.bySemanticsLabel('Not now'));
    expect((setUp, later), (1, 1));
  });

  testWidgets('a database set up differently shows what differs and no more', (
    tester,
  ) async {
    var allowed = 0, later = 0;
    DbGrant grant(String host, String database) => DbGrant(
      fp: '$host/$database',
      name: 'orders',
      engine: 'postgres',
      env: DbEnvironment.staging,
      host: host,
      port: 5432,
      database: database,
      user: 'app',
    );
    Future<void> show(DbGrant here) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DbDiffersCard(
            workspace: 'edot',
            host: 'dev-box',
            granted: grant('bastion-staging', 'orders'),
            here: here,
            onAllow: () => allowed++,
            onNotNow: () => later++,
          ),
        ),
      ),
    );
    await show(grant('10.0.0.31', 'orders_dev'));
    for (final text in [
      "This device's orders · postgres is different",
      'Allowed for edot',
      'On this device',
      'Host',
      'bastion-staging',
      '10.0.0.31',
      'Database',
      'orders_dev',
      'Port, user and engine match.',
    ]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(find.text('Port'), findsNothing);
    expect(find.textContaining('dev-box'), findsOneWidget);
    await tester.pump(AskGate.settles);
    await tester.tap(find.bySemanticsLabel('Allow this one'));
    await tester.tap(find.bySemanticsLabel('Not now'));
    expect((allowed, later), (1, 1));

    // Nothing written differs: only the way there does.
    await show(grant('bastion-staging', 'orders'));
    expect(
      find.text('It is reached through a different SSH host.'),
      findsOneWidget,
    );
    expect(find.textContaining('match.'), findsNothing);
  });

  testWidgets('a grant seen only on the host is asked about here, for that '
      'connection alone', (tester) async {
    final answers = <(Set<String>, bool)>[];
    var later = 0;
    Future<void> show(bool workspace) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DbPickerCard(
            key: ValueKey(workspace),
            agent: 'backend',
            workspace: 'edot',
            host: 'dev-box',
            choices: const [
              DbCardChoice(
                fp: 's',
                name: 'sessions',
                engine: 'redis',
                via: 'dev-box',
                env: DbEnvironment.development,
              ),
              DbCardChoice(
                fp: 'o',
                name: 'orders',
                engine: 'postgres',
                via: 'dev-box',
                env: DbEnvironment.staging,
              ),
            ],
            wanted: const {'s'},
            confirming: workspace,
            onAllow: (fps, whole) => answers.add((fps, whole)),
            onNotNow: () => later++,
          ),
        ),
      ),
    );
    await show(false);
    expect(find.text('Allow it here too?'), findsOneWidget);
    expect(find.textContaining('allow on this device too?'), findsOneWidget);
    expect(find.textContaining('sessions'), findsOneWidget);
    expect(find.textContaining('orders'), findsNothing);
    expect(find.text('Granted to: backend'), findsOneWidget);
    expect(find.textContaining('remembered on this device'), findsOneWidget);
    // The grant's scope is not this device's to change.
    expect(find.text('This agent'), findsNothing);
    await tester.pump(AskGate.settles);
    await tester.tap(find.bySemanticsLabel('Allow'));
    await tester.tap(find.bySemanticsLabel('Not now'));
    await show(true);
    expect(find.text('Granted to: edot (workspace)'), findsOneWidget);
    await tester.pump(AskGate.settles);
    await tester.tap(find.bySemanticsLabel('Allow'));
    expect(later, 1);
    expect(
      [for (final a in answers) (a.$1.single, a.$2)],
      [('s', false), ('s', true)],
    );
  });

  testWidgets('a phone stacks a missing database\'s answers across the card, '
      'and puts a differing one\'s side by side above the storage line', (
    tester,
  ) async {
    const size = Size(390, 844);
    var answered = 0;
    DbGrant grant(String host, String database) => DbGrant(
      fp: '$host/$database',
      name: 'orders',
      engine: 'postgres',
      env: DbEnvironment.staging,
      host: host,
      port: 5432,
      database: database,
      user: 'app',
    );
    await _pump(
      tester,
      DbNoticeCard.notHere(
        granted: grant('bastion-staging', 'orders'),
        onSetUp: () => answered++,
        onNotNow: () => answered++,
        phone: true,
      ),
      size: size,
    );
    expect(find.text('Not available'), findsOneWidget);
    expect(
      tester.widget<TuiAskFrame>(find.byType(TuiAskFrame)).waiting,
      isTrue,
    );
    expect(
      find.text(
        "This database's settings aren't on this device. orders · postgres on "
        'bastion-staging:5432 as app.',
      ),
      findsOneWidget,
    );
    final setUp = tester.getRect(_button('Set up now'));
    final notNow = tester.getRect(_button('Not now'));
    // Each the card's width, inside its edge and padding, one under the other.
    expect((setUp.width, setUp.height), (356, 44));
    expect((notNow.width, notNow.height), (356, 44));
    expect(notNow.top, setUp.bottom + 8);
    await _tap(tester, _button('Set up now'));
    await _tap(tester, _button('Not now'));
    expect(answered, 2);

    await _pump(
      tester,
      DbDiffersCard(
        workspace: 'edot',
        host: 'dev-box',
        granted: grant('bastion-staging', 'orders'),
        here: grant('10.0.0.31', 'orders_dev'),
        onAllow: () {},
        onNotNow: () {},
        phone: true,
      ),
      size: size,
    );
    expect(find.text("This device's orders is different"), findsOneWidget);
    expect(find.text('This device'), findsOneWidget);
    final no = tester.getRect(_button('Not now'));
    final yes = tester.getRect(_button('Allow this one'));
    expect(no.center.dy, yes.center.dy);
    expect((no.width, no.height), (yes.width, 44));
    expect(
      tester.getTopLeft(find.textContaining('saved on dev-box')).dy,
      greaterThan(yes.bottom),
    );
  });

  testWidgets('a missing SQLite file is told by its path, having no address', (
    tester,
  ) async {
    for (final (phone, text) in [
      (
        false,
        'shop · sqlite: the file ~/shop.db on the host. No connected device '
            'has it either.',
      ),
      (
        true,
        "This database's settings aren't on this device. shop · sqlite: the "
            'file ~/shop.db on the host.',
      ),
    ]) {
      await _pump(
        tester,
        DbNoticeCard.notHere(
          granted: const DbGrant(
            fp: 'f',
            name: 'shop',
            engine: 'sqlite',
            env: DbEnvironment.development,
            host: '',
            database: '~/shop.db',
            user: '',
          ),
          onSetUp: () {},
          onNotNow: () {},
          phone: phone,
        ),
      );
      expect(find.text(text), findsOneWidget, reason: text);
    }
  });
}
