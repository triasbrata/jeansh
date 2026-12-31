// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_tabs.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// TuiPanelTabs added, the v2 design's "Panel tabs".

import 'package:flutter/material.dart';

import '../../telemetry/tap_log.dart';

import 'termul_theme.dart';
import 'tui_button.dart';
import 'tui_text.dart';
import 'tui_tooltip.dart';

/// One of a panel's tabs: its name, the icon it wears while it is showing, and
/// a count in it, none shown at nothing. [counted] is what a screen reader is
/// told the number counts, as in "Processes, 5 running".
typedef TuiPanelTab = ({
  String label,
  IconData icon,
  int count,
  String counted,
});

/// The tabs at the head of a panel: the one showing is a soft button with its
/// icon, the others bare.
class TuiPanelTabs extends StatelessWidget {
  const TuiPanelTabs({
    super.key,
    required this.tabs,
    required this.index,
    required this.onChanged,
    this.size = TuiButtonSize.medium,
    this.compact = false,
    this.keys,
    this.iconsOnly = false,
    this.fit = false,
  });

  final List<TuiPanelTab> tabs;
  final int index;
  final ValueChanged<int> onChanged;

  /// See [TuiButton.size] and [TuiButton.compact], for a panel's low head.
  final TuiButtonSize size;
  final bool compact;

  /// The tabs' own keys, one each, where something has to find them.
  final List<Key>? keys;

  /// Every tab its icon alone, the word in a tooltip: a panel too narrow for
  /// the words.
  final bool iconsOnly;

  /// [iconsOnly] wherever the words are wider than the room, as large text on a
  /// narrow phone makes them. Counts are not measured.
  final bool fit;

  @override
  Widget build(BuildContext context) => fit && !iconsOnly
      ? LayoutBuilder(
          builder: (context, box) =>
              _row(context, _width(context) > box.maxWidth),
        )
      : _row(context, iconsOnly);

  /// The row with every word in it, the picked tab's icon before its own.
  double _width(BuildContext context) => [
    for (final (i, tab) in tabs.indexed)
      (i > 0 ? 8.0 : 0.0) +
          TuiButton.widthOf(
            context,
            tab.label,
            size: size,
            compact: compact,
            leading: i == index,
          ),
  ].fold(0, (sum, width) => sum + width);

  Widget _row(BuildContext context, bool iconsOnly) {
    final p = TermulThemeData.of(context).palette;
    return Row(
      children: [
        for (final (i, tab) in tabs.indexed) ...[
          if (i > 0) SizedBox(width: iconsOnly ? 2 : 8),
          _named(
            tab,
            iconsOnly,
            TuiButton(
              key: keys?[i],
              label: tab.label,
              count: tab.count,
              spoken: tab.count > 0
                  ? '${tab.label}, ${tab.count} ${tab.counted}'
                  : null,
              size: size,
              compact: compact,
              logName: 'Panel tab ${tab.label}',
              variant: i == index
                  ? TuiButtonVariant.soft
                  : TuiButtonVariant.ghost,
              selected: i == index,
              icon: iconsOnly ? tab.icon : null,
              leading: i == index && !iconsOnly
                  ? Icon(tab.icon, size: TermulButtons.icon, color: p.accent)
                  : null,
              onPressed: () => onChanged(i),
            ),
          ),
        ],
      ],
    );
  }

  // The button says its own word: the tooltip would say it a second time.
  Widget _named(TuiPanelTab tab, bool iconsOnly, Widget button) => iconsOnly
      ? TuiTooltip(
          message: tab.label,
          excludeFromSemantics: true,
          child: button,
        )
      : button;
}

class TuiTabs extends StatelessWidget {
  const TuiTabs({
    super.key,
    required this.tabs,
    required this.index,
    required this.onChanged,
  });

  final List<String> tabs;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;

    return Container(
      height: 32,
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < tabs.length; i++)
            _Tab(
              label: tabs[i],
              selected: i == index,
              onTap: () {
                // The place, never the label: a tab's name may be a host's.
                logTap(context, 'tab ${i + 1}', 'tab');
                onChanged(i);
              },
            ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: TuiText('+ split', tone: TuiTextTone.dim, size: 11),
          ),
        ],
      ),
    );
  }
}

class _Tab extends StatefulWidget {
  const _Tab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Semantics(
          button: true,
          selected: widget.selected,
          label: widget.label,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: widget.selected
                  ? p.panel
                  : (_hover
                        ? p.surface.withValues(alpha: 0.4)
                        : Colors.transparent),
              border: Border(
                bottom: BorderSide(
                  color: widget.selected ? p.accent : Colors.transparent,
                  width: 2,
                ),
              ),
            ),
            child: TuiText(
              widget.label,
              size: 12,
              bold: widget.selected,
              tone: widget.selected ? TuiTextTone.accent : TuiTextTone.muted,
            ),
          ),
        ),
      ),
    );
  }
}
