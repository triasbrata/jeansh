import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/composer_chips.dart';
import 'package:sshbox/src/ui/terminal_schemes.dart';
import 'package:sshbox/src/ui/tui.dart';

Widget _app(Widget child) => MaterialApp(
  theme: jeanshTheme(terminalSchemes.first.palette(Brightness.dark)),
  home: Scaffold(
    body: Align(alignment: Alignment.bottomRight, child: child),
  ),
);

QuotaWindow _window(String label, double percent, {DateTime? resets}) =>
    QuotaWindow(label: label, percent: percent, resetsAt: resets);

void main() {
  group('parsing what Claude reports', () {
    test(
      'a rate_limit_event gives each window as a percentage with its reset',
      () {
        final quota = ChatQuota.fromRateLimitEvent({
          'type': 'rate_limit_event',
          'rate_limit_info': {
            'status': 'allowed',
            'resetsAt': 1797083400,
            'rateLimitType': 'five_hour',
            'unifiedWindows': {
              'five_hour': {
                'utilization': 0.25,
                'resetsAt': 1797083400,
                'status': 'allowed',
              },
              'seven_day': {
                'utilization': 0.59,
                'resetsAt': 1797213600,
                'status': 'allowed',
              },
            },
          },
        }, asOf: DateTime.utc(2026, 12, 12))!;
        expect(quota.windows.map((w) => w.label), ['Session (5 h)', 'Weekly']);
        expect(quota.windows.map((w) => w.percent.round()), [25, 59]);
        expect(
          quota.windows.first.resetsAt!.millisecondsSinceEpoch,
          1797083400000,
        );
        expect(quota.highest, 59);
        expect(quota.reachedUntil, isNull);
      },
    );

    test('a rejected status is a limit reached, lifting at its reset', () {
      final quota = ChatQuota.fromRateLimitEvent({
        'rate_limit_info': {
          'status': 'rejected',
          'resetsAt': 1797083400,
          'unifiedWindows': {
            'five_hour': {
              'utilization': 1.0,
              'resetsAt': 1797083400,
              'status': 'rejected',
            },
            'seven_day': {
              'utilization': 0.41,
              'resetsAt': 1797213600,
              'status': 'allowed',
            },
          },
        },
      }, asOf: DateTime.utc(2026, 12, 12))!;
      expect(quota.reachedUntil!.millisecondsSinceEpoch, 1797083400000);
    });

    test('a window with no utilization is left out, never shown as 0', () {
      final quota = ChatQuota.fromRateLimitEvent({
        'rate_limit_info': {
          'unifiedWindows': {
            'five_hour': {'resetsAt': 1797083400, 'status': 'allowed'},
          },
        },
      }, asOf: DateTime.utc(2026, 12, 12));
      expect(quota, isNull);
    });

    test('permissionMode of Claude maps to the modes this app offers', () {
      expect(ChatPermission.reported('default'), ChatPermission.manual);
      expect(ChatPermission.reported('manual'), ChatPermission.manual);
      expect(
        ChatPermission.reported('acceptEdits'),
        ChatPermission.acceptEdits,
      );
      expect(ChatPermission.reported('plan'), ChatPermission.plan);
      expect(ChatPermission.reported('auto'), ChatPermission.auto);
      expect(
        ChatPermission.reported('bypassPermissions'),
        ChatPermission.bypass,
      );
      // One this app does not offer is not made into another.
      expect(ChatPermission.reported('dontAsk'), isNull);
      expect(ChatPermission.reported(null), isNull);
    });

    test('Shift+Tab goes through four modes and never into Bypass', () {
      expect(nextMode(ChatPermission.manual), ChatPermission.acceptEdits);
      expect(nextMode(ChatPermission.acceptEdits), ChatPermission.plan);
      expect(nextMode(ChatPermission.plan), ChatPermission.auto);
      expect(nextMode(ChatPermission.auto), ChatPermission.manual);
      expect(nextMode(ChatPermission.bypass), ChatPermission.manual);
    });

    test(
      'a reset is said as 50m, 2h 5m and 3d 6h, and not once it is past',
      () {
        final now = DateTime.utc(2026, 12, 12, 10);
        expect(resetsIn(now.add(const Duration(minutes: 50)), now), '50m');
        expect(resetsIn(now.add(const Duration(minutes: 125)), now), '2h 5m');
        expect(resetsIn(now.add(const Duration(hours: 78)), now), '3d 6h');
        expect(resetsIn(now.add(const Duration(seconds: 5)), now), '1m');
        expect(resetsIn(now.subtract(const Duration(minutes: 1)), now), isNull);
      },
    );

    test('effort is shortened for the chip', () {
      expect(ComposerInfo.shortEffort('medium'), 'med');
      expect(ComposerInfo.shortEffort('xhigh'), 'xhigh');
    });
  });

  group("Agent mode's model chip and context ring", () {
    final picks = <String>[];
    // Agent mode's two halves, side by side; null is Chat mode's one chip.
    Widget chip(ComposerInfo info, {bool split = true}) {
      InfoChip part(InfoChipPart? p) => InfoChip(
        part: p,
        listenable: ValueNotifier(0),
        info: () => info,
        onPickModel: (m) => picks.add('model $m'),
        onPickEffort: (e) => picks.add('effort $e'),
      );
      return _app(
        split
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [part(InfoChipPart.model), part(InfoChipPart.ring)],
              )
            : part(null),
      );
    }

    // A Monday, 09:00 where the test runs.
    final monday = DateTime(2030, 1, 7, 9);
    ComposerInfo info({int tokens = 160000, double weekly = 90}) =>
        ComposerInfo(
          modelId: 'claude-opus-5-5',
          modelName: 'Opus 5.5',
          effort: 'high',
          contextTokens: tokens,
          contextWindow: 200000,
          canPickModel: true,
          canPickEffort: true,
          limits: [
            _window(
              'Session (5 h)',
              12,
              resets: DateTime.now().add(
                const Duration(minutes: 72, seconds: 30),
              ),
            ),
            _window('Weekly', weekly, resets: monday),
          ],
        );
    Future<void> open(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }

    Color? colour(WidgetTester tester, String text) =>
        tester.widget<Text>(find.text(text)).style!.color;

    setUp(picks.clear);

    testWidgets('no percentage is printed; the model chip picks the model, and '
        "the card's Effort row the effort", (tester) async {
      await tester.pumpWidget(chip(info()));
      expect(find.textContaining('%'), findsNothing);
      expect(find.text('high'), findsOneWidget);
      expect(find.byType(ContextGauge), findsOneWidget);
      await open(tester, 'model-chip');
      expect(find.text('5-hour limit'), findsNothing, reason: 'not the card');
      expect(find.text('Applies to the next message · /model'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('choice-haiku')));
      await tester.pumpAndSettle();
      for (final id in ['max', 'default']) {
        await open(tester, 'info-chip');
        await tester.tap(find.byKey(const ValueKey('detail-Effort')));
        await tester.pumpAndSettle();
        expect(find.text('Xhigh'), findsOneWidget);
        await tester.ensureVisible(find.byKey(ValueKey('effort-$id')));
        await tester.tap(find.byKey(ValueKey('effort-$id')));
        await tester.pumpAndSettle();
      }
      expect(picks, ['model haiku', 'effort max', 'effort Default']);
    });

    testWidgets("the model chip's menu offers Default and each family, marks "
        'the one in use, and lists the efforts as rows', (tester) async {
      await tester.pumpWidget(chip(info()));
      await open(tester, 'model-chip');
      for (final line in [
        'What your account uses',
        'Deep work',
        'Everyday coding',
        'Hardest problems',
        'Quick answers',
      ]) {
        expect(find.text(line), findsOneWidget, reason: line);
      }
      // The version is known only for the one in use.
      expect(find.text('Opus 5.5'), findsNWidgets(2));
      expect(find.text('Sonnet'), findsOneWidget);
      TuiMenuRow effort(String id) =>
          tester.widget(find.byKey(ValueKey('effort-$id')));
      final ids = ['default', ...ChatEffort.levels];
      expect(
        [for (final id in ids) effort(id).label],
        ['Default', 'Low', 'Medium', 'High', 'Xhigh', 'Max'],
      );
      expect(
        [for (final id in ids) effort(id).checked],
        [false, false, false, true, false, false],
      );
      expect(effort('high').tooltip, 'Thinks longer · slower · more tokens');
      await tester.tap(find.byKey(const ValueKey('effort-low')));
      await tester.pumpAndSettle();
      await open(tester, 'model-chip');
      await tester.tap(find.byKey(const ValueKey('choice-default')));
      await tester.pumpAndSettle();
      expect(picks, ['effort low', 'model default']);
    });

    testWidgets('a session on Default ticks Default, and one that reported no '
        'model says Default on the chip', (tester) async {
      await tester.pumpWidget(
        chip(
          const ComposerInfo(
            modelName: 'Opus 5.5',
            modelId: 'claude-opus-5-5',
            modelAlias: 'default',
            canPickModel: true,
          ),
        ),
      );
      await open(tester, 'model-chip');
      // The row keeps its name: the version belongs to what it resolved to.
      expect(find.text('Default'), findsOneWidget);
      expect(find.byKey(const ValueKey('effort-default')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('choice-default')),
          matching: find.text('✓'),
        ),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      await tester.pumpWidget(chip(const ComposerInfo()));
      expect(find.text('Default'), findsOneWidget);
    });

    testWidgets('the ring is yellow from 80% and says its figures on hover', (
      tester,
    ) async {
      await tester.pumpWidget(chip(info(tokens: 174000, weekly: 12)));
      final gauge = tester.widget<ContextGauge>(find.byType(ContextGauge));
      expect(gauge.warn, true);
      expect(gauge.warnColor, isNull, reason: "the gauge's own yellow");
      expect(
        tester
            .widgetList<TuiTooltip>(find.byType(TuiTooltip))
            .map((t) => t.message),
        contains(
          'Context 87% used\n174k of 200k tokens · 26k left\n'
          'Limit 12% used\nClick for session details',
        ),
      );
    });

    testWidgets('the ring opens the SESSION card: the weekly limit says the '
        'day, and 80% of the context and 90% of a limit are red', (
      tester,
    ) async {
      await tester.pumpWidget(chip(info()));
      await open(tester, 'info-chip');
      expect(find.text('SESSION'), findsOneWidget);
      expect(find.text('resets in 1h 12m'), findsOneWidget);
      expect(find.text('resets Mon 09:00'), findsOneWidget);
      final p = TermulThemeData.of(tester.element(find.byType(InfoChip).first))
          .palette;
      expect(colour(tester, '160k of 200k'), p.red);
      expect(colour(tester, 'resets Mon 09:00'), p.red);
      expect(colour(tester, 'resets in 1h 12m'), isNot(p.red));
    });

    testWidgets('below 80% and 90% nothing is red', (tester) async {
      await tester.pumpWidget(chip(info(tokens: 158000, weekly: 89)));
      await open(tester, 'info-chip');
      final p = TermulThemeData.of(tester.element(find.byType(InfoChip).first))
          .palette;
      expect(colour(tester, '158k of 200k'), isNot(p.red));
      expect(colour(tester, 'resets Mon 09:00'), isNot(p.red));
    });

    testWidgets("the chat tab's chip is as it was", (tester) async {
      await tester.pumpWidget(chip(info(), split: false));
      expect(find.text('80%'), findsOneWidget);
      expect(find.byKey(const ValueKey('model-chip')), findsNothing);
    });
  });

  group('the info chip', () {
    Widget chip(ComposerInfo info, {VoidCallback? onCompact}) => _app(
      InfoChip(
        listenable: ValueNotifier(0),
        info: () => info,
        onPickModel: (_) {},
        onPickEffort: (_) {},
        onCompact: onCompact,
      ),
    );

    testWidgets(
      'reads model · effort · context %, and nothing it was not told',
      (tester) async {
        await tester.pumpWidget(
          chip(
            const ComposerInfo(
              modelName: 'Opus 5.5',
              effort: 'medium',
              contextTokens: 56200,
              contextWindow: 200000,
            ),
          ),
        );
        expect(find.text('Opus 5.5'), findsOneWidget);
        expect(find.text('med'), findsOneWidget);
        expect(find.text('28%'), findsOneWidget);
        expect(find.byType(ContextGauge), findsOneWidget);
        expect(find.byKey(const ValueKey('limit-dot')), findsNothing);

        // No effort and no context reported: neither is drawn, no 0%.
        await tester.pumpWidget(
          chip(const ComposerInfo(modelName: 'Opus 5.5')),
        );
        expect(find.text('med'), findsNothing);
        expect(find.byType(ContextGauge), findsNothing);
        expect(find.textContaining('%'), findsNothing);
      },
    );

    testWidgets('a dot shows from 70% of a limit, amber, and red from 90%', (
      tester,
    ) async {
      Color? dot() =>
          tester.widget<TuiDot>(find.byKey(const ValueKey('limit-dot'))).color;
      await tester.pumpWidget(
        chip(
          ComposerInfo(modelName: 'Opus 5.5', limits: [_window('Weekly', 69)]),
        ),
      );
      expect(find.byKey(const ValueKey('limit-dot')), findsNothing);

      await tester.pumpWidget(
        chip(
          ComposerInfo(
            modelName: 'Opus 5.5',
            limits: [_window('Session (5 h)', 12), _window('Weekly', 70)],
          ),
        ),
      );
      final p = TermulThemeData.of(tester.element(find.byType(InfoChip).first))
          .palette;
      expect(dot(), p.yellow);

      await tester.pumpWidget(
        chip(
          ComposerInfo(
            modelName: 'Opus 5.5',
            limits: [_window('Session (5 h)', 90)],
          ),
        ),
      );
      expect(dot(), p.red);
    });

    testWidgets('the ring turns amber from 85% of the window', (tester) async {
      await tester.pumpWidget(
        chip(
          const ComposerInfo(
            modelName: 'Opus 5.5',
            contextTokens: 169000,
            contextWindow: 200000,
          ),
        ),
      );
      expect(
        tester.widget<ContextGauge>(find.byType(ContextGauge)).warn,
        false,
      );
      await tester.pumpWidget(
        chip(
          const ComposerInfo(
            modelName: 'Opus 5.5',
            contextTokens: 170000,
            contextWindow: 200000,
          ),
        ),
      );
      expect(tester.widget<ContextGauge>(find.byType(ContextGauge)).warn, true);
    });

    Future<void> open(WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        chip(
          ComposerInfo(
            modelName: 'Opus 5.5',
            contextTokens: 56000,
            contextWindow: 200000,
            limits: [
              _window('None', 0),
              _window('Quarter', 25),
              _window('Full', 100),
              _window('Over', 130),
            ],
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('info-chip')));
      await tester.pumpAndSettle();
    }

    testWidgets('each bar in the details fills to its percentage, and no '
        'further than full', (tester) async {
      await open(tester);
      final bars = find.byType(TuiProgressBar);
      const fractions = [0.28, 0.0, 0.25, 1.0, 1.0];
      expect(bars, findsNWidgets(fractions.length));
      for (final (n, fraction) in fractions.indexed) {
        final track = tester.getSize(bars.at(n));
        final fill = tester.getSize(
          find.descendant(of: bars.at(n), matching: find.byType(ColoredBox)),
        );
        expect(track.width, greaterThan(100));
        expect(fill.width, closeTo(track.width * fraction, 0.5), reason: '$n');
        expect(fill.height, 4, reason: '$n');
      }
    });

    testWidgets('the details give a percentage on hover, a tap or a long press '
        'over its row, and not in the row', (tester) async {
      await open(tester);
      Future<void> away() async {
        await tester.tapAt(const Offset(2, 700));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
      }

      // The chip's own 28% is the one there is before the row is asked.
      expect(find.text('28%'), findsOneWidget);
      for (final gone in ['0%', '25%', '100%', '130%']) {
        expect(find.text(gone), findsNothing, reason: gone);
      }

      // Hover, over the name and over the bar.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(2, 700));
      for (final (at, percent) in [
        (find.text('Quarter'), '25%'),
        (find.byType(TuiProgressBar).last, '130%'),
      ]) {
        await mouse.moveTo(tester.getCenter(at));
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.text(percent), findsOneWidget, reason: percent);
        await mouse.moveTo(const Offset(2, 700));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.text(percent), findsNothing, reason: percent);
      }
      await mouse.removePointer();

      await tester.tap(find.byType(TuiProgressBar).at(3));
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsOneWidget);
      await away();

      // A tap away closes the details too.
      if (find.text('Quarter').evaluate().isEmpty) await open(tester);
      await tester.longPress(find.byType(TuiProgressBar).first);
      await tester.pumpAndSettle();
      expect(find.text('28%'), findsNWidgets(2));
    });

    testWidgets('a click opens the details: only what was reported, the reset '
        'in red from 90%, and Compact now', (tester) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var compacted = 0;
      final now = chatNow();
      await tester.pumpWidget(
        chip(
          ComposerInfo(
            modelId: 'claude-opus-5-5',
            modelName: 'Opus 5.5',
            effort: 'medium',
            contextTokens: 56200,
            contextWindow: 200000,
            tokensIn: 48100,
            tokensOut: 8100,
            costUsd: 0.42,
            running: '2 sessions on dev-box',
            canCompact: true,
            limits: [
              _window(
                'Session (5 h)',
                90,
                resets: now.add(const Duration(minutes: 50, seconds: 30)),
              ),
              _window(
                'Weekly',
                12,
                resets: now.add(const Duration(days: 3, hours: 6, minutes: 5)),
              ),
            ],
          ),
          onCompact: () => compacted++,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('info-chip')));
      await tester.pumpAndSettle();
      expect(find.text('claude-opus-5-5'), findsOneWidget);
      expect(find.text('56k of 200k'), findsOneWidget);
      expect(find.text('↑ 48k in'), findsOneWidget);
      expect(find.text('↓ 8.1k out'), findsOneWidget);
      expect(find.text('5-hour limit'), findsOneWidget);
      expect(find.text('Weekly limit'), findsOneWidget);
      expect(find.text('resets in 50m'), findsOneWidget);
      expect(find.text('resets in 3d 6h'), findsOneWidget);
      expect(find.text(r'$0.42'), findsOneWidget);
      expect(find.text('2 sessions on dev-box'), findsOneWidget);
      final p = TermulThemeData.of(tester.element(find.byType(InfoChip).first))
          .palette;
      expect(
        tester.widget<Text>(find.text('resets in 50m').last).style!.color,
        p.red,
      );
      expect(
        tester.widget<Text>(find.text('resets in 3d 6h').last).style!.color,
        isNot(p.red),
      );
      await tester.tap(find.text('Compact now'));
      await tester.pumpAndSettle();
      expect(compacted, 1);
    });

    testWidgets('a figure Claude did not report has no row at all', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(chip(const ComposerInfo(modelName: 'Opus 5.5')));
      await tester.tap(find.byKey(const ValueKey('info-chip')));
      await tester.pumpAndSettle();
      expect(find.text('Model'), findsOneWidget);
      for (final row in [
        'Effort',
        'Context',
        'Tokens',
        '5-hour limit',
        'Weekly limit',
        'Session cost',
        'Running',
      ]) {
        expect(find.text(row), findsNothing, reason: row);
      }
      expect(find.text('Compact now'), findsNothing);
    });

    testWidgets('on a phone the details are a bottom sheet', (tester) async {
      tester.view
        ..physicalSize = const Size(390, 700)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        chip(
          const ComposerInfo(
            modelName: 'Opus 5.5',
            effort: 'medium',
            contextTokens: 56200,
            contextWindow: 200000,
          ),
        ),
      );
      // A phone drops the version: Opus, not Opus 5.5.
      expect(find.text('Opus'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('info-chip')));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('Context'), findsOneWidget);
    });

    testWidgets('the model picker checks the one in use and says 1M context '
        'only where Claude reported that window', (tester) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? picked;
      await tester.pumpWidget(
        _app(
          InfoChip(
            listenable: ValueNotifier(0),
            info: () => const ComposerInfo(
              modelId: 'claude-opus-5-5',
              modelName: 'Opus 5.5',
              contextTokens: 1000,
              contextWindow: 1000000,
              canPickModel: true,
            ),
            onPickModel: (alias) => picked = alias,
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('info-chip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('detail-Model')));
      await tester.pumpAndSettle();
      expect(find.text('Opus 5.5'), findsNWidgets(2));
      for (final name in ['Sonnet', 'Haiku', 'Fable']) {
        expect(find.text(name), findsOneWidget, reason: name);
      }
      expect(find.text('1M context'), findsOneWidget);
      expect(find.text('✓'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('choice-haiku')));
      await tester.pumpAndSettle();
      expect(picked, 'haiku');
    });

    testWidgets('the effort picker lists the five levels and warns on the '
        'high ones', (tester) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? picked;
      await tester.pumpWidget(
        _app(
          InfoChip(
            listenable: ValueNotifier(0),
            info: () => const ComposerInfo(
              modelName: 'Opus 5.5',
              effort: 'medium',
              canPickEffort: true,
            ),
            onPickEffort: (level) => picked = level,
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('info-chip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('detail-Effort')));
      await tester.pumpAndSettle();
      for (final level in ChatEffort.levels) {
        expect(find.byKey(ValueKey('choice-$level')), findsOneWidget);
      }
      // What a level costs is said on hover.
      expect(
        [
          for (final level in ChatEffort.levels)
            tester
                .widget<TuiMenuRow>(find.byKey(ValueKey('choice-$level')))
                .tooltip,
        ],
        [
          'Quick answers',
          'Default balance',
          'Thinks longer · slower · more tokens',
          'Thinks much longer · slower · more tokens',
          'Deepest thinking · slowest · most tokens',
        ],
      );
      await tester.tap(find.byKey(const ValueKey('choice-xhigh')));
      await tester.pumpAndSettle();
      expect(picked, 'xhigh');
    });
  });

  // After a pick the name and the window Claude reported are still the last
  // turn's model, until a turn runs on the new one.
  group('a model picked since the last turn', () {
    const rows = {
      'opus': 'Opus',
      'sonnet': 'Sonnet',
      'fable': 'Fable',
      'haiku': 'Haiku',
    };

    Widget chip(InfoChipPart? part, ComposerInfo info) => _app(
      InfoChip(
        key: ValueKey(part),
        part: part,
        listenable: ValueNotifier(0),
        info: () => info,
        onPickModel: (_) {},
      ),
    );

    Finder inRow(String alias, Finder what) => find.descendant(
      of: find.byKey(ValueKey('choice-$alias')),
      matching: what,
    );

    Future<void> tap(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }

    Future<void> away(WidgetTester tester) async {
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
    }

    void wide(WidgetTester tester) {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    // The pick against the last turn's family, by that turn's window.
    for (final (pick, window) in [
      ('sonnet', 1000000),
      ('sonnet', 200000),
      ('opus', 1000000),
      ('opus', 200000),
    ]) {
      testWidgets('Opus 5.5 reported with $window, $pick picked', (
        tester,
      ) async {
        wide(tester);
        final same = pick == 'opus';
        final name = same ? 'Opus 5.5' : 'Sonnet';
        final badge = same && window == 1000000 ? findsOneWidget : findsNothing;
        final info = ComposerInfo(
          modelId: 'claude-opus-5-5',
          modelName: 'Opus 5.5',
          modelAlias: pick,
          contextWindow: window,
          canPickModel: true,
        );
        // Agent mode's model chip and ring, then Chat mode's one chip.
        for (final part in [InfoChipPart.model, InfoChipPart.ring, null]) {
          await tester.pumpWidget(chip(part, info));
          if (part != InfoChipPart.ring) {
            expect(find.text(name), findsOneWidget, reason: 'chip $part');
          }
          if (part == InfoChipPart.model) {
            await tap(tester, 'model-chip');
          } else {
            await tap(tester, 'info-chip');
            // The details' Model row: the name, and the id only when its.
            expect(
              find.text(name),
              findsNWidgets(part == null ? 2 : 1),
              reason: 'details $part',
            );
            expect(
              find.text('claude-opus-5-5'),
              same ? findsOneWidget : findsNothing,
              reason: 'details $part',
            );
            await tap(tester, 'detail-Model');
          }
          for (final row in rows.entries) {
            expect(
              inRow(row.key, find.text(row.key == pick ? name : row.value)),
              findsOneWidget,
              reason: '${row.key} of $part',
            );
          }
          expect(inRow(pick, find.text('✓')), findsOneWidget);
          expect(inRow(pick, find.text('1M context')), badge);
          expect(find.text('1M context'), badge);
          await away(tester);
        }
      });
    }

    // Default has no family: the chat holds the alias until a turn names one.
    for (final (id, name) in [
      ('default', 'Default'),
      ('claude-opus-5-5', 'Opus 5.5'),
    ]) {
      testWidgets('Default picked, $id reported', (tester) async {
        wide(tester);
        final reported = id != 'default';
        final info = ComposerInfo(
          modelId: id,
          modelName: ChatModel.shortName(id),
          modelAlias: 'default',
          contextWindow: 1000000,
          canPickModel: true,
        );
        await tester.pumpWidget(chip(InfoChipPart.model, info));
        expect(find.text(name), findsOneWidget);
        await tap(tester, 'model-chip');
        expect(inRow('default', find.text('✓')), findsOneWidget);
        expect(
          inRow('default', find.text('1M context')),
          reported ? findsOneWidget : findsNothing,
        );
        await away(tester);
        await tester.pumpWidget(chip(InfoChipPart.ring, info));
        await tap(tester, 'info-chip');
        expect(find.text(name), findsOneWidget);
        // The alias is not said twice, as a name and as an id.
        expect(find.text('default'), findsNothing);
        expect(find.text(id), reported ? findsOneWidget : findsNothing);
        await away(tester);
      });
    }

    // Chat mode after a pick: no id of the new model yet, and the window of
    // the last turn still there.
    testWidgets('no id reported for the pick: no 1M badge', (tester) async {
      wide(tester);
      await tester.pumpWidget(
        chip(
          null,
          const ComposerInfo(
            modelName: 'Sonnet',
            modelAlias: 'sonnet',
            contextWindow: 1000000,
            canPickModel: true,
          ),
        ),
      );
      await tap(tester, 'info-chip');
      await tap(tester, 'detail-Model');
      expect(inRow('sonnet', find.text('Sonnet')), findsOneWidget);
      expect(find.text('1M context'), findsNothing);
    });
  });

  group('the mode chip', () {
    testWidgets('shows the mode, tooltip says Shift+Tab, and Bypass is red', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(ModeChip(mode: ChatPermission.acceptEdits, onPick: (_) {})),
      );
      expect(find.text('Accept edits'), findsOneWidget);
      // A spot of colour before the name, no icon.
      expect(find.byType(TuiDot), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
      expect(
        tester.widget<TuiTooltip>(find.byType(TuiTooltip)).message,
        'Shift+Tab to change',
      );
      final p = TermulThemeData.of(tester.element(find.byType(ModeChip)))
          .palette;
      await tester.pumpWidget(
        _app(ModeChip(mode: ChatPermission.bypass, onPick: (_) {})),
      );
      expect(tester.widget<Text>(find.text('Bypass')).style!.color, p.red);
    });

    testWidgets('on a phone the chip is its icon alone, and its name is in the '
        'tooltip and the spoken label; on a desktop the name shows', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(390, 700)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(ModeChip(mode: ChatPermission.acceptEdits, onPick: (_) {})),
      );
      expect(find.text('Accept edits'), findsNothing);
      expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
      expect(
        tester.widget<TuiTooltip>(find.byType(TuiTooltip)).message,
        'Accept edits · Shift+Tab to change',
      );
      expect(find.bySemanticsLabel('Mode Accept edits'), findsOneWidget);
      // Disabled: the name still leads the reason.
      await tester.pumpWidget(
        _app(
          ModeChip(
            mode: ChatPermission.plan,
            enabled: false,
            disabledHint: 'Read-only.',
            onPick: (_) {},
          ),
        ),
      );
      expect(
        tester.widget<TuiTooltip>(find.byType(TuiTooltip)).message,
        'Plan. Read-only.',
      );
      // A desktop's width keeps the name.
      tester.view.physicalSize = const Size(1280, 720);
      await tester.pumpWidget(
        _app(ModeChip(mode: ChatPermission.plan, onPick: (_) {})),
      );
      expect(find.text('Plan'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('the picker lists the five modes, Manual marked default, and '
        'gives the pick back', (tester) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      ChatPermission? picked;
      await tester.pumpWidget(
        _app(
          ModeChip(
            mode: ChatPermission.manual,
            onPick: (mode) => picked = mode,
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('mode-chip')));
      await tester.pumpAndSettle();
      for (final mode in composerModes) {
        expect(find.byKey(ValueKey('choice-${mode.name}')), findsOneWidget);
      }
      expect(find.text('default'), findsOneWidget);
      expect(find.text('✓'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('choice-plan')));
      await tester.pumpAndSettle();
      expect(picked, ChatPermission.plan);
    });

    testWidgets('a mode that cannot be changed opens nothing', (tester) async {
      await tester.pumpWidget(
        _app(
          ModeChip(
            mode: ChatPermission.plan,
            enabled: false,
            disabledHint: 'Read-only.',
            onPick: (_) => fail('picked'),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('mode-chip')));
      await tester.pumpAndSettle();
      expect(find.text('Auto'), findsNothing);
    });
  });

  group('the context bar', () {
    testWidgets('says how full it is and Compact does what it is given', (
      tester,
    ) async {
      var n = 0;
      await tester.pumpWidget(
        _app(ContextFullBar(percent: 85, onCompact: () => n++)),
      );
      expect(
        find.text('Context 85% full · Compact frees space'),
        findsOneWidget,
      );
      await tester.tap(find.text('Compact'));
      expect(n, 1);
    });
  });
}
