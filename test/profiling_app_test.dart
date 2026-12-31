// "Save the last minute" in the app (#1307): the overlay's button and ⌘⌥S, and
// what the overlay's log is told.
import 'dart:async';
import 'dart:io';
import 'dart:ui' show FrameTiming;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/perf/perf.dart';
import 'package:sshbox/src/perf/perf_log.dart';
import 'package:sshbox/src/perf/perf_monitor.dart';
import 'package:sshbox/src/profiling/profiling.dart';
import 'package:sshbox/src/ui/agent/agent_composer.dart';
import 'package:sshbox/src/ui/perf_overlay.dart';
import 'package:sshbox/src/ui/tui.dart';

final _target = Uri.parse('http://127.0.0.1:4040');

/// The takes asked for; [hold] keeps one under way.
class _Takes {
  final asked = <(Asked, String)>[];
  Completer<void>? hold;
  Take answer = const Take(samples: 7);

  /// Off for a take that never got as far as the VM.
  bool fetches = true;

  TakeProfile get take =>
      ({
        required target,
        required version,
        required screen,
        required asked,
        fetched,
      }) async {
        this.asked.add((asked, screen));
        await hold?.future;
        if (fetches) fetched?.call();
        return answer;
      };
}

class _Lines extends PerfLog {
  _Lines() : super(Directory('unused'));

  final lines = <Map<String, Object?>>[];

  @override
  Future<void> add(Map<String, Object?> line) async => lines.add(line);
}

/// A frame [total] ms from its start to the screen.
FrameTiming _frame(int number, int total) => FrameTiming(
  vsyncStart: 0,
  buildStart: 0,
  buildFinish: total * 1000,
  rasterStart: total * 1000,
  rasterFinish: total * 1000,
  rasterFinishWallTime: 0,
  frameNumber: number,
);

Future<void> _app(WidgetTester tester) async {
  tester.view
    ..physicalSize = const Size(1200, 800)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'sshbox.telemetry.notice': true,
    'sshbox.hosts.v1': '[]',
  });
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('com.llfbandit.app_links/messages'),
    (_) async => null,
  );
  messenger.setMockStreamHandler(
    const EventChannel('com.llfbandit.app_links/events'),
    MockStreamHandler.inline(onListen: (_, _) {}),
  );
  await tester.pumpWidget(const SshboxApp());
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _saveKey(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(
    LogicalKeyboardKey.keyS,
    physicalKey: PhysicalKeyboardKey.keyS,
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
    profilingForTest = null;
  });

  final button = find.text('Save the last minute');

  testWidgets('the button and ⌘⌥S save the minute, and say so', (tester) async {
    final takes = _Takes();
    perfForTest = true;
    profilingForTest = (target: _target, take: takes.take);
    await _app(tester);

    await tester.tap(button);
    await tester.pump(const Duration(milliseconds: 500));
    expect(takes.asked, [(Asked.hand, 'home')]);
    expect(find.text('Saved the last minute'), findsOneWidget);
    await tester.pump(const Duration(seconds: 8));

    takes.hold = Completer<void>();
    await _saveKey(tester);
    await _saveKey(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Not saved: a save is already running'), findsOneWidget);
    expect(takes.asked, hasLength(2));
    takes.hold!.complete();
    takes.hold = null;
    await tester.pump(const Duration(seconds: 8));

    takes.answer = const Take(error: 'SocketException');
    await _saveKey(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(takes.asked, hasLength(3));
    expect(find.text('Not saved: SocketException'), findsOneWidget);
    await _end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a build with nowhere to push has no button and takes no key', (
    tester,
  ) async {
    perfForTest = true;
    await _app(tester);
    expect(find.byType(PerfPanel), findsOneWidget);
    expect(button, findsNothing);
    var passed = 0;
    bool seen(KeyEvent event) {
      if (event.physicalKey == PhysicalKeyboardKey.keyS) passed++;
      return false;
    }

    HardwareKeyboard.instance.addHandler(seen);
    addTearDown(() => HardwareKeyboard.instance.removeHandler(seen));
    await _saveKey(tester);
    expect(passed, greaterThan(0));
    await _end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a slow frame is saved at rest, and its stall is not logged', (
    tester,
  ) async {
    final takes = _Takes()..hold = Completer<void>();
    final log = _Lines();
    var number = 10;
    final monitor = PerfMonitor(
      app: () => const PerfApp(screen: PerfKind.terminal),
      log: log,
      refreshRate: () => 60,
    );
    final profiling = Profiling(
      monitor,
      _target,
      (_, _) {},
      take: takes.take,
      now: tester.binding.clock.now,
      frameNumber: () => number,
    );
    Future<void> seconds(int n) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
    }

    monitor.addTimings([_frame(number, 80)]);
    await seconds(4);
    expect(takes.asked, [(Asked.slow, 'terminal')]);

    // The VM stops the app: the frames of then are not the app's doing.
    monitor.addTimings([_frame(10, 400), _frame(12, 400)]);
    number = 11;
    takes.hold!.complete();
    await tester.pump();
    monitor.addTimings([_frame(12, 400), _frame(13, 90)]);

    expect(
      [
        for (final line in log.lines.where((l) => l['event'] == 'slow'))
          line['total_ms'],
      ],
      [80, 90],
    );
    final saved = log.lines.singleWhere((l) => l['event'] == 'profile');
    expect(saved['asked'], 'slow');
    expect(saved['screen'], 'terminal');
    expect(saved['samples'], 7);
    expect(saved['ok'], isTrue);
    // The last slow frame waits for rest: its timer goes with the app.
    profiling.dispose();
    monitor.dispose();
  });

  testWidgets('a focused message box, its caret blinking, is rest', (
    tester,
  ) async {
    final takes = _Takes();
    final monitor = PerfMonitor(
      app: () => const PerfApp(screen: PerfKind.agent),
      log: _Lines(),
      refreshRate: () => 60,
    );
    final profiling = Profiling(
      monitor,
      _target,
      (_, _) {},
      take: takes.take,
      now: tester.binding.clock.now,
    );
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(termulPaletteOf(null, Brightness.dark)),
        home: Scaffold(
          body: AgentComposer.text(
            focus: focus,
            field: TuiInput(focusNode: focus, framed: false, prompt: ''),
            end: const [],
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    // Every frame drawn from here, as the engine would report it.
    var drawn = 0;
    tester.binding.addPersistentFrameCallback((_) {
      if (focus.hasFocus) monitor.addTimings([_frame(1000 + drawn++, 5)]);
    });
    monitor.addTimings([_frame(999, 80)]);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(drawn, greaterThan(6), reason: 'the caret drew');
    expect(takes.asked, [(Asked.slow, 'agent')]);
    profiling.dispose();
    monitor.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a frame long after a save is the app\'s own', (tester) async {
    final log = _Lines();
    var number = 10;
    final monitor = PerfMonitor(
      app: () => const PerfApp(),
      log: log,
      refreshRate: () => 60,
    );
    final profiling = Profiling(
      monitor,
      _target,
      (_, _) {},
      take: _Takes().take,
      now: tester.binding.clock.now,
      frameNumber: () => number,
    );
    // Saved with nothing drawing, and nothing drawn after it.
    await profiling.saveLastMinute();
    await tester.pump(const Duration(seconds: 2));
    number = 11;
    monitor.addTimings([_frame(11, 80)]);
    expect(
      [
        for (final line in log.lines.where((l) => l['event'] == 'slow'))
          line['total_ms'],
      ],
      [80],
    );
    profiling.dispose();
    monitor.dispose();
  });

  testWidgets('a save that never reached the VM leaves no frame out', (
    tester,
  ) async {
    final log = _Lines();
    final monitor = PerfMonitor(
      app: () => const PerfApp(),
      log: log,
      refreshRate: () => 60,
    );
    final profiling = Profiling(
      monitor,
      _target,
      (_, _) {},
      take: (_Takes()..fetches = false).take,
      now: tester.binding.clock.now,
      frameNumber: () => 10,
    );
    await profiling.saveLastMinute();
    monitor.addTimings([_frame(10, 80)]);
    expect(log.lines.where((l) => l['event'] == 'slow'), hasLength(1));
    profiling.dispose();
    monitor.dispose();
  });

  testWidgets('at 120 Hz a frame over one frame time is not heavy', (
    tester,
  ) async {
    final takes = _Takes();
    final monitor = PerfMonitor(
      app: () => const PerfApp(),
      log: _Lines(),
      refreshRate: () => 120,
    );
    final profiling = Profiling(
      monitor,
      _target,
      (_, _) {},
      take: takes.take,
      now: tester.binding.clock.now,
      frameNumber: () => 1,
    );
    Future<void> frames(int ms) async {
      for (var i = 0; i < 25; i++) {
        monitor.addTimings([_frame(100 + i, ms)]);
      }
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
    }

    await frames(10);
    expect(takes.asked, isEmpty);
    await frames(20);
    expect(takes.asked, [(Asked.slow, 'home')]);
    profiling.dispose();
    monitor.dispose();
  });
}
