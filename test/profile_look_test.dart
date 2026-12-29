import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/ui/termul/tui_look.dart';
import 'package:sshbox/src/ui/tui.dart' show tuiContrast;

/// What each small dot is to the main one: its angle from it, round the
/// field's centre, and how much further out.
List<(double, double)> _harmony(ProfileLook look) {
  const centre = Offset(.5, .5);
  final main = look.dots.first - centre;
  return [
    for (final dot in look.dots.skip(1))
      (
        ((dot - centre).direction - main.direction) % (2 * math.pi),
        (dot - centre).distance - main.distance,
      ),
  ];
}

void _expectHarmony(ProfileLook look, ProfileLook like) {
  final a = _harmony(look), b = _harmony(like);
  expect(a, hasLength(b.length));
  for (var i = 0; i < a.length; i++) {
    expect(a[i].$1, closeTo(b[i].$1, 1e-9), reason: 'angle of dot ${i + 1}');
    expect(a[i].$2, closeTo(b[i].$2, 1e-9), reason: 'radius of dot ${i + 1}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(profileStore.reset);

  group('a profile saved before looks', () {
    test('keeps its colour, as one dot', () async {
      for (final colour in ProfileColour.values) {
        SharedPreferences.setMockInitialValues({
          ProfileStore.storageKey: jsonEncode({
            'active': 'w',
            'profiles': [
              {'id': 'w', 'name': 'Work', 'colour': colour.name},
            ],
          }),
        });
        await profileStore.load();
        final profile = profileStore.active;
        expect(profile.name, 'Work');
        expect(profile.colour, colour, reason: colour.name);
        expect(profile.look.dots, hasLength(1));
        expect((profile.look.strength, profile.look.grain), (.5, .5));
      }
    });

    test('a colour or a look nobody can read costs no profile', () async {
      SharedPreferences.setMockInitialValues({
        ProfileStore.storageKey: jsonEncode({
          'active': 'w',
          'profiles': [
            {
              'id': 'w',
              'name': 'Work',
              'colour': 'mauve',
              'look': {
                'dots': [
                  'x',
                  [1],
                  null,
                ],
                'strength': 'full',
                'grain': 7,
              },
            },
          ],
        }),
      });
      await profileStore.load();
      final profile = profileStore.active;
      expect(profile.name, 'Work');
      expect(profile.colour, ProfileColour.blue);
      expect(profile.look.dots, hasLength(1));
      expect((profile.look.strength, profile.look.grain), (.5, 1));
    });
  });

  test('a look is kept, and a drag writes only when it ends', () async {
    final work = await profileStore.create('Work', ProfileColour.green);
    final prefs = await SharedPreferences.getInstance();
    final before = prefs.getString(ProfileStore.storageKey);
    final look = work.look
        .add()
        .add()
        .move(0, const Offset(.3, .25))
        .copyWith(strength: .9, grain: 0);

    var told = 0;
    void count() => told++;
    profileStore.live.addListener(count);
    addTearDown(() => profileStore.live.removeListener(count));
    await profileStore.setLook(work.id, look, save: false);
    expect(told, 1);
    expect(profileStore.active.colour, look.main);
    expect(prefs.getString(ProfileStore.storageKey), before);

    await profileStore.setLook(work.id, look);
    await profileStore.load();
    final read = profileStore.active.look;
    expect(read.dots, look.dots);
    expect(read.preset, ProfileColour.green);
    expect(read.main, look.main);
    expect((read.strength, read.grain), (.9, 0));

    // A colour from the profile menu is one dot again.
    await profileStore.setColour(work.id, ProfileColour.pink);
    final picked = profileStore.active.look;
    expect(picked.dots, hasLength(1));
    expect(picked.main, ProfileColour.pink);
    expect((picked.strength, picked.grain), (.9, 0));
  });

  group('the dots', () {
    const look = ProfileLook(preset: ProfileColour.cobalt);

    test('are one to three', () {
      expect(look.remove().dots, hasLength(1));
      final three = look.add().add();
      expect(three.dots, hasLength(3));
      expect(three.add().dots, hasLength(3));
      expect(three.colours.toSet(), hasLength(3));
      expect(three.remove().dots, three.dots.take(2));
    });

    test('the preset colour lasts until the main dot leaves its place', () {
      expect(look.main, ProfileColour.cobalt);
      expect(look.add().main, ProfileColour.cobalt);
      final moved = look.move(0, const Offset(.2, .5));
      expect(moved.main, isNot(ProfileColour.cobalt));
      expect(moved.preset, ProfileColour.cobalt);
      expect(Color(moved.main.argb), fieldColour(const Offset(.2, .5)));
    });

    test('stay in harmony whichever one moves', () {
      final three = look.add().add();
      var moved = three;
      for (final to in const [
        Offset(.5, .2),
        Offset(.75, .6),
        Offset(.3, .75),
        Offset(.2, .4),
      ]) {
        moved = moved.move(0, to);
        expect(moved.dots.first, to);
        _expectHarmony(moved, three);
      }
      // A small one takes the main one and the other with it the same way.
      for (final index in const [1, 2]) {
        for (final to in const [Offset(.5, .2), Offset(.3, .7)]) {
          final turned = three.move(index, to);
          expect(turned.dots[index], to);
          _expectHarmony(turned, three);
          expect(turned.main, isNot(three.main));
        }
      }
      // Picking a preset moves the main one the same way.
      final picked = three.pick(ProfileColour.coral);
      expect(picked.main, ProfileColour.coral);
      expect(_harmony(picked)[0].$1, closeTo(_harmony(three)[0].$1, 1e-9));
    });

    test('never leave the field', () {
      final three = look.add().add();
      for (final to in const [Offset(-2, -2), Offset(3, 3), Offset(.5, .5)]) {
        for (final dot in three.move(0, to).dots) {
          expect(dot.dx, inInclusiveRange(0, 1));
          expect(dot.dy, inInclusiveRange(0, 1));
        }
      }
    });
  });

  group('the ink reads', () {
    /// Every place of the field, 0 to 1 in twentieths.
    final field = [
      for (var x = 0; x <= 20; x++)
        for (var y = 0; y <= 20; y++) Offset(x / 20, y / 20),
    ];

    void check(ProfileLook look, Brightness brightness) {
      final paint = lookPaint(look, brightness);
      final stops = paint.gradient.colors;
      // Of the two inks, the one that reads better on the main colour.
      final other = paint.ink == const Color(0xFFFFFFFF)
          ? const Color(0xFF16161D)
          : const Color(0xFFFFFFFF);
      expect(
        tuiContrast(paint.ink, stops.first),
        greaterThanOrEqualTo(tuiContrast(other, stops.first)),
      );
      var worst = double.infinity;
      for (var i = 1; i < stops.length; i++) {
        for (var t = 0; t <= 16; t++) {
          final stop = Color.lerp(stops[i - 1], stops[i], t / 16)!;
          // A grain speck of the ink's own shade is the worst under a word.
          for (final ground in [
            stop,
            Color.lerp(stop, paint.ink, paint.grain)!,
          ]) {
            final second = tuiContrast(paint.secondary, ground, over: ground);
            worst = math.min(worst, second);
            expect(
              tuiContrast(paint.ink, ground),
              greaterThanOrEqualTo(second),
            );
          }
        }
      }
      expect(
        worst,
        greaterThanOrEqualTo(4.5),
        reason: '${look.dots} ${look.strength} ${look.grain} $brightness',
      );
    }

    test('over the whole colour field, one colour or three', () {
      for (final brightness in Brightness.values) {
        for (final strength in [0.0, .5, 1.0]) {
          for (final at in field) {
            final one = ProfileLook(strength: strength, grain: 1).move(0, at);
            check(one, brightness);
            check(one.add().add(), brightness);
          }
        }
      }
    });

    test('white on a dark colour and dark on a bright one', () {
      Color ink(Offset at, Brightness brightness) =>
          lookPaint(const ProfileLook(strength: 1).move(0, at), brightness).ink;
      // Full blue below the centre's left, bright cyan to the left.
      final blue = fieldDot(const Color(0xFF0000FF));
      final cyan = fieldDot(const Color(0xFF00FFFF));
      expect(ink(blue, Brightness.dark), const Color(0xFFFFFFFF));
      expect(ink(cyan, Brightness.dark).computeLuminance(), lessThan(.1));
      final paint = lookPaint(const ProfileLook(), Brightness.light);
      expect(paint.ink.computeLuminance(), lessThan(.1));
      expect(paint.gradient.colors, hasLength(2));
    });

    test('grain is none at the dial\'s 0', () {
      expect(lookPaint(const ProfileLook(grain: 0), Brightness.dark).grain, 0);
      expect(
        lookPaint(const ProfileLook(grain: 1), Brightness.dark).grain,
        .08,
      );
    });
  });
}
