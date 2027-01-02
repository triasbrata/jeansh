import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/sync/settings_sync.dart';
import 'package:sshbox/src/sync/sync_local.dart';
import 'package:sshbox/src/ui/settings_index.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/settings_sync.dart';
import 'package:sshbox/src/ui/setup/setup_wizard.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/tui.dart';

class _MemPrefs implements SyncPrefs {
  final map = <String, Object?>{};

  @override
  Object? get(String key) => map[key];

  @override
  Future<void> set(String key, Object? value) async {
    value == null ? map.remove(key) : map[key] = value;
  }
}

class _FakeSync extends SettingsSync {
  _FakeSync({
    this._why,
    this._on = false,
    Set<SyncKind>? kinds,
    DateTime? lastSync,
    String? lastError,
    List<SyncDevice> devices = const [],
    this.remoteSettings = false,
    this.onSetOn,
    this.onSyncNow,
  }) : _kinds = kinds ?? SyncKind.values.toSet(),
       super(
         folder: () => (folder: null, why: null),
         prefs: () async => _MemPrefs(),
       ) {
    this.lastSync = lastSync;
    this.lastError = lastError;
    this.devices = devices;
  }

  String? _why;
  bool _on;
  Set<SyncKind> _kinds;
  bool remoteSettings;

  final Future<void> Function(bool value)? onSetOn;
  final Future<void> Function()? onSyncNow;

  int setOnCalls = 0;
  int syncNowCalls = 0;
  final List<(SyncKind, bool)> setKindCalls = [];
  final List<String> forgetCalls = [];

  @override
  String? get unavailable => _why;

  @override
  bool get available => _why == null;

  @override
  bool get on => _on;

  @override
  Set<SyncKind> get kinds => Set.unmodifiable(_kinds);

  void emit({
    String? why,
    bool clearWhy = false,
    bool? on,
    DateTime? lastSync,
    String? lastError,
    bool clearError = false,
    List<SyncDevice>? devices,
  }) {
    if (clearWhy) {
      _why = null;
    } else if (why != null) {
      _why = why;
    }
    if (on != null) _on = on;
    if (lastSync != null) this.lastSync = lastSync;
    if (clearError) {
      this.lastError = null;
    } else if (lastError != null) {
      this.lastError = lastError;
    }
    if (devices != null) this.devices = devices;
    notifyListeners();
  }

  @override
  Future<bool> hasRemoteSettings() async => remoteSettings;

  @override
  Future<void> setOn(bool value) async {
    setOnCalls++;
    if (onSetOn != null) {
      await onSetOn!(value);
      return;
    }
    if (value && _why != null) {
      lastError = _why;
      notifyListeners();
      return;
    }
    _on = value;
    if (!value) lastError = null;
    notifyListeners();
  }

  @override
  Future<void> setKind(SyncKind kind, bool value) async {
    setKindCalls.add((kind, value));
    final next = {..._kinds};
    value ? next.add(kind) : next.remove(kind);
    _kinds = next;
    notifyListeners();
  }

  @override
  Future<void> syncNow() async {
    syncNowCalls++;
    if (onSyncNow != null) await onSyncNow!();
    notifyListeners();
  }

  @override
  Future<void> forgetDevice(String id) async {
    forgetCalls.add(id);
    devices = [
      for (final d in devices)
        if (d.id != id) d,
    ];
    notifyListeners();
  }
}

final _anchorNow = DateTime(2027, 1, 2, 12, 0);

Future<void> _pumpSection(
  WidgetTester tester,
  _FakeSync sync, {
  Size size = const Size(900, 1200),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(termulPaletteOf(null, Brightness.dark)),
      home: Scaffold(
        body: SingleChildScrollView(
          child: SyncSection(sync: sync, now: () => _anchorNow),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder _switchFor(String label) => find.byWidgetPredicate(
  (w) => w is TuiSwitch && w.semanticLabel == label,
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    profileStore.reset();
    appTheme.value = AppTheme.defaults;
    tabLayout.value = TabLayout.horizontal;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    profileStore.reset();
    appTheme.value = AppTheme.defaults;
    tabLayout.value = TabLayout.horizontal;
  });

  group('platform availability', () {
    test('Sync section and entries exist only on macOS', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(availableSections().map((s) => s.id), contains('sync'));
      expect(searchSettings('icloud').map((e) => e.id), contains('sync.icloud'));

      for (final other in [
        TargetPlatform.linux,
        TargetPlatform.windows,
        TargetPlatform.android,
        TargetPlatform.iOS,
      ]) {
        debugDefaultTargetPlatformOverride = other;
        expect(
          availableSections().map((s) => s.id),
          isNot(contains('sync')),
          reason: '$other should omit Sync section',
        );
        expect(
          searchSettings('icloud'),
          isEmpty,
          reason: '$other should omit iCloud sync entries from search',
        );
      }
    });
  });

  group('SyncSection states', () {
    testWidgets('off state shows plain warning, disabled kinds and Sync now', (
      tester,
    ) async {
      final sync = _FakeSync(on: false);
      await _pumpSection(tester, sync);

      expect(find.text('Passwords and keys are never synced'), findsOneWidget);
      expect(find.text('Sync with iCloud'), findsOneWidget);
      expect(find.text('Off'), findsOneWidget);
      expect(
        find.text('Turn on Sync with iCloud to see your Macs.'),
        findsOneWidget,
      );

      final master = tester.widget<TuiSwitch>(_switchFor('Sync with iCloud'));
      expect(master.value, isFalse);
      expect(master.onChanged, isNotNull);

      final syncNow = tester.widget<TuiButton>(
        find.widgetWithText(TuiButton, 'Sync now'),
      );
      expect(syncNow.onPressed, isNull);

      for (final label in [
        'Profiles',
        'Machines',
        'Appearance and terminal',
        'Keyboard shortcuts',
        'Databases',
      ]) {
        expect(find.text(label), findsOneWidget);
        final sw = tester.widget<TuiSwitch>(_switchFor(label));
        expect(sw.onChanged, isNull, reason: '$label disabled while off');
      }

      // Turning on calls setOn(true).
      await tester.tap(_switchFor('Sync with iCloud'));
      await tester.pump();
      expect(sync.setOnCalls, 1);
      expect(sync.on, isTrue);
      expect(find.text('Not synced yet'), findsOneWidget);
    });

    testWidgets('enabled state shows relative times, kind switches, Sync now', (
      tester,
    ) async {
      final done = Completer<void>();
      final sync = _FakeSync(
        on: true,
        lastSync: _anchorNow.subtract(const Duration(minutes: 5)),
        onSyncNow: () => done.future,
      );
      await _pumpSection(tester, sync);

      expect(find.text('Last synced 5 minutes ago'), findsOneWidget);
      expect(find.text('No devices seen yet.'), findsOneWidget);

      // Toggle a kind off.
      await tester.tap(_switchFor('Machines'));
      await tester.pump();
      expect(sync.setKindCalls, [(SyncKind.machines, false)]);
      expect(
        tester.widget<TuiSwitch>(_switchFor('Machines')).value,
        isFalse,
      );

      // Tap Sync now -> shows busy spinner until complete.
      await tester.tap(find.widgetWithText(TuiButton, 'Sync now'));
      await tester.pump();
      expect(sync.syncNowCalls, 1);
      expect(find.text('Syncing…'), findsWidgets);
      expect(
        tester
            .widget<TuiButton>(find.widgetWithText(TuiButton, 'Syncing…'))
            .onPressed,
        isNull,
      );

      sync.emit(lastSync: _anchorNow);
      done.complete();
      await tester.pump();
      expect(find.text('Last synced just now'), findsOneWidget);
      expect(find.widgetWithText(TuiButton, 'Sync now'), findsOneWidget);

      // Check other time buckets.
      sync.emit(lastSync: _anchorNow.subtract(const Duration(hours: 1)));
      await tester.pump();
      expect(find.text('Last synced 1 hour ago'), findsOneWidget);

      sync.emit(lastSync: _anchorNow.subtract(const Duration(days: 1)));
      await tester.pump();
      expect(find.text('Last synced yesterday'), findsOneWidget);

      sync.emit(lastSync: DateTime(2026, 11, 5));
      await tester.pump();
      expect(find.text('Last synced 2026-11-05'), findsOneWidget);
    });

    testWidgets('unavailable state explains how to turn on iCloud Drive', (
      tester,
    ) async {
      const why =
          'iCloud Drive is off on this Mac. Turn it on in System Settings, '
          'under your Apple Account, then iCloud.';
      final sync = _FakeSync(why: why, on: false, lastError: why);
      await _pumpSection(tester, sync);

      expect(find.text('iCloud Drive is unavailable'), findsOneWidget);
      // Shown once, not duplicated as a separate Sync problem notice.
      expect(find.text(why), findsOneWidget);
      expect(find.text('Sync problem'), findsNothing);
      expect(
        tester.widget<TuiSwitch>(_switchFor('Sync with iCloud')).onChanged,
        isNull,
      );
      expect(
        tester.widget<TuiSwitch>(_switchFor('Profiles')).onChanged,
        isNull,
      );
      expect(
        tester
            .widget<TuiButton>(find.widgetWithText(TuiButton, 'Sync now'))
            .onPressed,
        isNull,
      );

      // If somehow left on while iCloud is off, the user can still turn it off.
      sync.emit(on: true);
      await tester.pump();
      expect(
        tester.widget<TuiSwitch>(_switchFor('Sync with iCloud')).onChanged,
        isNotNull,
      );
      await tester.tap(_switchFor('Sync with iCloud'));
      await tester.pump();
      expect(sync.on, isFalse);
    });

    testWidgets('error state displays what went wrong and what to do', (
      tester,
    ) async {
      const message =
          'A newer Wren writes this folder. This one only reads it: update '
          'it to send its changes.';
      final sync = _FakeSync(
        on: true,
        lastSync: _anchorNow.subtract(const Duration(minutes: 2)),
        lastError: message,
      );
      await _pumpSection(tester, sync);

      expect(find.text('Sync problem'), findsOneWidget);
      expect(find.text(message), findsOneWidget);
      expect(find.text('Last synced 2 minutes ago'), findsOneWidget);
    });

    testWidgets('devices list shows self badge and Remove with confirm', (
      tester,
    ) async {
      final sync = _FakeSync(
        on: true,
        lastSync: _anchorNow,
        devices: [
          (id: 'mac-self', name: 'Studio', at: _anchorNow, self: true),
          (
            id: 'mac-other',
            name: 'MacBook Air',
            at: _anchorNow.subtract(const Duration(hours: 3)),
            self: false,
          ),
        ],
      );
      await _pumpSection(tester, sync);

      expect(find.text('Studio'), findsOneWidget);
      expect(find.text('This Mac'), findsOneWidget);
      expect(find.text('MacBook Air'), findsOneWidget);
      expect(find.text('Last synced 3 hours ago'), findsOneWidget);
      expect(find.widgetWithText(TuiButton, 'Remove'), findsOneWidget);

      // Cancel keeps the device.
      await tester.tap(find.widgetWithText(TuiButton, 'Remove'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Remove MacBook Air?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TuiButton, 'Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(sync.forgetCalls, isEmpty);
      expect(find.text('MacBook Air'), findsOneWidget);

      // Confirm removes it.
      await tester.tap(find.widgetWithText(TuiButton, 'Remove'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.widgetWithText(TuiButton, 'Remove').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(sync.forgetCalls, ['mac-other']);
      expect(find.text('MacBook Air'), findsNothing);
    });
  });

  group('SettingsSync.hasRemoteSettings', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('wren-sync-ui-');
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    SettingsSync make(Directory folder, _MemPrefs prefs) => SettingsSync(
      folder: () => (folder: folder, why: null),
      prefs: () async => prefs,
    );

    test('returns false when folder is missing, empty, or self-only', () async {
      final prefs = _MemPrefs()..map[SettingsSync.deviceKey] = 'self';
      final missing = Directory('${dir.path}/missing');
      expect(await make(missing, prefs).hasRemoteSettings(), isFalse);
      expect(await missing.exists(), isFalse);

      final empty = Directory('${dir.path}/empty')..createSync();
      expect(await make(empty, prefs).hasRemoteSettings(), isFalse);

      File('${empty.path}/self.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'items': {
            'profiles/p1': {
              'f': {
                'name': [
                  [1, 0, 'self'],
                  'Work',
                ],
              },
            },
          },
        }),
      );
      expect(await make(empty, prefs).hasRemoteSettings(), isFalse);

      File('${empty.path}/blank.json').writeAsStringSync(
        jsonEncode({'format': 1, 'items': {}}),
      );
      File('${empty.path}/junk.json').writeAsStringSync('{not json');
      expect(await make(empty, prefs).hasRemoteSettings(), isFalse);
    });

    test('returns true for another device file with items without turning on',
        () async {
      final prefs = _MemPrefs()..map[SettingsSync.deviceKey] = 'self';
      final folder = Directory('${dir.path}/shared')..createSync();
      File('${folder.path}/other.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'device': 'other',
          'name': 'Other Mac',
          'items': {
            'profiles/work': {
              'f': {
                'name': [
                  [10, 0, 'other'],
                  'Work',
                ],
              },
            },
          },
        }),
      );

      final sync = make(folder, prefs);
      expect(await sync.hasRemoteSettings(), isTrue);
      expect(sync.on, isFalse);
      expect(prefs.map.containsKey(SettingsSync.onKey), isFalse);
      expect(File('${folder.path}/self.json').existsSync(), isFalse);
    });
  });

  group('SetupWizard iCloud offer', () {
    Future<void> openWizard(
      WidgetTester tester,
      _FakeSync sync, {
      bool reopened = false,
      ValueChanged<bool>? onDone,
    }) async {
      await tester.binding.setSurfaceSize(const Size(1200, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(1200, 800),
              disableAnimations: true,
            ),
            child: SetupWizard(
              reopened: reopened,
              sync: sync,
              onDone: onDone ?? (_) {},
              onCancel: () {},
            ),
          ),
        ),
      );
      await _frames(tester);
    }

    testWidgets(
      'offers Sync with iCloud on macOS when remote settings exist, fills '
      'profile and advances only when clicked',
      (tester) async {
        await profileStore.load();
        late _FakeSync wizardSync;
        wizardSync = _FakeSync(
          remoteSettings: true,
          onSetOn: (value) async {
            if (!value) return;
            await profileStore.rename(profileStore.activeId, 'Work');
            await profileStore.setLook(
              profileStore.activeId,
              const ProfileLook(preset: ProfileColour.azure),
            );
            await tabLayout.choose(TabLayout.vertical);
            await appTheme.choose(mode: ThemeMode.light);
            wizardSync.emit(on: true);
          },
        );

        await openWizard(tester, wizardSync);
        expect(find.text('Sync with iCloud'), findsOneWidget);
        expect(
          find.text('Settings found from another Mac. Use them?'),
          findsOneWidget,
        );
        // Never turned on without a click.
        expect(wizardSync.on, isFalse);
        expect(wizardSync.setOnCalls, 0);

        await tester.tap(find.text('Sync with iCloud'));
        await _frames(tester);

        expect(wizardSync.setOnCalls, 1);
        expect(wizardSync.on, isTrue);
        // Advanced to step 1 ("Where do your tabs go?").
        expect(
          find.text('Where do your tabs go?').hitTestable(),
          findsOneWidget,
        );
        // Profile filled in (visible in preview/field).
        final field = tester.widget<TextField>(
          find.descendant(
            of: find.byType(TuiField),
            matching: find.byType(TextField),
          ),
        );
        expect(field.controller!.text, 'Work');
        expect(tabLayout.value, TabLayout.vertical);
        expect(appTheme.value.mode, ThemeMode.light);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'continuing past step 0 without clicking never turns sync on',
      (tester) async {
        final sync = _FakeSync(remoteSettings: true);
        await openWizard(tester, sync);
        expect(find.text('Sync with iCloud'), findsOneWidget);
        expect(sync.on, isFalse);

        await tester.tap(find.widgetWithText(TuiButton, 'Continue'));
        await _frames(tester);
        expect(
          find.text('Where do your tabs go?').hitTestable(),
          findsOneWidget,
        );
        expect(sync.on, isFalse);
        expect(sync.setOnCalls, 0);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'stays on step 0 if turning on sync fails',
      (tester) async {
        late _FakeSync sync;
        sync = _FakeSync(
          remoteSettings: true,
          onSetOn: (_) async {
            sync.emit(on: false, lastError: 'iCloud Drive stopped responding.');
          },
        );
        await openWizard(tester, sync);
        await tester.tap(find.text('Sync with iCloud'));
        await _frames(tester);

        expect(sync.on, isFalse);
        expect(find.text('Make it yours').hitTestable(), findsOneWidget);
        expect(find.text('iCloud Drive stopped responding.'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'does not offer when absent, unavailable, or reopened on macOS',
      (tester) async {
        await openWizard(tester, _FakeSync(remoteSettings: false));
        expect(find.text('Sync with iCloud'), findsNothing);

        await openWizard(
          tester,
          _FakeSync(remoteSettings: true, why: 'iCloud Drive is off'),
        );
        expect(find.text('Sync with iCloud'), findsNothing);

        await openWizard(
          tester,
          _FakeSync(remoteSettings: true),
          reopened: true,
        );
        expect(find.text('Sync with iCloud'), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'does not offer on non-Mac platforms',
      (tester) async {
        await openWizard(tester, _FakeSync(remoteSettings: true));
        expect(find.text('Sync with iCloud'), findsNothing);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.linux,
        TargetPlatform.windows,
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  });
}
