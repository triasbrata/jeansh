import 'dart:async';

import 'package:file_picker/file_picker.dart' show FilePicker;
import 'package:flutter/material.dart';

import '../../files/file_browser.dart';
import '../../files/transfers.dart';
import '../../telemetry/app_log.dart';
import '../file_download.dart';
import '../folder_download.dart';
import '../toast.dart';
import '../tui.dart';
import 'files_controller.dart';

/// What the Files mode's menus start that needs a window: the file picker,
/// the save dialog and the questions on the way. Each goes through the app's
/// navigator, so it goes on when the sidebar shows another mode. On a phone
/// ([sheet]) a menu or a question is a sheet from the bottom.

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
                    project: job.project,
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
  String? project,
  bool sheet = false,
}) async {
  // Taken now: another may be selected while the picker is up.
  project ??= files.projectId;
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
        project: project,
      ),
    );
  }
  final sent = <String>[];
  for (final job in jobs) {
    if (await files.upload(job)) sent.add(job.name);
  }
  if (app.mounted) _sayUploaded(app, sent, folder);
}

/// Sends [job] again, after its row's Retry.
Future<void> retryUpload(
  BuildContext context,
  FilesModeController files,
  FilesJob job,
) async {
  final app = Navigator.of(context, rootNavigator: true).context;
  final arrived = await files.upload(job);
  if (arrived && app.mounted) _sayUploaded(app, [job.name], job.anchor);
}

/// One word for all that arrived in [folder]; nothing when nothing did.
void _sayUploaded(BuildContext app, List<String> sent, String folder) {
  if (sent.isEmpty) return;
  _sayDone(
    app,
    sent.length == 1
        ? 'Uploaded ${sent.single} to $folder'
        : 'Uploaded ${sent.length} files to $folder',
  );
}

void _sayDone(BuildContext app, String message) =>
    showToast(app, message, type: TuiToastType.success);

/// Does what the name field asks and says so. Answers with the path made or
/// renamed to, or null when nothing was done.
Future<String?> commitName(
  BuildContext context,
  FilesModeController files,
) async {
  final app = Navigator.of(context, rootNavigator: true).context;
  final kind = files.editing?.kind;
  final path = await files.commitEdit();
  if (path == null || !app.mounted) return path;
  final name = RemotePath.basename(path);
  _sayDone(
    app,
    kind == FilesEditKind.rename ? 'Renamed to $name' : 'Created $name',
  );
  return path;
}

/// True to replace, false to keep both, null to leave this file.
Future<bool?> _askClash(
  BuildContext context,
  String name,
  String bothName, {
  required bool sheet,
}) {
  const title = 'Upload';
  final message = '$name already exists';
  final detail = 'Keep both sends the new one as "$bothName".';
  List<Widget> actions(BuildContext context) => [
    TuiButton(
      label: 'Cancel',
      logName: 'Cancel',
      variant: TuiButtonVariant.secondary,
      onPressed: () => Navigator.of(context).pop(),
    ),
    TuiButton(
      label: 'Keep both',
      logName: 'Keep both',
      variant: TuiButtonVariant.secondary,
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
  String? project,
  bool sheet = false,
}) async {
  final app = Navigator.of(context, rootNavigator: true).context;
  final folder = entry.kind == RemoteEntryKind.directory;
  final host = files.host.name;
  final title = folder ? 'Delete folder' : 'Delete file';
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
      // The board's: the question is the title.
      : await showTuiConfirmDialog(
          context,
          title: message,
          message: detail,
          confirmLabel: 'Delete',
          cancelLabel: 'Cancel',
        );
  if (confirmed != true) return false;
  final error = await files.delete(entry, project);
  if (error == null) {
    if (app.mounted) _sayDone(app, 'Deleted ${entry.name}');
    return true;
  }
  if (app.mounted) showToast(app, error, type: TuiToastType.error);
  return false;
}
