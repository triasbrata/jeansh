import 'package:flutter/material.dart';

import '../../agent/agent_attach.dart';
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
  }) : image = null;

  final AttachedImage? image;
  final String name;
  final int size;

  /// The `@path` the file is named by in the text; null while it goes up.
  String? mention;
  bool uploading;

  bool get isPicture => image != null;
}

/// The attachments above the box: a thumbnail for a picture, a name and size
/// for a file, each with a button to take it out.
class AttachStrip extends StatelessWidget {
  const AttachStrip({super.key, required this.items, required this.onRemove});

  final List<ComposerAttachment> items;
  final ValueChanged<ComposerAttachment> onRemove;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final item in items)
            _Chip(item: item, onRemove: () => onRemove(item)),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.item, required this.onRemove});

  final ComposerAttachment item;
  final VoidCallback onRemove;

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
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (item.isPicture)
            Image.memory(
              item.image!.bytes,
              width: 44,
              height: 44,
              fit: BoxFit.cover,
              cacheWidth: 88,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => SizedBox(
                width: 44,
                height: 44,
                child: Icon(Icons.broken_image_outlined, color: p.dim),
              ),
            )
          else
            SizedBox(
              width: 32,
              height: 44,
              child: item.uploading
                  ? const Center(
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: TuiSpinner(),
                      ),
                    )
                  : Icon(Icons.insert_drive_file_outlined, color: p.dim),
            ),
          const SizedBox(width: 6),
          Flexible(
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
                  item.uploading ? 'uploading…' : humanSize(item.size),
                  tone: TuiTextTone.dim,
                  size: 11,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Remove ${item.name}',
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            onPressed: onRemove,
            icon: const Icon(Icons.close),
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
    required this.matches,
    required this.at,
    required this.onPick,
    this.truncated = false,
    this.loading = false,
    this.failed,
  });

  final List<String> matches;
  final int at;
  final ValueChanged<String> onPick;
  final bool truncated;
  final bool loading;
  final String? failed;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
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
          for (var i = 0; i < matches.length; i++)
            Semantics(
              button: true,
              selected: i == at,
              label: '@${matches[i]}',
              child: InkWell(
                key: ValueKey('mention-${matches[i]}'),
                onTap: () => onPick(matches[i]),
                child: Container(
                  color: i == at ? p.selection : null,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        matches[i].endsWith('/')
                            ? Icons.folder_outlined
                            : Icons.insert_drive_file_outlined,
                        size: 14,
                        color: p.dim,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TuiText(
                          matches[i],
                          size: 12,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    }
    return Container(
      key: const ValueKey('mention-list'),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border.all(color: p.border),
      ),
      child: Material(type: MaterialType.transparency, child: body),
    );
  }
}
