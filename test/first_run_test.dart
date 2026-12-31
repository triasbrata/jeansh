import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show AndroidFlutterLocalNotificationsPlugin;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/machine_checks.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/telemetry/telemetry.dart' show telemetryOn;
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/settings_profiles.dart';
import 'package:sshbox/src/ui/setup/machine_checks.dart';
import 'package:sshbox/src/ui/setup/profile_named.dart';
import 'package:sshbox/src/ui/setup/setup_intro.dart';
import 'package:sshbox/src/ui/setup/setup_preview.dart';
import 'package:sshbox/src/ui/setup/setup_wizard.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/title_bar.dart';
import 'package:sshbox/src/ui/termul/tui_look.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/profile_bar.dart';

import 'support/fake_check_runner.dart';

const _titles = [
  'Make it yours',
  'Where do your tabs go?',
  'Where do you work?',
  "You're all set",
];

/// Frames enough for a page to come and go. Not pumpAndSettle: a focused
/// field's cursor never settles.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _mockChannels(WidgetTester tester) {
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
}

/// What `main` does with them, then the app, in a window of [size].
Future<void> _start(
  WidgetTester tester, {
  Size size = const Size(1200, 800),
  bool skipIntro = true,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _mockChannels(tester);
  await profileNamed.load();
  await profileStore.load();
  await appTheme.load();
  await tabLayout.load();
  await tester.pumpWidget(SshboxApp());
  await tester.pump();
  if (skipIntro && find.byType(SetupIntro).evaluate().isNotEmpty) {
    await tester.tap(find.byType(SetupIntro));
  }
  if (settle) await _frames(tester);
}

/// Takes the app down and lets its toasts and timers end.
Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 11));
}

final _wizard = find.byType(SetupWizard);
final _continue = find.widgetWithText(TuiButton, 'Continue');
final _open = find.widgetWithText(TuiButton, 'Open Wren');
final _skip = find.widgetWithText(TuiButton, 'Skip setup');
final _cancel = find.widgetWithText(TuiButton, 'Cancel');
final _back = find.byTooltip('Back');
final _home = find.text('Welcome to Wren');
final _field = find.descendant(
  // Not the preview's own composer.
  of: find.byType(TuiField),
  matching: find.byType(TextField),
);

/// The question showing: the only one whose heading takes a tap.
int _showing() {
  final showing = [
    for (final (i, title) in _titles.indexed)
      if (find.text(title).hitTestable().evaluate().isNotEmpty) i,
  ];
  expect(showing, hasLength(1));
  return showing.single;
}

Future<void> _press(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _frames(tester);
}

/// Through every question with Continue alone.
Future<void> _through(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await _press(tester, _continue);
  }
  await _press(tester, _open);
}

/// The profile as a next start reads it.
Future<Profile> _saved() async {
  final store = ProfileStore();
  await store.load();
  return store.active;
}

Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

final _preview = find.byType(SetupPreview);

/// [finder] within the picture of the app.
Finder _pictured(Finder finder) =>
    find.descendant(of: _preview, matching: finder);

void main() {
  // This machine is never really checked: every model is over a fake.
  final runners = <FakeCheckRunner>[];
  FakeCheckRunner Function() machine = FakeCheckRunner.new;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    telemetryOn.value = false;
    runners.clear();
    machine = FakeCheckRunner.new;
    setupChecks = ({tmux}) {
      runners.add(machine());
      return MachineCheckModel(runner: runners.last);
    };
  });

  tearDown(() {
    telemetryOn.value = true;
    profileNamed.value = true;
    profileStore.reset();
    appTheme.value = AppTheme.defaults;
    tabLayout.value = TabLayout.horizontal;
    setupChecks = MachineCheckModel.local;
  });

  final desktop = TargetPlatformVariant.desktop();

  testWidgets(
    'a fresh install opens on the setup, once: Continue alone goes to Home '
    'with Personal in cobalt, tabs along the top and the system\'s appearance',
    (tester) async {
      await _start(tester);
      expect(_home, findsNothing);
      expect(_showing(), 0);
      expect(
        tester.widget<TextField>(_field).controller!.text,
        'Personal',
      );
      expect(find.byType(SetupPreview), findsOneWidget);
      // Nothing to go back to yet.
      await tester.tap(_back, warnIfMissed: false);
      await _frames(tester);
      expect(_showing(), 0);

      await _press(tester, _continue);
      expect(_showing(), 1);
      await _press(tester, _continue);
      expect(_showing(), 2);
      expect(_skip, findsOneWidget);
      await _press(tester, _continue);
      expect(_showing(), 3);
      expect(_skip, findsNothing);
      expect(find.text('Start an agent'), findsOneWidget);
      expect(
        find.text(
          defaultTargetPlatform == TargetPlatform.macOS ? '⌘T' : 'Ctrl+T',
        ),
        findsOneWidget,
      );
      // Nothing is saved before the last Continue.
      final before = await _prefs;
      expect(before.getString('sshbox.theme.mode'), isNull);
      expect(before.getString('sshbox.tabs.position'), isNull);
      expect(before.getBool(ProfileNamed.key), isFalse);

      await _press(tester, _open);
      expect(_wizard, findsNothing);
      expect(_home, findsOneWidget);
      expect(find.byType(HostEditPage), findsNothing);
      final profile = await _saved();
      expect(profile.name, 'Personal');
      expect(profile.colour, ProfileColour.cobalt);
      final prefs = await _prefs;
      expect(prefs.getString('sshbox.theme.mode'), 'system');
      expect(prefs.getString('sshbox.tabs.position'), 'horizontal');
      expect(prefs.getBool(ProfileNamed.key), isTrue);
      await _end(tester);

      // The next start.
      await _start(tester);
      expect(_wizard, findsNothing);
      expect(_home, findsOneWidget);
      await _end(tester);
    },
    variant: desktop,
  );

  testWidgets('the picture is the app of today, in the colour picked and with '
      'the tabs where they will be', (tester) async {
    await _start(tester);
    for (final words in ['PROJECTS', 'All projects', 'New Tab', 'api', 'web']) {
      expect(_pictured(find.text(words)), findsWidgets, reason: words);
    }
    expect(_pictured(find.text('MACHINES')), findsNothing);
    expect(_pictured(find.text('TABS')), findsNothing);
    // Nothing of it passes for a button of the shell.
    expect(find.byTooltip('Settings'), findsNothing);
    // Its sidebar list and, along the top, the strip.
    expect(_pictured(find.text('Home')), findsOneWidget);
    expect(_pictured(find.text('Fix the login test')), findsNWidgets(2));
    expect(_pictured(find.byType(TuiChatBubble)), findsWidgets);
    expect(_pictured(find.byType(ProfileDots)), findsOneWidget);
    Profile dot() => tester
        .widget<ProfileDots>(_pictured(find.byType(ProfileDots)))
        .picture!
        .single;
    await tester.ensureVisible(find.bySemanticsLabel('Azure'));
    await _frames(tester);
    await _press(tester, find.bySemanticsLabel('Azure'));
    expect(dot().colour, ProfileColour.azure);
    await _press(tester, _continue);
    await _press(tester, find.text('In the sidebar'));
    expect(_pictured(find.text('Home')), findsNothing);
    expect(_pictured(find.text('Fix the login test')), findsOneWidget);
    await _end(tester);
  }, variant: desktop);

  testWidgets('the picture takes 82 percent of the panel, centred and in '
      'proportion, in a wide window and at 900 wide', (tester) async {
    for (final size in const [Size(1200, 800), Size(900, 700)]) {
      await _start(tester, size: size);
      final panel = tester.getRect(_preview);
      final window = tester.getRect(_pictured(find.byType(FittedBox)).first);
      expect(window.width / panel.width, closeTo(.82, .001));
      expect(
        window.width / window.height,
        closeTo(SetupPreview.size.aspectRatio, .001),
      );
      expect(window.center.dx, closeTo(panel.center.dx, .5));
      expect(window.center.dy, closeTo(panel.center.dy, .5));
      await _end(tester);
    }
  }, variant: desktop);

  testWidgets('Continue\'s and Open Wren\'s labels stand in the middle, and '
      'the name\'s focus ring has room beside it', (tester) async {
    await _start(tester);
    void centred(Finder button, String label) => expect(
      tester
          .getCenter(find.descendant(of: button, matching: find.text(label)))
          .dx,
      closeTo(tester.getCenter(button).dx, 1),
    );
    centred(_continue, 'Continue');
    final list = tester.getRect(
      find.ancestor(of: _field, matching: find.byType(SingleChildScrollView)),
    );
    final field = tester.getRect(_field);
    expect(field.left - list.left, greaterThanOrEqualTo(8));
    expect(list.right - field.right, greaterThanOrEqualTo(8));
    for (var i = 0; i < 3; i++) {
      await _press(tester, _continue);
    }
    centred(_open, 'Open Wren');
    await _end(tester);
  }, variant: desktop);

  testWidgets('on a Mac the heading and Cancel keep clear of the window\'s '
      'buttons, and the picture runs up beside them', (tester) async {
    titleBar.value = (inset: 78, height: 28);
    addTearDown(() => titleBar.value = (inset: 0, height: 0));
    await _start(tester);
    expect(tester.getRect(find.text(_titles[0])).top, greaterThanOrEqualTo(28));
    expect(tester.getRect(_preview).top, 12);
    await _through(tester);
    await _press(tester, find.byTooltip('Settings').first);
    await _press(tester, find.text('Profiles').last);
    final again = find.widgetWithText(TuiButton, 'Set up again…');
    await tester.ensureVisible(again);
    await _frames(tester);
    await _press(tester, again);
    expect(tester.getRect(_cancel).top, greaterThanOrEqualTo(28));
    expect(
      tester.getRect(find.text(_titles[0])).top,
      greaterThanOrEqualTo(tester.getRect(_cancel).bottom),
    );
    await _end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('each answer is saved, and Back keeps them', (tester) async {
    await _start(tester);
    await tester.enterText(_field, '  Work ');
    await _frames(tester);
    await tester.ensureVisible(find.bySemanticsLabel('Azure'));
    await _frames(tester);
    await _press(tester, find.bySemanticsLabel('Azure'));
    await _press(tester, _continue);

    expect(find.byKey(const ValueKey('setup-preview-tabs')), findsOneWidget);
    await _press(tester, find.text('In the sidebar'));
    expect(find.byKey(const ValueKey('setup-preview-tabs')), findsNothing);
    await _press(tester, find.text('Light'));
    expect(
      Theme.of(tester.element(find.text(_titles[1]))).brightness,
      Brightness.light,
    );
    await _press(tester, _continue);
    await _press(tester, find.text('Add a server (SSH)'));

    // All the way back, and each answer is as it was left.
    await _press(tester, _back);
    expect(_showing(), 1);
    await _press(tester, _back);
    expect(_showing(), 0);
    expect(tester.widget<TextField>(_field).controller!.text, '  Work ');
    await _through(tester);

    expect(find.byType(HostEditPage), findsOneWidget);
    final profile = await _saved();
    expect(profile.name, 'Work');
    expect(profile.colour, ProfileColour.azure);
    final prefs = await _prefs;
    expect(prefs.getString('sshbox.tabs.position'), 'vertical');
    expect(prefs.getString('sshbox.theme.mode'), 'light');
    await _end(tester);
  }, variant: desktop);

  testWidgets('Skip setup goes to Home with the defaults, whatever was picked', (
    tester,
  ) async {
    await _start(tester);
    await tester.enterText(_field, 'Work');
    await _press(tester, _continue);
    await _press(tester, find.text('In the sidebar'));
    await _press(tester, find.text('Light'));
    await _press(tester, _continue);
    await _press(tester, find.text('Add a server (SSH)'));
    await _press(tester, _skip);

    expect(_home, findsOneWidget);
    expect(find.byType(HostEditPage), findsNothing);
    final profile = await _saved();
    expect(profile.name, 'Personal');
    expect(profile.colour, ProfileColour.cobalt);
    final prefs = await _prefs;
    expect(prefs.getString('sshbox.tabs.position'), 'horizontal');
    expect(prefs.getString('sshbox.theme.mode'), 'system');
    expect(prefs.getBool(ProfileNamed.key), isTrue);
    await _end(tester);
  }, variant: desktop);

  testWidgets('a name left blank stays Personal', (tester) async {
    await _start(tester);
    await tester.enterText(_field, '  ');
    await _through(tester);
    expect((await _saved()).name, 'Personal');
    await _end(tester);
  }, variant: desktop);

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
    testWidgets('somebody who has $what saved never sees it, and keeps the '
        'appearance they have', (tester) async {
      SharedPreferences.setMockInitialValues(saved);
      await _start(tester);
      expect(_wizard, findsNothing);
      expect(find.byType(SetupIntro), findsNothing);
      expect(_home, findsOneWidget);
      expect(appTheme.value.mode, ThemeMode.dark);
      expect((await _prefs).getBool(ProfileNamed.key), isTrue);
      await _end(tester);
    });
  }

  testWidgets('a setup left half way is shown the next time, whatever was '
      'saved since', (tester) async {
    await _start(tester);
    await _press(tester, _continue);
    await (await _prefs).setString('sshbox.telemetry.install', 'x');
    await _end(tester);
    profileNamed.value = true;

    await _start(tester);
    expect(_wizard, findsOneWidget);
    expect(_showing(), 0);
    await _end(tester);
  });

  testWidgets('the intro ends by itself, and a click or any key skips it', (
    tester,
  ) async {
    await _start(tester, skipIntro: false);
    expect(find.byType(SetupIntro), findsOneWidget);
    expect(find.text(_titles[0]), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text(SetupIntro.tagline), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await _frames(tester);
    expect(find.byType(SetupIntro), findsNothing);
    expect(_showing(), 0);
    await _end(tester);

    profileNamed.value = true;
    await _start(tester, skipIntro: false);
    await tester.tapAt(const Offset(600, 400));
    await _frames(tester);
    expect(find.byType(SetupIntro), findsNothing);
    expect(_showing(), 0);
    await _end(tester);

    profileNamed.value = true;
    await _start(tester, skipIntro: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await _frames(tester);
    expect(find.byType(SetupIntro), findsNothing);
    expect(_showing(), 0);
    await _end(tester);
  }, variant: desktop);

  testWidgets('with reduce motion there is no intro, and no slide', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await _start(tester, skipIntro: false, settle: false);
    // Not even for a frame: its own animation would run short here.
    expect(find.byType(SetupIntro), findsNothing);
    await _frames(tester);
    expect(_showing(), 0);

    final before = tester.getTopLeft(find.text(_titles[1])).dy;
    await tester.tap(_continue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final after = tester.getTopLeft(find.text(_titles[1])).dy;
    expect(after, lessThan(before));
    await _frames(tester);
    expect(tester.getTopLeft(find.text(_titles[1])).dy, after);
    await _end(tester);
  }, variant: desktop);

  testWidgets('Continue slides the list up over 320 ms', (tester) async {
    await _start(tester);
    double top() => tester.getTopLeft(find.text(_titles[1])).dy;
    final before = top();
    await tester.tap(_continue);
    await tester.pump();
    // The ticker's first frame, then a third of the way.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final midway = top();
    await _frames(tester);
    expect(midway, lessThan(before));
    expect(midway, greaterThan(top()));
    await _end(tester);
  }, variant: desktop);

  testWidgets('a drag stays with the question showing', (tester) async {
    await _start(tester);
    await _press(tester, _continue);
    final at = tester.getTopLeft(find.text(_titles[1])).dy;
    for (final by in const [500.0, -900.0]) {
      await tester.drag(find.text(_titles[1]), Offset(0, by));
      await _frames(tester);
      expect(_showing(), 1);
      expect(tester.getTopLeft(find.text(_titles[1])).dy, closeTo(at, 1));
    }
    await _end(tester);
  }, variant: desktop);

  testWidgets(
    'the keyboard alone: the name is selected to type over, Enter goes on, the '
    'arrows move between the cards',
    (tester) async {
      await _start(tester);
      final editable = tester.widget<EditableText>(
        find.descendant(
          of: find.byType(TuiField),
          matching: find.byType(EditableText),
        ),
      );
      expect(editable.focusNode.hasFocus, isTrue);
      expect(
        editable.controller.selection,
        const TextSelection(baseOffset: 0, extentOffset: 8),
      );
      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await _frames(tester);
      }

      await key(LogicalKeyboardKey.enter);
      expect(_showing(), 1);
      await key(LogicalKeyboardKey.arrowDown);
      expect(find.byKey(const ValueKey('setup-preview-tabs')), findsNothing);
      await key(LogicalKeyboardKey.arrowUp);
      expect(find.byKey(const ValueKey('setup-preview-tabs')), findsOneWidget);
      await key(LogicalKeyboardKey.arrowDown);
      await key(LogicalKeyboardKey.enter);
      expect(_showing(), 2);
      await key(LogicalKeyboardKey.arrowDown);
      await key(LogicalKeyboardKey.enter);
      expect(_showing(), 3);
      await key(LogicalKeyboardKey.enter);
      expect(find.byType(HostEditPage), findsOneWidget);
      expect((await _prefs).getString('sshbox.tabs.position'), 'vertical');
      await _end(tester);
    },
    variant: desktop,
  );

  testWidgets(
    'Tab reaches the colours, then Back, Continue and Skip setup, and Enter on '
    'one of those is its own',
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
      expect(_showing(), 1);

      await tabUntil(() => focusIn(_back), 'Back');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(tester);
      expect(_showing(), 0);

      await tabUntil(() => focusIn(_skip), 'Skip setup');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(tester);
      expect(_home, findsOneWidget);
      semantics.dispose();
      await _end(tester);
    },
    variant: desktop,
  );

  testWidgets('a screen reader is told each step\'s heading', (tester) async {
    final said = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<Object?>(
      SystemChannels.accessibility,
      (message) async {
        final event = message! as Map<Object?, Object?>;
        if (event['type'] == 'announce') {
          said.add((event['data']! as Map<Object?, Object?>)['message']);
        }
        return null;
      },
    );
    final semantics = tester.ensureSemantics();
    await _start(tester);
    expect(
      tester.getSemantics(find.text(_titles[0])),
      isSemantics(isHeader: true),
    );
    await _press(tester, _continue);
    await _press(tester, _back);
    expect(said, [_titles[1], _titles[0]]);
    // The other questions are not read.
    expect(find.bySemanticsLabel(_titles[2]), findsNothing);
    semantics.dispose();
    await _end(tester);
  }, variant: desktop);

  testWidgets('on a phone the column is alone, a server is picked and This '
      'machine is Not now; Continue stays in sight', (tester) async {
    await _start(tester, size: const Size(360, 640));
    expect(tester.takeException(), isNull);
    expect(find.byType(SetupPreview), findsNothing);
    expect(tester.widget<TextField>(_field).autofocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.getRect(_continue).bottom, lessThanOrEqualTo(640));
    expect(_continue.hitTestable(), findsOneWidget);
    // What does not fit scrolls, to the last of it.
    final grain = find.bySemanticsLabel('Grain');
    await tester.ensureVisible(grain);
    await _frames(tester);
    expect(
      tester.getRect(grain).bottom,
      lessThanOrEqualTo(tester.getRect(_continue).top),
    );

    // The keyboard up, Continue stays above it.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _frames(tester);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(_continue).bottom, lessThanOrEqualTo(340));
    tester.view.viewInsets = FakeViewPadding.zero;
    await _frames(tester);

    await _press(tester, _continue);
    await _press(tester, _continue);
    expect(find.text('Not now'), findsOneWidget);
    expect(find.text('This device'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Add a server (SSH)')).dy,
      lessThan(tester.getTopLeft(find.text('Not now')).dy),
    );
    await _press(tester, _continue);
    await _press(tester, _open);
    // Picked from the start.
    expect(find.byType(HostEditPage), findsOneWidget);
    // The setup's first machine is in Agent mode unless unticked (#1339).
    final agentMode = find.byWidgetPredicate(
      (widget) => widget is TuiSwitch && widget.label == 'Agent mode',
      skipOffstage: false,
    );
    expect(tester.widget<TuiSwitch>(agentMode).value, isTrue);
    await _end(tester);
  });

  testWidgets('on a phone, Not now opens no host editor', (tester) async {
    await _start(tester, size: const Size(390, 844));
    await _press(tester, _continue);
    await _press(tester, _continue);
    await _press(tester, find.text('Not now'));
    await _press(tester, _continue);
    await _press(tester, _open);
    expect(find.byType(HostEditPage), findsNothing);
    expect(_wizard, findsNothing);
    await _end(tester);
  });

  testWidgets('this machine is named for the platform', (tester) async {
    await _start(tester);
    await _press(tester, _continue);
    await _press(tester, _continue);
    final name = switch (defaultTargetPlatform) {
      TargetPlatform.macOS => 'This Mac',
      TargetPlatform.windows => 'This PC',
      _ => 'This computer',
    };
    expect(
      find.descendant(of: find.byType(TuiOpenRow), matching: find.text(name)),
      findsOneWidget,
    );
    await _end(tester);
  }, variant: desktop);

  testWidgets(
    'this machine is checked from when where the person works is reached, and '
    'shown only while it is picked',
    (tester) async {
      await _start(tester);
      await _press(tester, _continue);
      expect(runners, isEmpty);
      expect(find.byType(MachineChecks), findsNothing);
      await _press(tester, _continue);
      expect(runners, hasLength(1));
      expect(find.text('Claude Code 2.1.352'), findsOneWidget);

      await _press(tester, find.text('Add a server (SSH)'));
      expect(find.byType(MachineChecks), findsNothing);
      await _press(tester, find.byType(TuiOpenRow).hitTestable().first);
      expect(find.byType(MachineChecks), findsOneWidget);

      // The same checks on the way back, ended with the setup.
      await _press(tester, _back);
      await _press(tester, _continue);
      expect(runners, hasLength(1));
      expect(runners.single.disposed, isFalse);
      await _press(tester, _skip);
      expect(runners.single.disposed, isTrue);
      await _end(tester);
    },
    variant: desktop,
  );

  testWidgets('Enter on a check\'s button is its own, not Continue', (
    tester,
  ) async {
    machine = () => FakeCheckRunner(auth: FakeCheckRunner.signedOut);
    await _start(tester);
    await _press(tester, _continue);
    await _press(tester, _continue);
    final copy = find.widgetWithText(TuiButton, 'Sign in');
    for (var i = 0; i < 40; i++) {
      final context = FocusManager.instance.primaryFocus?.context;
      final held = find.byElementPredicate((e) => e == context);
      if (find.ancestor(of: held, matching: copy).evaluate().isNotEmpty) break;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _frames(tester);
    expect(runners.single.signInRun, isNotNull);
    expect(_showing(), 2);
    await _end(tester);
  }, variant: desktop);

  testWidgets('leaving while Claude Code installs does not end the installer', (
    tester,
  ) async {
    machine = () => FakeCheckRunner(claude: FakeCheckRunner.noClaude);
    await _start(tester);
    await _press(tester, _continue);
    await _press(tester, _continue);
    final runner = runners.single;
    await _press(tester, find.widgetWithText(TuiButton, 'Install'));
    // The question before it, whose button says the same.
    await _press(tester, find.widgetWithText(TuiButton, 'Install').last);
    expect(runner.count('install'), 1);

    await _press(tester, _skip);
    expect(_wizard, findsNothing);
    expect(runner.disposed, isFalse);
    expect(runner.cancelled, isNot(contains('install')));

    runner.claude = '2.1.352 (Claude Code)';
    runner.installer.complete();
    await _frames(tester);
    expect(runner.disposed, isTrue);
    await _end(tester);
  }, variant: desktop);

  testWidgets('a phone checks no machine', (tester) async {
    await _start(tester, size: const Size(390, 844));
    await _press(tester, _continue);
    await _press(tester, _continue);
    expect(runners, isEmpty);
    expect(find.byType(MachineChecks), findsNothing);
    await _end(tester);
  });

  group('opened again from Settings › Profiles', () {
    Future<void> open(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Settings').first);
      await _frames(tester);
      await tester.tap(find.text('Profiles').last);
      await _frames(tester);
      final again = find.widgetWithText(TuiButton, 'Set up again…');
      await tester.ensureVisible(again);
      await _frames(tester);
      await _press(tester, again);
    }

    final saved = <String, Object>{
      'sshbox.profile.named': true,
      'sshbox.profiles.v1':
          '{"active":"personal","profiles":'
          '[{"id":"personal","name":"Office","colour":"rose"}]}',
      'sshbox.theme.mode': 'light',
      'sshbox.tabs.position': 'vertical',
    };

    Future<Map<String, Object?>> everything() async {
      final prefs = await _prefs;
      return {for (final key in prefs.getKeys()) key: prefs.get(key)};
    }

    testWidgets('today\'s answers are filled in, with no intro, and Cancel or '
        'Escape changes nothing', (tester) async {
      SharedPreferences.setMockInitialValues(saved);
      await _start(tester);
      for (final byEscape in [false, true]) {
        await open(tester);
        expect(find.byType(SetupIntro), findsNothing);
        expect(tester.widget<TextField>(_field).controller!.text, 'Office');
        expect(
          Theme.of(tester.element(find.text(_titles[0]))).brightness,
          Brightness.light,
        );
        final before = await everything();
        await tester.enterText(_field, 'Other');
        await _press(tester, _continue);
        await _press(tester, find.text('Along the top'));
        await _press(tester, find.text('Dark'));
        if (byEscape) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await _frames(tester);
        } else {
          await _press(tester, _cancel);
        }
        expect(_wizard, findsNothing);
        expect(find.byType(ProfilesSection), findsOneWidget);
        expect(await everything(), before);
        expect(tabLayout.value, TabLayout.vertical);
        expect(appTheme.value.mode, ThemeMode.light);
      }
      await _end(tester);
    }, variant: desktop);

    testWidgets('gone through untouched it changes nothing, and Skip setup '
        'leaves as Cancel does', (tester) async {
      SharedPreferences.setMockInitialValues(saved);
      await _start(tester);
      await open(tester);
      final before = await everything();
      await _through(tester);
      expect(_wizard, findsNothing);
      expect(find.byType(HostEditPage), findsNothing);
      expect(await everything(), before);

      final again = find.widgetWithText(TuiButton, 'Set up again…');
      await _press(tester, again);
      await tester.enterText(_field, 'Other');
      await _press(tester, _skip);
      expect(_wizard, findsNothing);
      expect(await everything(), before);
      await _end(tester);
    }, variant: desktop);

    testWidgets('what is changed is saved, and a server opens its editor over '
        'Home', (tester) async {
      SharedPreferences.setMockInitialValues(saved);
      await _start(tester);
      await open(tester);
      await tester.enterText(_field, 'Work');
      await _press(tester, _continue);
      await _press(tester, _continue);
      await _press(tester, find.text('Add a server (SSH)'));
      await _press(tester, _continue);
      await _press(tester, _open);
      expect(_wizard, findsNothing);
      expect(find.byType(HostEditPage), findsOneWidget);
      expect((await _saved()).name, 'Work');
      expect(appTheme.value.mode, ThemeMode.light);
      expect(tabLayout.value, TabLayout.vertical);
      await _end(tester);
    }, variant: desktop);
  });

  testWidgets('small text on the profile\'s colour and Continue\'s label read '
      'at 4.5:1, in dark, light and strong colours', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await profileStore.load();
    // Each mark there is: found, missing and failed.
    machine = () => FakeCheckRunner(
      auth: FakeCheckRunner.signedOut,
      tmux: 'what is this',
    );

    final looks = [
      for (final colour in ProfileColour.presets) ProfileLook(preset: colour),
      for (final colour in ProfileColour.presets)
        ProfileLook(preset: colour, strength: 1, grain: 1),
      ProfileLook(preset: ProfileColour.custom(0xFFFFFF00), strength: 1),
      ProfileLook(preset: ProfileColour.custom(0xFF777777), strength: 1),
    ];
    for (final mode in [ThemeMode.dark, ThemeMode.light]) {
      for (final (i, look) in looks.indexed) {
        await profileStore.setLook(profileStore.activeId, look);
        appTheme.value = (mode: mode, scheme: AppTheme.defaults.scheme);
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('$mode $i'),
            home: SetupWizard(reopened: true, onDone: (_) {}, onCancel: () {}),
          ),
        );
        await _frames(tester);

        final paint = lookPaint(
          profileStore.active.look,
          mode == ThemeMode.dark ? Brightness.dark : Brightness.light,
        );
        final grounds = [
          for (final stop in paint.gradient.colors)
            Color.lerp(stop, paint.ink, paint.grain)!,
        ];
        Color inkOf(Finder finder) => tester
            .renderObject<RenderParagraph>(
              find.descendant(of: finder, matching: find.byType(RichText)).first,
            )
            .text
            .style!
            .color!;
        void reads(String what, Color ink, Color ground) => expect(
          tuiContrast(ink, ground, over: ground),
          greaterThanOrEqualTo(4.5),
          reason: '$what, ${mode.name}, look $i',
        );

        final onLook = {
          'the line under the title': find.text(
            'A profile keeps its own machines and colour, like Work or '
            'Personal.',
          ),
          'the helper': find.text('Shown in the profile switcher.'),
          'Cancel': _cancel,
          'Skip setup': _skip,
        };
        for (final MapEntry(key: what, value: finder) in onLook.entries) {
          final ink = inkOf(finder);
          for (final ground in grounds) {
            reads(what, ink, ground);
          }
        }
        final fill = Color(profileStore.active.look.main.argb);
        final label = inkOf(_continue);
        expect([const Color(0xFFFFFFFF), const Color(0xFF000000)], contains(label));
        final colours = TermulButtons.profile(fill);
        for (final ground in [colours.fill, colours.hover, colours.pressed]) {
          reads('Continue', label, ground);
        }

        // The cards are the page's own, the look not under their words.
        await _press(tester, _continue);
        await _press(tester, _continue);
        for (final what in [
          'Claude Code 2.1.352',
          'found',
          'Not signed in to Claude',
          'Could not check tmux',
        ]) {
          final ink = inkOf(
            find.ancestor(
              of: find.text(what),
              matching: find.byType(TuiText),
            ),
          );
          for (final ground in grounds) {
            reads(what, ink, ground);
          }
        }
        for (final mark in [Icons.check, Icons.remove, Icons.close]) {
          final ink = tester
              .widgetList<Icon>(
                find.descendant(
                  of: find.byType(MachineChecks),
                  matching: find.byIcon(mark),
                ),
              )
              .first
              .color!;
          for (final ground in grounds) {
            expect(
              tuiContrast(ink, ground, over: ground),
              greaterThanOrEqualTo(3),
              reason: '$mark, ${mode.name}, look $i',
            );
          }
        }
        await _press(tester, _back);
        final card = find.byType(TuiOpenRow).first;
        final ground = tester
            .widget<Material>(
              find.descendant(of: card, matching: find.byType(Material)).first,
            )
            .color!;
        expect(ground.a, 1);
        reads(
          'a card\'s detail',
          inkOf(find.text('A row of tabs above your work')),
          ground,
        );
      }
    }
    await _end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Android\'s ask to post notifications waits for the setup, and '
      'comes once after it', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    _mockChannels(tester);
    // MainActivity answers the notification icon's id, as the app does:
    // without it the plugin is not started and nothing asks (JEANSH-8).
    messenger.setMockMethodCallHandler(
      const MethodChannel('sshbox/share'),
      (call) async => call.method == 'notificationIcon' ? '2131165312' : null,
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
    await tester.pump();
    await tester.tap(find.byType(SetupIntro));
    await _frames(tester);
    expect(_wizard, findsOneWidget);
    expect(asked, 0, reason: 'asked over the setup');

    await _press(tester, _skip);
    expect(asked, 1);
    await _end(tester);
  });

  // Last: it loads the app's own font, which stays for whatever runs after.
  testWidgets('the word about telemetry waits for the setup, and lands clear '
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
    await _start(tester, size: const Size(800, 600));
    expect(find.textContaining('Wren reports crashes'), findsNothing);

    await _press(tester, _skip);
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
