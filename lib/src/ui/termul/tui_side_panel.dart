// Added for Jeansh: not part of termul.

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'termul_theme.dart';
import 'tui_covered.dart';

/// [child] with a panel at its right edge: beside it, or [over] it with the
/// rest dimmed, where a click outside or Esc asks for it to be dismissed.
/// [child] keeps its place in the tree, and [panel] its state, whichever way
/// the panel stands and while there is none.
class TuiSidePanelFrame extends StatefulWidget {
  const TuiSidePanelFrame({
    super.key,
    required this.child,
    required this.panel,
    required this.width,
    required this.onDismiss,
    required this.onResize,
    required this.onResizeEnd,
    this.over = false,
    this.full = false,
    this.dismissKeys = const [],
  });

  /// Keys that dismiss it as Esc does, while it is over.
  final List<ShortcutActivator> dismissKeys;

  final Widget child;

  /// Over the whole of [child], which is not on screen then: a page, with no
  /// scrim and no edge to drag.
  final bool full;

  /// Null while the panel is shut.
  final Widget? panel;
  final bool over;
  final double width;
  final VoidCallback onDismiss;

  /// The width its left edge has been dragged to.
  final ValueChanged<double> onResize;
  final VoidCallback onResizeEnd;

  static const gripKey = ValueKey('side-panel-grip');
  static const scrimKey = ValueKey('side-panel-scrim');

  @override
  State<TuiSidePanelFrame> createState() => _TuiSidePanelFrameState();
}

class _TuiSidePanelFrameState extends State<TuiSidePanelFrame> {
  final _panel = GlobalKey();
  final _scope = FocusScopeNode(debugLabel: 'side panel');

  /// What had the keys before the panel came over it.
  FocusNode? _before;

  /// Where a drag of the edge began, and how wide the panel was then.
  (double, double) _drag = (0, 0);

  static bool _isOver(TuiSidePanelFrame w) => w.over && w.panel != null;

  @override
  void initState() {
    super.initState();
    if (_isOver(widget)) _take();
  }

  @override
  void didUpdateWidget(TuiSidePanelFrame old) {
    super.didUpdateWidget(old);
    if (_isOver(widget) == _isOver(old)) return;
    if (_isOver(widget)) {
      _take();
    } else {
      final before = _before;
      _before = null;
      _after(() {
        // Gone with its tab, or hidden behind another, it asks for nothing.
        if (before?.context != null) before!.requestFocus();
      });
    }
  }

  void _take() {
    _before = FocusManager.instance.primaryFocus;
    _after(_scope.requestFocus);
  }

  void _after(VoidCallback then) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) then();
    });
  }

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final panel = widget.panel;
    final over = _isOver(widget);
    final full = over && widget.full;
    final framed = panel == null
        ? null
        : KeyedSubtree(
            key: _panel,
            child: Material(
              color: Theme.of(context).scaffoldBackgroundColor,
              shape: widget.full
                  ? null
                  : Border(left: BorderSide(color: p.border)),
              child: Stack(
                fit: StackFit.expand,
                children: [panel, if (!widget.full) _grip()],
              ),
            ),
          );
    return Stack(
      fit: StackFit.expand,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: TuiCovered(
                covered: over || TuiCovered.of(context),
                child: TickerMode(
                  enabled: !full,
                  child: ExcludeSemantics(
                    excluding: full,
                    child: ExcludeFocus(excluding: over, child: widget.child),
                  ),
                ),
              ),
            ),
            if (framed != null && !over)
              SizedBox(width: widget.width, child: framed),
          ],
        ),
        if (over) ...[
          if (!full)
            Positioned.fill(
              key: TuiSidePanelFrame.scrimKey,
              child: Semantics(
                button: true,
                label: 'Close panel',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onDismiss,
                  child: ColoredBox(color: TermulCards.scrim(p)),
                ),
              ),
            ),
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            left: full ? 0 : null,
            width: full ? null : widget.width,
            child: FocusScope.withExternalFocusNode(
              focusScopeNode: _scope,
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape):
                      widget.onDismiss,
                  for (final key in widget.dismissKeys) key: widget.onDismiss,
                },
                // Something to hold the keys while nothing in the panel does.
                child: Focus(autofocus: true, child: framed!),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _grip() => Positioned(
    top: 0,
    bottom: 0,
    left: 0,
    width: 6,
    child: MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        key: TuiSidePanelFrame.gripKey,
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (d) =>
            _drag = (d.globalPosition.dx, widget.width),
        onHorizontalDragUpdate: (d) =>
            widget.onResize(_drag.$2 + _drag.$1 - d.globalPosition.dx),
        onHorizontalDragEnd: (_) => widget.onResizeEnd(),
        onHorizontalDragCancel: widget.onResizeEnd,
      ),
    ),
  );
}

/// A column at the left of a panel, [width] wide with the line at its right
/// edge, which drags.
class TuiSideColumn extends StatefulWidget {
  const TuiSideColumn({
    super.key,
    required this.child,
    required this.width,
    required this.onResize,
    required this.onResizeEnd,
  });

  final Widget child;
  final double width;

  /// The width the edge has been dragged to, before any limit of the owner's.
  final ValueChanged<double> onResize;
  final VoidCallback onResizeEnd;

  static const gripKey = ValueKey('side-column-grip');

  @override
  State<TuiSideColumn> createState() => _TuiSideColumnState();
}

class _TuiSideColumnState extends State<TuiSideColumn> {
  /// Where a drag of the edge began, and how wide the column was then: so a
  /// width the owner holds still is left once the pointer is far enough.
  (double, double) _drag = (0, 0);

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return SizedBox(
      width: widget.width,
      child: ColoredBox(
        color: p.sidebar,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: widget.child),
            MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              child: GestureDetector(
                key: TuiSideColumn.gripKey,
                behavior: HitTestBehavior.opaque,
                dragStartBehavior: DragStartBehavior.down,
                onHorizontalDragStart: (d) =>
                    _drag = (d.globalPosition.dx, widget.width),
                onHorizontalDragUpdate: (d) =>
                    widget.onResize(_drag.$2 + d.globalPosition.dx - _drag.$1),
                onHorizontalDragEnd: (_) => widget.onResizeEnd(),
                onHorizontalDragCancel: widget.onResizeEnd,
                child: SizedBox(
                  width: 5,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: SizedBox(
                      width: 1,
                      height: double.infinity,
                      child: ColoredBox(color: p.border),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
