import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_attach.dart';
import '../../agent/agent_chat.dart';
import '../../files/transfers.dart';
import '../../agent/message_time.dart';
import '../composer_chips.dart' show composerSheetBelow, showComposerPopup;
import '../slash_command_menu.dart' show ListCard, ListCardHints;
import '../tui.dart';
import 'held_picture.dart';

/// One thing attached to the message being written: a picture that goes as an
/// image block, or a file already uploaded to the host and named in the text.
class ComposerAttachment {
  ComposerAttachment.picture(AttachedImage this.image)
    : name = image.name,
      size = image.bytes.length,
      mention = null,
      uploading = false,
      _picture = true;

  ComposerAttachment.file({
    required this.name,
    required this.size,
    this.mention,
    this.uploading = false,
    this.localPath,
  }) : image = null,
       _picture = false;

  /// One a waiting send could not take: it holds the send until removed.
  ComposerAttachment.failed(this.name, String this.error)
    : size = 0,
      image = null,
      uploading = false,
      _picture = false;

  /// A picture still being read from the host: it holds its number and its
  /// `[image1]` from the start, and [fill] completes it.
  ComposerAttachment.loading(this.name)
    : mention = null,
      uploading = false,
      loading = true,
      _picture = true,
      _settled = Completer<void>();

  /// True until the picture's bytes come, or are given up on.
  bool loading = false;
  bool _removed = false;
  Completer<void>? _settled;
  final bool _picture;

  /// Done once a [loading] picture is filled, failed or taken out.
  Future<void> get settled => _settled?.future ?? Future.value();

  /// The read ended, with null for a picture that cannot be had. Bytes that
  /// come after it was given up still fill it; one taken out of the box is
  /// left alone.
  void fill(Uint8List? bytes) {
    if (_removed || image != null || (bytes == null && !loading)) return;
    if (bytes == null) {
      error =
          '${name[0].toUpperCase()}${name.substring(1)} of this message is '
          'missing: it could not be read back from the host.';
    } else {
      error = null;
      image = AttachedImage(
        name: name,
        mediaType: imageMediaType(bytes) ?? 'image/png',
        bytes: bytes,
      );
      size = bytes.length;
    }
    _settle();
  }

  /// Taken out of the box.
  void drop() {
    _removed = true;
    _settle();
  }

  /// Nothing waits for it any more.
  void _settle() {
    if (!loading) return;
    loading = false;
    _settled!.complete();
  }

  /// Why it could not be attached.
  String? error;

  AttachedImage? image;
  final String name;

  /// Null for a file taken back from a sent message, which does not say.
  int? size;

  /// The file on this device, for a preview of its text; and where it was put
  /// on the host, relative to the project, once it is there.
  String? localPath;
  String? remotePath;

  /// A picture's number in the message being written, as its `[image1]`
  /// says; the pictures go to Claude in this order.
  int number = 0;

  /// The `@path` the file is named by in the text; null while it goes up.
  String? mention;
  bool uploading;

  /// Its latest way up, which its ✕ cancels while it runs.
  Transfer? transfer;

  bool get isPicture => _picture;
}

/// One chip in a strip: a composer attachment, or one in a sent message.
class AttachItem {
  const AttachItem({
    required this.name,
    required this.subtitle,
    required this.onOpen,
    this.thumb,
    this.host,
    this.onRemove,
    this.onRetry,
    this.uploading = false,
    this.transfer,
    this.loading = false,
    this.failed = false,
  });

  final String name;

  /// `1.5 KB`, or `1.5 KB · txt file` in the list.
  final String subtitle;
  final Uint8List? thumb;

  /// In [thumb]'s place for a picture read from the host: named by its ref,
  /// so that no chip holds its bytes.
  final ({AgentChat chat, String ref})? host;
  final VoidCallback onOpen;

  /// Null in a sent message, which cannot be taken back.
  final VoidCallback? onRemove;

  /// Sends a file that failed up again; null where there is nothing to retry.
  final VoidCallback? onRetry;
  final bool uploading;
  final Transfer? transfer;

  /// What its ✕ says: on the way up it cancels.
  String get removeLabel =>
      uploading ? 'Cancel upload of $name' : 'Remove $name';

  /// A sent picture on its way from the host.
  final bool loading;

  /// It could not be attached, which [subtitle] says why, in red.
  final bool failed;
}

/// The most chips a strip shows; the rest are behind "+N more".
const attachShown = 3;

/// The attachments of a message, from the left (or the right for a sent one):
/// up to [attachShown] chips, then "+N more" that opens the rest as a list.
/// Rows of the list are as clickable as the chips, and what is taken out of it
/// shows at once in the strip.
class AttachStrip extends StatelessWidget {
  const AttachStrip({
    super.key,
    required this.items,
    this.changes,
    this.alignment = Alignment.centerLeft,
    this.widthFactor,
    this.padding = const EdgeInsets.fromLTRB(16, 8, 16, 0),
    this.tiles = false,
  });

  /// Read again on each [changes], since the list is open in a route of its
  /// own while an item is taken out.
  final List<AttachItem> Function() items;
  final Listenable? changes;
  final Alignment alignment;

  /// The composer box's square tiles, the name under the picture and the ✕ on
  /// the corner, rather than the chips a sent message shows.
  final bool tiles;

  /// 1 to be only as wide as the chips, as inside a bubble.
  final double? widthFactor;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: changes ?? _never,
    builder: (context, _) {
      final all = items();
      if (all.isEmpty) return const SizedBox.shrink();
      final more = all.length - attachShown;
      return Padding(
        padding: padding,
        // From the edge of the composer, as the + button is, row after row; a
        // Wrap alone is as narrow as its chips and is centred by its column.
        child: Align(
          alignment: alignment,
          widthFactor: widthFactor,
          child: Wrap(
            alignment: alignment == Alignment.centerRight
                ? WrapAlignment.end
                : WrapAlignment.start,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in all.take(attachShown))
                tiles ? _Tile(item: item) : _Chip(item: item),
              if (more > 0)
                Builder(
                  builder: (chipContext) => _MoreChip(
                    count: more,
                    height: tiles ? _Tile.height : 46,
                    onTap: () => unawaited(
                      showAttachmentList(
                        context,
                        anchor: chipContext,
                        rest: () => items().skip(attachShown).toList(),
                        changes: changes,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

final _never = ValueNotifier<int>(0);

class _MoreChip extends StatelessWidget {
  const _MoreChip({
    required this.count,
    required this.height,
    required this.onTap,
  });

  final int count;
  final double height;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      button: true,
      label: '$count more attachments',
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey('attach-more'),
        hoverColor: p.selection,
        onTap: onTap,
        child: Container(
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: p.panel,
            border: Border.all(color: p.border),
          ),
          child: TuiText('+$count more', size: 12),
        ),
      ),
    );
  }
}

/// The attachments past the third, as the composer's Mode menu draws its
/// choices: its panel, a small heading, and a row each — a thumbnail or an
/// icon, the name, a line under it and a ✕. A popup over [anchor] on a window,
/// a bottom sheet on a phone. ↑ ↓ move, Enter opens the one marked, Esc
/// closes; it closes by itself when nothing is left past the third.
Future<void> showAttachmentList(
  BuildContext context, {
  required BuildContext anchor,
  required List<AttachItem> Function() rest,
  Listenable? changes,
}) => showComposerPopup<void>(
  context,
  anchor: anchor,
  width: 380,
  builder: (ctx, close) =>
      _AttachmentList(rest: rest, changes: changes, close: () => close()),
);

class _AttachmentList extends StatefulWidget {
  const _AttachmentList({
    required this.rest,
    required this.changes,
    required this.close,
  });

  final List<AttachItem> Function() rest;
  final Listenable? changes;
  final VoidCallback close;

  @override
  State<_AttachmentList> createState() => _AttachmentListState();
}

class _AttachmentListState extends State<_AttachmentList> {
  int _at = 0;
  final _focus = FocusNode(debugLabel: 'attachment list');

  @override
  void initState() {
    super.initState();
    widget.changes?.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    widget.changes?.removeListener(_changed);
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (widget.rest().isEmpty) {
      // Closed after this frame: the route may be mid-build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.close();
      });
    }
    setState(() {});
  }

  void _open(AttachItem item) {
    widget.close();
    item.onOpen();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final rows = widget.rest();
    if (rows.isEmpty) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      final step = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
      setState(() => _at = (_at + step) % rows.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _open(rows[_at.clamp(0, rows.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final rows = widget.rest();
    final at = _at.clamp(0, rows.isEmpty ? 0 : rows.length - 1);
    return Focus(
      focusNode: _focus,
      onKeyEvent: _key,
      child: Column(
        key: const ValueKey('attach-list'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: TuiText('ATTACHMENTS', size: 10, tone: TuiTextTone.dim),
          ),
          for (var i = 0; i < rows.length; i++)
            Semantics(
              container: true,
              button: true,
              selected: i == at,
              label: '${rows[i].name}. ${rows[i].subtitle}',
              child: TuiPickRow(
                key: ValueKey('attach-row-${rows[i].name}'),
                onPoint: () {
                  if (i != _at) setState(() => _at = i);
                },
                onTap: () => _open(rows[i]),
                child: Container(
                  color: i == at ? p.selection : null,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      _Thumb(item: rows[i], size: 32),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TuiText(
                              rows[i].name,
                              size: 13,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (rows[i].uploading)
                              _Sending(rows[i].transfer, size: 11)
                            else
                              TuiText(
                                rows[i].subtitle,
                                size: 11,
                                tone: rows[i].failed
                                    ? TuiTextTone.red
                                    : TuiTextTone.dim,
                              ),
                          ],
                        ),
                      ),
                      if (rows[i].onRetry != null) _Retry(rows[i]),
                      if (rows[i].onRemove != null)
                        IconButton(
                          key: ValueKey('attach-row-remove-${rows[i].name}'),
                          tooltip: rows[i].removeLabel,
                          visualDensity: VisualDensity.compact,
                          iconSize: 16,
                          onPressed: rows[i].onRemove,
                          icon: const Icon(Icons.close),
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.item, required this.size});

  final AttachItem item;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final width = (size * 2).round();
    Widget picture(ImageProvider image) => Image(
      image: image,
      width: size,
      height: size,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => SizedBox(
        width: size,
        height: size,
        child: Icon(Icons.broken_image_outlined, color: p.dim),
      ),
    );
    Widget none(bool loading) => SizedBox(
      width: size,
      height: size,
      child: loading
          ? const Center(
              child: SizedBox(width: 14, height: 14, child: TuiSpinner()),
            )
          : Icon(Icons.insert_drive_file_outlined, color: p.dim),
    );
    if (item.host case (:final chat, :final ref)) {
      return SizedBox(
        width: size,
        height: size,
        child: HeldPicture(
          chat: chat,
          ref: ref,
          width: width,
          builder: (context, image, loading) =>
              image == null ? none(loading) : picture(image),
        ),
      );
    }
    if (item.thumb case final bytes?) {
      return picture(ResizeImage(MemoryImage(bytes), width: width));
    }
    return none(item.uploading || item.loading);
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.item});

  final AttachItem item;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      key: ValueKey('attach-${item.name}'),
      constraints: const BoxConstraints(maxWidth: 260),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border.all(color: p.border),
      ),
      child: Material(
        type: MaterialType.transparency,
        // The chip opens its preview; the ✕ beside it only takes it out.
        child: InkWell(
          onTap: item.onOpen,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _Thumb(item: item, size: 44),
              const SizedBox(width: 6),
              Flexible(
                child: Padding(
                  padding: EdgeInsets.only(
                    right: item.onRemove == null ? 8 : 0,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TuiText(
                        item.name,
                        size: 12,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (item.uploading)
                        _Sending(item.transfer, size: 11)
                      else
                        TuiText(
                          item.subtitle,
                          tone: item.failed ? TuiTextTone.red : TuiTextTone.dim,
                          size: 11,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ),
              if (item.onRetry != null) _Retry(item),
              if (item.onRemove != null)
                IconButton(
                  tooltip: item.removeLabel,
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: item.onRemove,
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.item});

  final AttachItem item;

  static const width = 92.0;
  static const height = 80.0;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final radius = BorderRadius.circular(8);
    return Container(
      key: ValueKey('attach-${item.name}'),
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: p.panel,
        border: Border.all(color: p.border),
        borderRadius: radius,
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: Material(
              type: MaterialType.transparency,
              // The tile opens its preview; the ✕ on it only takes it out.
              child: InkWell(
                borderRadius: radius,
                onTap: item.onOpen,
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: Column(
                    children: [
                      // One that failed has nothing to look at: Try again
                      // stands there.
                      Expanded(
                        child: Center(
                          child: item.onRetry != null
                              ? _Retry(item)
                              : _Thumb(item: item, size: 36),
                        ),
                      ),
                      TuiText(
                        item.name,
                        size: 10,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (item.uploading)
                        _Sending(item.transfer, size: 10)
                      else
                        TuiText(
                          item.subtitle,
                          tone: item.failed ? TuiTextTone.red : TuiTextTone.dim,
                          size: 10,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (item.onRemove != null)
            Positioned(
              top: 0,
              right: 0,
              child: IconButton(
                tooltip: item.removeLabel,
                padding: const EdgeInsets.all(2),
                constraints: const BoxConstraints(),
                style: IconButton.styleFrom(
                  backgroundColor: p.surface,
                  // A mark on the picture's corner, not a button's square.
                  minimumSize: Size.zero,
                  fixedSize: const Size.square(18),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                iconSize: 14,
                onPressed: item.onRemove,
                icon: const Icon(Icons.close),
              ),
            ),
        ],
      ),
    );
  }
}

/// How much of a file is up: the percent over a bar, redrawn by itself as the
/// bytes go.
class _Sending extends StatelessWidget {
  const _Sending(this.transfer, {required this.size});

  final Transfer? transfer;
  final double size;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: transfers,
    builder: (context, _) {
      // Null until the size is known: a bar with no percent. The percent's
      // line is kept, so nothing grows when it comes.
      final share = transfer?.fraction;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TuiText(
            share == null ? '' : '${(share * 100).floor()}%',
            tone: TuiTextTone.dim,
            size: size,
          ),
          SizedBox(width: 64, child: TuiProgressBar(value: share)),
        ],
      );
    },
  );
}

/// Try again, on a file that did not go up.
class _Retry extends StatelessWidget {
  const _Retry(this.item);

  final AttachItem item;

  @override
  Widget build(BuildContext context) => TuiButton(
    label: 'Try again',
    variant: TuiButtonVariant.link,
    size: TuiButtonSize.small,
    compact: true,
    oneLine: true,
    onPressed: item.onRetry,
  );
}

/// The files `@` offers, above the box: the highlighted row is the one Enter
/// or Tab takes.
class MentionList extends StatelessWidget {
  const MentionList({
    super.key,
    required this.project,
    required this.matches,
    required this.at,
    required this.onPick,
    this.onHover,
    this.truncated = false,
    this.loading = false,
    this.failed,
  });

  /// Whose files these are.
  final String project;
  final List<String> matches;
  final int at;
  final ValueChanged<String> onPick;

  /// The pointer moved onto a row, to be [at] now.
  final ValueChanged<int>? onHover;
  final bool truncated;
  final bool loading;
  final String? failed;

  /// A file or folder `@` offers: its name, and the folder it is in beside it.
  Widget _row(String path, {required int index}) {
    final selected = index == at;
    final folder = path.endsWith('/');
    final bare = folder ? path.substring(0, path.length - 1) : path;
    final cut = bare.lastIndexOf('/') + 1;
    return TuiMenuRow(
      key: ValueKey('mention-$path'),
      label: path.substring(cut),
      detail: cut == 0 ? '' : bare.substring(0, cut - 1),
      semanticLabel: '@$path',
      leading: Icon(
        folder ? Icons.folder_outlined : Icons.insert_drive_file_outlined,
      ),
      icons: true,
      lit: selected,
      cut: true,
      onTap: () => onPick(path),
      onHover: () => onHover?.call(index),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget body;
    if (failed != null) {
      body = Padding(
        padding: const EdgeInsets.all(8),
        child: TuiText(
          'Could not list the files: $failed',
          tone: TuiTextTone.red,
          size: 12,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      );
    } else if (loading) {
      body = const Padding(
        padding: EdgeInsets.all(8),
        child: Row(
          children: [
            SizedBox(width: 12, height: 12, child: TuiSpinner()),
            SizedBox(width: 8),
            TuiText('Reading the project’s files…', size: 12),
          ],
        ),
      );
    } else if (matches.isEmpty) {
      body = Padding(
        padding: const EdgeInsets.all(8),
        child: TuiText(
          truncated
              ? 'No file matches in the first files of a large project.'
              : 'No file matches.',
          tone: TuiTextTone.dim,
          size: 12,
        ),
      );
    } else {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TuiMenuCaption('Files in $project'),
          for (var i = 0; i < matches.length; i++) _row(matches[i], index: i),
        ],
      );
    }
    return Padding(
      key: const ValueKey('mention-list'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: ListCard(
        footer:
            matches.isNotEmpty &&
                MediaQuery.sizeOf(context).width >= composerSheetBelow
            ? const Align(
                alignment: Alignment.centerLeft,
                child: ListCardHints(),
              )
            : null,
        child: body,
      ),
    );
  }
}

/// A message's time, small and muted, as how long ago it was: `just now`,
/// `5 minutes ago`, `yesterday`. It goes on by itself, a minute at a time. A
/// hover (a long press on a phone) gives the time itself, `Thursday, 17
/// December 2026 · 16:46:12`.
class MessageTime extends StatefulWidget {
  const MessageTime({super.key, required this.at});

  final DateTime at;

  @override
  State<MessageTime> createState() => _MessageTimeState();
}

class _MessageTimeState extends State<MessageTime> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TuiTooltip(
    message: fullTime(widget.at),
    child: TuiText(
      ago(widget.at, messageNow()),
      tone: TuiTextTone.dim,
      size: 10,
    ),
  );
}

/// The divider between days: a rule with the day centred on it.
class DaySeparator extends StatelessWidget {
  const DaySeparator({super.key, required this.label, this.tooltip});

  final String label;

  /// The day written out, on a hover.
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(child: Divider(height: 1, color: p.border)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: TuiTooltip(
              message: tooltip ?? '',
              child: TuiText(label, tone: TuiTextTone.dim, size: 11),
            ),
          ),
          Expanded(child: Divider(height: 1, color: p.border)),
        ],
      ),
    );
  }
}
