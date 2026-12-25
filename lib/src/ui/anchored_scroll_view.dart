import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// A [CustomScrollView], growing downwards, whose [anchor] is counted when
/// something in it asks to be brought on screen.
///
/// Flutter's viewport leaves the anchor out of
/// [RenderViewport.getOffsetToReveal], so in a list anchored at its foot every
/// reveal (a text field's caret at each key, the focus moving on, a jump to a
/// message) is off by the anchor's share of the view: typing in a card at the
/// end of a conversation threw the reader up by the height under the field.
class AnchoredScrollView extends CustomScrollView {
  const AnchoredScrollView({
    super.key,
    super.controller,
    super.center,
    super.anchor,
    super.slivers,
  });

  @override
  Widget buildViewport(
    BuildContext context,
    ViewportOffset offset,
    AxisDirection axisDirection,
    List<Widget> slivers,
  ) => _AnchoredViewport(
    axisDirection: axisDirection,
    offset: offset,
    center: center,
    anchor: anchor,
    slivers: slivers,
  );
}

class _AnchoredViewport extends Viewport {
  _AnchoredViewport({
    required super.axisDirection,
    required super.offset,
    required super.center,
    required super.anchor,
    required super.slivers,
  }) : assert(axisDirection == AxisDirection.down);

  @override
  RenderViewport createRenderObject(BuildContext context) =>
      _RenderAnchoredViewport(
        crossAxisDirection: Viewport.getDefaultCrossAxisDirection(
          context,
          axisDirection,
        ),
        anchor: anchor,
        offset: offset,
      );
}

class _RenderAnchoredViewport extends RenderViewport {
  _RenderAnchoredViewport({
    required super.crossAxisDirection,
    required super.anchor,
    required super.offset,
  });

  @override
  RevealedOffset getOffsetToReveal(
    RenderObject target,
    double alignment, {
    Rect? rect,
    Axis? axis,
  }) {
    final found = super.getOffsetToReveal(
      target,
      alignment,
      rect: rect,
      axis: axis,
    );
    // Where the offset's zero is, below the top of the view.
    final lead = anchor * size.height;
    return RevealedOffset(
      offset: found.offset + lead,
      rect: found.rect.shift(Offset(0, -lead)),
    );
  }
}
