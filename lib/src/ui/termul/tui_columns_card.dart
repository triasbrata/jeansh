// Jeansh's own, in termul's style: termul has no card of two lists.

import 'dart:math';

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_chrome.dart';
import 'tui_menu.dart';

/// A raised card under the control that opened it: [header] on top, such as a
/// search box, two lists side by side and a line of [hints] at the foot. It
/// keeps inside the window, and each list scrolls by itself. The lists are a
/// menu's: [TuiMenuCaption], [TuiMenuRow] and [TuiMenuRule].
class TuiColumnsCard extends StatelessWidget {
  const TuiColumnsCard({
    super.key,
    this.cardKey,
    required this.anchor,
    required this.header,
    required this.left,
    required this.right,
    required this.lines,
    required this.hints,
  });

  static const width = 540.0;

  /// The left list's share of the card.
  static const leftShare = .425;

  /// The lists' height, at the least and at the most, where the window has the
  /// room.
  static const leastBody = 216.0;
  static const mostBody = 420.0;

  /// Clear of the window's edges, and under [anchor].
  static const inset = 10.0;
  static const gap = 6.0;

  /// Where the card's top goes with no [anchor]: under a window's title bar.
  static const bare = 38.0;

  /// Above and below a list, as in a menu.
  static const listPadding = 6.0;

  /// On the card itself.
  final Key? cardKey;

  /// The control's place on the screen; null puts the card at the top left.
  final Rect? anchor;

  final Widget header;
  final List<Widget> left, right;

  /// The rows of the longer list, which the card is tall enough for.
  final int lines;

  final List<Widget> hints;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final size = MediaQuery.sizeOf(context);
    final wide = min(width, size.width - 2 * inset);
    final x = min(anchor?.left ?? inset, size.width - wide - inset);
    final y = (anchor?.bottom ?? bare - gap) + gap;
    final row = TermulCards.phone(context)
        ? TermulInputs.phoneHeight
        : TermulInputs.rowHeight;
    final body = TuiMenuCaption.height + 2 * listPadding + row * lines;
    Widget list(List<Widget> rows) => SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: listPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      ),
    );
    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: EdgeInsets.only(left: x, top: y),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: wide,
            maxHeight: max(0, size.height - y - inset),
          ),
          child: TuiRaised(
            key: cardKey,
            radius: TermulInputs.radius,
            child: SizedBox(
              width: wide,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(TermulInputs.rowInset * 2),
                    child: header,
                  ),
                  const TuiDivider(),
                  Flexible(
                    child: SizedBox(
                      height: body.clamp(leastBody, mostBody),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(width: wide * leftShare, child: list(left)),
                          VerticalDivider(
                            width: 1,
                            thickness: 1,
                            color: p.border,
                          ),
                          Expanded(child: list(right)),
                        ],
                      ),
                    ),
                  ),
                  const TuiDivider(),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: TuiMenuRow.inset,
                      vertical: 10,
                    ),
                    child: Wrap(spacing: 16, runSpacing: 4, children: hints),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What a list of a [TuiColumnsCard] says in place of rows: an icon, a few
/// words and what there is to do.
class TuiColumnsEmpty extends StatelessWidget {
  const TuiColumnsEmpty({
    super.key,
    required this.icon,
    required this.title,
    this.action,
  });

  final IconData icon;
  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        TuiMenuRow.inset,
        24,
        TuiMenuRow.inset,
        0,
      ),
      child: Column(
        children: [
          Icon(icon, size: 18, color: p.dim),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TermulInputs.row(p).copyWith(fontWeight: FontWeight.w600),
          ),
          if (action case final action?) ...[
            const SizedBox(height: 12),
            action,
          ],
        ],
      ),
    );
  }
}
