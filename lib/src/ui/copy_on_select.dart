import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform.dart';
import 'double_click.dart';
import 'settings_page.dart' show copyOnSelect;
import 'toast.dart';

/// Copies what the mouse selects in [child] as the button comes up, as the
/// terminal does, while Settings' Copy on select is on: a drag, a double or
/// triple click, or a Shift+click. Desktop alone.
///
/// It reads whichever of [child]'s selections has the focus, a SelectionArea's
/// or a SelectableText's, so nothing inside has to report to it.
class CopyOnSelect extends StatefulWidget {
  const CopyOnSelect({super.key, required this.child});

  final Widget child;

  @override
  State<CopyOnSelect> createState() => _CopyOnSelectState();
}

class _CopyOnSelectState extends State<CopyOnSelect> {
  Offset? _down;
  Duration _lastDown = Duration.zero;
  Offset? _lastAt;
  bool _selecting = false;

  void _pointerDown(PointerDownEvent event) {
    _down = null;
    if (event.kind != PointerDeviceKind.mouse ||
        event.buttons != kPrimaryMouseButton) {
      return;
    }
    // A second press in the same place soon after the first selects a word, a
    // third a paragraph, and with Shift a press selects from the last one.
    final again =
        _lastAt != null &&
        event.timeStamp - _lastDown < mouseDoubleClickTime &&
        (event.position - _lastAt!).distance < kDoubleTapSlop;
    _selecting = again || HardwareKeyboard.instance.isShiftPressed;
    _down = _lastAt = event.position;
    _lastDown = event.timeStamp;
  }

  void _pointerUp(PointerUpEvent event) {
    final down = _down;
    _down = null;
    if (down == null || !isDesktop || !copyOnSelect.value) return;
    if (!_selecting &&
        (event.position - down).distance < kPrecisePointerPanSlop) {
      return;
    }
    // Once the selection has caught up with where the button came up.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _copy(down))
      ..scheduleFrame();
  }

  /// Copies the focused selection, if the gesture from [down] was in it.
  void _copy(Offset down) {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (!mounted || focused == null) return;
    if (focused.findAncestorStateOfType<_CopyOnSelectState>() != this) return;
    // A press outside it did not select there: what is selected is older.
    bool holds(BuildContext selectable) {
      final box = selectable.findRenderObject()! as RenderBox;
      return box.size.contains(box.globalToLocal(down));
    }

    final field = focused.findAncestorStateOfType<EditableTextState>();
    if (field != null) {
      final value = field.textEditingValue;
      if (!holds(field.context) ||
          !value.selection.isValid ||
          value.selection.isCollapsed) {
        return;
      }
      unawaited(
        Clipboard.setData(
          ClipboardData(text: value.selection.textInside(value.text)),
        ),
      );
    } else {
      final area = focused.findAncestorStateOfType<SelectableRegionState>();
      if (area == null || !holds(area.context)) return;
      // Its own Copy, offered only while something is selected.
      final copy = area.contextMenuButtonItems
          .where((item) => item.type == ContextMenuButtonType.copy)
          .firstOrNull;
      if (copy == null) return;
      copy.onPressed!();
    }
    showToast(context, 'Copied', type: TuiToastType.success);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _pointerDown,
    onPointerUp: _pointerUp,
    child: widget.child,
  );
}
