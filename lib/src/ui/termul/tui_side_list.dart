// Not from upstream: termul has a sidebar of workspaces and agents but no
// plain list of rows to pick one from. This is that list, as the v2 Settings
// design (S19, S23p) draws it: an icon and a name, the picked row filled with
// the accent, a count while searching, and on a phone a chevron.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'termul_palette.dart';
import 'termul_theme.dart';

class TuiSideListItem {
  const TuiSideListItem({
    required this.id,
    required this.title,
    this.icon,
    this.count,
    this.dimmed = false,
  });

  final String id;
  final String title;
  final IconData? icon;

  /// How many settings a search found in this row; shown at its end.
  final int? count;

  /// Drawn faint: a search found nothing in it. It can still be picked.
  final bool dimmed;
}

/// A list of rows, one of them selected, as termul's sidebar draws its rows.
///
/// From the keyboard: ↑ and ↓ move a cursor, Home and End go to the ends, and
/// Enter or Space picks the row the cursor is on, as a tap does.
class TuiSideList extends StatefulWidget {
  const TuiSideList({
    super.key,
    required this.items,
    required this.onSelect,
    this.selectedId,
    this.focusNode,
    this.semanticLabel,
    this.chevrons = false,
  });

  /// A phone's list: each row ends in a chevron.
  final bool chevrons;

  final List<TuiSideListItem> items;
  final String? selectedId;
  final ValueChanged<String> onSelect;
  final FocusNode? focusNode;
  final String? semanticLabel;

  @override
  State<TuiSideList> createState() => _TuiSideListState();
}

class _TuiSideListState extends State<TuiSideList> {
  late final FocusNode _ownFocus = FocusNode(debugLabel: 'TuiSideList');
  FocusNode get _focus => widget.focusNode ?? _ownFocus;
  final _rowKeys = <String, GlobalKey>{};
  int _cursor = 0;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _cursor = _indexOfSelected();
    _focus.addListener(_focusChanged);
  }

  @override
  void didUpdateWidget(TuiSideList old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      (old.focusNode ?? _ownFocus).removeListener(_focusChanged);
      _focus.addListener(_focusChanged);
    }
    if (widget.items.length != old.items.length ||
        widget.selectedId != old.selectedId) {
      _cursor = widget.selectedId == old.selectedId
          ? _cursor.clamp(0, (widget.items.length - 1).clamp(0, 1 << 20))
          : _indexOfSelected();
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_focusChanged);
    _ownFocus.dispose();
    super.dispose();
  }

  int _indexOfSelected() {
    final i = widget.items.indexWhere((e) => e.id == widget.selectedId);
    return i < 0 ? 0 : i;
  }

  void _focusChanged() {
    if (_focused != _focus.hasFocus) {
      setState(() => _focused = _focus.hasFocus);
    }
  }

  void _move(int to) {
    if (widget.items.isEmpty) return;
    final next = to.clamp(0, widget.items.length - 1);
    setState(() => _cursor = next);
    final context = _rowKeys[widget.items[next].id]?.currentContext;
    if (context != null) {
      Scrollable.ensureVisible(
        context,
        duration: const Duration(milliseconds: 80),
      );
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || widget.items.isEmpty) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _move(_cursor + 1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _move(_cursor - 1);
    } else if (key == LogicalKeyboardKey.home) {
      _move(0);
    } else if (key == LogicalKeyboardKey.end) {
      _move(widget.items.length - 1);
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      widget.onSelect(
        widget.items[_cursor.clamp(0, widget.items.length - 1)].id,
      );
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Focus(
      focusNode: _focus,
      onKeyEvent: _key,
      child: Semantics(
        container: true,
        label: widget.semanticLabel,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < widget.items.length; i++)
                _Row(
                  key: _rowKeys.putIfAbsent(widget.items[i].id, GlobalKey.new),
                  item: widget.items[i],
                  selected: widget.items[i].id == widget.selectedId,
                  cursor: _focused && i == _cursor,
                  palette: p,
                  chevron: widget.chevrons,
                  onTap: () {
                    _focus.requestFocus();
                    setState(() => _cursor = i);
                    widget.onSelect(widget.items[i].id);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Row extends StatefulWidget {
  const _Row({
    super.key,
    required this.item,
    required this.selected,
    required this.cursor,
    required this.palette,
    required this.chevron,
    required this.onTap,
  });

  final TuiSideListItem item;
  final bool selected;
  final bool cursor;
  final TermulPalette palette;
  final bool chevron;
  final VoidCallback onTap;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final item = widget.item;
    final selected = widget.selected;
    final bg = selected
        ? p.accent
        : (_hover ? p.surface.withValues(alpha: 0.45) : Colors.transparent);
    // What reads on the accent, and elsewhere.
    final ink = selected ? (p.isLight ? p.panel : p.bg) : p.text;
    final count = item.count;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Semantics(
          button: true,
          selected: selected,
          label: count == null
              ? item.title
              : '${item.title}, $count ${count == 1 ? 'match' : 'matches'}',
          excludeSemantics: true,
          onTap: widget.onTap,
          child: Opacity(
            opacity: item.dimmed && !selected ? 0.4 : 1,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 80),
              margin: const EdgeInsets.symmetric(vertical: 2),
              constraints: const BoxConstraints(minHeight: 34),
              padding: const EdgeInsets.fromLTRB(12, 7, 10, 7),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: widget.cursor ? p.accent : Colors.transparent,
                ),
              ),
              child: Row(
                children: [
                  if (item.icon case final icon?) ...[
                    Icon(icon, size: 16, color: ink),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: ink,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        fontFamily: TermulFonts.mono,
                      ),
                    ),
                  ),
                  if (count != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      decoration: BoxDecoration(
                        color: selected ? ink : p.surface,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Text(
                        '$count',
                        style: TextStyle(
                          color: selected ? p.accent : p.text,
                          fontSize: 11,
                          fontFamily: TermulFonts.mono,
                        ),
                      ),
                    ),
                  if (widget.chevron) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.chevron_right, size: 18, color: p.dim),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
