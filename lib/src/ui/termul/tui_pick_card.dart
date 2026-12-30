// Jeansh's own, in termul's style: termul has no card of rows over a box.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../title_bar.dart';
import 'termul_palette.dart';
import 'termul_theme.dart';
import 'tui_fill.dart';
import 'tui_text.dart';

/// A row of a [showTuiPickCard], and what picking it gives.
typedef TuiPickCardRow<T> = ({Key key, T value, String text, bool accent});

/// A card of [rows] under [title], over the box at [anchor] and in its width:
/// what a box at the foot of the window had before, to take one back. It is
/// no taller than 60 % of what the keyboard leaves of the window, never over
/// the title bar, and its rows scroll under the title. A short window gives
/// it three rows all the same, over the box if it has to. The page behind is
/// dimmed lightly; Esc or a tap beside it gives null.
///
/// With a keyboard on the screen the box keeps the focus, so the keyboard
/// stays; else ↑ ↓ and Enter pick a row.
Future<T?> showTuiPickCard<T>(
  BuildContext context, {
  required BuildContext anchor,
  required String title,
  required List<TuiPickCardRow<T>> rows,
  Key? cardKey,
}) {
  final at = anchor.findRenderObject()! as RenderBox;
  final from = at.localToGlobal(Offset.zero);
  // The window as the card's route sees it: a page under a Scaffold is told
  // of no keyboard.
  final screen = MediaQuery.of(
    Navigator.of(context, rootNavigator: true).context,
  );
  // The box stands on the foot of the window: how far over the keyboard its
  // top is holds as the keyboard comes and goes.
  final over =
      screen.size.height -
      math.max(screen.viewInsets.bottom, screen.viewPadding.bottom) -
      from.dy;
  final right = screen.size.width - from.dx - at.size.width;
  final keyboard = screen.viewInsets.bottom > 0;
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: TermulCards.lightScrim(TermulThemeData.of(context).palette),
    transitionDuration: Duration.zero,
    requestFocus: !keyboard,
    pageBuilder: (ctx, _, _) {
      final media = MediaQuery.of(ctx);
      final left = media.size.height - media.viewInsets.bottom;
      final top =
          math.max(
            media.viewPadding.top,
            drawsInTitleBar
                ? math.max(windowButtonsHeight, titleBar.value.height)
                : 0.0,
          ) +
          _gap;
      final line = media.textScaler.scale(13) * 1.45;
      // The title and three rows of two lines.
      final least = 48 + 3 * (16 + 2 * line);
      final foot =
          media.size.height -
          math.max(media.viewInsets.bottom, media.viewPadding.bottom) -
          over -
          _gap;
      return CustomSingleChildLayout(
        delegate: _OverBox(
          left: from.dx,
          right: right,
          top: top,
          foot: foot,
          tallest: math.max(
            0,
            math.min(
              math.max(left * .6, least),
              math.max(foot - top, math.min(least, left - top - _gap)),
            ),
          ),
        ),
        child: TuiRaised(
          key: cardKey,
          radius: const BorderRadius.all(Radius.circular(14)),
          child: _PickList<T>(title: title, rows: rows, keys: !keyboard),
        ),
      );
    },
  );
}

const _gap = 8.0;

/// The box's width, standing on [foot] and growing up to [top] at most.
class _OverBox extends SingleChildLayoutDelegate {
  const _OverBox({
    required this.left,
    required this.right,
    required this.top,
    required this.foot,
    required this.tallest,
  });

  final double left, right, top, foot, tallest;

  /// Never off the window, as one made narrower would put it.
  double _width(double window) =>
      math.max(0, math.min(window - left - right, window - 2 * _gap));

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints screen) =>
      BoxConstraints.tightFor(width: _width(screen.maxWidth))
          .copyWith(maxHeight: tallest);

  @override
  Offset getPositionForChild(Size screen, Size child) => Offset(
    math.max(_gap, math.min(left, screen.width - _gap - child.width)),
    math.max(top, foot - child.height),
  );

  @override
  bool shouldRelayout(_OverBox old) =>
      old.left != left ||
      old.right != right ||
      old.top != top ||
      old.foot != foot ||
      old.tallest != tallest;
}

class _PickList<T> extends StatefulWidget {
  const _PickList({
    required this.title,
    required this.rows,
    required this.keys,
  });

  final String title;
  final List<TuiPickCardRow<T>> rows;

  /// Whether the card takes the focus, and with it the keys.
  final bool keys;

  @override
  State<_PickList<T>> createState() => _PickListState<T>();
}

class _PickListState<T> extends State<_PickList<T>> {
  int _at = 0;
  late final _rows = [for (final _ in widget.rows) GlobalKey()];

  /// Whether there is more over, and under, what is on show.
  bool _above = false, _below = false;

  bool _sees(ScrollMetrics m) {
    final above = m.extentBefore > .5, below = m.extentAfter > .5;
    if (above != _above || below != _below) {
      setState(() {
        _above = above;
        _below = below;
      });
    }
    return false;
  }

  void _pick(int i) => Navigator.pop(context, widget.rows[i].value);

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || widget.rows.isEmpty) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      final step = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
      setState(() => _at = (_at + step) % widget.rows.length);
      _reveal();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _pick(_at);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Scrolls the picked row into sight, from whichever side it is off.
  void _reveal() {
    final row = _rows[_at].currentContext;
    if (row == null) return;
    for (final policy in const [
      ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    ]) {
      Scrollable.ensureVisible(row, alignmentPolicy: policy);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    Widget fade({required bool top}) => Positioned(
      key: ValueKey(top ? 'pick-card-fade-top' : 'pick-card-fade-bottom'),
      left: 0,
      right: 0,
      top: top ? 0 : null,
      bottom: top ? null : 0,
      height: 24,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: TuiFillDecoration(
            gradient: LinearGradient(
              begin: top ? Alignment.topCenter : Alignment.bottomCenter,
              end: top ? Alignment.bottomCenter : Alignment.topCenter,
              colors: [p.panel, p.panel.withValues(alpha: 0)],
            ),
          ),
        ),
      ),
    );
    return Focus(
      autofocus: widget.keys,
      onKeyEvent: _key,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: TuiText(widget.title, size: 10, tone: TuiTextTone.dim),
          ),
          Flexible(
            child: Stack(
              children: [
                NotificationListener<ScrollMetricsNotification>(
                  onNotification: (n) => _sees(n.metrics),
                  child: NotificationListener<ScrollUpdateNotification>(
                    onNotification: (n) => _sees(n.metrics),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (i, row) in widget.rows.indexed)
                            KeyedSubtree(key: _rows[i], child: _row(p, i, row)),
                        ],
                      ),
                    ),
                  ),
                ),
                if (_above) fade(top: true),
                if (_below) fade(top: false),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(TermulPalette p, int i, TuiPickCardRow<T> row) => Semantics(
    key: row.key,
    container: true,
    button: true,
    selected: i == _at,
    child: TuiPickRow(
      onPoint: () {
        if (i != _at) setState(() => _at = i);
      },
      onTap: () => _pick(i),
      borderRadius: TermulInputs.radius,
      // The card keeps the focus: Enter is for the picked row.
      canRequestFocus: false,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: i == _at ? p.selection : null,
          borderRadius: TermulInputs.radius,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: TuiText(
            row.text,
            tone: row.accent ? TuiTextTone.accent : TuiTextTone.normal,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    ),
  );
}
