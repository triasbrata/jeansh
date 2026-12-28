import 'dart:async';
import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../files/file_browser.dart';
import '../files/folder_archive.dart';
import '../files/folder_plan.dart';
import '../files/transfers.dart';
import 'file_download.dart';
import 'toast.dart';
import 'tui.dart';

/// Whether each file saved is marked as from the internet, as Windows does a
/// download: a test turns it on where there is no NTFS to ask.
@visibleForTesting
bool markFromInternet = Platform.isWindows;

/// Removes the part folder a tree was fetched into: swapped by a test for one
/// that fails, as a folder the login may no longer write to does.
@visibleForTesting
void Function(Directory part) deletePartFolder = (part) =>
    part.deleteSync(recursive: true);

/// Whether the disk has something at [path]. The disk is asked, so it answers
/// as this volume compares names: without case, or in one Unicode form, as a
/// Mac's takes "é" and "e" with an accent for the same. A test swaps it for a
/// disk that does so where the runner's does not.
@visibleForTesting
bool Function(String path) localNameTaken = (path) =>
    FileSystemEntity.typeSync(path, followLinks: false) !=
    FileSystemEntityType.notFound;

/// Whether [browser] can compress a folder on its host: the menu offers
/// Download as zip only then.
bool canArchive(FileBrowser browser) => browser is FolderArchiveCapable;

/// Compresses [folder] on the host with a tool the host has, then brings the
/// archive down and saves it through the same dialog a file goes through.
///
/// With no tool on the host it says so, and offers [onPlain] (a plain
/// download of the tree) where the platform has one. Never silent: every way
/// this fails is a toast or the Transfers row.
Future<void> downloadFolderAsArchive(
  BuildContext context,
  FileBrowser browser,
  String folder, {
  required String host,
  required void Function(Transfer? transfer) onTransfer,
  VoidCallback? onPlain,
  bool sheet = false,
}) async {
  final app = Navigator.of(context, rootNavigator: true).context;
  final archiver = browser as FolderArchiveCapable;
  final base = RemotePath.basename(folder);
  final ArchiveTool? tool;
  try {
    tool = await archiver.findArchiveTool();
  } on FileBrowserException catch (error) {
    if (app.mounted) showToast(app, error.message, type: TuiToastType.error);
    return;
  }
  if (!app.mounted) return;
  if (tool == null) {
    await _noTool(app, host, onPlain, sheet: sheet);
    return;
  }
  String? made;
  await downloadFile(
    context,
    browser,
    folder,
    host: host,
    onTransfer: onTransfer,
    name: '$base${tool.extension}',
    prepare: (transfer) async {
      transfer.setPhase('Compressing with ${tool!.label}');
      final archive = await archiver.archiveFolder(
        folder,
        tool,
        cancel: transfer.cancelled,
      );
      made = archive.path;
      transfer.setPhase(null);
      return archive.path;
    },
    cleanup: () async {
      final path = made;
      if (path != null) await archiver.removeArchive(path);
    },
  );
}

/// A dialog, or on a phone a [sheet] from the bottom.
Future<void> _noTool(
  BuildContext app,
  String host,
  VoidCallback? onPlain, {
  required bool sheet,
}) {
  const title = 'Download as zip';
  final message = 'No zip tool on $host';
  final detail =
      'Looked for zip, 7z, bsdtar and tar with gzip, and found none. Install '
      'one on the host to compress a folder there'
      '${onPlain == null ? '.' : ', or download the folder as it is.'}';
  List<Widget> actions(BuildContext context) => [
    TuiButton(
      label: onPlain == null ? 'OK' : 'Cancel',
      logName: 'Close',
      variant: TuiButtonVariant.secondary,
      onPressed: () => Navigator.of(context).pop(),
    ),
    if (onPlain != null)
      TuiButton(
        label: 'Plain download',
        logName: 'Plain download',
        onPressed: () {
          Navigator.of(context).pop();
          onPlain();
        },
      ),
  ];
  return sheet
      ? showTuiSheet<void>(
          app,
          builder: (context) => TuiSheet(
            title: title,
            message: message,
            detail: detail,
            actions: actions(context),
          ),
        )
      : showDialog<void>(
          context: app,
          builder: (context) => TuiDialog(
            title: title,
            message: message,
            detail: detail,
            actions: actions(context),
          ),
        );
}

/// Downloads [folder] as its tree: every regular file under it, one transfer
/// row with the bytes of all of them, into a folder picked on this computer.
/// Desktop only; Android has no folder to put it in.
///
/// Links and special files are skipped and said so, a file that fails does
/// not stop the rest and is listed at the end, and the tree goes into a part
/// folder that is renamed to its name only once it is in. A name this disk
/// takes for one already written is saved as `name (2).ext` and listed too.
Future<void> downloadFolderPlain(
  BuildContext context,
  FileBrowser browser,
  String folder, {
  required String host,
  required void Function(Transfer? transfer) onTransfer,
}) async {
  final app = Navigator.of(context, rootNavigator: true).context;
  void say(String message, TuiToastType type) {
    if (app.mounted) showToast(app, message, type: type);
  }

  final base = RemotePath.basename(folder);
  if (base == '/' || base.isEmpty) {
    say('Open a folder inside the root to download it.', TuiToastType.warning);
    return;
  }
  final String? destination;
  try {
    destination = await FileSelectorPlatform.instance
        .getDirectoryPathWithOptions(
          const FileDialogOptions(confirmButtonText: 'Save here'),
        );
  } catch (error) {
    say('Could not open the folder picker: $error', TuiToastType.error);
    return;
  }
  if (destination == null) return;

  FolderPlan? plan;
  final failed = <String>[];
  final renamed = <String>[];
  var saved = 0;
  var name = base;
  try {
    await transfers.run(
      name: base,
      host: host,
      direction: TransferDirection.download,
      work: (transfer) async {
        onTransfer(transfer);
        try {
          transfer.setPhase('Counting files');
          final found = plan = await planFolder(
            browser,
            folder,
            cancel: transfer.cancelled,
          );
          fitLocalNames(
            found,
            windows: defaultTargetPlatform == TargetPlatform.windows,
          );
          transfer.setPhase(null);
          if (found.large) {
            final go =
                app.mounted &&
                await showTuiConfirmDialog(
                  app,
                  title: 'Large folder',
                  message:
                      '${found.files.length} files, '
                      '${formatBytes(found.totalBytes)}',
                  detail:
                      'That is a lot to bring down one file at a time. '
                      'Download as zip is faster where the host can '
                      'compress.',
                  confirmLabel: 'Download',
                  cancelLabel: 'Cancel',
                  confirmVariant: TuiButtonVariant.primary,
                );
            if (!go) throw FileBrowserException.cancelled;
          }
          if (!app.mounted) throw FileBrowserException.cancelled;
          (:saved, :name) = await _fetchTree(
            browser,
            found,
            destination!,
            base,
            transfer,
            failed,
            renamed,
            app,
          );
        } finally {
          onTransfer(null);
        }
      },
    );
  } on FileBrowserException catch (error) {
    if (error.fault == FileBrowserFault.cancelled) return;
    say(error.message, TuiToastType.error);
    return;
  } on FileSystemException catch (error) {
    say(
      'Could not save $base: ${error.osError?.message ?? error.message}',
      TuiToastType.error,
    );
    return;
  } catch (error) {
    say('Could not save $base: $error', TuiToastType.error);
    return;
  }
  final skipped = plan?.skipped ?? const <String>[];
  final unreadable = plan?.unreadable ?? const <String>[];
  final whole = failed.isEmpty && skipped.isEmpty && unreadable.isEmpty;
  if (whole && renamed.isEmpty) {
    say('Saved $base', TuiToastType.success);
    return;
  }
  // A tree that came down in part is never put over one already here.
  final beside = name == base ? '' : ' as $name, beside the one there';
  final computer = defaultTargetPlatform == TargetPlatform.macOS
      ? 'Mac'
      : 'computer';
  final clashes = '${renamed.length} renamed: same name on this $computer';
  say(
    whole
        ? 'Saved $base, $clashes'
        : 'Saved $saved files of $base$beside: '
              '${failed.length + unreadable.length} failed, '
              '${skipped.length} skipped'
              '${renamed.isEmpty ? '' : ', $clashes'}',
    TuiToastType.warning,
  );
  if (app.mounted) {
    await showDialog<void>(
      context: app,
      builder: (context) => TuiDialog(
        title: 'Download folder',
        message: whole
            ? 'Saved $saved files; $clashes'
            : 'Saved $saved files$beside; some were not',
        detail: _list(
          failed: [...failed, ...unreadable],
          skipped: skipped,
          renamed: renamed,
        ),
        actions: [
          TuiButton(
            label: 'OK',
            logName: 'Close',
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}

/// The failures, the skipped and the renamed, a few of each, for a dialog.
@visibleForTesting
String folderReport({
  required List<String> failed,
  required List<String> skipped,
  List<String> renamed = const [],
}) => _list(failed: failed, skipped: skipped, renamed: renamed);

String _list({
  required List<String> failed,
  required List<String> skipped,
  required List<String> renamed,
}) {
  String some(List<String> items) =>
      items.take(15).join('\n') +
      (items.length > 15 ? '\n… and ${items.length - 15} more' : '');
  return [
    if (failed.isNotEmpty) 'Failed:\n${some(failed)}',
    if (skipped.isNotEmpty) 'Skipped, never followed:\n${some(skipped)}',
    if (renamed.isNotEmpty) 'Renamed, none written over:\n${some(renamed)}',
  ].join('\n\n');
}

/// Where a tree goes under [root] on this disk, a name at a time, so that
/// nothing is written over what this download already put there.
class _LocalNames {
  _LocalNames(this.root, this.renamed);

  final String root;

  /// `sub/readme → readme (2)` for each name changed.
  final List<String> renamed;

  /// The local folder made for each remote one, by its relative path.
  final Map<String, String> _folders = {};

  /// The local folder for the remote folder [rel], made if it is not yet.
  String folder(String rel) {
    if (rel.isEmpty) return root;
    final made = _folders[rel];
    if (made != null) return made;
    final (path, clash) = _free(rel, isFile: false);
    Directory(path).createSync();
    if (clash != null) renamed.add(clash);
    return _folders[rel] = path;
  }

  /// Where the file [rel] goes, its folder made.
  String file(String rel) {
    final (path, clash) = _free(rel, isFile: true);
    if (clash != null) renamed.add(clash);
    return path;
  }

  (String path, String? clash) _free(String rel, {required bool isFile}) {
    final slash = rel.lastIndexOf('/');
    final parent = folder(slash < 0 ? '' : rel.substring(0, slash));
    final name = rel.substring(slash + 1);
    var local = name;
    var path = '$parent${Platform.pathSeparator}$local';
    for (var n = 2; localNameTaken(path); n++) {
      // A folder's dot is part of its name, not an extension.
      local = isFile ? numberedName(name, n) : '$name ($n)';
      path = '$parent${Platform.pathSeparator}$local';
    }
    return (path, local == name ? null : '$rel → $local');
  }
}

/// Fetches [plan] into a part folder under [destination] and renames it to
/// [base]. Returns how many files are in, and the name they went in under:
/// [base], or `base (N)` beside a folder already there when not all of the
/// tree came down, since a part of a tree never replaces a whole one.
Future<({int saved, String name})> _fetchTree(
  FileBrowser browser,
  FolderPlan plan,
  String destination,
  String base,
  Transfer transfer,
  List<String> failed,
  List<String> renamed,
  BuildContext app,
) async {
  final sep = Platform.pathSeparator;
  final target = '$destination$sep$base';
  if (FileSystemEntity.typeSync(target, followLinks: false) !=
      FileSystemEntityType.notFound) {
    final replace =
        app.mounted &&
        await showTuiConfirmDialog(
          app,
          title: 'Replace folder',
          message: 'Replace $base?',
          detail: '$target is there already.',
          confirmLabel: 'Replace',
          cancelLabel: 'Cancel',
        );
    if (!replace) throw FileBrowserException.cancelled;
  }
  final part = Directory(destination).createTempSync('.jeansh-part-');
  try {
    final root = '${part.path}$sep$base';
    Directory(root).createSync();
    final names = _LocalNames(root, renamed);
    plan.folders.forEach(names.folder);
    final written = <String>[];
    final total = plan.totalBytes;
    var before = 0;
    var saved = 0;
    for (final file in plan.files) {
      try {
        final local = names.file(file.rel);
        written.add(local);
        await browser.download(
          file.remote,
          local,
          onProgress: (received, _) =>
              transfer.report(before + received, total),
          cancel: transfer.cancelled,
        );
        saved++;
      } on FileBrowserException catch (error) {
        if (error.fault == FileBrowserFault.cancelled) rethrow;
        failed.add('${file.rel}: ${error.message}');
      } on FileSystemException catch (error) {
        failed.add('${file.rel}: ${error.osError?.message ?? error.message}');
      }
      before += file.size;
      transfer.report(before, total);
    }
    if (plan.files.isNotEmpty && saved == 0) {
      throw FileBrowserException('No file came down. ${failed.first}');
    }
    if (markFromInternet) {
      // As a single download is: a file from a host is marked as from the
      // internet, so Windows warns before running one.
      for (final local in written) {
        try {
          File('$local:Zone.Identifier')
              .writeAsStringSync('[ZoneTransfer]\r\nZoneId=3\r\n');
        } on FileSystemException {
          // A drive with no streams.
        }
      }
    }
    final whole = failed.isEmpty && plan.unreadable.isEmpty;
    var name = base;
    var into = target;
    bool taken(String path) =>
        FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound;
    if (taken(target)) {
      if (whole) {
        FileSystemEntity.isDirectorySync(target)
            ? Directory(target).deleteSync(recursive: true)
            : File(target).deleteSync();
      } else {
        for (var n = 1; taken(into); n++) {
          name = '$base ($n)';
          into = '$destination$sep$name';
        }
      }
    }
    Directory(root).renameSync(into);
    transfer.saved = Uri.directory(into).toString();
    final missed = failed.length + plan.unreadable.length;
    transfer.note = [
      '$saved files',
      if (missed > 0 || plan.skipped.isNotEmpty)
        '$missed failed, ${plan.skipped.length} skipped',
      if (renamed.isNotEmpty) '${renamed.length} renamed',
    ].join(', ');
    return (saved: saved, name: name);
  } finally {
    try {
      deletePartFolder(part);
    } on FileSystemException {
      // Left behind rather than failing a save that went in.
    }
  }
}
