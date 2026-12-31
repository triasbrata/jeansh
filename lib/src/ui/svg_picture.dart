import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:vector_graphics/vector_graphics.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as svg;

import 'file_editor_page.dart' show pictureMaxPixels, pictureSize;

/// A picture past a cap, in words to show.
class PictureRefused implements Exception {
  const PictureRefused(this.message);

  final String message;
}

/// What an SVG file compiles to: the drawing and the size the file gives it.
typedef SvgDrawing = ({Uint8List drawing, Size size});

/// An SVG file as a picture, so that every viewer of pictures draws it: it is
/// compiled off the UI isolate by the Flutter team's vector_graphics, which
/// reads shapes and text alone — no script, no style sheet, and no address
/// outside the file — and painted into pixels here.
class SvgImage extends ImageProvider<SvgImage> {
  SvgImage(this.bytes);

  final Uint8List bytes;

  /// The longest side it is painted at, whatever size the file says it is.
  static const _side = 2048;

  /// Throws [PictureRefused] past a cap, and whatever the compiler threw for
  /// a file that is no SVG.
  late final Future<SvgDrawing> compiled = _compileChecked();

  Future<SvgDrawing> _compileChecked() async {
    final made = await compute(_compile, bytes);
    // A small file can hold a picture, or a pattern's tile, of any size, and
    // drawing it decodes or paints all of it: they are held to the same cap,
    // together, before anything is drawn.
    var pixels = made.tiles;
    for (final data in made.images) {
      final size = await pictureSize(MemoryImage(data));
      pixels += size.width * size.height;
    }
    if (pixels > pictureMaxPixels) {
      throw const PictureRefused(
        'This picture is too large to show: what it holds is more than '
        '${pictureMaxPixels ~/ 1000000} million pixels.',
      );
    }
    return (drawing: made.drawing, size: made.size);
  }

  @override
  Future<SvgImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(SvgImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_paint());

  Future<ImageInfo> _paint() async {
    final made = await compiled;
    final drawn = await vg.loadPicture(_Compiled(made.drawing), null);
    final scale = _side / math.max(drawn.size.width, drawn.size.height);
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..scale(scale)
      ..drawPicture(drawn.picture);
    final picture = recorder.endRecording();
    try {
      return ImageInfo(
        image: await picture.toImage(
          math.max(1, (drawn.size.width * scale).round()),
          math.max(1, (drawn.size.height * scale).round()),
        ),
      );
    } finally {
      picture.dispose();
      drawn.picture.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SvgImage && identical(other.bytes, bytes);

  @override
  int get hashCode => identityHashCode(bytes);
}

({Uint8List drawing, Size size, List<Uint8List> images, double tiles}) _compile(
  Uint8List bytes,
) {
  final xml = utf8.decode(bytes, allowMalformed: true);
  final found = svg.parseWithoutOptimizers(xml);
  final size = Size(found.width, found.height);
  if (!size.isFinite || size.isEmpty) {
    throw const FormatException('An SVG with no size');
  }
  return (
    drawing: svg.encodeSvg(
      xml: xml,
      debugName: 'svg',
      enableClippingOptimizer: false,
      enableMaskingOptimizer: false,
      enableOverdrawOptimizer: false,
    ),
    size: size,
    images: [for (final image in found.images) image.data],
    tiles: found.patternData.fold(
      0.0,
      (sum, tile) => sum + tile.width.abs() * tile.height.abs(),
    ),
  );
}

class _Compiled extends BytesLoader {
  const _Compiled(this.bytes);

  final Uint8List bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) =>
      SynchronousFuture(ByteData.sublistView(bytes));
}
