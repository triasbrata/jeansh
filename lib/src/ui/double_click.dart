import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:win32/win32.dart' show GetDoubleClickTime;

import '../platform.dart';

/// How long after a mouse's press the next is still its second click.
/// Flutter's own 300 ms, [kDoubleTapTimeout], is a touch's: a slower hand, or
/// a loaded machine, sends the second press later.
///
/// Windows says what the user set. macOS and Linux would need a native
/// channel for it (NSEvent.doubleClickInterval, GTK's
/// gtk-double-click-time), so they get their defaults: 500 ms and 400 ms.
Duration get mouseDoubleClickTime {
  final ms = switch (defaultTargetPlatform) {
    TargetPlatform.windows => Platform.isWindows ? GetDoubleClickTime() : 0,
    TargetPlatform.linux => 400,
    _ => 500,
  };
  return Duration(milliseconds: ms > 0 ? ms : 500);
}

/// Whether [press] is the second half of a double-click on [first]'s: the
/// primary button, within [within] and [slop] of it, by the presses' own
/// times and places, as `dragWindow` tells one. Never by a timer: an app busy
/// with the first click can let one run out while the second press waits to
/// be handled (#1088).
///
/// [within] is a mouse's time on a desktop and a touch's on a phone, unless
/// the caller says.
///
/// A press with no time, as a synthesized one has, says nothing about how long
/// after [first] it came, and is never half of a double-click.
bool isDoubleClick(
  PointerEvent first,
  PointerEvent press, {
  Duration? within,
  double slop = kDoubleTapSlop,
}) =>
    press.buttons == kPrimaryButton &&
    press.timeStamp > Duration.zero &&
    press.timeStamp - first.timeStamp <=
        (within ?? (isDesktop ? mouseDoubleClickTime : kDoubleTapTimeout)) &&
    (press.position - first.position).distance <= slop;
