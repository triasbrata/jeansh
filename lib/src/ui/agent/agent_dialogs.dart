// ignore_for_file: sort_child_properties_last

import 'package:flutter/material.dart';

import '../../agent/workspace.dart';
import '../tui.dart';

/// Picks a folder on the host, starting at the given path; null when
/// cancelled.
typedef PickFolder = Future<String?> Function(String start);

/// A name and a folder: a new workspace (with its first project) or a new
/// project. The folder may be any folder on the host.
class NameAndFolder {
  const NameAndFolder(this.name, this.path);
  final String name;
  final String path;
}

Future<NameAndFolder?> askNameAndFolder(
  BuildContext context, {
  required String title,
  required String nameLabel,
  required String confirmLabel,
  required PickFolder pickFolder,
  required String startFolder,
  bool nameRequired = true,
}) => showDialog<NameAndFolder>(
  context: context,
  builder: (ctx) => _NameAndFolderDialog(
    title: title,
    nameLabel: nameLabel,
    confirmLabel: confirmLabel,
    pickFolder: pickFolder,
    startFolder: startFolder,
    nameRequired: nameRequired,
  ),
);

class _NameAndFolderDialog extends StatefulWidget {
  const _NameAndFolderDialog({
    required this.title,
    required this.nameLabel,
    required this.confirmLabel,
    required this.pickFolder,
    required this.startFolder,
    required this.nameRequired,
  });

  final String title;
  final String nameLabel;
  final String confirmLabel;
  final PickFolder pickFolder;
  final String startFolder;
  final bool nameRequired;

  @override
  State<_NameAndFolderDialog> createState() => _NameAndFolderDialogState();
}

class _NameAndFolderDialogState extends State<_NameAndFolderDialog> {
  final _name = TextEditingController();
  late final _path = TextEditingController(text: widget.startFolder);
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _path.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    final path = _path.text.trim();
    if (widget.nameRequired && name.isEmpty) {
      return setState(() => _error = 'Give it a name.');
    }
    if (!isHostPath(path)) {
      return setState(() => _error = 'The folder is a path on the host.');
    }
    Navigator.pop(context, NameAndFolder(name, path));
  }

  Future<void> _choose() async {
    final picked = await widget.pickFolder(_path.text.trim());
    if (picked != null && mounted) setState(() => _path.text = picked);
  }

  @override
  Widget build(BuildContext context) => TuiDialog(
    title: widget.title,
    maxWidth: 460,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TuiField(
          label: widget.nameLabel,
          controller: _name,
          autofocus: true,
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 14),
        TuiField(
          label: 'Folder on the host',
          controller: _path,
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TuiButton(
            label: 'Choose folder…',
            variant: TuiButtonVariant.secondary,
            logName: 'Agent choose folder',
            onPressed: _choose,
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          TuiText(_error!, tone: TuiTextTone.red, size: 12),
        ],
      ],
    ),
    actions: [
      TuiButton(
        label: 'Cancel',
        variant: TuiButtonVariant.secondary,
        logName: 'Agent dialog cancel',
        onPressed: () => Navigator.pop(context),
      ),
      TuiButton(
        label: widget.confirmLabel,
        logName: 'Agent dialog confirm',
        onPressed: _submit,
      ),
    ],
  );
}

/// Asked before a Stop that also ends background sub-agents: true to stop.
Future<bool> confirmStop(BuildContext context, List<String> helpers) async {
  final n = helpers.length;
  final yes = await showDialog<bool>(
    context: context,
    builder: (ctx) => TuiDialog(
      title: 'Stop the agent?',
      child: TuiText(
        'Stopping also ends $n background ${n == 1 ? 'helper' : 'helpers'}: '
        '${helpers.join(', ')}. Background shells, jobs, schedules and '
        'wakeups keep running.',
        size: 12,
      ),
      actions: [
        TuiButton(
          label: 'Cancel',
          variant: TuiButtonVariant.secondary,
          logName: 'Agent dialog cancel',
          onPressed: () => Navigator.pop(ctx, false),
        ),
        TuiButton(
          label: 'Stop anyway',
          variant: TuiButtonVariant.danger,
          logName: 'Agent dialog confirm',
          onPressed: () => Navigator.pop(ctx, true),
        ),
      ],
    ),
  );
  return yes ?? false;
}

/// One line of text, for renaming.
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String confirmLabel = 'Save',
}) => showDialog<String>(
  context: context,
  builder: (ctx) {
    final c = TextEditingController(text: initial);
    return TuiDialog(
      title: title,
      child: TuiField(
        label: label,
        controller: c,
        autofocus: true,
        onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
      ),
      actions: [
        TuiButton(
          label: 'Cancel',
          variant: TuiButtonVariant.secondary,
          logName: 'Agent dialog cancel',
          onPressed: () => Navigator.pop(ctx),
        ),
        TuiButton(
          label: confirmLabel,
          logName: 'Agent dialog confirm',
          onPressed: () => Navigator.pop(ctx, c.text.trim()),
        ),
      ],
    );
  },
);

/// Before one sub-agent of [agent] is stopped. A foreground one holds the
/// agent's turn, which ends with it.
Future<bool> confirmStopSubAgent(
  BuildContext context, {
  required String sub,
  required String agent,
  required bool foreground,
}) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (ctx) => TuiDialog(
      title: 'Stop the $sub sub-agent?',
      child: TuiText(
        foreground
            ? "$agent's turn stops too and waits for you."
            : '$agent keeps running and gets no result from it.',
        size: 12,
      ),
      actions: [
        TuiButton(
          label: 'Cancel',
          variant: TuiButtonVariant.secondary,
          logName: 'Agent dialog cancel',
          onPressed: () => Navigator.pop(ctx, false),
        ),
        TuiButton(
          label: 'Stop',
          variant: TuiButtonVariant.danger,
          logName: 'Agent dialog confirm',
          onPressed: () => Navigator.pop(ctx, true),
        ),
      ],
    ),
  );
  return yes ?? false;
}
