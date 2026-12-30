// #1174: the model and effort menu, by mouse, keys and touch.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/chat/claude_chat.dart' show ChatEffort, ChatModel;
import 'package:sshbox/src/chat/claude_models.dart';
import 'package:sshbox/src/ui/composer_chips.dart';
import 'package:sshbox/src/ui/model_menu.dart';
import 'package:sshbox/src/ui/tui.dart';

Map<String, Object> _row(
  String value,
  String id, {
  String name = '',
  List<String>? effort,
}) => {
  'value': value,
  'resolvedModel': id,
  'displayName': name,
  'effortLevels': effort ?? ChatEffort.levels,
};

/// The CLI's list as measured (2.1.358), with a 1M row, an older one and one
/// that takes no effort.
final _listed = ModelCatalog.parse([
  _row('default', 'claude-opus-5-6', name: 'Default (recommended)'),
  _row('opus', 'claude-opus-5-6'),
  _row('opus[1m]', 'claude-opus-5-6[1m]'),
  _row('fable', 'claude-fable-5-2'),
  _row('sonnet', 'claude-sonnet-5-6'),
  _row('haiku', 'claude-haiku-5-5', effort: const []),
  _row('claude-opus-4-8', 'claude-opus-4-8', effort: const ['low', 'high']),
])!;

/// The list with the four families alone: no "More models".
final _four = ModelCatalog.parse([
  _row('default', 'claude-opus-5-6'),
  _row('opus', 'claude-opus-5-6'),
  _row('fable', 'claude-fable-5-2'),
  _row('sonnet', 'claude-sonnet-5-6'),
  _row('haiku', 'claude-haiku-5-5'),
])!;

ComposerInfo _info({
  ModelCatalog? catalog,
  String? alias,
  String? id,
  String? name,
  String? effort,
  String? recommended = 'medium',
  bool? ultracode,
  String? applied,
  bool unknown = false,
}) => ComposerInfo(
  catalog: catalog ?? _listed,
  modelAlias: alias,
  modelId: id,
  modelName: name,
  effort: effort,
  recommendedEffort: recommended,
  appliedEffort: applied,
  effortUnknown: unknown,
  ultracode: ultracode,
  canPickModel: true,
  canPickEffort: true,
);

final _picks = <ModelPick>[];

/// What taps on the switch asked for; what it shows follows [_said].
final _asked = <bool>[];

late ValueNotifier<ComposerInfo> _said;
late ValueNotifier<double> _textSize;

Future<void> _open(
  WidgetTester tester,
  ComposerInfo info, {
  Size size = const Size(1000, 800),
  double scale = 1,
  Alignment at = Alignment.bottomRight,
}) async {
  _picks.clear();
  _asked.clear();
  _said = ValueNotifier(info);
  _textSize = ValueNotifier(scale);
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      builder: (context, child) => ValueListenableBuilder(
        valueListenable: _textSize,
        builder: (context, scale, _) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
      ),
      home: Scaffold(
        body: Align(
          alignment: at,
          child: Builder(
            builder: (button) => TextButton(
              key: const ValueKey('open'),
              onPressed: () async {
                final picked = await showModelMenu(
                  button,
                  anchor: button,
                  listenable: _said,
                  info: () => _said.value,
                  onUltracode: _asked.add,
                );
                if (picked != null) _picks.add(picked);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(_key('open'));
  await tester.pumpAndSettle();
}

Finder _key(String k) => find.byKey(ValueKey(k));

TuiMenuRow _menuRow(WidgetTester tester, String key) =>
    tester.widget<TuiMenuRow>(_key(key));

/// The keys of the model rows on show, top to bottom.
List<String> _models(WidgetTester tester) => [
  for (final row in tester.widgetList<TuiMenuRow>(find.byType(TuiMenuRow)))
    if (row.key case ValueKey<String>(:final value)
        when value.startsWith('choice-'))
      value.substring('choice-'.length),
];

/// The keys of the model rows ticked.
List<String> _ticked(WidgetTester tester) => [
  for (final m in _models(tester))
    if (_menuRow(tester, 'choice-$m').checked == true) m,
];

/// Where every row on show is, and how tall.
Map<Key?, Rect> _rows(WidgetTester tester) => {
  for (final row in find.byType(TuiMenuRow).evaluate())
    row.widget.key: tester.getRect(find.byWidget(row.widget)),
};

/// The smallest any word of a row on show is drawn, as a share of its size.
double _smallestDrawn(WidgetTester tester) => find
    .descendant(of: find.byType(TuiMenuRow), matching: find.byType(RichText))
    .evaluate()
    .map((e) => e.renderObject!.getTransformTo(null).storage[0])
    .reduce(math.min);

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(_key(key));
  await tester.pumpAndSettle();
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  // Where rows wrap and grow is the app's own font's doing: the test font is
  // far wider.
  setUpAll(() async {
    final inter = FontLoader('Inter');
    for (final weight in const ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      final bytes = File('assets/fonts/inter/Inter-$weight.ttf');
      inter.addFont(
        Future.value(ByteData.sublistView(bytes.readAsBytesSync())),
      );
    }
    await inter.load();
  });

  testWidgets('one line a model, the default badged and ticked, the others '
      'with the digit that picks them; no Default row of its own', (
    tester,
  ) async {
    await _open(tester, _info());
    expect(_models(tester), ['opus', 'fable', 'sonnet', 'haiku']);
    final opus = _menuRow(tester, 'choice-opus');
    expect(
      (opus.label, opus.badge, opus.checked),
      ('Opus 5.6', 'Default', true),
    );
    expect(
      [for (final m in _models(tester)) _menuRow(tester, 'choice-$m').label],
      ['Opus 5.6', 'Fable 5.2', 'Sonnet 5.6', 'Haiku 5.5'],
    );
    expect([
      for (final m in _models(tester)) _menuRow(tester, 'choice-$m').line,
    ], everyElement(isNull));
    expect([
      for (final m in _models(tester)) _menuRow(tester, 'choice-$m').leading,
    ], everyElement(isNull));
    // The ticked row shows its tick where its digit would be.
    expect(
      find.descendant(of: _key('choice-opus'), matching: find.text('1')),
      findsNothing,
    );
    expect(
      find.descendant(of: _key('choice-fable'), matching: find.text('2')),
      findsOneWidget,
    );
    // Picking the default's row is no pick.
    await _tap(tester, 'choice-opus');
    expect(_picks, [(effort: false, value: 'default')]);
    expect(find.byType(TuiMenuRow), findsNothing);
  });

  testWidgets('a digit picks its row', (tester) async {
    await _open(tester, _info());
    await _press(tester, LogicalKeyboardKey.digit3);
    expect(_picks, [(effort: false, value: 'sonnet')]);
  });

  testWidgets('the model in use is ticked: the pick, else what Claude says it '
      'runs', (tester) async {
    for (final (info, ticked) in [
      (_info(alias: 'sonnet', id: 'claude-opus-5-6'), 'sonnet'),
      (_info(alias: 'default', id: 'default'), 'opus'),
      (_info(id: 'claude-haiku-5-5-20261001'), 'haiku'),
      (_info(id: 'claude-opus-5-6'), 'opus'),
    ]) {
      await _open(tester, info);
      expect(
        [
          for (final m in _models(tester))
            if (_menuRow(tester, 'choice-$m').checked == true) m,
        ],
        [ticked],
      );
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('More models holds the 1M and older ones, says the one in use '
      'and picks it; with none there is no row', (tester) async {
    await _open(tester, _info(alias: 'claude-opus-4-8'));
    final more = _menuRow(tester, 'menu-more-models');
    expect(more.value, 'Opus 4.8');
    await _tap(tester, 'menu-more-models');
    final wide = _menuRow(tester, 'choice-opus[1m]');
    expect((wide.label, wide.digit), ('Opus 5.6 · 1M', 1));
    expect(_menuRow(tester, 'choice-claude-opus-4-8').checked, isTrue);
    await _tap(tester, 'choice-opus[1m]');
    expect(_picks, [(effort: false, value: 'opus[1m]')]);

    await _open(tester, _info(catalog: _four));
    expect(_key('menu-more-models'), findsNothing);
    expect(_key('menu-effort'), findsOneWidget);
  });

  testWidgets('Effort says the level in use and opens the five: the sentence, '
      'Recommended and the warning on Max', (tester) async {
    await _open(tester, _info());
    expect(_menuRow(tester, 'menu-effort').value, 'Medium');
    await _tap(tester, 'menu-effort');
    expect(find.textContaining('Higher effort means'), findsOneWidget);
    expect(
      [for (final l in ChatEffort.levels) _menuRow(tester, 'effort-$l').label],
      ['Low', 'Medium', 'High', 'Extra', 'Max'],
    );
    expect(_menuRow(tester, 'effort-medium').badge, 'Recommended');
    expect(_menuRow(tester, 'effort-medium').checked, isTrue);
    expect(_menuRow(tester, 'effort-max').badge, '5× or more usage');
    expect(_key('effort-default'), findsNothing);
    // Beside the first menu, on the side with room, and as wide as asked.
    final first = tester.getRect(_key('menu-effort'));
    final second = tester.getRect(_key('effort-low'));
    expect(second.right, lessThanOrEqualTo(first.left));
    expect(second.width, moreOrLessEquals(300, epsilon: 2));
    await _tap(tester, 'effort-high');
    expect(_picks, [(effort: true, value: 'high')]);
  });

  testWidgets('picking the recommended level is no pick', (tester) async {
    await _open(tester, _info(effort: 'high'));
    expect(_menuRow(tester, 'menu-effort').value, 'High');
    await _tap(tester, 'menu-effort');
    expect(_menuRow(tester, 'effort-high').checked, isTrue);
    await _tap(tester, 'effort-medium');
    expect(_picks, [(effort: true, value: null)]);
  });

  testWidgets('a level whose recommendation is not known has a Default row, '
      'the way back to no pick', (tester) async {
    await _open(tester, _info(recommended: null, effort: 'low'));
    await _tap(tester, 'menu-effort');
    expect(find.text('Recommended'), findsNothing);
    await _tap(tester, 'effort-default');
    expect(_picks, [(effort: true, value: null)]);
  });

  testWidgets('a model shows only the levels it takes, and one that takes '
      'none greys the row and says why', (tester) async {
    await _open(tester, _info(alias: 'claude-opus-4-8', recommended: null));
    await _tap(tester, 'menu-effort');
    expect(_key('effort-low'), findsOneWidget);
    expect(_key('effort-medium'), findsNothing);
    expect(_key('effort-max'), findsNothing);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();

    await _open(tester, _info(alias: 'haiku', ultracode: false));
    final row = _menuRow(tester, 'menu-effort');
    expect(row.enabled, isFalse);
    expect(row.line, 'Haiku 5.5 takes no effort setting');
    await _tap(tester, 'menu-effort');
    expect(_key('effort-low'), findsNothing);
    expect(_key('ultracode-switch'), findsNothing);
  });

  testWidgets('an older Claude or a sleeping agent: the built-in table, a '
      'Default row, and only the version that is known', (tester) async {
    await _open(
      tester,
      _info(
        catalog: ModelCatalog.fallback,
        id: 'claude-opus-5-5',
        name: 'Opus 5.5',
        recommended: null,
      ),
    );
    expect(_models(tester), ['default', 'opus', 'fable', 'sonnet', 'haiku']);
    expect(find.text('Opus 5.5'), findsOneWidget);
    expect(_menuRow(tester, 'choice-opus').checked, isTrue);
    expect(find.text('Sonnet'), findsOneWidget);
    expect(_menuRow(tester, 'choice-default').badge, isNull);
    expect(_key('menu-more-models'), findsNothing);
    await _tap(tester, 'choice-default');
    expect(_picks, [(effort: false, value: 'default')]);
  });

  testWidgets('Ultracode: offered, it shows what Claude reports and a tap '
      'asks; refused, it stays off', (tester) async {
    await _open(tester, _info(ultracode: false));
    await _tap(tester, 'menu-effort');
    TuiSwitch box() => tester.widget(
      find.descendant(
        of: _key('ultracode-switch'),
        matching: find.byType(TuiSwitch),
      ),
    );
    expect(find.textContaining('Big coding tasks'), findsOneWidget);
    expect(box().value, isFalse);
    await _tap(tester, 'ultracode-switch');
    expect(_asked, [true]);
    // The menu stays, and the switch waits for Claude.
    expect(box().value, isFalse);
    _said.value = _info(ultracode: true);
    await tester.pumpAndSettle();
    expect(box().value, isTrue);
    await _tap(tester, 'ultracode-switch');
    expect(_asked, [true, false]);
    expect(_picks, isEmpty);
  });

  testWidgets('Ultracode not offered: no switch', (tester) async {
    await _open(tester, _info());
    await _tap(tester, 'menu-effort');
    expect(_key('effort-max'), findsOneWidget);
    expect(_key('ultracode-switch'), findsNothing);
  });

  testWidgets('a pick from another device and an answer that comes while the '
      'menu is open show in it, the open submenu too; new rows wait for the '
      'next opening', (tester) async {
    await _open(
      tester,
      _info(catalog: ModelCatalog.fallback, recommended: null),
    );
    await _tap(tester, 'menu-effort');
    expect(_key('effort-default'), findsOneWidget);
    _said.value = _info(alias: 'sonnet', effort: 'high', ultracode: true);
    await tester.pumpAndSettle();
    expect(_menuRow(tester, 'choice-sonnet').checked, isTrue);
    expect(_menuRow(tester, 'choice-sonnet').label, 'Sonnet 5.6');
    expect(_menuRow(tester, 'menu-effort').value, 'High');
    expect(_menuRow(tester, 'effort-high').checked, isTrue);
    // A row that came now would move the others from under the pointer.
    expect(_key('ultracode-switch'), findsNothing);
    expect(_key('menu-more-models'), findsNothing);
    final now = _said.value;
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    await _open(tester, now);
    await _tap(tester, 'menu-effort');
    expect(_key('ultracode-switch'), findsOneWidget);
    expect(_key('menu-more-models'), findsOneWidget);
  });

  /// The reported list in another order than the built-in table's, with no
  /// Fable.
  final other = ModelCatalog.parse([
    _row('default', 'claude-opus-5-6'),
    _row('sonnet', 'claude-sonnet-5-6'),
    _row('haiku', 'claude-haiku-5-5'),
    _row('opus', 'claude-opus-5-6'),
    _row('claude-opus-4-8', 'claude-opus-4-8'),
  ])!;
  final older = _info(catalog: ModelCatalog.fallback, recommended: null);

  testWidgets('a list that arrives while the menu is open moves no row: a '
      'click, a digit and Enter pick the model aimed at', (tester) async {
    Future<void> arrives() async {
      _said.value = _info(catalog: other);
      await tester.pumpAndSettle();
    }

    Future<void> open() => _open(tester, older);
    await open();
    final aim = tester.getCenter(_key('choice-opus'));
    await arrives();
    expect(tester.getCenter(_key('choice-opus')), aim);
    expect(_models(tester), ['default', 'opus', 'fable', 'sonnet', 'haiku']);
    expect(_menuRow(tester, 'choice-opus').badge, 'Default');
    // Gone from the list: they stay where they were, off.
    expect(_menuRow(tester, 'choice-default').enabled, isFalse);
    expect(_menuRow(tester, 'choice-fable').enabled, isFalse);
    await tester.tapAt(aim);
    await tester.pumpAndSettle();
    expect(_picks, [(effort: false, value: 'default')]);

    await open();
    await arrives();
    await _press(tester, LogicalKeyboardKey.digit4);
    expect(_picks, [(effort: false, value: 'sonnet')]);

    // The lit row is its model's, though an earlier one went off.
    await open();
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_menuRow(tester, 'choice-opus').lit, isTrue);
    await arrives();
    expect(_menuRow(tester, 'choice-opus').lit, isTrue);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_picks, [(effort: false, value: 'default')]);

    // Its entry gone: no row is lit, and Enter picks nothing.
    await open();
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await arrives();
    expect(
      tester
          .widgetList<TuiMenuRow>(find.byType(TuiMenuRow))
          .where((r) => r.lit),
      isEmpty,
    );
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_picks, isEmpty);
  });

  testWidgets('the Default level that goes when the recommended one comes '
      'keeps its place, and the lit level stays lit', (tester) async {
    await _open(tester, _info(recommended: null));
    // Into the submenu by keys, on Default, then down to High.
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    await _open(tester, _info(recommended: null));
    for (var i = 0; i < 9 && !_menuRow(tester, 'menu-effort').lit; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    await _press(tester, LogicalKeyboardKey.arrowRight);
    for (var i = 0; i < 3; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(_menuRow(tester, 'effort-high').lit, isTrue);
    final aim = tester.getCenter(_key('effort-high'));
    _said.value = _info();
    await tester.pumpAndSettle();
    expect(tester.getCenter(_key('effort-high')), aim);
    expect(_menuRow(tester, 'effort-default').enabled, isFalse);
    expect(_menuRow(tester, 'effort-default').checked, isFalse);
    expect(_menuRow(tester, 'effort-medium').checked, isTrue);
    expect(_menuRow(tester, 'effort-high').lit, isTrue);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_picks, [(effort: true, value: 'high')]);
  });

  testWidgets('an effort the model does not take is not shown as in use: the '
      'level Claude applies is', (tester) async {
    await _open(
      tester,
      _info(
        alias: 'claude-opus-4-8',
        effort: 'max',
        applied: 'high',
        recommended: null,
      ),
    );
    expect(_menuRow(tester, 'menu-effort').value, 'High');
    await _tap(tester, 'menu-effort');
    expect(_menuRow(tester, 'effort-high').checked, isTrue);
    expect(_menuRow(tester, 'effort-default').checked, isFalse);
  });

  test('the effort in use: the pick the model takes, else the applied one; a '
      'new agent is given none its model does not take', () {
    expect(effortInUse(_info(effort: 'max', applied: 'low')), 'max');
    expect(effortInUse(_info(applied: 'low')), 'low');
    expect(
      effortInUse(
        _info(alias: 'claude-opus-4-8', effort: 'max', applied: 'high'),
      ),
      'high',
    );
    expect(effortInUse(_info(alias: 'claude-opus-4-8', effort: 'max')), isNull);
    expect(
      effortInUse(_info(alias: 'haiku', effort: 'max', applied: 'high')),
      isNull,
    );
    expect(startEffort(_listed, 'haiku', 'high'), isNull);
    expect(startEffort(_listed, 'claude-opus-4-8', 'max'), isNull);
    expect(startEffort(_listed, 'default', 'max'), 'max');
    expect(startEffort(ModelCatalog.fallback, 'haiku', 'high'), 'high');
  });

  testWidgets('the model chip says the effort in use, none for a model '
      'without effort', (tester) async {
    Future<String> words(ComposerInfo info) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: InfoChip(
              part: InfoChipPart.model,
              listenable: ValueNotifier(0),
              info: () => info,
            ),
          ),
        ),
      );
      return tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(InfoChip),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data)
          .join(' ');
    }

    expect(
      await words(
        _info(
          alias: 'claude-opus-4-8',
          id: 'claude-opus-4-8',
          name: 'Opus 4.8',
          effort: 'max',
          applied: 'high',
        ),
      ),
      allOf(contains('high'), isNot(contains('max'))),
    );
    expect(
      await words(_info(alias: 'haiku', effort: 'max', applied: 'high')),
      allOf(isNot(contains('high')), isNot(contains('max'))),
    );
    // No pick: what Claude applies.
    expect(await words(_info(applied: 'medium')), contains('med'));
  });

  testWidgets('a pick the list does not have is named as itself, on a row of '
      'its own, ticked', (tester) async {
    for (final catalog in [_listed, ModelCatalog.fallback]) {
      final info = _info(
        catalog: catalog,
        alias: 'claude-opus-4-5',
        id: 'claude-opus-5-6',
        name: 'Opus 5.6',
      );
      expect(info.shownName, 'Opus 4.5');
      expect(info.shownId, isNull);
      await _open(tester, info);
      final own = _menuRow(tester, 'choice-claude-opus-4-5');
      expect((own.label, own.checked), ('Opus 4.5', true));
      expect(
        [
          for (final m in _models(tester))
            if (_menuRow(tester, 'choice-$m').checked == true) m,
        ],
        ['claude-opus-4-5'],
      );
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
    }
    // A name no version can be read from is said whole.
    expect(_info(alias: 'my-model').shownName, 'my-model');
  });

  testWidgets('a watched session whose level is not known has no tick under '
      'Effort', (tester) async {
    await _open(
      tester,
      _info(
        catalog: ModelCatalog.fallback,
        alias: 'opus',
        recommended: null,
        unknown: true,
      ),
    );
    expect(_menuRow(tester, 'menu-effort').value, isNull);
    await _tap(tester, 'menu-effort');
    expect(_menuRow(tester, 'effort-default').checked, isFalse);
    expect(find.text('✓'), findsOneWidget, reason: 'the model\'s alone');
  });

  testWidgets('at twice the text size the Effort page overflows in no window '
      'from 600 to 860 wide', (tester) async {
    for (final width in [600.0, 700.0, 860.0]) {
      await tester.pumpWidget(const SizedBox());
      await _open(
        tester,
        _info(ultracode: false),
        size: Size(width, 900),
        scale: 2,
      );
      await _tap(tester, 'menu-effort');
      expect(_key('effort-medium'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '$width wide');
    }
  });

  testWidgets('by keys alone: End, → into More models, ← back, → into Effort '
      'and Enter picks', (tester) async {
    await _open(tester, _info());
    await _press(tester, LogicalKeyboardKey.end);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_key('choice-opus[1m]'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_key('choice-opus[1m]'), findsNothing);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.enter);
    // On the level in use.
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_picks, [(effort: true, value: 'high')]);
  });

  testWidgets('under a button at the left the second menu opens to the right', (
    tester,
  ) async {
    await _open(tester, _info(), at: Alignment.bottomLeft);
    await _tap(tester, 'menu-effort');
    expect(
      tester.getRect(_key('effort-low')).left,
      greaterThanOrEqualTo(tester.getRect(_key('menu-effort')).right),
    );
  });

  testWidgets('a short window and large text: everything is reached, nothing '
      'overflows', (tester) async {
    await _open(
      tester,
      _info(ultracode: false),
      size: const Size(900, 380),
      scale: 2,
    );
    await _tap(tester, 'menu-effort');
    await tester.ensureVisible(_key('ultracode-switch'));
    await tester.pumpAndSettle();
    await _tap(tester, 'ultracode-switch');
    expect(_asked, [true]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('on a phone: a sheet with no digits, Effort and More models as '
      'a page of it with a way back', (tester) async {
    await _open(tester, _info(ultracode: false), size: const Size(390, 800));
    expect(find.byType(BottomSheet), findsOneWidget);
    expect([
      for (final m in _models(tester)) _menuRow(tester, 'choice-$m').digit,
    ], everyElement(isNull));
    await _tap(tester, 'menu-effort');
    expect(_key('choice-opus'), findsNothing);
    expect(_key('effort-max'), findsOneWidget);
    expect(_key('ultracode-switch'), findsOneWidget);
    await _tap(tester, 'menu-back');
    expect(_key('choice-opus'), findsOneWidget);
    await _tap(tester, 'menu-more-models');
    expect(_key('choice-opus'), findsNothing);
    await _tap(tester, 'choice-claude-opus-4-8');
    expect(_picks, [(effort: false, value: 'claude-opus-4-8')]);
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('the chip names a picked list value until a turn runs on it', () {
    ComposerInfo at(String alias, String id) =>
        _info(alias: alias, id: id, name: 'Opus 5.6');
    expect(at('opus[1m]', 'claude-opus-5-6').shownName, 'Opus 5.6 · 1M');
    expect(at('claude-opus-4-8', 'claude-opus-5-6').shownName, 'Opus 4.8');
    expect(at('claude-opus-4-8', 'claude-opus-4-8').shownName, 'Opus 5.6');
    expect(at('sonnet', 'claude-opus-5-6').shownName, 'Sonnet 5.6');
    expect(at('default', 'default').shownName, 'Opus 5.6');
    // Opus picked after Opus 4.8, the default being Sonnet: the CLI's list
    // says which id `opus` is, so the family alone is not enough.
    final sonnet = ModelCatalog.parse([
      _row('default', 'claude-sonnet-5-6'),
      _row('opus', 'claude-opus-5-6'),
      _row('sonnet', 'claude-sonnet-5-6'),
      _row('claude-opus-4-8', 'claude-opus-4-8'),
    ])!;
    ComposerInfo after(String id) => _info(
      catalog: sonnet,
      alias: 'opus',
      id: id,
      name: ChatModel.shortName(id),
    );
    expect(after('claude-opus-4-8').shownName, 'Opus 5.6');
    expect(after('claude-opus-4-8').shownId, isNull);
    // A date and a window are not another model.
    expect(after('claude-opus-5-6-20261001[1m]').shownId, isNotNull);
  });

  testWidgets('no row of an open menu moves or changes height, at text size 1 '
      'and 2: a badge that comes with the list, a line the Effort row gains', (
    tester,
  ) async {
    final older = _info(catalog: ModelCatalog.fallback, recommended: null);
    for (final scale in [1.0, 2.0]) {
      await tester.pumpWidget(const SizedBox());
      await _open(tester, older, scale: scale);
      final opened = _rows(tester);
      final aim = tester.getCenter(_key('choice-opus'));
      for (final next in [
        _info(),
        // Picked on another device: the Effort row says why it is off.
        _info(alias: 'haiku'),
      ]) {
        _said.value = next;
        await tester.pumpAndSettle();
        expect(_rows(tester), opened, reason: 'text size $scale');
        expect(tester.takeException(), isNull);
      }
      // The new line is whole, in the row it has.
      final line = find.text('Haiku 5.5 takes no effort setting');
      final row = tester.getRect(_key('menu-effort'));
      expect(tester.getRect(line).top, greaterThanOrEqualTo(row.top));
      expect(tester.getRect(line).bottom, lessThanOrEqualTo(row.bottom));
      await tester.tapAt(aim);
      await tester.pumpAndSettle();
      expect(_picks, [(effort: false, value: 'default')]);
    }
  });

  testWidgets('another text size while the menu is open gives the rows the '
      'height they need at it', (tester) async {
    await _open(tester, _info(), scale: 2);
    final large = _rows(tester);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    await _open(tester, _info());
    _textSize.value = 2;
    await tester.pumpAndSettle();
    expect(_rows(tester), large);
  });

  testWidgets('the model in use keeps its row and its tick while a list '
      'arrives: an older Opus on the built-in table', (tester) async {
    ComposerInfo running(ModelCatalog catalog) => _info(
      catalog: catalog,
      id: 'claude-opus-4-8',
      name: 'Opus 4.8',
      recommended: null,
    );
    // Listed under More models, not listed at all, and as measured with the
    // default on a 1M window.
    for (final catalog in [_listed, _four]) {
      await _open(tester, running(ModelCatalog.fallback));
      final aim = tester.getCenter(_key('choice-opus'));
      expect(_ticked(tester), ['opus']);
      _said.value = running(catalog);
      await tester.pumpAndSettle();
      expect(tester.getCenter(_key('choice-opus')), aim);
      final row = _menuRow(tester, 'choice-opus');
      expect((row.label, row.enabled), ('Opus 4.8', true));
      expect(_ticked(tester), ['opus']);
      await tester.tapAt(aim);
      await tester.pumpAndSettle();
      expect(_picks, [(effort: false, value: 'claude-opus-4-8')]);
    }
    // A pick made elsewhere after that moves the tick to its own row.
    await _open(tester, running(ModelCatalog.fallback));
    _said.value = running(_listed);
    await tester.pumpAndSettle();
    _said.value = _info(alias: 'sonnet');
    await tester.pumpAndSettle();
    expect(_ticked(tester), ['sonnet']);
  });

  testWidgets('the Default ticked while nothing is known gives its tick to the '
      'default the list names, its row where that model has none', (
    tester,
  ) async {
    final wide = ModelCatalog.parse([
      _row('default', 'claude-opus-5-6[1m]'),
      _row('opus[1m]', 'claude-opus-5-6[1m]'),
      _row('sonnet', 'claude-sonnet-5-6'),
    ])!;
    await _open(
      tester,
      _info(catalog: ModelCatalog.fallback, recommended: null),
    );
    expect(_ticked(tester), ['default']);
    _said.value = _info(catalog: wide);
    await tester.pumpAndSettle();
    expect(_ticked(tester), ['default']);
    final row = _menuRow(tester, 'choice-default');
    expect((row.label, row.enabled), ('Opus 5.6 · 1M', true));
    await _tap(tester, 'choice-default');
    expect(_picks, [(effort: false, value: 'default')]);
  });

  testWidgets('a running model the list does not have has a row of its own, '
      'ticked; an id with its window ticks that window', (tester) async {
    await _open(tester, _info(id: 'claude-opus-4-7', name: 'Opus 4.7'));
    expect(_ticked(tester), ['claude-opus-4-7']);
    expect(_menuRow(tester, 'choice-claude-opus-4-7').label, 'Opus 4.7');
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();

    await _open(tester, _info(id: 'claude-opus-5-6[1m]'));
    expect(_menuRow(tester, 'menu-more-models').value, 'Opus 5.6 · 1M');
    expect(_ticked(tester), isEmpty);
    await _tap(tester, 'menu-more-models');
    expect(_ticked(tester), ['opus[1m]']);
  });

  testWidgets('a row that goes and comes back has its digit again', (
    tester,
  ) async {
    await _open(tester, _info(catalog: _four));
    final noFable = ModelCatalog.parse([
      _row('default', 'claude-opus-5-6'),
      _row('opus', 'claude-opus-5-6'),
      _row('sonnet', 'claude-sonnet-5-6'),
      _row('haiku', 'claude-haiku-5-5'),
    ])!;
    _said.value = _info(catalog: noFable);
    await tester.pumpAndSettle();
    expect(_menuRow(tester, 'choice-fable').digit, isNull);
    _said.value = _info(catalog: _four);
    await tester.pumpAndSettle();
    expect(_menuRow(tester, 'choice-fable').digit, 2);
    await _press(tester, LogicalKeyboardKey.digit2);
    expect(_picks, [(effort: false, value: 'fable')]);
  });

  testWidgets('a window made much shorter keeps the menu inside it', (
    tester,
  ) async {
    await _open(tester, _info());
    tester.view.physicalSize = const Size(1000, 200);
    await tester.pumpAndSettle();
    final panel = tester.getRect(
      find.ancestor(
        of: find.byType(TuiMenuList<ModelPick>),
        matching: find.byType(TuiRaised),
      ),
    );
    expect(panel.top, greaterThanOrEqualTo(0));
    expect(panel.bottom, lessThanOrEqualTo(200));
    await tester.ensureVisible(_key('choice-opus'));
    await _tap(tester, 'choice-opus');
    expect(_picks, [(effort: false, value: 'default')]);
  });

  testWidgets('the chip names the model as soon as a name is known, with no '
      'pick too', (tester) async {
    Future<List<String?>> words(ComposerInfo info) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: InfoChip(
              part: InfoChipPart.model,
              listenable: ValueNotifier(0),
              info: () => info,
            ),
          ),
        ),
      );
      return tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(InfoChip),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data)
          .toList();
    }

    expect(await words(_info()), contains('Opus 5.6'));
    expect(await words(_info(alias: 'sonnet')), contains('Sonnet 5.6'));
    expect(
      await words(_info(alias: 'sonnet', id: 'sonnet')),
      contains('Sonnet 5.6'),
    );
    // Chat mode after Default is picked: the alias's label is no model's name.
    expect(await words(_info(name: 'Default')), contains('Opus 5.6'));
    expect(
      await words(_info(alias: 'default', id: 'default')),
      contains('Opus 5.6'),
    );
    // An id of a shape with no short name is said whole.
    expect(await words(_info(id: 'my-model')), contains('my-model'));
    expect(
      await words(_info(catalog: ModelCatalog.fallback)),
      contains('Default'),
    );
  });

  /// An account whose default model has the 1M window, with and without a row
  /// that names that window.
  final wideDefault = ModelCatalog.parse([
    _row('default', 'claude-opus-5-6[1m]'),
    _row('opus', 'claude-opus-5-6'),
  ])!;
  final wideTwin = ModelCatalog.parse([
    _row('default', 'claude-opus-5-6[1m]'),
    _row('opus', 'claude-opus-5-6'),
    _row('opus[1m]', 'claude-opus-5-6[1m]'),
  ])!;

  testWidgets('a 1M default keeps the tick after the first reply, which names '
      'its model without the window', (tester) async {
    for (final (catalog, row) in [
      (wideDefault, 'default'),
      (wideTwin, 'opus[1m]'),
    ]) {
      await _open(tester, _info(catalog: catalog));
      expect(_ticked(tester), [row]);
      _said.value = _info(
        catalog: catalog,
        id: 'claude-opus-5-6',
        name: 'Opus 5.6',
      );
      await tester.pumpAndSettle();
      expect(_ticked(tester), [row]);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();

      for (final alias in [null, 'default']) {
        await _open(
          tester,
          _info(catalog: catalog, alias: alias, id: 'claude-opus-5-6'),
        );
        expect(_ticked(tester), [row], reason: '$catalog $alias');
        await tester.tapAt(const Offset(2, 2));
        await tester.pumpAndSettle();
      }
    }
    // A pick of the model without the window is that row's.
    await _open(
      tester,
      _info(catalog: wideDefault, alias: 'opus', id: 'claude-opus-5-6'),
    );
    expect(_ticked(tester), ['opus']);
  });

  test('the chip keeps a 1M default\'s name while nothing else is picked', () {
    for (final catalog in [wideDefault, wideTwin]) {
      for (final (alias, id) in [
        (null, 'claude-opus-5-6'),
        (null, 'claude-opus-5-6-20261001'),
        ('default', 'claude-opus-5-6'),
        (null, 'claude-opus-5-6[1m]'),
      ]) {
        expect(
          _info(catalog: catalog, alias: alias, id: id, name: 'Opus 5.6')
              .shownName,
          'Opus 5.6 · 1M',
          reason: '$alias $id',
        );
      }
      // Another model, another window and a pick are named as they are.
      for (final (alias, id, name) in [
        (null, 'claude-sonnet-5-6', 'Sonnet 5.6'),
        (null, 'claude-opus-5-6[200k]', 'Opus 5.6'),
        ('opus', 'claude-opus-5-6', 'Opus 5.6'),
      ]) {
        expect(
          _info(catalog: catalog, alias: alias, id: id, name: name).shownName,
          name,
          reason: '$alias $id',
        );
      }
    }
  });

  testWidgets('a model picked or launched on keeps its row and tick when the '
      'list puts it under More models', (tester) async {
    ComposerInfo picked(ModelCatalog catalog, {String? id, String? effort}) =>
        _info(
          catalog: catalog,
          alias: 'claude-opus-4-8',
          id: id,
          effort: effort,
          recommended: null,
        );
    // The list alone, then with the first reply too.
    for (final id in [null, 'claude-opus-4-8']) {
      await _open(tester, picked(ModelCatalog.fallback));
      final aim = tester.getCenter(_key('choice-claude-opus-4-8'));
      _said.value = picked(_listed, id: id);
      await tester.pumpAndSettle();
      expect(tester.getCenter(_key('choice-claude-opus-4-8')), aim);
      final row = _menuRow(tester, 'choice-claude-opus-4-8');
      expect((row.enabled, row.checked), (true, true), reason: '$id');
      await tester.tapAt(aim);
      await tester.pumpAndSettle();
      expect(_picks, [(effort: false, value: 'claude-opus-4-8')]);
    }
    // Under More models from the start, its row there goes on saying so.
    await _open(tester, picked(_listed));
    _said.value = picked(_listed, effort: 'low');
    await tester.pumpAndSettle();
    expect(_menuRow(tester, 'menu-more-models').value, 'Opus 4.8');
  });

  testWidgets('words in a held row are never drawn under 0.8 of their size: '
      'what does not fit is cut', (tester) async {
    for (final scale in [1.0, 2.0, 3.0]) {
      for (final next in [
        // More models says the model in use, and Effort why it is off.
        _info(alias: 'opus[1m]'),
        _info(alias: 'haiku'),
        _info(alias: 'claude-opus-4-8', recommended: null),
      ]) {
        await tester.pumpWidget(const SizedBox());
        await _open(tester, _info(), scale: scale);
        final opened = _rows(tester);
        _said.value = next;
        await tester.pumpAndSettle();
        expect(_rows(tester), opened, reason: 'text size $scale');
        expect(tester.takeException(), isNull);
        expect(
          _smallestDrawn(tester),
          greaterThanOrEqualTo(.8 - 1e-9),
          reason: 'text size $scale, ${next.modelAlias}',
        );
        await tester.tapAt(const Offset(2, 2));
        await tester.pumpAndSettle();
      }
    }
    // At twice the size the value has no room beside the words: they stay
    // whole, and it is cut.
    await tester.pumpWidget(const SizedBox());
    await _open(tester, _info(), scale: 2);
    _said.value = _info(alias: 'opus[1m]');
    await tester.pumpAndSettle();
    RenderParagraph drawn(String words) => tester.renderObject(
      find.descendant(
        of: _key('menu-more-models'),
        matching: find.text(words),
      ),
    );
    expect(drawn('More models').didExceedMaxLines, isFalse);
    expect(drawn('Opus 5.6 · 1M').didExceedMaxLines, isTrue);
  });

  testWidgets('a narrow sheet resized on a second page holds the first '
      'page\'s rows again', (tester) async {
    await _open(tester, _info(), size: const Size(390, 800), scale: 2);
    await _tap(tester, 'menu-effort');
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    await _tap(tester, 'menu-back');
    var back = _rows(tester);
    _said.value = _info(alias: 'haiku');
    await tester.pumpAndSettle();
    expect(_rows(tester), back);

    // The page closing by itself: the model picked takes no effort.
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    await _open(tester, _info(), size: const Size(390, 800), scale: 2);
    await _tap(tester, 'menu-effort');
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    _said.value = _info(alias: 'haiku');
    await tester.pumpAndSettle();
    back = _rows(tester);
    expect(back.keys, contains(const ValueKey('choice-opus')));
    _said.value = _info(alias: 'opus[1m]');
    await tester.pumpAndSettle();
    expect(_rows(tester), back);
  });

  testWidgets('a model no list names is never shown raw', (tester) async {
    final launched = _info(
      catalog: ModelCatalog.fallback,
      alias: 'opus[1m]',
      id: 'opus[1m]',
    );
    expect(launched.shownName, 'Opus · 1M');
    expect(
      _info(catalog: ModelCatalog.fallback, id: 'opus[1m]').shownName,
      'Opus · 1M',
    );
    expect(modelLabel(ModelCatalog.fallback, 'opus[1m]'), 'Opus · 1M');
    expect(
      modelLabel(ModelCatalog.fallback, 'claude-opus-5-6[1m]'),
      'Opus 5.6 · 1M',
    );
    await _open(tester, launched);
    expect(_menuRow(tester, 'choice-opus[1m]').label, 'Opus · 1M');
  });

  testWidgets('at three times the text size the first menu overflows '
      'nowhere, a 1M model in use', (tester) async {
    await _open(tester, _info(alias: 'opus[1m]'), scale: 3);
    expect(_key('menu-more-models'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
