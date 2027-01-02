// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_chat.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// A control's Semantics is its own node (container: true), so its word is
// not merged into whatever is around it: a screen reader, an e2e flow and a
// finder can each reach it by that word.
// TuiChatBubble takes a child, as TuiChatAnswer does, so the user's own
// message can be drawn as Markdown; bubbleTextStyle names its text style.
// It takes a footer, in place of the delivery note.
// TuiChatBubble is rounded, as the library's "Chat / User bubble" is.
// TuiToolRow is the agent boards' tool row: sunken, rounded, no edge, an icon
// for the kind of tool and no chevron. What it opens to is the host's.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_chrome.dart';
import 'tui_progress.dart';
import 'tui_text.dart';

/// Delivery state for a user [TuiChatBubble].
enum TuiChatDelivery { sending, queued, failed }

/// Tool call lifecycle for [TuiToolRow].
enum TuiToolStatus { running, done, failed, skipped }

/// Session row kind for [TuiChatSessionList].
enum TuiChatSessionKind { pinned, running, finished }

/// What a session in [TuiChatSessionList] is doing, drawn as its row's mark.
enum TuiChatSessionStatus { working, waiting, done, stopped }

/// User message bubble — right-aligned, rounded.
///
/// Delivery notes sit under the bubble until the host clears them.
class TuiChatBubble extends StatelessWidget {
  const TuiChatBubble({
    super.key,
    required this.text,
    this.child,
    this.delivery,
    this.failureReason,
    this.footer,
    this.selectable = true,
  });

  /// Jeansh: the bubble's corners.
  static const radius = BorderRadius.all(Radius.circular(16));

  /// Jeansh: drawn under the bubble in place of the delivery note.
  final Widget? footer;

  final String text;

  /// Drawn in place of [text] when given, in [bubbleTextStyle].
  final Widget? child;

  /// The style a bubble's text is drawn in, for a [child] to draw in too.
  static TextStyle bubbleTextStyle(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return TextStyle(
      fontFamily: TermulFonts.display,
      fontSize: 14,
      height: 1.45,
      color: p.isLight ? p.panel : p.bg,
    );
  }

  final TuiChatDelivery? delivery;
  final String? failureReason;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final failed = delivery == TuiChatDelivery.failed;
    final pending = delivery != null;
    final note = switch (delivery) {
      TuiChatDelivery.sending => 'Sending…',
      TuiChatDelivery.queued =>
        failureReason ?? 'Queued: it runs after what the session is doing.',
      TuiChatDelivery.failed => failureReason ?? 'Not delivered.',
      null => null,
    };

    final bodyStyle = bubbleTextStyle(context);

    final bubble = Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: failed ? p.deep : p.accent,
        borderRadius: radius,
      ),
      // The theme's highlight is a tint of the accent, which on a bubble of
      // the accent would not show: here it is a tint of the text's own colour.
      child: DefaultSelectionStyle.merge(
        selectionColor: bodyStyle.color!.withValues(alpha: .3),
        child: child != null
            ? DefaultTextStyle.merge(style: bodyStyle, child: child!)
            : selectable
            ? SelectableText(text, style: bodyStyle)
            : Text(text, style: bodyStyle),
      ),
    );

    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 8, left: 48),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Opacity(
              opacity: pending ? 0.65 : 1,
              // Around the whole bubble, so a drag may start at its edge.
              child: child != null && selectable
                  ? SelectionArea(child: bubble)
                  : bubble,
            ),
            if (footer != null)
              footer!
            else if (note != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  note,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontFamily: TermulFonts.ui,
                    fontSize: 11,
                    color: failed ? p.red : p.dim,
                    height: 1.35,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Agent reply surface — host supplies Markdown / rich child, or [text].
class TuiChatAnswer extends StatelessWidget {
  const TuiChatAnswer({
    super.key,
    this.text,
    this.child,
    this.streaming = false,
    this.agent,
  }) : assert(text != null || child != null);

  final String? text;
  final Widget? child;

  /// Shows a trailing caret while tokens stream in.
  final bool streaming;

  /// Agent's name shown above the reply with the agent mark; null or blank
  /// hides the header.
  final String? agent;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final agentName = agent?.trim();
    final hasAgent = agentName != null && agentName.isNotEmpty;
    return SelectionArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasAgent) ...[
              SelectionContainer.disabled(
                child: Row(
                  key: const ValueKey('answer-header'),
                  children: [
                    ExcludeSemantics(
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: p.selection,
                        ),
                        child: Icon(
                          Icons.auto_awesome,
                          size: 13,
                          color: p.accent,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        agentName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: TermulFonts.ui,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          height: 1.35,
                          color: p.text,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
            ],
            if (child != null)
              child!
            else
              Text(
                text!,
                style: TextStyle(
                  fontFamily: TermulFonts.display,
                  fontSize: 14,
                  height: 1.55,
                  color: p.text,
                ),
              ),
            if (streaming)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '▍',
                  style: TextStyle(
                    fontFamily: TermulFonts.ui,
                    fontSize: 13,
                    color: p.accent,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The icon of a coding agent's tool, by the name it is called with.
IconData tuiToolIcon(String name) => switch (name) {
  'Bash' || 'BashOutput' || 'KillShell' => Icons.terminal,
  'Edit' || 'MultiEdit' || 'Write' || 'NotebookEdit' => Icons.edit_outlined,
  'Read' => Icons.description_outlined,
  'Grep' || 'Glob' => Icons.search,
  'WebFetch' || 'WebSearch' => Icons.public,
  'Agent' || 'Task' => Icons.auto_awesome,
  'TodoWrite' ||
  'TaskCreate' ||
  'TaskUpdate' ||
  'TaskList' ||
  'TaskGet' => Icons.checklist,
  _ when name.startsWith('Cron') => Icons.history,
  _ when name.startsWith('mcp__') => Icons.extension_outlined,
  _ => Icons.build_outlined,
};

/// The word over a block of what a tool was given or gave back.
class TuiToolLabel extends StatelessWidget {
  const TuiToolLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: TextStyle(
      fontFamily: TermulFonts.mono,
      fontSize: 10,
      letterSpacing: 0.6,
      color: TermulThemeData.of(context).palette.dim,
    ),
  );
}

/// A tool call as one quiet line, "Tool · summary", which a tap opens to
/// [body].
class TuiToolRow extends StatefulWidget {
  const TuiToolRow({
    super.key,
    required this.name,
    required this.summary,
    this.title,
    this.status = TuiToolStatus.done,
    this.skippedDetail,
    this.body,
    this.below = const [],
    this.initiallyExpanded = false,
    this.onExpandedChanged,
  });

  /// The tool as it is called, which picks the icon.
  final String name;

  /// The tool as the row names it; [name] when null.
  final String? title;

  /// What the call is about; for a skipped one, why it never ran.
  final String summary;
  final TuiToolStatus status;

  /// What a skipped call answered, on a tooltip over [summary].
  final String? skippedDetail;

  /// What the row opens to, built only once it is opened.
  final WidgetBuilder? body;

  /// Under the line, inside the row, open or shut.
  final List<Widget> below;
  final bool initiallyExpanded;
  final ValueChanged<bool>? onExpandedChanged;

  @override
  State<TuiToolRow> createState() => _TuiToolRowState();
}

class _TuiToolRowState extends State<TuiToolRow> {
  late bool _open = widget.initiallyExpanded;

  @override
  void didUpdateWidget(TuiToolRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initiallyExpanded != widget.initiallyExpanded) {
      _open = widget.initiallyExpanded;
    }
  }

  void _toggle() {
    setState(() => _open = !_open);
    widget.onExpandedChanged?.call(_open);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final phone = TermulCards.phone(context);
    final skipped = widget.status == TuiToolStatus.skipped;
    final title = widget.title ?? widget.name;
    final words = TextStyle(
      fontFamily: TermulFonts.ui,
      fontSize: phone ? TermulToolRows.phoneFont : TermulToolRows.font,
      height: 1.35,
      color: p.muted,
    );
    Widget summary = Text(
      widget.summary,
      key: skipped ? const ValueKey('tool-skipped') : null,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: skipped
          ? words.copyWith(fontStyle: FontStyle.italic, color: p.dim)
          : words,
    );
    if (skipped) {
      summary = Tooltip(message: widget.skippedDetail ?? '', child: summary);
    }

    return Padding(
      padding: EdgeInsets.symmetric(
        vertical:
            (phone ? TermulToolRows.phoneBetween : TermulToolRows.between) / 2,
      ),
      child: Material(
        color: p.sunken,
        borderRadius: phone
            ? TermulToolRows.phoneRadius
            : TermulToolRows.radius,
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Said to a screen reader too: shut, no mark says it opens.
            Semantics(
              expanded: _open,
              child: InkWell(
                onTap: _toggle,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: phone
                        ? TermulToolRows.phoneHeight
                        : TermulToolRows.height,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        SizedBox.square(
                          dimension: TermulToolRows.icon,
                          child: widget.status == TuiToolStatus.running
                              ? const Center(child: TuiSpinner(size: 14))
                              : Icon(
                                  tuiToolIcon(widget.name),
                                  size: TermulToolRows.icon,
                                  color: widget.status == TuiToolStatus.failed
                                      ? p.red
                                      : p.dim,
                                ),
                        ),
                        const SizedBox(width: TermulToolRows.gap),
                        Text(title, style: words),
                        if (widget.summary.isNotEmpty) ...[
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text('·', style: words),
                          ),
                          Expanded(child: summary),
                        ] else
                          const Spacer(),
                        // Open only: the board's row has no mark at rest.
                        if (_open)
                          Icon(
                            Icons.keyboard_arrow_down,
                            size: TermulToolRows.icon,
                            color: p.dim,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            ...widget.below,
            if (_open)
              if (widget.body case final body?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: body(context),
                ),
          ],
        ),
      ),
    );
  }
}

/// One row in [TuiChatSessionList].
class TuiChatSession {
  const TuiChatSession({
    required this.id,
    required this.title,
    required this.kind,
    this.subtitle,
    this.selected = false,
    this.status,
    this.statusLabel,
    this.unseen = false,
  });

  final String id;
  final String title;
  final TuiChatSessionKind kind;
  final String? subtitle;
  final bool selected;

  /// What it is doing, for a mark that moves while it works; null keeps the
  /// [kind]'s own mark alone.
  final TuiChatSessionStatus? status;

  /// [status] in words, for its tooltip and for screen readers.
  final String? statusLabel;

  /// Finished since it was last opened: a dot until it is.
  final bool unseen;
}

/// Session rail — pinned / running / finished sections.
///
/// Use as a sidebar on wide layouts or inside a drawer on narrow ones.
class TuiChatSessionList extends StatelessWidget {
  const TuiChatSessionList({
    super.key,
    required this.sessions,
    this.title = 'Sessions',
    this.hint,
    this.onSelect,
    this.onNewChat,
    this.onRefresh,
    this.onCollapse,
    this.loading = false,
    this.errorMessage,
    this.emptyMessage = 'No sessions yet.',
    this.width = 260,
  });

  final List<TuiChatSession> sessions;
  final String title;
  final String? hint;
  final ValueChanged<TuiChatSession>? onSelect;
  final VoidCallback? onNewChat;
  final VoidCallback? onRefresh;

  /// Folds the list away, from a « at the head of its own row.
  final VoidCallback? onCollapse;
  final bool loading;
  final String? errorMessage;
  final String emptyMessage;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final pinned = sessions.where((s) => s.kind == TuiChatSessionKind.pinned);
    final running = sessions.where((s) => s.kind == TuiChatSessionKind.running);
    final finished = sessions.where(
      (s) => s.kind == TuiChatSessionKind.finished,
    );

    final items = <Widget>[
      if (pinned.isNotEmpty) ...[
        const Padding(
          padding: EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: TuiSectionLabel('Pinned', caps: true),
        ),
        for (final s in pinned) _SessionRow(session: s, onSelect: onSelect),
      ],
      if (running.isNotEmpty) ...[
        const Padding(
          padding: EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: TuiSectionLabel('Running', caps: true),
        ),
        for (final s in running) _SessionRow(session: s, onSelect: onSelect),
      ],
      if (finished.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: TuiSectionLabel('Finished (${finished.length})', caps: true),
        ),
        for (final s in finished) _SessionRow(session: s, onSelect: onSelect),
      ],
    ];

    return Container(
      width: width,
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border(right: BorderSide(color: p.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // One row, every glyph the same 32 dp square on the same centre line.
          Padding(
            padding: EdgeInsets.fromLTRB(onCollapse == null ? 12 : 4, 6, 4, 6),
            child: Row(
              children: [
                if (onCollapse != null) ...[
                  _IconGlyph(
                    label: 'Collapse the sessions',
                    glyph: '«',
                    onPressed: onCollapse,
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Text(
                    title,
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
                if (onNewChat != null)
                  _IconGlyph(
                    label: 'New chat',
                    glyph: '+',
                    onPressed: onNewChat,
                  ),
                if (onRefresh != null)
                  _IconGlyph(
                    label: 'Refresh',
                    glyph: '↻',
                    onPressed: onRefresh,
                  ),
              ],
            ),
          ),
          if (hint != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Text(
                hint!,
                style: TextStyle(
                  fontFamily: TermulFonts.ui,
                  fontSize: 10,
                  color: p.dim,
                  height: 1.4,
                ),
              ),
            ),
          Divider(height: 1, thickness: 1, color: p.border),
          Expanded(
            child: loading
                ? Center(
                    child: Text(
                      'loading…',
                      style: TextStyle(
                        fontFamily: TermulFonts.ui,
                        color: p.dim,
                      ),
                    ),
                  )
                : errorMessage != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        errorMessage!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: TermulFonts.ui,
                          fontSize: 12,
                          color: p.red,
                        ),
                      ),
                    ),
                  )
                : items.isEmpty
                ? Center(
                    child: Text(
                      emptyMessage,
                      style: TextStyle(
                        fontFamily: TermulFonts.ui,
                        fontSize: 12,
                        color: p.dim,
                      ),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    children: items,
                  ),
          ),
        ],
      ),
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({required this.session, required this.onSelect});

  final TuiChatSession session;
  final ValueChanged<TuiChatSession>? onSelect;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final sel = session.selected;
    final mark = switch (session.kind) {
      TuiChatSessionKind.pinned => '★',
      TuiChatSessionKind.running => '●',
      TuiChatSessionKind.finished => '○',
    };

    return InkWell(
      onTap: onSelect == null ? null : () => onSelect!(session),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        color: sel ? p.selection : Colors.transparent,
        child: Row(
          children: [
            if (session.status == null ||
                session.kind == TuiChatSessionKind.pinned) ...[
              Text(
                mark,
                style: TextStyle(
                  fontFamily: TermulFonts.ui,
                  fontSize: 11,
                  color: session.kind == TuiChatSessionKind.running
                      ? p.green
                      : sel
                      ? p.accent
                      : p.dim,
                ),
              ),
              const SizedBox(width: 6),
            ],
            if (session.status case final status?) ...[
              _StatusMark(
                status: status,
                label: session.statusLabel ?? status.name,
                unseen: session.unseen,
              ),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TuiText(
                    session.title,
                    size: 12,
                    bold: sel,
                    tone: sel ? TuiTextTone.accent : TuiTextTone.normal,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (session.subtitle != null)
                    TuiText(
                      session.subtitle!,
                      size: 10,
                      tone: TuiTextTone.dim,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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

/// A row's live mark: moving while it works, `!` while it waits for the
/// user, `✓` once done, `■` once stopped — and a dot beside a finish the
/// user has not looked at yet.
class _StatusMark extends StatelessWidget {
  const _StatusMark({
    required this.status,
    required this.label,
    required this.unseen,
  });

  final TuiChatSessionStatus status;
  final String label;
  final bool unseen;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    Widget glyph(String text, Color color) => Text(
      text,
      style: TextStyle(
        fontFamily: TermulFonts.ui,
        fontSize: 11,
        height: 1,
        fontWeight: FontWeight.w700,
        color: color,
      ),
    );
    final mark = switch (status) {
      TuiChatSessionStatus.working => const TuiSpinner(size: 11),
      TuiChatSessionStatus.waiting => glyph('!', p.yellow),
      TuiChatSessionStatus.done => glyph('✓', p.green),
      TuiChatSessionStatus.stopped => glyph('■', p.dim),
    };
    final text = unseen ? '$label, not opened since' : label;
    return Tooltip(
      message: text,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        label: text,
        child: ExcludeSemantics(
          child: SizedBox(
            width: 18,
            height: 14,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Center(child: mark),
                if (unseen)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: p.accent,
                        shape: BoxShape.circle,
                      ),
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

class _IconGlyph extends StatelessWidget {
  const _IconGlyph({
    required this.label,
    required this.glyph,
    required this.onPressed,
  });

  final String label;
  final String glyph;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      container: true,
      button: true,
      label: label,
      child: InkWell(
        onTap: onPressed,
        child: SizedBox(
          width: 32,
          height: 32,
          child: Center(
            child: ExcludeSemantics(
              child: Text(
                glyph,
                style: TextStyle(
                  fontFamily: TermulFonts.ui,
                  fontSize: 14,
                  color: onPressed == null ? p.dim : p.text,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
