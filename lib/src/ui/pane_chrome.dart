import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../session/tmux.dart' show PaneDirection;
import 'termul/termul_palette.dart';
import 'termul/termul_theme.dart';
import 'termul/tui_drop_highlight.dart';
import 'termul/tui_terminal_chrome.dart';
import 'termul/tui_text.dart';
import 'termul/tui_tooltip.dart';

/// What a dragged pane carries: whose panes these are ([scope], so a tmux
/// pane is never dropped among a group's, nor one tab's among another's) and
/// which one it is.
class PaneDrag {
  const PaneDrag(this.scope, this.id);

  final Object scope;
  final String id;
}

/// What a dragged tab carries when dragged from the tab strip or sidebar onto
/// a pane to split it.
class TabSplitDrag {
  const TabSplitDrag({
    required this.scope,
    required this.id,
    required this.label,
    this.icon = Icons.terminal,
    this.colour,
  });

  final Object scope;
  final String id;
  final String label;
  final IconData icon;
  final Color? colour;
}

/// Which half of a pane of [size] the pointer at [at] is in when dragging a
/// tab onto it to split it: left, right, up (top), or down (bottom). Unlike
/// [paneEdgeAt], there is no middle swap zone.
PaneDirection? paneHalfAt(Offset at, Size size) {
  if (size.isEmpty) return null;
  final fromLeft = at.dx / size.width;
  final fromRight = 1 - fromLeft;
  final fromTop = at.dy / size.height;
  final fromBottom = 1 - fromTop;
  final nearest = [
    fromLeft,
    fromRight,
    fromTop,
    fromBottom,
  ].reduce((a, b) => a < b ? a : b);
  if (nearest == fromRight) return PaneDirection.right;
  if (nearest == fromLeft) return PaneDirection.left;
  if (nearest == fromTop) return PaneDirection.up;
  return PaneDirection.down;
}

/// Maps a [PaneDirection] to its [TuiSplitDropSide].
TuiSplitDropSide splitDropSideOf(PaneDirection direction) =>
    switch (direction) {
      PaneDirection.left => TuiSplitDropSide.left,
      PaneDirection.right => TuiSplitDropSide.right,
      PaneDirection.up => TuiSplitDropSide.top,
      PaneDirection.down => TuiSplitDropSide.bottom,
    };

/// Makes a tab chip or sidebar row draggable onto a [TabSplitDropTarget] to
/// split that pane in the dropped half.
class TabSplitDraggable extends StatelessWidget {
  const TabSplitDraggable({
    super.key,
    required this.data,
    required this.child,
    this.showChip,
    this.onDragStarted,
    this.onDragUpdate,
    this.onDragEnd,
    this.onDraggableCanceled,
  });

  final TabSplitDrag data;
  final Widget child;

  /// When non-null, hides the floating chip while false (e.g. while dragging
  /// inside the tab strip to reorder tabs).
  final ValueListenable<bool>? showChip;

  final VoidCallback? onDragStarted;
  final DragUpdateCallback? onDragUpdate;
  final DragEndCallback? onDragEnd;
  final DraggableCanceledCallback? onDraggableCanceled;

  @override
  Widget build(BuildContext context) {
    final chip = TuiTabDragChip(
      label: data.label,
      icon: data.icon,
      colour: data.colour,
    );
    final show = showChip;
    return _TabSplitDraggable(
      data: data,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: onDragStarted,
      onDragUpdate: onDragUpdate,
      onDragEnd: onDragEnd,
      onDraggableCanceled: onDraggableCanceled,
      feedback: show == null
          ? chip
          : ValueListenableBuilder<bool>(
              valueListenable: show,
              builder: (context, visible, child) =>
                  visible ? child! : const SizedBox.shrink(),
              child: chip,
            ),
      child: child,
    );
  }
}

/// Mouse movement threshold before a tab drag starts, matching the tab strip
/// and sidebar reorder threshold so a sub-threshold drag still clicks.
const _kMouseTabDragSlop = 8.0;

class _TabSplitDraggable extends Draggable<TabSplitDrag> {
  const _TabSplitDraggable({
    required super.data,
    required super.child,
    required super.feedback,
    super.dragAnchorStrategy,
    super.onDragStarted,
    super.onDragUpdate,
    super.onDragEnd,
    super.onDraggableCanceled,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => _SlopMultiDragGestureRecognizer(
    allowedButtonsFilter: allowedButtonsFilter,
  )..onStart = onStart;
}

class _SlopMultiDragGestureRecognizer
    extends ImmediateMultiDragGestureRecognizer {
  _SlopMultiDragGestureRecognizer({super.allowedButtonsFilter});

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _SlopPointerState(event.position, event.kind, gestureSettings);
}

class _SlopPointerState extends MultiDragPointerState {
  _SlopPointerState(super.initialPosition, super.kind, super.gestureSettings);

  @override
  void checkForResolutionAfterMove() {
    assert(pendingDelta != null);
    final slop = kind == PointerDeviceKind.mouse
        ? _kMouseTabDragSlop
        : computeHitSlop(kind, gestureSettings);
    if (pendingDelta!.distance > slop) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    starter(initialPosition);
  }
}

/// Wraps a pane so a tab dragged onto it shades the target half with a dashed
/// edge and label ("Split right", "Split left", "Split top", "Split bottom")
/// and calls [onDrop] with the tab id and direction on release.
class TabSplitDropTarget extends StatefulWidget {
  const TabSplitDropTarget({
    super.key,
    required this.scope,
    required this.id,
    required this.onDrop,
    required this.child,
  });

  final Object scope;
  final String id;
  final void Function(String source, PaneDirection direction) onDrop;
  final Widget child;

  @override
  State<TabSplitDropTarget> createState() => _TabSplitDropTargetState();
}

class _TabSplitDropTargetState extends State<TabSplitDropTarget> {
  PaneDirection? _direction;
  bool _over = false;

  PaneDirection? _directionOf(DragTargetDetails<TabSplitDrag> details) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached) return null;
    return paneHalfAt(box.globalToLocal(details.offset), box.size);
  }

  @override
  Widget build(BuildContext context) => DragTarget<TabSplitDrag>(
    onWillAcceptWithDetails: (details) =>
        details.data.scope == widget.scope && details.data.id != widget.id,
    onMove: (details) {
      final direction = _directionOf(details);
      if (direction == null) {
        if (_over) setState(() => _over = false);
        return;
      }
      if (!_over || _direction != direction) {
        setState(() {
          _over = true;
          _direction = direction;
        });
      }
    },
    onLeave: (_) {
      if (_over) setState(() => _over = false);
    },
    onAcceptWithDetails: (details) {
      final direction = _directionOf(details) ?? _direction;
      setState(() => _over = false);
      if (direction != null) widget.onDrop(details.data.id, direction);
    },
    builder: (context, candidates, _) => Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (_over && _direction != null && candidates.isNotEmpty)
          Positioned.fill(
            child: TuiSplitDropZone(side: splitDropSideOf(_direction!)),
          ),
      ],
    ),
  );
}

/// Which side of a pane of [size] the pointer at [at] is nearest, when it is
/// within a quarter of the way in from it; null in the middle, where a drop
/// swaps rather than joins.
PaneDirection? paneEdgeAt(Offset at, Size size) {
  if (size.isEmpty) return null;
  final x = at.dx / size.width;
  final y = at.dy / size.height;
  final fromLeft = x;
  final fromRight = 1 - x;
  final fromTop = y;
  final fromBottom = 1 - y;
  final nearest = [
    fromLeft,
    fromRight,
    fromTop,
    fromBottom,
  ].reduce((a, b) => a < b ? a : b);
  if (nearest > 0.25) return null;
  if (nearest == fromLeft) return PaneDirection.left;
  if (nearest == fromRight) return PaneDirection.right;
  if (nearest == fromTop) return PaneDirection.up;
  return PaneDirection.down;
}

/// Tells a pane's own chrome that it sits inside another pane's, so the two
/// do not draw their buttons in the same corner.
class PaneChromeNesting extends InheritedWidget {
  const PaneChromeNesting({
    super.key,
    required this.active,
    required super.child,
  });

  /// Whether the pane around draws its buttons.
  final bool active;

  static bool of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PaneChromeNesting>()?.active ??
      false;

  @override
  bool updateShouldNotify(PaneChromeNesting oldWidget) =>
      active != oldWidget.active;
}

/// A pane's small chrome, drawn only while there is more than one pane: a
/// handle to drag the pane by, and a × that closes it without closing the tab
/// around it. Dropped on another pane's edge, a pane goes beside it on that
/// side, with the edge marked; dropped in the middle it swaps places.
///
/// The child stays at the same place in the tree whether or not the chrome is
/// shown, so a terminal below it keeps its state as a pane comes and goes.
class PaneChrome extends StatefulWidget {
  const PaneChrome({
    super.key,
    required this.scope,
    required this.id,
    required this.child,
    required this.shown,
    this.onClose,
    required this.onDrop,
    this.accepts,
    this.showTitleBar = false,
    this.title,
    this.focused = false,
    this.disconnectedText,
    this.onReconnect,
    this.onMenu,
  });

  final Object scope;
  final String id;
  final Widget child;

  /// Whether the buttons are drawn: with more than one pane.
  final bool shown;
  final VoidCallback? onClose;

  /// A pane of [source] dropped on this one, on [edge] or in the middle.
  final void Function(String source, PaneDirection? edge) onDrop;

  /// Whether a drop on [edge] would do anything, for the marker to show it.
  final bool Function(String source, PaneDirection? edge)? accepts;

  /// When true and [shown], renders S18's pane title bar across the top of
  /// the pane instead of the floating corner grip.
  final bool showTitleBar;
  final String? title;
  final bool focused;
  final String? disconnectedText;
  final VoidCallback? onReconnect;
  final void Function(Offset at)? onMenu;

  /// Tests that look at the buttons themselves keep every pane's chrome
  /// open, rather than hovering or tapping each one first.
  @visibleForTesting
  static bool debugAlwaysExpanded = false;

  /// How long the buttons stay once the pointer has left them, and how long
  /// a tap that opened them leaves them be.
  static const hoverGrace = Duration(milliseconds: 400);
  static const touchIdle = Duration(seconds: 4);

  @override
  State<PaneChrome> createState() => _PaneChromeState();
}

class _PaneChromeState extends State<PaneChrome> {
  PaneDirection? _edge;
  bool _over = false;

  /// The corner's buttons are one faint icon until the pointer comes to them
  /// (or a finger taps the icon): they sit over the pane's content.
  bool _expanded = false;
  bool _dragging = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _expand([Duration? collapseAfter]) {
    _timer?.cancel();
    if (!_expanded) setState(() => _expanded = true);
    if (collapseAfter != null) _arm(collapseAfter);
  }

  void _arm(Duration after) {
    _timer?.cancel();
    _timer = Timer(after, _collapse);
  }

  void _collapse() {
    _timer?.cancel();
    if (_dragging || !_expanded || !mounted) return;
    setState(() => _expanded = false);
  }

  PaneDirection? _edgeOf(DragTargetDetails<PaneDrag> details) {
    final box = context.findRenderObject() as RenderBox;
    return paneEdgeAt(box.globalToLocal(details.offset), box.size);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final nested = PaneChromeNesting.of(context);
    return DragTarget<PaneDrag>(
      onWillAcceptWithDetails: (details) =>
          widget.shown &&
          details.data.scope == widget.scope &&
          details.data.id != widget.id,
      onMove: (details) {
        final edge = _edgeOf(details);
        final ok = widget.accepts?.call(details.data.id, edge) ?? true;
        final shown = ok ? edge : null;
        if (!_over || _edge != shown) {
          setState(() {
            _over = ok;
            _edge = shown;
          });
        }
      },
      onLeave: (_) => setState(() => _over = false),
      onAcceptWithDetails: (details) {
        final edge = _edgeOf(details);
        final ok = widget.accepts?.call(details.data.id, edge) ?? true;
        setState(() => _over = false);
        if (ok) widget.onDrop(details.data.id, edge);
      },
      builder: (context, candidates, _) => Stack(
        fit: StackFit.expand,
        children: [
          if (widget.shown && widget.showTitleBar)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _titleBar(p),
                Expanded(
                  child: PaneChromeNesting(active: true, child: widget.child),
                ),
              ],
            )
          else
            PaneChromeNesting(active: widget.shown, child: widget.child),
          if (_over && candidates.isNotEmpty)
            Positioned.fill(
              child: IgnorePointer(
                child: FractionallySizedBox(
                  key: const ValueKey('pane drop marker'),
                  alignment: switch (_edge) {
                    PaneDirection.left => Alignment.centerLeft,
                    PaneDirection.right => Alignment.centerRight,
                    PaneDirection.up => Alignment.topCenter,
                    PaneDirection.down => Alignment.bottomCenter,
                    null => Alignment.center,
                  },
                  widthFactor: switch (_edge) {
                    PaneDirection.left || PaneDirection.right => 0.5,
                    _ => 1,
                  },
                  heightFactor: switch (_edge) {
                    PaneDirection.up || PaneDirection.down => 0.5,
                    _ => 1,
                  },
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.accent.withValues(alpha: 0.18),
                      border: Border.all(color: p.accent, width: 2),
                    ),
                  ),
                ),
              ),
            ),
          if (widget.shown && !widget.showTitleBar)
            Positioned(
              top: 2,
              // Inside another pane's chrome, beside its buttons.
              right: nested ? 62 : 2,
              child: _corner(p),
            ),
        ],
      ),
    );
  }

  Widget _titleBar(TermulPalette p) {
    final open = _expanded || PaneChrome.debugAlwaysExpanded;
    final dragHandle = Draggable<PaneDrag>(
      data: PaneDrag(widget.scope, widget.id),
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: () {
        _timer?.cancel();
        _dragging = true;
      },
      onDragEnd: (_) {
        _dragging = false;
        if (mounted) _arm(PaneChrome.hoverGrace);
      },
      feedback: IgnorePointer(
        child: TuiPaneChip(
          current: 1,
          total: 1,
          onTap: () {},
        ),
      ),
      child: const MouseRegion(
        key: ValueKey('pane handle'),
        cursor: SystemMouseCursors.grab,
        child: SizedBox.expand(),
      ),
    );
    return TapRegion(
      onTapOutside: (_) => _collapse(),
      child: MouseRegion(
        onEnter: (_) => _expand(),
        onExit: (_) {
          if (_expanded) _arm(PaneChrome.hoverGrace);
        },
        child: TuiPaneTitleBar(
          title: widget.title ?? widget.id,
          focused: widget.focused,
          disconnectedText: widget.disconnectedText,
          onReconnect: widget.onReconnect,
          showControls: open,
          dragHandle: dragHandle,
          onMenu: widget.onMenu,
          onClose: widget.onClose,
        ),
      ),
    );
  }

  Widget _corner(TermulPalette p) {
    final open = _expanded || PaneChrome.debugAlwaysExpanded;
    return TapRegion(
      onTapOutside: (_) => _collapse(),
      child: MouseRegion(
        onEnter: (_) => _expand(),
        onExit: (_) {
          if (_expanded) _arm(PaneChrome.hoverGrace);
        },
        child: open ? _buttons(p) : _collapsedIcon(p),
      ),
    );
  }

  /// All that shows of the chrome at rest: one small, see-through icon.
  Widget _collapsedIcon(TermulPalette p) => GestureDetector(
    key: const ValueKey('pane chrome toggle'),
    behavior: HitTestBehavior.opaque,
    onTap: () => _expand(PaneChrome.touchIdle),
    child: Container(
      width: 22,
      height: 22,
      color: p.panel.withValues(alpha: 0.3),
      alignment: Alignment.center,
      child: Opacity(
        opacity: 0.5,
        child: const TuiText('⠿', tone: TuiTextTone.muted, size: 12),
      ),
    ),
  );

  Widget _buttons(TermulPalette p) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Draggable<PaneDrag>(
        data: PaneDrag(widget.scope, widget.id),
        dragAnchorStrategy: pointerDragAnchorStrategy,
        onDragStarted: () {
          _timer?.cancel();
          _dragging = true;
        },
        onDragEnd: (_) {
          _dragging = false;
          if (mounted) _arm(PaneChrome.hoverGrace);
        },
        feedback: IgnorePointer(
          child: Container(
            width: 28,
            height: 28,
            color: p.accent.withValues(alpha: 0.85),
            alignment: Alignment.center,
            child: TuiText('⠿', tone: TuiTextTone.normal, size: 16),
          ),
        ),
        child: TuiTooltip(
          message: 'Drag to move this pane',
          child: Container(
            key: const ValueKey('pane handle'),
            width: 28,
            height: 28,
            color: p.panel.withValues(alpha: 0.9),
            alignment: Alignment.center,
            child: const TuiText('⠿', tone: TuiTextTone.muted, size: 16),
          ),
        ),
      ),
      const SizedBox(width: 2),
      if (widget.onClose != null)
        Material(
          color: p.panel.withValues(alpha: 0.9),
          child: TuiIconButton(
            key: const ValueKey('pane close'),
            icon: '×',
            tooltip: 'Close pane',
            size: 28,
            iconSize: 14,
            onPressed: widget.onClose,
          ),
        ),
    ],
  );
}
