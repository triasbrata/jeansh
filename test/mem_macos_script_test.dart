import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/v2/shell.dart';

import '../tools/conformance/drive.dart';
import '../tools/conformance/seed.dart';

/// The taps tools/mem_macos.sh makes its load with (#1293), made by the same
/// driver on the app as that script seeds it. The script itself needs a Mac
/// and opens a window, so no test runs it.
void main() {
  testWidgets(
    'mem_macos.sh\'s taps open as many shell tabs as it asks for',
    (tester) async {
      final script = File('tools/mem_macos.sh').readAsStringSync();
      for (final tap in [
        "drive tap 'A shell on this machine' >",
        "drive tap 'Local shell' right >",
        "drive tap 'Duplicate session' >",
      ]) {
        expect(script, contains(tap));
      }

      // The window the script asks for.
      tester.view.physicalSize = const Size(3360, 1920);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      await seedTestProfile({
        'hosts': <Object>[],
        'databases': <Object>[],
      }, KeystoreSecretStore());
      // main() reads these before the app is run.
      localTmux.value = (on: false, path: '');
      addTearDown(() => localTmux.value = (on: true, path: ''));
      profileStore.reset();
      addTearDown(profileStore.reset);
      await profileStore.load();
      FlutterLocalNotificationsPlatform.instance = _NoNotifications();
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.llfbandit.app_links/messages'),
        (_) async => null,
      );
      messenger.setMockStreamHandler(
        const EventChannel('com.llfbandit.app_links/events'),
        MockStreamHandler.inline(onListen: (_, _) {}),
      );

      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<void> tap(String label, {bool right = false}) async {
        String? answer;
        unawaited(
          drive(['tap', label, if (right) 'right']).then((a) => answer = a),
        );
        await settle();
        expect(answer, 'ok', reason: label);
      }

      // No pty under `flutter test`: the tabs open and say they cannot start.
      await tester.pumpWidget(const SshboxApp());
      await settle();
      int tabs() => tester
          .widget<V2Shell>(find.byType(V2Shell))
          .sessions
          .sessions
          .length;

      await tap('A shell on this machine');
      expect(tabs(), 1);
      for (var tab = 2; tab <= 3; tab++) {
        await tap('Local shell', right: true);
        await tap('Duplicate session');
        expect(tabs(), tab);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}

class _NoNotifications extends FlutterLocalNotificationsPlatform {}
