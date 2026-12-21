import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/settings_page.dart';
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

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await agentDefaults.load();
  });
  tearDown(() async {
    await agentDefaults.setModel('default');
    await agentDefaults.setPermission('default');
    await agentDefaults.setIdle('15m');
  });

  testWidgets('New agents is a section with the model and the permission '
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
        matching: find.text('New agents'),
      ),
      findsOneWidget,
    );
    expect(find.text('DEFAULT MODEL'), findsOneWidget);
    expect(find.text('DEFAULT PERMISSION MODE'), findsOneWidget);
    expect(find.text('SONNET'), findsOneWidget);
    expect(find.text('PLAN'), findsOneWidget);
  });

  testWidgets('a pick is applied at once and kept for the next start', (
    tester,
  ) async {
    await _open(tester);
    await tester.tap(find.text('DEFAULT').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('HAIKU').last);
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
    expect(find.text('SLEEP WHEN IDLE FOR'), findsOneWidget);
    expect(find.text('30 MIN'), findsOneWidget);
    await tester.tap(find.text('30 MIN'));
    await tester.pumpAndSettle();
    for (final l in ['5 MIN', '15 MIN', '60 MIN', 'NEVER']) {
      expect(find.text(l), findsWidgets, reason: l);
    }
    await tester.tap(find.text('NEVER').last);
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
    await tester.tap(find.text('MANUAL').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('BYPASS').last);
    await tester.pumpAndSettle();
    expect(find.text('TURN ON BYPASS?'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('cancel'));
    await tester.pumpAndSettle();
    expect(agentDefaults.value.permission, 'default');
    await tester.tap(find.text('MANUAL').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('BYPASS').last);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Turn on Bypass'));
    await tester.pumpAndSettle();
    expect(agentDefaults.value.permission, 'bypassPermissions');
  });
}
