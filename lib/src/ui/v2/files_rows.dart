import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../files/transfers.dart';
import '../tui.dart';
import 'files_controller.dart';
import 'sidebar_row.dart';

/// The field a row of the tree turns into to be named: Enter saves, Esc or a
/// press elsewhere cancels, and a refusal stays under it.
class FilesNameField extends StatefulWidget {
  const FilesNameField({
    super.key,
    required this.files,
    required this.edit,
    required this.depth,
    required this.onSubmit,
  });

  final FilesModeController files;
  final FilesEdit edit;
  final int depth;
  final VoidCallback onSubmit;

  @override
  State<FilesNameField> createState() => _FilesNameFieldState();
}

class _FilesNameFieldState extends State<FilesNameField> {
  final _focus = FocusNode(debugLabel: 'file name');

  @override
  void initState() {
    super.initState();
    // After the frame: the menu that asked for it gives focus back as it
    // goes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final edit = widget.edit;
    final style = Theme.of(context).textTheme.bodyMedium!
        .copyWith(fontSize: 13, color: p.text);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        4 + SidebarRow.indent * widget.depth,
        1,
        0,
        1,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            constraints: const BoxConstraints(minHeight: 28),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: p.bg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: p.accent),
            ),
            child: Row(
              children: [
                Icon(
                  edit.kind == FilesEditKind.newFolder ||
                          (edit.entry?.isTraversable ?? false)
                      ? Icons.folder_outlined
                      : Icons.insert_drive_file_outlined,
                  size: 15,
                  color: p.accent,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.escape):
                          widget.files.cancelEdit,
                    },
                    child: TextField(
                      controller: edit.text,
                      focusNode: _focus,
                      // Focus would select the whole name, extension and all.
                      selectAllOnFocus: false,
                      style: style,
                      cursorColor: p.accent,
                      onChanged: (_) => widget.files.editTyped(),
                      // Kept focused: a refused name is typed again.
                      onEditingComplete: widget.onSubmit,
                      onTapOutside: (_) => widget.files.cancelEdit(),
                      decoration: const InputDecoration(
                        isDense: true,
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (edit.error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 3, bottom: 3),
              child: Text(
                error,
                style: style.copyWith(fontSize: 11, color: p.red),
              ),
            ),
        ],
      ),
    );
  }
}

/// An upload or download in the tree: how far along it is with a ✕ to stop
/// it, or why it failed with Retry.
class FilesJobRow extends StatelessWidget {
  const FilesJobRow({
    super.key,
    required this.files,
    required this.job,
    required this.depth,
    required this.onRetry,
  });

  final FilesModeController files;
  final FilesJob job;
  final int depth;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: transfers,
    builder: (context, _) {
      final p = TermulThemeData.of(context).palette;
      final small = Theme.of(context).textTheme.bodySmall!
          .copyWith(fontSize: 11, color: p.dim);
      final failure = job.failure;
      final fraction = job.transfer?.fraction;
      final doing =
          job.transfer?.phase ?? (job.upload ? 'Uploading' : 'Downloading');
      return SidebarRow(
        label: job.name,
        depth: depth,
        chevron: SidebarChevron.blank,
        icon: job.upload ? Icons.upload_outlined : Icons.download_outlined,
        iconColor: failure == null ? p.accent : p.red,
        trailing: Tooltip(
          message: failure == null ? 'Cancel transfer' : 'Remove',
          child: InkResponse(
            radius: 14,
            onTap: () => files.dismiss(job),
            child: Icon(Icons.close, size: 14, color: p.dim),
          ),
        ),
        subtitle: failure == null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    fraction == null
                        ? '$doing…'
                        : '$doing · ${(fraction * 100).floor()}%',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small,
                  ),
                  const SizedBox(height: 3),
                  TuiProgressBar(value: fraction),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(failure, style: small.copyWith(color: p.red)),
                  const SizedBox(height: 3),
                  TuiButton(
                    label: 'Retry',
                    logName: 'Retry transfer',
                    variant: TuiButtonVariant.ghost,
                    onPressed: onRetry,
                  ),
                ],
              ),
      );
    },
  );
}
