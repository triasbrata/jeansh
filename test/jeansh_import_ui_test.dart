// Import from Jeansh (#1246) on screen: Settings, the dialogs and the first
// start's setup.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/sync/jeansh_import.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/setup/setup_intro.dart';
import 'package:sshbox/src/ui/setup/setup_wizard.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'support/jeansh_plist.dart';

final _mac = TargetPlatformVariant.only(TargetPlatform.macOS);
final _row = find.widgetWithText(TuiButton, 'Import…');
final _thisMac = find.widgetWithText(TuiButton, 'Jeansh on this Mac');
final _aFile = find.widgetWithText(TuiButton, 'From a file…');
final _import = find.widgetWithText(TuiButton, 'Import');

/// Not pumpAndSettle: a focused field's cursor never settles.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _press(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _frames(tester);
}

Future<SharedPreferences> _start(
  WidgetTester tester,
  Widget home, {
  Uint8List? domain,
  String? path,
}) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(() => jeanshSource = const JeanshSource());
  jeanshSource = FakeJeansh(bytes: domain, path: path);
  SharedPreferences.setMockInitialValues({});
  await profileStore.load();
  await appTheme.load();
  await tabLayout.load();
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(termulPaletteOf(null, Brightness.dark)),
      home: home,
    ),
  );
  await _frames(tester);
  return SharedPreferences.getInstance();
}

Future<SharedPreferences> _settings(
  WidgetTester tester, {
  Uint8List? domain,
  String? path,
}) => _start(
  tester,
  const SettingsPage(initialSection: 'profiles'),
  domain: domain,
  path: path,
);

void main() {
  testWidgets(
    'a Mac has the Settings row, Linux has not',
    (tester) async {
      await _settings(tester);

      expect(
        _row,
        defaultTargetPlatform == TargetPlatform.macOS
            ? findsOneWidget
            : findsNothing,
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );

  testWidgets('this Mac is offered only where Jeansh is there', (tester) async {
    await _settings(tester);
    await _press(tester, _row);

    expect(_aFile, findsOneWidget);
    expect(_thisMac, findsNothing);
  }, variant: _mac);

  testWidgets('pick kinds with their counts, then see what came', (
    tester,
  ) async {
    final prefs = await _settings(tester, domain: plistBytes(jeanshValues()));
    await _press(tester, _row);
    await _press(tester, _thisMac);

    expect(find.text('Profiles · 2'), findsOneWidget);
    expect(find.text('Machines · 3'), findsOneWidget);
    expect(find.text('Databases · 2'), findsOneWidget);
    expect(find.text('Favorite queries · 2'), findsOneWidget);
    expect(
      find.text('Appearance · 3 · replaces the ones here'),
      findsOneWidget,
    );
    expect(find.text('Shortcuts · 2 · replaces the ones here'), findsOneWidget);
    expect(
      tester
          .widgetList<TuiCheckbox>(find.byType(TuiCheckbox))
          .map((box) => box.value),
      everyElement(isTrue),
    );
    await _press(tester, find.text('Appearance · 3 · replaces the ones here'));
    await _press(tester, _import);

    expect(find.text('Imported from Jeansh'), findsOneWidget);
    expect(
      find.textContaining(
        'Imported 2 profiles, 3 machines, 2 databases, 2 favorite queries and '
        '2 shortcut settings.',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('Enter them again for 2 machines and 2 databases'),
      findsOneWidget,
    );
    expect(find.textContaining('live on each machine'), findsOneWidget);
    expect(prefs.getString('sshbox.hosts.v1'), contains('inner'));
    expect(prefs.getString('sshbox.theme.mode'), isNull);
    // Read again: the new profile is in the running app.
    expect(profileStore.profiles.map((p) => p.name), ['Mine', 'Work']);
  }, variant: _mac);

  testWidgets('a file says which databases stay on the other Mac', (
    tester,
  ) async {
    final temp = Directory.systemTemp.createTempSync('jeansh');
    addTearDown(() => temp.deleteSync(recursive: true));
    final file = File('${temp.path}/x.plist')
      ..writeAsBytesSync(
        plistBytes({
          ...jeanshValues(),
          'flutter.sshbox.databases.v1': jsonEncode([localFile('notes')]),
        }),
      );
    await _settings(tester, path: file.path);
    await _press(tester, _row);
    await _press(tester, _aFile);
    await _press(tester, _import);

    expect(
      find.textContaining(
        '1 database is a file on the other Mac, so it stays there.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('left out'), findsOneWidget);
  }, variant: _mac);

  testWidgets('a file that is not one is refused in a sentence', (
    tester,
  ) async {
    final temp = Directory.systemTemp.createTempSync('jeansh');
    addTearDown(() => temp.deleteSync(recursive: true));
    final file = File('${temp.path}/x.plist')..writeAsStringSync('not a plist');
    final prefs = await _settings(tester, path: file.path);
    await _press(tester, _row);
    await _press(tester, _aFile);

    expect(find.text('Nothing was imported'), findsOneWidget);
    expect(
      find.text('That file is not a settings file this app can read.'),
      findsOneWidget,
    );
    expect(prefs.getKeys(), isEmpty);
  }, variant: _mac);

  testWidgets('the first start offers Jeansh and keeps what it brought', (
    tester,
  ) async {
    final done = <bool>[];
    final prefs = await _start(
      tester,
      SetupWizard(onDone: done.add),
      domain: plistBytes(jeanshValues()),
    );
    await tester.tap(find.byType(SetupIntro));
    await _frames(tester);

    await _press(tester, find.text('Import from Jeansh'));
    await _press(tester, _thisMac);
    await _press(tester, _import);
    await _press(tester, find.widgetWithText(TuiButton, 'OK'));
    // The answers are Jeansh's now: finishing saves them, not the defaults.
    await _press(tester, find.widgetWithText(TuiButton, 'Skip setup'));

    expect(done, [false]);
    expect(profileStore.active.name, 'Mine');
    expect(profileStore.active.colour, ProfileColour.rose);
    expect(prefs.getString('sshbox.tabs.position'), 'vertical');
    expect(prefs.getString('sshbox.theme.mode'), 'dark');
    expect(jsonDecode(prefs.getString('sshbox.hosts.v1')!), hasLength(3));
  }, variant: _mac);

  testWidgets('no row in the first start without Jeansh, or opened again', (
    tester,
  ) async {
    await _start(tester, SetupWizard(onDone: (_) {}));
    await tester.tap(find.byType(SetupIntro));
    await _frames(tester);
    expect(find.text('Import from Jeansh'), findsNothing);

    jeanshSource = FakeJeansh(bytes: plistBytes(jeanshValues()));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        home: SetupWizard(reopened: true, onDone: (_) {}, onCancel: () {}),
      ),
    );
    await _frames(tester);
    expect(find.text('Import from Jeansh'), findsNothing);
  }, variant: _mac);
}
