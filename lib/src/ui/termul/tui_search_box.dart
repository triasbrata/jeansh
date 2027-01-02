// Not from upstream: termul's TuiInput is a prompt. This is the v2 design's
// search box with its switch ("Spaces · Flow SB", the Files toolbar): a glass,
// the words, a ✕ once there are some, and at its end a choice of what is
// searched. [TuiSearchBox.large] is the ⌘K palette's.

import 'package:flutter/material.dart';

import '../../telemetry/tap_log.dart';
import 'termul_palette.dart';
import 'termul_theme.dart';
import 'tui_menu.dart';
import 'tui_tooltip.dart';

/// A choice inside [TuiSegments].
typedef TuiSegment<T> = ({T value, String label});

/// The side a control keeps for a finger.
const _touchSide = 44.0;

TextStyle _searchTextStyle(
  BuildContext context,
  TermulPalette p, {
  required bool large,
}) =>
    Theme.of(context).textTheme.bodyMedium!
        .copyWith(fontSize: large ? 15 : 13, height: 1.35, color: p.text);

// A size under the typed text, to fit beside the switch.
TextStyle _searchHintStyle(
  BuildContext context,
  TermulPalette p, {
  required bool large,
}) => _searchTextStyle(
  context,
  p,
  large: large,
).copyWith(fontSize: large ? null : 12, color: p.dim);

double _searchMinHeight({required bool large, required bool touch}) =>
    touch || large ? _touchSide : TermulInputs.height;

EdgeInsets _searchPadding({required bool large}) =>
    EdgeInsets.only(left: large ? 12 : 10, right: 4);

Widget _searchIcon(
  TermulPalette p, {
  required bool large,
  required bool focused,
}) => Icon(
  Icons.search,
  size: large ? 18 : 15,
  color: focused ? p.accent : p.dim,
);

class TuiSearchBox extends StatelessWidget {
  const TuiSearchBox({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.hint,
    this.large = false,
    this.autofocus = false,
    this.fieldKey,
    this.onChanged,
    this.onSubmitted,
    this.onEditingComplete,
    this.onClear,
    this.trailing,
    this.touch = false,
    this.autocorrect = true,
    this.enableSuggestions = true,
    this.textInputAction,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;

  /// Words a size up, the hint the same size, in a box as tall as [touch]'s:
  /// where the box is what a window is for.
  final bool large;

  /// Takes the keyboard when first shown.
  final bool autofocus;

  /// A new one starts the field over, as where the switch changes what the
  /// words are for.
  final Key? fieldKey;

  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// Set where Enter leaves the field focused, such as for arrows that go on
  /// moving in a list under it.
  final VoidCallback? onEditingComplete;

  /// What ✕ does; it shows while there are words.
  final VoidCallback? onClear;

  /// At the right end, such as a [TuiSegments].
  final Widget? trailing;

  /// Tall enough for a finger, as on a phone.
  final bool touch;

  /// False where the words are names, which a keyboard must leave as typed.
  final bool autocorrect;

  /// False where keyboard suggestions should be suppressed.
  final bool enableSuggestions;

  /// Action button shown on the soft keyboard, such as [TextInputAction.search].
  final TextInputAction? textInputAction;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, focusNode]),
    builder: (context, _) {
      final p = TermulThemeData.of(context).palette;
      final focused = focusNode.hasFocus;
      final words = _searchTextStyle(context, p, large: large);
      return Container(
        constraints: BoxConstraints(
          minHeight: _searchMinHeight(large: large, touch: touch),
        ),
        padding: _searchPadding(large: large),
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: TermulInputs.radius,
          border: Border.all(color: focused ? p.accent : p.border),
        ),
        child: Row(
          children: [
            _searchIcon(p, large: large, focused: focused),
            SizedBox(width: large ? 10 : 7),
            Expanded(
              child: TextField(
                key: fieldKey,
                autofocus: autofocus,
                controller: controller,
                focusNode: focusNode,
                autocorrect: autocorrect,
                enableSuggestions: enableSuggestions,
                textInputAction: textInputAction,
                style: words,
                cursorColor: p.accent,
                contextMenuBuilder: tuiTextContextMenu,
                onChanged: onChanged,
                onSubmitted: onSubmitted,
                onEditingComplete: onEditingComplete,
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.zero,
                  hintText: hint,
                  hintMaxLines: 1,
                  hintStyle: _searchHintStyle(context, p, large: large),
                ),
              ),
            ),
            if (onClear != null && controller.text.isNotEmpty)
              TuiIconButton(
                icon: '×',
                data: Icons.close,
                iconSize: 14,
                size: touch ? _touchSide : 24,
                tooltip: 'Clear',
                onPressed: () {
                  logTap(context, 'Clear', 'button');
                  onClear!();
                },
              ),
            ?trailing,
          ],
        ),
      );
    },
  );
}

/// A button shaped like [TuiSearchBox] that opens a search surface (such as
/// the ⌘K palette) instead of editing text in place.
class TuiSearchButton extends StatelessWidget {
  const TuiSearchButton({
    super.key,
    required this.hint,
    required this.onTap,
    this.large = false,
    this.touch = false,
    this.trailing,
    this.buttonKey,
  });

  final String hint;
  final VoidCallback onTap;

  /// Matches [TuiSearchBox.large]: 44 high, 18 px icon, 15 px hint.
  final bool large;

  /// Tall enough for a finger, as on a phone.
  final bool touch;

  /// At the right end, such as a keyboard chord hint.
  final Widget? trailing;

  /// Key placed on the tappable surface.
  final Key? buttonKey;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      container: true,
      button: true,
      label: hint,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: p.bg,
        shape: RoundedRectangleBorder(
          borderRadius: TermulInputs.radius,
          side: BorderSide(color: p.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: buttonKey,
          onTap: onTap,
          borderRadius: TermulInputs.radius,
          child: Container(
            constraints: BoxConstraints(
              minHeight: _searchMinHeight(large: large, touch: touch),
            ),
            padding: _searchPadding(large: large),
            child: Row(
              children: [
                _searchIcon(p, large: large, focused: false),
                SizedBox(width: large ? 10 : 7),
                Expanded(
                  child: Text(
                    hint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _searchHintStyle(context, p, large: large),
                  ),
                ),
                if (trailing case final trailing?)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: trailing,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Words side by side of which one is on, raised off the box they sit in.
class TuiSegments<T> extends StatelessWidget {
  const TuiSegments({
    super.key,
    required this.segments,
    required this.selected,
    required this.onSelect,
    this.touch = false,
  });

  /// Each label is a fixed word from code: a tap is logged under it.
  final List<TuiSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onSelect;
  final bool touch;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final segment in segments)
        _segment(context, segment, segment.value == selected),
    ],
  );

  Widget _segment(BuildContext context, TuiSegment<T> segment, bool on) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      container: true,
      button: true,
      selected: on,
      child: InkWell(
        borderRadius: TermulInputs.rowRadius,
        onTap: () {
          logTap(context, segment.label, 'switch');
          onSelect(segment.value);
        },
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: touch ? 10 : 7,
            vertical: touch ? 11 : 4,
          ),
          decoration: on ? _raised(p) : null,
          child: Text(
            segment.label,
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(
              fontSize: 11,
              height: 1.35,
              fontWeight: FontWeight.w600,
              color: on ? p.text : p.dim,
            ),
          ),
        ),
      ),
    );
  }

  /// A light theme's chip is the panel's own white, lifted by a shadow; a
  /// dark one's is a shade up from the box.
  static BoxDecoration _raised(TermulPalette p) => BoxDecoration(
    color: p.isLight ? p.panel : p.surface,
    borderRadius: TermulInputs.rowRadius,
    boxShadow: p.isLight
        ? [
            BoxShadow(
              offset: const Offset(0, 1),
              blurRadius: 4,
              color: p.text.withValues(alpha: .12),
            ),
          ]
        : null,
  );
}
