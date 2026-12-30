import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../telemetry/tap_log.dart';
import '../termul/termul_theme.dart';
import 'sidebar_row.dart';

/// Somewhere the palette can go, or something it can do.
typedef PaletteEntry = ({
  String label,
  String detail,
  IconData icon,
  VoidCallback run,
});

/// Entries of one kind, under their caption.
typedef PaletteGroup = ({String title, Iterable<PaletteEntry> entries});

/// Marks the palette's panel, for tests.
const paletteKey = ValueKey('palette');

/// The ⌘K palette: type to narrow, arrows to move, Enter or a tap to go.
///
/// [groups] is asked again on every keystroke and whenever [changes] fires, so
/// what is still being read shows up as it arrives, and is told whether
/// anything is typed. [onType] is told the first
/// time something is typed.
Future<void> showPalette(
  BuildContext context, {
  required List<PaletteGroup> Function(bool typed) groups,
  Listenable? changes,
  VoidCallback? onType,
}) async {
  final picked = await showDialog<PaletteEntry>(
    context: context,
    barrierColor: Colors.black26,
    builder: (_) => _Palette(groups: groups, changes: changes, onType: onType),
  );
  picked?.run();
}

class _Palette extends StatefulWidget {
  const _Palette({required this.groups, this.changes, this.onType});

  final List<PaletteGroup> Function(bool typed) groups;
  final Listenable? changes;
  final VoidCallback? onType;

  /// How many of a kind show before anything is typed, and after.
  static const fresh = 5;
  static const narrowed = 20;

  @override
  State<_Palette> createState() => _PaletteState();
}

class _PaletteState extends State<_Palette> {
  final _query = TextEditingController();
  final _atRow = GlobalKey();
  int _at = 0;
  bool _typed = false;

  @override
  void initState() {
    super.initState();
    widget.changes?.addListener(_redraw);
  }

  @override
  void dispose() {
    widget.changes?.removeListener(_redraw);
    _query.dispose();
    super.dispose();
  }

  void _redraw() => setState(() {});

  List<String> get _words => [
    for (final word in _query.text.toLowerCase().split(' '))
      if (word.isNotEmpty) word,
  ];

  /// The groups with something to show, narrowed by every word typed.
  List<({String title, List<PaletteEntry> entries})> _found() {
    final words = _words;
    final most = words.isEmpty ? _Palette.fresh : _Palette.narrowed;
    return [
      for (final group in widget.groups(words.isNotEmpty))
        if (group.entries
                .where(
                  (e) => words.every(
                    '${e.label} ${e.detail}'.toLowerCase().contains,
                  ),
                )
                .take(most)
                .toList()
            case final entries when entries.isNotEmpty)
          (title: group.title, entries: entries),
    ];
  }

  void _move(int by) {
    final count = _found().fold(0, (n, group) => n + group.entries.length);
    if (count == 0) return;
    setState(() => _at = (_at + by) % count);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _atRow.currentContext;
      if (row != null) {
        unawaited(Scrollable.ensureVisible(row, alignment: 0.5));
      }
    });
  }

  void _go(PaletteEntry entry) => Navigator.of(context).pop(entry);

  void _onChanged(String text) {
    if (!_typed && text.isNotEmpty) {
      _typed = true;
      widget.onType?.call();
    }
    setState(() => _at = 0);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final found = _found();
    final all = [for (final group in found) ...group.entries];
    final words = _words;
    var index = 0;
    final caption = text.bodySmall!.copyWith(
      color: p.muted,
      fontSize: 11,
      fontWeight: FontWeight.w700,
    );
    return Dialog(
      key: paletteKey,
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.fromLTRB(16, 72, 16, 24),
      backgroundColor: p.panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: p.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 660),
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
            const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
                child: Row(
                  children: [
                    Icon(Icons.search, size: 18, color: p.accent),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _query,
                        autofocus: true,
                        autocorrect: false,
                        cursorColor: p.accent,
                        style: text.bodyMedium!.copyWith(
                          color: p.text,
                          fontSize: 15,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          hintText:
                              'Jump to an agent, file, project, host or '
                              'command',
                          hintStyle: TextStyle(color: p.dim, fontSize: 15),
                        ),
                        textInputAction: TextInputAction.done,
                        onChanged: _onChanged,
                        onSubmitted: (_) {
                          if (all.isNotEmpty) _go(all[_at % all.length]);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      container: true,
                      button: true,
                      label: 'Close',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(5),
                        onTap: () {
                          logTap(context, 'Close palette', 'button');
                          Navigator.of(context).pop();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: p.surface,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: ExcludeSemantics(
                            child: Text('esc', style: caption),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: p.border),
              Flexible(
                child: all.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          "No results for '${_query.text}'",
                          style: text.bodySmall!.copyWith(color: p.dim),
                        ),
                      )
                    : SingleChildScrollView(
                        padding: const EdgeInsets.all(8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final group in found) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                                child: Text(
                                  group.title.toUpperCase(),
                                  style: caption,
                                ),
                              ),
                              for (final entry in group.entries)
                                _row(entry, index++, all.length, words),
                            ],
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(PaletteEntry entry, int i, int count, List<String> words) {
    final p = TermulThemeData.of(context).palette;
    final on = i == _at % count;
    final row = SidebarRow(
      label: entry.label,
      emphasize: words,
      icon: entry.icon,
      selected: on,
      onPoint: () {
        if (!on) setState(() => _at = i);
      },
      logName: 'Palette entry',
      onTap: () => _go(entry),
      trailing: entry.detail.isEmpty
          ? null
          : ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: Text(
                entry.detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall!
                    .copyWith(color: p.dim),
              ),
            ),
    );
    return on ? KeyedSubtree(key: _atRow, child: row) : row;
  }
}
