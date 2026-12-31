import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_attach.dart';
import '../../agent/agent_cli.dart' show AgentCommands;
import '../../files/file_browser.dart';
import '../../files/transfers.dart';
import '../../platform.dart';
import '../attach_gate.dart';
import '../termul/tui_covered.dart';
import '../toast.dart';
import '../tui.dart';
import 'agent_composer_extras.dart';
import 'attachment_preview.dart';

/// What a box of a message to an agent does with what is attached to it: files
/// picked, dropped or pasted; a picture as an image block named `[imageN]` in
/// the text, any other file uploaded into the project and named `@path`.
/// The box's state says where it writes and uploads to.
mixin MessageAttach<T extends StatefulWidget> on State<T> {
  /// The box's words, which name what is attached.
  TextEditingController get attachText;

  /// Where a file goes up to; null where the host's files cannot be reached.
  FileBrowser? get attachFiles;

  /// How a command is run on the host; null where there is none.
  Future<String> Function(String command)? get attachRun;

  /// The host's name, as the transfers say it.
  String get attachHost;

  /// The folder of the project the agent works in.
  String get attachProject;

  /// Why nothing can be attached now; null where it can.
  String? get attachBlocked => null;

  /// Whether the host can be reached now: where not, that is why its files
  /// cannot be.
  bool get attachConnected => true;

  /// What the attach button opens; the system's own picker where null.
  Future<List<({String path, String name})>> Function()? get attachPicker;

  /// Where a paste looks for a picture.
  Future<({String path, String name})?> Function() get attachClipboard;

  /// What is attached changed: [added] where something new was taken.
  void attachmentsChanged({bool added = false}) {}

  /// What is attached to the message being written.
  final List<ComposerAttachment> attached = [];

  /// The pastes and attachments a send waits for.
  late final attachGate = AttachGate(() {
    if (mounted) setState(() {});
  });

  /// Turns when what the chips show changes.
  final attachTick = _Tick();
  bool _dropping = false;

  /// The projects whose uploads git already leaves out.
  final _excluded = <String>{};

  @override
  void dispose() {
    attachTick.dispose();
    super.dispose();
  }

  void _listChanged({bool added = false}) {
    attachTick.poke();
    attachmentsChanged(added: added);
  }

  static final _imageToken = RegExp(r'\[image(\d+)\]');
  bool _syncing = false;

  /// What is written and what is attached are one: a picture's `[imageN]` in
  /// the text and its chip go together, and the numbers run 1, 2, 3 in the
  /// order the tokens stand, which is the order the pictures are sent in. A
  /// token that has been deleted takes its chip with it, and so does the
  /// `@path` of an uploaded file.
  void syncAttachTokens() {
    if (_syncing || attached.isEmpty) return;
    final text = attachText.text;
    final pictures = [
      for (final a in attached)
        if (a.isPicture) a,
    ];
    final inText = <ComposerAttachment>[];
    final firsts = <Match, ComposerAttachment>{};
    for (final m in _imageToken.allMatches(text)) {
      final n = int.parse(m[1]!);
      final a = pictures.where((p) => p.number == n).firstOrNull;
      if (a != null && !inText.contains(a)) {
        inText.add(a);
        firsts[m] = a;
      }
    }
    final gone = [
      ...pictures.where((a) => !inText.contains(a)),
      for (final a in attached)
        if (!a.isPicture &&
            !a.uploading &&
            a.mention != null &&
            !text.contains(a.mention!))
          a,
    ];
    var renumbered = false;
    for (final (i, a) in inText.indexed) {
      if (a.number != i + 1) renumbered = true;
    }
    if (gone.isEmpty && !renumbered) return;
    // The text with each first token named by its new number.
    final sel = attachText.selection.baseOffset;
    var shift = 0;
    final out = StringBuffer();
    var at = 0;
    for (final e in firsts.entries) {
      final m = e.key;
      final label = '[image${inText.indexOf(e.value) + 1}]';
      out.write(text.substring(at, m.start));
      out.write(label);
      if (sel >= m.end) shift += label.length - (m.end - m.start);
      at = m.end;
    }
    out.write(text.substring(at));
    for (final (i, a) in inText.indexed) {
      a.number = i + 1;
    }
    _syncing = true;
    try {
      final next = out.toString();
      if (next != text) {
        attachText.value = TextEditingValue(
          text: next,
          selection: sel < 0
              ? const TextSelection.collapsed(offset: 0)
              : TextSelection.collapsed(
                  offset: (sel + shift).clamp(0, next.length),
                ),
        );
      }
    } finally {
      _syncing = false;
    }
    // A picture still being read has nothing left to wait for.
    for (final a in gone) {
      a.drop();
    }
    setState(() => attached.removeWhere(gone.contains));
    _listChanged();
  }

  /// Says why [name] was not attached; under a waiting send it stays as a
  /// chip saying so, and the send does not go.
  void refuseAttach(String why, {String name = 'Attachment'}) {
    if (!mounted) return;
    if (attachGate.fail()) {
      var label = name;
      for (var i = 2; attached.any((a) => a.name == label); i++) {
        label = '$name ($i)';
      }
      setState(() => attached.add(ComposerAttachment.failed(label, why)));
      _listChanged();
    }
    showToast(
      context,
      why,
      type: TuiToastType.warning,
      duration: const Duration(seconds: 5),
    );
  }

  /// The attach button: any file. A picture becomes an image block, any other
  /// file goes up to the host and is named in the text.
  Future<void> pickAttachments() async {
    final picked = <({String path, String name})>[];
    final custom = attachPicker;
    if (custom != null) {
      picked.addAll(await custom());
    } else {
      for (final file in await FilePicker.pickFiles()) {
        final path = file.path;
        if (path == null) {
          refuseAttach('${file.name} is not on this device to send.');
          continue;
        }
        picked.add((path: path, name: file.name));
      }
    }
    // Held once picked: a picker that never answers must not hold Send.
    await attach(picked);
  }

  Future<void> _dropped(DropDoneDetails details) =>
      attachGate.hold(() => _takeDropped(details));

  Future<void> _takeDropped(DropDoneDetails details) async {
    setState(() => _dropping = false);
    final files = <({String path, String name})>[];
    for (final item in details.files) {
      if (FileSystemEntity.isDirectorySync(item.path)) {
        refuseAttach(
          '${item.name} is a folder: type @ to name one of the project’s.',
        );
        continue;
      }
      files.add((path: item.path, name: item.name));
    }
    await attach(files);
  }

  /// A paste of a picture from the clipboard; anything else is the field's.
  Future<bool> _pasteImage() => attachGate.hold(_takeClipboardPicture);

  Future<bool> _takeClipboardPicture() async {
    try {
      final image = await attachClipboard();
      if (image == null) return false;
      await attach([image]);
    } on PlatformException catch (error) {
      refuseAttach(
        error.message ?? 'The picture on the clipboard could not be taken.',
        name: 'Pasted picture',
      );
    }
    return true;
  }

  Future<void> attach(List<({String path, String name})> files) =>
      attachGate.hold(() => _takeFiles(files));

  Future<void> _takeFiles(List<({String path, String name})> files) async {
    if (attachBlocked case final why?) return refuseAttach(why);
    for (final file in files) {
      if (!mounted) return;
      try {
        final f = File(file.path);
        final size = await f.length();
        final head = await f
            .openRead(0, 16)
            .fold<List<int>>(<int>[], (a, b) => a..addAll(b));
        if (imageMediaType(Uint8List.fromList(head)) != null) {
          final image = await prepareImage(await f.readAsBytes(), file.name);
          if (mounted) {
            final picture = ComposerAttachment.picture(image)
              ..number = attached.where((a) => a.isPicture).length + 1;
            setState(() => attached.add(picture));
            insertAtCaret('[image${picture.number}] ');
            _listChanged(added: true);
          }
        } else {
          await _attachFile(f, file.name, size);
        }
      } on AttachException catch (error) {
        refuseAttach(error.message, name: file.name);
      } on FileSystemException catch (error) {
        refuseAttach(
          '${file.name} could not be read: ${error.message}',
          name: file.name,
        );
      }
    }
  }

  Future<void> _attachFile(File file, String name, int size) async {
    final files = attachFiles;
    if (files == null) {
      return refuseAttach(
        attachConnected
            ? 'Files cannot be attached to this host.'
            : _unreachable,
        name: name,
      );
    }
    if (size > confirmUploadBytes) {
      final ok = await showTuiConfirmDialog(
        context,
        title: 'Upload a large file',
        message: 'Upload $name (${humanSize(size)}) to the project?',
        detail: 'It goes to ${uploadFolder(attachProject)} on the host.',
        confirmLabel: 'Upload',
      );
      // Said no to: a send waiting for it does not go without it.
      if (!ok) attachGate.fail();
      if (!ok || !mounted) return;
    }
    final item = ComposerAttachment.file(
      name: name,
      size: size,
      uploading: true,
      localPath: file.path,
    );
    setState(() => attached.add(item));
    _listChanged(added: true);
    await _sendUp(item, files);
  }

  /// [item]'s file to the project's uploads, as a transfer: in the Transfers
  /// tab and the window's bar, and cancelled from either or from its ✕. One
  /// that fails stays on its chip, with Try again.
  Future<void> _sendUp(ComposerAttachment item, FileBrowser files) async {
    final name = item.name;
    final project = attachProject;
    // One the text already names goes up under that name, over what an
    // earlier way up may have left there.
    final again = item.mention != null;
    final leaf = again
        ? item.remotePath!.split('/').last
        : '${uploadStamp()}-${uploadFileName(name)}';
    final folder = uploadFolder(project);
    final relative = '.jeansh/uploads/$leaf';
    try {
      await transfers.run(
        name: name,
        host: attachHost,
        direction: TransferDirection.upload,
        work: (transfer) async {
          item.transfer = transfer;
          attachTick.poke();
          for (final dir in [
            folder.substring(0, folder.length - '/uploads'.length),
            folder,
          ]) {
            try {
              await files.makeDirectory(dir);
            } on FileBrowserException {
              // It is there already, or the upload says what is wrong.
            }
          }
          if (transfer.cancelling) throw FileBrowserException.cancelled;
          await files.upload(
            item.localPath!,
            '$folder/$leaf',
            replace: again,
            onProgress: transfer.report,
            cancel: transfer.cancelled,
          );
        },
      );
    } on Object catch (error) {
      // Taken out: nothing left to say it on. Its ✕ has answered for a send
      // that waited then, and one pressed since goes without it.
      if (!mounted || !attached.contains(item)) return;
      final cancelled =
          error is FileBrowserException &&
          error.fault == FileBrowserFault.cancelled;
      // A send waiting for it does not go without it.
      final held = attachGate.fail();
      if (cancelled) {
        setState(() => attached.remove(item));
        _listChanged();
        // Cancelled from the bar or the Transfers page, not at the box.
        if (held) {
          showToast(
            context,
            'Not sent: the upload of $name was cancelled.',
            type: TuiToastType.warning,
          );
        }
        return;
      }
      final why = error is FileBrowserException ? error.message : '$error';
      setState(() {
        item.uploading = false;
        item.error = why;
      });
      attachTick.poke();
      showToast(
        context,
        '$name was not uploaded: $why',
        type: TuiToastType.warning,
        duration: const Duration(seconds: 5),
      );
      return;
    }
    await _excludeUploads(project);
    // Taken out while it went up: not named in the text.
    if (!mounted || !attached.contains(item)) return;
    // Named before and its name since deleted: it goes with it.
    if (again && !attachText.text.contains(item.mention!)) {
      setState(() => attached.remove(item));
      _listChanged();
      return;
    }
    setState(() {
      item.uploading = false;
      item.mention = '@$relative';
      item.remotePath = relative;
    });
    attachTick.poke();
    if (!again) insertAtCaret('@$relative ');
  }

  static const _unreachable = 'The host is not connected.';

  void retryAttachment(ComposerAttachment item) {
    final files = attachFiles;
    if (files == null) {
      showToast(
        context,
        '${item.name} was not uploaded: the host is not connected.',
        type: TuiToastType.warning,
        duration: const Duration(seconds: 5),
      );
      return;
    }
    setState(() {
      item.error = null;
      item.uploading = true;
    });
    attachTick.poke();
    unawaited(attachGate.hold(() => _sendUp(item, files)));
  }

  /// The files go up again, the project being another one now: each stays
  /// named as it is, and a send waits for them.
  void reattachFiles() {
    final files = attachFiles;
    for (final (i, old) in attached.indexed) {
      // One that failed goes to the new project with its Try again.
      if (old.isPicture || old.localPath == null || old.error != null) continue;
      if (old.uploading) {
        if (old.transfer case final transfer?) transfers.cancel(transfer);
      }
      // Another object, so that what is left of the old way up touches no chip.
      final item = ComposerAttachment.file(
        name: old.name,
        size: old.size,
        mention: old.mention,
        uploading: true,
        localPath: old.localPath,
      )..remotePath = old.remotePath;
      attached[i] = item;
      if (files == null) {
        // Not in the new project's folder: said, with Try again.
        item
          ..uploading = false
          ..error = _unreachable;
      } else {
        unawaited(attachGate.hold(() => _sendUp(item, files)));
      }
    }
    setState(() {});
    attachTick.poke();
  }

  /// The first upload into a repository puts `.jeansh/` in its own
  /// .git/info/exclude, so uploads stay out of the Git panel and commits.
  /// Said nowhere if it fails: the upload is what was asked for.
  Future<void> _excludeUploads(String project) async {
    final run = attachRun;
    if (run == null || !_excluded.add(project)) return;
    try {
      await run(AgentCommands.exclude(project, '.jeansh/'));
    } on Object {
      _excluded.remove(project);
    }
  }

  void insertAtCaret(String insert, {bool spaced = true}) {
    final v = attachText.value;
    final sel = v.selection.isValid
        ? v.selection
        : TextSelection.collapsed(offset: v.text.length);
    final before = v.text.substring(0, sel.start);
    final apart =
        spaced && before.isNotEmpty && !RegExp(r'\s$').hasMatch(before);
    final text = '${apart ? ' ' : ''}$insert';
    attachText.value = TextEditingValue(
      text: v.text.replaceRange(sel.start, sel.end, text),
      selection: TextSelection.collapsed(offset: sel.start + text.length),
    );
  }

  void _removeAttachment(ComposerAttachment item) {
    // On its way up: stopped, and no part of it left on the host.
    if (item.uploading) {
      if (item.transfer case final transfer?) {
        attachGate.fail();
        transfers.cancel(transfer);
      }
    }
    if (item.loading) {
      attachGate.fail();
      item.drop();
    }
    setState(() => attached.remove(item));
    // Its name in the words goes first: what is told of the change reads them.
    if (item.isPicture) {
      final text = attachText.text;
      final m = RegExp('\\[image${item.number}\\] ?').firstMatch(text);
      if (m != null) {
        attachText.value = TextEditingValue(
          text: text.replaceRange(m.start, m.end, ''),
          selection: TextSelection.collapsed(offset: m.start),
        );
      }
      syncAttachTokens();
    } else if (item.mention case final token?) {
      final text = attachText.text;
      final at = text.indexOf(token);
      if (at >= 0) {
        final end = at + token.length;
        final cut = end < text.length && text[end] == ' ' ? end + 1 : end;
        attachText.value = TextEditingValue(
          text: text.replaceRange(at, cut, ''),
          selection: TextSelection.collapsed(offset: at),
        );
      }
    }
    _listChanged();
  }

  /// The chips of what is attached, for an [AttachStrip].
  List<AttachItem> attachItems() => [
    for (final a in attached)
      AttachItem(
        name: a.isPicture ? 'image${a.number}' : a.name,
        subtitle:
            a.error ??
            (a.loading
                ? 'Loading…'
                : a.isPicture
                ? [a.name, if (a.size case final s?) humanSize(s)].join(' · ')
                : [
                    if (a.size case final s?) humanSize(s),
                    fileTypeOf(a.name),
                  ].join(' · ')),
        loading: a.loading,
        failed: a.error != null,
        thumb: a.image?.bytes,
        uploading: a.uploading,
        transfer: a.transfer,
        onOpen: () => _preview(a),
        onRemove: () => _removeAttachment(a),
        onRetry: a.error != null && a.localPath != null
            ? () => retryAttachment(a)
            : null,
      ),
  ];

  /// A chip's preview: the picture, the file's text, or what it is.
  void _preview(ComposerAttachment item) {
    if (item.uploading || item.loading || item.error != null) return;
    final image = item.image;
    unawaited(
      showAttachmentPreview(
        context,
        AttachmentSource(
          name: item.name,
          size: item.size,
          imageBytes: image?.bytes,
          path: item.remotePath,
          loadText: item.localPath == null
              ? null
              : () => readLocalText(item.localPath!),
        ),
      ),
    );
  }

  /// On a desktop, files dropped on [child] are attached, as the button does.
  /// Only while it shows and nothing covers it, since a drop goes to every
  /// target enabled under the pointer.
  Widget attachDropTarget(Widget child, {bool enabled = true}) {
    if (!isDesktop) return child;
    final enable =
        enabled &&
        Visibility.of(context) &&
        !TuiCovered.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    return DropTarget(
      enable: enable,
      onDragEntered: (_) => setState(() => _dropping = true),
      onDragExited: (_) => setState(() => _dropping = false),
      onDragDone: _dropped,
      child: Stack(
        // The child keeps the size it would have had.
        fit: StackFit.passthrough,
        children: [
          child,
          if (_dropping && enable)
            const Positioned.fill(child: TuiDropHighlight()),
        ],
      ),
    );
  }

  /// [field] with a paste of a picture or a file attaching it.
  Widget attachPaste(Widget field) => Actions(
    actions: {PasteTextIntent: _PasteImageOrText(_pasteImage, attachGate.hold)},
    child: field,
  );
}

/// Paste in the box: a picture on the clipboard is attached, and the field's
/// own text paste happens only when there was none.
class _PasteImageOrText extends Action<PasteTextIntent> {
  _PasteImageOrText(this.take, this.hold);

  final Future<bool> Function() take;

  /// A send waits for a paste, a text one too.
  final Future<void> Function(Future<void> Function() work) hold;

  @override
  Object? invoke(PasteTextIntent intent) {
    final text = callingAction;
    unawaited(
      hold(() async {
        if (await take()) return;
        final pasted = text?.invoke(intent);
        if (pasted is Future) await pasted;
      }),
    );
    return null;
  }
}

class _Tick extends ChangeNotifier {
  void poke() => notifyListeners();
}
