// The pictures of an agent's conversation that are on its machine: named by a
// reply in Markdown, answered by a tool, or the file a tool's call is about
// (#1381). Nothing on the web is read.

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../agent/agent_chat.dart';
import '../../agent/agent_files.dart'
    show hasControlCharacter, resolveAgentPath;
import '../../chat/claude_chat.dart' show ChatToolRun;
import '../../files/file_browser.dart';
import '../file_editor_page.dart'
    show isImageFile, pictureByteLimit, pictureMaxPixels, pictureSize;
import '../termul/tui_button.dart';
import '../termul/tui_text.dart';
import '../termul/tui_thumbnail.dart';
import 'held_picture.dart';

/// Whether [path] can be a picture's file on the agent's machine: not one of
/// another computer's share (`//server/…`), which reading would go and ask.
bool isMachinePicture(String path) {
  final slashed = path.replaceAll(r'\', '/');
  return isImageFile(path) &&
      !hasControlCharacter(path) &&
      !slashed.startsWith('//') &&
      // Windows' `\??\UNC\host\share` is such a share too.
      !slashed.split('/').contains('??');
}

/// The file a Markdown picture's address names on the agent's machine; null
/// for a web address and for anything else.
String? machinePicturePath(Uri uri) {
  // `C:\a.png` reads as a scheme of one letter.
  final drive = uri.scheme.length == 1;
  final file =
      (uri.scheme == 'file' || (uri.scheme.isEmpty && !uri.hasAuthority)) &&
      uri.host.isEmpty;
  if (!drive && !file) return null;
  final String path;
  try {
    path = Uri.decodeComponent(drive ? '${uri.scheme}:${uri.path}' : uri.path);
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
  return isMachinePicture(path) ? path : null;
}

/// Throws [PictureRefused] unless [bytes] are a picture within the viewer's
/// caps, going by what its header says.
Future<void> checkPicture(Uint8List bytes) async {
  if (bytes.length > pictureByteLimit) {
    throw const PictureRefused('Picture too large to show');
  }
  final Size size;
  try {
    size = await pictureSize(MemoryImage(bytes));
  } catch (_) {
    throw const PictureRefused('Not a picture this app can open');
  }
  if (size.width * size.height > pictureMaxPixels) {
    throw const PictureRefused('Picture too large to show');
  }
}

/// The picture at [path] of the machine [files] browses. A lost connection is
/// thrown as it is, to be tried again; all else is a [PictureRefused].
Future<Uint8List> readMachinePicture(FileBrowser files, String path) async {
  final temp = Directory.systemTemp.createTempSync('picture');
  final stop = Completer<void>();
  const tooLarge = PictureRefused('Picture too large to show');
  try {
    final at = path.startsWith('~')
        ? RemotePath.resolve(path, await files.resolveHome())
        : path;
    switch (await files.stat(at)) {
      case RemoteEntryKind.file:
        break;
      case null:
        throw const PictureRefused('Picture not found', again: true);
      default:
        throw const PictureRefused('Picture is not a file', again: true);
    }
    await files.download(
      at,
      '${temp.path}/picture',
      onProgress: (received, total) {
        // The size the host claims is not trusted: what came counts too.
        if (max(received, total) > pictureByteLimit && !stop.isCompleted) {
          stop.complete();
        }
      },
      cancel: stop.future,
    );
    final got = File('${temp.path}/picture');
    if (stop.isCompleted || await got.length() > pictureByteLimit) {
      throw tooLarge;
    }
    final bytes = await got.readAsBytes();
    await checkPicture(bytes);
    return bytes;
  } on FileBrowserException catch (e) {
    if (stop.isCompleted) throw tooLarge;
    if (e.fault == FileBrowserFault.disconnected) rethrow;
    throw PictureRefused('Picture not read (${e.message})', again: true);
  } finally {
    try {
      temp.deleteSync(recursive: true);
    } on FileSystemException {
      // The system clears its temporary folder.
    }
  }
}

/// What the pictures of a conversation are read through: the agent's machine,
/// from the project's folder. Where there is none, a picture a reply names is
/// its words alone.
class ConversationPictures extends InheritedWidget {
  const ConversationPictures({
    super.key,
    required this.chat,
    required this.files,
    required this.folder,
    required super.child,
  });

  final AgentChat? chat;
  final FileBrowser? files;
  final String folder;

  /// These over [child], for a page that is not under this one.
  Widget over(Widget child) => ConversationPictures(
    chat: chat,
    files: files,
    folder: folder,
    child: child,
  );

  static ConversationPictures? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ConversationPictures>();

  @override
  bool updateShouldNotify(ConversationPictures old) =>
      chat != old.chat || files != old.files || folder != old.folder;
}

/// `![…](path)` in a reply: the file's thumbnail, or [otherwise] where the
/// conversation cannot read files.
class ReplyPicture extends StatelessWidget {
  const ReplyPicture({super.key, required this.path, required this.otherwise});

  final String path;
  final Widget otherwise;

  @override
  Widget build(BuildContext context) {
    final from = ConversationPictures.of(context);
    final chat = from?.chat;
    final files = from?.files;
    if (from == null || chat == null || files == null) return otherwise;
    return _FileThumbnail(
      chat: chat,
      files: files,
      path: resolveAgentPath(path, from.folder),
    );
  }
}

/// The thumbnail of the file at [path]. Its bytes are kept under its size and
/// time of change too, so that rows naming one file share them and a row that
/// comes after a change shows the newer file.
class _FileThumbnail extends StatefulWidget {
  const _FileThumbnail({
    required this.chat,
    required this.files,
    required this.path,
  });

  final AgentChat chat;
  final FileBrowser files;
  final String path;

  @override
  State<_FileThumbnail> createState() => _FileThumbnailState();
}

class _FileThumbnailState extends State<_FileThumbnail> {
  String? _ref;
  bool _asked = false;

  @override
  void didUpdateWidget(_FileThumbnail old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) {
      _ref = null;
      _asked = false;
    }
  }

  Future<void> _ask(StampCapable files) async {
    final path = widget.path;
    FileStamp? stamp;
    try {
      stamp = await files.fileStamp(
        path.startsWith('~')
            ? RemotePath.resolve(path, await widget.files.resolveHome())
            : path,
      );
    } catch (_) {
      // The read says what is wrong.
    }
    if (!mounted || path != widget.path) return;
    setState(
      () => _ref = stamp == null
          ? 'file:$path'
          : 'file:$path:${stamp.size}:${stamp.modified?.millisecondsSinceEpoch}',
    );
  }

  @override
  Widget build(BuildContext context) => _Near(
    builder: (context) {
      final Object files = widget.files;
      final ref = files is StampCapable ? _ref : 'file:${widget.path}';
      if (ref != null) {
        return _Thumbnail(
          chat: widget.chat,
          ref: ref,
          label: widget.path,
          source: widget.files,
          from: (_) => readMachinePicture(widget.files, widget.path),
        );
      }
      if (!_asked && files is StampCapable) {
        _asked = true;
        unawaited(_ask(files));
      }
      return const TuiThumbnail();
    },
  );
}

/// [builder]'s widget while this is on screen or close to it, else only the
/// room it took: what is far off is neither read nor held.
class _Near extends StatefulWidget {
  const _Near({required this.builder});

  final WidgetBuilder builder;

  /// How far above and below the list's window still counts.
  static const margin = 200.0;

  @override
  State<_Near> createState() => _NearState();
}

class _NearState extends State<_Near> {
  bool _near = false;
  bool _shown = true;
  Size _size = const Size(96, 80);
  ScrollableState? _list;

  @override
  void initState() {
    super.initState();
    _watch();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shown = Visibility.of(context);
    _list = Scrollable.maybeOf(context, axis: Axis.vertical);
  }

  // After every frame there is, and it asks for none: the list moves this by
  // scrolling and by what grows above, neither of which rebuilds it.
  void _watch() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    _look();
    _watch();
  });

  void _look() {
    final box = context.findRenderObject();
    if (!_shown || box is! RenderBox || !box.attached || !box.hasSize) return;
    final window = _list?.context.findRenderObject();
    var near = true;
    if (window is RenderBox) {
      final top = box.localToGlobal(Offset.zero, ancestor: window);
      final foot = box.localToGlobal(
        box.size.bottomRight(Offset.zero),
        ancestor: window,
      );
      // A row kept but not laid out in the list is nowhere: both ends at once.
      near =
          top != foot &&
          foot.dy >= -_Near.margin &&
          top.dy <= window.size.height + _Near.margin;
    }
    if (near == _near) return;
    setState(() {
      if (!near) _size = box.size;
      _near = near;
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) => _near
      ? widget.builder(context)
      : SizedBox(width: _size.width, height: _size.height);
}

/// The pictures in an opened tool row: those its result holds, else the file
/// its call names, once that has worked.
class ToolPictures extends StatelessWidget {
  const ToolPictures({super.key, required this.run});

  final ChatToolRun run;

  String? get _file {
    for (final key in const ['file_path', 'path', 'filename']) {
      final value = run.input[key];
      if (value is String && isMachinePicture(value)) return value;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final from = ConversationPictures.of(context);
    final chat = from?.chat;
    if (from == null || chat == null) return const SizedBox.shrink();
    final file = _file;
    final path = file == null ? null : resolveAgentPath(file, from.folder);
    if (run.pictures.isNotEmpty) {
      final read = chat.pictures;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final ref in run.pictures)
            _Near(
              builder: (context) => _Thumbnail(
                chat: chat,
                ref: ref,
                label: path ?? run.title,
                from: read == null
                    ? null
                    : (ref) async {
                        final bytes = await read(ref);
                        await checkPicture(bytes);
                        return bytes;
                      },
              ),
            ),
        ],
      );
    }
    final files = from.files;
    if (path == null || files == null || !run.done || run.failed) {
      return const SizedBox.shrink();
    }
    return _FileThumbnail(chat: chat, files: files, path: path);
  }
}

/// A picture on screen: a thumbnail that a press opens in the viewer, or one
/// line saying why there is none, with [label], its path.
class _Thumbnail extends StatelessWidget {
  const _Thumbnail({
    required this.chat,
    required this.ref,
    required this.label,
    required this.from,
    this.source,
  });

  final AgentChat chat;

  /// What it is cached under; '' for one the host could not keep.
  final String ref;
  final String label;
  final AgentPictures? from;
  final Object? source;

  Widget _line(String why) => TuiText(
    '$why: $label',
    key: const ValueKey('picture-problem'),
    size: 12,
    tone: TuiTextTone.muted,
  );

  @override
  Widget build(BuildContext context) {
    if (ref.isEmpty) return _line('Picture not kept on the host');
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final name = label.split(RegExp(r'[/\\]')).last;
    return HeldPicture(
      key: ValueKey(ref),
      chat: chat,
      ref: ref,
      width: (TuiThumbnail.maxWidth * ratio).round(),
      height: (TuiThumbnail.maxHeight * ratio).round(),
      from: from,
      source: source,
      lets: true,
      builder: (context, image, loading) {
        final there = chat.pictureOf(
          ref,
          ask: false,
          from: from,
          source: source,
        );
        final why = chat.pictureProblem(ref);
        if (!loading && !there.unread && why != null) return _line(why);
        if (image != null) {
          return TuiThumbnail(
            label: 'Open picture $name',
            onPressed: () => unawaited(
              openHeldPicture(
                context,
                chat,
                ref,
                name,
                from: from,
                source: source,
              ),
            ),
            child: Image(
              image: image,
              gaplessPlayback: true,
              // A header that reads and a body that does not.
              errorBuilder: (_, _, _) => Padding(
                padding: const EdgeInsets.all(8),
                child: _line('Not a picture this app can open'),
              ),
            ),
          );
        }
        if (loading) return const TuiThumbnail();
        if (there.tooOld) return _line('Picture needs a newer jeansh-agent');
        if (!there.unread) {
          return _line('Picture no longer kept on the host');
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _line(why ?? 'Picture not loaded'),
            TuiButton(
              label: 'Try again',
              variant: TuiButtonVariant.link,
              logName: 'Agent picture try again',
              onPressed: () =>
                  unawaited(chat.retryPicture(ref, from: from, source: source)),
            ),
          ],
        );
      },
    );
  }
}
