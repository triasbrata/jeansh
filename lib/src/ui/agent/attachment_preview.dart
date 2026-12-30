import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_attach.dart';
import '../../files/file_browser.dart';
import '../code_languages.dart';
import '../owned_routes.dart';
import '../file_editor_page.dart'
    show PictureView, pictureDialogFrom, showPicture;
import '../tui.dart';

/// The lines of a text file a preview shows.
const previewLines = 2000;

/// How much of a file is read to show them.
const previewBytes = 512 * 1024;

/// What a preview is of: a picture, drawn from [imageBytes]; or a file whose
/// text [loadText] reads (null for what is no text), shown with its [name],
/// [size] and [path].
class AttachmentSource {
  const AttachmentSource({
    required this.name,
    this.size,
    this.imageBytes,
    this.loadText,
    this.path,
  });

  final String name;
  final int? size;
  final Uint8List? imageBytes;
  final Future<String?> Function()? loadText;

  /// Where it is on the host, relative to the project, when it went there.
  final String? path;
}

/// [bytes] as text when they are text: valid UTF-8 with no NUL in it. Null
/// for anything else, which is shown by its name and size.
String? textOf(Uint8List bytes) {
  if (bytes.contains(0)) return null;
  try {
    return const Utf8Decoder().convert(bytes);
  } on FormatException {
    // A cut at a multi-byte character is the read's, not the file's.
    if (bytes.length >= previewBytes) {
      try {
        return const Utf8Decoder(allowMalformed: true).convert(bytes);
      } on FormatException {
        return null;
      }
    }
    return null;
  }
}

/// A file on this device read for a preview.
Future<String?> readLocalText(String path) async {
  final file = File(path);
  final length = await file.length();
  final take = length < previewBytes ? length : previewBytes;
  final bytes = await file
      .openRead(0, take)
      .fold<BytesBuilder>(BytesBuilder(copy: false), (b, c) => b..add(c));
  return textOf(bytes.takeBytes());
}

/// A file on the host read for a preview, null where it is no text.
Future<({String? text, int? size})> readRemoteText(
  FileBrowser files,
  String path,
) async {
  try {
    final r = await files.readText(path, maxBytes: previewBytes);
    return (text: r.text, size: r.stamp.size);
  } on FileBrowserException {
    return (text: null, size: null);
  }
}

/// Opens [source]: a picture in a viewer (a dialog over a window, the whole
/// screen on a phone), a text file read-only and coloured, anything else by
/// its name, size, type and place.
Future<void> showAttachmentPreview(
  BuildContext context,
  AttachmentSource source,
) {
  final bytes = source.imageBytes;
  if (bytes != null) {
    return showPicture(context, MemoryImage(bytes), source.name);
  }
  final wide = MediaQuery.sizeOf(context).width >= 700;
  final body = _FilePreview(source: source);
  if (!wide) {
    final shown = Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            leading: IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.of(context).pop(),
            ),
            title: Text(source.name, overflow: TextOverflow.ellipsis),
          ),
          body: body,
        ),
      ),
    );
    return ownedRoute(context, shown);
  }
  final shown = showDialog<void>(
    context: context,
    builder: (context) {
      final size = MediaQuery.sizeOf(context);
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.of(context).pop(),
        },
        child: Focus(
          autofocus: true,
          child: Dialog(
            key: const ValueKey('file-preview'),
            insetPadding: const EdgeInsets.all(32),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: size.width * 0.7,
              height: size.height * 0.75,
              child: Column(
                children: [
                  Row(
                    children: [
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          source.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  Expanded(child: body),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
  return ownedRoute(context, shown);
}

/// The type a name says: its extension, or "file".
String fileTypeOf(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return 'file';
  return '${name.substring(dot + 1).toLowerCase()} file';
}

class _FilePreview extends StatefulWidget {
  const _FilePreview({required this.source});

  final AttachmentSource source;

  @override
  State<_FilePreview> createState() => _FilePreviewState();
}

class _FilePreviewState extends State<_FilePreview> {
  late final Future<String?> _text =
      widget.source.loadText?.call() ?? Future<String?>.value();

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final s = widget.source;
    return FutureBuilder<String?>(
      future: _text.catchError((Object _) => null),
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Center(
            child: SizedBox(width: 20, height: 20, child: TuiSpinner()),
          );
        }
        final text = snap.data;
        if (text == null) {
          return Padding(
            key: const ValueKey('file-info'),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Row('Name', s.name),
                if (s.size != null) _Row('Size', humanSize(s.size!)),
                _Row('Type', fileTypeOf(s.name)),
                if (s.path != null) _Row('Uploaded to', s.path!),
                const SizedBox(height: 8),
                const TuiText(
                  'No preview: it is not a text file.',
                  tone: TuiTextTone.dim,
                  size: 12,
                ),
              ],
            ),
          );
        }
        final all = text.split('\n');
        final cut = all.length > previewLines;
        final shown = (cut ? all.take(previewLines) : all).join('\n');
        final base = TextStyle(
          fontFamily: 'monospace',
          fontSize: 12.5,
          color: p.text,
          height: 1.4,
        );
        final coloured = highlightCode(
          s.name,
          shown,
          base,
          Theme.of(context).brightness,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: TuiText(
                [
                  if (s.size != null) humanSize(s.size!),
                  fileTypeOf(s.name),
                  if (s.path != null) s.path!,
                  if (cut) 'first $previewLines lines',
                ].join(' · '),
                tone: TuiTextTone.dim,
                size: 11,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Expanded(
              child: Scrollbar(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SelectableText.rich(
                      key: const ValueKey('file-text'),
                      coloured ?? TextSpan(text: shown, style: base),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: TuiText(label, tone: TuiTextTone.dim, size: 12),
        ),
        Expanded(
          child: SelectableText(value, style: const TextStyle(fontSize: 12.5)),
        ),
      ],
    ),
  );
}

/// A sent message's pictures, opened at [first] of [count]: "name · 1 of 2",
/// ← → through them (the keys, and buttons dead at the ends), × or Esc to
/// close. [bytes] is null while a picture is on its way or gone, and is asked
/// again on each of [changes].
Future<void> showPictureGallery(
  BuildContext context, {
  required int count,
  required int first,
  required String Function(int i) name,
  required Uint8List? Function(int i) bytes,
  required Listenable changes,
}) {
  final wide = MediaQuery.sizeOf(context).width >= pictureDialogFrom;
  Widget gallery(BuildContext context) => _Gallery(
    wide: wide,
    count: count,
    first: first,
    name: name,
    bytes: bytes,
    changes: changes,
  );
  if (!wide) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(body: SafeArea(child: gallery(context))),
      ),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (context) {
      final size = MediaQuery.sizeOf(context);
      return Dialog(
        key: const ValueKey('picture-viewer'),
        insetPadding: const EdgeInsets.all(32),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: size.width * 0.8,
          height: size.height * 0.8,
          child: gallery(context),
        ),
      );
    },
  );
}

class _Gallery extends StatefulWidget {
  const _Gallery({
    required this.wide,
    required this.count,
    required this.first,
    required this.name,
    required this.bytes,
    required this.changes,
  });

  final bool wide;
  final int count;
  final int first;
  final String Function(int i) name;
  final Uint8List? Function(int i) bytes;
  final Listenable changes;

  @override
  State<_Gallery> createState() => _GalleryState();
}

class _GalleryState extends State<_Gallery> {
  late int _at = widget.first;

  /// Zoomed in, a drag moves the picture; it does not turn it over.
  bool _zoomed = false;

  /// The one finger on the picture and where it went down; a second one is a
  /// pinch, not a swipe.
  int? _finger;
  Offset _from = Offset.zero;
  final _down = <int>{};

  void _go(int step) {
    final to = _at + step;
    if (to >= 0 && to < widget.count) {
      setState(() {
        _at = to;
        _zoomed = false;
      });
    }
  }

  void _pointerDown(PointerDownEvent e) {
    _down.add(e.pointer);
    _finger = _down.length == 1 ? e.pointer : null;
    _from = e.position;
  }

  void _pointerUp(PointerEvent e) {
    _down.remove(e.pointer);
    if (e.pointer != _finger || e is! PointerUpEvent || _zoomed) return;
    final by = e.position - _from;
    if (by.dx.abs() > 60 && by.dx.abs() > 2 * by.dy.abs()) {
      _go(by.dx < 0 ? 1 : -1);
    }
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): () =>
          Navigator.of(context).pop(),
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _go(-1),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () => _go(1),
    },
    child: Focus(
      autofocus: true,
      child: Column(
        // The picture takes the width, whatever its own size.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${widget.name(_at)} · ${_at + 1} of ${widget.count}',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              // A phone swipes.
              if (widget.wide)
                IconButton(
                  tooltip: 'Previous picture',
                  icon: const Icon(Icons.chevron_left),
                  onPressed: _at > 0 ? () => _go(-1) : null,
                ),
              if (widget.wide)
                IconButton(
                  tooltip: 'Next picture',
                  icon: const Icon(Icons.chevron_right),
                  onPressed: _at < widget.count - 1 ? () => _go(1) : null,
                ),
              IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          Expanded(
            child: Listener(
              key: const ValueKey('gallery-picture'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: _pointerDown,
              onPointerUp: _pointerUp,
              onPointerCancel: _pointerUp,
              child: ListenableBuilder(
                listenable: widget.changes,
                builder: (context, _) {
                  final bytes = widget.bytes(_at);
                  return bytes == null
                      ? const Center(child: Text('Picture not available.'))
                      : PictureView(
                          key: ValueKey(_at),
                          image: MemoryImage(bytes),
                          onZoom: (zoomed) => _zoomed = zoomed,
                        );
                },
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
