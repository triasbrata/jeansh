// Jeansh's own, in termul's style: the bar over a view.

import 'package:flutter/material.dart';

import 'termul_theme.dart';

/// The one bar over a view that stands in another's place: [child], and [end]
/// at its end, on the sidebar's ground with a line under it.
class TuiViewBar extends StatelessWidget {
  const TuiViewBar({super.key, required this.child, this.end});

  final Widget child;
  final Widget? end;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 4, 8, 4),
      constraints: const BoxConstraints(minHeight: 40),
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          Expanded(child: child),
          ?end,
        ],
      ),
    );
  }
}
