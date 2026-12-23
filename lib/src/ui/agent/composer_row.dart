import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The composer's controls: [lead], the message [field], the [chips] and
/// [send] on one line, while that leaves the field room to be typed in. When it
/// does not — a narrow window, a phone — the field takes the line, and the
/// chips go under it from the left with [send] at the right.
class ComposerRow extends MultiChildRenderObjectWidget {
  ComposerRow({
    super.key,
    required Widget lead,
    required Widget field,
    required Widget chips,
    required Widget send,
  }) : super(children: [lead, field, chips, send]);

  /// What the field keeps beside the chips: this, or [minShare] of the row
  /// where that is less.
  static const minField = 280.0;
  static const minShare = 0.6;
  static const gap = 8.0;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderComposerRow();
}

class _Slot extends ContainerBoxParentData<RenderBox> {}

class _RenderComposerRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _Slot>,
        RenderBoxContainerDefaultsMixin<RenderBox, _Slot> {
  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _Slot) child.parentData = _Slot();
  }

  @override
  void performLayout() => size = _arrange(
    constraints,
    ChildLayoutHelper.layoutChild,
    (child, at) => (child.parentData! as _Slot).offset = at,
  );

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _arrange(constraints, ChildLayoutHelper.dryLayoutChild, (_, _) {});

  Size _arrange(
    BoxConstraints constraints,
    ChildLayouter layout,
    void Function(RenderBox child, Offset at) place,
  ) {
    const gap = ComposerRow.gap;
    final width = constraints.maxWidth;
    final [lead, field, chips, send] = getChildrenAsList();
    final loose = BoxConstraints(maxWidth: width);
    final leadSize = layout(lead, loose);
    final sendSize = layout(send, loose);
    var chipsSize = layout(chips, loose);
    final beside =
        width - leadSize.width - chipsSize.width - sendSize.width - 2 * gap;
    final oneLine =
        beside >=
        math.min(ComposerRow.minField, width * ComposerRow.minShare);
    final fieldSize = layout(
      field,
      BoxConstraints.tightFor(
        width: math.max(0, oneLine ? beside : width - leadSize.width),
      ),
    );
    if (!oneLine) {
      chipsSize = layout(
        chips,
        BoxConstraints(maxWidth: math.max(0, width - sendSize.width - gap)),
      );
    }

    final top = [
      leadSize.height,
      fieldSize.height,
      if (oneLine) ...[chipsSize.height, sendSize.height],
    ].reduce(math.max);
    void centred(RenderBox child, Size size, double x, double y, double line) =>
        place(child, Offset(x, y + (line - size.height) / 2));
    centred(lead, leadSize, 0, 0, top);
    centred(field, fieldSize, leadSize.width, 0, top);
    if (oneLine) {
      final x = leadSize.width + fieldSize.width + gap;
      centred(chips, chipsSize, x, 0, top);
      centred(send, sendSize, x + chipsSize.width + gap, 0, top);
      return constraints.constrain(Size(width, top));
    }
    final below = math.max(chipsSize.height, sendSize.height);
    centred(chips, chipsSize, 0, top + gap, below);
    centred(send, sendSize, width - sendSize.width, top + gap, below);
    return constraints.constrain(Size(width, top + gap + below));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}
