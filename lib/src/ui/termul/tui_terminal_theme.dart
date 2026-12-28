// Jeansh's own, in termul's style: a terminal theme to pick, and one at work.

import 'package:flutter/material.dart';
import 'package:xterm2/xterm.dart' show TerminalTheme;

import 'termul_theme.dart';
import 'tui_text.dart';

/// The terminal themes as cards, a few to a row, the picked one ringed and
/// ticked.
class TuiTerminalThemes<T> extends StatelessWidget {
  const TuiTerminalThemes({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final List<(T, String, TerminalTheme)> options;
  final T value;
  final ValueChanged<T> onChanged;

  static const _gap = 8.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final across = (box.maxWidth / 140).floor().clamp(2, 3);
      final width = (box.maxWidth - _gap * (across - 1)) / across;
      return Wrap(
        spacing: _gap,
        runSpacing: _gap,
        children: [
          for (final (option, name, colors) in options)
            SizedBox(
              width: width.floorToDouble(),
              child: _ThemeCard(
                name: name,
                colors: colors,
                selected: option == value,
                onTap: () => onChanged(option),
              ),
            ),
        ],
      );
    },
  );
}

class _ThemeCard extends StatelessWidget {
  const _ThemeCard({
    required this.name,
    required this.colors,
    required this.selected,
    required this.onTap,
  });

  final String name;
  final TerminalTheme colors;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final radius = BorderRadius.circular(10);
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: name,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Container(
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: radius,
            border: Border.all(
              width: 1.5,
              color: selected ? p.accent : p.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: colors.background,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  children: [
                    Text(
                      'Aa',
                      style: TextStyle(
                        color: colors.foreground,
                        fontFamily: TermulFonts.mono,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(width: 4),
                    for (final dot in [
                      colors.red,
                      colors.green,
                      colors.yellow,
                      colors.blue,
                      colors.magenta,
                    ])
                      // Shrinks before it overflows a narrow card.
                      Expanded(
                        child: Center(
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: dot,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  Expanded(child: TuiText(name, size: 11)),
                  SizedBox(
                    height: 16,
                    child: selected
                        ? Icon(Icons.check_circle, size: 16, color: p.accent)
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A few lines of a shell in [colors], as the terminal would draw them: the
/// page, the text colours, a selected line and the cursor.
class TuiTerminalPreview extends StatelessWidget {
  const TuiTerminalPreview(this.colors, {super.key});

  final TerminalTheme colors;

  @override
  Widget build(BuildContext context) {
    TextSpan token(String text, Color color, [Color? ground]) => TextSpan(
      text: text,
      style: TextStyle(color: color, backgroundColor: ground),
    );

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text.rich(
        TextSpan(
          style: TextStyle(
            color: colors.foreground,
            fontFamily: TermulFonts.mono,
            fontSize: 12,
            height: 1.45,
          ),
          children: [
            token('~/src ', colors.cyan),
            token('main ', colors.magenta),
            token('❯ ', colors.green),
            const TextSpan(text: 'git status -s\n'),
            token(' M ', colors.yellow, colors.selection),
            token('lib/main.dart\n', colors.foreground, colors.selection),
            token('ok ', colors.green),
            const TextSpan(text: 'all tests '),
            token('1.8s\n', colors.brightBlack),
            token('lib ', colors.blue),
            token('.env\n', colors.red),
            token('❯ ', colors.green),
            token('█', colors.cursor),
          ],
        ),
        softWrap: false,
        overflow: TextOverflow.clip,
      ),
    );
  }
}
