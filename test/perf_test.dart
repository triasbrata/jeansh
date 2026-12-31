// The dev build's performance overlay and log (#1306).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/perf/perf.dart';
import 'package:sshbox/src/perf/perf_log.dart';
import 'package:sshbox/src/perf/perf_monitor.dart';
import 'package:sshbox/src/perf/process_usage.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/perf_overlay.dart';
import 'package:sshbox/src/ui/settings_index.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/termul/tui_switch.dart';

const _mb = 1024 * 1024;

/// A monitor whose app, memory and clock the test holds, its log in a folder
/// of its own.
class _Rig {
  _Rig() {
    monitor = PerfMonitor(
      app: () => app,
      log: PerfLog(folder),
      read: ({bool heap = true}) => (
        footprint: footprint,
        peak: peak < footprint ? footprint : peak,
        dartHeap: heap ? 50 * _mb : null,
        cpu: cpu,
      ),
      clock: () => now,
      elapsed: () => ran,
      refreshRate: () => 60,
    );
    addTearDown(() {
      monitor.dispose();
      folder.deleteSync(recursive: true);
    });
  }

  final folder = Directory.systemTemp.createTempSync('perf');
  late final PerfMonitor monitor;
  var app = const PerfApp();
  var footprint = 200 * _mb;
  var peak = 0;
  var cpu = Duration.zero;
  var now = DateTime.utc(2030);
  var ran = Duration.zero;

  /// One reading, a second after the one before.
  void sample() {
    now = now.add(const Duration(seconds: 1));
    ran += const Duration(seconds: 1);
    cpu += const Duration(milliseconds: 250);
    monitor.sample();
  }

  Future<String> text() async {
    await monitor.log!.add({'t': '', 'event': 'end', 'screen': 'home'});
    return File('${folder.path}/perf.log').readAsStringSync();
  }

  Future<List<Map<String, dynamic>>> lines(String event) async => [
    for (final line in const LineSplitter().convert(await text()))
      if ((jsonDecode(line) as Map<String, dynamic>)['event'] == event)
        jsonDecode(line) as Map<String, dynamic>,
  ];
}

/// A frame that built in [build] ms, drew in [raster] and was [total] ms from
/// its start to the screen.
FrameTiming _frame({
  int build = 2,
  int raster = 3,
  int? total,
  int number = 1000,
}) => FrameTiming(
  vsyncStart: 0,
  buildStart: 0,
  buildFinish: build * 1000,
  rasterStart: ((total ?? build + raster) - raster) * 1000,
  rasterFinish: (total ?? build + raster) * 1000,
  rasterFinishWallTime: 0,
  frameNumber: number,
);

void _appMocks(WidgetTester tester) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('com.llfbandit.app_links/messages'),
    (_) async => null,
  );
  messenger.setMockStreamHandler(
    const EventChannel('com.llfbandit.app_links/events'),
    MockStreamHandler.inline(onListen: (_, _) {}),
  );
}

Future<void> _app(WidgetTester tester) async {
  tester.view
    ..physicalSize = const Size(1200, 800)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'sshbox.telemetry.notice': true,
    'sshbox.hosts.v1': '[]',
  });
  _appMocks(tester);
  await tester.pumpWidget(const SshboxApp());
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _toggleKey(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(
    LogicalKeyboardKey.keyP,
    physicalKey: PhysicalKeyboardKey.keyP,
  );
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pump();
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 6));
}

void main() {
  tearDown(() {
    perfForTest = false;
    perfOverlay.value = true;
  });

  group('a release has none of it', () {
    test('it is off unless the build asks for it', () {
      expect(wrenPerf, isFalse);
      expect(perfBuild, isFalse);
      expect(
        availableSections().map((s) => s.id),
        isNot(contains('developer')),
      );
    });

    test('no workflow or build script of the repository asks for it', () {
      final files = [
        for (final folder in ['.github', 'tool', 'tools'])
          ...Directory(folder).listSync(recursive: true).whereType<File>(),
      ];
      expect(files.length, greaterThan(20));
      for (final file in files) {
        expect(
          latin1.decode(file.readAsBytesSync()),
          isNot(contains('WREN_PERF=')),
          reason: file.path,
        );
      }
    });

    testWidgets('the app draws no overlay and takes no key', (tester) async {
      await _app(tester);
      expect(find.byType(PerfLayer), findsNothing);
      await _toggleKey(tester);
      expect(perfOverlay.value, isTrue);
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });

  testWidgets('a dev build draws it, and the key hides it for good', (
    tester,
  ) async {
    perfForTest = true;
    await _app(tester);
    expect(find.byType(PerfPanel), findsOneWidget);

    await _toggleKey(tester);
    expect(find.byType(PerfPanel), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sshbox.perf.overlay'), isFalse);
    perfOverlay.value = true;
    await perfOverlay.load();
    expect(perfOverlay.value, isFalse, reason: 'the choice is kept');

    await _toggleKey(tester);
    expect(find.byType(PerfPanel), findsOneWidget);
    await _end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Settings › Developer turns it off and on', (tester) async {
    perfForTest = true;
    tester.view
      ..physicalSize = const Size(1000, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const MaterialApp(home: SettingsPage(initialSection: 'developer')),
    );
    await tester.pumpAndSettle();
    expect(availableSections().map((s) => s.id), contains('developer'));
    expect(
      find.byKey(const ValueKey('setting-highlight:developer.perf_overlay')),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(
        of: find.byType(TuiSwitch),
        matching: find.byType(GestureDetector),
      ),
    );
    await tester.pumpAndSettle();
    expect(perfOverlay.value, isFalse);
    await _end(tester);
  });

  testWidgets('it takes no click: what is under it does', (tester) async {
    final rig = _Rig();
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: PerfLayer(
          monitor: rig.monitor,
          child: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  right: 8,
                  top: 100,
                  child: TextButton(
                    onPressed: () => taps++,
                    child: const Text('under'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    rig.sample();
    await tester.pump();
    final panel = tester.getRect(find.byType(PerfPanel));
    // The top right, under the bar: never over the message box at the foot.
    expect((panel.top, panel.right), (88, 800 - 8));
    expect(panel.contains(tester.getCenter(find.text('under'))), isTrue);
    await tester.tap(find.text('under'), warnIfMissed: false);
    expect(taps, 1);
  });

  testWidgets('at rest memory that moved 10 MB is drawn', (tester) async {
    final rig = _Rig();
    await tester.pumpWidget(
      MaterialApp(
        home: PerfLayer(monitor: rig.monitor, child: const Scaffold()),
      ),
    );
    rig.sample();
    await tester.pump();
    rig.footprint += 9 * _mb;
    rig.sample();
    expect(tester.binding.hasScheduledFrame, isFalse);
    rig.footprint = 3000 * _mb;
    rig.sample();
    await tester.pump();
    expect(find.textContaining('memory 3000 MB'), findsOneWidget);
    rig.footprint = 200 * _mb;
    rig.sample();
    await tester.pump();
    expect(find.textContaining('memory 200 MB'), findsOneWidget);
  });

  test('a slow frame shared with the overlay\'s own is kept', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final rig = _Rig()..sample();
    // The overlay says it was built in this frame, and so was the app's work.
    rig.monitor.addListener(() {});
    rig.footprint += 20 * _mb;
    rig.sample();
    rig.monitor.drawn();
    final own =
        SchedulerBinding.instance.platformDispatcher.frameData.frameNumber;
    rig.monitor.addTimings([_frame(build: 300, number: own)]);
    rig.sample();
    expect(await rig.lines('slow'), hasLength(1));
    expect(rig.monitor.value!.frames, 1);
  });

  test('a frame late as a whole is missed, however short its parts', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final rig = _Rig();
    rig.monitor.addTimings([_frame(total: 300), _frame()]);
    rig.sample();
    expect((rig.monitor.value!.frames, rig.monitor.value!.missed), (2, 1));
  });

  test('the clock set back an hour keeps no old frame', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final rig = _Rig();
    rig.monitor.addTimings([_frame()]);
    rig.sample();
    rig.now = rig.now.subtract(const Duration(hours: 1));
    for (var i = 0; i < 6; i++) {
      rig.sample();
    }
    expect(rig.monitor.value!.frames, 0);
  });

  testWidgets('at rest it says 0 frames and draws none of its own', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.pumpWidget(
      MaterialApp(
        home: PerfLayer(monitor: rig.monitor, child: const Scaffold()),
      ),
    );
    await tester.pumpAndSettle();
    rig.monitor.addTimings([
      _frame(build: 4, raster: 6),
      _frame(build: 20, raster: 3),
      _frame(build: 2, raster: 2),
    ]);
    rig.sample();
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump();
    expect(find.textContaining('3 frames in 5 s, 1 missed'), findsOneWidget);
    expect(find.textContaining('build  4.0 / 20.0 / 20.0'), findsOneWidget);

    // The frame the overlay itself caused is not one of the app's.
    final own = tester.binding.platformDispatcher.frameData.frameNumber;
    rig.monitor.addTimings([_frame(number: own)]);
    rig.sample();
    await tester.pump();
    expect(find.textContaining('3 frames in 5 s'), findsOneWidget);

    for (var i = 0; i < 5; i++) {
      rig.sample();
      await tester.pump();
    }
    expect(find.textContaining('0 frames in 5 s'), findsOneWidget);
    rig.sample();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  test('a line every 10 seconds, and one at once for a slow frame', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final rig = _Rig()..app = const PerfApp(screen: PerfKind.terminal);
    for (var i = 0; i < 11; i++) {
      rig.monitor.addTimings([_frame()]);
      rig.sample();
    }
    final tick = (await rig.lines('tick')).single;
    expect(tick['screen'], 'terminal');
    expect(tick['frames'], 10);
    expect(tick['cpu_pct'], 25);
    expect(tick['footprint_mb'], 200);
    expect(tick['dart_mb'], 50);

    expect(await rig.lines('slow'), isEmpty);
    rig.monitor.addTimings([_frame(total: 50)]);
    expect(await rig.lines('slow'), isEmpty);
    rig.monitor.addTimings([_frame(build: 40, raster: 30)]);
    final slow = (await rig.lines('slow')).single;
    expect(slow['screen'], 'terminal');
    expect(slow['total_ms'], 70);
  });

  group('a jump in memory', () {
    setUp(TestWidgetsFlutterBinding.ensureInitialized);

    test('over 100 MB in 10 seconds names what was opened', () async {
      final rig = _Rig()..sample();
      rig
        ..app = const PerfApp(tabs: {PerfKind.terminal: 1})
        ..footprint = 260 * _mb
        ..sample();
      expect(await rig.lines('memory'), isEmpty);
      rig
        ..footprint = 320 * _mb
        ..sample()
        ..sample();
      final jump = (await rig.lines('memory')).single;
      expect(jump['opened'], ['terminal']);
      expect(jump['grew_mb'], 120);
      expect(jump['peak_mb'], 320);
    });

    test('is seen in the peak where it was gone by the next reading', () async {
      final rig = _Rig()..sample();
      rig
        ..app = const PerfApp(tabs: {PerfKind.web: 1})
        ..peak = 593 * _mb
        ..sample();
      final jump = (await rig.lines('memory')).single;
      expect(jump['opened'], ['web']);
      expect(jump['grew_mb'], 393);
    });

    test('slow growth is not one', () async {
      final rig = _Rig();
      for (var i = 0; i < 40; i++) {
        rig
          ..footprint = (200 + 9 * i) * _mb
          ..sample();
      }
      expect(await rig.lines('memory'), isEmpty);
    });
  });

  test('no name of anything open reaches the log', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final sessions = SessionManager();
    addTearDown(sessions.shutdown);
    final session = sessions.open(
      const HostProfile(
        id: 'planted-id',
        label: 'planted-host',
        host: 'planted.example',
        username: 'planted-user',
      ),
    );
    sessions.openFile(session.id, '/planted/secret.env');
    sessions.openDb(
      const DbConnection(
        id: 'planted-db',
        kind: DbKind.postgres,
        hostId: 'planted-id',
        name: 'planted-database',
        port: 5432,
      ),
      'planted-title',
    );
    final rig = _Rig();
    PerfApp read() => perfApp([sessions], focused: sessions, covered: false);
    final open = read();
    expect(open.screen, PerfKind.db);
    expect(open.tabs, {PerfKind.terminal: 1, PerfKind.file: 1, PerfKind.db: 1});
    expect(open.terminals, 1);

    rig.app = const PerfApp();
    rig.sample();
    rig.app = open;
    rig.footprint = 400 * _mb;
    for (var i = 0; i < 11; i++) {
      rig.sample();
    }
    rig.monitor.addTimings([_frame(total: 90)]);
    final text = await rig.text();
    for (final event in ['tick', 'slow', 'memory']) {
      expect(await rig.lines(event), isNotEmpty, reason: event);
    }
    expect(text, isNot(contains('planted')));
  });

  test('the log turns over: five files, none past its size', () async {
    final folder = Directory.systemTemp.createTempSync('perf');
    addTearDown(() => folder.deleteSync(recursive: true));
    final log = PerfLog(folder, maxBytes: 100);
    for (var i = 0; i < 60; i++) {
      unawaited(log.add({'i': i, 'pad': 'x' * 20}));
    }
    await log.add({'i': 60});
    final files = folder.listSync().cast<File>();
    expect(files.map((f) => f.uri.pathSegments.last).toSet(), {
      'perf.log',
      'perf.log.1',
      'perf.log.2',
      'perf.log.3',
      'perf.log.4',
    });
    for (final file in files) {
      expect(file.lengthSync(), lessThanOrEqualTo(100), reason: file.path);
    }
    expect(File('${folder.path}/perf.log').readAsStringSync(), contains('60'));
  });

  test('a line cut short does not take the next one with it', () async {
    final folder = Directory.systemTemp.createTempSync('perf');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/perf.log')
      ..writeAsStringSync('{"event":"ti');
    final log = PerfLog(folder);
    await log.add({'i': 1});
    await log.add({'i': 2});
    expect(file.readAsStringSync(), '{"event":"ti\n{"i":1}\n{"i":2}\n');
  });

  test('tools/perf_report.sh reads the log into its tables', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final rig = _Rig()..app = const PerfApp(screen: PerfKind.chat);
    for (var i = 0; i < 11; i++) {
      rig.sample();
    }
    rig.footprint = 500 * _mb;
    rig.sample();
    rig.monitor.addTimings([_frame(total: 80)]);
    await rig.text();
    final run = await Process.run('bash', [
      'tools/perf_report.sh',
      rig.folder.path,
    ]);
    expect(run.exitCode, 0, reason: '${run.stderr}');
    final out = run.stdout as String;
    expect(out, contains('## By kind of screen'));
    expect(out, contains('| chat | 1 |'));
    expect(out, contains('## Worst minutes'));
    expect(out, contains('## Memory over time'));
    expect(out, contains('## Jumps in memory'));
  }, skip: Platform.isWindows);

  test('a Mac says its footprint, its peak and its Dart heap', () {
    final before = readProcessUsage();
    // Large enough to need pages of its own, whatever the heap had free.
    final keep = [
      for (var i = 0; i < 200; i++) Uint8List(_mb)..fillRange(0, _mb, 1),
    ];
    final after = readProcessUsage();
    expect(before.footprint, greaterThan(20 * _mb));
    expect(after.peak, greaterThanOrEqualTo(after.footprint));
    // 200 MB of lists, in the untagged memory the Dart heap is.
    expect(after.dartHeap! - before.dartHeap!, greaterThan(100 * _mb));
    expect(after.footprint - before.footprint, greaterThan(100 * _mb));
    expect(after.cpu!, greaterThan(before.cpu!));
    expect(readProcessUsage(heap: false).dartHeap, isNull);
    expect(keep.length, 200);
  }, skip: !Platform.isMacOS);
}
