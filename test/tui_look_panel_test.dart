import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/models/profile_look.dart';
import 'package:sshbox/src/ui/termul/tui_look_panel.dart';
import 'package:sshbox/src/ui/termul/tui_swatch.dart';
import 'package:sshbox/src/ui/termul/tui_tooltip.dart';

/// What the panel was told: the look it shows, what a drag showed on the way
/// and what was chosen.
class _Rig {
  _Rig(this.look);

  ProfileLook look;
  final live = <ProfileLook>[];
  final done = <ProfileLook>[];
}

Future<_Rig> _open(
  WidgetTester tester, [
  ProfileLook look = const ProfileLook(preset: ProfileColour.cobalt),
  bool plain = false,
]) async {
  final rig = _Rig(look);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: Column(
            children: [
              SizedBox(
                width: TuiLookPanel.width,
                child: StatefulBuilder(
                  builder: (context, setState) => TuiLookPanel(
                    texture: !plain,
                    oneColour: plain,
                    look: rig.look,
                    onChanged: (look) => setState(() {
                      rig.live.add(look);
                      rig.look = look;
                    }),
                    onChangeEnd: (look) => setState(() {
                      rig.done.add(look);
                      rig.look = look;
                    }),
                  ),
                ),
              ),
              const SizedBox(height: 2000),
            ],
          ),
        ),
      ),
    ),
  );
  return rig;
}

Finder _named(String label) => find.bySemanticsLabel(label);

Future<void> _click(WidgetTester tester, Offset at) async {
  await tester.tapAt(at, kind: PointerDeviceKind.mouse);
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

/// A side of the colour field.
double _side(WidgetTester tester) =>
    tester.getSize(find.byType(TuiColourField)).width;

String _value(WidgetTester tester, String label) =>
    tester.getSemantics(_named(label)).value;

void main() {
  group('the colour field', () {
    testWidgets('a mouse drags the main dot, the others with it, and only its '
        'end is chosen', (tester) async {
      final rig = await _open(
        tester,
        const ProfileLook(preset: ProfileColour.cobalt).add().add(),
      );
      final start = rig.look;
      final side = _side(tester);
      final drag = await tester.startGesture(
        tester.getCenter(_named('Main colour')),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(Offset(side * .2, 0));
      await tester.pump();
      await drag.moveBy(Offset(0, side * .1));
      await tester.pump();
      expect(rig.live, hasLength(2));
      expect(rig.done, isEmpty);
      await drag.up();
      await tester.pump();

      expect(rig.done.single, same(rig.live.last));
      final to = start.dots.first + const Offset(.2, .1);
      final chosen = rig.done.single;
      expect((chosen.dots.first - to).distance, lessThan(1e-6));
      expect(chosen.dots, hasLength(3));
      expect(chosen.dots, isNot(start.dots));
      final moved = start.move(0, chosen.dots.first);
      expect((chosen.dots[1] - moved.dots[1]).distance, lessThan(1e-9));
      expect((chosen.dots[2] - moved.dots[2]).distance, lessThan(1e-9));
    });

    testWidgets('a finger drags a small dot round, the main one and the '
        'page staying put', (tester) async {
      final rig = await _open(
        tester,
        const ProfileLook(preset: ProfileColour.cobalt).add(),
      );
      final start = rig.look;
      final top = tester.getTopLeft(find.byType(TuiColourField));
      await tester.timedDrag(
        _named('Second colour'),
        Offset(0, _side(tester) * .3),
        const Duration(milliseconds: 300),
      );
      await tester.pump();
      expect(tester.getTopLeft(find.byType(TuiColourField)), top);
      expect(rig.done, hasLength(1));
      expect(rig.look.dots.first, start.dots.first);
      final moved = start.move(1, start.dots[1] + const Offset(0, .3));
      expect((moved.dots[1] - start.dots[1]).distance, greaterThan(.1));
      expect((rig.look.dots[1] - moved.dots[1]).distance, lessThan(1e-6));
    });

    testWidgets('a click chooses nothing, then the arrows move the dot', (
      tester,
    ) async {
      final rig = await _open(tester);
      final start = rig.look.dots.first;
      await _click(tester, tester.getCenter(_named('Main colour')));
      expect(rig.done, isEmpty);
      await _key(tester, LogicalKeyboardKey.arrowRight);
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(rig.done, hasLength(2));
      expect(
        (rig.look.dots.first - (start + const Offset(.02, .02))).distance,
        lessThan(1e-9),
      );
      expect(rig.look.main, isNot(ProfileColour.cobalt));
    });

    testWidgets('− and + by mouse and by keyboard, off at one and at three', (
      tester,
    ) async {
      final rig = await _open(tester);
      final less = find.widgetWithIcon(TuiIconButton, Icons.remove);
      final more = find.widgetWithIcon(TuiIconButton, Icons.add);
      expect(tester.widget<TuiIconButton>(less).onPressed, isNull);

      await tester.tap(more, kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(rig.look.dots, hasLength(2));
      Focus.of(
        tester.element(find.descendant(of: more, matching: find.byType(Icon))),
      ).requestFocus();
      await tester.pump();
      await _key(tester, LogicalKeyboardKey.enter);
      expect(rig.look.dots, hasLength(3));
      expect(tester.widget<TuiIconButton>(more).onPressed, isNull);
      expect(_named('Third colour'), findsOneWidget);

      await tester.tap(less, kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(rig.look.dots, hasLength(2));
    });

    testWidgets('a screen reader hears each dot and turns its hue', (
      tester,
    ) async {
      final rig = await _open(tester);
      expect(_value(tester, 'Main colour'), 'Hue 224, saturation 91%');
      tester.semantics.increase(find.semantics.byLabel('Main colour'));
      await tester.pump();
      expect(rig.done, hasLength(1));
      expect(_value(tester, 'Main colour'), startsWith('Hue 23'));
    });
  });

  group('the preset row', () {
    testWidgets('a mouse picks a preset, and the arrows page to the rest', (
      tester,
    ) async {
      final rig = await _open(tester);
      expect(find.byType(TuiSwatch), findsNWidgets(9));
      await tester.tap(_named('Coral'), kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(rig.done.single.main, ProfileColour.coral);

      await tester.tap(_named('More colours'), kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(rig.done, hasLength(1));
      expect(_named('Coral'), findsNothing);
      await tester.tap(_named('Teal'), kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(rig.look.main, ProfileColour.teal);
      await tester.tap(
        _named('Previous colours'),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(_named('Coral'), findsOneWidget);
    });

    testWidgets('the arrow keys pick the next one, on to its page', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        const ProfileLook(preset: ProfileColour.violet),
      );
      await tester.tap(_named('Violet'), kind: PointerDeviceKind.mouse);
      await tester.pump();
      await _key(tester, LogicalKeyboardKey.arrowRight);
      expect(rig.look.preset, ProfileColour.rose);
      await _key(tester, LogicalKeyboardKey.arrowRight);
      expect(rig.look.preset, ProfileColour.purple);
      expect(_named('Teal'), findsOneWidget);
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      expect(rig.look.preset, ProfileColour.rose);
      expect(_value(tester, 'Colour presets'), 'Rose');
    });

    testWidgets('after a drag the ringed preset shows the main colour', (
      tester,
    ) async {
      final rig = await _open(tester);
      await _click(tester, tester.getCenter(_named('Main colour')));
      await _key(tester, LogicalKeyboardKey.arrowRight);
      final ringed = tester.widget<TuiSwatch>(
        find.byWidgetPredicate((w) => w is TuiSwatch && w.selected),
      );
      expect(ringed.label, 'Cobalt');
      expect(ringed.color, Color(rig.look.main.argb));
      expect(ringed.color, isNot(Color(ProfileColour.cobalt.argb)));
    });
  });

  group('the strength slider', () {
    testWidgets('a mouse clicks and drags it', (tester) async {
      final rig = await _open(tester);
      final box = tester.getRect(find.byType(TuiWaveSlider));
      await _click(tester, Offset(box.right - 1, box.center.dy));
      expect(rig.done.single.strength, 1);

      final drag = await tester.startGesture(
        box.center,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(const Offset(-30, 0));
      await drag.moveTo(Offset(box.left, box.center.dy));
      await tester.pump();
      expect(rig.done, hasLength(1));
      expect(rig.look.strength, 0);
      await drag.up();
      await tester.pump();
      expect(rig.done, hasLength(2));
      expect(rig.done.last.strength, 0);
    });

    testWidgets('the arrows step it, and a screen reader reads it', (
      tester,
    ) async {
      final rig = await _open(tester);
      final box = tester.getRect(find.byType(TuiWaveSlider));
      await _click(tester, box.center);
      await _key(tester, LogicalKeyboardKey.arrowRight);
      await _key(tester, LogicalKeyboardKey.arrowUp);
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      expect(rig.look.strength, closeTo(.55, 1e-9));
      expect(_value(tester, 'Colour strength'), '55%');
      tester.semantics.decrease(find.semantics.byLabel('Colour strength'));
      await tester.pump();
      expect(_value(tester, 'Colour strength'), '50%');
    });
  });

  group('the grain dial', () {
    testWidgets('a mouse turns it, and it stops at the top', (tester) async {
      final rig = await _open(tester);
      final centre = tester.getCenter(find.byType(TuiGrainDial));
      final drag = await tester.startGesture(
        centre + const Offset(20, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(rig.look.grain, closeTo(.25, 1e-9));
      await drag.moveTo(centre + const Offset(0, 20));
      await drag.moveTo(centre + const Offset(-20, 0));
      await tester.pump();
      expect(rig.look.grain, closeTo(.75, 1e-9));
      expect(rig.done, isEmpty);
      // Past the top: full, not none.
      await drag.moveTo(centre + const Offset(-2, -20));
      await drag.moveTo(centre + const Offset(20, -2));
      await tester.pump();
      expect(rig.look.grain, 1);
      await drag.up();
      await tester.pump();
      expect(rig.done.single.grain, 1);
    });

    testWidgets('the arrows step it, and a screen reader reads it', (
      tester,
    ) async {
      final rig = await _open(tester, const ProfileLook(grain: 0));
      await _click(
        tester,
        tester.getCenter(find.byType(TuiGrainDial)) + const Offset(0, -20),
      );
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      expect(rig.look.grain, 0);
      await _key(tester, LogicalKeyboardKey.arrowRight);
      await _key(tester, LogicalKeyboardKey.arrowUp);
      expect(rig.look.grain, closeTo(.1, 1e-9));
      expect(_value(tester, 'Grain'), '10%');
      tester.semantics.increase(find.semantics.byLabel('Grain'));
      await tester.pump();
      expect(_value(tester, 'Grain'), '15%');
    });
  });

  group('for one colour without texture', () {
    testWidgets('there is one dot, the presets and the strength, and the full '
        'panel has the rest', (tester) async {
      final three = const ProfileLook(preset: ProfileColour.cobalt).add().add();
      await _open(tester, three);
      expect(find.byType(TuiGrainDial), findsOneWidget);
      expect(find.byType(TuiIconButton), findsNWidgets(4));
      expect(_named('Third colour'), findsOneWidget);
      final full = tester.getSize(find.byType(TuiWaveSlider)).width;

      await tester.pumpWidget(const SizedBox());
      await _open(tester, three, true);
      expect(find.byType(TuiGrainDial), findsNothing);
      expect(_named('Add a colour'), findsNothing);
      expect(_named('Remove a colour'), findsNothing);
      expect(_named('Main colour'), findsOneWidget);
      expect(_named('Second colour'), findsNothing);
      expect(_named('Third colour'), findsNothing);
      expect(find.byType(TuiSwatch), findsNWidgets(9));
      expect(
        tester.getSize(find.byType(TuiWaveSlider)).width,
        greaterThan(full),
      );
    });

    testWidgets('a preset and the strength are still picked', (tester) async {
      final rig = await _open(
        tester,
        const ProfileLook(preset: ProfileColour.cobalt, grain: 0),
        true,
      );
      await tester.tap(_named('Coral'), kind: PointerDeviceKind.mouse);
      await tester.pump();
      final box = tester.getRect(find.byType(TuiWaveSlider));
      await _click(tester, Offset(box.right - 1, box.center.dy));
      expect(rig.look.main, ProfileColour.coral);
      expect(rig.look.strength, 1);
      expect(rig.look.dots, hasLength(1));
      expect(rig.look.grain, 0);
    });
  });

  testWidgets('Tab reaches the dot, the presets, the strength and the grain', (
    tester,
  ) async {
    final rig = await _open(tester);
    final reached = <String>{};
    for (var i = 0; i < 24; i++) {
      await _key(tester, LogicalKeyboardKey.tab);
      final before = rig.look;
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      final after = rig.look;
      if (after.preset != before.preset) {
        reached.add('preset');
      } else if (after.dots.first != before.dots.first) {
        reached.add('dot');
      }
      if (after.strength != before.strength) reached.add('strength');
      if (after.grain != before.grain) reached.add('grain');
    }
    expect(reached, {'dot', 'preset', 'strength', 'grain'});
  });
}
