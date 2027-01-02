import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../agent/picture_cache.dart';
import '../files/file_browser.dart' show formatBytes;
import '../git/git_repo.dart' show GitException;
import 'file_editor_page.dart';
import 'svg_compile.dart' show Turns, isLfsPointer, lfsPointer;
import 'svg_picture.dart';
import 'tui.dart';

/// One version of a changed picture as read: what draws it and what is said
/// of it, or why there is nothing to draw.
typedef PictureVersion = ({
  ImageProvider? image,
  String? detail,
  String? message,
});

/// The pictures of one diff: read a few at a time, their bytes held in [cache]
/// with the hosts' other pictures, so that a hundred changed ones are not all
/// in memory.
class GitPictureReads {
  GitPictureReads(this.read, {PictureCache? cache})
    : cache = cache ?? hostPictures;

  final Future<Uint8List> Function(String id, String path) read;
  final PictureCache cache;

  /// Each is several commands on the host.
  static const atOnce = 3;

  final _turns = Turns(atOnce);
  bool _closed = false;

  /// A version is named by its content's hash, within this diff alone: one
  /// repository's picture never stands for another's.
  PictureKey keyOf(String id, String path) =>
      (host: 'git ${identityHashCode(this)}', ref: '$id $path');

  /// The bytes of [id] at [path]: those kept, else read once it is its turn.
  /// Null where [gone] came before the turn did.
  Future<Uint8List?> bytes(String id, String path, Future<void> gone) async {
    final key = keyOf(id, path);
    if (cache.of(key, this) case final kept?) return kept;
    if (!await _turns.take(gone)) return null;
    try {
      if (_closed) return null;
      if (cache.of(key, this) case final kept?) return kept;
      final bytes = await read(id, path);
      if (!_closed) cache.put(key, bytes, this);
      return bytes;
    } finally {
      _turns.done();
    }
  }

  void close() {
    _closed = true;
    cache.forget(this);
  }
}

/// What is said of [bytes], drawn by [image]: the size in pixels is read from
/// the picture's header before anything decodes it.
Future<PictureVersion> _describe(ImageProvider image, Uint8List bytes) async {
  final held = formatBytes(bytes.length);
  if (isLfsPointer(bytes)) {
    return (image: null, detail: held, message: lfsPointer.message);
  }
  final Size size;
  try {
    size = await pictureSize(image);
  } on PictureRefused catch (error) {
    return (image: null, detail: held, message: error.message);
  } catch (_) {
    return (image: null, detail: held, message: cannotShowPicture);
  }
  if (!size.isFinite || size.width <= 0 || size.height <= 0) {
    return (image: null, detail: held, message: cannotShowPicture);
  }
  final width = size.width.round();
  final height = size.height.round();
  return (
    image: image,
    detail: '$width × $height pixels · $held',
    // An SVG is painted at a size of this app's choosing, whatever its own.
    message: image is! SvgImage && width * height > pictureMaxPixels
        ? 'This picture is too large to show.'
        : null,
  );
}

/// Where a version of a picture is: its blob's id, at its path.
typedef PictureBlob = ({String id, String path});

/// A changed picture: before and after side by side, or under each other
/// where there is no room. A new one has no [before], a deleted one no
/// [after]. A press opens the version in the viewer.
class GitPictures extends StatelessWidget {
  const GitPictures({
    super.key,
    required this.name,
    required this.reads,
    this.before,
    this.after,
  });

  final String name;
  final GitPictureReads reads;
  final PictureBlob? before;
  final PictureBlob? after;

  /// Below this width each side would be too narrow to look at.
  static const _sideBySide = 600.0;

  Widget _side(String label, PictureBlob blob) => _Side(
    // Another version is another card: what was read for this one goes.
    key: ValueKey('$label ${blob.id} ${blob.path}'),
    name: name,
    label: label,
    reads: reads,
    blob: blob,
  );

  @override
  Widget build(BuildContext context) {
    final sides = [
      if (before case final before?) _side('Before', before),
      if (after case final after?) _side('After', after),
    ];
    return Padding(
      padding: const EdgeInsets.all(8),
      child: LayoutBuilder(
        builder: (context, box) => box.maxWidth >= _sideBySide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [for (final side in sides) Expanded(child: side)],
              )
            : Column(spacing: 8, children: sides),
      ),
    );
  }
}

/// One version, read while it is on screen.
class _Side extends StatefulWidget {
  const _Side({
    super.key,
    required this.name,
    required this.label,
    required this.reads,
    required this.blob,
  });

  final String name;
  final String label;
  final GitPictureReads reads;
  final PictureBlob blob;

  @override
  State<_Side> createState() => _SideState();
}

class _SideState extends State<_Side> {
  late final PictureKey _key = widget.reads.keyOf(
    widget.blob.id,
    widget.blob.path,
  );

  /// Done once the card has scrolled away: a read still waiting is not made,
  /// and an SVG still compiling is stopped.
  final _gone = Completer<void>();

  PictureVersion? _read;

  /// The read failed, so a press tries it again.
  bool _failed = false;

  /// What of an SVG the image cache holds: unlike a host's picture, it keeps
  /// the file's bytes, so it leaves with the card.
  ImageProvider? _drawn;

  @override
  void initState() {
    super.initState();
    widget.reads.cache.hold(_key);
    _load();
  }

  Future<void> _load() async {
    _failed = false;
    PictureVersion version;
    try {
      final bytes = await widget.reads.bytes(
        widget.blob.id,
        widget.blob.path,
        _gone.future,
      );
      if (bytes == null || !mounted) return;
      final ImageProvider image;
      if (isSvgFile(widget.blob.path)) {
        final svg = image = SvgImage(bytes);
        unawaited(_gone.future.then((_) => svg.cancel()));
      } else {
        image = HostPicture(_key, widget.reads.cache);
      }
      version = await _describe(image, bytes);
    } catch (error) {
      _failed = true;
      final said = error is GitException ? error.message : '$error';
      version = (
        image: null,
        detail: null,
        message: '$said\nPress to try again.',
      );
    }
    if (mounted) setState(() => _read = version);
  }

  @override
  void dispose() {
    _gone.complete();
    if (_drawn case final drawn?) unawaited(drawn.evict());
    widget.reads.cache.release(_key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final read = _read;
    final image = read?.message == null ? read?.image : null;
    // Decoded for the card, not at the picture's own size.
    final most =
        (TuiPictureTile.pictureHeight *
                2 *
                MediaQuery.devicePixelRatioOf(context))
            .round();
    final drawn = image == null
        ? null
        : ResizeImage(
            image,
            width: most,
            height: most,
            policy: ResizeImagePolicy.fit,
          );
    if (image is SvgImage) _drawn = drawn;
    return TuiPictureTile(
      key: ValueKey('picture-${widget.label.toLowerCase()}'),
      label: widget.label,
      detail: read?.detail,
      message: read == null ? 'Reading…' : read.message,
      picture: drawn == null
          ? null
          : Image(
              image: drawn,
              fit: BoxFit.contain,
              errorBuilder: (context, _, _) =>
                  const Center(child: Icon(Icons.broken_image_outlined)),
            ),
      onTap: _failed
          ? () {
              setState(() => _read = null);
              _load();
            }
          : image == null
          ? null
          : () =>
                showPicture(context, image, '${widget.name} · ${widget.label}'),
    );
  }
}
