import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_attach.dart';
import '../../agent/message_time.dart';
import '../composer_chips.dart' show composerSheetBelow, showComposerPopup;
import '../slash_command_menu.dart' show ListCard, ListCardHints;
import '../tui.dart';

/// One thing attached to the message being written: a picture that goes as an
/// image block, or a file already uploaded to the host and named in the text.
class ComposerAttachment {
  ComposerAttachment.picture(AttachedImage this.image)
    : name = image.name,
      size = image.bytes.length,
      mention = null,
      uploading = false;

  ComposerAttachment.file({
    required this.name,
    required this.size,
    this.mention,
    this.uploading = false,
    this.localPath,
  }) : image = null;

  /// One a waiting send could not take: it holds the send until removed.
  ComposerAttachment.failed(this.name, String this.error)
    : size = 0,
      image = null,
      uploading = false;

  /// Why it could not be attached.
  String? error;

  final AttachedImage? image;
  final String name;
  final int size;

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

  bool get isPicture => image != null;
}

/// One chip in a strip: a composer attachment, or one in a sent message.
class AttachItem {
  const AttachItem({
    required this.name,
    required this.subtitle,
    required this.onOpen,
    this.thumb,
    this.onRemove,
    this.uploading = false,
    this.loading = false,
    this.failed = false,
  });

  final String name;

  /// `1.5 KB`, or `1.5 KB · txt file` in the list.
  final String subtitle;
  final Uint8List? thumb;
  final VoidCallback onOpen;

  /// Null in a sent message, which cannot be taken back.
  final VoidCallback? onRemove;
  final bool uploading;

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
              child: InkWell(
                key: ValueKey('attach-row-${rows[i].name}'),
                hoverColor: p.selection,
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
                      if (rows[i].onRemove != null)
                        IconButton(
                          key: ValueKey('attach-row-remove-${rows[i].name}'),
                          tooltip: 'Remove ${rows[i].name}',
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
    if (item.thumb != null) {
      return Image.memory(
        item.thumb!,
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: (size * 2).round(),
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => SizedBox(
          width: size,
          height: size,
          child: Icon(Icons.broken_image_outlined, color: p.dim),
        ),
      );
    }
    return SizedBox(
      width: size,
      height: size,
      child: item.uploading || item.loading
          ? const Center(
              child: SizedBox(width: 14, height: 14, child: TuiSpinner()),
            )
          : Icon(Icons.insert_drive_file_outlined, color: p.dim),
    );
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
                      TuiText(
                        item.uploading ? 'uploading…' : item.subtitle,
                        tone: item.failed ? TuiTextTone.red : TuiTextTone.dim,
                        size: 11,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ),
              if (item.onRemove != null)
                IconButton(
                  tooltip: 'Remove ${item.name}',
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
                      Expanded(
                        child: Center(child: _Thumb(item: item, size: 36)),
                      ),
                      TuiText(
                        item.name,
                        size: 10,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      TuiText(
                        item.uploading ? 'uploading…' : item.subtitle,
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
                tooltip: 'Remove ${item.name}',
                padding: const EdgeInsets.all(2),
                constraints: const BoxConstraints(),
                style: IconButton.styleFrom(
                  backgroundColor: p.surface,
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

/// The files `@` offers, above the box: the highlighted row is the one Enter
/// or Tab takes.
class MentionList extends StatelessWidget {
  const MentionList({
    super.key,
    required this.project,
    required this.matches,
    required this.at,
    required this.onPick,
    this.truncated = false,
    this.loading = false,
    this.failed,
  });

  /// Whose files these are.
  final String project;
  final List<String> matches;
  final int at;
  final ValueChanged<String> onPick;
  final bool truncated;
  final bool loading;
  final String? failed;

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
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
            child: TuiText(
              'Files in $project',
              tone: TuiTextTone.dim,
              size: 11,
              bold: true,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          for (var i = 0; i < matches.length; i++)
            _MentionRow(
              path: matches[i],
              selected: i == at,
              onTap: () => onPick(matches[i]),
            ),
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

/// A file or folder `@` offers: its name, and the folder it is in beside it.
class _MentionRow extends StatelessWidget {
  const _MentionRow({
    required this.path,
    required this.selected,
    required this.onTap,
  });

  final String path;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final folder = path.endsWith('/');
    final bare = folder ? path.substring(0, path.length - 1) : path;
    final cut = bare.lastIndexOf('/') + 1;
    final radius = BorderRadius.circular(8);
    return Semantics(
      button: true,
      selected: selected,
      label: '@$path',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        key: ValueKey('mention-$path'),
        borderRadius: radius,
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            color: selected ? p.selection : null,
            borderRadius: radius,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              Icon(
                folder
                    ? Icons.folder_outlined
                    : Icons.insert_drive_file_outlined,
                size: 14,
                color: selected ? p.accent : p.dim,
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: TuiText(
                  path.substring(cut),
                  size: 12,
                  bold: true,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: TuiText(
                  cut == 0 ? '' : bare.substring(0, cut - 1),
                  tone: TuiTextTone.muted,
                  size: 12,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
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
