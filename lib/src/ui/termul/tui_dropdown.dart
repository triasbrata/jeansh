// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_dropdown.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// A control's Semantics is its own node (container: true), so its word is
// not merged into whatever is around it: a screen reader, an e2e flow and a
// finder can each reach it by that word.
// Its label is written and set as [TuiField]'s.
// The box and the open list are drawn as the v2 design's (TermulInputs).
// A [TuiDropdown.tag] beside the label, and a × that clears what is picked
// ([TuiDropdown.onClear]), as the database editor's optional Host has.
// The closed box is a widget of its own ([TuiDropdownBox]), so a field that
// opens its own menu looks the same, and has a field's corners.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_menu.dart';
import 'tui_text.dart';
import 'tui_tooltip.dart';

/// One row in [TuiDropdown] / [showTuiDropdownMenu].
class TuiDropdownOption<T> {
  const TuiDropdownOption({
    required this.value,
    required this.label,
    this.subtitle,
    this.enabled = true,
  });

  final T value;
  final String label;
  final String? subtitle;
  final bool enabled;
}

/// When option count is at or above this, the menu shows a filter field.
const tuiDropdownSearchThreshold = 8;

/// Form dropdown for long lists (jump host, DB type, port-forward host).
///
/// Closed state matches [TuiField]. Opens a raised panel with optional search
/// and a scrollable list. Prefer [TuiSelect] for a handful of choices.
class TuiDropdown<T> extends StatefulWidget {
  const TuiDropdown({
    super.key,
    required this.label,
    required this.options,
    required this.value,
    this.onChanged,
    this.hint = 'Select…',
    this.errorText,
    this.enabled = true,
    this.searchable,
    this.maxMenuHeight = 280,
    this.emptyLabel = 'None',
    this.allowClear = false,
    this.tag,
    this.onClear,
    this.clearLabel,
  });

  /// A word in a pill after the label, such as `optional`.
  final String? tag;

  /// Where set, a × in the box calls it; [clearLabel] names that button.
  final VoidCallback? onClear;
  final String? clearLabel;

  final String label;
  final List<TuiDropdownOption<T>> options;
  final T? value;
  final ValueChanged<T?>? onChanged;
  final String hint;
  final String? errorText;
  final bool enabled;

  /// `null` = auto when [options.length] ≥ [tuiDropdownSearchThreshold].
  final bool? searchable;
  final double maxMenuHeight;

  /// Shown for a null [value] when [allowClear] is used as a menu row.
  final String emptyLabel;
  final bool allowClear;

  @override
  State<TuiDropdown<T>> createState() => _TuiDropdownState<T>();
}

class _TuiDropdownState<T> extends State<TuiDropdown<T>> {
  TuiDropdownOption<T>? get _selected {
    if (widget.value == null) return null;
    for (final o in widget.options) {
      if (o.value == widget.value) return o;
    }
    return null;
  }

  Future<void> _pick() async {
    if (!widget.enabled || widget.onChanged == null) return;
    final picked = await showTuiDropdownMenu<T>(
      context,
      anchor: context,
      options: widget.options,
      value: widget.value,
      searchable:
          widget.searchable ??
          widget.options.length >= tuiDropdownSearchThreshold,
      maxHeight: widget.maxMenuHeight,
      allowClear: widget.allowClear,
      emptyLabel: widget.emptyLabel,
    );
    if (picked == _DropdownSentinel.clear) {
      widget.onChanged!(null);
    } else if (picked is T) {
      widget.onChanged!(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    return TuiDropdownBox(
      label: widget.label,
      value: selected?.label,
      subtitle: selected?.subtitle,
      hint: widget.hint,
      tag: widget.tag,
      errorText: widget.errorText,
      enabled: widget.enabled && widget.onChanged != null,
      onClear: widget.onClear,
      clearLabel: widget.clearLabel,
      // The list opens from this state's own context, under the whole field.
      onTap: (_) => _pick(),
    );
  }
}

/// [TuiDropdown]'s closed box under its label, also for a field that opens a
/// menu or a sheet of its own.
class TuiDropdownBox extends StatefulWidget {
  const TuiDropdownBox({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
    this.subtitle,
    this.hint = 'Select…',
    this.icon,
    this.tag,
    this.errorText,
    this.enabled = true,
    this.onClear,
    this.clearLabel,
    this.semanticLabel,
  });

  final String label;

  /// What the box shows; [hint], dimmed, when null.
  final String? value;
  final String? subtitle;
  final String hint;

  /// Drawn before the value.
  final IconData? icon;

  /// A word in a pill after the label, such as `optional`.
  final String? tag;
  final String? errorText;
  final bool enabled;

  /// Where set, a × in the box calls it; [clearLabel] names that button.
  final VoidCallback? onClear;
  final String? clearLabel;

  /// Where set, the whole field is one button a screen reader calls this.
  final String? semanticLabel;

  /// Opens the choices from [anchor], the box, done when they close.
  final Future<void> Function(BuildContext anchor) onTap;

  @override
  State<TuiDropdownBox> createState() => _TuiDropdownBoxState();
}

class _TuiDropdownBoxState extends State<TuiDropdownBox> {
  var _open = false;
  var _hovered = false;
  var _focused = false;

  Future<void> _tap(BuildContext anchor) async {
    setState(() => _open = true);
    try {
      await widget.onTap(anchor);
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final error = widget.errorText;
    final hasError = error != null && error.isNotEmpty;
    final value = widget.value;
    final active = widget.enabled;
    final named = widget.semanticLabel;

    final edge = hasError
        ? p.red
        : active && (_open || _focused)
        ? p.accent
        : active && _hovered
        ? TermulInputs.strong(p)
        : p.border;

    return Semantics(
      container: true,
      button: true,
      enabled: active,
      label: named ?? widget.label,
      value: named == null ? value : null,
      excludeSemantics: named != null,
      onTap: named != null && active ? () => _tap(context) : null,
      child: Opacity(
        opacity: active ? 1 : TermulInputs.disabled,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: 6,
              children: [
                // Flexible, so a narrow box wraps the label as before.
                Flexible(
                  child: Text(
                    widget.label,
                    style: TermulInputs.label(p)
                        .copyWith(color: hasError ? p.red : null),
                  ),
                ),
                if (widget.tag case final tag?)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      color: p.text.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: TuiText(tag, tone: TuiTextTone.muted, size: 10),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Material(
              color: Colors.transparent,
              child: Builder(
                builder: (anchor) => InkWell(
                  onTap: active ? () => _tap(anchor) : null,
                  onHover: (on) => setState(() => _hovered = on),
                  onFocusChange: (on) => setState(() => _focused = on),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 80),
                    constraints: BoxConstraints(
                      minHeight: TermulCards.phone(context)
                          ? TermulInputs.phoneHeight
                          : TermulInputs.height,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: p.panel,
                      borderRadius: TermulInputs.fieldRadius(context),
                      border: Border.all(color: edge),
                    ),
                    child: Row(
                      children: [
                        if (widget.icon case final icon?) ...[
                          Icon(icon, size: 16, color: p.muted),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                value ?? widget.hint,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TermulInputs.text(
                                  p,
                                ).copyWith(color: value == null ? p.dim : null),
                              ),
                              if (widget.subtitle case final subtitle?)
                                Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TermulInputs.note(p),
                                ),
                            ],
                          ),
                        ),
                        if (widget.onClear != null)
                          Semantics(
                            container: true,
                            button: true,
                            label: widget.clearLabel,
                            child: TuiTooltip(
                              message: widget.clearLabel ?? '',
                              excludeFromSemantics: true,
                              child: InkWell(
                                onTap: widget.onClear,
                                child: SizedBox(
                                  width: 36,
                                  height: 32,
                                  child: Icon(
                                    Icons.close,
                                    size: 16,
                                    color: p.muted,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        const SizedBox(width: 8),
                        Icon(
                          _open
                              ? Icons.keyboard_arrow_up
                              : Icons.keyboard_arrow_down,
                          size: 14,
                          color: p.dim,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (hasError)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(error, style: TermulInputs.note(p, p.red)),
              ),
          ],
        ),
      ),
    );
  }
}

/// Sentinel returned when the user clears the selection.
enum _DropdownSentinel { clear }

/// Opens a searchable dropdown panel under [anchor] (or at [at]).
///
/// Returns the chosen value, [_DropdownSentinel.clear] when cleared, or
/// `null` if dismissed. Prefer [TuiDropdown] for form use.
Future<Object?> showTuiDropdownMenu<T>(
  BuildContext context, {
  Offset? at,
  BuildContext? anchor,
  required List<TuiDropdownOption<T>> options,
  T? value,
  bool searchable = false,
  double maxHeight = 280,
  double minWidth = 220,
  double maxWidth = 360,
  bool allowClear = false,
  String emptyLabel = 'None',
}) {
  assert(
    at != null || anchor != null,
    'showTuiDropdownMenu needs at or anchor',
  );

  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;

  late final RelativeRect position;
  late final double fieldWidth;
  if (at != null) {
    final local = overlay.globalToLocal(at);
    position = RelativeRect.fromRect(
      local & Size.zero,
      Offset.zero & overlay.size,
    );
    fieldWidth = minWidth;
  } else {
    final box = anchor!.findRenderObject()! as RenderBox;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    final size = box.size;
    // Open below the field face (skip the uppercase label by using full
    // widget — still fine; panel aligns to left edge).
    position = RelativeRect.fromRect(
      Rect.fromLTWH(topLeft.dx, topLeft.dy + size.height + 2, size.width, 0),
      Offset.zero & overlay.size,
    );
    fieldWidth = size.width.clamp(minWidth, maxWidth);
  }

  return Navigator.of(context)
      .push<_DropdownResult>(
        _TuiDropdownRoute(
          position: position,
          width: fieldWidth,
          maxHeight: maxHeight,
          maxWidth: maxWidth,
          child: _DropdownPanel<T>(
            options: options,
            value: value,
            searchable: searchable,
            allowClear: allowClear,
            emptyLabel: emptyLabel,
            maxHeight: maxHeight,
          ),
        ),
      )
      .then((r) => r?.value);
}

class _DropdownResult {
  const _DropdownResult(this.value);
  final Object? value;
}

class _TuiDropdownRoute extends PopupRoute<_DropdownResult> {
  _TuiDropdownRoute({
    required this.position,
    required this.width,
    required this.maxHeight,
    required this.maxWidth,
    required this.child,
  });

  final RelativeRect position;
  final double width;
  final double maxHeight;
  final double maxWidth;
  final Widget child;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss dropdown';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 100);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return CustomSingleChildLayout(
      delegate: _DropdownLayout(position, width, maxWidth),
      child: FadeTransition(
        opacity: animation,
        child: TuiRaised(radius: TermulInputs.radius, child: child),
      ),
    );
  }
}

class _DropdownLayout extends SingleChildLayoutDelegate {
  _DropdownLayout(this.position, this.width, this.maxWidth);

  final RelativeRect position;
  final double width;
  final double maxWidth;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints(
      minWidth: width,
      maxWidth: width.clamp(0, maxWidth),
      maxHeight: constraints.maxHeight,
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    var x = size.width - position.right - childSize.width;
    // Prefer left-aligned with the field (`position.left`).
    x = position.left;
    if (x + childSize.width > size.width) {
      x = size.width - childSize.width - 8;
    }
    if (x < 8) x = 8;

    var y = position.top;
    if (y + childSize.height > size.height) {
      y = size.height - childSize.height - 8;
    }
    if (y < 8) y = 8;
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_DropdownLayout oldDelegate) =>
      position != oldDelegate.position || width != oldDelegate.width;
}

class _DropdownPanel<T> extends StatefulWidget {
  const _DropdownPanel({
    required this.options,
    required this.value,
    required this.searchable,
    required this.allowClear,
    required this.emptyLabel,
    required this.maxHeight,
  });

  final List<TuiDropdownOption<T>> options;
  final T? value;
  final bool searchable;
  final bool allowClear;
  final String emptyLabel;
  final double maxHeight;

  @override
  State<_DropdownPanel<T>> createState() => _DropdownPanelState<T>();
}

class _DropdownPanelState<T> extends State<_DropdownPanel<T>> {
  final _filter = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _filter.addListener(() => setState(() {}));
    if (widget.searchable) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _filter.dispose();
    _focus.dispose();
    super.dispose();
  }

  List<TuiDropdownOption<T>> get _shown {
    final q = _filter.text.trim().toLowerCase();
    if (q.isEmpty) return widget.options;
    return [
      for (final o in widget.options)
        if (o.label.toLowerCase().contains(q) ||
            (o.subtitle?.toLowerCase().contains(q) ?? false))
          o,
    ];
  }

  void _pick(Object? value) {
    Navigator.of(context).pop(_DropdownResult(value));
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final shown = _shown;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      // The same room above the first row and under the last as at the sides.
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: TermulInputs.rowInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.searchable)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                child: TextField(
                  controller: _filter,
                  focusNode: _focus,
                  autocorrect: false,
                  enableSuggestions: false,
                  style: TextStyle(
                    fontFamily: TermulFonts.ui,
                    fontSize: 13,
                    color: p.text,
                  ),
                  cursorColor: p.accent,
                  contextMenuBuilder: tuiTextContextMenu,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Filter…',
                    hintStyle: TextStyle(
                      fontFamily: TermulFonts.ui,
                      fontSize: 13,
                      color: p.dim,
                    ),
                    border: InputBorder.none,
                    prefixText: '/ ',
                    prefixStyle: TextStyle(
                      fontFamily: TermulFonts.ui,
                      color: p.dim,
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            if (widget.searchable)
              Divider(height: 1, thickness: 1, color: p.border),
            if (widget.allowClear)
              _Row(
                label: widget.emptyLabel,
                selected: widget.value == null,
                onTap: () => _pick(_DropdownSentinel.clear),
              ),
            if (shown.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'No matches',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: TermulFonts.ui,
                    fontSize: 12,
                    color: p.dim,
                  ),
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  padding: EdgeInsets.zero,
                  shrinkWrap: true,
                  itemCount: shown.length,
                  itemBuilder: (context, i) {
                    final o = shown[i];
                    return _Row(
                      label: o.label,
                      subtitle: o.subtitle,
                      selected: o.value == widget.value,
                      enabled: o.enabled,
                      onTap: o.enabled ? () => _pick(o.value) : null,
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.label,
    this.subtitle,
    this.selected = false,
    this.enabled = true,
    this.onTap,
  });

  final String label;
  final String? subtitle;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;

    return InkWell(
      onTap: onTap,
      child: TuiRowLight(
        selected: selected,
        enabled: enabled && onTap != null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: TermulInputs.rowHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: TermulInputs.row(p)),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: TermulInputs.note(p).copyWith(fontSize: 11),
                        ),
                    ],
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 10),
                  Text(
                    '✓',
                    style: TextStyle(
                      fontFamily: TermulFonts.ui,
                      fontSize: 14,
                      color: p.accent,
                      height: 1,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
