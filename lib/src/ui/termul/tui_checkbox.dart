// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_checkbox.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// Drawn as the v2 design's checkbox (TermulInputs). A TuiCheckboxRow given a
// label is one control, tapped anywhere; TuiRadioRow, its radio, and
// TuiRowWords, the two lines in either, are Jeansh's own.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_text.dart';

/// Rounded square checkbox — SQL filter rows, multi-select lists.
///
/// Prefer [TuiSwitch] for settings toggles. Use [tristate] when a parent row
/// represents a mixed selection (`value == null` → indeterminate).
class TuiCheckbox extends StatelessWidget {
  const TuiCheckbox({
    super.key,
    required this.value,
    required this.onChanged,
    this.label,
    this.tristate = false,
    this.dense = false,
  }) : assert(tristate || value != null);

  /// `true` / `false`, or `null` when [tristate] and selection is mixed.
  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final String? label;

  /// Cycles unchecked → checked → indeterminate when true.
  final bool tristate;
  final bool dense;

  bool get _checked => value == true;
  bool get _indeterminate => tristate && value == null;

  void _tap() {
    final cb = onChanged;
    if (cb == null) return;
    if (!tristate) {
      cb(!(value ?? false));
      return;
    }
    // unchecked → checked → indeterminate → unchecked
    if (value == false) {
      cb(true);
    } else if (value == true) {
      cb(null);
    } else {
      cb(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final enabled = onChanged != null;
    const size = 16.0;

    final Color border;
    final Color fill;
    final Color mark;

    if (_checked || _indeterminate) {
      border = p.accent;
      fill = p.accent;
      mark = p.isLight ? p.panel : p.bg;
    } else {
      border = TermulInputs.strong(p);
      fill = p.panel;
      mark = p.text;
    }

    final box = Semantics(
      checked: _indeterminate ? null : _checked,
      mixed: _indeterminate,
      enabled: enabled,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? _tap : null,
        child: TuiHover(
          builder: (context, hovered) => AnimatedContainer(
            duration: const Duration(milliseconds: 80),
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: fill,
              borderRadius: TermulInputs.checkRadius,
              border: Border.all(
                color: hovered && enabled ? p.accent : border,
                width: 1.5,
              ),
            ),
            child: _checked
                ? Text(
                    '✓',
                    style: TextStyle(
                      fontFamily: TermulFonts.ui,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: mark,
                      height: 1,
                    ),
                  )
                : _indeterminate
                ? Container(width: 8, height: 2, color: mark)
                : null,
          ),
        ),
      ),
    );
    final faded = enabled
        ? box
        : Opacity(opacity: TermulInputs.disabled, child: box);

    if (label == null) return faded;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? _tap : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          faded,
          const SizedBox(width: 10),
          Flexible(
            child: TuiText(
              label!,
              size: dense ? 12 : 13,
              tone: enabled ? TuiTextTone.normal : TuiTextTone.dim,
            ),
          ),
        ],
      ),
    );
  }
}

/// Checkbox + trailing content (e.g. a filter condition row).
///
/// With a [label] the whole row is the one control: tapped and reached with the
/// keyboard anywhere, and read as that.
class TuiCheckboxRow extends StatelessWidget {
  const TuiCheckboxRow({
    super.key,
    required this.value,
    required this.onChanged,
    required this.child,
    this.tristate = false,
    this.dense = true,
    this.label,
    this.touch = false,
    this.button = false,
  });

  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final Widget child;
  final bool tristate;
  final bool dense;

  /// Jeansh: what a screen reader says for the whole row.
  final String? label;

  /// Jeansh: tall enough for a finger, as on a phone. For a row with a
  /// [label].
  final bool touch;

  /// Jeansh: announced as a button named by [label] alone, keeping the child's
  /// own semantics (such as a description) inside it.
  final bool button;

  /// Jeansh: how tall a row with a [label] is around a [TuiRowWords] of two
  /// short lines, for a list that shows whole rows only.
  static double extentOf(BuildContext context, {bool touch = false}) {
    final p = TermulThemeData.of(context).palette;
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle style) =>
        (scaler.scale(style.fontSize!) * style.height!).ceilToDouble();
    return math.max(
      _ChoiceControl.minHeight(touch),
      line(TermulInputs.row(p)) +
          line(TermulInputs.note(p)) +
          2 * _ChoiceControl.padding(touch),
    );
  }

  @override
  Widget build(BuildContext context) {
    final box = TuiCheckbox(
      value: value,
      onChanged: onChanged,
      tristate: tristate,
      dense: dense,
    );
    final label = this.label;
    if (label == null) {
      return Row(
        children: [
          box,
          SizedBox(width: _ChoiceControl.gap(dense)),
          Expanded(child: child),
        ],
      );
    }
    return _ChoiceControl(
      label: label,
      checked: value,
      onTap: onChanged == null ? null : box._tap,
      dense: dense,
      touch: touch,
      button: button,
      excludeSemantics: !button,
      mark: button ? ExcludeSemantics(child: box) : box,
      child: child,
    );
  }
}

/// Jeansh: one choice of several of which only one holds, the radio beside
/// [TuiCheckboxRow], as tall and as far from its words. The whole row is the
/// control. It draws its [label], with [note] under it.
class TuiRadioRow extends StatelessWidget {
  const TuiRadioRow({
    super.key,
    required this.selected,
    required this.onSelected,
    required this.label,
    this.note,
    this.dense = true,
    this.touch = false,
    this.shrink = false,
    this.button = false,
    this.below,
  });

  final bool selected;

  /// Null where it cannot be chosen.
  final VoidCallback? onSelected;

  final String label;

  /// What the choice means, under the label.
  final String? note;

  final bool dense;
  final bool touch;

  /// As wide as its words, to stand beside others in a line.
  final bool shrink;

  /// Jeansh: announced as a button named by [label] alone, keeping [note] as
  /// its own node inside it.
  final bool button;

  /// Jeansh: extra content drawn below [label] and [note], such as a preview.
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final enabled = onSelected != null;
    final mark = TuiHover(
      builder: (context, hovered) => Container(
        width: 16,
        height: 16,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: p.panel,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected || (hovered && enabled)
                ? p.accent
                : TermulInputs.strong(p),
            width: 1.5,
          ),
        ),
        child: selected
            ? Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: p.accent,
                  shape: BoxShape.circle,
                ),
              )
            : null,
      ),
    );
    return _ChoiceControl(
      label: button || note == null ? label : '$label, $note',
      checked: selected,
      exclusive: true,
      button: button,
      excludeSemantics: !button,
      onTap: onSelected,
      dense: dense,
      touch: touch,
      shrink: shrink,
      mark: ExcludeSemantics(
        excluding: button,
        child: enabled
            ? mark
            : Opacity(opacity: TermulInputs.disabled, child: mark),
      ),
      child: TuiRowWords(
        title: label,
        note: note,
        muted: !enabled,
        wrap: true,
        separateNote: button,
        below: below,
      ),
    );
  }
}

/// Jeansh: what a choice's row says: its name, and a quieter line under it.
class TuiRowWords extends StatelessWidget {
  const TuiRowWords({
    super.key,
    required this.title,
    this.note,
    this.more,
    this.titleLines = 1,
    this.muted = false,
    this.warning = false,
    this.wrap = false,
    this.separateNote = false,
    this.below,
  });

  final String title;
  final String? note;

  /// A further quiet line, such as what choosing it does: it wraps.
  final String? more;

  /// How many lines the name may take before it is cut.
  final int titleLines;

  /// The name of a choice that cannot be made.
  final bool muted;

  /// The note is why not, in the warning colour.
  final bool warning;

  /// Words too long for the row go on to a next line, rather than end in …
  final bool wrap;

  /// Jeansh: keeps [note] as its own semantics node while hiding [title] and
  /// [below] from the enclosing button's label.
  final bool separateNote;

  /// Jeansh: extra content drawn below the words, such as a preview.
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    Text line(String words, TextStyle style, [int? lines = 1]) => Text(
      words,
      maxLines: wrap ? null : lines,
      overflow: wrap || lines == null ? null : TextOverflow.ellipsis,
      style: style,
    );
    final titleLine = line(
      title,
      TermulInputs.row(p, muted ? p.muted : p.text),
      titleLines,
    );
    final noteLine = note == null
        ? null
        : line(note!, TermulInputs.note(p, warning ? p.yellow : p.muted));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (separateNote) ExcludeSemantics(child: titleLine) else titleLine,
        if (noteLine != null)
          if (separateNote)
            Semantics(container: true, child: noteLine)
          else
            noteLine,
        if (more case final more?)
          line(more, TermulInputs.note(p, p.muted), null),
        if (below case final below?) ...[
          const SizedBox(height: 4),
          if (separateNote) ExcludeSemantics(child: below) else below,
        ],
      ],
    );
  }
}

/// A row that is one control: its mark, then what it says.
class _ChoiceControl extends StatelessWidget {
  const _ChoiceControl({
    required this.label,
    required this.checked,
    required this.onTap,
    required this.mark,
    required this.child,
    required this.dense,
    required this.touch,
    this.exclusive = false,
    this.shrink = false,
    this.button = false,
    this.excludeSemantics = true,
  });

  static double minHeight(bool touch) =>
      touch ? TermulInputs.phoneHeight : TermulInputs.rowHeight;
  static double padding(bool touch) => touch ? 6 : 4;
  static double gap(bool dense) => dense ? 8 : 10;

  final String label;

  /// Null where a tristate box is neither.
  final bool? checked;
  final VoidCallback? onTap;
  final Widget mark;
  final Widget child;
  final bool dense;
  final bool touch;

  /// A radio: ticking one unticks the others.
  final bool exclusive;
  final bool shrink;
  final bool button;
  final bool excludeSemantics;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: button ? true : null,
    inMutuallyExclusiveGroup: exclusive ? true : null,
    checked: checked,
    mixed: checked == null ? true : null,
    enabled: onTap != null,
    label: label,
    excludeSemantics: excludeSemantics,
    onTap: onTap,
    // A card under the row has a ground of its own, which would hide the
    // wash of a hover or of the keyboard.
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        excludeFromSemantics: !excludeSemantics,
        borderRadius: TermulInputs.rowRadius,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight(touch)),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: padding(touch)),
            child: Row(
              mainAxisSize: shrink ? MainAxisSize.min : MainAxisSize.max,
              children: [
                mark,
                SizedBox(width: gap(dense)),
                if (shrink) Flexible(child: child) else Expanded(child: child),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
