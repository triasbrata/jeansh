import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/update/updater.dart';

// The feed release.yml writes for Wren 2.0, built for macOS only, against the
// copies already out. tool/test_release_flow.sh holds the workflow to this
// very file. Only what 1.0.178 has too is used here, so the test runs there
// unchanged: run it on that tag if the feed's shape changes.
final _latest = File('test/fixtures/update/latest_mac_only.json')
    .readAsStringSync();

var _reads = 0;

/// A 1.x copy, older than the last 1.x release the feed keeps under `older`.
Updater _copy() => Updater(
  fetch: (_) async {
    _reads++;
    return Stream.value(utf8.encode(_latest));
  },
  host: 'https://builds.example.test',
  version: '1.0.170+170',
  feed: 'https://example.test/latest.json',
);

/// A shell nobody opens: the app wants a transport, and this never leaves Home.
class _NoShell implements SessionTransport {
  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) => throw UnimplementedError();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _BareNotifications extends FlutterLocalNotificationsPlatform {}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  final original = updater;
  setUp(() {
    _reads = 0;
    updateAvailable.value = null;
    shownToasts.clear();
  });
  tearDown(() {
    updater = original;
    updateAvailable.value = null;
  });

  for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
    final name = platform.name;
    testWidgets('a 1.x copy on $name is offered nothing and told nothing at '
        'start; only a check by hand says why', (tester) async {
      SharedPreferences.setMockInitialValues({'sshbox.telemetry.notice': true});
      updater = _copy();
      FlutterLocalNotificationsPlatform.instance = _BareNotifications();
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.llfbandit.app_links/messages'),
        (_) async => null,
      );
      messenger.setMockStreamHandler(
        const EventChannel('com.llfbandit.app_links/events'),
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
      await tester.pumpWidget(SshboxApp(transport: (_, _) => _NoShell()));
      await _settle(tester);

      expect(_reads, 1, reason: 'the daily check asked the feed');
      expect(updateAvailable.value, isNull);
      expect(find.textContaining('is out'), findsNothing);
      expect(find.textContaining('Release 2.0.0'), findsNothing);
      expect(shownToasts, isEmpty);

      await tester.tap(find.bySemanticsLabel('Help'));
      await _settle(tester);
      await tester.tap(find.text('Check for updates…'));
      await _settle(tester);
      expect(
        find.textContaining('Release 2.0.0 has no $name build.'),
        findsOneWidget,
      );
      expect(updateAvailable.value, isNull);
      expect(find.textContaining('is out'), findsNothing);
      await tester.pump(const Duration(seconds: 10));
    }, variant: TargetPlatformVariant.only(platform));
  }

  test('a 1.x Mac is offered 2.0 under its own name', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final update = await _copy().check();

    expect(update?.label, '2.0.0+200');
    expect(update?.path, startsWith('desktop/macos/'));
  });
}
