import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart'
    show
        GestureBinding,
        kDoubleTapTouchSlop,
        kMiddleMouseButton,
        kPrimaryMouseButton,
        kSecondaryMouseButton,
        PointerDeviceKind,
        PointerEvent,
        PointerPanZoomStartEvent,
        PointerScrollEvent,
        PointerSignalEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm2/xterm.dart';

import '../windows/windows.dart' show WindowKey;
import '../platform.dart';
import '../session/clipboard_terminal.dart';
import '../session/session_manager.dart' show SharedFile;
import '../telemetry/app_log.dart' show appLog;
import '../telemetry/input_log.dart' show inputLog;
import '../terminal_prefs.dart';
import 'ctrl_click.dart';
import 'double_click.dart';
import 'key_bar.dart' show SwipeKeyPad;
import 'own_keys.dart';
import 'settings_page.dart';
import 'terminal_paste.dart';
import 'terminal_text_input.dart';
import 'text_size.dart';
import 'toast.dart';
import 'tui.dart';

/// The terminal's own mouse handler, telling the app log of each wheel
/// report it makes, at its SGR cell: see [TerminalPaneViewState._watchWheel].
class _WheelWatch implements TerminalMouseHandler {
  const _WheelWatch(this.inner);

  final TerminalMouseHandler? inner;

  @override
  String? call(TerminalMouseEvent event) {
    final out = inner?.call(event);
    if (out != null && event.button.isWheel) {
      inputLog.wheelSent(event.position.x + 1, event.position.y + 1);
    }
    return out;
  }
}

/// One terminal on the page, and what makes it usable by touch: the soft
/// keyboard's input, the swipe pad, and xterm2's view. A plain session shows
/// one; tmux shows one per pane, each with its own focus, scroll position and
/// selection.
/// How a mouse gesture holding the selection grows: by words from a double
/// click, by lines from a triple click, or from the end of one already made
/// by a click with Shift.
enum _Grain { word, line, extend }

/// The pane's selection. While a mouse gesture [owned] it — see
/// [TerminalPaneViewState._selectByClicks] — xterm2's own recognizers, which select
/// and clear on the same presses, are ignored, and only [own] changes it.
class PaneSelection extends TerminalController {
  PaneSelection({super.pointerInputs});

  bool owned = false;
  bool _own = false;

  void own(void Function() body) {
    _own = true;
    try {
      body();
    } finally {
      _own = false;
    }
  }

  @override
  void setSelection(CellAnchor base, CellAnchor extent, {SelectionMode? mode}) {
    if (owned && !_own) {
      base.dispose();
      extent.dispose();
      return;
    }
    super.setSelection(base, extent, mode: mode);
  }

  @override
  void clearSelection() {
    if (owned && !_own) return;
    super.clearSelection();
  }
}

class TerminalPaneView extends StatefulWidget {
  const TerminalPaneView({
    super.key,
    required this.terminal,
    required this.textStyle,
    required this.onEmit,
    required this.onTap,
    required this.onContextMenu,
    required this.onImage,
    required this.focused,
    this.autoResize = true,
    this.padding,
    required this.where,
    this.hostSize,
    required this.hostId,
    required this.hostName,
    this.grabsFocus = true,
  });

  /// False where a text field shares the screen with the terminal, an
  /// agent's composer above its terminal: the pane then never takes the
  /// typing from a field that holds it — not when it comes into view, nor
  /// when the window comes back to the front — and is typed into only once
  /// tapped.
  final bool grabsFocus;

  /// The host this pane runs on, for what a program on it asks to do.
  final String hostId;
  final String hostName;

  final Terminal terminal;
  final TerminalStyle textStyle;
  final void Function(String data) onEmit;
  final void Function(TerminalPaneViewState view, CellOffset cell) onTap;

  /// A desktop's right-click on the pane: the page's own menu, see
  /// [_TerminalPageState._paneMenu].
  final void Function(TerminalPaneViewState view, Offset at, CellOffset cell)
  onContextMenu;

  /// Sends a pasted picture to the host and types its path at the prompt: the
  /// page's own upload, the paperclip's and the share sheet's.
  final Future<void> Function(SharedFile image) onImage;

  /// Whether keystrokes go here. Only such a view takes focus, and with it
  /// the soft keyboard.
  final bool focused;

  /// False for a tmux pane: tmux sizes its terminal, not the view.
  final bool autoResize;

  final EdgeInsets? padding;

  /// The app log's name for this view, `session 1 pane %0`: never a host.
  final String where;

  /// The size tmux holds for this pane, in cells, as columns and rows; null
  /// for a plain shell, whose size is this terminal's own.
  final (int, int) Function()? hostSize;

  @override
  State<TerminalPaneView> createState() => TerminalPaneViewState();
}

class TerminalPaneViewState extends State<TerminalPaneView>
    with WidgetsBindingObserver {
  /// Shared with the terminal view below it, which is what holds focus.
  final _focusNode = FocusNode();
  final _scrollController = ScrollController();
  final _inputKey = GlobalKey<TerminalTextInputState>();
  final _viewKey = GlobalKey<TerminalViewState>();

  /// Shared by the terminal view, which paints the selection, and the pad,
  /// which makes it by touch. It also carries the underlines Ctrl puts under
  /// every link, and keeps a Ctrl+tap from a program that reads the mouse.
  /// What xterm2 itself sends a program that reads the mouse: see
  /// [_pointerInputs].
  final selection = PaneSelection(pointerInputs: _pointerInputs(false));

  /// A press [_mouseDown] sent and whose release has not gone yet, with where
  /// the pointer last was: xterm2 sends the moves between them.
  bool get _holding => (_tracked?.pointer ?? -1) != -1;
  List<TerminalUnderline> _underlines = const [];

  @override
  void initState() {
    super.initState();
    // A pane born focused — tmux focuses the one a split makes — takes focus
    // from the pane that had it, which autofocus alone would leave alone.
    // Not where a field shares the screen: it has had its autofocus by then
    // or not, and the terminal is typed into once tapped.
    if (widget.grabsFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _followFocus());
    }
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    FocusManager.instance.addListener(_onFocusMoved);
    WidgetsBinding.instance.addObserver(this);
    // Before the view's own, which it would otherwise put there itself: see
    // [_programCopied].
    widget.terminal.onClipboardStore = _programCopied;
    _watchWheel(widget.terminal);
  }

  /// What [_watchWheel] put on the terminal, taken off when this view lets
  /// it go.
  _WheelWatch? _watching;

  /// Counts the wheel reports that really leave for the program, and where,
  /// into the app log's scroll line: see [InputLog.wheelSent]. The line's
  /// route alone said "program as wheel" while nothing was sent (JEANSH-H).
  void _watchWheel(Terminal terminal) {
    final watch = _WheelWatch(terminal.mouseHandler);
    terminal.mouseHandler = _watching = watch;
  }

  void _unwatchWheel(Terminal terminal) {
    final watch = _watching;
    if (watch != null && terminal.mouseHandler == watch) {
      terminal.mouseHandler = watch.inner;
    }
  }

  @override
  void didUpdateWidget(TerminalPaneView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.terminal != widget.terminal) {
      _letGoOfClipboard(oldWidget.terminal);
      widget.terminal.onClipboardStore = _programCopied;
      _unwatchWheel(oldWidget.terminal);
      _watchWheel(widget.terminal);
    }
    if (!oldWidget.focused) {
      // A pane that yields to a field reads what has the focus, which may be
      // a widget this very build takes away (the row of a terminal closed
      // from the keyboard): after the frame, then.
      widget.grabsFocus
          ? _followFocus()
          : WidgetsBinding.instance.addPostFrameCallback((_) => _followFocus());
    }
  }

  /// A pane going away mid-drag — its tab closed, its tmux pane gone — still
  /// lets the button go for the program, or Claude Code would go on dragging.
  /// Here rather than in [dispose], which runs once the terminal view below
  /// is gone and nothing can be sent through it; and from where the pointer
  /// was last, the render object being detached by now.
  @override
  void deactivate() {
    final tracked = _tracked;
    if (tracked != null && _holding) {
      _sendAt(tracked.button, TerminalMouseButtonState.up, tracked.at);
      _tracked = null;
      selection.setPointerInputs(_pointerInputs(false));
    }
    super.deactivate();
  }

  @override
  void dispose() {
    _letGoOfClipboard(widget.terminal);
    _unwatchWheel(widget.terminal);
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    FocusManager.instance.removeListener(_onFocusMoved);
    WidgetsBinding.instance.removeObserver(this);
    _turns?.removeListener(_onTurn);
    _focusNode.dispose();
    _scrollController.dispose();
    // Takes the underlines with it.
    selection.dispose();
    super.dispose();
  }

  /// There must always be exactly one live input path — [TerminalTextInput]'s
  /// IME connection or this pane's focused hardware keys — and never zero.
  ///
  /// The connection is shut for good once a hardware keyboard has typed, so
  /// focus is then the whole of it, and focus can fall into a hole: Flutter
  /// parks it on the enclosing scope, handing it to no one, whenever a
  /// focused node goes away, and a page that does not put it back leaves the
  /// terminal quietly unable to type. The user's only way out is to switch to
  /// another app and come back, which makes the platform hand the focus over
  /// again.
  ///
  /// A hardware key is seen here whether this pane has focus or not, and
  /// [HardwareKeyboard]'s handlers run before the focus chain is dispatched,
  /// so taking the focus back now lands this very key rather than the one
  /// after it.
  ///
  /// Only when the focus is parked on this pane's own scope: a dialog, a
  /// bottom sheet or the files drawer holds its own scope while it is open,
  /// and a field being typed into is a node rather than a scope, so neither
  /// is taken from. Watches only — the key still goes where it was going.
  bool _onHardwareKey(KeyEvent event) {
    // Not for a pane that leaves the typing to the page's own box (the agent
    // dock): there a focus parked on the scope is a box not yet chosen, and
    // taking it would leave nothing for the typing to go to but this.
    if (widget.grabsFocus &&
        _shown == true &&
        FocusManager.instance.primaryFocus == _focusNode.enclosingScope) {
      _followFocus(keyboard: false);
      // The pending change would otherwise be applied in a microtask, long
      // after this key has been dispatched into the hole.
      FocusManager.instance.applyFocusChangesIfNeeded();
    }
    return false;
  }

  /// The same hole, filled as focus falls into it rather than at the next
  /// key: a tab group's pane given focus hands it to its own scope, which
  /// gives it to no one, and a menu opened from the pane then gave it back to
  /// the scope as it closed.
  void _onFocusMoved() {
    if (widget.grabsFocus &&
        _shown == true &&
        FocusManager.instance.primaryFocus == _focusNode.enclosingScope) {
      _followFocus(keyboard: false);
    }
  }

  /// Every paste into this pane, however it was asked for: the selection
  /// toolbar's Paste, and a hardware Ctrl+V, which xterm2 would otherwise
  /// answer itself with text alone.
  ///
  /// An image goes to the host as a file and its remote path is typed at the
  /// prompt, since a byte stream has nothing to do with a picture and a
  /// program on the host cannot see the tablet's clipboard. The upload says
  /// its own piece; a clipboard that cannot be taken, or that holds nothing
  /// this can use, is said here — a paste must never look like nothing
  /// happened.
  Future<void> paste() async {
    try {
      await pasteIntoTerminal(
        widget.terminal,
        upload: widget.onImage,
        onNothing: _say,
      );
    } on PlatformException catch (error) {
      _say(error.message ?? 'That picture could not be pasted');
    }
  }

  /// A picture the soft keyboard committed — Gboard's clipboard strip — which
  /// arrives as bytes rather than through the clipboard.
  Future<void> _pasteContent(KeyboardInsertedContent content) async {
    try {
      final image = await insertedImage(content);
      if (image != null) await widget.onImage(image);
    } on PlatformException catch (error) {
      _say(error.message ?? 'That picture could not be pasted');
    }
  }

  void _say(String message) {
    if (!mounted) return;
    showToast(context, message, type: TuiToastType.warning);
  }

  void _letGoOfClipboard(Terminal terminal) {
    if (terminal.onClipboardStore == _programCopied) {
      terminal.onClipboardStore = null;
    }
  }

  /// A program on the host copying — Claude Code's `/copy`, a yank in vim or
  /// tmux — with OSC 52 or the iTerm2 and kitty ways of saying it: see
  /// [ClipboardTerminal]. Only the terminal being typed into may, as xterm2's
  /// own rule has it, so a program in a tab out of sight cannot fill the
  /// clipboard, and it never happens without a word.
  void _programCopied(String _, String text) {
    if (!mounted || !_focusNode.hasFocus || text.isEmpty) return;
    // iTerm2's CopyToClipboard takes whatever is printed until its EndCopy,
    // which [ClipboardTerminal] never sees.
    final bytes = utf8.encode(text).length;
    if (bytes > maxClipboardBytes) return;
    switch (clipboardWrite.forHost(widget.hostId)) {
      case ClipboardWrite.never:
        appLog.add('program clipboard write refused by setting');
      case ClipboardWrite.always:
        _putProgramCopy(text);
      case ClipboardWrite.ask:
        // One question at a time: a program that copies in a loop would
        // otherwise stack a dialog for every line.
        if (_askingCopy) return;
        unawaited(_askProgramCopy(widget.hostId, widget.hostName, text, bytes));
    }
  }

  bool _askingCopy = false;

  void _putProgramCopy(String text) {
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    showToast(context, 'Copied from the terminal', type: TuiToastType.success);
  }

  /// Names the host and the size, and never the text.
  Future<void> _askProgramCopy(
    String hostId,
    String hostName,
    String text,
    int bytes,
  ) async {
    _askingCopy = true;
    final answer = await showDialog<_CopyAnswer>(
      context: context,
      builder: (ctx) => TuiDialog(
        title: 'Copy to the clipboard?',
        message:
            'A program on $hostName wants to put ${_sizeOf(bytes)} on this '
            'device\'s clipboard.',
        actions: [
          TuiButton(
            label: 'Deny',
            variant: TuiButtonVariant.secondary,
            onPressed: () => Navigator.pop(ctx, _CopyAnswer.deny),
          ),
          TuiButton(
            label: 'Always for this host',
            variant: TuiButtonVariant.secondary,
            onPressed: () => Navigator.pop(ctx, _CopyAnswer.always),
          ),
          TuiButton(
            label: 'Allow',
            variant: TuiButtonVariant.primary,
            onPressed: () => Navigator.pop(ctx, _CopyAnswer.allow),
          ),
        ],
      ),
    );
    _askingCopy = false;
    if (answer == _CopyAnswer.always) await clipboardWrite.trust(hostId);
    if (!mounted || answer == null || answer == _CopyAnswer.deny) return;
    _putProgramCopy(text);
  }

  static String _sizeOf(int bytes) => bytes < 1024
      ? '$bytes bytes'
      : '${(bytes / 1024).toStringAsFixed(bytes < 10240 ? 1 : 0)} KB';

  /// The selection as the mouse button went down, to tell one the mouse has
  /// just made from one that was there already: see [_mouseUp].
  BufferRange? _selectionAtDown;

  void _mouseDown(PointerDownEvent event) {
    // A press is a choice: the typing is this terminal's, even from a box
    // that had it, and even where it did not bring the keyboard by itself. A
    // pane that grabs focus has it from its own rescue.
    if (!widget.grabsFocus && !_focusNode.hasFocus) {
      _focusNode.requestFocus();
      _focusNode.consumeKeyboardToken();
      FocusManager.instance.applyFocusChangesIfNeeded();
    }
    _rightDown(event);
    // A press while a gesture is still held means its up never came — the
    // window blurred mid-drag — whatever the press is: a right click, or a
    // left one a program tracking the mouse keeps from [_selectByClicks].
    if (_gesture?.device == event.device) _endGesture();
    // A second pointer — a touchscreen, a pen — must not lose the held
    // press its release: the program would drag for ever.
    if (_holding) return;
    _tracked = null;
    if (event.kind != PointerDeviceKind.mouse) return;
    _selectionAtDown = selection.selection;
    final button = switch (event.buttons) {
      kPrimaryMouseButton => TerminalMouseButton.left,
      // The right button is Jeansh's, for its menu: see [_contextMenu].
      kMiddleMouseButton => TerminalMouseButton.middle,
      _ => null,
    };
    if (button == TerminalMouseButton.left && !_tracksDrags) {
      _selectByClicks(event);
    }
    if (button == null || !_tracksDrags) return;
    if (_send(button, TerminalMouseButtonState.down, event.position)) {
      _tracked = (
        pointer: event.pointer,
        button: button,
        at: _local(event.position),
      );
      selection.setPointerInputs(_pointerInputs(true));
    }
  }

  /// Clicks in a row on one spot, and the last of them.
  int _clicks = 0;
  PointerDownEvent? _clickDown;

  /// The mouse gesture that owns [selection] until its button comes up: the
  /// pointer, where it began, and how it selects.
  ({int pointer, int device, Offset anchor, _Grain grain, BufferRange? base})?
  _gesture;

  /// A double click selects the word under the pointer, a triple click its
  /// line, and a drag held from that click goes on word by word, line by
  /// line, as Terminal.app's and iTerm2's do. A click with Shift held
  /// extends the selection already there to the cell clicked, and a drag
  /// from it moves that end.
  ///
  /// xterm2 does this itself only while its tap recognizer wins: its press
  /// becomes a tap down after 100 ms, so a drag begun sooner never selects
  /// the word, and one begun later has its word replaced by a selection of
  /// characters from the press, `selectCharacters`. So the clicks are
  /// counted here, on the pointer events, which always arrive, and
  /// [selection] ignores xterm2 until the button is up.
  ///
  /// For the mouse, wherever there is one: a program tracking drags (see
  /// [_tracksDrags], desktop alone) keeps the clicks for itself, so a mouse
  /// on Android is counted too, a touch never.
  void _selectByClicks(PointerDownEvent event) {
    _endGesture();
    final render = _viewKey.currentState?.renderTerminal;
    if (render == null || _ctrlArmed) return;
    final last = _clickDown;
    _clickDown = event;
    final again =
        last != null &&
        isDoubleClick(
          last,
          event,
          within: mouseDoubleClickTime,
          slop: kDoubleTapTouchSlop,
        );
    _clicks = again ? math.min(_clicks + 1, 3) : 1;

    final anchor = render.globalToLocal(event.position);
    final base = selection.selection?.normalized;
    if (_clicks >= 2) {
      final grain = _clicks == 2 ? _Grain.word : _Grain.line;
      _gesture = (
        pointer: event.pointer,
        device: event.device,
        anchor: anchor,
        grain: grain,
        base: null,
      );
      selection.owned = true;
      _selectTo(anchor);
    } else if (HardwareKeyboard.instance.isShiftPressed && base != null) {
      _gesture = (
        pointer: event.pointer,
        device: event.device,
        anchor: anchor,
        grain: _Grain.extend,
        base: base,
      );
      selection.owned = true;
      _selectTo(anchor);
    }
  }

  void _selectTo(Offset to) {
    final gesture = _gesture;
    final render = _viewKey.currentState?.renderTerminal;
    if (gesture == null || render == null) return;
    selection.own(() {
      switch (gesture.grain) {
        case _Grain.word:
          render.selectWord(gesture.anchor, to);
        case _Grain.line:
          render.selectLine(gesture.anchor, to);
        case _Grain.extend:
          final base = gesture.base!;
          final target = render.getCellOffset(to);
          final cell = target.isAfterOrSame(base.end)
              ? CellOffset(target.x + 1, target.y)
              : target;
          final range = base.extend(cell);
          final buffer = widget.terminal.buffer;
          selection.setSelection(
            buffer.createAnchorFromOffset(range.begin),
            buffer.createAnchorFromOffset(range.end),
          );
      }
    });
  }

  void _gestureMove(PointerMoveEvent event) {
    if (_gesture?.pointer != event.pointer) return;
    _selectTo(_local(event.position));
  }

  /// The pointer hovering means no button is down, so a gesture still held
  /// is one whose up never came — the window blurred mid-drag, or the
  /// platform dropped it — and [selection] would go on ignoring everything
  /// but the gesture. A drag always has its button down and never hovers.
  /// Only the device that began the gesture counts: a pen or a second mouse
  /// hovering over the pane says nothing of this one's button.
  ///
  /// This, and not a focus or an app lifecycle change, which a click itself
  /// can bring on: on a Mac the first click that activates the window did,
  /// and ended the gesture it began.
  void _gestureHover(PointerHoverEvent event) {
    if (_gesture?.device == event.device) _endGesture();
  }

  /// Gives [selection] back to xterm2 once the tap that ends the gesture has
  /// been dealt with: its tap down, which clears a selection, can come in
  /// the same dispatch as the button going up.
  void _gestureUp(PointerEvent event) {
    if (_gesture?.pointer != event.pointer) return;
    _gesture = null;
    scheduleMicrotask(() => selection.owned = false);
  }

  void _endGesture() {
    _gesture = null;
    selection.owned = false;
  }

  /// The press a program tracking drags has been sent, until its release:
  /// its pointer, -1 once released, its button, and where it last was, in
  /// the terminal's own coordinates.
  ({int pointer, TerminalMouseButton button, Offset at})? _tracked;

  void _trackedMove(PointerMoveEvent event) {
    final tracked = _tracked;
    if (tracked == null || tracked.pointer != event.pointer) return;
    _tracked = (
      pointer: tracked.pointer,
      button: tracked.button,
      at: _local(event.position),
    );
  }

  /// Whether a program has asked for the mouse's drags — button-event
  /// tracking (1002) or any-event (1003), as Claude Code's fullscreen view,
  /// vim and tmux with its mouse on do — and so gets the press, every move
  /// with the button held and the release, as xterm and iTerm2 send them:
  /// the program selects, and Claude Code copies its selection itself.
  /// xterm2 draws no selection meanwhile, and sends the moves itself.
  ///
  /// Shift keeps the drag for the terminal's own selection and copy on
  /// select, unless the program asked for Shift too; an armed Ctrl keeps it
  /// too. A desktop's mouse alone: a finger still scrolls.
  bool get _tracksDrags {
    if (!isDesktop || _ctrlArmed) return false;
    final terminal = widget.terminal;
    if (HardwareKeyboard.instance.isShiftPressed &&
        !terminal.mouseShiftCaptureMode) {
      return false;
    }
    return switch (terminal.mouseMode) {
      MouseMode.upDownScrollDrag || MouseMode.upDownScrollMove => true,
      _ => false,
    };
  }

  /// One mouse report at [global], with the keys held now. Answers whether
  /// the program reads the mouse at all.
  bool _send(
    TerminalMouseButton button,
    TerminalMouseButtonState state,
    Offset global,
  ) => _sendAt(button, state, _local(global));

  Offset _local(Offset global) =>
      _viewKey.currentState?.renderTerminal.globalToLocal(global) ?? global;

  bool _sendAt(
    TerminalMouseButton button,
    TerminalMouseButtonState state,
    Offset local,
  ) {
    final render = _viewKey.currentState?.renderTerminal;
    if (render == null) return false;
    final keys = HardwareKeyboard.instance;
    return render.mouseEvent(
      button,
      state,
      local,
      modifiers: TerminalMouseModifiers(
        shift: keys.isShiftPressed,
        alt: keys.isAltPressed,
        control: keys.isControlPressed,
      ),
    );
  }

  /// The release of a press [_mouseDown] sent, wherever the pointer went —
  /// or a cancel, which a program hears as a release too, never as a button
  /// left down.
  void _trackedUp(PointerEvent event) {
    final tracked = _tracked;
    if (tracked == null || tracked.pointer != event.pointer) return;
    _send(tracked.button, TerminalMouseButtonState.up, event.position);
    // Kept until the next press, so the tap this gesture also makes does
    // not send it again: see [_click].
    _tracked = (pointer: -1, button: tracked.button, at: tracked.at);
    selection.setPointerInputs(_pointerInputs(false));
  }

  /// A trackpad's scroll, which a Mac sends as a pan and not as a wheel,
  /// made to land where the pointer is.
  ///
  /// For a program that reads the mouse — Claude Code's fullscreen view, vim,
  /// less, a program in a tmux pane — xterm2 turns the scroll into wheel
  /// events at the cell it last saw the pointer on, and it looks for that
  /// only in a press or a wheel. A trackpad's pan is neither, so its wheel
  /// events went to wherever the last click was: after a click in Claude
  /// Code's prompt, on the prompt, which does not scroll, so scrolling did
  /// nothing until the next mouse wheel. Claude Code aims a wheel at the
  /// element under its cell, as a browser does.
  ///
  /// So the pan's start is handed on as a wheel that moves nothing, which
  /// xterm2 takes the place from and every scroll view ignores.
  // ponytail: a synthetic event, since the place is private to xterm2's
  // TerminalScrollGestureHandler; retire this once it listens to
  // onPointerPanZoomStart itself.
  void _trackpadDown(PointerPanZoomStartEvent event) {
    GestureBinding.instance.handlePointerEvent(
      PointerScrollEvent(
        viewId: event.viewId,
        timeStamp: event.timeStamp,
        kind: event.kind,
        device: event.device,
        position: event.position,
      ),
    );
  }

  /// On a desktop, what the mouse has just selected — a drag, a double
  /// click's word, a triple click's line — goes to the clipboard as the
  /// button comes up: iTerm2's habit. A program that tracks drags, Claude
  /// Code's fullscreen view among them, selects and copies for itself, and
  /// Shift+drag still selects here.
  ///
  /// Only a selection the mouse made, never one already there or one the
  /// app made. Looked at once the up has been dealt with, since xterm2
  /// selects a double click's word in the same up, after this has heard it.
  /// The text is what every other copy takes: see [selectedText].
  void _mouseUp(PointerUpEvent event) {
    _rightUp(event);
    _gestureUp(event);
    _trackedUp(event);
    if (_tracked != null) {
      // The program selects: a double or triple click's word or line, which
      // xterm2 selects whatever the program asked for, would only lie over
      // the program's own.
      scheduleMicrotask(() {
        if (mounted) selection.clearSelection();
      });
      return;
    }
    if (!isDesktop ||
        event.kind != PointerDeviceKind.mouse ||
        !copyOnSelect.value) {
      return;
    }
    final before = _selectionAtDown;
    scheduleMicrotask(() {
      final range = selection.selection;
      if (!mounted || range == null || range == before) return;
      final text = selectedText(widget.terminal.buffer, range);
      if (text.trim().isEmpty) return;
      unawaited(Clipboard.setData(ClipboardData(text: text)));
      showToast(context, 'Copied', type: TuiToastType.success);
    });
  }

  /// Ctrl+V — ⌘V on an Apple platform — before xterm2's own paste shortcut
  /// sees it, that one reading text and nothing else. Every other key is left
  /// exactly as it was.
  ///
  /// A held Ctrl+V pastes once. Android repeats a held key about 20 times a
  /// second, and each repeat is a [KeyRepeatEvent] rather than a
  /// [KeyDownEvent]; those used to fall past this to xterm2's own shortcut,
  /// whose [SingleActivator] takes repeats, so half a second of holding the
  /// key ran three more clipboard reads — visible in the tablet's log as three
  /// "Clipboard text was unable to be received from content URI" in 100 ms.
  /// They are claimed here and dropped instead: one press is one paste, and a
  /// picture is never uploaded again and again because a thumb stayed down.
  KeyEventResult _onPasteChord(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || event.logicalKey != LogicalKeyboardKey.keyV) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    // The same combination xterm2's own activator takes, so nothing that used
    // to reach the shell — ^V, Ctrl+Shift+V — stops reaching it.
    if (keys.isShiftPressed || keys.isAltPressed) return KeyEventResult.ignored;
    final chord = switch (defaultTargetPlatform) {
      TargetPlatform.iOS || TargetPlatform.macOS => keys.isMetaPressed,
      _ => keys.isControlPressed && !keys.isMetaPressed,
    };
    if (!chord) return KeyEventResult.ignored;
    if (event is KeyDownEvent) unawaited(paste());
    return KeyEventResult.handled;
  }

  /// Whether the right button's press now under way is being kept from a
  /// program that reads the mouse, and what the controller said before.
  bool? _heldRight;

  /// A desktop's right-click, where a phone would long-press, opens the
  /// pane's menu (see [_TerminalPageState._paneMenu]) whatever the program
  /// asked for, as iTerm2's does: Claude Code reads the mouse, and its users
  /// want the menu. So a plain right press is kept from the program here,
  /// before xterm2 offers it one.
  ///
  /// Shift+right-click is the program's instead, when it reads the mouse.
  /// xterm2 already keeps a shifted click from the program, so it lands here,
  /// and is handed over as the plain click it was meant to be.
  void _rightDown(PointerDownEvent event) {
    if (!isDesktop ||
        event.kind != PointerDeviceKind.mouse ||
        event.buttons != kSecondaryMouseButton ||
        HardwareKeyboard.instance.isShiftPressed) {
      return;
    }
    _heldRight ??= selection.suspendedPointerInputs;
    selection.setSuspendPointerInput(true);
  }

  /// Gives the program the mouse back once the click has gone where it was
  /// going: the tap's own callback runs as the gesture arena sweeps, after
  /// this pointer's Listeners have heard the button come up.
  void _rightUp(PointerEvent event) {
    final held = _heldRight;
    if (held == null) return;
    scheduleMicrotask(() {
      if (_heldRight == null) return;
      _heldRight = null;
      selection.setSuspendPointerInput(held);
    });
  }

  /// Gives the program the mouse back when [event] shows the right button
  /// is up although its release never came: the pointer hovering, a wheel or
  /// a trackpad's scroll with the button not held. Without it a release lost
  /// to a window that lost focus kept the wheel from the program — Claude
  /// Code would not scroll while PageUp still did — until the next
  /// right-click.
  void _rightLost(PointerEvent event) {
    final held = _heldRight;
    if (held == null || event.buttons & kSecondaryMouseButton != 0) return;
    _heldRight = null;
    selection.setSuspendPointerInput(held);
  }

  /// The wheel or a trackpad's scroll over this pane, and where xterm2 sends
  /// it, in the app log: never the terminal's text, only the route.
  void _noteScroll(String device) {
    final terminal = widget.terminal;
    final String to;
    if (!terminal.isUsingAltBuffer && !terminal.mouseMode.reportScroll) {
      to = 'scrollback';
    } else if (selection.suspendedPointerInputs ||
        !selection.pointerInput.inputs.contains(PointerInput.scroll)) {
      to = 'held from the program';
    } else if (terminal.mouseMode.reportScroll) {
      to = 'program as wheel';
    } else {
      to = 'program as arrows';
    }
    final grid = (terminal.viewWidth, terminal.viewHeight);
    final host = widget.hostSize?.call();
    String size((int, int) s) => '${s.$1}x${s.$2}';
    final sizes = host == null
        ? size(grid)
        : '${size(grid)}, tmux ${size(host)}';
    // Once when they part, and not again until they agree: a wheel aimed by
    // this grid lands elsewhere in tmux's pane.
    final apart = host != null && host != grid;
    if (apart && !_sizesApart) {
      appLog.warn(
        'scroll: ${widget.where} grid ${size(grid)} differs from '
        'tmux ${size(host)}',
      );
    }
    _sizesApart = apart;
    inputLog.scroll('$device → $to (${widget.where}, grid $sizes)');
  }

  /// Whether the last scroll found this grid and tmux's pane apart: see
  /// [_noteScroll].
  bool _sizesApart = false;

  void _signal(PointerSignalEvent event) {
    UiZoomWheel.keep(event);
    // The trackpad's own stand-in for a press, which moves nothing.
    if (event is! PointerScrollEvent || event.scrollDelta == Offset.zero) {
      return;
    }
    _rightLost(event);
    _noteScroll('wheel');
  }

  void _contextMenu(TapUpDetails details, CellOffset cell) {
    // A plain right-click; Shift+right goes to the program.
    final terminal = widget.terminal;
    if (HardwareKeyboard.instance.isShiftPressed &&
        terminal.mouseMode != MouseMode.none) {
      for (final state in [
        TerminalMouseButtonState.down,
        TerminalMouseButtonState.up,
      ]) {
        terminal.mouseInput(TerminalMouseButton.right, state, cell);
      }
      return;
    }
    widget.onContextMenu(this, details.globalPosition, cell);
  }

  /// Ctrl+Shift+C — ⌘C on an Apple platform — before xterm2's own copy
  /// shortcut, which reads the selection through `Buffer.getText` and so
  /// glues together words a program spaced with cursor moves: see
  /// [selectedText]. The same combination xterm2's activator takes, and like
  /// it, claimed with nothing selected too.
  KeyEventResult _onCopyChord(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || event.logicalKey != LogicalKeyboardKey.keyC) {
      return _onPasteChord(node, event);
    }
    final keys = HardwareKeyboard.instance;
    final chord = switch (defaultTargetPlatform) {
      TargetPlatform.iOS || TargetPlatform.macOS =>
        keys.isMetaPressed &&
            !keys.isControlPressed &&
            !keys.isShiftPressed &&
            !keys.isAltPressed,
      _ =>
        keys.isControlPressed &&
            keys.isShiftPressed &&
            !keys.isAltPressed &&
            !keys.isMetaPressed,
    };
    if (!chord) return KeyEventResult.ignored;
    final range = selection.selection;
    if (event is KeyDownEvent && range != null) {
      unawaited(
        Clipboard.setData(
          ClipboardData(text: selectedText(widget.terminal.buffer, range)),
        ),
      );
    }
    return KeyEventResult.handled;
  }

  /// Whether the tabs were showing this pane when it last looked; null until
  /// its first look.
  bool? _shown;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Back on screen after another tab, typing comes back here. The tabs'
    // IndexedStack says which page is showing. Only on the way back: a tab
    // built on screen has autofocus, and raises the keyboard as a new shell
    // always has. After the frame, so a page leaving the screen in the same
    // build cannot take the focus back off it.
    final shown = Visibility.of(context);
    if (shown && _shown == false) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _followFocus(keyboard: false),
      );
    }
    _shown = shown;
    // Flutter keeps one focus for every window: when this window becomes the
    // key one, typing has to come here, or it goes on landing in the
    // terminal of the window the user just left. Not over a dialog or menu
    // of this window, which hold the focus on purpose.
    final key = WindowKey.of(context);
    if (key && _windowKey == false && shown) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
          final held = _focusNode.hasFocus;
          _followFocus(keyboard: false);
          appLog.add(
            'focus: window turned key, the terminal '
            '${held ? 'already had' : 'asked for'} the typing',
          );
        }
      });
    }
    _windowKey = key;
    final holder = WindowKey.maybeOf(context);
    if (holder?.turns != _turns) {
      _turns?.removeListener(_onTurn);
      _turns = holder?.turns;
      _turns?.addListener(_onTurn);
      _liveKey = holder?.isKeyNow?.call() ?? key;
    }
  }

  /// Whether this page's window was the key one when it last looked; null
  /// until its first look.
  bool? _windowKey;

  Listenable? _turns;
  bool _liveKey = true;

  /// The window set heard a window turn key. The rebuild that tells this page
  /// through [WindowKey.of] waits for a frame, which the e2e saw come three
  /// seconds late with a busy program in the other window, and the letter
  /// typed in between went to that window. So the typing comes here at once.
  void _onTurn() {
    try {
      final now = WindowKey.maybeOf(context)?.isKeyNow?.call() ?? true;
      final route = mounted
          ? (ModalRoute.of(context)?.isCurrent ?? true)
          : null;
      appLog.add(
        'focus: pane heard a turn: key $now (was $_liveKey), mounted $mounted, '
        'shown $_shown, focused ${widget.focused}, route current $route, '
        'has focus ${_focusNode.hasFocus}',
      );
      // Whenever the window is key and this terminal lacks the typing, not
      // only on a false-to-true edge: the e2e saw a pane that had missed its
      // window losing key, and so never saw it turn.
      _liveKey = now;
      if (!now || !mounted || _shown != true || !widget.focused) return;
      if (route != true) return;
      // A text field of this window that holds the typing keeps it.
      final primary = FocusManager.instance.primaryFocus?.context;
      if (primary != null &&
          primary.mounted &&
          View.maybeOf(primary)?.viewId == View.maybeOf(context)?.viewId &&
          (primary.widget is EditableText ||
              primary.findAncestorWidgetOfExactType<EditableText>() != null)) {
        return;
      }
      if (!_focusNode.hasFocus) {
        _focusNode.requestFocus();
        _focusNode.consumeKeyboardToken();
        FocusManager.instance.applyFocusChangesIfNeeded();
      }
      appLog.add(
        'focus: the terminal now has the typing: ${_focusNode.hasFocus}',
      );
      // Whatever still waits for a frame gets one now, not after the next
      // paint of a busy program.
      WidgetsBinding.instance.scheduleFrame();
    } catch (error) {
      appLog.add('focus: turn handler failed: ${error.runtimeType}');
    }
  }

  /// The engine handing this page's view the focus — what a click in its
  /// window does, besides making it key — moves the framework's focus to
  /// whatever the view finds first, or parks it on the view's scope. Typing
  /// has to come back to this terminal after that, or it lands wherever the
  /// focus went, or in the window the user just left.
  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (event.state != ViewFocusState.focused || !mounted) return;
    if (event.viewId != View.maybeOf(context)?.viewId) return;
    final before = FocusManager.instance.primaryFocus;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _shown != true) return;
      final took =
          !_focusNode.hasFocus &&
          widget.focused &&
          WindowKey.of(context) &&
          (ModalRoute.of(context)?.isCurrent ?? true);
      appLog.add(
        'focus: view ${event.viewId} focused (${event.direction.name}), '
        'was on ${before?.debugLabel ?? before.runtimeType}, '
        '${took ? 'the terminal takes it back' : 'the terminal has it or '
                  'leaves it'}',
      );
      if (took) _followFocus(keyboard: false);
    });
  }

  /// Typing goes wherever Flutter's focus is, and the key bar wherever
  /// tmux's is: the two are kept on the same pane. Without [keyboard] the
  /// focus comes without the soft keyboard, since [TerminalTextInput] raises
  /// it only for a focus that still holds its keyboard token.
  void _followFocus({bool keyboard = true}) {
    if (mounted &&
        widget.focused &&
        !_fieldHoldsTyping &&
        WindowKey.of(context) &&
        !_focusNode.hasFocus) {
      _focusNode.requestFocus();
      if (!keyboard) _focusNode.consumeKeyboardToken();
    }
  }

  /// Whether this pane yields to a text field that has the typing: see
  /// [TerminalPaneView.grabsFocus].
  bool get _fieldHoldsTyping {
    if (widget.grabsFocus) return false;
    final primary = FocusManager.instance.primaryFocus?.context;
    return primary != null &&
        primary.mounted &&
        (primary.widget is EditableText ||
            primary.findAncestorWidgetOfExactType<EditableText>() != null ||
            OwnKeys.holds(primary));
  }

  void requestKeyboard() => _inputKey.currentState?.requestKeyboard();

  bool get hasFocus => _focusNode.hasFocus;

  /// The keyboard button's ask, which outranks a hardware keyboard.
  void showKeyboard() => _inputKey.currentState?.showKeyboard();

  /// Selects `[start, end)` on absolute buffer [line] and scrolls it into
  /// view for terminal find.
  void jumpToLine(int line, int start, int end) {
    final buffer = widget.terminal.buffer;
    if (line < 0 || line >= buffer.lines.length) return;
    final lineLen = buffer.lines[line].length;
    final clampedStart = start.clamp(0, lineLen);
    final clampedEnd = end.clamp(clampedStart, lineLen);
    selection.own(() {
      selection.setSelection(
        buffer.createAnchor(clampedStart, line),
        buffer.createAnchor(clampedEnd, line),
      );
    });
    if (!_scrollController.hasClients) return;
    final render = _viewKey.currentState?.renderTerminal;
    final lineHeight = render?.lineHeight ?? 0;
    if (lineHeight <= 0) return;
    final pos = _scrollController.position;
    final target = (line * lineHeight - pos.viewportDimension * 0.35).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    pos.jumpTo(target);
  }

  /// Clears any active find highlight selection.
  void clearFindSelection() => selection.clearSelection();

  /// Typing anywhere in the scrollback should snap back to the prompt.
  void _scrollToBottom() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    position.jumpTo(position.maxScrollExtent);
  }

  /// Underlines every link on screen, or takes them away.
  ///
  /// ponytail: scanned once, as Ctrl goes down. Output that arrives while it
  /// is held is not underlined until it comes down again, though a Ctrl+tap
  /// on it still opens it — the tap reads the line afresh.
  void showLinks({required bool ctrl, required Color color}) {
    // The tap is held back, because a program reading the mouse would
    // otherwise take a Ctrl+tap as a click and the link would never open.
    // The scroll is not: suspending every pointer input, as this once did,
    // took scrolling away too, and on the alternate screen or under a
    // program that reads the mouse — Claude Code, vim, less, tmux — a drag
    // is the only way a finger can scroll at all, there being no wheel. So
    // an armed CTRL froze the terminal's content until the app was killed.
    _ctrlArmed = ctrl;
    selection.setPointerInputs(_pointerInputs(_holding && !ctrl));
    for (final underline in _underlines) {
      underline.dispose();
    }
    _underlines = const [];

    final view = _viewKey.currentState;
    if (!ctrl || view == null) return;
    final render = view.renderTerminal;
    _underlines = underlineLinks(
      selection,
      widget.terminal.buffer,
      from: render.getCellOffset(Offset.zero).y,
      to: render.getCellOffset(render.size.bottomLeft(Offset.zero)).y,
      color: color,
    );
  }

  /// What xterm2 hands a program that reads the mouse: the wheel, and the
  /// moves of a drag only while [_mouseDown] has sent its press and the
  /// release has not gone — [drag]. Never the press or the release: xterm2
  /// sends a press once the button has been down 100 ms and its release only
  /// if the gesture ends as a tap, which left a program a press that never
  /// ended. [_mouseDown] and [_click] send those instead.
  ///
  /// The moves are held to the press because xterm2 decides each one alone,
  /// from Shift and the button held then: a Shift+drag let go of Shift, a
  /// Ctrl disarmed mid-drag or a right-button drag would otherwise send a
  /// program moves with a button held that no press began and no release
  /// ends — the very drag that never ends.
  static PointerInputs _pointerInputs(bool drag) =>
      PointerInputs({PointerInput.scroll, if (drag) PointerInput.drag});

  /// Whether Ctrl has claimed the tap, for opening a link: see [showLinks].
  bool _ctrlArmed = false;

  /// A click for a program that reads the mouse — Claude Code's fullscreen
  /// view, vim, less, a program in a tmux pane — sent whole once the button
  /// is up: the press and its release together. Answers whether the program
  /// took it.
  ///
  /// xterm2 sent the press as soon as the button had been down 100 ms and
  /// the release only if the gesture ended as a tap, while a drag was its
  /// own selection. So a drag begun after a short hold left the program a
  /// press that never ended: Claude Code took it as a selection of its own
  /// being dragged, for ever, and its selection and copy broke until it next
  /// heard a release. A program that tracks drags has had this click's press
  /// and release already, from [_mouseDown]; one that does not gets no drag
  /// at all, and a click always as both halves.
  ///
  /// Shift keeps the click for the terminal, as it always has, unless the
  /// program asked for Shift too.
  bool _click(TerminalMouseButton button, Offset global) {
    if (_tracked != null) return true;
    if (_ctrlArmed && button == TerminalMouseButton.left) return false;
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed && !widget.terminal.mouseShiftCaptureMode) {
      return false;
    }
    if (!_send(button, TerminalMouseButtonState.down, global)) return false;
    _send(button, TerminalMouseButtonState.up, global);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // Two wrappers, because they take different things: the input owns the
    // keyboard connection, the pad owns the swipe. The pad sits inside so
    // its gestures land on the terminal itself — it claims only long presses
    // and double taps, so a plain tap still falls through to xterm2 below and
    // asks for the keyboard back, and a plain drag scrolls the scrollback.
    // Only while a hold has text selected does it take every touch, until
    // the selection goes.
    return TerminalTextInput(
      key: _inputKey,
      terminal: widget.terminal,
      focusNode: _focusNode,
      onInput: _scrollToBottom,
      onContent: _pasteContent,
      child: SwipeKeyPad(
        terminal: widget.terminal,
        controller: selection,
        onEmit: widget.onEmit,
        onPaste: paste,
        child: Listener(
          onPointerDown: _mouseDown,
          onPointerUp: _mouseUp,
          // The wheel over a terminal is the program's, never the UI zoom's.
          onPointerSignal: _signal,
          onPointerHover: (event) {
            _gestureHover(event);
            _rightLost(event);
          },
          onPointerMove: (event) {
            _trackedMove(event);
            _gestureMove(event);
          },
          onPointerCancel: (event) {
            _gestureUp(event);
            _trackedUp(event);
            _rightUp(event);
          },
          onPointerPanZoomStart: (event) {
            _rightLost(event);
            _trackpadDown(event);
          },
          onPointerPanZoomUpdate: (_) => _noteScroll('trackpad'),
          child: ScrollConfiguration(
            // Not the zoom's guard: here the wheel is the program's.
            behavior: const MaterialScrollBehavior(),
            child: ListenableBuilder(
              listenable: Listenable.merge([terminalCursor, terminalLigatures]),
              // A pane is where its page put it, never under the screen's
              // insets. xterm2 takes the MediaQuery's padding for padding
              // of its own, which its mouse reports do not allow for: the
              // Mac's title bar band, left in the Agent window, told a
              // program of a cell rows above the pointer and hid the top
              // rows of a tmux pane (#996).
              builder: (context, _) => MediaQuery.removePadding(
                context: context,
                removeLeft: true,
                removeTop: true,
                removeRight: true,
                removeBottom: true,
                child: TerminalView(
                  widget.terminal,
                  key: _viewKey,
                  controller: selection,
                  focusNode: _focusNode,
                  scrollController: _scrollController,
                  autofocus: widget.focused && widget.grabsFocus,
                  autoResize: widget.autoResize,
                  // The soft keyboard belongs to TerminalTextInput; xterm2
                  // keeps hardware keys, shortcuts and mouse selection.
                  hardwareKeyboardOnly: true,
                  // Asked before xterm2's own shortcuts, and it claims the
                  // copy and paste chords alone.
                  onKeyEvent: _onCopyChord,
                  // Tapping a terminal that already has focus is how you ask
                  // for the keyboard back, and focus alone will not raise it.
                  onTapUp: (details, cell) {
                    _click(TerminalMouseButton.left, details.globalPosition);
                    widget.onTap(this, cell);
                  },
                  onSecondaryTapUp: isDesktop ? _contextMenu : null,
                  padding: widget.padding,
                  textStyle: widget.textStyle,
                  // The theme picked in Settings: a new pick repaints the
                  // shell at once, with no reconnect.
                  theme: terminalThemeOf(context),
                  cursorType: terminalCursor.value,
                  ligatures: terminalLigatures.value,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _CopyAnswer { deny, allow, always }
