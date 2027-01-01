import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:vector_graphics/vector_graphics.dart';

import 'file_editor_page.dart' show pictureMaxPixels, pictureSize;
import 'svg_compile.dart';

export 'svg_compile.dart' show PictureRefused;

/// What an SVG file compiles to: the drawing and the size the file gives it.
typedef SvgDrawing = ({Uint8List drawing, Size size});

/// An SVG file as a picture, so that every viewer of pictures draws it: it is
/// compiled in an isolate of its own by the Flutter team's vector_graphics,
/// which reads shapes and text alone — no script, no style sheet, and no
/// address outside the file — and painted into pixels here.
class SvgImage extends ImageProvider<SvgImage> {
  SvgImage(this.bytes);

  final Uint8List bytes;

  /// The longest side it is painted at, whatever size the file says it is.
  static const _side = 2048;

  /// How long one file may take before it is given up on.
  @visibleForTesting
  static Duration deadline = const Duration(seconds: 5);

  /// Two at a time: each may take much memory before it is stopped.
  static final _turns = Turns(2);

  Future<SvgDrawing>? _compiled;
  Completer<void>? _cancel;

  /// Throws [PictureRefused] past a cap, and a [FormatException] for a file
  /// that is no SVG.
  Future<SvgDrawing> get compiled => _compiled ??= _compileChecked();

  /// Stops a compile still waiting or going, so that a picture no longer on
  /// screen costs nothing. Asked again, it starts again.
  void cancel() {
    final cancel = _cancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  Future<SvgDrawing> _compileChecked() async {
    if (isLfsPointer(bytes)) throw lfsPointer;
    final cancel = _cancel = Completer<void>();
    final CompiledSvg made;
    try {
      made = await _aside(cancel.future);
    } catch (_) {
      if (cancel.isCompleted) _compiled = null;
      rethrow;
    }
    // A small file can hold a picture, or a pattern's tile, of any size, and
    // drawing it decodes or paints all of it: they are held to the same cap,
    // together, before anything is drawn.
    var pixels = made.tiles;
    for (final data in made.images) {
      final size = await pictureSize(MemoryImage(data));
      pixels += size.width * size.height;
    }
    if (!(pixels <= pictureMaxPixels)) {
      throw const PictureRefused(
        'This picture is too large to show: what it holds is more than '
        '${pictureMaxPixels ~/ 1000000} million pixels.',
      );
    }
    var size = Size(made.width, made.height);
    if (!size.isFinite || size.isEmpty) {
      throw const FormatException('An SVG with no size');
    }
    // Under a pixel has no size to say or to zoom to.
    size = size.longestSide < 1
        ? const Size(300, 150)
        : Size(math.max(1, size.width), math.max(1, size.height));
    return (drawing: made.drawing, size: size);
  }

  /// [compileSvg] in an isolate that is killed at [deadline] or once
  /// [cancelled].
  Future<CompiledSvg> _aside(Future<void> cancelled) async {
    if (!await _turns.take(cancelled)) throw svgTooComplex;
    final port = ReceivePort();
    try {
      final isolate = await Isolate.spawn(_compileInto, (
        port.sendPort,
        bytes,
      ), onExit: port.sendPort);
      void kill() => isolate.kill(priority: Isolate.immediate);
      final timer = Timer(deadline, kill);
      unawaited(cancelled.then((_) => kill()));
      try {
        switch (await port.first) {
          case final CompiledSvg made:
            return made;
          case final PictureRefused refused:
            throw refused;
          case final String error:
            throw FormatException(error);
          // Killed, or it died.
          default:
            throw svgTooComplex;
        }
      } finally {
        timer.cancel();
      }
    } finally {
      port.close();
      _turns.done();
    }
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
    try {
      final width = drawn.size.width;
      final height = drawn.size.height;
      if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
        throw svgTooComplex;
      }
      final scale = _side / math.max(width, height);
      if (!scale.isFinite || scale <= 0) throw svgTooComplex;
      final targetWidth = (width * scale).round();
      final targetHeight = (height * scale).round();
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..scale(scale)
        ..drawPicture(drawn.picture);
      final picture = recorder.endRecording();
      try {
        return ImageInfo(
          image: await picture.toImage(
            math.max(1, targetWidth),
            math.max(1, targetHeight),
          ),
        );
      } finally {
        picture.dispose();
      }
    } finally {
      drawn.picture.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SvgImage && identical(other.bytes, bytes);

  @override
  int get hashCode => identityHashCode(bytes);
}

void _compileInto((SendPort, Uint8List) job) {
  Object said;
  try {
    said = compileSvg(job.$2);
  } on PictureRefused catch (refused) {
    said = refused;
  } catch (error) {
    said = '$error';
  }
  Isolate.exit(job.$1, said);
}

class _Compiled extends BytesLoader {
  const _Compiled(this.bytes);

  final Uint8List bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) =>
      SynchronousFuture(ByteData.sublistView(bytes));
}
