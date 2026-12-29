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
// TuiMenuSwatches: a row of colours, each picked with one tap.
// The panel, its rows, headers and dividers are drawn as the v2 design's
// menus (TermulInputs).

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../telemetry/tap_log.dart';

import 'termul_palette.dart';
import 'termul_theme.dart';
import 'tui_swatch.dart';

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
    this.checked,
    this.logName,
    this.leading,
    this.note,
    this.noteMono = false,
  });

  final T value;
  final String label;

  /// Jeansh: a second line under the label, saying what the row does; in the
  /// code font where [noteMono].
  final String? note;
  final bool noteMono;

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

  /// When true, draws a check mark at the right.
  final bool? checked;
}

/// Jeansh: a row of colours after its label, each picked with one tap.
class TuiMenuSwatches<T> extends TuiMenuEntry<T> {
  const TuiMenuSwatches({
    required this.label,
    required this.swatches,
    this.leading,
    this.logName,
  });

  final String label;
  final List<({T value, Color color, String label, bool selected})> swatches;
  final Widget? leading;
  final String? logName;
}

/// Jeansh: a small caption over a group of rows; nothing to pick.
class TuiMenuHeader<T> extends TuiMenuEntry<T> {
  const TuiMenuHeader(this.label, {this.caps = true});

  final String label;

  /// Drawn in small capitals. False for words whose case says something, such
  /// as a path, which then wraps rather than being cut.
  final bool caps;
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
  final icons = entries.any(
    (e) =>
        (e is TuiMenuItem<T> && e.leading != null) ||
        (e is TuiMenuSwatches<T> && e.leading != null),
  );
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
    items: [
      for (final entry in entries) _toPopupEntry(entry, p, context, icons),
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
    TuiMenuSwatches() => _TuiSwatchEntry<T>(entry, opener),
    TuiMenuHeader(:final label, :final caps) => PopupMenuItem<T>(
      enabled: false,
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 14),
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
    TuiMenuItem(
      :final value,
      :final label,
      :final shortcut,
      :final enabled,
      :final destructive,
      :final checked,
      :final logName,
      :final leading,
      :final note,
      :final noteMono,
    ) =>
      PopupMenuItem<T>(
        value: value,
        enabled: enabled,
        onTap: () => logTap(opener, logName, 'menu item'),
        height: TermulInputs.rowHeight,
        padding: EdgeInsets.zero,
        child: _TuiMenuRow(
          label: label,
          shortcut: shortcut,
          enabled: enabled,
          destructive: destructive,
          checked: checked,
          leading: leading,
          icons: icons,
          note: note,
          noteMono: noteMono,
        ),
      ),
  };
}

/// A [TuiMenuSwatches] as a popup entry. Not a [PopupMenuItem], which would
/// fold its colours into one control.
class _TuiSwatchEntry<T> extends PopupMenuEntry<T> {
  const _TuiSwatchEntry(this.entry, this.opener);

  final TuiMenuSwatches<T> entry;
  final BuildContext opener;

  @override
  double get height => 36;

  @override
  bool represents(T? value) => false;

  @override
  State<_TuiSwatchEntry<T>> createState() => _TuiSwatchEntryState<T>();
}

class _TuiSwatchEntryState<T> extends State<_TuiSwatchEntry<T>> {
  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final entry = widget.entry;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        children: [
          _menuIcon(p, entry.leading),
          const SizedBox(width: 10),
          Text(entry.label, style: TermulInputs.row(p)),
          const SizedBox(width: 16),
          // Onto a second line when they are more than the menu is wide.
          Flexible(
            child: Wrap(
              children: [
                for (final swatch in entry.swatches)
                  TuiSwatch(
                    color: swatch.color,
                    label: swatch.label,
                    selected: swatch.selected,
                    size: 20,
                    onTap: () {
                      logTap(widget.opener, entry.logName, 'menu item');
                      Navigator.of(context).pop<T>(swatch.value);
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The 16 square before a row's label.
Widget _menuIcon(TermulPalette p, Widget? icon) => SizedBox(
  width: 16,
  child: Center(
    child: IconTheme.merge(
      data: IconThemeData(size: 16, color: p.muted),
      child: icon ?? const SizedBox.shrink(),
    ),
  ),
);

class _TuiMenuRow extends StatelessWidget {
  const _TuiMenuRow({
    required this.label,
    this.shortcut,
    required this.enabled,
    required this.destructive,
    this.checked,
    this.leading,
    this.icons = false,
    this.note,
    this.noteMono = false,
  });

  final String label;
  final String? note;
  final bool noteMono;
  final String? shortcut;
  final bool enabled;
  final bool destructive;
  final bool? checked;
  final Widget? leading;

  /// Whether the menu's rows keep room for an icon.
  final bool icons;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final fg = destructive ? (p.isLight ? p.deep : p.red) : p.text;
    // Some callers say ✓ as a shortcut, for a phone's sheet: one mark here.
    final ticked = checked == true || shortcut == '✓';
    final hint = shortcut == '✓' ? null : shortcut;

    final row = TuiRowLight(
      danger: destructive,
      enabled: enabled,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: TermulInputs.rowHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Row(
            children: [
              if (icons) ...[_menuIcon(p, leading), const SizedBox(width: 10)],
              Expanded(
                child: note == null
                    ? Text(label, style: TermulInputs.row(p, fg))
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(label, style: TermulInputs.row(p, fg)),
                          Text(
                            note!,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: noteMono
                                ? TermulInputs.note(p)
                                      .copyWith(fontFamily: TermulFonts.mono)
                                : TermulInputs.note(p),
                          ),
                        ],
                      ),
              ),
              if (hint != null) ...[
                const SizedBox(width: 16),
                Text(hint, style: TermulInputs.note(p)),
              ],
              if (ticked) ...[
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
    );
    // A row that is a switch says whether it is on, not only by its glyph.
    return checked == null ? row : Semantics(checked: checked, child: row);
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
  final VoidCallback onPressed;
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
    Widget tap(TuiTextMenuItem item, Widget child) => Semantics(
      container: true,
      button: true,
      label: item.label,
      child: InkWell(
        onTap: () {
          logTap(context, item.logName, 'menu item');
          item.onPressed();
        },
        hoverColor: p.selection,
        child: ExcludeSemantics(child: child),
      ),
    );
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
                            _TuiMenuRow(
                              label: item.label,
                              shortcut: item.shortcut,
                              enabled: true,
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
                  Padding(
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
