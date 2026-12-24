import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/settings_rows.dart';
import 'package:sshbox/src/ui/termul/tui_side_list.dart';
import 'package:sshbox/src/ui/tui.dart';

Future<void> _open(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1000, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: const SettingsPage(initialSection: 'agents'),
    ),
  );
  await tester.pump();
}

/// What the box named [label] shows.
String _box(WidgetTester tester, String label) => tester
    .widget<SelectBox>(
      find.byWidgetPredicate((w) => w is SelectBox && w.label == label),
    )
    .value;

/// The permission mode's segment that is picked.
String _picked(WidgetTester tester) => tester
    .widget<SegmentedChoice<String>>(find.byType(SegmentedChoice<String>))
    .value;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await agentDefaults.load();
  });
  tearDown(() async {
    await agentDefaults.setModel('default');
    await agentDefaults.setPermission('default');
    await agentDefaults.setIdle('15m');
    await agentDefaults.setEffort(null);
  });

  testWidgets('the model box picks the effort too, and both are kept', (
    tester,
  ) async {
    await _open(tester);
    Future<void> pick(String option) async {
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is SelectBox && w.label == 'Default model',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(option));
      await tester.pumpAndSettle();
    }

    await pick('High effort');
    expect(agentDefaults.effort.value, 'high');
    expect(agentDefaults.value.model, 'default');
    expect(_box(tester, 'Default model'), 'Default · High effort');
    final back = AgentDefaults();
    await back.load();
    expect(back.effort.value, 'high');

    await pick('Default effort');
    expect(agentDefaults.effort.value, isNull);
    expect(_box(tester, 'Default model'), 'Default');
    await back.load();
    expect(back.effort.value, isNull);
  });

  testWidgets('Agents is a section with the model and the permission '
      'mode, each as saved', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sshbox.agent.defaultModel': 'sonnet',
      'sshbox.agent.defaultPermission': 'plan',
    });
    await agentDefaults.load();
    await _open(tester);
    expect(
      find.descendant(
        of: find.byType(TuiSideList),
        matching: find.text('Agents'),
      ),
      findsOneWidget,
    );
    expect(find.text('Default model'), findsOneWidget);
    expect(find.text('Default permission mode'), findsOneWidget);
    expect(_box(tester, 'Default model'), 'Sonnet');
    expect(_picked(tester), 'plan');
  });

  testWidgets('a pick is applied at once and kept for the next start', (
    tester,
  ) async {
    await _open(tester);
    await tester.tap(find.text('Default'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Haiku').last);
    await tester.pumpAndSettle();
    expect(agentDefaults.value.model, 'haiku');
    final back = AgentDefaults();
    await back.load();
    expect(back.value.model, 'haiku');
  });

  testWidgets('Sleep when idle for offers 5, 15, 30, 60 minutes and Never, '
      'and a pick is kept', (tester) async {
    SharedPreferences.setMockInitialValues({'sshbox.agent.defaultIdle': '30m'});
    await agentDefaults.load();
    await _open(tester);
    expect(find.text('Sleep when idle for'), findsOneWidget);
    expect(_box(tester, 'Sleep when idle for'), '30 min');
    await tester.tap(find.text('30 min'));
    await tester.pumpAndSettle();
    for (final l in ['5 min', '15 min', '60 min', 'Never']) {
      expect(find.text(l), findsWidgets, reason: l);
    }
    await tester.tap(find.text('Never').last);
    await tester.pumpAndSettle();
    expect(agentDefaults.idle.value, 'never');
    final back = AgentDefaults();
    await back.load();
    expect(back.idle.value, 'never');
    // Something that is not a choice is the fallback.
    SharedPreferences.setMockInitialValues({'sshbox.agent.defaultIdle': '3d'});
    await back.load();
    expect(back.idle.value, '15m');
  });

  testWidgets('Bypass asks first, and Cancel leaves the setting as it was', (
    tester,
  ) async {
    await _open(tester);
    await tester.tap(find.text('Bypass'));
    await tester.pumpAndSettle();
    expect(find.text('TURN ON BYPASS?'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('cancel'));
    await tester.pumpAndSettle();
    expect(agentDefaults.value.permission, 'default');
    await tester.tap(find.text('Bypass'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Turn on Bypass'));
    await tester.pumpAndSettle();
    expect(agentDefaults.value.permission, 'bypassPermissions');
  });
}
