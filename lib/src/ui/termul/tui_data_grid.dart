// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_data_grid.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// As upstream, plus Jeansh's additions for the SQL browser: header sort,
// a menu per row, and the selected row. The header, cells and row numbers
// are drawn as the "db" boards of "Spaces · Components" have them.

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'termul_palette.dart';
import 'termul_theme.dart';

/// Column header for [TuiDataGrid].
class TuiDataGridColumn {
  const TuiDataGridColumn({
    required this.id,
    required this.label,
    this.width = 140,
    this.type = '',
    this.primaryKey = false,
    this.filtered = false,
    this.numeric = false,
  });

  final String id;
  final String label;
  final double width;

  /// The column's SQL type, shown after its name; empty shows none.
  final String type;

  /// Marked with a key.
  final bool primaryKey;

  /// A filter narrows the rows by this column.
  final bool filtered;

  /// Set to the right, header and cells.
  final bool numeric;

  static final _numberType = RegExp(
    r'^((tiny|small|medium|big)?(int\d*|integer|serial\d*)|numeric|decimal|'
    r'float\d*|double|real|money)\b',
    caseSensitive: false,
  );
  // Not a code with a leading zero, which reads as text.
  static final _number = RegExp(r'^-?(0|[1-9]\d*)(\.\d+)?$');

  /// Whether a column holds numbers: by its SQL [type], or where none is
  /// known, by what [values] hold.
  static bool holdsNumbers(String type, Iterable<String?> values) {
    if (type.isNotEmpty) {
      return !type.contains('[') && _numberType.hasMatch(type);
    }
    var any = false;
    for (final v in values.take(100)) {
      if (v == null) continue;
      if (!_number.hasMatch(v)) return false;
      any = true;
    }
    return any;
  }
}

/// One cell — [value] `null` renders as NULL.
class TuiDataGridCell {
  const TuiDataGridCell({this.value, this.dirty = false});

  final String? value;
  final bool dirty;
}

/// One result row.
class TuiDataGridRow {
  const TuiDataGridRow({
    required this.id,
    required this.cells,
    this.isNew = false,
    this.deleted = false,
    this.number,
  });

  final String id;
  final List<TuiDataGridCell> cells;
  final bool isNew;
  final bool deleted;

  /// Its number in the row header; a new row shows + instead.
  final int? number;
}

/// The row header's width.
const _numberWidth = 44.0;

/// Scrollable database result grid — mono cells, dirty/new/deleted states.
///
/// Horizontal scroll on narrow viewports; columns keep [TuiDataGridColumn.width].
/// Editing is host-driven via [onCellTap] (open your own editor / sheet).
class TuiDataGrid extends StatelessWidget {
  const TuiDataGrid({
    super.key,
    required this.columns,
    required this.rows,
    this.selected,
    this.onSelect,
    this.onCellTap,
    this.readOnly = false,
    this.errorBanner,
    this.minColumnWidth = 100,
    this.sortColumn,
    this.sortDesc = false,
    this.onSort,
    this.onRowMenu,
    this.selectedRow,
    this.rowNumbers = false,
  });

  final List<TuiDataGridColumn> columns;
  final List<TuiDataGridRow> rows;

  /// `(rowIndex, columnIndex)` of the focused cell.
  final (int, int)? selected;
  final ValueChanged<(int, int)>? onSelect;

  /// Fired when a cell is activated (tap). Host opens an editor.
  final void Function(int row, int column)? onCellTap;
  final bool readOnly;
  final String? errorBanner;
  final double minColumnWidth;

  /// The column the rows are ordered by, and which way: its header shows an
  /// arrow. A tap on a header calls [onSort] with the column's index.
  final int? sortColumn;
  final bool sortDesc;
  final ValueChanged<int>? onSort;

  /// A long press or a right-click on a row, where it was made.
  final void Function(int row, Offset at)? onRowMenu;

  /// The row the detail panel shows, marked in the grid.
  final int? selectedRow;

  /// A column of row numbers at the left.
  final bool rowNumbers;

  List<double> get _widths => [
    for (final c in columns) math.max(c.width, minColumnWidth),
  ];

  double get _tableWidth =>
      _widths.fold(rowNumbers ? _numberWidth : 0, (a, b) => a + b);

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final widths = _widths;
    final tableWidth = _tableWidth;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (errorBanner != null && errorBanner!.isNotEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: p.isLight ? p.deep : p.red.withValues(alpha: 0.2),
            child: Text(
              errorBanner!,
              style: TextStyle(
                fontFamily: TermulFonts.mono,
                fontSize: 12,
                color: p.isLight ? p.panel : p.red,
              ),
            ),
          ),
        Expanded(
          child: Scrollbar(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: tableWidth,
                child: Column(
                  children: [
                    _HeaderRow(
                      columns: columns,
                      widths: widths,
                      sortColumn: sortColumn,
                      sortDesc: sortDesc,
                      onSort: onSort,
                      rowNumbers: rowNumbers,
                    ),
                    Divider(height: 1, thickness: 1, color: p.border),
                    Expanded(
                      child: ListView.builder(
                        itemCount: rows.length,
                        itemBuilder: (context, r) => _DataRow(
                          rowIndex: r,
                          row: rows[r],
                          columns: columns,
                          widths: widths,
                          selected: selected,
                          readOnly: readOnly,
                          onSelect: onSelect,
                          onCellTap: onCellTap,
                          onRowMenu: onRowMenu,
                          marked: selectedRow == r,
                          rowNumbers: rowNumbers,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow({
    required this.columns,
    required this.widths,
    required this.rowNumbers,
    this.sortColumn,
    this.sortDesc = false,
    this.onSort,
  });

  final List<TuiDataGridColumn> columns;
  final List<double> widths;
  final bool rowNumbers;
  final int? sortColumn;
  final bool sortDesc;
  final ValueChanged<int>? onSort;

  Widget _cell(TermulPalette p, int i) {
    final column = columns[i];
    final sorted = sortColumn == i;
    // What the name leaves for the icons beside it.
    final room =
        widths[i] -
        20 -
        (column.primaryKey ? 18 : 0) -
        (sorted ? 16 : 0) -
        (column.filtered ? 16 : 0);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Row(
              mainAxisAlignment: column.numeric
                  ? MainAxisAlignment.end
                  : MainAxisAlignment.start,
              children: [
                if (column.primaryKey) ...[
                  Icon(
                    Icons.vpn_key,
                    key: const ValueKey('primary-key'),
                    size: 12,
                    color: p.yellow,
                  ),
                  const SizedBox(width: 6),
                ],
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: math.max(0, room)),
                  child: Text(
                    column.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: TermulFonts.ui,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: p.text,
                    ),
                  ),
                ),
                if (column.type.isNotEmpty)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        column.type,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: TermulFonts.mono,
                          fontSize: 11,
                          color: p.dim,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (column.filtered)
            Icon(
              Icons.filter_alt,
              key: const ValueKey('column-filtered'),
              size: 14,
              color: p.accent,
            ),
          if (sorted)
            Icon(
              sortDesc ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up,
              key: ValueKey('sort-${sortDesc ? 'desc' : 'asc'}'),
              size: 16,
              color: p.accent,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      color: p.surface,
      child: Row(
        children: [
          if (rowNumbers) const SizedBox(width: _numberWidth),
          for (var i = 0; i < columns.length; i++)
            SizedBox(
              width: widths[i],
              child: InkWell(
                onTap: onSort == null ? null : () => onSort!(i),
                child: _cell(p, i),
              ),
            ),
        ],
      ),
    );
  }
}

/// The number at a row's left: + on a new one, struck through on one to be
/// deleted.
class _RowNumber extends StatelessWidget {
  const _RowNumber({required this.row});

  final TuiDataGridRow row;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return SizedBox(
      width: _numberWidth,
      child: Text(
        row.isNew ? '+' : '${row.number ?? ''}',
        textAlign: TextAlign.center,
        maxLines: 1,
        style: TextStyle(
          fontFamily: TermulFonts.mono,
          fontSize: row.isNew ? 13 : 11,
          fontWeight: row.isNew ? FontWeight.w700 : FontWeight.w400,
          decoration: row.deleted ? TextDecoration.lineThrough : null,
          color: row.isNew
              ? p.green
              : row.deleted
              ? p.red
              : p.dim,
        ),
      ),
    );
  }
}

class _DataRow extends StatelessWidget {
  const _DataRow({
    required this.rowIndex,
    required this.row,
    required this.columns,
    required this.widths,
    required this.selected,
    required this.readOnly,
    this.onSelect,
    this.onCellTap,
    this.onRowMenu,
    this.marked = false,
    this.rowNumbers = false,
  });

  final bool rowNumbers;
  final void Function(int row, Offset at)? onRowMenu;
  final bool marked;
  final int rowIndex;
  final TuiDataGridRow row;
  final List<TuiDataGridColumn> columns;
  final List<double> widths;
  final (int, int)? selected;
  final bool readOnly;
  final ValueChanged<(int, int)>? onSelect;
  final void Function(int row, int column)? onCellTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;

    Color? bg;
    if (marked) {
      bg = p.selection.withValues(alpha: 0.5);
    }
    if (row.deleted) {
      bg = p.red.withValues(alpha: p.isLight ? 0.06 : 0.12);
    } else if (row.isNew) {
      bg = p.green.withValues(alpha: p.isLight ? 0.06 : 0.1);
    }

    Widget line = DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        border: Border(
          left: BorderSide(
            // The row header's + says it where there is one.
            color: row.isNew && !rowNumbers ? p.green : Colors.transparent,
            width: 2,
          ),
          bottom: BorderSide(color: p.border),
        ),
      ),
      child: Row(
        children: [
          if (rowNumbers) _RowNumber(row: row),
          for (var c = 0; c < columns.length; c++)
            SizedBox(
              width: widths[c],
              child: _Cell(
                numeric: columns[c].numeric,
                value: c < row.cells.length ? row.cells[c].value : null,
                dirty: c < row.cells.length && row.cells[c].dirty,
                deleted: row.deleted,
                selected: selected == (rowIndex, c),
                readOnly: readOnly,
                onTap: () {
                  onSelect?.call((rowIndex, c));
                  if (!readOnly) onCellTap?.call(rowIndex, c);
                },
              ),
            ),
        ],
      ),
    );
    final menu = onRowMenu;
    if (menu != null) {
      line = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPressStart: (d) => menu(rowIndex, d.globalPosition),
        onSecondaryTapUp: (d) => menu(rowIndex, d.globalPosition),
        child: line,
      );
    }
    return line;
  }
}

class _Cell extends StatelessWidget {
  const _Cell({
    required this.value,
    required this.dirty,
    required this.deleted,
    required this.selected,
    required this.readOnly,
    required this.numeric,
    this.onTap,
  });

  final String? value;
  final bool dirty;
  final bool deleted;
  final bool selected;
  final bool readOnly;
  final bool numeric;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final isNull = value == null;
    final text = isNull ? 'NULL' : value!;

    return Material(
      color: selected
          ? p.accent.withValues(alpha: p.isLight ? 0.12 : 0.16)
          : dirty
          ? p.yellow.withValues(alpha: p.isLight ? 0.1 : 0.14)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        hoverColor: p.selection,
        child: Container(
          // Over the cell, so choosing one moves nothing.
          foregroundDecoration: selected
              ? BoxDecoration(border: Border.all(color: p.accent, width: 2))
              : null,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: numeric ? TextAlign.right : TextAlign.left,
            style: TextStyle(
              fontFamily: TermulFonts.mono,
              fontSize: 12,
              height: 1.3,
              fontStyle: isNull ? FontStyle.italic : FontStyle.normal,
              decoration: deleted ? TextDecoration.lineThrough : null,
              color: isNull || deleted ? p.dim : p.text,
            ),
          ),
        ),
      ),
    );
  }
}

// ── JSON tree ──────────────────────────────────────────────────────────────

/// One document card — index, copy action, nested [TuiJsonTree].
class TuiJsonCard extends StatelessWidget {
  const TuiJsonCard({
    super.key,
    required this.index,
    required this.data,
    this.onCopy,
  });

  final int index;
  final Map<String, dynamic> data;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 4, 0),
            child: Row(
              children: [
                Text(
                  '$index',
                  style: TextStyle(
                    fontFamily: TermulFonts.mono,
                    fontSize: 11,
                    color: p.dim,
                  ),
                ),
                const Spacer(),
                if (onCopy != null)
                  IconButton(
                    tooltip: 'Copy JSON',
                    visualDensity: VisualDensity.compact,
                    icon: Text(
                      '⎘',
                      style: TextStyle(
                        fontFamily: TermulFonts.mono,
                        fontSize: 14,
                        color: p.muted,
                      ),
                    ),
                    onPressed: onCopy,
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TuiJsonTree(value: data),
          ),
        ],
      ),
    );
  }
}

/// Foldable JSON object / array / scalar tree.
class TuiJsonTree extends StatelessWidget {
  const TuiJsonTree({
    super.key,
    required this.value,
    this.rootName,
    this.maxChildren = 100,
    this.foldStrings = false,
  });

  final Object? value;
  final String? rootName;
  final int maxChildren;

  /// Strings as they read, not as JSON would escape them, and one longer than
  /// [TuiJsonNode.foldAt] cut short behind a "show more".
  final bool foldStrings;

  @override
  Widget build(BuildContext context) {
    if (rootName != null) {
      return TuiJsonNode(
        name: rootName!,
        value: value,
        maxChildren: maxChildren,
        foldStrings: foldStrings,
      );
    }
    final v = value;
    // The first [maxChildren] of a big root only, as every node below it:
    // a list of 50,000 items is not 50,000 widgets.
    final entries = switch (v) {
      Map() => [for (final e in v.entries) ('${e.key}', e.value)],
      List() => [for (final (i, item) in v.indexed) ('$i', item)],
      _ => null,
    };
    if (entries != null) {
      final p = TermulThemeData.of(context).palette;
      final rest = entries.length - maxChildren;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (name, item) in entries.take(maxChildren))
            TuiJsonNode(
              name: name,
              value: item,
              maxChildren: maxChildren,
              foldStrings: foldStrings,
            ),
          if (rest > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 2, 12, 4),
              child: Text(
                '… $rest more',
                style: TextStyle(
                  fontFamily: TermulFonts.mono,
                  fontSize: 11,
                  color: p.dim,
                ),
              ),
            ),
        ],
      );
    }
    return TuiJsonNode(
      name: 'value',
      value: v,
      maxChildren: maxChildren,
      foldStrings: foldStrings,
    );
  }
}

/// One field / index in a JSON tree.
class TuiJsonNode extends StatefulWidget {
  const TuiJsonNode({
    super.key,
    required this.name,
    required this.value,
    this.depth = 0,
    this.maxChildren = 100,
    this.foldStrings = false,
  });

  /// How much of a folded string shows before "show more".
  static const foldAt = 200;

  final String name;
  final Object? value;
  final int depth;
  final int maxChildren;
  final bool foldStrings;

  @override
  State<TuiJsonNode> createState() => _TuiJsonNodeState();
}

class _TuiJsonNodeState extends State<TuiJsonNode> {
  bool _open = false;
  bool _whole = false;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final value = widget.value;

    final wrapped =
        value is Map &&
        value.length == 1 &&
        '${value.keys.first}'.startsWith(r'$');

    final children = switch (value) {
      Map map when map.isNotEmpty && !wrapped => [
        for (final e in map.entries) ('${e.key}', e.value),
      ],
      List list when list.isNotEmpty => [
        for (final (i, item) in list.indexed) ('$i', item),
      ],
      _ => null,
    };

    final indent = 12.0 + widget.depth * 16;

    if (children == null) {
      final fold =
          widget.foldStrings &&
          value is String &&
          value.length > TuiJsonNode.foldAt;
      final text = widget.foldStrings && value is String
          ? (fold && !_whole ? value.substring(0, TuiJsonNode.foldAt) : value)
          : _encode(value);
      return Padding(
        padding: EdgeInsets.fromLTRB(indent + 20, 3, 12, 3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText.rich(
              TextSpan(
                style: TextStyle(
                  fontFamily: TermulFonts.mono,
                  fontSize: 12,
                  height: 1.35,
                  color: p.text,
                ),
                children: [
                  TextSpan(
                    text: widget.name,
                    style: TextStyle(color: p.accent),
                  ),
                  const TextSpan(text: ': '),
                  TextSpan(
                    text: fold && !_whole ? '$text…' : text,
                    style: TextStyle(color: value is String ? p.cyan : p.text),
                  ),
                ],
              ),
            ),
            if (fold)
              InkWell(
                onTap: () => setState(() => _whole = !_whole),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    _whole ? 'show less' : 'show more',
                    style: TextStyle(
                      fontFamily: TermulFonts.mono,
                      fontSize: 11,
                      color: p.accent,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    final shown = children.take(widget.maxChildren).toList();
    final rest = children.length - shown.length;
    final summary = value is List
        ? 'Array(${children.length})'
        : 'Object(${children.length})';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => _open = !_open),
          hoverColor: p.selection,
          child: Padding(
            padding: EdgeInsets.fromLTRB(indent, 3, 12, 3),
            child: Row(
              children: [
                SizedBox(
                  width: 16,
                  child: Text(
                    _open ? '▾' : '▸',
                    style: TextStyle(
                      fontFamily: TermulFonts.mono,
                      fontSize: 11,
                      color: p.dim,
                    ),
                  ),
                ),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      style: TextStyle(
                        fontFamily: TermulFonts.mono,
                        fontSize: 12,
                        height: 1.35,
                      ),
                      children: [
                        TextSpan(
                          text: widget.name,
                          style: TextStyle(color: p.accent),
                        ),
                        TextSpan(
                          text: ': $summary',
                          style: TextStyle(color: p.muted),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_open) ...[
          for (final (name, child) in shown)
            TuiJsonNode(
              name: name,
              value: child,
              depth: widget.depth + 1,
              maxChildren: widget.maxChildren,
              foldStrings: widget.foldStrings,
            ),
          if (rest > 0)
            Padding(
              padding: EdgeInsets.fromLTRB(indent + 20, 2, 12, 4),
              child: Text(
                '… $rest more',
                style: TextStyle(
                  fontFamily: TermulFonts.mono,
                  fontSize: 11,
                  color: p.dim,
                ),
              ),
            ),
        ],
      ],
    );
  }

  String _encode(Object? value) {
    try {
      return jsonEncode(value);
    } catch (_) {
      return '$value';
    }
  }
}
