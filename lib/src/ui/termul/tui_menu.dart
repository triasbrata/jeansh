// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_menu.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// A control's Semantics is its own node (container: true), so its word is
// not merged into whatever is around it: a screen reader, an e2e flow and a
// finder can each reach it by that word.
// TuiTextMenu: a text field's selection menu drawn with this file's own
// rows, for a field's contextMenuBuilder.
// A menu item can carry a leading widget, such as a colour's dot.
// The panel, its rows, headers and dividers are drawn as the v2 design's
// menus (TermulInputs).
// The row, the caption and the hairline are widgets of their own
// (TuiMenuRow, TuiMenuCaption, TuiMenuRule), and TuiMenuList is a menu of
// them that a card or a sheet of its host's holds.
// A menu can hold a submenu (TuiMenuSubmenu), a row with a switch
// (TuiMenuSwitch) and a paragraph (TuiMenuText), in the code font where it is
// code; a row can be picked by a digit, and its badge can have a tone and an
// icon.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../platform.dart';
import '../../telemetry/tap_log.dart';

import 'termul_palette.dart';
import 'termul_theme.dart';
import 'tui_badge.dart';
import 'tui_switch.dart';
import 'tui_text.dart';
import 'tui_tooltip.dart';

/// An entry in a [showTuiMenu] panel — action or separator.
sealed class TuiMenuEntry<T> {
  const TuiMenuEntry();
}

/// A tappable menu row.
class TuiMenuItem<T> extends TuiMenuEntry<T> {
  const TuiMenuItem({
    required this.value,
    required this.label,
    this.shortcut,
    this.enabled = true,
    this.destructive = false,
    this.danger = false,
    this.checked,
    this.logName,
    this.leading,
    this.key,
    this.line,
    this.lineMono = false,
    this.badge,
    this.badgeTone = TuiTextTone.muted,
    this.badgeIcon,
    this.digit,
    this.tooltip,
  });

  final T value;
  final String label;

  /// Jeansh: the row's own key.
  final Key? key;

  /// Jeansh: a second line under the label, where it says something the label
  /// does not.
  final String? line;

  /// Jeansh: [line] in the code font.
  final bool lineMono;

  /// Jeansh: a word in a box after the label.
  final String? badge;
  final TuiTextTone badgeTone;
  final IconData? badgeIcon;

  /// Jeansh: the key, 0 to 9, that picks this row while its menu is open, shown
  /// at the right where the row has no tick.
  final int? digit;

  /// Jeansh: said on hover, and to a screen reader, of a row with no [line].
  final String? tooltip;

  /// Jeansh: drawn before the label, 16 square, such as an icon.
  final Widget? leading;

  /// The name a tap is logged under: a fixed word from code, never a label
  /// built from a host, a file or a session.
  final String? logName;

  /// Optional mono hint on the trailing edge (`⌘C`, `del`, …).
  final String? shortcut;
  final bool enabled;

  /// Uses deep/danger ink instead of accent hover.
  final bool destructive;

  /// Jeansh: a pick that takes a guard away, such as Bypass: in red.
  final bool danger;

  /// When true, draws a check mark at the right.
  final bool? checked;

  /// Jeansh: this row for a list that holds its rows ([TuiMenuList.hold]):
  /// with the [digit] of its place, and off once [gone] from the entries.
  TuiMenuItem<T> _held({required int? digit, bool gone = false}) =>
      TuiMenuItem<T>(
        value: value,
        label: label,
        shortcut: shortcut,
        enabled: enabled && !gone,
        destructive: destructive,
        danger: danger,
        checked: gone ? false : checked,
        logName: logName,
        leading: leading,
        key: key,
        line: line,
        lineMono: lineMono,
        badge: badge,
        badgeTone: badgeTone,
        badgeIcon: badgeIcon,
        digit: gone ? null : digit,
        tooltip: tooltip,
      );
}

/// Jeansh: a small caption over a group of rows; nothing to pick.
class TuiMenuHeader<T> extends TuiMenuEntry<T> {
  const TuiMenuHeader(this.label, {this.caps = true});

  final String label;

  /// Drawn in small capitals. False for words whose case says something, such
  /// as a path, which then wraps rather than being cut.
  final bool caps;
}

/// Jeansh: a paragraph in a menu; nothing to pick.
class TuiMenuText<T> extends TuiMenuEntry<T> {
  const TuiMenuText(this.text, {this.mono = false});

  final String text;

  /// In the code font, such as rules.
  final bool mono;
}

/// Jeansh: a row with a switch and a line under its words. A tap flips it and
/// the menu stays open: [on] is what the menu's host says, not the tap. A host
/// whose [on] changes holds the menu in a [TuiMenuList] it rebuilds: the
/// entries of a [showTuiMenu] popup do not change while it is open.
class TuiMenuSwitch<T> extends TuiMenuEntry<T> {
  const TuiMenuSwitch({
    required this.label,
    required this.on,
    required this.onChanged,
    this.line,
    this.enabled = true,
    this.logName,
    this.key,
  });

  final String label;
  final String? line;
  final bool on;
  final ValueChanged<bool> onChanged;
  final bool enabled;
  final String? logName;
  final Key? key;
}

/// Jeansh: a row that opens a second menu of the same kind beside this one, on
/// the side with room, or in its place where neither side has any, such as a
/// phone's sheet. It opens on a click, after the pointer has rested on it, and
/// by → or Enter; ← and Esc go back.
class TuiMenuSubmenu<T> extends TuiMenuEntry<T> {
  const TuiMenuSubmenu({
    required this.label,
    required this.entries,
    this.value,
    this.line,
    this.enabled = true,
    this.width = TermulInputs.menuWidth,
    this.logName,
    this.key,
  });

  final String label;

  /// What is in use, at the right.
  final String? value;

  /// A second line, such as why the row is off.
  final String? line;
  final List<TuiMenuEntry<T>> entries;
  final bool enabled;

  /// How wide the second menu is, at the text size of 100%.
  final double width;
  final String? logName;
  final Key? key;
}

/// Hairline divider between groups.
class TuiMenuDivider<T> extends TuiMenuEntry<T> {
  const TuiMenuDivider();
}

/// The menus open right now, each as the route it was pushed as and the
/// navigator holding it. Only one may be open: opening a menu closes the
/// others first, and so does [closeOpenMenus] for a control that sits outside
/// every navigator, whose barrier cannot take its press. App-wide, so a menu
/// opened in one window closes the one open in another.
final List<(NavigatorState, Route<dynamic>)> _openMenus = [];

/// Closes every menu opened through [showTuiMenu], settling each one's
/// future with null.
void closeOpenMenus() {
  for (final (navigator, route) in List.of(_openMenus)) {
    if (!navigator.mounted || !route.isActive) continue;
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }
  _openMenus.clear();
}

/// How many menus are open, for tests.
@visibleForTesting
int get openMenuCount => _openMenus.length;

/// Opens a Termul popup / context menu. Any other menu already open closes
/// first, so there is never more than one.
///
/// Pass [at] (global coordinates) for pointer/long-press placement, or
/// [anchor] to open below a widget (overflow menu). Prefer one of the two.
Future<T?> showTuiMenu<T>(
  BuildContext context, {
  Offset? at,
  RelativeRect? position,
  BuildContext? anchor,
  required List<TuiMenuEntry<T>> entries,
  double minWidth = TermulInputs.menuWidth,
  double maxWidth = 280,
}) {
  assert(
    at != null || position != null || anchor != null,
    'showTuiMenu needs at, position, or anchor',
  );

  // The menu is a surface of the page's, whatever it was asked from.
  final p = TermulThemeData.page(context).palette;
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;

  RelativeRect rect;
  if (position != null) {
    rect = position;
  } else if (at != null) {
    final local = overlay.globalToLocal(at);
    rect = RelativeRect.fromRect(local & Size.zero, Offset.zero & overlay.size);
  } else {
    final box = anchor!.findRenderObject()! as RenderBox;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    final size = box.size;
    rect = RelativeRect.fromRect(
      Rect.fromLTWH(topLeft.dx, topLeft.dy + size.height, size.width, 0),
      Offset.zero & overlay.size,
    );
  }

  // Every row keeps the icon's room once one of them has an icon, so their
  // words line up.
  final icons = entries.any((e) => e is TuiMenuItem<T> && e.leading != null);
  closeOpenMenus();
  final navigator = Navigator.of(context);
  final future = showMenu<T>(
    context: context,
    position: rect,
    elevation: 0,
    color: p.panel,
    surfaceTintColor: Colors.transparent,
    shadowColor: Colors.transparent,
    shape: _RaisedBorder(
      borderRadius: TermulInputs.radius,
      side: BorderSide(color: p.border),
    ),
    menuPadding: const EdgeInsets.symmetric(vertical: 6),
    constraints: BoxConstraints(minWidth: minWidth, maxWidth: maxWidth),
    // A submenu and a switch live in a list of the menu's own, which the
    // popup holds as its one entry.
    items: entries.any((e) => e is TuiMenuSubmenu<T> || e is TuiMenuSwitch<T>)
        ? [_ListEntry<T>(entries)]
        : [
            for (final entry in entries)
              _toPopupEntry(entry, p, context, icons),
          ],
  );
  // showMenu pushes its route at once, so it is the top one now; popUntil
  // stops on the first route it is given and pops nothing.
  Route<dynamic>? pushed;
  navigator.popUntil((route) {
    pushed = route;
    return true;
  });
  final open = (navigator, pushed!);
  _openMenus.add(open);
  return future.whenComplete(() => _openMenus.remove(open));
}

/// The design's shadow on [showMenu]'s panel, which takes an elevation but no
/// shadow of the caller's: its hairline paints it too, outside itself.
class _RaisedBorder extends RoundedRectangleBorder {
  const _RaisedBorder({super.side, super.borderRadius});

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    final panel = borderRadius.resolve(textDirection).toRRect(rect);
    canvas.save();
    canvas.clipPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rect.inflate(64))
        ..addRRect(panel),
    );
    for (final shadow in TermulCards.shadow) {
      canvas.drawRRect(panel.shift(shadow.offset), shadow.toPaint());
    }
    canvas.restore();
    super.paint(canvas, rect, textDirection: textDirection);
  }
}

/// A whole [TuiMenuList] as the one entry of a popup.
class _ListEntry<T> extends PopupMenuEntry<T> {
  const _ListEntry(this.entries);

  final List<TuiMenuEntry<T>> entries;

  /// Only where the popup is first placed from.
  @override
  double get height => entries.length * TermulInputs.rowHeight;

  @override
  bool represents(T? value) => false;

  @override
  State<_ListEntry<T>> createState() => _ListEntryState<T>();
}

class _ListEntryState<T> extends State<_ListEntry<T>> {
  @override
  Widget build(BuildContext context) => TuiMenuList<T>(
    entries: widget.entries,
    onPick: (value) => Navigator.pop<T>(context, value),
  );
}

PopupMenuEntry<T> _toPopupEntry<T>(
  TuiMenuEntry<T> entry,
  TermulPalette p,
  BuildContext opener,
  bool icons,
) {
  return switch (entry) {
    TuiMenuDivider() => PopupMenuDivider(
      height: 9,
      indent: 10,
      endIndent: 10,
      color: p.border,
    ),
    TuiMenuText(:final text, :final mono) => PopupMenuItem<T>(
      enabled: false,
      height: 0,
      padding: EdgeInsets.zero,
      child: TuiMenuParagraph(text, mono: mono),
    ),
    TuiMenuSubmenu() || TuiMenuSwitch() => throw StateError('in a _ListEntry'),
    TuiMenuHeader(:final label, :final caps) => PopupMenuItem<T>(
      enabled: false,
      height: TuiMenuCaption.height,
      padding: EdgeInsets.zero,
      child: TuiMenuCaption(label, caps: caps),
    ),
    TuiMenuItem(
      :final value,
      :final label,
      :final shortcut,
      :final enabled,
      :final destructive,
      :final danger,
      :final checked,
      :final logName,
      :final leading,
      :final key,
      :final line,
      :final lineMono,
      :final badge,
      :final badgeTone,
      :final badgeIcon,
      :final digit,
      :final tooltip,
    ) =>
      PopupMenuItem<T>(
        key: key,
        value: value,
        enabled: enabled,
        onTap: () => logTap(opener, logName, 'menu item'),
        height: TermulInputs.rowHeight,
        padding: EdgeInsets.zero,
        child: TuiMenuRow(
          label: label,
          line: line,
          lineMono: lineMono,
          badge: badge,
          badgeTone: badgeTone,
          badgeIcon: badgeIcon,
          digit: digit,
          tooltip: tooltip,
          shortcut: shortcut,
          enabled: enabled,
          destructive: destructive,
          danger: danger,
          checked: checked,
          leading: leading,
          icons: icons,
        ),
      ),
  };
}

/// The 16 square before a row's label.
Widget _menuIcon(TermulPalette p, Widget? icon, [Color? ink]) => SizedBox(
  width: 16,
  child: Center(
    child: IconTheme.merge(
      data: IconThemeData(size: 16, color: ink ?? p.muted),
      child: icon ?? const SizedBox.shrink(),
    ),
  ),
);

/// Jeansh: one row of a menu: an icon, the words, a tick at the right. What
/// [showTuiMenu] draws, and what a menu in a card or a sheet, or a list of
/// matches over a text field, builds itself from.
class TuiMenuRow extends StatelessWidget {
  const TuiMenuRow({
    super.key,
    required this.label,
    this.hint,
    this.detail,
    this.line,
    this.lineMono = false,
    this.badge,
    this.badgeTone = TuiTextTone.muted,
    this.badgeIcon,
    this.digit,
    this.value,
    this.submenu = false,
    this.shortcut,
    this.tooltip,
    this.semanticLabel,
    this.enabled = true,
    this.destructive = false,
    this.danger = false,
    this.checked,
    this.lit = false,
    this.leading,
    this.icons = false,
    this.cut = false,
    this.touch = false,
    this.onTap,
    this.onHover,
    this.height,
    this.emphasize = const [],
    this.prefix,
    this.trailing,
    this.faint = false,
    this.logName,
  }) : assert(detail == null || value == null);

  /// The width the label takes before a [detail].
  static const labelWidth = 220.0;

  /// From a row's edges to its icon and its tick, as to a caption's words.
  static const inset = 14.0;

  /// What a [faint] row is seen through.
  static const faintness = .55;

  /// Words, in lower case, to mark wherever [prefix] and [label] hold them.
  final List<String> emphasize;

  /// Before the label, and cut first where the row is short, such as the place
  /// a thing is in. Not for a row of [showTuiMenu], which cannot measure it.
  final String? prefix;

  /// A control of its own after the words, such as a ⋯. A tap on it is its
  /// own.
  final Widget? trailing;

  /// Drawn faint and still picked, such as a host that is not connected.
  final bool faint;

  /// The fixed word a tap on a row with an [onTap] is logged under.
  final String? logName;

  final String label;

  /// Dim, right after the label, such as what a command takes.
  final String? hint;

  /// Beside the label, such as what a command does.
  final String? detail;

  /// The second line, under the label.
  final String? line;

  /// [line] in the code font.
  final bool lineMono;
  final String? badge;
  final TuiTextTone badgeTone;
  final IconData? badgeIcon;
  final int? digit;

  /// Dim at the right, such as what a submenu has in use.
  final String? value;

  /// The row opens a submenu: a › at its end.
  final bool submenu;
  final String? shortcut;
  final String? tooltip;

  /// What a screen reader says in place of the row's words.
  final String? semanticLabel;
  final bool enabled;
  final bool destructive;
  final bool danger;
  final bool? checked;

  /// The row its list is on. A row with an [onTap] lights by this alone: its
  /// list has one such row, moved by the keys and by [onHover].
  final bool lit;
  final Widget? leading;

  /// Whether the menu's rows keep room for an icon.
  final bool icons;

  /// Every line cut at the row's edge rather than wrapped, so that each row
  /// of a list is one height.
  final bool cut;

  /// Taller under a finger.
  final bool touch;

  /// Null where what holds the row takes the tap, as [showTuiMenu] does.
  final VoidCallback? onTap;

  /// The pointer moved over the row. Not called for a row that comes under a
  /// pointer at rest, as when the list opens or scrolls.
  final VoidCallback? onHover;

  /// Set for a row held to the height it had: words that now need more room,
  /// such as a new second line, are drawn a little smaller in it, then cut.
  final double? height;

  /// [words] as they are, or in a row held to a [height] as [_HeldWords].
  Widget _kept(BuildContext context, TextStyle style, Widget words) {
    if (height == null) return words;
    final p = TermulThemeData.of(context).palette;
    Text one(InlineSpan span, TextStyle style, [TextAlign? align]) => Text.rich(
      span,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: align,
      style: style,
    );
    final rest = [
      if (hint case final hint? when hint.isNotEmpty) TextSpan(text: hint),
      if (line case final line?) TextSpan(text: line),
      if (badge case final badge?)
        TextSpan(
          text: badge,
          style: TextStyle(
            color: TuiText.styleOf(context, tone: badgeTone).color,
          ),
        ),
      if (value case final value?) TextSpan(text: value),
    ];
    return _HeldWords(
      whole: words,
      label: one(TextSpan(text: label), style),
      rest: rest.isEmpty
          ? null
          : one(
              TextSpan(
                children: [
                  for (final (i, span) in rest.indexed) ...[
                    if (i > 0) const TextSpan(text: ' '),
                    span,
                  ],
                ],
              ),
              TermulInputs.note(p),
              value == null ? null : TextAlign.end,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final fg = danger
        ? p.red
        : destructive
        ? (p.isLight ? p.deep : p.red)
        : p.text;
    // Some callers say ✓ as a shortcut, for a phone's sheet: one mark here.
    final ticked = checked == true || shortcut == '✓';
    // The tick stands where the digit would.
    final keys = shortcut == '✓'
        ? null
        : shortcut ?? (ticked || digit == null ? null : '$digit');
    Text words(String text, TextStyle style) => Text(
      text,
      maxLines: cut ? 1 : null,
      overflow: cut ? TextOverflow.ellipsis : null,
      style: style,
    );
    final ink = TermulInputs.row(p, fg);
    Widget marked(String text) => emphasize.isEmpty
        ? words(text, ink)
        : Text.rich(
            tuiMarked(
              text,
              emphasize,
              ink.copyWith(color: p.accent, fontWeight: FontWeight.w700),
            ),
            maxLines: cut ? 1 : null,
            overflow: cut ? TextOverflow.ellipsis : null,
            style: ink,
          );
    final Widget name = switch (prefix) {
      null => marked(label),
      // The label is laid out first, so the prefix has what it leaves.
      final prefix => LayoutBuilder(
        builder: (context, room) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: marked(prefix)),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: room.maxWidth),
              child: marked(label),
            ),
          ],
        ),
      ),
    };
    final keyed = onTap != null;
    // Beside a control of its own, the row's words are said by the row and the
    // control by itself.
    final apart = keyed && trailing != null;
    Widget said(Widget words) => apart ? ExcludeSemantics(child: words) : words;
    // A badge drops under the words where both do not fit.
    final Widget first = switch (badge) {
      final badge? => Wrap(
        spacing: 8,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          name,
          if (hint case final hint? when hint.isNotEmpty)
            words(hint, TermulInputs.note(p)),
          TuiBadge(label: badge, tone: badgeTone, icon: badgeIcon),
        ],
      ),
      null => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: name),
          if (hint case final hint? when hint.isNotEmpty) ...[
            const SizedBox(width: 6),
            Flexible(child: words(hint, TermulInputs.note(p))),
          ],
        ],
      ),
    };
    final Widget column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (detail case final detail?)
          // Only rows outside [showTuiMenu] have a detail: a
          // popup menu cannot measure a LayoutBuilder.
          LayoutBuilder(
            builder: (context, room) => Row(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.min(labelWidth, room.maxWidth * .6),
                  ),
                  child: name,
                ),
                if (hint case final hint? when hint.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: room.maxWidth * .2),
                    child: words(hint, TermulInputs.note(p)),
                  ),
                ],
                const SizedBox(width: 10),
                Expanded(child: words(detail, TermulInputs.row(p, p.muted))),
              ],
            ),
          )
        // A value drops under them too, rather than squeezing them.
        else if (value case final value?)
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 16,
              runSpacing: 2,
              children: [first, words(value, TermulInputs.note(p))],
            ),
          )
        else
          first,
        if (line case final line?)
          words(
            line,
            TermulInputs.note(p).copyWith(
              fontSize: 11,
              fontFamily: lineMono ? TermulFonts.mono : null,
            ),
          ),
      ],
    );

    Widget row = TuiHover(
      builder: (context, hovered) {
        final on =
            enabled &&
            (lit ||
                !keyed &&
                    (hovered ||
                        (Focus.maybeOf(context)?.hasPrimaryFocus ?? false)));
        return TuiRowLight(
          selected: lit,
          hover: !keyed,
          danger: destructive || danger,
          enabled: enabled,
          child: ConstrainedBox(
            constraints: height != null
                ? BoxConstraints.tightFor(height: height)
                : BoxConstraints(
                    minHeight: touch && TermulCards.phone(context)
                        ? TermulInputs.phoneHeight
                        : TermulInputs.rowHeight,
                  ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: inset,
                vertical: height == null ? 4 : 0,
              ),
              child: Row(
                children: [
                  if (icons) ...[
                    _menuIcon(
                      p,
                      leading,
                      destructive || danger
                          ? fg
                          : on
                          ? p.accent
                          : p.muted,
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: said(
                      _kept(context, TermulInputs.row(p, fg), column),
                    ),
                  ),
                  if (trailing case final trailing?) ...[
                    const SizedBox(width: 6),
                    trailing,
                  ],
                  if (keys != null) ...[
                    const SizedBox(width: 16),
                    said(Text(keys, style: TermulInputs.note(p))),
                  ],
                  if (ticked) ...[
                    const SizedBox(width: 10),
                    said(
                      Text(
                        '✓',
                        style: TextStyle(
                          fontFamily: TermulFonts.ui,
                          fontSize: 14,
                          color: p.accent,
                          height: 1,
                        ),
                      ),
                    ),
                  ],
                  if (submenu) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.chevron_right, size: 16, color: p.muted),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
    // The whole row, its ground too.
    if (faint) row = Opacity(opacity: faintness, child: row);
    if (tooltip case final tip?) {
      row = TuiTooltip(message: tip, excludeFromSemantics: true, child: row);
    }
    if (onHover case final moved? when enabled) {
      row = TuiPointerPick(onPoint: moved, child: row);
    }
    if (onTap == null) {
      // A row that is a switch says whether it is on, not only by its glyph.
      return checked == null ? row : Semantics(checked: checked, child: row);
    }
    final tap = !enabled
        ? null
        : () {
            if (logName != null) logTap(context, logName, 'row');
            onTap!();
          };
    return Semantics(
      container: true,
      explicitChildNodes: apart,
      button: true,
      enabled: enabled,
      // The tick is checked, the highlight selected.
      selected: lit,
      checked: ticked ? true : checked,
      label:
          semanticLabel ??
          [
            '${prefix ?? ''}$label',
            ?hint,
            ?detail,
            ?line,
            ?tooltip,
            ?badge,
            ?value,
          ].join('. '),
      onTap: tap,
      excludeSemantics: !apart,
      // The focus stays where it is: the list's, or the field's over it.
      child: InkWell(
        canRequestFocus: false,
        excludeFromSemantics: apart,
        onTap: tap,
        child: row,
      ),
    );
  }
}

/// The words of a row held to its height: [whole] as it is, or drawn smaller,
/// down to 0.8 of its size. Past that the [label] with the [rest] beside it on
/// one line, the rest cut first.
class _HeldWords extends MultiChildRenderObjectWidget {
  _HeldWords({
    required Widget whole,
    required Widget label,
    required Widget? rest,
  }) : super(children: [whole, label, ?rest]);

  @override
  MultiChildRenderObjectElement createElement() => _HeldWordsElement(this);

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderHeldWords();
}

class _HeldWordsElement extends MultiChildRenderObjectElement {
  _HeldWordsElement(super.widget);

  /// A finder sees the words drawn, not the ones kept for the other case.
  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {
    final cut = (renderObject as _RenderHeldWords).cut;
    for (final (i, child) in children.indexed) {
      if ((i > 0) == cut) visitor(child);
    }
  }
}

class _HeldData extends ContainerBoxParentData<RenderBox> {}

class _RenderHeldWords extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _HeldData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _HeldData> {
  static const _smallest = .8;
  static const _gap = 8.0;

  /// The label's line is drawn, not [_HeldWords.whole].
  var cut = false;
  var _scale = 1.0;

  List<RenderBox> get _drawn {
    final all = getChildrenAsList();
    return cut ? all.sublist(1) : [all.first];
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _HeldData) child.parentData = _HeldData();
  }

  @override
  void performLayout() {
    final [whole, label, ...rest] = getChildrenAsList();
    final Size(:width, :height) = constraints.biggest;
    var need = whole.getDryLayout(BoxConstraints.tightFor(width: width)).height;
    cut = need * _smallest > height;
    if (cut) {
      need = [label, ...rest]
          .map<double>(
            (c) => c.getDryLayout(BoxConstraints(maxWidth: width)).height,
          )
          .reduce(math.max);
    }
    _scale = need > height ? height / need : 1;
    // Laid out wider by what it is then drawn smaller, so what is at the right
    // stays there.
    final inner = width / _scale;
    whole.layout(BoxConstraints.tightFor(width: inner), parentUsesSize: true);
    label.layout(BoxConstraints(maxWidth: inner), parentUsesSize: true);
    for (final r in rest) {
      r.layout(
        BoxConstraints.tightFor(
          width: math.max(0, inner - label.size.width - _gap),
        ),
        parentUsesSize: true,
      );
    }
    final tall = _drawn.map((c) => c.size.height).reduce(math.max);
    for (final child in getChildrenAsList()) {
      (child.parentData! as _HeldData).offset = Offset(
        child == whole || child == label ? 0 : label.size.width + _gap,
        (tall - child.size.height) / 2,
      );
    }
    size = constraints.constrain(Size(width, tall * _scale));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    layer = context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.diagonal3Values(_scale, _scale, 1),
      (context, offset) {
        for (final child in _drawn) {
          context.paintChild(
            child,
            offset + (child.parentData! as _HeldData).offset,
          );
        }
      },
      oldLayer: layer as TransformLayer?,
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final at = (child.parentData! as _HeldData).offset;
    transform
      ..multiply(Matrix4.diagonal3Values(_scale, _scale, 1))
      ..multiply(Matrix4.translationValues(at.dx, at.dy, 0));
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) =>
      _drawn.forEach(visitor);
}

/// Jeansh: the small caption over a group of rows.
class TuiMenuCaption extends StatelessWidget {
  const TuiMenuCaption(this.label, {super.key, this.caps = true, this.tooltip});

  static const height = 28.0;

  final String label;
  final bool caps;

  /// Said on hover, such as a name the caption cuts short, whole.
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final caption = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: height),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: TuiMenuRow.inset),
        child: Align(
          alignment: Alignment.centerLeft,
          heightFactor: 1,
          child: Text(
            caps ? label.toUpperCase() : label,
            maxLines: caps ? 1 : 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: TermulFonts.ui,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: caps ? .4 : 0,
              color: p.muted,
            ),
          ),
        ),
      ),
    );
    final said = tooltip;
    return said == null
        ? caption
        : TuiTooltip(
            message: said,
            // Under the caption, not over its words.
            verticalOffset: height / 2,
            excludeFromSemantics: true,
            child: caption,
          );
  }
}

/// Jeansh: the hairline between two groups of rows.
class TuiMenuRule extends StatelessWidget {
  const TuiMenuRule({super.key});

  @override
  Widget build(BuildContext context) => Divider(
    height: 9,
    thickness: 1,
    indent: 10,
    endIndent: 10,
    color: TermulThemeData.of(context).palette.border,
  );
}

/// Jeansh: a paragraph of a menu.
class TuiMenuParagraph extends StatelessWidget {
  const TuiMenuParagraph(this.text, {super.key, this.mono = false});

  final String text;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Text(
        text,
        style: mono
            ? TermulInputs.note(
                p,
                p.muted,
              ).copyWith(fontSize: 11, fontFamily: TermulFonts.mono)
            : TermulInputs.note(p, p.muted),
      ),
    );
  }
}

/// Jeansh: one [TuiMenuSwitch], drawn.
class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    super.key,
    required this.label,
    required this.line,
    required this.on,
    required this.enabled,
    required this.lit,
    required this.onTap,
  });

  final String label;
  final String? line;
  final bool on;
  final bool enabled;
  final bool lit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      container: true,
      toggled: on,
      enabled: enabled,
      selected: lit,
      label: [label, ?line].join('. '),
      onTap: enabled ? onTap : null,
      excludeSemantics: true,
      child: InkWell(
        canRequestFocus: false,
        onTap: enabled ? onTap : null,
        child: TuiRowLight(
          selected: lit,
          hover: false,
          enabled: enabled,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: TermulInputs.row(p)),
                      if (line case final line?)
                        Text(line, style: TermulInputs.note(p)),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                // The row takes the tap; the switch is its picture.
                IgnorePointer(
                  child: ExcludeFocus(
                    child: TuiSwitch(value: on, onChanged: (_) {}),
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

/// Jeansh: puts a submenu at [x] with its top at [top], moved up as far as it
/// takes to stay on the screen.
class _Beside extends SingleChildLayoutDelegate {
  const _Beside(this.x, this.top, this.width, this.insets);

  final double x;
  final double top;
  final double width;
  final EdgeInsets insets;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: width,
        maxWidth: width,
        maxHeight: math.max(0, constraints.maxHeight - insets.vertical - 16),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    x,
    math.max(
      insets.top + 8,
      math.min(top, size.height - insets.bottom - 8 - childSize.height),
    ),
  );

  @override
  bool shouldRelayout(_Beside old) =>
      x != old.x ||
      top != old.top ||
      width != old.width ||
      insets != old.insets;
}

/// Jeansh: a menu that a card or a sheet of its host's holds, rather than a
/// popup of [showTuiMenu]'s: the same rows, picked with the pointer, with ↑ ↓
/// and Enter, by a row's digit, or by typing the first letters of its words.
/// A [TuiMenuSubmenu] opens a list of the same kind beside this one, or in its
/// place where there is no room. Esc is the route's, but for a submenu's, and
/// so is scrolling a menu taller than its room.
class TuiMenuList<T> extends StatefulWidget {
  const TuiMenuList({
    super.key,
    required this.entries,
    required this.onPick,
    this.footer,
    this.onBack,
    this.title,
    this.hold = false,
  });

  final List<TuiMenuEntry<T>> entries;
  final ValueChanged<T> onPick;

  /// For a menu whose [entries] change while it is open: no row moves from
  /// under the pointer or away from its digit. Each row stays where it was
  /// when the list opened and as tall as it was, drawn as the newest entries
  /// have it; one no longer among them stays, off; one new to them waits for
  /// the next opening. A submenu holds its rows from its own opening.
  final bool hold;

  /// A dim note under the rows.
  final String? footer;

  /// Set for a submenu's list: what ← and Esc do.
  final VoidCallback? onBack;

  /// Set for a submenu that took its menu's place: the words of the row back.
  final String? title;

  /// How long typed letters are one word.
  static const typeAhead = Duration(seconds: 1);

  /// How long the pointer rests on a submenu's row before it opens.
  static const hoverWait = Duration(milliseconds: 150);

  /// How long a pointer on its way to an open submenu may stop over another
  /// row before that row takes over.
  static const aimWait = Duration(milliseconds: 300);

  @override
  State<TuiMenuList<T>> createState() => _TuiMenuListState<T>();
}

class _TuiMenuListState<T> extends State<TuiMenuList<T>> {
  /// The rows drawn: the widget's, or with [TuiMenuList.hold] those the list
  /// opened with, as they are now.
  late var _entries = widget.entries;

  /// The size of the screen the open submenu was placed on, and the text size.
  Size? _screen;
  TextScaler? _text;

  /// With [TuiMenuList.hold]: each row's height as first drawn, by its place,
  /// and the digits the list opened with.
  final _heights = <int, double>{};
  late final Map<Object, int?> _digits;

  /// The row the keyboard or the pointer is on, among [_items]; -1 before
  /// either is used.
  var _at = -1;
  var _typed = '';
  Timer? _forget;

  /// Where in the entries the open submenu is.
  int? _open;

  /// The open submenu took this list's place.
  var _paged = false;

  /// Where the open submenu goes, when it is beside this list.
  var _x = 0.0;
  var _top = 0.0;
  var _width = 0.0;
  var _right = true;

  Timer? _rest;
  Timer? _aim;
  int? _resting;
  Offset? _pointer;

  final _portal = OverlayPortalController();
  final _focus = FocusNode(debugLabel: 'menu');

  /// New for each submenu opened, which starts clean.
  var _child = GlobalKey();
  final _panel = GlobalKey();
  final _rows = <int, GlobalKey>{};
  final _ticked = GlobalKey();

  @override
  void initState() {
    super.initState();
    _digits = {
      for (final entry in widget.entries)
        if (entry is TuiMenuItem<T>) _id(entry): entry.digit,
    };
    _measure();
    // The one in use shows, however far down a menu that scrolls it is.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_ticked.currentContext case final row?) {
        _reveal(row, ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
      }
    });
  }

  /// Once drawn, holds each row to the height it has.
  void _measure() {
    if (!widget.hold) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        for (final MapEntry(:key, :value) in _rows.entries) {
          final box = value.currentContext?.findRenderObject();
          if (box is RenderBox && box.hasSize) {
            _heights.putIfAbsent(key, () => box.size.height);
          }
        }
      });
    });
  }

  static void _reveal(
    BuildContext row,
    ScrollPositionAlignmentPolicy alignment,
  ) => unawaited(Scrollable.ensureVisible(row, alignmentPolicy: alignment));

  /// What a row is, across changes of the entries.
  static Object _id<T>(TuiMenuEntry<T> entry) => switch (entry) {
    TuiMenuItem(:final key, :final value) => key ?? ('item', value),
    TuiMenuSubmenu(:final key, :final label) => key ?? ('submenu', label),
    TuiMenuSwitch(:final key, :final label) => key ?? ('switch', label),
    TuiMenuHeader(:final label) => ('header', label),
    TuiMenuText(:final text) => ('text', text),
    TuiMenuDivider() => 'divider',
  };

  /// [before]'s rows in their places, each as [now] has it, with the digit it
  /// opened with in [digits].
  static List<TuiMenuEntry<T>> _held<T>(
    List<TuiMenuEntry<T>> before,
    List<TuiMenuEntry<T>> now,
    Map<Object, int?> digits,
  ) {
    final next = {for (final entry in now) _id(entry): entry};
    TuiMenuEntry<T> one(TuiMenuEntry<T> was) {
      final entry = next[_id(was)];
      return switch (was) {
        TuiMenuItem<T>() =>
          entry is TuiMenuItem<T>
              ? entry._held(digit: digits[_id(was)])
              : was._held(digit: null, gone: true),
        TuiMenuSubmenu<T>(:final key, :final label, :final entries)
            when entry == null =>
          TuiMenuSubmenu<T>(
            key: key,
            label: label,
            entries: entries,
            enabled: false,
          ),
        TuiMenuSwitch<T>(
          :final key,
          :final label,
          :final line,
          :final on,
          :final onChanged,
        )
            when entry == null =>
          TuiMenuSwitch<T>(
            key: key,
            label: label,
            line: line,
            on: on,
            onChanged: onChanged,
            enabled: false,
          ),
        _ => entry ?? was,
      };
    }

    return [for (final was in before) one(was)];
  }

  /// The rows the keys go through.
  List<TuiMenuEntry<T>> get _items => [
    for (final entry in _entries)
      if (switch (entry) {
        TuiMenuItem(:final enabled) => enabled,
        TuiMenuSwitch(:final enabled) => enabled,
        TuiMenuSubmenu(:final enabled) => enabled,
        _ => false,
      })
        entry,
  ];

  /// The open submenu; null once its row is gone or off.
  TuiMenuSubmenu<T>? get _sub {
    final at = _open;
    if (at == null || at >= _entries.length) return null;
    final entry = _entries[at];
    return entry is TuiMenuSubmenu<T> && entry.enabled ? entry : null;
  }

  @override
  void didUpdateWidget(TuiMenuList<T> old) {
    super.didUpdateWidget(old);
    final before = _entries;
    final items = _items;
    final lit = _at >= 0 && _at < items.length ? _id(items[_at]) : null;
    _entries = widget.hold
        ? _held(before, widget.entries, _digits)
        : widget.entries;
    // The lit row stays its entry's, wherever that went; none once it is gone.
    if (lit != null) _at = _items.indexWhere((e) => _id(e) == lit);
    final at = _open;
    if (at == null) return;
    // The entries may have moved, such as more rows above.
    final now = at < before.length
        ? _entries.indexWhere((e) => _id(e) == _id(before[at]))
        : -1;
    if (now >= 0) _open = now;
    if (now >= 0 && _sub != null) return;
    if (_paged) _measure();
    _open = null;
    _paged = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_portal.isShowing) _portal.hide();
      _focus.requestFocus();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final screen = MediaQuery.sizeOf(context);
    final text = MediaQuery.textScalerOf(context);
    final resized = _screen != null && screen != _screen;
    if (resized && _open != null && !_paged) {
      // Once the menu has moved with the window.
      WidgetsBinding.instance.addPostFrameCallback((_) => _placeAgain());
    }
    // Words wrap anew in another window or text size: held heights start over.
    if (resized || _text != null && text != _text) {
      _heights.clear();
      _measure();
    }
    _screen = screen;
    _text = text;
  }

  @override
  void dispose() {
    _forget?.cancel();
    _rest?.cancel();
    _aim?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _pick(TuiMenuItem<T> item) {
    logTap(context, item.logName, 'menu item');
    widget.onPick(item.value);
  }

  void _activate(TuiMenuEntry<T> entry) {
    switch (entry) {
      case TuiMenuItem<T>():
        _pick(entry);
      case TuiMenuSwitch<T>():
        logTap(context, entry.logName, 'switch');
        entry.onChanged(!entry.on);
      case TuiMenuSubmenu<T>():
        _enter(entry);
      case _:
    }
  }

  // ---- the submenu ----------------------------------------------------------

  void _show(int index) {
    _rest?.cancel();
    _resting = null;
    // The entries may have changed while the pointer rested.
    if (!mounted || _open == index || index >= _entries.length) return;
    final sub = _entries[index];
    if (sub is! TuiMenuSubmenu<T> || !sub.enabled) return;
    logTap(context, sub.logName, 'menu item');
    final place = _place(index, sub);
    setState(() {
      _child = GlobalKey();
      _open = index;
      _paged = !place.right && !place.left;
      _right = place.right;
      _x = place.x;
      _top = place.top;
      _width = place.width;
    });
    _paged ? _portal.hide() : _portal.show();
    if (_paged) {
      _afterFrame((child) {
        child._focus.requestFocus();
        // A page scrolled down to this row shows the new one from its top.
        _reveal(
          child.context,
          ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        );
      });
    }
  }

  /// Where [sub], opened from the row at [index], goes, and on which sides it
  /// has room.
  ({bool right, bool left, double x, double top, double width}) _place(
    int index,
    TuiMenuSubmenu<T> sub,
  ) {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final list = context.findRenderObject()! as RenderBox;
    final row = _rows[index]!.currentContext!.findRenderObject()! as RenderBox;
    final at = list.localToGlobal(Offset.zero, ancestor: overlay) & list.size;
    // Wider with the words, as far as the screen goes.
    final width = math.min(
      sub.width *
          math.max(1.0, MediaQuery.textScalerOf(context).scale(13) / 13),
      overlay.size.width - 16,
    );
    final right = at.right + width <= overlay.size.width - 8;
    return (
      right: right,
      left: at.left - width >= 8,
      x: right ? at.right : at.left - width,
      // Its first row level with the row that opened it.
      top: row.localToGlobal(Offset.zero, ancestor: overlay).dy - 6,
      width: width,
    );
  }

  /// The window changed size under an open submenu: beside the menu where it
  /// is now, or closed where there is no room for it any more.
  void _placeAgain() {
    final at = _open;
    final sub = _sub;
    if (!mounted || at == null || sub == null || _paged) return;
    final place = _place(at, sub);
    if (!place.right && !place.left) return _close();
    setState(() {
      _right = place.right;
      _x = place.x;
      _top = place.top;
      _width = place.width;
    });
  }

  void _afterFrame(void Function(_TuiMenuListState<T> child) then) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final child = _child.currentState;
      if (mounted && child is _TuiMenuListState<T>) then(child);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Opens [sub] and puts the keys in it, on the row in use.
  void _enter(TuiMenuSubmenu<T> sub) {
    _show(_entries.indexOf(sub));
    _afterFrame((child) => child._arrive());
  }

  void _arrive() {
    _focus.requestFocus();
    final items = _items;
    final ticked = items.indexWhere(
      (e) => e is TuiMenuItem<T> && e.checked == true,
    );
    if (items.isNotEmpty) _go(math.max(0, ticked));
  }

  void _close() {
    _rest?.cancel();
    _aim?.cancel();
    _resting = null;
    final at = _open;
    if (at == null) return;
    if (_portal.isShowing) _portal.hide();
    if (_paged) {
      // A window resized on the page left these rows unmeasured.
      _measure();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final row = _rows[at]?.currentContext;
        if (row != null && row.mounted) {
          _reveal(row, ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
        }
      });
    }
    setState(() {
      _open = null;
      _paged = false;
    });
    _focus.requestFocus();
  }

  // ---- the pointer ----------------------------------------------------------

  void _hover(int index, PointerHoverEvent event) {
    // A row that came under a pointer at rest is not a move.
    if (event.delta == Offset.zero) return;
    final from = _pointer;
    _pointer = event.position;
    if (_sub != null && _open != index && from != null && _aiming(from)) {
      _aim?.cancel();
      _aim = Timer(TuiMenuList.aimWait, () => _settle(index));
      return;
    }
    _settle(index);
  }

  /// Whether the pointer, last at [from], is on its way to the submenu: inside
  /// the triangle from there to the submenu's near corners.
  bool _aiming(Offset from) {
    final box = _panel.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return false;
    final panel = box.localToGlobal(Offset.zero) & box.size;
    final x = _right ? panel.left : panel.right;
    return (Path()..addPolygon([
          from,
          Offset(x, panel.top - 8),
          Offset(x, panel.bottom + 8),
        ], true))
        .contains(_pointer!);
  }

  void _settle(int index) {
    _aim?.cancel();
    if (!mounted || index >= _entries.length) return;
    final entry = _entries[index];
    final at = _items.indexOf(entry);
    if (at >= 0 && !_focus.hasPrimaryFocus) _focus.requestFocus();
    if (at >= 0 && _at != at) setState(() => _at = at);
    if (entry is TuiMenuSubmenu<T> && entry.enabled) {
      if (_open != index && _resting != index) {
        _rest?.cancel();
        _resting = index;
        _rest = Timer(TuiMenuList.hoverWait, () => _show(index));
      }
    } else {
      _rest?.cancel();
      _resting = null;
      if (_open != null) _close();
    }
  }

  /// The pointer got to the submenu: what it crossed on the way is forgotten.
  void _arrived() {
    _rest?.cancel();
    _aim?.cancel();
    _resting = null;
    final sub = _sub;
    final at = sub == null ? -1 : _items.indexOf(sub);
    if (at >= 0 && _at != at) setState(() => _at = at);
  }

  // ---- the keys -------------------------------------------------------------

  void _go(int to, {bool up = false}) {
    final items = _items;
    setState(() => _at = to);
    // The keys moved on: a resting pointer opens nothing behind them.
    _rest?.cancel();
    _resting = null;
    if (_open != null && items[to] != _sub) _close();
    final index = _entries.indexOf(items[to]);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _rows[index]?.currentContext;
      if (row == null || !row.mounted) return;
      _reveal(
        row,
        up
            ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
            : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    // A submenu keeps every key it has a use for from the menu that holds it.
    final child = widget.onBack != null;
    final none = child ? KeyEventResult.handled : KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.arrowLeft) {
      if (_sub != null) {
        _close();
      } else if (child) {
        widget.onBack!();
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    final items = _items;
    if (items.isEmpty) return none;
    final n = items.length;
    final on = _at >= 0 && _at < n ? items[_at] : null;
    if (key == LogicalKeyboardKey.arrowRight) {
      if (on is! TuiMenuSubmenu<T>) return none;
      _enter(on);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _go((_at + 1) % n);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _go(_at <= 0 ? n - 1 : _at - 1, up: true);
    } else if (key == LogicalKeyboardKey.home) {
      _go(0, up: true);
    } else if (key == LogicalKeyboardKey.end) {
      _go(n - 1);
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space && _typed.isEmpty) {
      if (on != null) _activate(on);
    } else {
      final ch = event.character;
      if (ch == null || ch.isEmpty || ch.codeUnitAt(0) < 0x20) return none;
      final digit = int.tryParse(ch);
      final picked = digit == null
          ? null
          : items
                .whereType<TuiMenuItem<T>>()
                .where((item) => item.digit == digit)
                .firstOrNull;
      if (picked != null) {
        if (event is KeyDownEvent) _pick(picked);
      } else {
        _type(ch.toLowerCase(), items);
      }
    }
    return KeyEventResult.handled;
  }

  static String _words(TuiMenuEntry<Object?> entry) => switch (entry) {
    TuiMenuItem(:final label) => label,
    TuiMenuSwitch(:final label) => label,
    TuiMenuSubmenu(:final label) => label,
    _ => '',
  };

  void _type(String ch, List<TuiMenuEntry<T>> items) {
    _forget?.cancel();
    _forget = Timer(TuiMenuList.typeAhead, () => _typed = '');
    _typed += ch;
    // One letter again and again goes round the rows that start with it.
    final round = _typed.split('').every((c) => c == _typed[0]);
    final word = round ? _typed[0] : _typed;
    final from = round ? _at + 1 : (_at < 0 ? 0 : _at);
    for (var i = 0; i < items.length; i++) {
      final at = (from + i) % items.length;
      if (_words(items[at]).toLowerCase().startsWith(word)) return _go(at);
    }
  }

  // ---- drawing --------------------------------------------------------------

  Widget _list(TuiMenuSubmenu<T> sub, {String? title}) => TuiMenuList<T>(
    key: _child,
    entries: sub.entries,
    onPick: widget.onPick,
    onBack: _close,
    title: title,
    hold: widget.hold,
  );

  Widget _beside(BuildContext context) {
    final sub = _sub;
    if (sub == null || _paged) return const SizedBox.shrink();
    final media = MediaQuery.of(context);
    return CustomSingleChildLayout(
      delegate: _Beside(
        _x,
        _top,
        _width,
        EdgeInsets.only(
          top: media.padding.top,
          bottom: math.max(media.padding.bottom, media.viewInsets.bottom),
        ),
      ),
      child: MouseRegion(
        onEnter: (_) => _arrived(),
        child: TuiRaised(
          key: _panel,
          radius: TermulInputs.radius,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: _list(sub),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sub = _sub;
    return Focus(
      focusNode: _focus,
      autofocus: widget.onBack == null,
      onKeyEvent: _onKey,
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: _beside,
        // The phone's back goes back a page, not out of the menu.
        child: PopScope(
          canPop: !(_paged && sub != null),
          onPopInvokedWithResult: (popped, _) {
            if (!popped && _paged) _close();
          },
          child: _paged && sub != null
              ? _list(sub, title: sub.label)
              : _column(context),
        ),
      ),
    );
  }

  Widget _column(BuildContext context) {
    final icons = _entries.any((e) => e is TuiMenuItem<T> && e.leading != null);
    final items = _items;
    final ticked = _entries
        .whereType<TuiMenuItem<T>>()
        .where((item) => item.checked == true)
        .firstOrNull;
    Widget row(int index, TuiMenuEntry<T> entry) {
      final at = items.indexOf(entry);
      final lit = at >= 0 && (at == _at || _open == index);
      final child = MouseRegion(
        onHover: (event) => _hover(index, event),
        child: KeyedSubtree(
          key: _rows.putIfAbsent(index, GlobalKey.new),
          child: switch (entry) {
            TuiMenuItem<T>() => TuiMenuRow(
              key: entry.key,
              label: entry.label,
              line: entry.line,
              badge: entry.badge,
              badgeTone: entry.badgeTone,
              badgeIcon: entry.badgeIcon,
              digit: entry.digit,
              tooltip: entry.tooltip,
              shortcut: entry.shortcut,
              enabled: entry.enabled,
              destructive: entry.destructive,
              danger: entry.danger,
              checked: entry.checked,
              leading: entry.leading,
              icons: icons,
              lit: lit,
              touch: true,
              height: _heights[index],
              onTap: () => _pick(entry),
            ),
            TuiMenuSubmenu<T>() => TuiMenuRow(
              key: entry.key,
              label: entry.label,
              line: entry.line,
              value: entry.value,
              submenu: true,
              enabled: entry.enabled,
              icons: icons,
              lit: lit,
              touch: true,
              height: _heights[index],
              onTap: () {
                _show(index);
                _afterFrame((child) => child._focus.requestFocus());
              },
            ),
            TuiMenuSwitch<T>() => _SwitchRow(
              key: entry.key,
              label: entry.label,
              line: entry.line,
              on: entry.on,
              enabled: entry.enabled,
              lit: lit,
              onTap: () => _activate(entry),
            ),
            _ => const SizedBox.shrink(),
          },
        ),
      );
      return identical(entry, ticked)
          ? KeyedSubtree(key: _ticked, child: child)
          : child;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.title case final title?) ...[
          TuiMenuRow(
            key: const ValueKey('menu-back'),
            label: title,
            semanticLabel: 'Back from $title',
            leading: const Icon(Icons.chevron_left),
            icons: true,
            touch: true,
            onTap: widget.onBack,
          ),
          const TuiMenuRule(),
        ],
        for (final (index, entry) in _entries.indexed)
          switch (entry) {
            TuiMenuHeader(:final label, :final caps) => TuiMenuCaption(
              label,
              caps: caps,
            ),
            TuiMenuDivider() => const TuiMenuRule(),
            TuiMenuText(:final text, :final mono) => TuiMenuParagraph(
              text,
              mono: mono,
            ),
            _ => row(index, entry),
          },
        if (widget.footer case final footer?)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
            child: Text(
              footer,
              style: TermulInputs.note(TermulThemeData.of(context).palette)
                  .copyWith(fontSize: 11),
            ),
          ),
      ],
    );
  }
}

/// Overflow / ⋮ button that opens a [showTuiMenu] below itself.
class TuiMenuButton<T> extends StatelessWidget {
  const TuiMenuButton({
    super.key,
    required this.entries,
    this.onSelected,
    this.tooltip = 'Menu',
    this.icon = '⋮',
    this.enabled = true,
    this.onPressed,
    this.ink,
  });

  /// Jeansh: the glyph's colour where it stands on a fill; the text's else.
  final Color? ink;

  /// Jeansh: what a tap does instead of the popup, such as a phone's sheet.
  final VoidCallback? onPressed;

  final List<TuiMenuEntry<T>> entries;
  final ValueChanged<T>? onSelected;
  final String tooltip;
  final String icon;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Builder(
      builder: (buttonContext) {
        return Semantics(
          container: true,
          button: true,
          enabled: enabled,
          label: tooltip,
          child: InkWell(
            onTap: !enabled
                ? null
                : onPressed ??
                      () async {
                        final selected = await showTuiMenu<T>(
                          context,
                          anchor: buttonContext,
                          entries: entries,
                        );
                        if (selected != null) onSelected?.call(selected);
                      },
            hoverColor: p.selection,
            child: SizedBox(
              width: 36,
              height: 36,
              child: Center(
                child: ExcludeSemantics(
                  child: Text(
                    icon,
                    style: TextStyle(
                      fontFamily: TermulFonts.ui,
                      fontSize: 16,
                      height: 1,
                      color: enabled ? ink ?? p.text : p.dim,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Wraps [child] so long-press (touch) and secondary-click (desktop) open a
/// Termul context menu at the pointer.
class TuiContextMenuRegion<T> extends StatefulWidget {
  const TuiContextMenuRegion({
    super.key,
    required this.entries,
    required this.child,
    this.onSelected,
    this.enabled = true,
  });

  final List<TuiMenuEntry<T>> entries;
  final Widget child;
  final ValueChanged<T>? onSelected;
  final bool enabled;

  @override
  State<TuiContextMenuRegion<T>> createState() =>
      _TuiContextMenuRegionState<T>();
}

class _TuiContextMenuRegionState<T> extends State<TuiContextMenuRegion<T>> {
  Offset? _lastGlobal;

  Future<void> _open(Offset global) async {
    if (!widget.enabled || widget.entries.isEmpty) return;
    final selected = await showTuiMenu<T>(
      context,
      at: global,
      entries: widget.entries,
    );
    if (selected != null) widget.onSelected?.call(selected);
  }

  @override
  Widget build(BuildContext context) {
    // Desktop secondary click; touch long-press. Avoid stealing primary taps.
    final desktop = switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.linux ||
      TargetPlatform.windows => true,
      _ => false,
    };

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapDown: (d) => _lastGlobal = d.globalPosition,
      onLongPress: () {
        final at = _lastGlobal;
        if (at != null) _open(at);
      },
      onSecondaryTapUp: desktop ? (d) => _open(d.globalPosition) : null,
      child: widget.child,
    );
  }
}

/// Theme helper — apply Termul look to any Material [PopupMenuItem] host.
PopupMenuThemeData tuiPopupMenuTheme(TermulPalette p) => PopupMenuThemeData(
  color: p.panel,
  surfaceTintColor: Colors.transparent,
  shadowColor: Colors.transparent,
  elevation: 0,
  textStyle: TextStyle(fontFamily: TermulFonts.ui, fontSize: 12, color: p.text),
  labelTextStyle: WidgetStateProperty.resolveWith((states) {
    if (states.contains(WidgetState.disabled)) {
      return TextStyle(fontFamily: TermulFonts.ui, fontSize: 12, color: p.dim);
    }
    return TextStyle(fontFamily: TermulFonts.ui, fontSize: 12, color: p.text);
  }),
  shape: RoundedRectangleBorder(
    borderRadius: TermulInputs.radius,
    side: BorderSide(color: p.border),
  ),
);

/// The label shown in a [TuiTextMenu] for a platform [ContextMenuButtonType].
String tuiTextMenuLabel(ContextMenuButtonType type) => switch (type) {
  ContextMenuButtonType.cut => 'Cut',
  ContextMenuButtonType.copy => 'Copy',
  ContextMenuButtonType.paste => 'Paste',
  ContextMenuButtonType.selectAll => 'Select all',
  ContextMenuButtonType.delete => 'Delete',
  ContextMenuButtonType.lookUp => 'Look up',
  ContextMenuButtonType.searchWeb => 'Search web',
  ContextMenuButtonType.share => 'Share',
  ContextMenuButtonType.liveTextInput => 'Scan text',
  ContextMenuButtonType.custom => '',
};

/// Shared `contextMenuBuilder` for termul's text fields: Cut, Copy, Paste, and
/// Select all with desktop shortcuts, disabled items greyed out rather than
/// omitted, Cut and Copy hidden in obscured fields, Paste routed through
/// [PasteTextIntent] so wrappers such as image/file attach share the keyboard
/// path, and platform extras (Look up, Search web, Share, Scan text) kept
/// after the standard rows.
Widget tuiTextContextMenu(BuildContext context, EditableTextState editable) {
  final desktop = isDesktop;
  final mac = defaultTargetPlatform == TargetPlatform.macOS;
  String? key(String k) => desktop ? (mac ? '⌘$k' : 'Ctrl+$k') : null;

  final value = editable.textEditingValue;
  final selection = value.selection;
  final hasSelection = selection.isValid && !selection.isCollapsed;
  final hasText = value.text.isNotEmpty;
  final readOnly = editable.widget.readOnly;
  final obscure = editable.widget.obscureText;
  final canSelect = editable.widget.enableInteractiveSelection;

  final standard = <TuiTextMenuItem>[
    if (!obscure) ...[
      TuiTextMenuItem(
        label: tuiTextMenuLabel(ContextMenuButtonType.cut),
        shortcut: key('X'),
        logName: ContextMenuButtonType.cut.name,
        onPressed: !readOnly && hasSelection
            ? () => editable.cutSelection(SelectionChangedCause.toolbar)
            : null,
      ),
      TuiTextMenuItem(
        label: tuiTextMenuLabel(ContextMenuButtonType.copy),
        shortcut: key('C'),
        logName: ContextMenuButtonType.copy.name,
        onPressed: hasSelection
            ? () => editable.copySelection(SelectionChangedCause.toolbar)
            : null,
      ),
    ],
    TuiTextMenuItem(
      label: tuiTextMenuLabel(ContextMenuButtonType.paste),
      shortcut: key('V'),
      logName: ContextMenuButtonType.paste.name,
      onPressed: readOnly
          ? null
          : () {
              editable.hideToolbar();
              final pasteContext = editable.widget.focusNode.context;
              if (pasteContext != null) {
                Actions.invoke(
                  pasteContext,
                  const PasteTextIntent(SelectionChangedCause.toolbar),
                );
              } else {
                unawaited(editable.pasteText(SelectionChangedCause.toolbar));
              }
            },
    ),
    TuiTextMenuItem(
      label: tuiTextMenuLabel(ContextMenuButtonType.selectAll),
      shortcut: key('A'),
      logName: ContextMenuButtonType.selectAll.name,
      onPressed: canSelect && hasText && !(readOnly && obscure)
          ? () => editable.selectAll(SelectionChangedCause.toolbar)
          : null,
    ),
  ];

  final extras = <TuiTextMenuItem>[
    for (final item in editable.contextMenuButtonItems)
      if (item.type != ContextMenuButtonType.cut &&
          item.type != ContextMenuButtonType.copy &&
          item.type != ContextMenuButtonType.paste &&
          item.type != ContextMenuButtonType.selectAll)
        if ((item.label ?? tuiTextMenuLabel(item.type)) case final label
            when label.isNotEmpty)
          TuiTextMenuItem(
            label: label,
            logName: item.type.name,
            onPressed: item.onPressed,
          ),
  ];

  return TuiTextMenu(
    anchors: editable.contextMenuAnchors,
    panel: desktop,
    items: [...standard, if (extras.isNotEmpty) null, ...extras],
  );
}

/// One row of a [TuiTextMenu]: a word, an optional mono shortcut hint, and
/// what it does.
class TuiTextMenuItem {
  const TuiTextMenuItem({
    required this.label,
    required this.onPressed,
    this.shortcut,
    this.logName,
  });

  final String label;

  /// Null when disabled: rendered greyed out and ignores taps.
  final VoidCallback? onPressed;
  final String? shortcut;

  /// The name a tap is logged under: a fixed word from code.
  final String? logName;
}

/// A text field's selection menu in termul's face, for a field's
/// `contextMenuBuilder`: on a desktop a [showTuiMenu]-like panel at the
/// pointer, rows with their shortcuts; on touch a row of words above
/// the selection, as the platform's own toolbar sits, going on to a second
/// row where the screen is too narrow for one. A null in [items] is a
/// divider, drawn only in the panel.
class TuiTextMenu extends StatelessWidget {
  const TuiTextMenu({
    super.key,
    required this.anchors,
    required this.items,
    required this.panel,
  });

  final TextSelectionToolbarAnchors anchors;
  final List<TuiTextMenuItem?> items;

  /// The desktop panel rather than the touch row.
  final bool panel;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final shown = [
      for (var i = 0; i < items.length; i++)
        if (items[i] != null ||
            (panel && i > 0 && i < items.length - 1 && items[i - 1] != null))
          items[i],
    ];
    Widget tap(TuiTextMenuItem item, Widget child) {
      final enabled = item.onPressed != null;
      return Semantics(
        container: true,
        button: true,
        enabled: enabled,
        label: item.label,
        child: InkWell(
          onTap: enabled
              ? () {
                  logTap(context, item.logName, 'menu item');
                  item.onPressed!();
                }
              : null,
          hoverColor: p.selection,
          child: ExcludeSemantics(child: child),
        ),
      );
    }

    final decoration = BoxDecoration(
      color: p.panel,
      borderRadius: TermulInputs.radius,
      border: Border.all(color: p.border),
      boxShadow: TermulCards.shadow,
    );
    final Widget body = panel
        ? ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: TermulInputs.menuWidth,
              maxWidth: 280,
            ),
            child: IntrinsicWidth(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final item in shown)
                    item == null
                        ? Container(
                            height: 1,
                            margin: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            color: p.border,
                          )
                        : tap(
                            item,
                            TuiMenuRow(
                              label: item.label,
                              shortcut: item.shortcut,
                              enabled: item.onPressed != null,
                              destructive: false,
                            ),
                          ),
                ],
              ),
            ),
          )
        // On a narrow phone, or at a large text size, the words go on to a
        // second row of the same panel rather than past its edge.
        : Wrap(
            children: [
              for (final item in shown.whereType<TuiTextMenuItem>())
                tap(
                  item,
                  Opacity(
                    opacity: item.onPressed != null ? 1 : TermulInputs.disabled,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      child: Text(
                        item.label,
                        style: TextStyle(
                          fontFamily: TermulFonts.ui,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: p.text,
                          height: 1.25,
                          letterSpacing: 0.2,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
    final menu = Material(
      type: MaterialType.transparency,
      child: Container(
        decoration: decoration,
        padding: panel ? const EdgeInsets.symmetric(vertical: 6) : null,
        child: body,
      ),
    );
    final padding = MediaQuery.paddingOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(8, padding.top + 8, 8, 8),
      child: CustomSingleChildLayout(
        delegate: panel
            ? DesktopTextSelectionToolbarLayoutDelegate(
                anchor: anchors.primaryAnchor - Offset(8, padding.top + 8),
              )
            : TextSelectionToolbarLayoutDelegate(
                anchorAbove:
                    anchors.primaryAnchor - Offset(8, padding.top + 16),
                anchorBelow:
                    (anchors.secondaryAnchor ?? anchors.primaryAnchor) -
                    Offset(8, padding.top - 8),
              ),
        child: menu,
      ),
    );
  }
}
