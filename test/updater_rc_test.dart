import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/update_dialog.dart';
import 'package:sshbox/src/ui/v2/update_popover.dart';
import 'package:sshbox/src/update/install.dart';
import 'package:sshbox/src/update/updater.dart';

const _rcFeed =
    'https://github.com/triasbrata/wren/releases/download/v2-rc-latest/rc-latest.json';
const _stableFeed =
    'https://github.com/triasbrata/sshbox/releases/latest/download/latest.json';
const _rcHost = 'https://github.com/triasbrata/wren/releases/download';

String _rcFeedJson({
  String version = '2.0.0-rc.7',
  int build = 42,
  String? path,
  int size = 1024,
  String? sha256Hex,
}) => jsonEncode({
  'version': version,
  'build': build,
  'platforms': {
    'macos': {
      'path': path ?? 'v$version/Wren-RC-$version-macos.zip',
      'size': size,
      'sha256': sha256Hex ?? 'a' * 64,
    },
  },
});

void main() {
  setUp(() {
    updateAvailable.value = null;
    updateDownload.value = null;
  });

  group('RC feed auto-selection', () {
    test('selects rc-latest.json when version contains -rc.', () {
      final rc = Updater(host: _rcHost, version: '2.0.0-rc.6+6');
      expect(rc.feed, _rcFeed);
      expect(defaultUpdateFeed('2.0.0-rc.6+6'), _rcFeed);
      expect(defaultUpdateFeed('2.0.0-rc.10'), _rcFeed);
    });

    test('keeps stable latest.json for non-RC versions', () {
      expect(Updater(host: _rcHost, version: '1.0.178+182').feed, _stableFeed);
      expect(Updater(host: _rcHost, version: '2.0.0+1').feed, _stableFeed);
      expect(Updater(host: _rcHost, version: '').feed, _stableFeed);
    });

    test('respects explicit feed argument even for RC versions', () {
      const custom = 'https://example.test/custom-rc.json';
      final rc = Updater(host: _rcHost, version: '2.0.0-rc.6+6', feed: custom);
      expect(rc.feed, custom);
    });
  });

  group('RC semver comparison', () {
    test('compares RC numbers numerically, final release above any RC, and '
        'never downgrades to 1.0.x', () {
      expect(isNewer('2.0.0-rc.7+7', '2.0.0-rc.6+6'), isTrue);
      expect(isNewer('2.0.0-rc.6+6', '2.0.0-rc.7+7'), isFalse);

      expect(isNewer('2.0.0-rc.10+10', '2.0.0-rc.9+9'), isTrue);
      expect(isNewer('2.0.0-rc.9+9', '2.0.0-rc.10+10'), isFalse);

      expect(isNewer('2.0.0+1', '2.0.0-rc.99+99'), isTrue);
      expect(isNewer('2.0.0-rc.99+99', '2.0.0+1'), isFalse);

      expect(isNewer('2.0.0-rc.1+1', '1.0.178+182'), isTrue);
      expect(isNewer('1.0.178+182', '2.0.0-rc.1+1'), isFalse);
      expect(isNewer('1.0.178+182', '2.0.0-rc.6+6'), isFalse);

      // Same X.Y.Z-rc.N: higher build wins.
      expect(isNewer('2.0.0-rc.6+7', '2.0.0-rc.6+6'), isTrue);
      expect(isNewer('2.0.0-rc.6+6', '2.0.0-rc.6+6'), isFalse);
      expect(isNewer('2.0.0-rc.6+5', '2.0.0-rc.6+6'), isFalse);
    });
  });

  group('RC feed parsing and URL pinning', () {
    test('parses rc-latest.json and builds pinned GitHub download URL', () {
      final update = parseFeed(_rcFeedJson(), 'macos');
      expect(update.version, '2.0.0-rc.7');
      expect(update.build, 42);
      expect(update.label, '2.0.0-rc.7+42');
      expect(update.name, 'Wren-RC-2.0.0-rc.7-macos.zip');
      expect(
        update.url(_rcHost).toString(),
        '$_rcHost/v2.0.0-rc.7/Wren-RC-2.0.0-rc.7-macos.zip',
      );
    });

    test('still rejects path traversal and scheme injection on RC feeds', () {
      for (final badPath in [
        '../v2.0.0-rc.7/Wren-RC-2.0.0-rc.7-macos.zip',
        '/v2.0.0-rc.7/Wren-RC-2.0.0-rc.7-macos.zip',
        'https://evil.test/Wren-RC-2.0.0-rc.7-macos.zip',
        'v2.0.0-rc.7//Wren-RC-2.0.0-rc.7-macos.zip',
      ]) {
        expect(
          () => parseFeed(_rcFeedJson(path: badPath), 'macos'),
          throwsA(isA<UpdateException>()),
          reason: badPath,
        );
      }
    });
  });

  group('Wren RC.app download, SHA-256 verification, and staging', () {
    late Directory temp;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      temp = Directory.systemTemp.createTempSync('wren_rc_update_test');
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('Install.of recognizes /Applications/Wren RC.app with space', () {
      final install = Install.of(
        '/Applications/Wren RC.app/Contents/MacOS/Jeansh',
        'macos',
      );
      expect(install, isNotNull);
      expect(install!.platform, 'macos');
      expect(install.root.path, '/Applications/Wren RC.app');
      expect(install.program, 'Contents/MacOS/Jeansh');
    });

    test('checks RC feed, downloads zip, verifies SHA-256, and stages '
        'Wren RC.app', () async {
      // Build a realistic Wren RC.app bundle with a space in its name.
      final srcApp = Directory('${temp.path}/src/Wren RC.app/Contents/MacOS')
        ..createSync(recursive: true);
      final bin = File('${srcApp.path}/Jeansh')
        ..writeAsStringSync('#!/bin/sh\necho rc7\n');
      Process.runSync('chmod', ['0755', bin.path]);

      final zipFile = File('${temp.path}/Wren-RC-2.0.0-rc.7-macos.zip');
      final pack = Platform.isMacOS
          ? Process.runSync('/usr/bin/ditto', [
              '-c',
              '-k',
              '--keepParent',
              '${temp.path}/src/Wren RC.app',
              zipFile.path,
            ])
          : Process.runSync('zip', [
              '-qry',
              zipFile.path,
              'Wren RC.app',
            ], workingDirectory: '${temp.path}/src');
      expect(pack.exitCode, 0, reason: '${pack.stderr}');

      final zipBytes = zipFile.readAsBytesSync();
      final zipSha = sha256.convert(zipBytes).toString();
      final feedBody = _rcFeedJson(
        version: '2.0.0-rc.7',
        build: 42,
        size: zipBytes.length,
        sha256Hex: zipSha,
      );
      const expectedZipUrl =
          '$_rcHost/v2.0.0-rc.7/Wren-RC-2.0.0-rc.7-macos.zip';

      final asked = <String>[];
      final downloads = Directory('${temp.path}/downloads')..createSync();
      final installedRoot = Directory('${temp.path}/apps/Wren RC.app')
        ..createSync(recursive: true);
      final install = Install('macos', installedRoot);

      final rcUpdater = Updater(
        host: _rcHost,
        version: '2.0.0-rc.6+41',
        downloads: downloads,
        install: install,
        fetch: (url) async {
          asked.add(url.toString());
          if (url.toString() == _rcFeed) {
            return Stream.value(utf8.encode(feedBody));
          }
          if (url.toString() == expectedZipUrl) {
            return Stream.value(zipBytes);
          }
          throw UpdateException('unexpected url: $url');
        },
      );

      expect(rcUpdater.enabled, isTrue);
      expect(rcUpdater.feed, _rcFeed);

      final update = await rcUpdater.check();
      expect(update, isNotNull);
      expect(update!.label, '2.0.0-rc.7+42');
      expect(asked, [_rcFeed]);

      final downloaded = await rcUpdater.download(update);
      expect(downloaded, isNotNull);
      expect(downloaded!.existsSync(), isTrue);
      expect(asked, [_rcFeed, expectedZipUrl]);

      // Verify archive inspection accepts Wren RC.app with space.
      expect(checkArchive(downloaded.path, 'macos'), 'Wren RC.app');

      // On macOS, also run full Install.stage using /usr/bin/ditto.
      if (Platform.isMacOS) {
        final staged = await install.stage(downloaded);
        expect(staged.path, endsWith('/new/Wren RC.app'));
        expect(
          File('${staged.path}/Contents/MacOS/Jeansh').existsSync(),
          isTrue,
        );
      }
    });
  });

  group('RC UI rendering', () {
    testWidgets('Settings UpdateTile shows RC version and active state', (
      tester,
    ) async {
      final rcUpdater = Updater(
        host: _rcHost,
        version: '2.0.0-rc.6+41',
        fetch: (_) async => Stream.value(utf8.encode(_rcFeedJson())),
      );

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => ToastLayer(child: child!),
          home: Scaffold(body: UpdateTile(using: rcUpdater)),
        ),
      );

      expect(
        find.textContaining('This is Wren 2.0.0-rc.6+41.'),
        findsOneWidget,
      );
      expect(find.textContaining('once a day'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Check for updates'));
      await tester.pumpAndSettle();

      expect(find.text('Wren 2.0.0-rc.7 is out'), findsOneWidget);
      expect(find.textContaining('You have 2.0.0-rc.6+41.'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('showUpdatePopover renders RC version label cleanly', (
      tester,
    ) async {
      final update = parseFeed(_rcFeedJson(version: '2.0.0-rc.7'), 'macos');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showUpdatePopover(
                  context,
                  update,
                  at: const Offset(20, 20),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Version 2.0.0-rc.7 is available'), findsOneWidget);
      expect(find.text('Update'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });
}
