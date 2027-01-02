import 'dart:async';
import 'dart:io' show FileSystemEntity, FileSystemEntityType;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm2/xterm.dart';

import '../files/file_browser.dart';
import '../files/transfers.dart';
import '../platform.dart';
import '../session/session_manager.dart' show SharedFile;
import 'ctrl_click.dart';
import 'key_bar.dart';
import 'magic_key.dart';
import 'mermaid_view.dart'
    show canShowMermaid, mermaidSource, showMermaidDialog;
import 'pane_menu.dart';
import 'right_click.dart';
import 'settings_page.dart';
import 'terminal_pane.dart';
import 'terminal_paste.dart';
import 'termul/tui_covered.dart';
import 'toast.dart';
import 'tui.dart';
import 'v2/shell_scope.dart';

/// Sends a file on this device to the host and answers its path there. The
/// session's own upload: a [LiveSession.uploadToTmp] with the file's name and
/// the transfer's progress and cancel.
typedef HostUpload = Future<String> Function(
  SharedFile file, {
  void Function(int sent, int total)? onProgress,
  Future<void>? cancel,
});

/// Everything around terminal panes that the main terminal page and the
/// terminal under an agent both do alike: the selection and the right-click
/// or long-press menu, a paste (a picture included) and a drop of files, a
/// Ctrl+tap on a link, the key bar and the magic key on a phone, and what an
/// armed modifier does to the keys.
///
/// It needs no [LiveSession]: what the host has — a way to type, to upload a
/// file, to open a web page or a path — comes in as callbacks, each optional
/// where a terminal can do without. The owner is a [State]: toasts and menus
/// are put over its context, and it is built again through [onChanged].
class TerminalPaneController {
  TerminalPaneController({
    required this.owner,
    required this.hostId,
    required this.hostName,
    required this.sendRaw,
    required this.pasteTerminal,
    required this.openWeb,
    this.upload,
    this.canUpload,
    this.openPath,
    this.download,
    this.canDownload,
    this.viaTmux,
    this.tabActions,
    this.clearHistory,
    this.onChanged,
    this.localMachine = false,
    this.grabsFocus = true,
  });

  /// The page or view this belongs to.
  final State owner;

  /// The host the panes run on, for what a program on it asks to do.
  final String hostId;
  final String hostName;

  /// Bytes to the host, as typed: no modifier is folded in.
  final void Function(String data) sendRaw;

  /// The terminal a dropped or uploaded file's path is pasted into.
  final Terminal Function() pasteTerminal;

  /// Opens a web address: in a tab beside the terminal, or the browser.
  final FutureOr<void> Function(Uri url) openWeb;

  /// Sends a file to the host; null where this terminal cannot.
  final HostUpload? upload;
  final bool Function()? canUpload;

  /// Opens a file or folder named in the terminal's output, from a Ctrl+tap
  /// or the menu; null where the terminal can open none.
  final Future<void> Function(LinkCandidate link, {List<String> longer})?
  openPath;

  /// Brings a file on the host down; null where there are none to reach.
  final Future<void> Function(String path)? download;
  final bool Function()? canDownload;

  /// Whether a paste goes through tmux, which brackets it from the pane's
  /// real mode: see [pastePath].
  final bool Function()? viaTmux;

  /// What a pane's menu can do with the tab around it, for a host with no
  /// [TabMenu] above it: the ADE dock's terminal.
  final TabActions? Function()? tabActions;

  /// What a tmux pane's own history needs asking for besides the terminal's.
  final void Function(Terminal terminal)? clearHistory;

  /// Asks the owner to build again.
  final VoidCallback? onChanged;

  /// The host is this machine, so a file dropped on it is pasted by its own
  /// path and not copied.
  final bool localMachine;

  /// False where a text field shares the screen: see
  /// [TerminalPaneView.grabsFocus].
  final bool grabsFocus;

  final keyBar = KeyBarController();

  /// Every terminal on screen, by the [Terminal] it shows — the shell's, or
  /// each tmux pane's — so what acts on all of them can reach each: a key
  /// sent letting go of a selection, Ctrl coming down underlining links.
  final _views = <Terminal, GlobalKey<TerminalPaneViewState>>{};
  bool _ctrlShown = false;

  /// The upload under way from here, which the bar along the terminal's
  /// bottom edge follows.
  Transfer? sending;

  /// Files are being dragged over the terminal, from the OS file manager.
  bool dropping = false;

  Iterable<TerminalPaneViewState> get views =>
      _views.values.map((key) => key.currentState).nonNulls;

  void _changed() {
    if (owner.mounted) onChanged?.call();
  }

  /// Called by the owner's `initState`.
  void init() {
    keyBar.addListener(syncCtrl);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  /// Called by the owner's `dispose`.
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    keyBar.dispose();
  }

  /// The terminals now on screen: any other is forgotten.
  void keepOnly(Set<Terminal> shown) =>
      _views.removeWhere((terminal, _) => !shown.contains(terminal));

  /// One terminal, wired to everything here.
  Widget paneView(
    Terminal terminal,
    TerminalStyle style, {
    required bool focused,
    bool autoResize = true,
    EdgeInsets? padding,
    required String where,
    (int, int) Function()? hostSize,
  }) => TerminalPaneView(
    key: _views.putIfAbsent(terminal, GlobalKey.new),
    terminal: terminal,
    textStyle: style,
    onEmit: send,
    onTap: _onTerminalTap,
    onContextMenu: _paneMenu,
    onImage: uploadFile,
    focused: focused,
    autoResize: autoResize,
    padding: padding,
    where: where,
    hostSize: hostSize,
    hostId: hostId,
    hostName: hostName,
    grabsFocus: grabsFocus,
  );

  /// Typing, from either keyboard, on its way out: armed key-bar modifiers are
  /// folded in, and a selection is let go, since a key sent means you are done
  /// reading it.
  String outgoing(String data) {
    letGo();
    return keyBar.applyModifiers(data);
  }

  /// The same for the keys the bar, the pad and the magic key send: an armed
  /// modifier folds into a key of one character, so ALT with the magic key's
  /// Enter is ESC CR, a new line, and CTRL with a symbol is its control code.
  void send(String data) {
    letGo();
    sendRaw(keyBar.applyToKey(data));
  }

  void letGo() {
    for (final view in views) {
      view.selection.clearSelection();
    }
  }

  /// Whether a tap now is a Ctrl+tap: CTRL latched on the bar, or the link
  /// key held on a hardware keyboard — which covers a mouse click with it
  /// too. That key is Ctrl on a phone, and on a desktop whichever Settings
  /// picked, ⌘ by default on a Mac: see [LinkModifierSetting]. The other one
  /// then opens nothing, and its click reaches the program as a click.
  bool get ctrl => keyBar.ctrl || linkModifier.chosen.isPressed;

  /// Only watches. The key still goes wherever it was going.
  bool _onHardwareKey(KeyEvent _) {
    syncCtrl();
    return false;
  }

  /// Underlines every link on every terminal on screen while Ctrl is down,
  /// and takes them away when it lifts or is used up.
  void syncCtrl() {
    final ctrl = this.ctrl;
    if (!owner.mounted || ctrl == _ctrlShown) return;
    _ctrlShown = ctrl;
    // The theme's accent, clear of the terminal's background in either
    // brightness.
    final color = Theme.of(owner.context).colorScheme.primary;
    for (final view in views) {
      view.showLinks(ctrl: ctrl, color: color);
    }
  }

  /// The key bar's keyboard button: the way back to the soft keyboard, which
  /// a tap on the terminal is not once a hardware key has shut it. The pane
  /// being typed into gets it, or the first one when none holds focus.
  void showKeyboard() {
    TerminalPaneViewState? target;
    for (final view in views) {
      target ??= view;
      if (view.hasFocus) target = view;
    }
    target?.showKeyboard();
  }

  /// Scrolls [terminal]'s view to [line] and selects `[start, end)` for find.
  void jumpToMatch(Terminal terminal, int line, int start, int end) =>
      _views[terminal]?.currentState?.jumpToLine(line, start, end);

  /// Clears any active find highlight selection in [terminal]'s view.
  void clearFind(Terminal terminal) =>
      _views[terminal]?.currentState?.clearFindSelection();

  /// Hands the typing to [terminal]'s pane, as a tap on it does; false where
  /// that pane is not on screen.
  bool typeInto(Terminal terminal) {
    final view = _views[terminal]?.currentState;
    view?.requestKeyboard();
    return view != null;
  }

  /// With Ctrl, opens the link under the tap and types nothing; without, asks
  /// for focus — and for the soft keyboard too, unless a hardware keyboard has
  /// typed, in which case reopening it would double the next key.
  ///
  /// An OSC 8 hyperlink under the tap comes first: the address its program
  /// gave it is what it means, where the text of its label is only what it
  /// shows. It is opened here rather than through xterm2's own
  /// `onHyperlinkTap`, which asks the hardware keyboard alone whether Ctrl is
  /// down and so would never hear the key bar's CTRL, the one a tablet with
  /// no keyboard has. Only ever on a Ctrl+tap: a hyperlink's address is
  /// hidden and was written by whatever program is running, so nothing opens
  /// one without being asked — and the selection menu's Copy link address
  /// shows where it goes first.
  void _onTerminalTap(TerminalPaneViewState view, CellOffset cell) {
    if (!ctrl) {
      view.requestKeyboard();
      return;
    }
    // Used up by the tap, link or not, the way a key uses it up.
    if (keyBar.ctrl) keyBar.toggleCtrl();
    final terminal = view.widget.terminal;
    final hyperlink = terminal.hyperlinkAt(cell);
    final link = hyperlink != null
        ? hyperlinkTarget(hyperlink)
        : linkAt(terminal.buffer, cell);
    if (link != null) {
      unawaited(
        openLink(
          link,
          // A path printed with bare spaces, as Claude Code shows a dropped
          // file: the link is its first word, the host says which longer
          // name is the file.
          longer: hyperlink != null
              ? const []
              : pathExtensions(terminal.buffer, cell),
        ),
      );
    }
  }

  /// A URL opens in a web page; a folder or a file is the owner's to open,
  /// and nothing happens where it can open none.
  Future<void> openLink(
    LinkCandidate link, {
    List<String> longer = const [],
  }) async {
    if (link.kind == LinkKind.url) {
      final url = Uri.tryParse(link.target);
      if (url != null) await openWeb(url);
      return;
    }
    await openPath?.call(link, longer: longer);
  }

  /// A desktop's right-click in [view]: iTerm2's pane menu, as far as Jeansh
  /// has its items (see [paneMenuEntries]), the tab's own among them.
  void _paneMenu(TerminalPaneViewState view, Offset at, CellOffset cell) {
    final context = owner.context;
    final terminal = view.widget.terminal;
    final range = view.selection.selection;
    final link =
        terminal.hyperlinkAt(cell) ??
        (range == null ? null : hyperlinkIn(terminal, range));
    final selected = range == null
        ? null
        : selectedText(terminal.buffer, range);
    void copy(String text, String said) {
      Clipboard.setData(ClipboardData(text: text));
      showToast(context, said, type: TuiToastType.success);
    }

    final download = this.download;
    final files = download != null && (canDownload?.call() ?? true);
    final buffer = terminal.buffer;
    // The Mermaid source the selection holds, where it can be drawn.
    final source = selected == null ? null : mermaidSource(selected);
    final diagram = source != null && canShowMermaid(source) ? source : null;
    showActionsAt(
      context,
      at,
      paneMenuEntries(
        context,
        at,
        PaneMenu(
          selected: selected,
          link: link,
          tab: TabMenu.of(context)?.actions?.call() ?? tabActions?.call(),
          copy: selected == null ? null : () => copy(selected, 'Copied'),
          paste: () => unawaited(view.paste()),
          copyLink: link == null ? null : () => copy(link, 'Copied $link'),
          openUrl: (url) => unawaited(Future.sync(() => openWeb(url))),
          open: (link) => unawaited(openLink(link)),
          download: files ? (path) => unawaited(download(path)) : null,
          showDiagram: diagram == null
              ? null
              : () => unawaited(showMermaidDialog(context, diagram)),
          selectAll: () => view.selection.setSelection(
            buffer.createAnchor(0, 0),
            buffer.createAnchor(terminal.viewWidth, buffer.height - 1),
          ),
          // What has scrolled off, here and, in a tmux pane, tmux's own:
          // CSI 3 J, as `clear` sends it.
          clearBuffer: () {
            terminal.write('\x1b[3J');
            clearHistory?.call(terminal);
          },
          // RIS, as `reset` sends it: on this side only, the program on the
          // host left as it is.
          reset: () => terminal.write('\x1bc'),
        ),
      ),
    );
  }

  /// Puts a file's path at the prompt the way a drop in iTerm2 does, with a
  /// trailing space so it is ready to be followed by arguments.
  ///
  /// As a paste when the program asked for bracketed paste: Claude Code
  /// turns a pasted image path into [Image #N], while typed keys stay text.
  /// The space goes inside the brackets — Claude trims it, a shell keeps it;
  /// outside, it lands before the chip, which Claude inserts only after
  /// reading the file. Otherwise typed.
  void pastePathAtPrompt(String path) => pastePath(
    pasteTerminal(),
    path,
    tmux: viaTmux?.call() ?? false,
    sendRaw: sendRaw,
  );

  /// A dropped path escaped as iTerm2 escapes one: a backslash before every
  /// character a shell would read. Measured on Claude Code 2.1.280, the
  /// escaped form pasted still becomes [Image #N] while a single-quoted one
  /// stays text — and a bracketed-paste shell (bash 5.1+) needs it escaped
  /// just as a plain one does.
  static String dropEscape(String path) =>
      path.replaceAllMapped(RegExp(r'[^A-Za-z0-9._/-]'), (m) => '\\${m[0]}');

  /// Files dropped from the OS file manager, one after another in order.
  ///
  /// A Mac or Linux Local shell runs on this machine, so the file's own path
  /// is pasted and nothing copied. Everywhere else — a host over SSH, a WSL
  /// distro, Windows' PowerShell — it goes through [uploadFile], as the
  /// paperclip's pick does, which says how it went itself.
  Future<void> dropped(DropDoneDetails details) async {
    dropping = false;
    _changed();
    final here =
        localMachine && defaultTargetPlatform != TargetPlatform.windows;
    final canUploadNow = upload != null && (canUpload?.call() ?? true);
    for (final item in details.files) {
      final path = item.path;
      final kind = FileSystemEntity.typeSync(path);
      if (here && path.runes.any((c) => c < 0x20 || c == 0x7f)) {
        // A backslash cannot make a newline or a CR in a name harmless at a
        // prompt that is not bracketed.
        if (owner.mounted) {
          showToast(
            owner.context,
            'Not pasted: the name holds a control character: ${item.name}',
            type: TuiToastType.warning,
          );
        }
      } else if (here && kind != FileSystemEntityType.notFound) {
        pastePathAtPrompt(dropEscape(path));
      } else if (kind == FileSystemEntityType.file && canUploadNow) {
        await uploadFile((path: path, name: item.name));
      } else if (owner.mounted) {
        showToast(
          owner.context,
          kind == FileSystemEntityType.directory
              ? 'A folder cannot be uploaded: ${item.name}'
              : 'Not a file on this computer: ${item.name}',
          type: TuiToastType.warning,
        );
      }
      if (!owner.mounted) return;
    }
  }

  /// Pick files, send each to `/tmp` on the host, then type each remote path
  /// at the prompt — so the next thing you write is a command that uses them.
  /// One at a time and in the order picked, as a share of several is, so the
  /// paths land on one line in that order.
  Future<void> attachFile() async {
    for (final file in await FilePicker.pickFiles()) {
      final localPath = file.path;
      // Something picked from a cloud provider has no filesystem path, and
      // nothing for SFTP to read.
      if (localPath == null) continue;
      await uploadFile((path: localPath, name: file.name));
    }
  }

  /// The one upload path: the paperclip, a paste, a drop and the share sheet
  /// all end here, so progress, the typed remote path and the error message
  /// cannot drift apart.
  Future<void> uploadFile(SharedFile file) async {
    if (!owner.mounted) return;
    final upload = this.upload;
    if (upload == null) {
      showToast(
        owner.context,
        'This terminal cannot send files to the host',
        type: TuiToastType.warning,
      );
      return;
    }

    try {
      final remotePath = await transfers.run(
        name: file.name,
        host: hostName,
        direction: TransferDirection.upload,
        work: (transfer) {
          sending = transfer;
          _changed();
          return upload(
            file,
            onProgress: transfer.report,
            cancel: transfer.cancelled,
          );
        },
      );

      // Its name is scrubbed to characters no shell reads, so typed bare.
      pastePathAtPrompt(remotePath);

      if (owner.mounted) {
        showToast(
          owner.context,
          'Uploaded to $remotePath',
          type: TuiToastType.success,
        );
      }
    } catch (error) {
      // Cancelled from the Transfers tab or the notification, which say so.
      final cancelled =
          error is FileBrowserException &&
          error.fault == FileBrowserFault.cancelled;
      if (owner.mounted && !cancelled) {
        showToast(
          owner.context,
          'Upload failed: $error',
          type: TuiToastType.error,
        );
      }
    } finally {
      sending = null;
      _changed();
    }
  }

  /// On a desktop, files dropped from the OS file manager: see [dropped].
  /// Only while this terminal is the one showing and nothing covers it, since
  /// the plugin hands a drop to every target enabled under the pointer, and
  /// the tabs' IndexedStack lays the hidden ones out right there.
  ///
  /// [enabled] is whether the host is there to take a file at all.
  Widget dropTarget(Widget child, {bool enabled = true}) {
    if (!isDesktop) return child;
    final context = owner.context;
    final enable =
        enabled &&
        Visibility.of(context) &&
        !TuiCovered.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    final theme = Theme.of(context);
    return DropTarget(
      enable: enable,
      onDragEntered: (_) {
        dropping = true;
        _changed();
      },
      onDragExited: (_) {
        dropping = false;
        _changed();
      },
      onDragDone: dropped,
      child: Stack(
        fit: StackFit.expand,
        children: [
          child,
          if (dropping && enable)
            IgnorePointer(
              child: DecoratedBox(
                key: const ValueKey('drop-highlight'),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.08),
                  border: Border.all(
                    color: theme.colorScheme.primary,
                    width: 2,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Along the terminal's bottom edge, just above the key bar, rather than
  /// in the bar's slot: growing the slot would shrink the terminal, and
  /// resize the shell once when an upload starts and again when it ends.
  /// Only the bar follows the transfer, a few times a second: the page is
  /// built again only as it starts and ends. Null with no upload under way.
  Widget? uploadBar() {
    final transfer = sending;
    if (transfer == null) return null;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: ListenableBuilder(
        listenable: transfers,
        builder: (_, _) => TuiProgressBar(value: transfer.fraction),
      ),
    );
  }

  /// The key bar, with the keys Settings arranged redrawn the moment they
  /// change there. [leading] are the owner's own buttons, ahead of ESC.
  Widget keyBarWidget({
    List<Widget> leading = const [],
    bool showKeys = true,
  }) => ValueListenableBuilder(
    valueListenable: keyBarSettings,
    builder: (context, _, _) => TerminalKeyBar(
      twoRows: KeyboardUp.of(context),
      controller: keyBar,
      terminal: pasteTerminal(),
      onEmit: send,
      showKeys: showKeys,
      compact: isDesktop,
      keys: keyBarSettings.keys,
      customKeys: keyBarSettings.customKeys,
      leading: leading,
    ),
  );

  /// The thumb's Enter key, floating over the terminal; a phone's alone.
  Widget magicKey() => MagicKey(terminal: pasteTerminal(), onEmit: send);
}
