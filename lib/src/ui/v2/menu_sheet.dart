import 'package:flutter/material.dart';

import '../../telemetry/tap_log.dart';
import '../tui.dart';

/// The phone's menu: the desktop menu's own [entries], in a sheet, headed by
/// [title] where they are all about one thing. Answers with the value of the
/// row tapped.
Future<T?> showMenuSheet<T>(
  BuildContext context,
  List<TuiMenuEntry<T>> entries, {
  String? title,
}) {
  final app = Navigator.of(context, rootNavigator: true).context;
  final p = TermulThemeData.of(context).palette;
  // A divider starts where the rows' words do: past the icons, if any.
  final icons = entries.any((e) => e is TuiMenuItem<T> && e.leading != null);
  return showTuiSheet<T>(
    app,
    builder: (sheet) => Flexible(
      // A long menu on a short screen scrolls.
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 8),
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: TermulFonts.ui,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: p.text,
                  ),
                ),
              ),
            ),
          for (final entry in entries)
            switch (entry) {
              TuiMenuHeader(:final label, :final caps) => Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
                child: Text(
                  caps ? label.toUpperCase() : label,
                  style: Theme.of(sheet).textTheme.labelSmall!
                      .copyWith(color: p.muted),
                ),
              ),
              TuiMenuText(:final text, :final mono) => Padding(
                // The paragraph's own 14, out to where a row's words start.
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: TuiMenuParagraph(text, mono: mono),
              ),
              TuiMenuItem(
                :final value,
                :final label,
                :final leading,
                :final checked,
                :final enabled,
                :final logName,
                :final shortcut,
                :final destructive,
                :final line,
              ) =>
                TuiSheetOption(
                  label: label,
                  meta: line,
                  leading: leading,
                  selected: checked ?? false,
                  mark: shortcut ?? '✓',
                  destructive: destructive,
                  enabled: enabled,
                  inset: 12,
                  onTap: () {
                    logTap(context, logName, 'sheet item');
                    Navigator.of(sheet).pop(value);
                  },
                ),
              // The divider, the one other entry these sheets hold.
              _ => Divider(
                height: 9,
                indent: icons ? 54 : 20,
                endIndent: 20,
                color: p.border,
              ),
            },
        ],
      ),
    ),
  );
}
