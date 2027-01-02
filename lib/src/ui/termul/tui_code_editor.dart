// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_code_editor.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// A control's Semantics is its own node (container: true), so its word is
// not merged into whatever is around it: a screen reader, an e2e flow and a
// finder can each reach it by that word.
//
// showTuiGoToLineDialog no longer disposes its field's controller as soon
// as showDialog's future completes: that is while the dialog is still
// animating out, and its TextField, rebuilt for the animation, threw "A
// TextEditingController was used after being disposed". The controller
// holds nothing but its text and goes with the garbage.
//
// TuiFindBar is drawn as Wren's Components page draws its find bar: a boxed
// field with the search icon and the match count in it, and icon buttons,
// red round a search that found nothing. It can float as a card ([floating]).
//
// TuiCodeEditor's header is in the UI font, its Source and Rich text switch
// is a widget of its own, and [framed] leaves the border off inside a card.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'termul_theme.dart';
import 'tui_button.dart';
import 'tui_dialog.dart';
import 'tui_menu.dart';
import 'tui_select.dart';
import 'tui_text.dart';
import 'tui_tooltip.dart';

/// Source, or Markdown edited as it reads and an SVG as its picture.
enum TuiCodeViewMode { source, richText }

/// One display line in [TuiCodeEditor] source mode.
///
/// Host supplies [spans] for syntax colouring; otherwise [text] is plain mono.
class TuiCodeLine {
  const TuiCodeLine({required this.number, required this.text, this.spans});

  final int number;
  final String text;

  /// Optional pre-coloured content; when set, [text] is still used for search
  /// / a11y fallbacks.
  final InlineSpan? spans;
}

/// Find / replace chrome — search state is host-owned.
class TuiFindBar extends StatelessWidget {
  const TuiFindBar({
    super.key,
    required this.findController,
    this.replaceController,
    this.findFocusNode,
    this.replaceFocusNode,
    this.replaceMode = false,
    this.matchLabel = '',
    this.onPrevious,
    this.onNext,
    this.onToggleReplace,
    this.onClose,
    this.onReplace,
    this.onReplaceAll,
    this.onFindChanged,
    this.onFindSubmitted,
    this.readOnly = false,
    this.noMatch = false,
    this.floating = false,
  });

  final TextEditingController findController;
  final TextEditingController? replaceController;
  final FocusNode? findFocusNode;
  final FocusNode? replaceFocusNode;
  final bool replaceMode;
  final String matchLabel;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback? onToggleReplace;
  final VoidCallback? onClose;
  final VoidCallback? onReplace;
  final VoidCallback? onReplaceAll;
  final ValueChanged<String>? onFindChanged;
  final ValueChanged<String>? onFindSubmitted;
  final bool readOnly;

  /// The search found nothing: the field says so in red.
  final bool noMatch;

  /// A card over the text, bordered all round, rather than a row across it.
  final bool floating;

  /// One row, and the border of a floating card.
  static const rowHeight = 44.0;
  static const border = 1.0;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final mono = Theme.of(context).textTheme.bodyMedium!
        .copyWith(fontFamily: TermulFonts.mono, fontSize: 13);

    Widget field({
      required TextEditingController controller,
      FocusNode? focus,
      required String hint,
      IconData? icon,
      String count = '',
      bool wrong = false,
      ValueChanged<String>? onChanged,
      ValueChanged<String>? onSubmitted,
    }) => Focus(
      // Not a stop of its own: it only says whether the field has the keys.
      canRequestFocus: false,
      skipTraversal: true,
      child: Builder(
        builder: (context) => Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: p.bg,
            borderRadius: _radius,
            border: Border.all(
              color: wrong
                  ? p.red
                  : Focus.of(context).hasFocus
                  ? p.accent
                  : p.border,
            ),
          ),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: p.dim),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: TextField(
                  controller: controller,
                  focusNode: focus,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: onChanged,
                  onSubmitted: onSubmitted,
                  style: mono,
                  cursorColor: p.accent,
                  contextMenuBuilder: tuiTextContextMenu,
                  decoration: InputDecoration(
                    hintText: hint,
                    hintStyle: mono.copyWith(color: p.dim),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ),
              if (count.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: TuiText(
                    count,
                    tone: wrong ? TuiTextTone.red : TuiTextTone.dim,
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    Widget iconBtn({
      required String label,
      required IconData icon,
      VoidCallback? onPressed,
      bool selected = false,
    }) {
      final enabled = onPressed != null;
      return TuiTooltip(
        message: label,
        excludeFromSemantics: true,
        child: Semantics(
          container: true,
          button: true,
          enabled: enabled,
          label: label,
          child: InkWell(
            onTap: onPressed,
            child: Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              color: selected ? p.selection : Colors.transparent,
              child: Icon(
                icon,
                size: 16,
                color: enabled ? (selected ? p.accent : p.muted) : p.dim,
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: floating ? p.panel : p.surface,
      elevation: floating ? 6 : 0,
      shape: floating
          ? RoundedRectangleBorder(
              borderRadius: _radius,
              side: BorderSide(color: p.border, width: border),
            )
          : Border(
              bottom: BorderSide(color: p.border, width: border),
            ),
      child: Padding(
        padding: floating
            ? const EdgeInsets.all(border)
            : const EdgeInsets.only(bottom: border),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: rowHeight,
              child: Row(
                children: [
                  const SizedBox(width: 8),
                  Expanded(
                    child: field(
                      controller: findController,
                      focus: findFocusNode,
                      hint: 'Find',
                      icon: Icons.search,
                      count: matchLabel,
                      wrong: noMatch,
                      onChanged: onFindChanged,
                      onSubmitted: onFindSubmitted,
                    ),
                  ),
                  const SizedBox(width: 6),
                  iconBtn(
                    label: 'Previous match',
                    icon: Icons.arrow_upward,
                    onPressed: onPrevious,
                  ),
                  iconBtn(
                    label: 'Next match',
                    icon: Icons.arrow_downward,
                    onPressed: onNext,
                  ),
                  if (!readOnly)
                    iconBtn(
                      label: 'Replace',
                      icon: Icons.find_replace,
                      selected: replaceMode,
                      onPressed: onToggleReplace,
                    ),
                  iconBtn(
                    label: 'Close find',
                    icon: Icons.close,
                    onPressed: onClose,
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            if (replaceMode && !readOnly && replaceController != null)
              SizedBox(
                height: rowHeight,
                child: Row(
                  children: [
                    const SizedBox(width: 8),
                    Expanded(
                      child: field(
                        controller: replaceController!,
                        focus: replaceFocusNode,
                        hint: 'Replace with',
                      ),
                    ),
                    TextButton(
                      onPressed: onReplace,
                      child: Text(
                        'Replace',
                        style: mono.copyWith(color: p.accent, fontSize: 12),
                      ),
                    ),
                    TextButton(
                      onPressed: onReplaceAll,
                      child: Text(
                        'All',
                        style: mono.copyWith(color: p.accent, fontSize: 12),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  static const _radius = BorderRadius.all(Radius.circular(8));
}

/// Source or Rich text for a Markdown file, or Source or [richLabel] for
/// another with two views; null [onChanged] disables it.
class TuiCodeModeToggle extends StatelessWidget {
  const TuiCodeModeToggle({
    super.key,
    required this.mode,
    required this.onChanged,
    this.richLabel = 'Rich text',
  });

  final String richLabel;
  final TuiCodeViewMode mode;
  final ValueChanged<TuiCodeViewMode>? onChanged;

  @override
  Widget build(BuildContext context) => TuiSelect<TuiCodeViewMode>(
    value: mode,
    onChanged: onChanged,
    options: [
      (TuiCodeViewMode.source, 'Source'),
      (TuiCodeViewMode.richText, richLabel),
    ],
  );
}

/// Prompts for a 1-based line number. Returns `null` if cancelled.
Future<int?> showTuiGoToLineDialog(
  BuildContext context, {
  int? current,
  int? max,
}) async {
  final controller = TextEditingController(
    text: current == null ? '' : '$current',
  );
  final result = await showDialog<int>(
    context: context,
    builder: (ctx) {
      return TuiDialog(
        title: 'Go to line',
        message: max == null ? null : '1 – $max',
        actions: [
          TuiButton(
            label: 'Cancel',
            variant: TuiButtonVariant.secondary,
            onPressed: () => Navigator.pop(ctx),
          ),
          TuiButton(
            label: 'Go',
            onPressed: () {
              final n = int.tryParse(controller.text);
              if (n != null) Navigator.pop(ctx, n);
            },
          ),
        ],
        child: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: Theme.of(ctx).textTheme.bodyMedium!
              .copyWith(fontFamily: TermulFonts.mono),
          cursorColor: TermulThemeData.of(ctx).palette.accent,
          contextMenuBuilder: tuiTextContextMenu,
          decoration: InputDecoration(
            hintText: 'line number',
            isDense: true,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.zero,
              borderSide: BorderSide(
                color: TermulThemeData.of(ctx).palette.border,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.zero,
              borderSide: BorderSide(
                color: TermulThemeData.of(ctx).palette.accent,
              ),
            ),
          ),
          onSubmitted: (v) {
            final n = int.tryParse(v);
            if (n != null) Navigator.pop(ctx, n);
          },
        ),
      );
    },
  );
  if (result == null) return null;
  if (max != null && result > max) return max;
  if (result < 1) return 1;
  return result;
}

/// File chrome: mode toggle, find bar, line-numbered source or preview slot.
///
/// Presentation only — inject a real editor via [sourceChild], or pass
/// [lines] for a read-only / gallery surface. Syntax colouring is host-owned
/// ([TuiCodeLine.spans]).
class TuiCodeEditor extends StatelessWidget {
  const TuiCodeEditor({
    super.key,
    this.path,
    this.subtitle,
    this.dirty = false,
    this.readOnly = false,
    this.loading = false,
    this.binary = false,
    this.errorMessage,
    this.mode = TuiCodeViewMode.source,
    this.richLabel = 'Rich text',
    this.onModeChanged,
    this.showModeToggle = false,
    this.lines,
    this.sourceChild,
    this.previewChild,
    this.findBar,
    this.banner,
    this.highlightLine,
    this.onLineTap,
    this.gutterWidth = 44,
    this.fontSize = 13,
    this.framed = true,
  });

  /// A border of its own round it all; off inside a card that has one.
  final bool framed;

  final String? path;

  /// Second title line — parent path, or omit when [dirty] paints “Unsaved…”.
  final String? subtitle;
  final bool dirty;
  final bool readOnly;
  final bool loading;
  final bool binary;
  final String? errorMessage;

  final TuiCodeViewMode mode;
  final String richLabel;
  final ValueChanged<TuiCodeViewMode>? onModeChanged;
  final bool showModeToggle;

  /// Read-only source rows when [sourceChild] is null.
  final List<TuiCodeLine>? lines;
  final Widget? sourceChild;
  final Widget? previewChild;
  final Widget? findBar;
  final Widget? banner;

  /// 1-based line to tint (e.g. after go-to-line).
  final int? highlightLine;
  final ValueChanged<int>? onLineTap;
  final double gutterWidth;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final sub = dirty ? 'Unsaved changes' : subtitle;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: p.panel,
        border: framed ? Border.all(color: p.border) : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (path != null || showModeToggle)
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              decoration: BoxDecoration(
                color: p.panel,
                border: Border(bottom: BorderSide(color: p.border)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (path != null)
                          Text(
                            path!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: TermulFonts.ui,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: p.text,
                            ),
                          ),
                        if (sub != null && sub.isNotEmpty)
                          Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: TermulFonts.ui,
                              fontSize: 12,
                              color: dirty ? p.yellow : p.dim,
                            ),
                          ),
                        if (readOnly && !dirty)
                          Text(
                            'read-only',
                            style: TextStyle(
                              fontFamily: TermulFonts.mono,
                              fontSize: 11,
                              color: p.dim,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (showModeToggle)
                    TuiCodeModeToggle(
                      mode: mode,
                      richLabel: richLabel,
                      onChanged: loading || binary || errorMessage != null
                          ? null
                          : onModeChanged,
                    ),
                ],
              ),
            ),
          ?banner,
          if (mode == TuiCodeViewMode.source) ?findBar,
          Expanded(child: _body(context)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    final p = TermulThemeData.of(context).palette;

    if (loading) {
      return Center(
        child: Text(
          'loading…',
          style: TextStyle(
            fontFamily: TermulFonts.mono,
            fontSize: 13,
            color: p.dim,
          ),
        ),
      );
    }

    if (binary) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'This looks like a binary file.\nDownload it instead of editing.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: TermulFonts.mono,
              fontSize: 13,
              height: 1.5,
              color: p.muted,
            ),
          ),
        ),
      );
    }

    if (errorMessage != null && errorMessage!.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            errorMessage!,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: TermulFonts.mono,
              fontSize: 13,
              color: p.red,
            ),
          ),
        ),
      );
    }

    if (mode == TuiCodeViewMode.richText) {
      return previewChild ??
          Center(
            child: Text(
              'No preview',
              style: TextStyle(fontFamily: TermulFonts.mono, color: p.dim),
            ),
          );
    }

    if (sourceChild != null) return sourceChild!;

    final rows = lines ?? const <TuiCodeLine>[];
    if (rows.isEmpty) {
      return Center(
        child: Text(
          '(empty)',
          style: TextStyle(fontFamily: TermulFonts.mono, color: p.dim),
        ),
      );
    }

    return ListView.builder(
      itemCount: rows.length,
      itemBuilder: (context, i) {
        final line = rows[i];
        final hi = highlightLine == line.number;
        return InkWell(
          onTap: onLineTap == null ? null : () => onLineTap!(line.number),
          child: ColoredBox(
            color: hi ? p.selection : Colors.transparent,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: gutterWidth,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8, top: 2),
                    child: Text(
                      '${line.number}',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontFamily: TermulFonts.mono,
                        fontSize: fontSize,
                        height: 1.45,
                        color: p.dim,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(
                      right: 12,
                      top: 2,
                      bottom: 2,
                    ),
                    child: line.spans != null
                        ? Text.rich(
                            line.spans!,
                            style: TextStyle(
                              fontFamily: TermulFonts.mono,
                              fontSize: fontSize,
                              height: 1.45,
                              color: p.text,
                            ),
                          )
                        : Text(
                            line.text,
                            style: TextStyle(
                              fontFamily: TermulFonts.mono,
                              fontSize: fontSize,
                              height: 1.45,
                              color: p.text,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// —— Markdown preview (structured blocks; host may parse or use helper) ——

sealed class TuiMarkdownBlock {
  const TuiMarkdownBlock();
}

class TuiMdHeading extends TuiMarkdownBlock {
  const TuiMdHeading(this.level, this.text);
  final int level;
  final String text;
}

class TuiMdParagraph extends TuiMarkdownBlock {
  const TuiMdParagraph(this.text);
  final String text;
}

class TuiMdCodeBlock extends TuiMarkdownBlock {
  const TuiMdCodeBlock({required this.code, this.language, this.onCopy});
  final String code;
  final String? language;
  final VoidCallback? onCopy;
}

class TuiMdImage extends TuiMarkdownBlock {
  const TuiMdImage({required this.alt, this.src, this.child});
  final String alt;
  final String? src;
  final Widget? child;
}

class TuiMdList extends TuiMarkdownBlock {
  const TuiMdList(this.items, {this.ordered = false});
  final List<String> items;
  final bool ordered;
}

class TuiMdQuote extends TuiMarkdownBlock {
  const TuiMdQuote(this.text);
  final String text;
}

class TuiMdRule extends TuiMarkdownBlock {
  const TuiMdRule();
}

/// Lightweight Markdown → blocks for demos / hosts without a parser package.
///
/// Supports headings, fenced code, images, lists, quotes, rules, paragraphs.
/// Not a full CommonMark implementation.
List<TuiMarkdownBlock> tuiMarkdownBlocksFrom(
  String source, {
  void Function(String code, String? language)? onCopyCode,
}) {
  final lines = source.replaceAll('\r\n', '\n').split('\n');
  final out = <TuiMarkdownBlock>[];
  var i = 0;

  while (i < lines.length) {
    final raw = lines[i];
    final line = raw.trimRight();

    if (line.trim().isEmpty) {
      i++;
      continue;
    }

    if (line.trim() == '---' || line.trim() == '***') {
      out.add(const TuiMdRule());
      i++;
      continue;
    }

    final fence = RegExp(r'^```(\w+)?\s*$').firstMatch(line);
    if (fence != null) {
      final lang = fence.group(1);
      final buf = StringBuffer();
      i++;
      while (i < lines.length && !lines[i].trimRight().startsWith('```')) {
        if (buf.isNotEmpty) buf.writeln();
        buf.write(lines[i]);
        i++;
      }
      if (i < lines.length) i++; // closing fence
      final code = buf.toString();
      out.add(
        TuiMdCodeBlock(
          code: code,
          language: lang,
          onCopy: onCopyCode == null ? null : () => onCopyCode(code, lang),
        ),
      );
      continue;
    }

    final heading = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(line);
    if (heading != null) {
      out.add(TuiMdHeading(heading.group(1)!.length, heading.group(2)!.trim()));
      i++;
      continue;
    }

    final img = RegExp(r'^!\[([^\]]*)\]\(([^)]+)\)\s*$')
        .firstMatch(line.trim());
    if (img != null) {
      out.add(TuiMdImage(alt: img.group(1)!, src: img.group(2)));
      i++;
      continue;
    }

    if (line.trimLeft().startsWith('>')) {
      final buf = StringBuffer(
        line.trimLeft().replaceFirst(RegExp(r'^>\s?'), ''),
      );
      i++;
      while (i < lines.length && lines[i].trimLeft().startsWith('>')) {
        buf.write(' ');
        buf.write(lines[i].trimLeft().replaceFirst(RegExp(r'^>\s?'), ''));
        i++;
      }
      out.add(TuiMdQuote(buf.toString()));
      continue;
    }

    if (RegExp(r'^\s*[-*+]\s+').hasMatch(line) ||
        RegExp(r'^\s*\d+\.\s+').hasMatch(line)) {
      final ordered = RegExp(r'^\s*\d+\.\s+').hasMatch(line);
      final items = <String>[];
      while (i < lines.length &&
          (RegExp(r'^\s*[-*+]\s+').hasMatch(lines[i]) ||
              RegExp(r'^\s*\d+\.\s+').hasMatch(lines[i]))) {
        items.add(
          lines[i].trimLeft().replaceFirst(RegExp(r'^([-*+]|\d+\.)\s+'), ''),
        );
        i++;
      }
      out.add(TuiMdList(items, ordered: ordered));
      continue;
    }

    final buf = StringBuffer(line);
    i++;
    while (i < lines.length &&
        lines[i].trim().isNotEmpty &&
        !lines[i].startsWith('#') &&
        !lines[i].trimRight().startsWith('```') &&
        !lines[i].trimLeft().startsWith('>') &&
        !RegExp(r'^\s*[-*+]\s+').hasMatch(lines[i]) &&
        !RegExp(r'^\s*\d+\.\s+').hasMatch(lines[i]) &&
        lines[i].trim() != '---') {
      buf.write(' ');
      buf.write(lines[i].trim());
      i++;
    }
    out.add(TuiMdParagraph(buf.toString()));
  }

  return out;
}

/// Read-only Markdown surface — code blocks with copy, image alt slots.
class TuiMarkdownPreview extends StatelessWidget {
  const TuiMarkdownPreview({
    super.key,
    required this.blocks,
    this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 24),
    this.truncateMessage,
  });

  final List<TuiMarkdownBlock> blocks;
  final EdgeInsets padding;

  /// e.g. “Only the first 100 KB is shown…”
  final String? truncateMessage;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;

    return SelectionArea(
      child: ListView(
        padding: padding,
        children: [
          if (truncateMessage != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                truncateMessage!,
                style: TextStyle(
                  fontFamily: TermulFonts.mono,
                  fontSize: 11,
                  color: p.dim,
                ),
              ),
            ),
          for (var i = 0; i < blocks.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            _block(context, blocks[i]),
          ],
        ],
      ),
    );
  }

  Widget _block(BuildContext context, TuiMarkdownBlock block) {
    final p = TermulThemeData.of(context).palette;
    final body = Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontFamily: TermulFonts.display,
      fontSize: 14,
      height: 1.55,
      color: p.text,
    );

    return switch (block) {
      TuiMdHeading(:final level, :final text) => Text(
        text,
        style: TextStyle(
          fontFamily: TermulFonts.display,
          fontSize: switch (level) {
            1 => 28.0,
            2 => 22.0,
            3 => 18.0,
            _ => 15.0,
          },
          fontWeight: FontWeight.w600,
          height: 1.25,
          color: p.text,
        ),
      ),
      TuiMdParagraph(:final text) => Text(text, style: body),
      TuiMdQuote(:final text) => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: p.accent, width: 3)),
          color: p.selection.withValues(alpha: 0.35),
        ),
        child: Text(
          text,
          style: body.copyWith(color: p.muted, fontStyle: FontStyle.italic),
        ),
      ),
      TuiMdRule() => Divider(height: 1, thickness: 1, color: p.border),
      TuiMdList(:final items, :final ordered) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < items.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 28,
                    child: Text(
                      ordered ? '${i + 1}.' : '•',
                      style: body.copyWith(color: p.dim),
                    ),
                  ),
                  Expanded(child: Text(items[i], style: body)),
                ],
              ),
            ),
        ],
      ),
      TuiMdImage(:final alt, :final src, :final child) =>
        child ??
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                border: Border.all(color: p.border),
                color: p.surface,
              ),
              child: Text(
                alt.isEmpty ? (src ?? 'image') : alt,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: TermulFonts.mono,
                  fontSize: 12,
                  color: p.dim,
                ),
              ),
            ),
      TuiMdCodeBlock(:final code, :final language, :final onCopy) =>
        DecoratedBox(
          decoration: BoxDecoration(
            color: p.surface,
            border: Border.all(color: p.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        language ?? 'code',
                        style: TextStyle(
                          fontFamily: TermulFonts.mono,
                          fontSize: 11,
                          color: p.dim,
                        ),
                      ),
                    ),
                    if (onCopy != null)
                      InkWell(
                        onTap: onCopy,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          child: Text(
                            'copy',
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
              ),
              Divider(height: 1, thickness: 1, color: p.border),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  code,
                  style: TextStyle(
                    fontFamily: TermulFonts.mono,
                    fontSize: 12,
                    height: 1.45,
                    color: p.text,
                  ),
                ),
              ),
            ],
          ),
        ),
    };
  }
}
