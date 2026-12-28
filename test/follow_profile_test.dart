import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/terminal_schemes.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:xterm2/xterm.dart' show TerminalTheme;

/// Every main colour a profile can have: the presets, and the field's dots
/// from edge to edge.
final _mains = [
  for (final preset in ProfileColour.presets) Color(preset.argb),
  for (var x = 0; x <= 20; x++)
    for (var y = 0; y <= 20; y++) fieldColour(Offset(x / 20, y / 20)),
];

/// The sixteen text colours and the plain text's.
List<Color> _inks(TerminalTheme t) => [
  t.foreground,
  t.black,
  t.red,
  t.green,
  t.yellow,
  t.blue,
  t.magenta,
  t.cyan,
  t.white,
  t.brightBlack,
  t.brightRed,
  t.brightGreen,
  t.brightYellow,
  t.brightBlue,
  t.brightMagenta,
  t.brightCyan,
  t.brightWhite,
];

double _contrast(Color ink, Color ground) =>
    tuiContrast(ink, ground, over: ground);

void main() {
  final wren = terminalSchemes.firstWhere((s) => s.id == 'clode');

  test('Follow profile is first and the default, and tints the page, cursor '
      'and selection alone', () {
    expect(terminalSchemes.first, same(followProfile));
    expect(AppTheme.defaults.scheme, same(followProfile));
    for (final brightness in Brightness.values) {
      final plain = wren.terminal(brightness);
      for (final main in _mains) {
        final t = followProfile.terminal(brightness, main);
        expect(_inks(t), _inks(plain), reason: '$brightness $main');
      }
      final blue = followProfile.terminal(brightness, const Color(0xFF3E6EF6));
      expect(blue.background, isNot(plain.background));
      expect(blue.cursor, isNot(plain.cursor));
      expect(blue.selection, isNot(plain.selection));
      // A tint of the colour, not the colour: bluest on a page as light as
      // Wren's.
      expect(blue.background.b, greaterThan(blue.background.r));
      expect(
        blue.background.computeLuminance(),
        closeTo(plain.background.computeLuminance(), .01),
      );
      // Built once, so xterm2 is not handed a new theme on every rebuild.
      expect(
        followProfile.terminal(brightness, const Color(0xFF3E6EF6)),
        same(blue),
      );
      // Another theme stays itself.
      expect(wren.terminal(brightness, const Color(0xFF3E6EF6)), same(plain));
    }
  });

  test('text reads on the tint over the whole colour field', () {
    for (final brightness in Brightness.values) {
      final plain = wren.terminal(brightness);
      for (final main in _mains) {
        final t = followProfile.terminal(brightness, main);
        final where = '${brightness.name} $main';
        // No ink reads worse than on Wren's own page.
        for (final (i, ink) in _inks(t).indexed) {
          expect(
            _contrast(ink, t.background),
            greaterThanOrEqualTo(
              _contrast(_inks(plain)[i], plain.background) - .02,
            ),
            reason: '$where ink $i',
          );
        }
        expect(_contrast(t.foreground, t.background), greaterThan(7));
        expect(
          _contrast(t.foreground, t.selection),
          greaterThanOrEqualTo(4.5),
          reason: '$where selected',
        );
        expect(
          _contrast(t.cursor, t.background),
          greaterThanOrEqualTo(3),
          reason: '$where cursor',
        );
      }
    }
  });

  test('every theme has a light version of its own', () {
    for (final scheme in terminalSchemes) {
      final page = scheme.terminal(Brightness.light).background;
      expect(
        ThemeData.estimateBrightnessForColor(page),
        Brightness.light,
        reason: scheme.name,
      );
    }
  });

  group('an old setting', () {
    tearDown(() => appTheme.value = AppTheme.defaults);

    test('a theme picked stays picked, for terminals alone', () async {
      SharedPreferences.setMockInitialValues({
        'sshbox.theme.scheme': 'dracula',
      });
      await appTheme.load();
      expect(appTheme.value.scheme.id, 'dracula');
    });

    test('the Spaces design language, gone, follows the profile', () async {
      SharedPreferences.setMockInitialValues({'sshbox.theme.scheme': 'spaces'});
      await appTheme.load();
      expect(appTheme.value.scheme, same(followProfile));
    });
  });

  testWidgets('a terminal repaints as the profile\'s colour or the theme '
      'changes, and the app\'s colours do not', (tester) async {
    SharedPreferences.setMockInitialValues({});
    profileStore.reset();
    addTearDown(() {
      profileStore.reset();
      appTheme.value = AppTheme.defaults;
    });
    late TerminalTheme drawn;
    var builds = 0;
    final probe = Builder(
      builder: (context) {
        builds++;
        drawn = terminalThemeOf(context);
        return const SizedBox();
      },
    );
    // Its own element never rebuilds: only the dependency brings it back.
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(termulPaletteOf(null, Brightness.light)),
        home: TerminalColoursScope(child: probe),
      ),
    );
    final blue = drawn.background;

    await profileStore.setLook(
      profileStore.activeId,
      const ProfileLook(preset: ProfileColour.orange),
    );
    await tester.pump();
    expect(drawn.background, isNot(blue));
    expect(
      drawn,
      same(
        followProfile.terminal(
          Brightness.light,
          Color(ProfileColour.orange.argb),
        ),
      ),
    );

    final dracula = terminalSchemes.firstWhere((s) => s.id == 'dracula');
    await appTheme.choose(scheme: dracula);
    await tester.pump();
    expect(drawn, same(dracula.light));
    expect(builds, 3);
  });

  testWidgets('the app wears Wren\'s look whatever theme was picked, and tells '
      'its terminals', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sshbox.hosts.v1': '[]',
      'sshbox.telemetry.notice': true,
      'sshbox.theme.scheme': 'dracula',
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
    addTearDown(() => appTheme.value = AppTheme.defaults);
    await appTheme.load();

    await tester.pumpWidget(SshboxApp());
    await tester.pump(const Duration(seconds: 1));

    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.theme!.scaffoldBackgroundColor, spacesLight.bg);
    expect(app.darkTheme!.scaffoldBackgroundColor, spacesDark.bg);
    expect(find.byType(TerminalColoursScope), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  });
}
