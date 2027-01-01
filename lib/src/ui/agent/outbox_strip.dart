/// Compact queued-prompts strip shown above the agent composer when prompts
/// are persisted in the host outbox (`outbox.json`) or while rate-limited
/// (issue #1402). Built strictly from shared `Tui*` components.
library;

import 'package:flutter/material.dart';

import '../../agent/agent_outbox.dart';
import '../tui.dart';

/// Displays queued outbox items above the composer with Edit, Delete, and
/// Send now actions, plus a one-click "Send queued messages now" action when
/// ready (e.g. after switching backends).
class OutboxStrip extends StatelessWidget {
  const OutboxStrip({
    super.key,
    required this.items,
    required this.rateLimited,
    required this.busy,
    required this.canAct,
    this.sendingId,
    required this.onEdit,
    required this.onDelete,
    required this.onSendNow,
  });

  final List<OutboxItem> items;
  final String? sendingId;
  final bool rateLimited;
  final bool busy;
  final bool canAct;
  final void Function(String id, String text) onEdit;
  final ValueChanged<String> onDelete;
  final ValueChanged<String?> onSendNow;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty && !rateLimited) {
      return const Column(mainAxisSize: MainAxisSize.min);
    }

    if (items.isEmpty) {
      return const TuiBlock(
        key: ValueKey('outbox-strip-empty'),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TuiBadge(label: 'Outbox ready', tone: TuiTextTone.yellow),
            TuiText(
              'Messages you send while rate-limited are queued and delivered automatically on reset.',
              size: 11,
              tone: TuiTextTone.muted,
            ),
          ],
        ),
      );
    }

    final canSendNow = canAct && !busy && sendingId == null;
    final headerLabel = items.length == 1
        ? '1 queued'
        : '${items.length} queued';

    return TuiBox(
      key: const ValueKey('outbox-strip'),
      title: 'Outbox',
      expanded: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TuiBadge(
                label: headerLabel,
                tone: rateLimited ? TuiTextTone.yellow : TuiTextTone.accent,
              ),
              TuiText(
                rateLimited
                    ? 'Will send in order when limit resets'
                    : 'Ready to send on this backend',
                size: 11,
                tone: TuiTextTone.muted,
              ),
              if (!rateLimited)
                TuiButton(
                  key: const ValueKey('outbox-send-all'),
                  label: 'Send queued messages now',
                  variant: TuiButtonVariant.primary,
                  size: TuiButtonSize.small,
                  focusable: true,
                  logName: 'Agent outbox send all',
                  onPressed: canSendNow ? () => onSendNow(null) : null,
                ),
            ],
          ),
          for (final item in items)
            _OutboxRow(
              key: ValueKey('outbox-item-${item.id}'),
              item: item,
              sending: item.id == sendingId,
              canSendNow: canSendNow,
              canEditOrDelete: canAct && item.id != sendingId,
              onEdit: () => _openEditDialog(context, item),
              onDelete: () => onDelete(item.id),
              onSendNow: () => onSendNow(item.id),
            ),
        ],
      ),
    );
  }

  Future<void> _openEditDialog(BuildContext context, OutboxItem item) async {
    final updated = await showDialog<String>(
      context: context,
      builder: (_) => _EditOutboxDialog(initialText: item.text),
    );
    if (updated != null && updated.trim().isNotEmpty) {
      onEdit(item.id, updated.trim());
    }
  }
}

class _EditOutboxDialog extends StatefulWidget {
  const _EditOutboxDialog({required this.initialText});

  final String initialText;

  @override
  State<_EditOutboxDialog> createState() => _EditOutboxDialogState();
}

class _EditOutboxDialogState extends State<_EditOutboxDialog> {
  late final _controller = TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TuiDialog(
    title: 'Edit queued prompt',
    actions: [
      TuiButton(
        key: const ValueKey('outbox-edit-cancel'),
        label: 'Cancel',
        variant: TuiButtonVariant.secondary,
        focusable: true,
        onPressed: () => Navigator.pop(context),
      ),
      TuiButton(
        key: const ValueKey('outbox-edit-save'),
        label: 'Save',
        variant: TuiButtonVariant.primary,
        focusable: true,
        onPressed: () => Navigator.pop(context, _controller.text),
      ),
    ],
    child: TuiField(
      key: const ValueKey('outbox-edit-field'),
      label: 'Prompt',
      controller: _controller,
      minLines: 2,
      maxLines: 6,
      autofocus: true,
    ),
  );
}

class _OutboxRow extends StatelessWidget {
  const _OutboxRow({
    super.key,
    required this.item,
    required this.sending,
    required this.canSendNow,
    required this.canEditOrDelete,
    required this.onEdit,
    required this.onDelete,
    required this.onSendNow,
  });

  final OutboxItem item;
  final bool sending;
  final bool canSendNow;
  final bool canEditOrDelete;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onSendNow;

  @override
  Widget build(BuildContext context) {
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: Row(
            spacing: 6,
            children: [
              Flexible(
                child: TuiText(
                  item.preview,
                  size: 12,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (item.attachments.isNotEmpty)
                TuiBadge(
                  label: item.attachments.length == 1
                      ? '1 file'
                      : '${item.attachments.length} files',
                ),
            ],
          ),
        ),
        if (sending)
          const TuiBadge(label: 'Sending…', tone: TuiTextTone.accent)
        else ...[
          TuiButton(
            key: ValueKey('outbox-send-${item.id}'),
            label: 'Send now',
            variant: TuiButtonVariant.link,
            size: TuiButtonSize.small,
            focusable: true,
            logName: 'Agent outbox send now',
            onPressed: canSendNow ? onSendNow : null,
          ),
          TuiButton(
            key: ValueKey('outbox-edit-${item.id}'),
            label: 'Edit',
            variant: TuiButtonVariant.link,
            size: TuiButtonSize.small,
            focusable: true,
            logName: 'Agent outbox edit',
            onPressed: canEditOrDelete ? onEdit : null,
          ),
          TuiButton(
            key: ValueKey('outbox-delete-${item.id}'),
            label: 'Delete',
            variant: TuiButtonVariant.link,
            size: TuiButtonSize.small,
            focusable: true,
            logName: 'Agent outbox delete',
            onPressed: canEditOrDelete ? onDelete : null,
          ),
        ],
      ],
    );
  }
}
