// Font ligatures in the vendored xterm2: third_party/xterm2/JEANSH.md.
//
// The paint benchmark is skipped unless asked for:
//   LIG_BENCH=1 flutter test test/xterm_ligatures_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm2/src/ui/painter.dart';
import 'package:xterm2/xterm.dart';

Future<void> _load(String family, String path) async {
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())));
  await loader.load();
}

/// A font with ligatures that keeps to its grid, and one with no grid at all.
Future<void> _fonts() async {
  await _load(
    'JetBrains Mono',
    'assets/fonts/jetbrains-mono/JetBrainsMono-Regular.ttf',
  );
  final sdk = Platform.environment['FLUTTER_ROOT']!;
  await _load(
    'Proportional',
    '$sdk/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
  );
}

TerminalPainter _painter({
  required bool ligatures,
  String family = 'JetBrains Mono',
}) => TerminalPainter(
  theme: TerminalThemes.defaultTheme,
  textStyle: TerminalStyle(fontSize: 14, fontFamily: family),
  textScaler: TextScaler.noScaling,
)..ligatures = ligatures;

BufferLine _line(String text, {int columns = 40}) {
  final terminal = Terminal()..resize(columns, 4);
  terminal.write(text);
  return terminal.buffer.lines[0];
}

/// The pixels [draw] leaves.
Future<List<int>> _pixels(void Function(Canvas canvas) draw) async {
  final recorder = ui.PictureRecorder();
  draw(Canvas(recorder));
  final image = await recorder.endRecording().toImage(400, 24);
  final bytes = (await image.toByteData())!.buffer.asUint8List();
  image.dispose();
  return bytes;
}

/// The line as it was painted before there were ligatures: cell by cell.
void _cellByCell(TerminalPainter painter, Canvas canvas, BufferLine line) {
  final cell = CellData.empty();
  for (var i = 0; i < line.length; i++) {
    line.getCellData(i, cell);
    if (cell.content & CellContent.codepointMask == 0) continue;
    painter.paintCellForeground(
      canvas,
      Offset(i * painter.cellSize.width, 0),
      cell,
    );
  }
}

const _code =
    'if (a != b && c >= d) x->y => z |> w; // ---- '
    '\x1b[31m<=\x1b[0m::';

void main() {
  testWidgets('off, a line is painted to the byte as it was cell by cell', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await _fonts();
      final line = _line(_code, columns: 60);
      final off = _painter(ligatures: false);
      final before = _painter(ligatures: false);
      expect(
        await _pixels((c) => off.paintLineForegrounds(c, Offset.zero, line)),
        await _pixels((c) => _cellByCell(before, c, line)),
      );
      expect(off.paragraphCacheLength, before.paragraphCacheLength);
    });
  });

  testWidgets('on, a run of punctuation is one glyph, broken where asked', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await _fonts();
      final line = _line('a->b');
      Future<List<int>> paint(bool ligatures, [Set<int> breaks = const {}]) =>
          _pixels(
            (c) => _painter(ligatures: ligatures).paintLineForegrounds(
              c,
              Offset.zero,
              line,
              ligatureBreaks: breaks,
            ),
          );
      final off = await paint(false);
      expect(await paint(true), isNot(off));
      // A cursor or a selection edge between the two.
      expect(await paint(true, {2}), off);

      // Two colours are two runs, so nothing to join.
      final coloured = _line('a-\x1b[31m>\x1b[0mb');
      expect(
        await _pixels(
          (c) =>
              _painter(ligatures: true)
                  .paintLineForegrounds(c, Offset.zero, coloured),
        ),
        await _pixels(
          (c) =>
              _painter(ligatures: false)
                  .paintLineForegrounds(c, Offset.zero, coloured),
        ),
      );

      // A font that does not keep to the grid is drawn a cell at a time.
      expect(
        await _pixels(
          (c) => _painter(
            ligatures: true,
            family: 'Proportional',
          ).paintLineForegrounds(c, Offset.zero, line),
        ),
        await _pixels(
          (c) => _painter(
            ligatures: false,
            family: 'Proportional',
          ).paintLineForegrounds(c, Offset.zero, line),
        ),
      );
    });
  });

  testWidgets('in the view, the cursor and a selection split a ligature', (
    tester,
  ) async {
    await tester.runAsync(_fonts);
    final boundary = GlobalKey();
    Future<List<int>> shown(
      bool ligatures, {
      required int cursor,
      bool select = false,
    }) async {
      final terminal = Terminal();
      final controller = TerminalController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundary,
            child: TerminalView(
              terminal,
              key: UniqueKey(),
              controller: controller,
              ligatures: ligatures,
              textStyle: const TerminalStyle(
                fontSize: 14,
                fontFamily: 'JetBrains Mono',
              ),
            ),
          ),
        ),
      );
      terminal.write('->   \x1b[1;${cursor + 1}H');
      if (select) {
        controller.setSelection(
          terminal.buffer.createAnchor(0, 0),
          terminal.buffer.createAnchor(1, 0),
        );
      }
      await tester.pump();
      return (await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = (await image.toByteData())!.buffer.asUint8List();
        image.dispose();
        return bytes;
      }))!;
    }

    expect(
      await shown(true, cursor: 4),
      isNot(await shown(false, cursor: 4)),
      reason: 'joined with the cursor elsewhere',
    );
    expect(
      await shown(true, cursor: 1),
      await shown(false, cursor: 1),
      reason: 'the cursor on the >',
    );
    expect(
      await shown(true, cursor: 4, select: true),
      await shown(false, cursor: 4, select: true),
      reason: 'a selection ending between the two',
    );
  });

  testWidgets('paint benchmark: a full screen, off and on', (tester) async {
    await tester.runAsync(() async {
      await _fonts();
      const columns = 120, rows = 40, frames = 300;
      final terminal = Terminal()..resize(columns, rows);
      for (var i = 0; i < rows - 1; i++) {
        terminal.write(
          '\r\n  if (a[$i] != null && b >= c) x->y => z |> w; '
          '// ------ ==> <= :: \x1b[32m"ok"\x1b[0m ...',
        );
      }
      for (final ligatures in [false, true, false, true]) {
        final painter = _painter(ligatures: ligatures);
        final record = Stopwatch(), raster = Stopwatch();
        for (var f = 0; f < frames; f++) {
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder);
          record.start();
          for (var y = 0; y < rows; y++) {
            painter.paintLineForegrounds(
              canvas,
              Offset(0, y * painter.cellSize.height),
              terminal.buffer.lines[y],
            );
          }
          final picture = recorder.endRecording();
          record.stop();
          raster.start();
          final image = await picture.toImage(1000, 800);
          raster.stop();
          image.dispose();
          picture.dispose();
        }
        // ignore: avoid_print
        print(
          'ligatures ${ligatures ? "on " : "off"}: record '
          '${(record.elapsedMicroseconds / frames / 1000).toStringAsFixed(2)}'
          ' ms, raster '
          '${(raster.elapsedMicroseconds / frames / 1000).toStringAsFixed(2)}'
          ' ms a frame, $columns x $rows',
        );
      }
    });
  }, skip: Platform.environment['LIG_BENCH'] != '1');
}
