import 'dart:async';

import 'package:file_picker/file_picker.dart' show FilePicker;
import 'package:flutter/material.dart';

import '../../files/file_browser.dart';
import '../../files/transfers.dart';
import '../../telemetry/app_log.dart';
import '../file_download.dart';
import '../folder_download.dart';
import '../../telemetry/tap_log.dart';
import '../toast.dart';
import '../tui.dart';
import 'files_controller.dart';

/// What the Files mode's menus start that needs a window: the file picker,
/// the save dialog and the questions on the way. Each goes through the app's
/// navigator, so it goes on when the sidebar shows another mode. On a phone
/// ([sheet]) a menu or a question is a sheet from the bottom.

/// The phone's menu: the desktop menu's own [entries], in a sheet. Answers
/// with the value of the row tapped.
Future<T?> showFilesSheet<T>(
  BuildContext context,
  List<TuiMenuEntry<T>> entries,
) {
  final app = Navigator.of(context, rootNavigator: true).context;
  final p = TermulThemeData.of(context).palette;
  return showTuiSheet<T>(
    app,
    builder: (sheet) => Flexible(
      // A long menu on a short screen scrolls.
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 8),
        children: [
          for (final entry in entries)
            switch (entry) {
              TuiMenuHeader(:final label) => Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                child: Text(
                  label.toUpperCase(),
                  style: Theme.of(sheet).textTheme.labelSmall!
                      .copyWith(color: p.muted),
                ),
              ),
              TuiMenuItem(
                :final value,
                :final label,
                :final leading,
                :final checked,
                :final logName,
              ) =>
                TuiSheetOption(
                  label: label,
                  leading: leading,
                  selected: checked ?? false,
                  minHeight: 48,
                  onTap: () {
                    logTap(context, logName, 'sheet item');
                    Navigator.of(sheet).pop(value);
                  },
                ),
              // The divider, the one other entry these menus hold.
              _ => Divider(height: 9, color: p.border),
            },
        ],
      ),
    ),
  );
}

/// Brings down what [job] names, a file or a folder, its row following.
Future<void> runDownload(
  BuildContext context,
  FilesModeController files,
  FilesJob job, {
  bool sheet = false,
}) async {
  final app = Navigator.of(context, rootNavigator: true).context;
  job
    ..failure = null
    ..cancelAsked = false
    ..transfer = null;
  final browser = files.host.browser();
  final host = files.host.name;
  void onTransfer(Transfer? transfer) {
    if (transfer != null) files.attach(job, transfer);
  }

  switch (job.zip) {
    case null:
      appLog.add('action files download');
      await downloadFile(
        app,
        browser,
        job.anchor,
        host: host,
        onTransfer: onTransfer,
      );
    case true:
      appLog.add('action files download folder zip');
      await downloadFolderAsArchive(
        app,
        browser,
        job.anchor,
        host: host,
        onTransfer: onTransfer,
        sheet: sheet,
        onPlain: desktopDownloads
            ? () => unawaited(
                runDownload(
                  app,
                  files,
                  FilesJob(
                    upload: false,
                    anchor: job.anchor,
                    name: job.name,
                    zip: false,
                  ),
                ),
              )
            : null,
      );
    case false:
      appLog.add('action files download folder plain');
      await downloadFolderPlain(
        app,
        browser,
        job.anchor,
        host: host,
        onTransfer: onTransfer,
      );
  }
  files.settle(job);
}

/// Sends files picked on this device into [folder], one after another. A name
/// already there asks first: replace that file, keep both, or leave this one.
Future<void> pickAndUpload(
  BuildContext context,
  FilesModeController files,
  String folder, {
  bool sheet = false,
}) async {
  appLog.add('action files upload');
  final app = Navigator.of(context, rootNavigator: true).context;
  void say(String message, TuiToastType type) {
    if (app.mounted) showToast(app, message, type: type);
  }

  final picked = await FilePicker.pickFiles();
  if (picked.isEmpty) return;
  final Set<String> taken;
  try {
    // Asked of the host rather than the tree. Links count, broken ones too:
    // an upload never goes through one.
    taken = {
      for (final entry in await files.host.browser().list(folder)) entry.name,
    };
  } on FileBrowserException catch (error) {
    say(error.message, TuiToastType.error);
    return;
  }
  // Every question first, so none waits behind a long transfer.
  final jobs = <FilesJob>[];
  for (final file in picked) {
    final localPath = file.path;
    if (localPath == null) {
      // Straight from a cloud provider, with no copy here to send.
      say(
        '${file.name} is not on this device, so it was skipped',
        TuiToastType.warning,
      );
      continue;
    }
    // Only the last part of the picker's name: a slash in it would land the
    // file somewhere other than [folder].
    final base = file.name.split('/').last;
    var name = base.isEmpty || base == '.' || base == '..' ? 'upload' : base;
    var replace = false;
    if (taken.contains(name)) {
      final both = keepBothName(name, taken);
      final answer = app.mounted
          ? await _askClash(app, name, both, sheet: sheet)
          : null;
      if (answer == null) continue;
      if (answer) {
        replace = true;
      } else {
        name = both;
      }
    }
    taken.add(name);
    jobs.add(
      FilesJob(
        upload: true,
        anchor: folder,
        name: name,
        localPath: localPath,
        replace: replace,
      ),
    );
  }
  for (final job in jobs) {
    await files.upload(job);
  }
}

/// True to replace, false to keep both, null to leave this file.
Future<bool?> _askClash(
  BuildContext context,
  String name,
  String bothName, {
  required bool sheet,
}) {
  const title = 'upload';
  final message = '$name already exists';
  final detail = 'Keep both sends the new one as "$bothName".';
  List<Widget> actions(BuildContext context) => [
    TuiButton(
      label: 'Cancel',
      logName: 'Cancel',
      variant: TuiButtonVariant.ghost,
      onPressed: () => Navigator.of(context).pop(),
    ),
    TuiButton(
      label: 'Keep both',
      logName: 'Keep both',
      variant: TuiButtonVariant.ghost,
      onPressed: () => Navigator.of(context).pop(false),
    ),
    TuiButton(
      label: 'Replace',
      logName: 'Replace',
      variant: TuiButtonVariant.danger,
      onPressed: () => Navigator.of(context).pop(true),
    ),
  ];
  return sheet
      ? showTuiSheet<bool>(
          context,
          builder: (context) => TuiSheet(
            title: title,
            message: message,
            detail: detail,
            actions: actions(context),
          ),
        )
      : showDialog<bool>(
          context: context,
          builder: (context) => TuiDialog(
            title: title,
            message: message,
            detail: detail,
            actions: actions(context),
          ),
        );
}

/// Asks, then removes [entry]. True once it is gone from the host.
Future<bool> confirmDelete(
  BuildContext context,
  FilesModeController files,
  RemoteEntry entry, {
  bool sheet = false,
}) async {
  final app = Navigator.of(context, rootNavigator: true).context;
  final folder = entry.kind == RemoteEntryKind.directory;
  final host = files.host.name;
  final title = folder ? 'delete folder' : 'delete file';
  final message = 'Delete ${entry.name}?';
  final detail = folder
      ? 'This removes the folder and everything in it on $host. It cannot '
            'be undone.'
      : 'This removes the file on $host. It cannot be undone.';
  final confirmed = sheet
      ? await showTuiConfirmSheet(
          app,
          title: title,
          message: message,
          detail: detail,
          confirmLabel: 'Delete',
          cancelLabel: 'Cancel',
          confirmVariant: TuiButtonVariant.danger,
        )
      : await showTuiConfirmDialog(
          context,
          title: title,
          message: message,
          detail: detail,
          confirmLabel: 'Delete',
          cancelLabel: 'Cancel',
        );
  if (confirmed != true) return false;
  final error = await files.delete(entry);
  if (error == null) return true;
  if (app.mounted) showToast(app, error, type: TuiToastType.error);
  return false;
}
