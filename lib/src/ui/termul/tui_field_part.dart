// Jeansh's own.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_tooltip.dart';

/// A part of a field of several, as ⌂ › machine › workspace: all of it takes
/// the pointer, its [lead] too, and the wash of an icon button lies only round
/// [child], with [room] clear of the [lead], of the field's edge and of the
/// part beside it.
class TuiFieldPart extends StatefulWidget {
  const TuiFieldPart({
    super.key,
    required this.child,
    required this.onTap,
    this.onSecondaryTapUp,
    this.lead,
    this.inset = 6,
  });

  /// Clear room round a wash; an icon button beside one reaches as far.
  static const room = 2.0;

  /// What the wash goes round.
  final Widget child;

  /// The wash's room on each side of [child].
  final double inset;

  /// What stands before the wash and takes a tap with it, such as a `›`.
  final Widget? lead;

  final VoidCallback onTap;
  final GestureTapUpCallback? onSecondaryTapUp;

  @override
  State<TuiFieldPart> createState() => _TuiFieldPartState();
}

class _TuiFieldPartState extends State<TuiFieldPart> {
  final _washed = GlobalKey();

  @override
  Widget build(BuildContext context) {
    const room = TuiFieldPart.room;
    final lead = widget.lead;
    return TuiSpotInk(
      palette: TermulThemeData.of(context).palette,
      onTap: widget.onTap,
      onSecondaryTapUp: widget.onSecondaryTapUp,
      wash: (part) {
        final box = _washed.currentContext!.findRenderObject()! as RenderBox;
        return box.localToGlobal(Offset.zero, ancestor: part) & box.size;
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (lead != null)
            Padding(
              padding: const EdgeInsets.only(right: room),
              child: lead,
            ),
          Flexible(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                lead == null ? room : 0,
                room,
                room,
                room,
              ),
              child: ConstrainedBox(
                key: _washed,
                constraints: const BoxConstraints(
                  minHeight: TermulButtons.square,
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: widget.inset),
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: widget.child,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
