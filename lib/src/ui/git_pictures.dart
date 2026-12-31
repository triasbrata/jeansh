import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../agent/picture_cache.dart' show wholePicture;
import '../files/file_browser.dart' show formatBytes;
import '../git/git_repo.dart' show GitException;
import 'file_editor_page.dart';
import 'svg_picture.dart';
import 'tui.dart';

/// One version of a changed picture as read: what draws it and what is said
/// of it, or why there is nothing to draw.
typedef PictureVersion = ({
  ImageProvider? image,
  String? detail,
  String? message,
});

/// Reads a version of the picture at [path] with [read], and holds it to the
/// viewer's caps: [read] refuses past the byte cap, and the size in pixels is
/// read from the picture's header before anything decodes it.
Future<PictureVersion> readPictureVersion(
  Future<Uint8List> Function() read,
  String path,
) async {
  final Uint8List bytes;
  try {
    bytes = await read();
  } on GitException catch (error) {
    return (image: null, detail: null, message: error.message);
  } catch (error) {
    return (image: null, detail: null, message: '$error');
  }
  final held = formatBytes(bytes.length);
  final ImageProvider image = isSvgFile(path)
      ? SvgImage(bytes)
      : MemoryImage(bytes);
  final Size size;
  try {
    size = await pictureSize(image);
  } on PictureRefused catch (error) {
    return (image: null, detail: held, message: error.message);
  } catch (_) {
    return (image: null, detail: held, message: cannotShowPicture);
  }
  final width = size.width.round();
  final height = size.height.round();
  return (
    image: image,
    detail: '$width × $height pixels · $held',
    message: width * height > pictureMaxPixels
        ? 'This picture is too large to show.'
        : null,
  );
}

/// A changed picture: before and after side by side, or under each other
/// where there is no room. A new one has no [before], a deleted one no
/// [after]. A press opens the version in the viewer.
class GitPictures extends StatelessWidget {
  const GitPictures({super.key, required this.name, this.before, this.after});

  final String name;
  final Future<PictureVersion>? before;
  final Future<PictureVersion>? after;

  /// Below this width each side would be too narrow to look at.
  static const _sideBySide = 600.0;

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

  Widget _side(String label, Future<PictureVersion> version) => FutureBuilder(
    future: version,
    builder: (context, snapshot) {
      final read = snapshot.data;
      final image = read?.message == null ? read?.image : null;
      // Decoded for the card, not at the picture's own size.
      final most =
          (TuiPictureTile.pictureHeight *
                  2 *
                  MediaQuery.devicePixelRatioOf(context))
              .round();
      return TuiPictureTile(
        key: ValueKey('picture-${label.toLowerCase()}'),
        label: label,
        detail: read?.detail,
        message: read == null ? 'Reading…' : read.message,
        picture: image == null
            ? null
            : Image(
                image: wholePicture(image, most),
                fit: BoxFit.contain,
                errorBuilder: (context, _, _) =>
                    const Center(child: Icon(Icons.broken_image_outlined)),
              ),
        onTap: image == null
            ? null
            : () => showPicture(context, image, '$name · $label'),
      );
    },
  );
}
