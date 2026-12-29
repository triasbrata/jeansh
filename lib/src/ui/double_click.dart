import 'package:flutter/gestures.dart';

/// Whether [press] is the second half of a double-click on [first]'s: the
/// primary button, within [within] and [slop] of it, by the presses' own
/// times and places, as `dragWindow` tells one. Never by a timer: an app busy
/// with the first click can let one run out while the second press waits to
/// be handled (#1088).
///
/// A press with no time, as a synthesized one has, says nothing about how long
/// after [first] it came, and is never half of a double-click.
bool isDoubleClick(
  PointerEvent first,
  PointerEvent press, {
  Duration within = kDoubleTapTimeout,
  double slop = kDoubleTapSlop,
}) =>
    press.buttons == kPrimaryButton &&
    press.timeStamp > Duration.zero &&
    press.timeStamp - first.timeStamp <= within &&
    (press.position - first.position).distance <= slop;
