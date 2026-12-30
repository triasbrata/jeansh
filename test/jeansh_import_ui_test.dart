// Import from Jeansh (#1246) on screen: Settings, the dialogs and the first
// start's setup.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The store behind the mock, to make a write fail.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/sync/jeansh_import.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/setup/setup_intro.dart';
import 'package:sshbox/src/ui/setup/setup_wizard.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/termul/tui_swatch.dart';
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

/// The setup's first question, over what [_start] set up.
Future<void> _wizard(WidgetTester tester, {void Function(bool)? done}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(termulPaletteOf(null, Brightness.dark)),
      home: SetupWizard(onDone: done ?? (_) {}),
    ),
  );
  await _frames(tester);
  await tester.tap(find.byType(SetupIntro));
  await _frames(tester);
}

/// A first start on a Mac that has Jeansh.
Future<SharedPreferences> _setup(WidgetTester tester) async {
  final prefs = await _start(
    tester,
    const SizedBox(),
    domain: plistBytes(jeanshValues()),
  );
  await _wizard(tester);
  return prefs;
}

Future<void> _importInSetup(WidgetTester tester) async {
  await _press(tester, find.text('Import from Jeansh'));
  await _press(tester, _thisMac);
  await _press(tester, _import);
  await _press(tester, find.widgetWithText(TuiButton, 'OK'));
}

/// A colour that is neither the new install's nor Jeansh's.
Future<void> _pickColour(WidgetTester tester) async {
  final swatch = find.byType(TuiSwatch).at(4);
  await _press(tester, swatch);
  expect(tester.widget<TuiSwatch>(swatch).selected, isTrue);
}

Future<void> _finishSetup(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await _press(tester, find.widgetWithText(TuiButton, 'Continue'));
  }
  await _press(tester, find.widgetWithText(TuiButton, 'Open Wren'));
}

/// Takes a while to answer, as the preferences daemon may.
class _Slow extends FakeJeansh {
  const _Slow(Uint8List bytes) : super(bytes: bytes);

  @override
  Future<Uint8List?> domain() async {
    await Future<void>.delayed(const Duration(milliseconds: 400));
    return bytes;
  }
}

/// Cannot store the hosts.
class _FullDisk extends InMemorySharedPreferencesStore {
  _FullDisk() : super.empty();

  @override
  Future<bool> setValue(String type, String key, Object value) {
    if (key.endsWith('sshbox.hosts.v1')) throw StateError('disk');
    return super.setValue(type, key, value);
  }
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
      find.textContaining(
        'come over for 2 machines and 2 databases. Each asks for its own on '
        'its first connect.',
      ),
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

  testWidgets('a setup left after an import starts from what it brought', (
    tester,
  ) async {
    final prefs = await _setup(tester);
    await _importInSetup(tester);

    // Quit, and started again.
    await tester.pumpWidget(const SizedBox());
    await profileStore.load();
    await appTheme.load();
    await tabLayout.load();
    await _wizard(tester);
    await _press(tester, find.widgetWithText(TuiButton, 'Skip setup'));

    expect(profileStore.active.name, 'Mine');
    expect(profileStore.active.colour, ProfileColour.rose);
    expect(prefs.getString('sshbox.theme.mode'), 'dark');
    expect(prefs.getString('sshbox.tabs.position'), 'vertical');
  }, variant: _mac);

  testWidgets('a name typed before the import stays', (tester) async {
    await _setup(tester);
    await tester.enterText(find.byType(EditableText).first, 'Typed');
    await _importInSetup(tester);

    await _finishSetup(tester);

    expect(profileStore.active.name, 'Typed');
    // The colour was left alone, so it is Jeansh's.
    expect(profileStore.active.colour, ProfileColour.rose);
  }, variant: _mac);

  testWidgets('a colour picked before the import stays', (tester) async {
    await _setup(tester);
    await _pickColour(tester);
    await _importInSetup(tester);
    await _finishSetup(tester);

    expect(
      profileStore.active.colour,
      isNot(anyOf(ProfileColour.rose, ProfileColour.cobalt)),
    );
    // The name was left alone, so it is Jeansh's.
    expect(profileStore.active.name, 'Mine');
  }, variant: _mac);

  testWidgets('Skip setup after an answer and an import keeps what came', (
    tester,
  ) async {
    await _setup(tester);
    // The colour first: a focused field scrolls itself back over a swatch.
    await _pickColour(tester);
    await tester.enterText(find.byType(EditableText).first, 'Typed');
    await _importInSetup(tester);
    await _press(tester, find.widgetWithText(TuiButton, 'Skip setup'));

    expect(profileStore.active.name, 'Mine');
    expect(profileStore.active.colour, ProfileColour.rose);
  }, variant: _mac);

  testWidgets('the kinds scroll with their edge fading in a short window', (
    tester,
  ) async {
    await _settings(tester, domain: plistBytes(jeanshValues()));
    await _press(tester, _row);
    tester.view.physicalSize = const Size(1200, 360);
    await _press(tester, _thisMac);

    expect(
      find.descendant(
        of: find.byType(TuiDialog),
        matching: find.byKey(const ValueKey('dialog-more-below')),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  }, variant: _mac);

  testWidgets('one import at a time, shown while Jeansh is looked for', (
    tester,
  ) async {
    await _settings(tester);
    jeanshSource = _Slow(plistBytes(jeanshValues()));
    await tester.ensureVisible(_row);
    await tester.pump();
    await tester.tap(_row);
    await tester.pump(const Duration(milliseconds: 100));

    final working = find.widgetWithText(TuiButton, 'Working…');
    expect(tester.widget<TuiButton>(working).onPressed, isNull);
    await tester.tap(working, warnIfMissed: false);
    await _frames(tester);
    expect(find.byType(TuiDialog), findsOneWidget);
  }, variant: _mac);

  testWidgets('one import at a time in the setup too', (tester) async {
    await _setup(tester);
    jeanshSource = _Slow(plistBytes(jeanshValues()));
    final row = find.text('Import from Jeansh');
    await tester.tap(row);
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Working…'), findsOneWidget);
    await tester.tap(row);
    await _frames(tester);
    expect(find.byType(TuiDialog), findsOneWidget);
  }, variant: _mac);

  testWidgets('a write that fails is said, and what is stored is shown', (
    tester,
  ) async {
    final prefs = await _settings(tester, domain: plistBytes(jeanshValues()));
    SharedPreferencesStorePlatform.instance = _FullDisk();
    await _press(tester, _row);
    await _press(tester, _thisMac);
    await _press(tester, _import);

    expect(find.text('Import did not finish'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // The cache holds what the store refused until it is read again.
    expect(prefs.getString('sshbox.hosts.v1'), isNull);
    // What did get stored is what the app shows.
    expect(profileStore.profiles.map((p) => p.name), ['Mine', 'Work']);
  }, variant: _mac);

  testWidgets('damaged settings on this Mac are said, not hidden', (
    tester,
  ) async {
    final damaged = plistBytes({'flutter.sshbox.hosts.v1': '[{"id":'});
    await _settings(tester, domain: damaged);
    await _press(tester, _row);

    expect(
      find.textContaining('its settings are damaged or too large'),
      findsOneWidget,
    );
    expect(_thisMac, findsNothing);
    expect(_aFile, findsOneWidget);
    await _press(tester, find.widgetWithText(TuiButton, 'Cancel'));

    await tester.pumpWidget(const SizedBox());
    await _wizard(tester);
    expect(find.text('Import from Jeansh'), findsOneWidget);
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
