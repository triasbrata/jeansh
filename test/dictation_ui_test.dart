import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/dictation.dart';
import 'package:sshbox/src/ui/agent/agent_composer_extras.dart';
import 'package:sshbox/src/ui/dictation_ui.dart';
import 'package:sshbox/src/ui/settings_index.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_badge.dart';
import 'package:sshbox/src/ui/termul/tui_engine_tile.dart';
import 'package:sshbox/src/ui/termul/tui_menu.dart';
import 'package:sshbox/src/ui/termul/tui_progress.dart';
import 'package:sshbox/src/ui/termul/tui_tooltip.dart';

import 'fake_dictation.dart';

class _LocalModelEngine extends DictationEngine {
  const _LocalModelEngine();

  @override
  String get id => 'local';

  @override
  String get label => 'Local model';

  @override
  String get about => 'Downloaded model on this device. Audio stays here.';

  @override
  String get marker => 'local model';

  @override
  bool get leavesDevice => false;

  @override
  Future<DictationSession> start({
    required void Function(String message) onFailed,
  }) => throw UnimplementedError();
}

Widget _host(Widget child, {TermulPalette palette = TermulPalette.paper}) =>
    MaterialApp(
      theme: TermulTheme.of(palette),
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dictationEngine.value = 'device';
    final device = FakeEngine(onDevice: true);
    final system = FakeEngine(onDevice: false);
    dictationEnginesOverride = [device, system];
  });

  tearDown(() {
    dictationEnginesOverride = null;
    dictationEngine.value = null;
  });

  testWidgets('DictationButton uses TuiIconButton at 16, TuiMenuList for '
      'menu, and a distinct stop button while recording', (tester) async {
    final text = TextEditingController();
    final dictation = Dictation(text, onProblem: (_) {});
    addTearDown(() {
      dictation.dispose();
      text.dispose();
    });

    await tester.pumpWidget(_host(DictationButton(dictation)));
    await tester.pumpAndSettle();

    final button = tester.widget<TuiIconButton>(
      find.byKey(const ValueKey('mic-button')),
    );
    expect(button.iconSize, TermulButtons.icon);
    expect(button.iconSize, 16);

    await tester.longPress(find.byKey(const ValueKey('mic-button')));
    await tester.pumpAndSettle();
    expect(find.byType(TuiMenuList<String>), findsOneWidget);
    expect(find.byKey(const ValueKey('dictation-menu')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('dictation-use-device')),
        matching: find.text('✓'),
      ),
      findsOneWidget,
    );
    expect(find.text('may leave device'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('dictation-use-system')));
    await tester.pumpAndSettle();
    expect(dictationEngine.value, 'system');

    await tester.tap(find.byKey(const ValueKey('mic-button')));
    await tester.pump();
    expect(find.byKey(const ValueKey('mic-button')), findsNothing);
    expect(find.byKey(const ValueKey('dictation-stop')), findsOneWidget);
    dictation.cancel();
    await tester.pump();
  });

  testWidgets('AttachStrip uses one radius (8) for tiles, chips, and +N more', (
    tester,
  ) async {
    List<AttachItem> makeItems() => [
      for (var i = 1; i <= 4; i++)
        AttachItem(
          name: 'f$i.txt',
          subtitle: '1 KB',
          onOpen: () {},
          onRemove: () {},
        ),
    ];

    for (final tiles in [false, true]) {
      await tester.pumpWidget(
        _host(AttachStrip(items: makeItems, tiles: tiles)),
      );
      await tester.pumpAndSettle();

      final itemShape =
          tester
                  .widget<Material>(find.byKey(const ValueKey('attach-f1.txt')))
                  .shape!
              as RoundedRectangleBorder;
      expect(itemShape.borderRadius, TermulInputs.radius);
      expect(itemShape.borderRadius, BorderRadius.circular(8));

      final moreMaterial = find.ancestor(
        of: find.byKey(const ValueKey('attach-more')),
        matching: find.byType(Material),
      );
      final moreShape =
          tester.widget<Material>(moreMaterial.first).shape!
              as RoundedRectangleBorder;
      expect(moreShape.borderRadius, TermulInputs.radius);
      expect(moreShape.borderRadius, BorderRadius.circular(8));

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('attach-f1.txt')),
          matching: find.byType(TuiIconButton),
        ),
        findsOneWidget,
      );
    }
  });

  group('Settings › Dictation engine cards (#849)', () {
    final device = FakeEngine(onDevice: true);
    const local = _LocalModelEngine();
    final system = FakeEngine(onDevice: false);

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      dictationEngine.value = null;
    });

    Future<void> openSettings(
      WidgetTester tester, {
      Size size = const Size(1200, 900),
      TermulPalette palette = TermulPalette.paper,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: TermulTheme.of(palette),
          home: const SettingsPage(initialSection: 'dictation'),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder card(String id) => find.byKey(ValueKey('dictation-engine-$id'));

    Finder checkedIn(String id) => find.descendant(
      of: card(id),
      matching: find.byIcon(Icons.radio_button_checked),
    );

    Finder uncheckedIn(String id) => find.descendant(
      of: card(id),
      matching: find.byIcon(Icons.radio_button_unchecked),
    );

    test('Dictation sits immediately after Chat in Settings nav', () {
      final ids = [for (final s in availableSections()) s.id];
      final chatAt = ids.indexOf('chat');
      final dictationAt = ids.indexOf('dictation');
      expect(chatAt, greaterThanOrEqualTo(0));
      expect(dictationAt, chatAt + 1);
    });

    testWidgets('only supported engines are listed', (tester) async {
      dictationEnginesOverride = [device, local, system];
      await openSettings(tester);
      expect(find.byType(TuiEngineTile), findsNWidgets(3));
      expect(card('device'), findsOneWidget);
      expect(card('local'), findsOneWidget);
      expect(card('system'), findsOneWidget);
      expect(find.text('Where speech is turned into text'), findsOneWidget);

      dictationEnginesOverride = [local, system];
      await openSettings(tester);
      expect(find.byType(TuiEngineTile), findsNWidgets(2));
      expect(card('device'), findsNothing);
      expect(card('local'), findsOneWidget);
      expect(card('system'), findsOneWidget);

      dictationEnginesOverride = const [];
      await openSettings(tester);
      expect(find.byType(TuiEngineTile), findsNothing);
      expect(
        find.text('This device has no speech recognition.'),
        findsOneWidget,
      );
    });

    testWidgets('System service is never the default', (tester) async {
      dictationEnginesOverride = [system];
      await openSettings(tester);
      expect(find.byIcon(Icons.radio_button_checked), findsNothing);
      expect(uncheckedIn('system'), findsOneWidget);
      expect(dictationEngine.value, isNull);

      dictationEnginesOverride = [system, device];
      await openSettings(tester);
      expect(checkedIn('device'), findsOneWidget);
      expect(uncheckedIn('system'), findsOneWidget);
      expect(dictationEngine.value, isNull);
    });

    testWidgets('the chosen card is marked and saved', (tester) async {
      dictationEnginesOverride = [device, system];
      await openSettings(tester);
      expect(checkedIn('device'), findsOneWidget);

      await tester.tap(card('system'));
      await tester.pumpAndSettle();
      expect(dictationEngine.value, 'system');
      expect(checkedIn('system'), findsOneWidget);
      expect(uncheckedIn('device'), findsOneWidget);

      final reloaded = DictationEngineSetting();
      await reloaded.load();
      expect(reloaded.value, 'system');

      // Leaving and reopening preserves the selection.
      await openSettings(tester);
      expect(checkedIn('system'), findsOneWidget);
      expect(uncheckedIn('device'), findsOneWidget);
    });

    testWidgets('all three cards use theme tokens and warning badge across '
        'light and dark palettes', (tester) async {
      for (final palette in [TermulPalette.paper, TermulPalette.paperDark]) {
        await tester.pumpWidget(
          _host(
            SizedBox(
              width: 480,
              child: DictationOptions(
                engines: [device, local, system],
                chosen: 'device',
                onPick: (_) {},
              ),
            ),
            palette: palette,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('On this device'), findsOneWidget);
        expect(find.text('Local model'), findsOneWidget);
        expect(find.text('System service'), findsOneWidget);
        expect(
          find.descendant(of: card('system'), matching: find.byType(TuiBadge)),
          findsOneWidget,
        );
        expect(find.text('may leave device'), findsOneWidget);

        final selectedMaterial = tester.widget<Material>(
          find
              .descendant(of: card('device'), matching: find.byType(Material))
              .first,
        );
        expect(selectedMaterial.color, palette.selection);
        final selectedShape = selectedMaterial.shape! as RoundedRectangleBorder;
        expect(selectedShape.side.color, palette.accent);

        final idleMaterial = tester.widget<Material>(
          find
              .descendant(of: card('system'), matching: find.byType(Material))
              .first,
        );
        expect(idleMaterial.color, palette.panel);
        final idleShape = idleMaterial.shape! as RoundedRectangleBorder;
        expect(idleShape.side.color, palette.border);

        final warningText = tester.widget<Text>(find.text(system.about));
        expect(warningText.style?.color, palette.yellow);
      }
    });

    testWidgets('Local model shows Download, progress, Retry, and Remove '
        'states', (tester) async {
      final picked = <String>[];
      var downloads = 0;
      var retries = 0;
      var removes = 0;

      Widget options(TuiEngineModelState state, {String? chosen = 'device'}) =>
          _host(
            SizedBox(
              width: 480,
              child: DictationOptions(
                engines: [device, local, system],
                chosen: chosen,
                modelStates: {'local': state},
                onPick: (e) => picked.add(e.id),
                onDownload: (_) => downloads++,
                onRetry: (_) => retries++,
                onRemove: (_) => removes++,
              ),
            ),
          );

      // Available: shows size and Download, not selectable yet.
      await tester.pumpWidget(
        options(
          const TuiEngineModelState(
            status: TuiEngineModelStatus.available,
            sizeLabel: '142 MB',
          ),
          chosen: 'local',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('142 MB'), findsOneWidget);
      expect(checkedIn('local'), findsNothing);
      await tester.tap(find.text('Local model'));
      await tester.pump();
      expect(picked, isEmpty);
      await tester.tap(find.text('Download'));
      await tester.pump();
      expect(downloads, 1);

      // Downloading: shows determinate progress bar and percentage.
      await tester.pumpWidget(
        options(
          const TuiEngineModelState(
            status: TuiEngineModelStatus.downloading,
            sizeLabel: '142 MB',
            progress: 0.45,
          ),
          chosen: 'local',
        ),
      );
      await tester.pump();
      expect(
        find.descendant(of: card('local'), matching: find.byType(TuiProgress)),
        findsOneWidget,
      );
      expect(find.text('Downloading (142 MB)…  45%'), findsOneWidget);
      expect(checkedIn('local'), findsNothing);

      // Failed: shows failure reason and Retry button.
      await tester.pumpWidget(
        options(
          const TuiEngineModelState(
            status: TuiEngineModelStatus.failed,
            error: 'Connection dropped',
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Connection dropped'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(retries, 1);

      // Ready: shows size on disk, Remove button, and becomes selectable.
      await tester.pumpWidget(
        options(
          const TuiEngineModelState(
            status: TuiEngineModelStatus.ready,
            sizeLabel: '142 MB on disk',
          ),
        ),
      );
      await tester.pump();
      expect(find.text('142 MB on disk'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
      await tester.tap(find.text('Remove'));
      await tester.pump();
      expect(removes, 1);
      expect(picked, isEmpty);

      await tester.tap(find.text('Local model'));
      await tester.pump();
      expect(picked, ['local']);
    });

    testWidgets('renders cleanly on phone width', (tester) async {
      dictationEnginesOverride = [device, local, system];
      await openSettings(tester, size: const Size(390, 844));
      expect(find.byType(TuiEngineTile), findsNWidgets(3));
      expect(checkedIn('device'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
