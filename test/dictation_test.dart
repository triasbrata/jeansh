import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/dictation.dart';

import 'fake_dictation.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  /// What the runner calls.
  Future<void> says(String method, [Object? arguments]) async {
    await messenger.handlePlatformMessage(
      dictationChannel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      ),
      (_) {},
    );
  }

  final calls = <MethodCall>[];
  void runner(Future<Object?> Function(MethodCall call) answer) {
    calls.clear();
    messenger.setMockMethodCallHandler(dictationChannel, (call) {
      calls.add(call);
      return answer(call);
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(dictationChannel, null),
    );
  }

  group('the transcript', () {
    test('a piece grows until it is done, and the next follows it', () {
      final t = Transcript()
        ..add('hel', done: false)
        ..add('hello', done: false);
      expect(t.text, 'hello');
      t
        ..add('hello', done: true)
        ..add(' and ', done: false);
      expect(t.text, 'hello and');
      t.add('and more', done: true);
      expect(t.text, 'hello and more');
    });

    test(
      'a finished part said again is not doubled, and silence is nothing',
      () {
        final t = Transcript()
          ..add('run the tests', done: true)
          ..add('run the tests then push', done: false);
        expect(t.text, 'run the tests then push');
        t
          ..add('  ', done: true)
          ..add('run the tests then push', done: true)
          ..add('run the tests then push', done: true);
        expect(t.text, 'run the tests then push');
      },
    );
  });

  group("the system's recogniser", () {
    test('says which engines the device has, on-device first', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      runner((_) async => {'device': true, 'system': true});
      var engines = await dictationEngines();
      expect([for (final e in engines) e.id], ['device', 'system']);
      expect(engines.first.leavesDevice, isFalse);
      expect(engines.first.label, 'On this device');
      expect(engines.first.marker, 'on device');
      expect(engines.first.about, contains('stays on this device'));
      expect(engines.last.leavesDevice, isTrue);
      expect(engines.last.label, 'System service');
      expect(engines.last.marker, 'may leave device');
      expect(engines.last.about, contains('Apple/Google'));

      runner((_) async => {'device': false, 'system': false});
      expect(await dictationEngines(), isEmpty);
      runner((_) async => throw PlatformException(code: 'no'));
      expect(await dictationEngines(), isEmpty);
      messenger.setMockMethodCallHandler(dictationChannel, null);
      expect(await dictationEngines(), isEmpty);
    });

    test(
      'there is none on Linux or Windows, and the runner is not asked',
      () async {
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        runner((_) async => {'device': true});
        for (final p in [TargetPlatform.linux, TargetPlatform.windows]) {
          debugDefaultTargetPlatformOverride = p;
          expect(dictationPlatform, isFalse);
          expect(await dictationEngines(), isEmpty);
        }
        expect(calls, isEmpty);
      },
    );

    test('listens on the device only when asked to, and puts the words '
        'together', () async {
      runner((call) async {
        if (call.method == 'stop') {
          await says('text', {'text': 'and push', 'done': true});
        }
        return null;
      });
      final failed = <String>[];
      final session = await const NativeDictationEngine(onDevice: true)
          .start(onFailed: failed.add);
      expect(calls.single.method, 'start');
      expect(calls.single.arguments, {'onDevice': true});
      final levels = <double>[];
      session.levels.listen(levels.add);
      await says('level', 0.5);
      await says('text', {'text': 'commit', 'done': true});
      await says('failed', 'the line went');
      expect(await session.finish(), 'commit and push');
      expect(calls.last.method, 'stop');
      expect(levels, [0.5]);
      expect(failed, ['the line went']);

      final other = await const NativeDictationEngine(onDevice: false)
          .start(onFailed: failed.add);
      expect(calls.last.arguments, {'onDevice': false});
      other.cancel();
      expect(calls.last.method, 'cancel');
    });

    test('a refusal and a failure are told apart', () async {
      const engine = NativeDictationEngine(onDevice: true);
      runner((_) async => throw PlatformException(code: 'denied'));
      await expectLater(
        engine.start(onFailed: (_) {}),
        throwsA(isA<DictationDenied>()),
      );
      runner(
        (_) async =>
            throw PlatformException(code: 'failed', message: 'No microphone.'),
      );
      await expectLater(
        engine.start(onFailed: (_) {}),
        throwsA(
          isA<DictationFailed>().having((e) => '$e', 'says', 'No microphone.'),
        ),
      );
    });
  });

  test('the choice is kept', () async {
    SharedPreferences.setMockInitialValues({});
    final setting = DictationEngineSetting();
    await setting.load();
    expect(setting.value, isNull);
    await setting.choose('system');
    final again = DictationEngineSetting();
    await again.load();
    expect(again.value, 'system');
  });

  group('dictating into a box', () {
    late TextEditingController box;
    late FakeEngine engine;
    late List<String> problems;
    late int inserted;

    Dictation dictation([TextEditingController? into]) {
      final d = Dictation(
        into ?? box,
        onProblem: problems.add,
        onInserted: () => inserted++,
      );
      addTearDown(d.dispose);
      return d;
    }

    setUp(() {
      box = TextEditingController();
      engine = FakeEngine();
      problems = [];
      inserted = 0;
    });

    test('the words go in at the cursor, spaced from what was typed', () async {
      final d = dictation();
      box.value = const TextEditingValue(
        text: 'fix now',
        selection: TextSelection.collapsed(offset: 3),
      );
      engine.says = ' the test ';
      await d.start(engine);
      expect(d.busy, isTrue);
      expect(d.engine, engine);
      await d.finish();
      expect(box.text, 'fix the test now');
      expect(box.selection.baseOffset, 'fix the test'.length);
      expect(d.busy, isFalse);
      expect(inserted, 1);

      box.value = const TextEditingValue(
        text: 'a \nb',
        selection: TextSelection.collapsed(offset: 3),
      );
      engine.says = 'x';
      await d.start(engine);
      await d.finish();
      expect(box.text, 'a \nx b');

      // A box never focused has no cursor: at the end.
      box.value = const TextEditingValue(text: 'end');
      await d.start(engine);
      await d.finish();
      expect(box.text, 'end x');

      // Nothing heard changes nothing.
      engine.says = '  ';
      await d.start(engine);
      await d.finish();
      expect(box.text, 'end x');
      expect(inserted, 3);
    });

    test('levels are kept for the line, the oldest dropped', () async {
      final d = dictation();
      await d.start(engine);
      var ticks = 0;
      d.meter.addListener(() => ticks++);
      for (var i = 0; i < 200; i++) {
        engine.session.heard.add(i == 199 ? 7 : 0.5);
      }
      await Future<void>.delayed(Duration.zero);
      expect(d.levels.length, 160);
      expect(d.levels.last, 1);
      expect(ticks, 200);
    });

    test(
      'one box listens at a time, and a second start of it does nothing',
      () async {
        final first = dictation();
        final other = TextEditingController();
        final second = dictation(other);
        await first.start(engine);
        await first.start(engine);
        expect(engine.sessions, hasLength(1));
        await second.start(engine);
        expect(first.busy, isFalse);
        expect(box.text, 'hello there');
        expect(second.busy, isTrue);
      },
    );

    test('the background ends it with the words kept: a desktop as soon as '
        'another app is in front, a phone once it is hidden', () async {
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final (platform, state, ends) in [
        (TargetPlatform.android, AppLifecycleState.inactive, false),
        (TargetPlatform.android, AppLifecycleState.hidden, true),
        (TargetPlatform.iOS, AppLifecycleState.paused, true),
        (TargetPlatform.macOS, AppLifecycleState.inactive, true),
        (TargetPlatform.macOS, AppLifecycleState.resumed, false),
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        box.clear();
        final d = dictation();
        await d.start(engine);
        d.didChangeAppLifecycleState(state);
        await Future<void>.delayed(Duration.zero);
        expect(box.text, ends ? 'hello there' : '', reason: '$platform $state');
        d.cancel();
      }
    });

    test('a refusal is thrown and remembered until one is allowed', () async {
      final d = dictation();
      engine.refuse = const DictationDenied();
      await expectLater(d.start(engine), throwsA(isA<DictationDenied>()));
      expect(d.denied, isTrue);
      expect(d.busy, isFalse);
      engine.refuse = null;
      await d.start(engine);
      expect(d.denied, isFalse);
    });

    test('a failure to start, to go on or to finish is said', () async {
      final d = dictation();
      engine.refuse = const DictationFailed('No microphone.');
      await d.start(engine);
      expect(d.busy, isFalse);
      expect(problems, ['No microphone.']);

      engine.refuse = null;
      await d.start(engine);
      engine.fail!('The line went.');
      await Future<void>.delayed(Duration.zero);
      expect(d.busy, isFalse);
      expect(box.text, 'hello there');
      expect(problems.last, 'The line went.');

      engine.reading = Completer();
      await d.start(engine);
      final done = d.finish();
      engine.reading!.completeError(StateError('broke'));
      await done;
      expect(problems.last, contains('broke'));
      expect(d.busy, isFalse);
    });

    test(
      'cancelled, nothing goes in, even as the words are being read',
      () async {
        final d = dictation();
        await d.start(engine);
        d.cancel();
        expect(engine.session.cancelled, isTrue);
        expect(d.busy, isFalse);
        d.cancel();

        engine.reading = Completer();
        await d.start(engine);
        final done = d.finish();
        expect(d.state, DictationState.transcribing);
        await d.finish();
        d.cancel();
        engine.reading!.complete();
        await done;
        expect(box.text, '');
      },
    );

    test(
      'a box that goes while the permission is asked never listens',
      () async {
        final d = Dictation(box, onProblem: problems.add);
        engine.asking = Completer();
        final starting = d.start(engine);
        await Future<void>.delayed(Duration.zero);
        d.dispose();
        engine.asking!.complete();
        await starting;
        expect(engine.session.cancelled, isTrue);
        expect(d.busy, isFalse);
      },
    );
  });
}
