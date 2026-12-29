import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show AndroidFlutterLocalNotificationsPlugin;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/telemetry/telemetry.dart' show telemetryOn;
import 'package:sshbox/src/ui/first_run_page.dart';
import 'package:sshbox/src/ui/termul/tui_button.dart';
import 'package:sshbox/src/ui/toast.dart' show TuiToastCard;

/// Frames enough for a page to come and go. Not pumpAndSettle: a focused
/// field's cursor never settles.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// What `main` does with them, then the app.
Future<void> _start(WidgetTester tester) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  for (final name in [
    'sshbox/share',
    'dexterous.com/flutter/local_notifications',
    'com.llfbandit.app_links/messages',
  ]) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
  }
  messenger.setMockStreamHandler(
    const EventChannel('com.llfbandit.app_links/events'),
    MockStreamHandler.inline(onListen: (_, _) {}),
  );
  await profileNamed.load();
  await profileStore.load();
  await tester.pumpWidget(SshboxApp());
  await _frames(tester);
}

/// Takes the app down and lets its toasts and timers end.
Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 11));
}

final _card = find.byType(FirstRunPage);
final _continue = find.descendant(
  of: _card,
  matching: find.widgetWithText(TuiButton, 'Continue'),
);
final _home = find.text('Welcome to Wren');

TextField _nameField(WidgetTester tester) => tester.widget<TextField>(
  find.descendant(of: _card, matching: find.byType(TextField)),
);

/// The profile as a next start reads it.
Future<Profile> _saved() async {
  final store = ProfileStore();
  await store.load();
  return store.active;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    telemetryOn.value = false;
  });

  tearDown(() {
    telemetryOn.value = true;
    profileNamed.value = true;
    profileStore.reset();
  });

  testWidgets('a fresh install opens on the profile card, once: Continue '
      'alone keeps Personal, in cobalt', (tester) async {
    await _start(tester);
    expect(find.text('Name your profile'), findsOneWidget);
    expect(_nameField(tester).controller!.text, 'Personal');
    expect(_home, findsNothing);

    await tester.tap(_continue);
    await _frames(tester);
    expect(_card, findsNothing);
    expect(_home, findsOneWidget);
    final profile = await _saved();
    expect(profile.name, 'Personal');
    expect(profile.colour, ProfileColour.cobalt);
    await _end(tester);

    // The next start.
    await _start(tester);
    expect(_card, findsNothing);
    expect(_home, findsOneWidget);
    await _end(tester);
  });

  testWidgets('the name typed and the colour picked are the profile\'s', (
    tester,
  ) async {
    await _start(tester);
    await tester.enterText(
      find.descendant(of: _card, matching: find.byType(TextField)),
      '  Work ',
    );
    // The field scrolls itself into view first; then the colours are.
    await _frames(tester);
    await tester.ensureVisible(find.bySemanticsLabel('Azure'));
    await _frames(tester);
    await tester.tap(find.bySemanticsLabel('Azure'));
    await _frames(tester);
    // Nothing is saved before Continue.
    expect((await _saved()).name, 'Personal');

    await tester.tap(_continue);
    await _frames(tester);
    final profile = await _saved();
    expect(profile.name, 'Work');
    expect(profile.colour, ProfileColour.azure);
    await _end(tester);
  });

  testWidgets('a name left blank stays Personal', (tester) async {
    await _start(tester);
    await tester.enterText(
      find.descendant(of: _card, matching: find.byType(TextField)),
      '  ',
    );
    await tester.tap(_continue);
    await _frames(tester);
    expect((await _saved()).name, 'Personal');
    await _end(tester);
  });

  for (final (what, saved) in <(String, Map<String, Object>)>[
    ('a host', {'sshbox.hosts.v1': '[]'}),
    (
      'a profile',
      {
        'sshbox.profiles.v1':
            '{"active":"personal","profiles":[{"id":"personal","name":"Me"}]}',
      },
    ),
    ('a setting', {'sshbox.terminal.fontSize': 15.0}),
    (
      'only the flag an older build wrote at its first start',
      {'sshbox.onboarding.done': true},
    ),
  ]) {
    testWidgets('somebody who has $what saved is never asked', (tester) async {
      SharedPreferences.setMockInitialValues(saved);
      await _start(tester);
      expect(_card, findsNothing);
      expect(_home, findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(ProfileNamed.key), isTrue);
      await _end(tester);
    });
  }

  testWidgets('a start left at the card is asked the next time, whatever was '
      'saved since', (tester) async {
    await _start(tester);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('sshbox.telemetry.install', 'x');
    await _end(tester);
    profileNamed.value = true;

    await _start(tester);
    expect(_card, findsOneWidget);
    await _end(tester);
  });

  testWidgets(
    'the keyboard alone: the name is selected to type over, and Enter goes on',
    (tester) async {
      await _start(tester);
      final editable = tester.widget<EditableText>(
        find.descendant(of: _card, matching: find.byType(EditableText)),
      );
      expect(editable.focusNode.hasFocus, isTrue);
      expect(
        editable.controller.selection,
        const TextSelection(baseOffset: 0, extentOffset: 8),
      );
      // What the platform sends for Enter in a field.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _frames(tester);
      expect(_home, findsOneWidget);
      await _end(tester);
    },
    variant: TargetPlatformVariant.desktop(),
  );

  testWidgets(
    'Tab reaches the colours, which the arrows move, and then Continue, which '
    'Enter presses',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await _start(tester);

      /// What holds the keyboard is inside the widget [finder] finds.
      bool focusIn(Finder finder) {
        final context = FocusManager.instance.primaryFocus?.context;
        if (context == null) return false;
        final held = find.byElementPredicate((e) => e == context);
        return find.ancestor(of: held, matching: finder).evaluate().isNotEmpty;
      }

      Future<void> tabUntil(bool Function() there, String what) async {
        for (var i = 0; i < 40 && !there(); i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(there(), isTrue, reason: 'Tab never reached $what');
      }

      await tabUntil(
        () => focusIn(find.bySemanticsLabel('Colour presets')),
        'the presets',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _frames(tester);
      await tabUntil(() => focusIn(_continue), 'Continue');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(tester);
      expect(_home, findsOneWidget);
      expect((await _saved()).colour, ProfileColour.azure);
      semantics.dispose();
      await _end(tester);
    },
    variant: TargetPlatformVariant.desktop(),
  );

  testWidgets('on a phone the card fits, Continue in sight, and the keyboard '
      'stays down', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _start(tester);
    expect(tester.takeException(), isNull);
    expect(_nameField(tester).autofocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    final button = tester.getRect(_continue);
    expect(button.bottom, lessThanOrEqualTo(640));
    expect(_continue.hitTestable(), findsOneWidget);
    // What does not fit scrolls, to the last of it.
    final grain = find.bySemanticsLabel('Grain');
    await tester.ensureVisible(grain);
    await tester.pump();
    expect(tester.getRect(grain).bottom, lessThanOrEqualTo(button.top));

    // The keyboard up, Continue stays above it.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _frames(tester);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(_continue).bottom, lessThanOrEqualTo(340));

    await tester.tap(_continue);
    await _frames(tester);
    expect(_card, findsNothing);
    await _end(tester);
  });

  testWidgets('Android\'s ask to post notifications waits for the card, and '
      'comes once after Continue', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    // MainActivity answers the notification icon's id, as the app does:
    // without it the plugin is not started and nothing asks (JEANSH-8).
    messenger.setMockMethodCallHandler(
      const MethodChannel('sshbox/share'),
      (call) async => call.method == 'notificationIcon' ? '2131165312' : null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.app_links/messages'),
      (_) async => null,
    );
    messenger.setMockStreamHandler(
      const EventChannel('com.llfbandit.app_links/events'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    var asked = 0;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    messenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async => switch (call.method) {
        'requestNotificationsPermission' => (asked++, true).$2,
        'initialize' => true,
        _ => null,
      },
    );
    await profileNamed.load();
    await tester.pumpWidget(SshboxApp());
    await _frames(tester);
    expect(_card, findsOneWidget);
    expect(asked, 0, reason: 'asked over the card');

    await tester.tap(_continue);
    await _frames(tester);
    expect(asked, 1);
    await _end(tester);
  });

  // Last: it loads the app's own font, which stays for whatever runs after.
  testWidgets('the word about telemetry waits for the card, and lands clear '
      'of Home', (tester) async {
    // What is measured below is how tall the words make the notice. The test
    // font is far wider than the app's, so load the app's own.
    final inter = FontLoader('Inter');
    for (final weight in const ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      final bytes = File('assets/fonts/inter/Inter-$weight.ttf');
      inter.addFont(
        Future.value(ByteData.sublistView(bytes.readAsBytesSync())),
      );
    }
    await inter.load();
    telemetryOn.value = true;
    await _start(tester);
    expect(find.textContaining('Wren reports crashes'), findsNothing);

    await tester.tap(_continue);
    await _frames(tester);
    final notice = find.textContaining('Wren reports crashes');
    expect(notice, findsOneWidget);
    // Low on Home, where it lands: clear of the header, the title and Add.
    final card = tester.getRect(
      find.ancestor(of: notice, matching: find.byType(TuiToastCard)),
    );
    for (final (what, finder) in [
      ('the title', _home),
      ('the words', find.text('Add an SSH host')),
      ('Add host', find.bySemanticsLabel('Add host')),
    ]) {
      expect(
        card.overlaps(tester.getRect(finder.first)),
        isFalse,
        reason: 'the notice lies over $what',
      );
    }
    await _end(tester);
  });
}
