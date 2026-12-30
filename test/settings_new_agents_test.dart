import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/settings_index.dart';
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
    await agentDefaults.setNotify(true);
    await agentDefaults.setEffort(null);
  });

  testWidgets('a default effort is saved and shown in the box', (tester) async {
    await _open(tester);
    Future<void> open() async {
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is SelectBox && w.label == 'Default model',
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> pick(String key) async {
      await open();
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }

    Future<void> effort(String key) async {
      await open();
      await tester.tap(find.byKey(const ValueKey('menu-effort')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }

    // The composer's menu: the models, then the efforts behind their row.
    await open();
    expect(find.byKey(const ValueKey('choice-sonnet')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-effort')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('effort-default')), findsOneWidget);
    // What it says of a running agent is not said of a default.
    expect(find.textContaining('next message'), findsNothing);
    // Under the box, which is high on the page, and all of it on the screen.
    final box = tester.getRect(find.byType(SelectBox).first);
    final row = tester.getRect(find.byKey(const ValueKey('effort-max')));
    expect(
      tester.getRect(find.byKey(const ValueKey('choice-default'))).top,
      greaterThan(box.bottom),
    );
    expect(row.bottom, lessThan(900));
    // Esc, then a tap outside: closed with nothing changed.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('effort-max')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-effort')), findsNothing);
    await open();
    await tester.tapAt(const Offset(10, 890));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('effort-max')), findsNothing);
    expect(agentDefaults.effort.value, isNull);
    expect(_box(tester, 'Default model'), 'Default');

    await effort('effort-high');
    expect(agentDefaults.effort.value, 'high');
    expect(agentDefaults.value.model, 'default');
    expect(_box(tester, 'Default model'), 'Default · High effort');
    final back = AgentDefaults();
    await back.load();
    expect(back.effort.value, 'high');

    await pick('choice-opus');
    expect(_box(tester, 'Default model'), 'Opus · High effort');

    await effort('effort-default');
    expect(agentDefaults.effort.value, isNull);
    expect(_box(tester, 'Default model'), 'Opus');
    await back.load();
    expect(back.effort.value, isNull);
  });

  testWidgets('on a phone the default model menu is a sheet, as the '
      "composer's is", (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.view
      ..physicalSize = const Size(390, 850)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: const SettingsPage(initialSection: 'agents'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is SelectBox && w.label == 'Default model',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-effort')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('effort-max')));
    await tester.pumpAndSettle();
    expect(_box(tester, 'Default model'), 'Default · Max effort');
    expect(tester.takeException(), isNull);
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
    expect(find.text('Turn on Bypass?'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Cancel'));
    await tester.pumpAndSettle();
    expect(agentDefaults.value.permission, 'default');
    await tester.tap(find.text('Bypass'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Turn on Bypass'));
    await tester.pumpAndSettle();
    expect(agentDefaults.value.permission, 'bypassPermissions');
  });

  testWidgets('the notify switch is saved and read at start', (tester) async {
    await _open(tester);
    final row = find.byType(TuiSwitch);
    expect(find.text('Notify when an agent needs you'), findsOneWidget);
    expect(find.text('Permission requests and questions'), findsOneWidget);
    // Never touched: on.
    expect(tester.widget<TuiSwitch>(row).value, isTrue);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(tester.widget<TuiSwitch>(row).value, isFalse);
    final back = AgentDefaults();
    await back.load();
    expect(back.notify.value, isFalse);
  });

  testWidgets('on a phone the notify row is its name alone', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: const SettingsPage(initialSection: 'agents'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Notify when an agent needs you'), findsOneWidget);
    expect(find.text('Permission requests and questions'), findsNothing);
  });

  test('search finds the notify switch', () {
    for (final word in ['notify', 'permission', 'question']) {
      expect(
        searchSettings(word).map((e) => e.id),
        contains('agents.notify'),
        reason: word,
      );
    }
  });

  testWidgets('where the system refused notifications the row says so, offers '
      'its settings and does not turn on', (tester) async {
    var allowed = false;
    var opened = 0;
    final messenger = tester.binding.defaultBinaryMessenger;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    messenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async => call.method == 'areNotificationsEnabled' ? allowed : null,
    );
    messenger.setMockMethodCallHandler(const MethodChannel('sshbox/share'), (
      call,
    ) async {
      if (call.method == 'openNotificationSettings') opened++;
      return null;
    });
    await _open(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('Notifications are off for'), findsOneWidget);
    // On by default, and it can be turned off, but not on again.
    expect(agentDefaults.notify.value, isTrue);
    await tester.tap(find.byType(TuiSwitch));
    await tester.pumpAndSettle();
    expect(agentDefaults.notify.value, isFalse);
    await tester.tap(find.byType(TuiSwitch));
    await tester.pumpAndSettle();
    expect(agentDefaults.notify.value, isFalse);
    await tester.tap(find.bySemanticsLabel('Open settings'));
    await tester.pumpAndSettle();
    expect(opened, 1);

    // Allowed there, and back: the row is plain again and turns on.
    allowed = true;
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('Notifications are off for'), findsNothing);
    await tester.tap(find.byType(TuiSwitch));
    await tester.pumpAndSettle();
    expect(agentDefaults.notify.value, isTrue);
  });
}
