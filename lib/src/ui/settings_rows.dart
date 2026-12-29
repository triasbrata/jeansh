/// The controls of the v2 Settings pages (designs S19 and S23p): a row of a
/// name, a line on it and its control, a hairline under each on a wide page
/// and a card each on a phone; a segmented choice; and a box that opens a
/// list.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'settings_index.dart' show SettingsScope;
import 'termul/termul_theme.dart';
import 'termul/tui_text.dart';

class SettingRow extends StatelessWidget {
  const SettingRow({
    super.key,
    required this.title,
    this.subtitle,
    this.control,
    this.below,
    this.controlShare = 0.6,
  });

  final String title;
  final String? subtitle;

  /// At the row's end.
  final Widget? control;

  /// Drawn under the name across the whole row: swatches, a list of buttons.
  final Widget? below;

  /// The most of the row [control] may take; less where that keeps the name
  /// unwrapped, and on a phone its line too, and [control] still has half the
  /// row.
  final double controlShare;

  double _mostForControl(
    BuildContext context,
    double row, {
    required bool wide,
  }) {
    final most = row * controlShare;
    double beside(String words, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(
          text: words,
          style: DefaultTextStyle.of(context).style.merge(style),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final room = row - 12 - painter.width.ceilToDouble();
      painter.dispose();
      return room;
    }

    final forName = beside(title, _Name.style(context));
    // A wide page's lines are long: keeping one whole would wrap the control.
    final forBoth = switch (subtitle) {
      final sub? when !wide => math.min(
        forName,
        beside(sub, TuiText.styleOf(context, size: 12)),
      ),
      _ => forName,
    };
    for (final room in [forBoth, forName]) {
      if (room >= row / 2) return math.min(room, most);
    }
    return most;
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final scope = SettingsScope.of(context);
    final wide = scope?.wide ?? true;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _Name(title, query: scope?.anchors.query),
                    if (subtitle case final sub?)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: TuiText(sub, tone: TuiTextTone.dim, size: 12),
                      ),
                  ],
                ),
              ),
              if (control case final control?) ...[
                const SizedBox(width: 12),
                // Never the whole row, so the name keeps room on a narrow
                // page.
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: _mostForControl(
                      context,
                      constraints.maxWidth,
                      wide: wide,
                    ),
                  ),
                  child: control,
                ),
              ],
            ],
          ),
        ),
        if (below case final below?) ...[const SizedBox(height: 10), below],
      ],
    );
    if (wide) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: p.border)),
        ),
        child: body,
      );
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(8),
      ),
      child: body,
    );
  }
}

/// A row's name, with what the search typed picked out in the accent.
class _Name extends StatelessWidget {
  const _Name(this.title, {this.query});

  final String title;
  final ValueNotifier<String>? query;

  static TextStyle style(BuildContext context) =>
      TermulInputs.text(TermulThemeData.of(context).palette)
          .copyWith(fontWeight: FontWeight.w600);

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final style = _Name.style(context);
    final query = this.query;
    if (query == null) return Text(title, style: style);
    return ValueListenableBuilder<String>(
      valueListenable: query,
      builder: (context, q, _) {
        final spans = matchSpans(title, q, style.copyWith(color: p.accent));
        return Text.rich(TextSpan(style: style, children: spans));
      },
    );
  }
}

/// [text] cut where the words of [query] are in it, those parts in [lit].
List<TextSpan> matchSpans(String text, String query, TextStyle lit) {
  final lower = text.toLowerCase();
  final marked = List<bool>.filled(text.length, false);
  for (final word in query.toLowerCase().split(RegExp(r'\s+'))) {
    if (word.isEmpty) continue;
    for (var i = lower.indexOf(word); i >= 0; i = lower.indexOf(word, i + 1)) {
      marked.fillRange(i, i + word.length, true);
    }
  }
  final spans = <TextSpan>[];
  var start = 0;
  for (var i = 1; i <= text.length; i++) {
    if (i == text.length || marked[i] != marked[start]) {
      spans.add(
        TextSpan(
          text: text.substring(start, i),
          style: marked[start] ? lit : null,
        ),
      );
      start = i;
    }
  }
  return spans;
}

/// A few choices side by side in one box, the picked one raised.
class SegmentedChoice<T> extends StatelessWidget {
  const SegmentedChoice({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.focusable = false,
  });

  /// Each choice reached with Tab and picked with Space.
  final bool focusable;

  final List<({T value, String label, IconData? icon, Color? color})> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: p.sidebar,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.border),
      ),
      child: Wrap(
        spacing: 2,
        runSpacing: 2,
        children: [
          for (final o in options)
            _Segment(
              label: o.label,
              icon: o.icon,
              color: o.color ?? p.text,
              selected: o.value == value,
              onTap: () => onChanged(o.value),
              focusable: focusable,
            ),
        ],
      ),
    );
  }
}

class _Segment extends StatefulWidget {
  const _Segment({
    required this.label,
    required this.icon,
    required this.color,
    required this.selected,
    required this.onTap,
    required this.focusable,
  });

  final String label;
  final IconData? icon;
  final Color color;
  final bool selected;
  final VoidCallback onTap;
  final bool focusable;

  @override
  State<_Segment> createState() => _SegmentState();
}

class _SegmentState extends State<_Segment> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.focusable) return _segment(context);
    return FocusableActionDetector(
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      onShowFocusHighlight: (focused) => setState(() => _focused = focused),
      child: _segment(context),
    );
  }

  Widget _segment(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final label = widget.label;
    final selected = widget.selected;
    final color = widget.color;
    final onTap = widget.onTap;
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: selected ? p.surface : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: widget.focusable
                  ? Border.all(
                      color: _focused ? p.accent : Colors.transparent,
                    )
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.icon case final icon?) ...[
                  Icon(icon, size: 14, color: color),
                  const SizedBox(width: 6),
                ],
                Text(
                  label,
                  style: TermulInputs.note(p, color).copyWith(
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A box showing the pick, with a chevron: a tap asks [onTap] for another.
class SelectBox extends StatelessWidget {
  const SelectBox({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
    this.family,
  });

  /// What is picked, for a screen reader and the tests: the setting's name.
  final String label;

  final String value;

  /// The font [value] is drawn in, when it names a font.
  final String? family;

  /// Given the box's own context, to anchor a menu to it.
  final ValueChanged<BuildContext>? onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final onTap = this.onTap;
    void tap() => onTap?.call(context);
    return Semantics(
      container: true,
      button: true,
      label: label,
      value: value,
      excludeSemantics: true,
      onTap: onTap == null ? null : tap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap == null ? null : tap,
          child: Container(
            constraints: const BoxConstraints(minWidth: 140, maxWidth: 240),
            padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
            decoration: BoxDecoration(
              color: p.sidebar,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TermulInputs.note(
                      p,
                      p.text,
                    ).copyWith(fontFamily: family),
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Icons.expand_more, size: 16, color: p.dim),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
