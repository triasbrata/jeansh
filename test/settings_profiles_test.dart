import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/ui/settings_index.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/termul/tui_look_panel.dart';
import 'package:sshbox/src/ui/termul/tui_side_list.dart';

Finder get _name => find.byWidgetPredicate(
  (w) => w is TextField && w.controller?.text == profileStore.active.name,
);

/// What is on disk of the profile that is open.
Future<Map<String, dynamic>> _saved() async {
  final prefs = await SharedPreferences.getInstance();
  final json = jsonDecode(prefs.getString(ProfileStore.storageKey) ?? '{}');
  return ((json['profiles'] ?? []) as List)
          .cast<Map<String, dynamic>>()
          .where((p) => p['id'] == profileStore.activeId)
          .firstOrNull ??
      const {};
}

Future<void> _open(
  WidgetTester tester, {
  Size size = const Size(1000, 900),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    const MaterialApp(home: SettingsPage(initialSection: 'profiles')),
  );
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    profileStore.reset();
    settingsSection.value = null;
  });
  tearDown(() {
    profileStore.reset();
    settingsSection.value = null;
  });

  testWidgets('Profiles is the first section: the name and the Theme panel', (
    tester,
  ) async {
    expect(settingsSections.first.id, 'profiles');
    await _open(tester);
    expect(find.byType(TuiLookPanel), findsOneWidget);
    expect(_name, findsOneWidget);
    // Theme no longer has a colour of its own to set.
    await tester.tap(
      find.descendant(
        of: find.byType(TuiSideList),
        matching: find.text('Theme'),
      ),
    );
    await tester.pump();
    expect(find.text('Space colour'), findsNothing);
    expect(find.byType(TuiLookPanel), findsNothing);
    expect(searchSettings('space colour').first.id, 'profiles.colour');
  });

  testWidgets('a drag shows at once and is written when it ends', (
    tester,
  ) async {
    await _open(tester);
    final drag = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel('Main colour')),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(40, 30));
    await tester.pump();
    final shown = profileStore.active.colour;
    expect(shown, isNot(ProfileColour.blue));
    expect(await _saved(), isEmpty);
    await drag.up();
    await tester.pump();
    expect(profileStore.active.colour, shown);
    expect((await _saved())['look']['dots'], hasLength(1));
  });

  testWidgets('a preset picked is the open profile\'s, and each profile has '
      'its own panel', (tester) async {
    await profileStore.create('Work', ProfileColour.green);
    await _open(tester);
    await tester.tap(find.bySemanticsLabel('Teal'));
    await tester.pump();
    expect(profileStore.active.colour, ProfileColour.teal);
    expect((await _saved())['colour'], 'teal');

    await profileStore.select(defaultProfileId);
    await tester.pump();
    expect(profileStore.active.colour, ProfileColour.blue);
    expect(_name, findsOneWidget);
  });

  testWidgets('the name is kept on Enter and on leaving, never a blank one or '
      'another profile\'s', (tester) async {
    await profileStore.create('Work', ProfileColour.green);
    await _open(tester);

    await tester.enterText(_name, 'Office');
    expect(profileStore.active.name, 'Work');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(profileStore.active.name, 'Office');

    await tester.enterText(find.byType(TextField).last, 'personal');
    await tester.pump();
    expect(find.text("A profile named 'personal' already exists"), findsOne);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(profileStore.active.name, 'Office');

    // Leaving the field keeps it.
    await tester.enterText(find.byType(TextField).last, 'Shop');
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    expect(profileStore.active.name, 'Shop');

    // So does leaving the page with the field still focused.
    await tester.enterText(find.byType(TextField).last, 'Depot');
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(profileStore.active.name, 'Depot');
  });

  testWidgets('a rename from the profile menu shows in the field', (
    tester,
  ) async {
    await _open(tester);
    await profileStore.rename(defaultProfileId, 'Home');
    await tester.pump();
    expect(_name, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(profileStore.active.name, 'Home');
  });

  testWidgets('it fits a phone', (tester) async {
    await _open(tester, size: const Size(360, 740));
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(TuiLookPanel)).width,
      lessThanOrEqualTo(360),
    );
  });
}
