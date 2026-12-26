import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/notifications/notification_gateway.dart';

import '../tools/conformance/quiet.dart';
import '../tools/conformance/seed.dart';

/// The design-conformance harness, tools/conformance/: it must only ever
/// touch a profile of its own.
class _Secrets implements SecretStore {
  final values = <String, String?>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async => values[key] = value;

  @override
  Future<void> purgeHost(String hostId) async {}
}

const _real = 'dev.triasbrata.sshbox';
const _test = '$_real.conformance';

void main() {
  test(
    'the test build asks macOS for no keychain and no notification',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      final asked = <String>[];
      for (final name in [
        'plugins.it_nomads.com/flutter_secure_storage',
        'dexterous.com/flutter/local_notifications',
      ]) {
        final channel = MethodChannel(name);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          asked.add('$name ${call.method}');
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      // As a Mac build registers it before main.
      MacOSFlutterLocalNotificationsPlugin.registerWith();

      quietSystem();

      final store = KeystoreSecretStore();
      await store.write(SecretKeys.password('conf'), 'pw');
      expect(await store.read(SecretKeys.password('conf')), 'pw');
      await store.purgeHost('conf');
      final notifications = NotificationGateway(onOpenLink: (_) async {});
      await notifications.initialize();
      expect(asked, isEmpty);
    },
  );

  test('app.dart quiets the system before anything of the app runs', () {
    final app = File('tools/conformance/app.dart').readAsStringSync();
    final quiet = app.indexOf('  quietSystem();');
    expect(quiet, isNot(-1));
    expect(quiet, lessThan(app.indexOf('startApp(')));
  });

  Future<ProcessResult> dryRun([String? id]) => Process.run(
    'bash',
    ['tools/conformance/run.sh', '--dry-run'],
    environment: {'CONFORMANCE_BUNDLE_ID': ?id},
  );

  test('a dry run names the test data folder and keychain service', () async {
    final run = await dryRun();
    expect(run.exitCode, 0, reason: '${run.stderr}');
    expect(run.stdout, contains('/Library/Application Support/$_test\n'));
    expect(run.stdout, contains('MACOS_KEYCHAIN_SERVICE=$_test '));
    expect(run.stdout, contains('tools/conformance/app.dart'));
  }, skip: Platform.isWindows);

  test('run.sh takes the app and program the Mac project builds', () {
    final config = File('macos/Runner/Configs/AppInfo.xcconfig')
        .readAsStringSync();
    String setting(String name) =>
        RegExp('^$name = (.+)\$', multiLine: true).firstMatch(config)![1]!;

    final script = File('tools/conformance/run.sh').readAsStringSync();
    expect(script, contains('/Release/${setting('PRODUCT_NAME')}.app '));
    expect(script, contains('/Contents/MacOS/${setting('EXECUTABLE_NAME')}"'));
  });

  test('refuses the real profile, however it is spelled', () async {
    for (final id in [
      _real,
      'Dev.TriasBrata.SSHBox',
      '$_test/../$_real',
      'com.example.other',
    ]) {
      final run = await dryRun(id);
      expect(run.exitCode, 2, reason: id);
      expect(run.stderr, contains('refusing'), reason: id);
      expect(run.stdout, isEmpty, reason: id);
    }
  }, skip: Platform.isWindows);

  test('only the test profile is seeded', () {
    const support = '/Users/demo/Library/Application Support';
    expect(isTestProfile('$support/$_test', _test), isTrue);
    // The build opened by hand under the real app's identity.
    expect(isTestProfile('$support/$_real', _test), isFalse);
    // A build that never got the keychain service.
    expect(isTestProfile('$support/$_test', ''), isFalse);
  });

  test('the seed is saved as the app saves hosts and databases', () async {
    SharedPreferences.setMockInitialValues({});
    final filled = File('tools/conformance/seed.json')
        .readAsStringSync()
        .replaceAll('__PASSWORD__', 'pw')
        .replaceAll(RegExp(r'"__PORT_\w+__"'), '40001');
    final secrets = _Secrets();

    await seedTestProfile(jsonDecode(filled) as Map<String, dynamic>, secrets);

    final hosts = await HostRepository(secrets).load();
    expect(hosts.map((h) => h.label), [
      'Demo web',
      'Demo agent',
      'Demo database',
    ]);
    for (final host in hosts) {
      expect(host.host, '127.0.0.1');
      expect(host.port, 40001);
      expect(secrets.values[SecretKeys.password(host.id)], 'pw');
    }
    final database = (await loadDatabases()).single;
    expect(hosts.map((h) => h.id), contains(database.hostId));
    expect(secrets.values[DbConnection.passwordKey(database.id)], 'pw');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sshbox.telemetry.on'), isFalse);
    expect(prefs.getBool('sshbox.local.tmux'), isFalse);
  });
}
