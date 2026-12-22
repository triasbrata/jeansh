import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../termul/tui_dialog.dart';
import '../termul/tui_field.dart';
import 'sidebar_row.dart';

/// Somewhere the palette can go, or something it can do.
typedef PaletteEntry = ({
  String label,
  String detail,
  IconData icon,
  VoidCallback run,
});

/// The ⌘P palette: type to narrow, arrows to move, Enter or a tap to go.
Future<void> showPalette(
  BuildContext context,
  List<PaletteEntry> entries,
) async {
  final picked = await showDialog<PaletteEntry>(
    context: context,
    builder: (_) => _Palette(entries: entries),
  );
  picked?.run();
}

class _Palette extends StatefulWidget {
  const _Palette({required this.entries});

  final List<PaletteEntry> entries;

  @override
  State<_Palette> createState() => _PaletteState();
}

class _PaletteState extends State<_Palette> {
  final _query = TextEditingController();
  int _at = 0;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<PaletteEntry> get _found {
    final words = _query.text.toLowerCase().split(' ');
    return [
      for (final entry in widget.entries)
        if (words.every(
          '${entry.label} ${entry.detail}'.toLowerCase().contains,
        ))
          entry,
    ];
  }

  void _move(int by) {
    final count = _found.length;
    if (count > 0) setState(() => _at = (_at + by) % count);
  }

  void _go(PaletteEntry entry) => Navigator.of(context).pop(entry);

  @override
  Widget build(BuildContext context) {
    final found = _found;
    return TuiDialog(
      title: 'Go to',
      maxWidth: 480,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TuiField(
              label: 'Search',
              hint: 'Tabs, hosts and commands',
              controller: _query,
              autofocus: true,
              autocorrect: false,
              onChanged: (_) => setState(() => _at = 0),
              onSubmitted: (_) {
                if (found.isNotEmpty) _go(found[_at]);
              },
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (i, entry) in found.indexed)
                    SidebarRow(
                      label: entry.label,
                      detail: entry.detail,
                      icon: entry.icon,
                      selected: i == _at,
                      logName: 'Palette entry',
                      onTap: () => _go(entry),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
