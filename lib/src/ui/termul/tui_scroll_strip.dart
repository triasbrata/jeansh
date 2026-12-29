// Jeansh's own, in termul's style: a row that scrolls sideways when it holds
// more than there is room for, as a bar of tabs does.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

/// [child] in a sideways scroller that every pointer moves: a wheel or a
/// trackpad turned up and down as well as sideways, a finger, and with
/// [mouseDrag] a mouse holding it. With Ctrl or ⌘ held the wheel is the UI
/// zoom's, as over any other list.
class TuiScrollStrip extends StatefulWidget {
  const TuiScrollStrip({
    super.key,
    required this.child,
    this.controller,
    this.shown,
    this.mouseDrag = true,
    this.hitTestBehavior = HitTestBehavior.opaque,
  });

  final Widget child;
  final ScrollController? controller;

  /// The key of the one inside [child] to keep on screen: when it changes,
  /// the strip scrolls just as far as shows that one whole.
  final Key? shown;

  /// Off where a mouse drag moves what is in the strip.
  final bool mouseDrag;

  final HitTestBehavior hitTestBehavior;

  @override
  State<TuiScrollStrip> createState() => _TuiScrollStripState();
}

class _TuiScrollStripState extends State<TuiScrollStrip> {
  ScrollController? _own;

  /// The one asked for is not in the strip yet.
  bool _due = false;

  /// Which way the fingers on the trackpad went first, up and down or not:
  /// it stands until they lift. Null while they have hardly moved.
  bool? _upDown;

  ScrollController get _scroll =>
      widget.controller ?? (_own ??= ScrollController());

  @override
  void initState() {
    super.initState();
    _showSoon();
  }

  @override
  void didUpdateWidget(TuiScrollStrip old) {
    super.didUpdateWidget(old);
    if (widget.shown != old.shown || _due) _showSoon();
  }

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  void _showSoon() {
    _due = widget.shown != null;
    if (!_due) return;
    // After the frame: one just added has no place yet.
    WidgetsBinding.instance.addPostFrameCallback((_) => _show());
  }

  void _show() {
    if (!mounted || !_scroll.hasClients) return;
    final target = _find(widget.shown)?.renderObject;
    if (target == null || !target.attached) return;
    _due = false;
    final view = RenderAbstractViewport.of(target);
    final position = _scroll.position;
    final atStart = view.getOffsetToReveal(target, 0).offset;
    final atEnd = view.getOffsetToReveal(target, 1).offset;
    // One wider than the strip shows its start.
    final to = position.pixels > atStart || atEnd > atStart
        ? atStart
        : position.pixels < atEnd
        ? atEnd
        : position.pixels;
    final within = to.clamp(position.minScrollExtent, position.maxScrollExtent);
    if (within == position.pixels) return;
    unawaited(
      position.animateTo(
        within,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      ),
    );
  }

  Element? _find(Key? key) {
    Element? found;
    void look(Element element) {
      if (found != null) return;
      if (element.widget.key == key) {
        found = element;
      } else {
        element.visitChildren(look);
      }
    }

    context.visitChildElements(look);
    return found;
  }

  static bool get _zooming =>
      HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed;

  bool _moves(double by) {
    if (by == 0 || _zooming || !_scroll.hasClients) return false;
    final p = _scroll.position;
    return by < 0 ? p.pixels > p.minScrollExtent : p.pixels < p.maxScrollExtent;
  }

  /// A wheel turned up or down. One turned sideways is the scroller's own.
  void _wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dx != 0) return;
    if (!_moves(event.scrollDelta.dy)) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (_) => _scroll.position.pointerScroll(event.scrollDelta.dy),
    );
  }

  /// Two fingers up or down a trackpad. Sideways is the scroller's own.
  void _pan(PointerPanZoomUpdateEvent event) {
    final whole = event.pan, by = event.panDelta;
    if (_upDown == null && whole.distance >= 4) {
      _upDown = whole.dy.abs() > whole.dx.abs();
    }
    // One step the other way must not end the scroller's own drag.
    if (_upDown != true || !_moves(-by.dy)) return;
    final p = _scroll.position;
    p.jumpTo((p.pixels - by.dy).clamp(p.minScrollExtent, p.maxScrollExtent));
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    return Listener(
      behavior: HitTestBehavior.deferToChild,
      onPointerSignal: _wheel,
      onPointerPanZoomStart: (_) => _upDown = null,
      onPointerPanZoomUpdate: _pan,
      child: ScrollConfiguration(
        behavior: widget.mouseDrag
            ? behavior.copyWith(
                dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
              )
            : behavior,
        child: SingleChildScrollView(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          hitTestBehavior: widget.hitTestBehavior,
          child: widget.child,
        ),
      ),
    );
  }
}
