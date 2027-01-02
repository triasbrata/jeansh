// Jeansh's own, in termul's style: the pieces of the Home page (boards SB1,
// SB4 and SB5): its heading, a machine's card, an empty state's card, a
// dashed "add" tile and a row that opens something.

import 'package:flutter/material.dart';

import '../../platform.dart';
import '../../telemetry/tap_log.dart';
import 'termul_palette.dart';
import 'termul_theme.dart';
import 'tui_block.dart';
import 'tui_button.dart';
import 'tui_fill.dart';
import 'tui_menu.dart';
import 'tui_on_colour.dart';
import 'tui_tooltip.dart';

const _cardRadius = BorderRadius.all(Radius.circular(12));

/// The tile behind an icon: the accent on its own wash.
Widget _iconTile(TermulPalette p, IconData icon, {double size = 48}) =>
    Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: p.selection,
        borderRadius: const BorderRadius.all(Radius.circular(10)),
      ),
      child: Icon(icon, size: size * .46, color: p.accent),
    );

/// A page's title over one line about it; [centered] over an empty page.
/// [detailOpacity] lets the line come in after the title.
class TuiPageHeading extends StatelessWidget {
  const TuiPageHeading({
    super.key,
    required this.title,
    required this.detail,
    this.centered = false,
    this.detailOpacity = 1,
  });

  final String title;
  final String detail;
  final bool centered;
  final double detailOpacity;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    final align = centered ? TextAlign.center : TextAlign.start;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            textAlign: align,
            style: theme.textTheme.headlineMedium!.copyWith(
              color: p.text,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        SizedBox(height: centered ? 10 : 6),
        Opacity(
          opacity: detailOpacity,
          child: Text(
            detail,
            textAlign: align,
            style: theme.textTheme.bodyMedium!.copyWith(color: p.muted),
          ),
        ),
      ],
    );
  }
}

/// A machine as a card: a band in its colour with its mark and badge, then its
/// name, what it is, how it stands and the ways in. The menu shows while the
/// card is pointed at or focused, and always where there is no pointer.
class TuiMachineCard extends StatefulWidget {
  const TuiMachineCard({
    super.key,
    required this.name,
    required this.detail,
    required this.status,
    required this.band,
    required this.verb,
    required this.onVerb,
    required this.onTap,
    this.statusColor,
    this.dimmed = false,
    this.badge,
    this.live = false,
    this.glyph,
    this.glyphFont,
    this.onAgentMode,
    this.menu = const [],
    this.onLongPress,
    this.onSecondaryTapUp,
  });

  final String name;

  /// `macOS · local`, `deploy@dev-box`: not in capitals, since a login is
  /// case-sensitive.
  final String detail;

  /// Empty leaves its line blank, so every card is as tall as the others.
  final String status;

  /// The status's dot and ink; null for a quiet line with no dot.
  final Color? statusColor;

  final Color band;

  /// The band faded: nothing of the machine is up, nor ever was.
  final bool dimmed;

  /// `LOCAL`, `DEV`, `PROD`; null for none. [live] turns its dot green.
  final String? badge;
  final bool live;

  /// The machine's mark from [glyphFont]; a server's icon when null.
  final int? glyph;
  final String? glyphFont;

  /// `Open` or `Connect`, and what it does.
  final String verb;
  final VoidCallback? onVerb;

  /// "Agent mode" beside it; null leaves the button out.
  final VoidCallback? onAgentMode;

  /// The ⋯'s entries; with none there is no ⋯.
  final List<TuiMenuEntry<VoidCallback>> menu;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;

  @override
  State<TuiMachineCard> createState() => _TuiMachineCardState();
}

class _TuiMachineCardState extends State<TuiMachineCard> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    // The band's pills are light on it in a dark theme as in a light one.
    final dark = theme.brightness == Brightness.dark;
    final pill = dark ? p.text : p.panel;
    final ink = dark ? p.panel : p.text;

    final band = Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      decoration: TuiFillDecoration(
        gradient: LinearGradient(
          colors: [widget.band, Color.lerp(widget.band, p.panel, 0.55)!],
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Container(
              width: 40,
              height: 40,
              margin: const EdgeInsets.only(bottom: 8),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: .24),
              ),
              child: widget.glyph == null
                  ? const Icon(
                      Icons.dns_outlined,
                      size: 20,
                      color: Colors.white,
                    )
                  : Text(
                      String.fromCharCode(widget.glyph!),
                      style: TextStyle(
                        fontFamily: widget.glyphFont,
                        fontSize: 20,
                        color: Colors.white,
                      ),
                    ),
            ),
          ),
          const Spacer(),
          if (widget.menu.isNotEmpty)
            Opacity(
              opacity: !isDesktop || _hover || _focus ? 1 : 0,
              alwaysIncludeSemantics: true,
              child: Container(
                margin: const EdgeInsets.only(right: 6),
                decoration: BoxDecoration(
                  color: pill,
                  borderRadius: const BorderRadius.all(Radius.circular(8)),
                ),
                // Material's word for it, which an e2e flow taps.
                child: TuiTooltip(
                  message: 'Show menu',
                  excludeFromSemantics: true,
                  child: TuiMenuButton<VoidCallback>(
                    tooltip: 'Show menu',
                    icon: '⋯',
                    ink: ink,
                    onSelected: (run) => run(),
                    entries: widget.menu,
                  ),
                ),
              ),
            ),
          if (widget.badge case final badge?)
            Container(
              margin: const EdgeInsets.only(top: 3),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: pill,
                borderRadius: const BorderRadius.all(Radius.circular(10)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.circle,
                    size: 7,
                    color: widget.live ? p.green : p.dim,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    badge,
                    style: theme.textTheme.labelSmall!.copyWith(
                      color: ink,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );

    final body = Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium!.copyWith(
              color: p.text,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            widget.detail,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall!.copyWith(
              color: p.dim,
              fontFamily: TermulFonts.mono,
              fontSize: 12,
              letterSpacing: 0,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              if (widget.statusColor case final color?) ...[
                Icon(Icons.circle, size: 8, color: color),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  widget.status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall!.copyWith(
                    color: widget.statusColor ?? p.dim,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TuiButton(
                  key: const ValueKey('host-connect'),
                  focusable: true,
                  label: widget.verb,
                  logName: widget.verb,
                  centered: true,
                  onPressed: widget.onVerb,
                ),
              ),
              if (widget.onAgentMode != null) ...[
                const SizedBox(width: 8),
                // As wide as its words, up to most of the card.
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 150),
                  child: TuiButton(
                    key: const ValueKey('host-agent'),
                    focusable: true,
                    label: 'Agent mode',
                    logName: 'Agent mode',
                    leading: Icon(Icons.auto_awesome, size: 13, color: p.text),
                    variant: TuiButtonVariant.secondary,
                    centered: true,
                    onPressed: widget.onAgentMode,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );

    // A node of its own: an InkWell makes none, so its label and tap merged
    // into the grid line's node, and a tap at that node's centre, where
    // Maestro and a screen reader tap, landed beside the card.
    return Semantics(
      container: true,
      child: Material(
        color: p.surface,
        borderRadius: _cardRadius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onSecondaryTapUp: widget.onSecondaryTapUp,
          onHover: (hover) => setState(() => _hover = hover),
          onFocusChange: (focus) => setState(() => _focus = focus),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              widget.dimmed ? Opacity(opacity: .55, child: band) : band,
              body,
            ],
          ),
        ),
      ),
    );
  }
}

/// One way to begin, on a page with nothing to show: an icon, a title, a line
/// and its buttons at the foot.
class TuiEmptyCard extends StatelessWidget {
  const TuiEmptyCard({
    super.key,
    required this.icon,
    required this.title,
    required this.detail,
    required this.actions,
  });

  final IconData icon;
  final String title;
  final String detail;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 220),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        border: Border.all(color: p.border),
        borderRadius: _cardRadius,
      ),
      // Stretched in a row of them, the buttons stay at the foot of each.
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _iconTile(p, icon),
              const SizedBox(height: 14),
              Semantics(
                header: true,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium!.copyWith(
                    color: p.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                detail,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium!.copyWith(
                  color: p.muted,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 20),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final action in actions)
                  Semantics(container: true, child: action),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The tone of a [TuiNotice]: neutral (an info or waiting card), warning, or
/// danger (something failed).
enum TuiNoticeTone { neutral, warning, danger }

/// A compact notice card for a sidebar or panel when something is missing,
/// waiting, or failed: an [icon] (or [leading] widget, such as a spinner), a
/// [title], optional [detail] text, and optional [actions]. Built on
/// [TuiBlock] so every mode shares the same padding, corners, and border.
class TuiNotice extends StatelessWidget {
  const TuiNotice({
    super.key,
    this.icon,
    this.leading,
    required this.title,
    this.detail,
    this.actions = const [],
    this.tone = TuiNoticeTone.neutral,
  });

  final IconData? icon;

  /// Drawn in place of [icon], such as a spinner while waiting.
  final Widget? leading;
  final String title;
  final String? detail;
  final List<Widget> actions;
  final TuiNoticeTone tone;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final (edge, iconColor) = switch (tone) {
      TuiNoticeTone.neutral => (p.border, p.dim),
      TuiNoticeTone.warning => (p.yellow, p.yellow),
      TuiNoticeTone.danger => (p.red, p.red),
    };
    final mark =
        leading ?? (icon == null ? null : Icon(icon, size: 16, color: iconColor));
    return TuiBlock(
      color: tuiGlass(context, 0.5),
      edge: edge,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (mark != null) ...[mark, const SizedBox(width: 8)],
              Expanded(
                child: Text(
                  title,
                  style: text.bodyMedium!.copyWith(
                    color: p.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (detail case final detail?) ...[
            const SizedBox(height: 8),
            Text(detail, style: text.bodySmall!.copyWith(color: p.dim)),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ],
      ),
    );
  }
}

/// A dashed tile that adds one more of what stands above it.
class TuiAddTile extends StatelessWidget {
  const TuiAddTile({
    super.key,
    required this.title,
    required this.detail,
    required this.onTap,
    this.logName,
  });

  final String title;
  final String detail;
  final VoidCallback onTap;

  /// The app's own words for it in the log, as [TuiButton.logName].
  final String? logName;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    void add() {
      logTap(context, logName, 'button');
      onTap();
    }

    return Semantics(
      container: true,
      button: true,
      label: title,
      hint: detail,
      excludeSemantics: true,
      onTap: add,
      child: CustomPaint(
        painter: _Dashed(p.border),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: add,
            borderRadius: _cardRadius,
            child: Container(
              constraints: const BoxConstraints(minHeight: 189),
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: p.selection,
                    ),
                    child: Icon(Icons.add, color: p.accent),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium!.copyWith(
                      color: p.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    detail,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall!.copyWith(color: p.dim),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A card's outline, in dashes.
class _Dashed extends CustomPainter {
  const _Dashed(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final outline = Path()
      ..addRRect(_cardRadius.toRRect(Offset.zero & size).deflate(.5));
    for (final metric in outline.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += 14) {
        canvas.drawPath(metric.extractPath(at, at + 8), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Dashed old) => old.color != color;
}

/// Something that opens, in one short card: an icon, its name, a line on it,
/// its menu and a chevron. [mark] is a warning word in [markColor], and [note]
/// what goes with it.
class TuiOpenRow extends StatefulWidget {
  const TuiOpenRow({
    super.key,
    required this.icon,
    required this.title,
    required this.detail,
    required this.onTap,
    this.mark,
    this.markColor,
    this.note,
    this.menu,
    this.onLongPress,
    this.onSecondaryTapUp,
    this.selected,
    this.focusNode,
    this.logName,
  });

  /// One choice of a few, and whether it is the one picked: ringed in the
  /// accent and ticked while it is, a card of its own in the page's colours
  /// even on a look. Null for a row that opens something.
  final bool? selected;
  final FocusNode? focusNode;

  /// The app's own words for it in the log, as [TuiButton.logName].
  final String? logName;

  final IconData icon;
  final String title;
  final String detail;
  final String? mark;
  final Color? markColor;
  final String? note;
  final Widget? menu;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;

  @override
  State<TuiOpenRow> createState() => _TuiOpenRowState();
}

class _TuiOpenRowState extends State<TuiOpenRow> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    final p =
        (selected == null
                ? TermulThemeData.of(context)
                : TermulThemeData.page(context))
            .palette;
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall!;
    return Semantics(
      container: true,
      selected: selected,
      inMutuallyExclusiveGroup: selected == null ? null : true,
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.all(Radius.circular(8)),
          side: selected == true
              ? BorderSide(color: p.accent, width: 2)
              : BorderSide.none,
        ),
        child: InkWell(
          focusNode: widget.focusNode,
          onTap: widget.logName == null
              ? widget.onTap
              : () {
                  logTap(context, widget.logName, 'card');
                  widget.onTap();
                },
          onLongPress: widget.onLongPress,
          onSecondaryTapUp: widget.onSecondaryTapUp,
          onHover: (hover) => setState(() => _hover = hover),
          onFocusChange: (focus) => setState(() => _focus = focus),
          borderRadius: const BorderRadius.all(Radius.circular(8)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 11, 8, 11),
            child: Row(
              children: [
                _iconTile(p, widget.icon, size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium!.copyWith(
                          color: p.text,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        widget.detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: small.copyWith(color: p.dim),
                      ),
                      if (widget.mark != null || widget.note != null)
                        Wrap(
                          spacing: 8,
                          children: [
                            if (widget.mark case final mark?)
                              Text(
                                mark,
                                key: const ValueKey('connection-env'),
                                style: small.copyWith(
                                  color: widget.markColor,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            if (widget.note case final note?)
                              Text(
                                note,
                                key: const ValueKey('connection-safety'),
                                style: small.copyWith(color: p.text),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
                if (widget.menu case final menu?)
                  Opacity(
                    opacity: !isDesktop || _hover || _focus ? 1 : 0,
                    alwaysIncludeSemantics: true,
                    child: menu,
                  ),
                Icon(
                  selected == true ? Icons.check : Icons.chevron_right,
                  size: 18,
                  color: selected == true ? p.accent : p.dim,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
