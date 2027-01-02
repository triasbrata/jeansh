// Jeansh's own, in termul's style: a searchable, foldable, lazy-rendered
// picker menu for long lists (repositories with worktrees, branches, etc.),
// shown as a raised card under its anchor on desktop and in a bottom sheet on
// a phone.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../telemetry/tap_log.dart';
import 'termul_theme.dart';
import 'tui_button.dart';
import 'tui_chrome.dart';
import 'tui_menu.dart';
import 'tui_search_box.dart';
import 'tui_sheet.dart';
import 'tui_text.dart';
import 'tui_tooltip.dart';

/// Marks the picker card or sheet, for tests.
const tuiPickerMenuKey = ValueKey('tui-picker-menu');

/// Truncates [text] in the middle with `'…'` so it fits in [maxWidth] on one
/// line, or returns [text] unchanged when it already fits.
String middleEllipsis(
  String text, {
  required double maxWidth,
  required TextStyle style,
  required TextDirection textDirection,
  TextScaler textScaler = TextScaler.noScaling,
}) {
  if (text.isEmpty || maxWidth <= 0) return text;
  double measure(String s) {
    final painter = TextPainter(
      text: TextSpan(text: s, style: style),
      maxLines: 1,
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  if (measure(text) <= maxWidth) return text;
  const ellipsis = '…';
  if (measure(ellipsis) > maxWidth) return ellipsis;

  // Binary search the maximum total characters (prefix + suffix) around '…'.
  var lo = 0;
  var hi = text.length - 1;
  var best = ellipsis;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final head = (mid + 1) >> 1;
    final tail = mid - head;
    final candidate =
        '${text.substring(0, head)}$ellipsis${text.substring(text.length - tail)}';
    if (measure(candidate) <= maxWidth) {
      best = candidate;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return best;
}

/// One line of text that cuts in the middle with `'…'` when it does not fit,
/// optionally showing the whole text in a [TuiTooltip].
class TuiMiddleEllipsisText extends StatelessWidget {
  const TuiMiddleEllipsisText(
    this.text, {
    super.key,
    required this.style,
    this.emphasize = const [],
    this.highlightStyle,
  });

  final String text;
  final TextStyle style;
  final List<String> emphasize;
  final TextStyle? highlightStyle;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final shown = constraints.maxWidth.isFinite
          ? middleEllipsis(
              text,
              maxWidth: constraints.maxWidth,
              style: style,
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            )
          : text;
      if (emphasize.isNotEmpty && highlightStyle != null) {
        return Text.rich(
          tuiMarked(shown, emphasize, highlightStyle!),
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.clip,
          style: style,
        );
      }
      return Text(
        shown,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.clip,
        style: style,
      );
    },
  );
}

/// An entry in a [TuiPickerMenu].
sealed class TuiPickerEntry<T> {
  const TuiPickerEntry();
}

/// A non-interactive section caption. Hidden automatically while searching if
/// no item under it matches.
class TuiPickerHeader<T> extends TuiPickerEntry<T> {
  const TuiPickerHeader(this.label, {this.caps = true});

  final String label;
  final bool caps;
}

/// A hairline divider between groups.
class TuiPickerDivider<T> extends TuiPickerEntry<T> {
  const TuiPickerDivider();
}

/// A foldable group of items (e.g. `"Worktrees (223)"` or `"Remote (42)"`).
class TuiPickerFold<T> extends TuiPickerEntry<T> {
  const TuiPickerFold({
    required this.id,
    required this.label,
    required this.children,
    this.initialOpen = false,
    this.openOnSearch = true,
    this.indent = 0,
  });

  /// Stable key for remembering open/closed state while the menu is open.
  final String id;
  final String label;
  final List<TuiPickerItem<T>> children;

  /// Whether the group starts open before any search query is typed.
  final bool initialOpen;

  /// Whether the group opens automatically while searching when children match.
  final bool openOnSearch;

  /// Nesting level (0 = top-level, 1 = under a parent item).
  final int indent;
}

/// A selectable row in a [TuiPickerMenu].
class TuiPickerItem<T> extends TuiPickerEntry<T> {
  const TuiPickerItem({
    required this.value,
    required this.label,
    this.detail,
    this.searchText,
    this.leading,
    this.checked = false,
    this.enabled = true,
    this.middleEllipsis = false,
    this.tooltip,
    this.logName,
    this.indent = 0,
    this.subGroup,
  });

  final T value;
  final String label;

  /// Secondary dim text shown on the same line (e.g. a worktree's branch).
  final String? detail;

  /// Extra text matched by search in addition to [label] and [detail].
  final String? searchText;

  /// Optional leading icon/widget.
  final Widget? leading;

  /// Draws a check mark at the right.
  final bool checked;
  final bool enabled;

  /// Cuts [label] in the middle on one line when it overflows.
  final bool middleEllipsis;

  /// Shown in a [TuiTooltip] on hover / long press.
  final String? tooltip;

  /// Fixed name logged on tap.
  final String? logName;

  /// Nesting level (0 = top-level, 1 = under a fold).
  final int indent;

  /// Optional foldable subgroup attached directly beneath this item (such as a
  /// repository's worktrees).
  final TuiPickerFold<T>? subGroup;
}

/// Opens a searchable, foldable, lazy-rendered picker menu.
///
/// On desktop (`!phone`), opens as a raised card anchored below [anchor] (or
/// [anchorRect]). On phone (`phone`), opens in a bottom sheet with the same
/// search, folds, and keyboard navigation.
Future<T?> showTuiPickerMenu<T>(
  BuildContext context, {
  BuildContext? anchor,
  Rect? anchorRect,
  bool phone = false,
  Key? cardKey = tuiPickerMenuKey,
  String searchHint = 'Search…',
  String? title,
  required List<TuiPickerEntry<T>> entries,
  List<TuiPickerItem<T>> footer = const [],
  double width = 340,
  double maxHeight = 420,
}) {
  if (phone) {
    final app = Navigator.of(context, rootNavigator: true).context;
    return showTuiSheet<T>(
      app,
      maxHeightFactor: 0.85,
      builder: (sheet) => Flexible(
        child: TuiPickerMenu<T>(
          key: cardKey,
          entries: entries,
          footer: footer,
          searchHint: searchHint,
          title: title,
          phone: true,
          onSelect: (value) => Navigator.of(sheet).pop(value),
          onClose: () => Navigator.of(sheet).pop(),
        ),
      ),
    );
  }

  Rect? rect = anchorRect;
  if (rect == null && anchor != null) {
    final box = anchor.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      rect = box.localToGlobal(Offset.zero) & box.size;
    }
  }

  closeOpenMenus();
  return showDialog<T>(
    context: context,
    barrierColor: Colors.transparent,
    useSafeArea: false,
    builder: (dialog) => _DesktopPickerCard<T>(
      cardKey: cardKey,
      anchor: rect,
      width: width,
      maxHeight: maxHeight,
      child: TuiPickerMenu<T>(
        entries: entries,
        footer: footer,
        searchHint: searchHint,
        title: title,
        phone: false,
        onSelect: (value) => Navigator.of(dialog).pop(value),
        onClose: () => Navigator.of(dialog).pop(),
      ),
    ),
  );
}

class _DesktopPickerCard<T> extends StatelessWidget {
  const _DesktopPickerCard({
    required this.cardKey,
    required this.anchor,
    required this.width,
    required this.maxHeight,
    required this.child,
  });

  final Key? cardKey;
  final Rect? anchor;
  final double width;
  final double maxHeight;
  final Widget child;

  static const _inset = 10.0;
  static const _gap = 4.0;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = math.min(width, math.max(0.0, size.width - 2 * _inset));
    final x = (anchor?.left ?? _inset)
        .clamp(_inset, math.max(_inset, size.width - wide - _inset))
        .toDouble();
    final belowY = (anchor?.bottom ?? 38.0) + _gap;
    final roomBelow = size.height - belowY - _inset;
    final aboveSpace = (anchor?.top ?? 38.0) - _gap - _inset;
    final openAbove = roomBelow < 180 && aboveSpace > roomBelow;
    final y = openAbove ? _inset : belowY;
    final availHeight = math.min(
      maxHeight,
      math.max(120.0, openAbove ? aboveSpace : roomBelow),
    );

    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: EdgeInsets.only(left: x, top: y),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: wide, maxHeight: availHeight),
          child: TuiRaised(
            key: cardKey,
            radius: TermulInputs.radius,
            child: SizedBox(width: wide, child: child),
          ),
        ),
      ),
    );
  }
}

sealed class _VisibleRow<T> {
  const _VisibleRow();
  bool get interactive => false;
}

class _HeaderRow<T> extends _VisibleRow<T> {
  const _HeaderRow(this.header);
  final TuiPickerHeader<T> header;
}

class _DividerRow<T> extends _VisibleRow<T> {
  const _DividerRow();
}

class _FoldRow<T> extends _VisibleRow<T> {
  const _FoldRow(this.fold, {required this.open});
  final TuiPickerFold<T> fold;
  final bool open;

  @override
  bool get interactive => true;
}

class _ItemRow<T> extends _VisibleRow<T> {
  const _ItemRow(this.item, {required this.indent});
  final TuiPickerItem<T> item;
  final int indent;

  @override
  bool get interactive => item.enabled;
}

/// Searchable, foldable, lazy-rendered picker menu body.
class TuiPickerMenu<T> extends StatefulWidget {
  const TuiPickerMenu({
    super.key,
    required this.entries,
    this.footer = const [],
    this.searchHint = 'Search…',
    this.title,
    this.phone = false,
    required this.onSelect,
    required this.onClose,
    this.emptyLabel = 'No matches',
  });

  final List<TuiPickerEntry<T>> entries;
  final List<TuiPickerItem<T>> footer;
  final String searchHint;
  final String? title;
  final bool phone;
  final ValueChanged<T> onSelect;
  final VoidCallback onClose;
  final String emptyLabel;

  @override
  State<TuiPickerMenu<T>> createState() => _TuiPickerMenuState<T>();
}

class _TuiPickerMenuState<T> extends State<TuiPickerMenu<T>> {
  final _query = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();

  final Set<String> _openFolds = {};
  final Set<String> _closedWhileSearching = {};

  List<_VisibleRow<T>> _rows = const [];
  List<String> _words = const [];
  int _highlighted = -1;

  double get _rowHeight =>
      widget.phone ? TermulInputs.phoneHeight : TermulInputs.rowHeight;

  @override
  void initState() {
    super.initState();
    _initFolds(widget.entries);
    _rebuildRows(resetHighlight: true);
  }

  @override
  void didUpdateWidget(TuiPickerMenu<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entries != widget.entries) {
      _rebuildRows(resetHighlight: false);
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _initFolds(List<TuiPickerEntry<T>> entries) {
    for (final entry in entries) {
      switch (entry) {
        case TuiPickerFold<T>(:final id, :final initialOpen):
          if (initialOpen) _openFolds.add(id);
        case TuiPickerItem<T>(:final subGroup?):
          if (subGroup.initialOpen) _openFolds.add(subGroup.id);
        default:
          break;
      }
    }
  }

  bool _matches(TuiPickerItem<T> item, List<String> words) {
    if (words.isEmpty) return true;
    final buf = StringBuffer(item.label.toLowerCase());
    if (item.detail case final detail?) {
      buf
        ..write(' ')
        ..write(detail.toLowerCase());
    }
    if (item.searchText case final extra?) {
      buf
        ..write(' ')
        ..write(extra.toLowerCase());
    }
    final haystack = buf.toString();
    return words.every(haystack.contains);
  }

  bool _isFoldOpen(TuiPickerFold<T> fold, {required bool searching}) {
    if (searching && fold.openOnSearch) {
      return !_closedWhileSearching.contains(fold.id);
    }
    return _openFolds.contains(fold.id);
  }

  void _rebuildRows({required bool resetHighlight}) {
    final words = [
      for (final word in _query.text.trim().toLowerCase().split(RegExp(r'\s+')))
        if (word.isNotEmpty) word,
    ];
    _words = words;
    final searching = words.isNotEmpty;
    final out = <_VisibleRow<T>>[];
    TuiPickerHeader<T>? pendingHeader;

    void flushHeader() {
      if (pendingHeader != null) {
        out.add(_HeaderRow<T>(pendingHeader!));
        pendingHeader = null;
      }
    }

    for (final entry in widget.entries) {
      switch (entry) {
        case TuiPickerHeader<T>():
          pendingHeader = entry;
        case TuiPickerDivider<T>():
          if (out.isNotEmpty && out.last is! _DividerRow<T>) {
            out.add(const _DividerRow());
          }
        case TuiPickerFold<T>():
          final matched = searching
              ? [
                  for (final child in entry.children)
                    if (_matches(child, words)) child,
                ]
              : entry.children;
          if (searching && matched.isEmpty) continue;
          flushHeader();
          final open = _isFoldOpen(entry, searching: searching);
          out.add(_FoldRow<T>(entry, open: open));
          if (open) {
            for (final child in matched) {
              out.add(_ItemRow<T>(child, indent: entry.indent + 1));
            }
          }
        case TuiPickerItem<T>():
          final fold = entry.subGroup;
          if (fold == null) {
            if (!searching || _matches(entry, words)) {
              flushHeader();
              out.add(_ItemRow<T>(entry, indent: entry.indent));
            }
          } else {
            final itemMatches = !searching || _matches(entry, words);
            final matchedChildren = searching
                ? [
                    for (final child in fold.children)
                      if (_matches(child, words)) child,
                  ]
                : fold.children;
            if (searching && !itemMatches && matchedChildren.isEmpty) continue;
            flushHeader();
            out.add(_ItemRow<T>(entry, indent: entry.indent));
            if (fold.children.isNotEmpty) {
              if (searching && matchedChildren.isEmpty) {
                // Repo itself matched; show its fold closed unless opened.
                final open = _openFolds.contains(fold.id);
                out.add(_FoldRow<T>(fold, open: open));
                if (open) {
                  for (final child in fold.children) {
                    out.add(_ItemRow<T>(child, indent: fold.indent + 1));
                  }
                }
              } else {
                final open = _isFoldOpen(fold, searching: searching);
                out.add(_FoldRow<T>(fold, open: open));
                if (open) {
                  for (final child in matchedChildren) {
                    out.add(_ItemRow<T>(child, indent: fold.indent + 1));
                  }
                }
              }
            }
          }
      }
    }

    // Trim trailing divider if nothing followed it.
    while (out.isNotEmpty && out.last is _DividerRow<T>) {
      out.removeLast();
    }

    _rows = out;
    if (resetHighlight) {
      _highlighted = _initialHighlight();
    } else if (_highlighted >= _totalCount || !_isInteractive(_highlighted)) {
      _highlighted = _firstInteractive();
    }
  }

  int get _totalCount => _rows.length + widget.footer.length;

  bool _isInteractive(int index) {
    if (index < 0 || index >= _totalCount) return false;
    if (index < _rows.length) return _rows[index].interactive;
    return widget.footer[index - _rows.length].enabled;
  }

  int _initialHighlight() {
    // Prefer the checked item when not searching, else the first interactive.
    if (_words.isEmpty) {
      for (var i = 0; i < _rows.length; i++) {
        final row = _rows[i];
        if (row is _ItemRow<T> && row.item.checked && row.interactive) {
          return i;
        }
      }
    }
    return _firstInteractive();
  }

  int _firstInteractive() {
    for (var i = 0; i < _totalCount; i++) {
      if (_isInteractive(i)) return i;
    }
    return -1;
  }

  void _move(int delta) {
    final total = _totalCount;
    if (total == 0) return;
    var next = _highlighted;
    for (var step = 0; step < total; step++) {
      next = (next + delta) % total;
      if (next < 0) next += total;
      if (_isInteractive(next)) {
        setState(() => _highlighted = next);
        _scrollToRow(next);
        return;
      }
    }
  }

  void _scrollToRow(int index) {
    if (index < 0 || index >= _rows.length || !_scroll.hasClients) return;
    final position = _scroll.position;
    final top = index * _rowHeight;
    final bottom = top + _rowHeight;
    final viewTop = position.pixels;
    final viewBottom = viewTop + position.viewportDimension;
    if (top < viewTop) {
      _scroll.jumpTo(top.clamp(0.0, position.maxScrollExtent));
    } else if (bottom > viewBottom) {
      _scroll.jumpTo(
        (bottom - position.viewportDimension).clamp(
          0.0,
          position.maxScrollExtent,
        ),
      );
    }
  }

  void _toggleFold(TuiPickerFold<T> fold) {
    final searching = _words.isNotEmpty;
    setState(() {
      if (searching && fold.openOnSearch) {
        if (!_closedWhileSearching.remove(fold.id)) {
          _closedWhileSearching.add(fold.id);
        }
      } else {
        if (!_openFolds.remove(fold.id)) {
          _openFolds.add(fold.id);
        }
      }
      _rebuildRows(resetHighlight: false);
    });
  }

  void _setFold(TuiPickerFold<T> fold, {required bool open}) {
    final searching = _words.isNotEmpty;
    final currentlyOpen = _isFoldOpen(fold, searching: searching);
    if (currentlyOpen == open) return;
    _toggleFold(fold);
  }

  void _activate(int index) {
    if (index < 0 || index >= _totalCount) return;
    if (index < _rows.length) {
      switch (_rows[index]) {
        case _FoldRow<T>(:final fold):
          _toggleFold(fold);
        case _ItemRow<T>(:final item) when item.enabled:
          if (item.logName != null) logTap(context, item.logName, 'row');
          widget.onSelect(item.value);
        default:
          break;
      }
    } else {
      final item = widget.footer[index - _rows.length];
      if (!item.enabled) return;
      if (item.logName != null) logTap(context, item.logName, 'row');
      widget.onSelect(item.value);
    }
  }

  void _onSearchChanged(String _) {
    setState(() {
      if (_query.text.trim().isEmpty) {
        _closedWhileSearching.clear();
      }
      _rebuildRows(resetHighlight: true);
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final typed = _query.text.isNotEmpty;
    final highlightedFold =
        _highlighted >= 0 &&
            _highlighted < _rows.length &&
            _rows[_highlighted] is _FoldRow<T>
        ? (_rows[_highlighted] as _FoldRow<T>).fold
        : null;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
        if (!typed && highlightedFold != null) ...{
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _setFold(highlightedFold, open: true),
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _setFold(highlightedFold, open: false),
        },
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.title case final title?)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                TuiMenuRow.inset,
                6,
                TuiMenuRow.inset,
                2,
              ),
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TermulInputs.row(p)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(TermulInputs.rowInset * 2),
            child: TuiSearchBox(
              controller: _query,
              focusNode: _focus,
              autofocus: true,
              autocorrect: false,
              touch: widget.phone,
              hint: widget.searchHint,
              onChanged: _onSearchChanged,
              // Keep focus in the search box so arrow keys keep navigating.
              onEditingComplete: () {},
              onSubmitted: (_) => _activate(_highlighted),
              onClear: () {
                _query.clear();
                _onSearchChanged('');
              },
            ),
          ),
          const TuiDivider(),
          Flexible(
            child: _rows.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: TuiMenuRow.inset,
                      vertical: 20,
                    ),
                    child: Text(
                      widget.emptyLabel,
                      textAlign: TextAlign.center,
                      style: TermulInputs.note(p, p.muted),
                    ),
                  )
                : SizedBox(
                    height: math.min(
                      widget.phone ? 380.0 : 300.0,
                      _rows.length * _rowHeight + 12.0,
                    ),
                    child: ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      itemCount: _rows.length,
                      itemExtent: _rowHeight,
                      itemBuilder: (context, index) =>
                          _buildRow(context, _rows[index], index),
                    ),
                  ),
          ),
          if (widget.footer.isNotEmpty) ...[
            const TuiDivider(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, item) in widget.footer.indexed)
                    _buildItemRow(
                      context,
                      item,
                      indent: 0,
                      index: _rows.length + i,
                    ),
                ],
              ),
            ),
          ],
          if (!widget.phone) ...[
            const TuiDivider(),
            const Padding(
              padding: EdgeInsets.symmetric(
                horizontal: TuiMenuRow.inset,
                vertical: 8,
              ),
              child: Wrap(
                spacing: 14,
                runSpacing: 4,
                children: [
                  TuiKeyHint(keys: '↑↓', label: 'to move'),
                  TuiKeyHint(keys: 'Enter', label: 'to pick'),
                  TuiKeyHint(keys: 'Esc', label: 'to close'),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRow(BuildContext context, _VisibleRow<T> row, int index) {
    return switch (row) {
      _HeaderRow<T>(:final header) => TuiMenuCaption(
        header.label,
        caps: header.caps,
      ),
      _DividerRow<T>() => const Center(child: TuiMenuRule()),
      _FoldRow<T>(:final fold, :final open) => _buildFoldRow(
        context,
        fold,
        open: open,
        index: index,
      ),
      _ItemRow<T>(:final item, :final indent) => _buildItemRow(
        context,
        item,
        indent: indent,
        index: index,
      ),
    };
  }

  Widget _buildFoldRow(
    BuildContext context,
    TuiPickerFold<T> fold, {
    required bool open,
    required int index,
  }) {
    final p = TermulThemeData.of(context).palette;
    final lit = index == _highlighted;
    final leftPad = TuiMenuRow.inset + fold.indent * 16.0;
    return Semantics(
      container: true,
      button: true,
      expanded: open,
      selected: lit,
      label: fold.label,
      onTap: () => _toggleFold(fold),
      excludeSemantics: true,
      child: TuiPointerPick(
        onPoint: () {
          if (_highlighted != index) setState(() => _highlighted = index);
        },
        child: InkWell(
          canRequestFocus: false,
          onTap: () => _toggleFold(fold),
          child: TuiRowLight(
            selected: lit,
            hover: false,
            child: SizedBox(
              height: _rowHeight,
              child: Padding(
                padding: EdgeInsets.only(
                  left: leftPad,
                  right: TuiMenuRow.inset,
                ),
                child: Row(
                  children: [
                    Icon(
                      open
                          ? Icons.keyboard_arrow_down
                          : Icons.keyboard_arrow_right,
                      size: 16,
                      color: lit ? p.accent : p.muted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        fold.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TermulInputs.note(
                          p,
                          lit ? p.text : p.muted,
                        ).copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildItemRow(
    BuildContext context,
    TuiPickerItem<T> item, {
    required int indent,
    required int index,
  }) {
    final p = TermulThemeData.of(context).palette;
    final lit = index == _highlighted;
    final leftPad = TuiMenuRow.inset + indent * 16.0;
    final ink = TermulInputs.row(p, item.enabled ? p.text : p.dim);
    final highlight = ink.copyWith(
      color: p.accent,
      fontWeight: FontWeight.w700,
    );

    final Widget labelWidget = item.middleEllipsis
        ? TuiMiddleEllipsisText(
            item.label,
            style: ink,
            emphasize: _words,
            highlightStyle: highlight,
          )
        : _words.isEmpty
        ? Text(
            item.label,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: ink,
          )
        : Text.rich(
            tuiMarked(item.label, _words, highlight),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: ink,
          );

    Widget content = TuiRowLight(
      selected: lit,
      hover: false,
      enabled: item.enabled,
      child: SizedBox(
        height: _rowHeight,
        child: Padding(
          padding: EdgeInsets.only(left: leftPad, right: TuiMenuRow.inset),
          child: Row(
            children: [
              if (item.leading case final leading?) ...[
                SizedBox.square(
                  dimension: 16,
                  child: Center(
                    child: IconTheme.merge(
                      data: IconThemeData(
                        size: 16,
                        color: lit ? p.accent : p.muted,
                      ),
                      child: leading,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Row(
                  children: [
                    Flexible(child: labelWidget),
                    if (item.detail case final detail?
                        when detail.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 120),
                        child: Text(
                          detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TermulInputs.note(p, p.dim),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (item.checked) ...[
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

    if (item.tooltip case final tip?) {
      content = TuiTooltip(
        message: tip,
        excludeFromSemantics: true,
        child: content,
      );
    }

    if (item.enabled) {
      content = TuiPointerPick(
        onPoint: () {
          if (_highlighted != index) setState(() => _highlighted = index);
        },
        child: content,
      );
    }

    final tap = item.enabled ? () => _activate(index) : null;
    return Semantics(
      container: true,
      button: true,
      enabled: item.enabled,
      selected: lit,
      checked: item.checked,
      label: [
        item.label,
        if (item.detail case final d? when d.isNotEmpty) d,
      ].join(', '),
      onTap: tap,
      excludeSemantics: true,
      child: InkWell(canRequestFocus: false, onTap: tap, child: content),
    );
  }
}
