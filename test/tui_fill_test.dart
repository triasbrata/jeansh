import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/models/profile_look.dart';
import 'package:sshbox/src/ui/termul/tui_fill.dart';
import 'package:sshbox/src/ui/termul/tui_look.dart';
import 'package:sshbox/src/ui/termul/tui_on_colour.dart';
import 'package:sshbox/src/ui/tui.dart';

/// What [paint] asks of a canvas: each call's name, and the paints it draws.
(List<Symbol>, List<Paint>) _asked(void Function(Canvas canvas) paint) {
  final canvas = TestRecordingCanvas();
  paint(canvas);
  return (
    [for (final call in canvas.invocations) call.invocation.memberName],
    [
      for (final call in canvas.invocations)
        ...call.invocation.positionalArguments.whereType<Paint>(),
    ],
  );
}

/// Straight into the window: any shape with a shader, or a paint with a
/// filter, is first drawn into pictures the size of the box (#1293).
void _expectOneDrawPaint(List<Symbol> calls, List<Paint> paints) {
  expect(calls, [#save, #clipRect, #drawPaint, #restore]);
  final paint = paints.single;
  expect(paint.colorFilter, isNull);
  expect(paint.imageFilter, isNull);
  expect(paint.maskFilter, isNull);
}

const _grey = Color(0xFF646464);
const _white = Color(0xFFFFFFFF);

/// How far the strongest speck stands from the grey under it, in 255ths.
Future<int> _strongest(
  WidgetTester tester,
  double opacity, [
  Color ink = _white,
]) async {
  final strongest = await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..drawColor(_grey, BlendMode.src);
    TuiGrainPainter(
      ink: ink,
      opacity: opacity,
      pixelRatio: 1,
    ).paint(canvas, const Size.square(128));
    final image = await recorder.endRecording().toImage(128, 128);
    final bytes = (await image.toByteData())!;
    image.dispose();
    var most = 0;
    for (var i = 0; i < bytes.lengthInBytes; i += 4) {
      final off = (bytes.getUint8(i) - 0x64).abs();
      if (off > most) most = off;
    }
    return most;
  });
  return strongest!;
}

/// The fade keyed [key] is painted by the one fill.
void _expectFill(WidgetTester tester, String key) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(DecoratedBox),
    ),
  );
  expect(box.decoration, isA<TuiFillDecoration>(), reason: key);
}

final _app = jeanshTheme(termulPaletteOf(null, Brightness.dark));

void main() {
  testWidgets('a dialog\'s scroll fades are filled by the one fill', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: _app,
        home: const Center(
          child: SizedBox(
            width: 300,
            height: 100,
            child: TuiDialogScroll(child: SizedBox(height: 400)),
          ),
        ),
      ),
    );
    await tester.pump();
    _expectFill(tester, 'dialog-more-below');
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -99));
    await tester.pump();
    await tester.pump();
    _expectFill(tester, 'dialog-more-above');
  });

  testWidgets('a pick card\'s scroll fades are filled by the one fill', (
    tester,
  ) async {
    final box = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: _app,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(key: box, width: 300, height: 40),
          ),
        ),
      ),
    );
    showTuiPickCard<int>(
      box.currentContext!,
      anchor: box.currentContext!,
      title: 'HISTORY',
      rows: [
        for (var i = 0; i < 40; i++)
          (key: ValueKey(i), value: i, text: 'row $i', accent: false),
      ],
    );
    await tester.pumpAndSettle();
    _expectFill(tester, 'pick-card-fade-bottom');
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -99));
    await tester.pumpAndSettle();
    _expectFill(tester, 'pick-card-fade-top');
  });

  test('the grain is one drawPaint, with no filter', () {
    const grain = TuiGrainPainter(ink: _white, opacity: .08, pixelRatio: 2);
    final (calls, paints) = _asked(
      (canvas) => grain.paint(canvas, const Size(1680, 960)),
    );
    _expectOneDrawPaint(calls, paints);
  });

  test('a gradient box is one drawPaint', () {
    const fill = TuiFillDecoration(
      gradient: LinearGradient(colors: [_white, _grey]),
    );
    final (calls, paints) = _asked(
      (canvas) => fill.createBoxPainter().paint(
        canvas,
        const Offset(10, 20),
        const ImageConfiguration(size: Size(300, 200)),
      ),
    );
    _expectOneDrawPaint(calls, paints);
    expect(paints.single.shader, isNotNull);
  });

  test('a box of no colour draws nothing', () {
    final (calls, _) = _asked(
      (canvas) => const TuiFillDecoration().createBoxPainter().paint(
        canvas,
        Offset.zero,
        const ImageConfiguration(size: Size(300, 200)),
      ),
    );
    expect(calls, isEmpty);
  });

  // The strongest speck is the ink at the dial's strength, once: (255 − 100)
  // × the strength. Laid twice, as a colour filter did on the desktops, the
  // top of the dial would be 1.
  testWidgets('the grain is as strong as the dial says, in even steps', (
    tester,
  ) async {
    for (final (opacity, off) in [
      (0.0, 0),
      (.02, 3),
      (.04, 6),
      (.06, 9),
      (.08, 12),
    ]) {
      expect(
        await _strongest(tester, opacity),
        closeTo(off, 1),
        reason: 'at $opacity',
      );
    }
    // The dark ink darkens by as much: (100 − 22) × .08.
    expect(
      await _strongest(tester, .08, const Color(0xFF16161D)),
      closeTo(6, 1),
    );
  });

  // As a sidebar halfway in would stand: partly out of the window.
  testWidgets('a look halfway out over the window\'s edge still shows the '
      'piece of the window\'s look under it', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1600, 1200);
    addTearDown(tester.view.reset);
    const window = Size(800, 600);
    final look = lookPaint(
      const ProfileLook(strength: 1, grain: 1).add().add(),
      Brightness.dark,
    );

    Future<ByteData> draw({required bool over}) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            fit: StackFit.expand,
            children: [
              TuiLookSurface(look: look, child: const SizedBox.expand()),
              if (over)
                Positioned(
                  left: -128,
                  top: 8,
                  bottom: 8,
                  width: 256,
                  child: TuiLookSurface(
                    look: look,
                    float: TuiFloat.card,
                    window: const Offset(128, -8) & window,
                    child: const SizedBox.expand(),
                  ),
                ),
            ],
          ),
        ),
      );
      final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
      return (await tester.runAsync(() async {
        final image = await layer.toImage(
          Offset.zero & tester.view.physicalSize,
        );
        final bytes = (await image.toByteData())!;
        image.dispose();
        return bytes;
      }))!;
    }

    final under = await draw(over: false);
    final over = await draw(over: true);
    // Inside the card, clear of its hairline and its corners.
    for (var y = 40; y < 1160; y += 37) {
      for (var x = 4; x < 250; x += 17) {
        final byte = (y * 1600 + x) * 4;
        for (var channel = 0; channel < 3; channel++) {
          expect(
            over.getUint8(byte + channel),
            closeTo(under.getUint8(byte + channel), 2),
            reason: 'at $x, $y',
          );
        }
      }
    }
  });

  testWidgets('an ink has one tile, kept', (tester) async {
    expect(
      TuiGrainPainter.tileOf(_white),
      same(TuiGrainPainter.tileOf(const Color(0xFFFFFFFF))),
    );
    expect(
      TuiGrainPainter.tileOf(const Color(0xFF16161D)),
      isNot(same(TuiGrainPainter.tileOf(_white))),
    );
  });
}
