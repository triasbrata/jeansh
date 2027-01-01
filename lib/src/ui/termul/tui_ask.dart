// Jeansh's own, not termul's: what asks in a conversation, as "Spaces ·
// Components", Permission card, draws it. The card that waits (with its split
// Allow button), its frame for other questions, the one line it shrinks to once
// answered, and the red row of a refused call. Every colour, corner and size is
// from the theme.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../platform.dart';
import '../../telemetry/tap_log.dart';
import 'termul_theme.dart';
import 'tui_button.dart';
import 'tui_input.dart';

/// The mark before a tool's name; a shell's is the design's ">_".
IconData _icon(String tool) => switch (tool) {
  'Edit' || 'Write' || 'MultiEdit' || 'NotebookEdit' => Icons.edit_outlined,
  'Read' => Icons.description_outlined,
  'WebFetch' || 'WebSearch' => Icons.public,
  _ => Icons.build_outlined,
};

TextStyle _mono(Color color, [double size = 13]) => TextStyle(
  fontFamily: TermulFonts.mono,
  fontSize: size,
  height: 1.45,
  color: color,
);

/// The primary button and its arrow as one: [onPressed] is the plain answer,
/// [onMore] opens the other ones below the whole button, whose context it is
/// handed. Both are reached with Tab; one ring is drawn round the two.
class TuiSplitButton extends StatefulWidget {
  const TuiSplitButton({
    super.key,
    required this.label,
    required this.moreLabel,
    required this.onPressed,
    required this.onMore,
    this.focusNode,
    this.moreFocusNode,
    this.moreKey,
    this.logName,
    this.moreLogName,
    this.wide = false,
    this.unready = false,
  });

  /// Dimmed, and still pressed: what it does is not to be done yet.
  final bool unready;

  final String label;

  /// What the arrow is called, for a reader of the screen.
  final String moreLabel;
  final VoidCallback onPressed;
  final void Function(BuildContext anchor) onMore;

  /// The main part's, and the arrow's.
  final FocusNode? focusNode;
  final FocusNode? moreFocusNode;
  final Key? moreKey;

  /// Fixed words from code, never text from a host.
  final String? logName;
  final String? moreLogName;

  /// Fills the width it is given, its label in the middle.
  final bool wide;

  @override
  State<TuiSplitButton> createState() => _TuiSplitButtonState();
}

class _TuiSplitButtonState extends State<TuiSplitButton> {
  final _hover = <int>{};
  final _ring = <int>{};
  final _has = <int>{};

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final colors = TermulButtons.primary(p);
    final size = TermulCards.phone(context)
        ? TermulButtons.phone
        : TermulButtons.medium;

    Widget part(
      int i, {
      required String label,
      required VoidCallback onTap,
      required Widget child,
      required double padding,
      FocusNode? focusNode,
      Key? key,
    }) => Semantics(
      key: key,
      container: true,
      button: true,
      focusable: true,
      focused: _has.contains(i),
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: FocusableActionDetector(
        focusNode: focusNode,
        includeFocusSemantics: false,
        onFocusChange: (on) =>
            setState(() => on ? _has.add(i) : _has.remove(i)),
        onShowFocusHighlight: (on) =>
            setState(() => on ? _ring.add(i) : _ring.remove(i)),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              onTap();
              return null;
            },
          ),
        },
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover.add(i)),
          onExit: (_) => setState(() => _hover.remove(i)),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: size.height),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: padding, vertical: 4),
                child: Center(widthFactor: 1, heightFactor: 1, child: child),
              ),
            ),
          ),
        ),
      ),
    );

    final main = part(
      0,
      label: widget.label,
      focusNode: widget.focusNode,
      padding: size.padding,
      onTap: () {
        logTap(context, widget.logName, 'button');
        widget.onPressed();
      },
      child: Text(
        widget.label,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: TermulFonts.ui,
          color: colors.ink,
          fontSize: size.font,
          fontWeight: TermulButtons.weight,
          height: 1.2,
        ),
      ),
    );

    final button = AnimatedContainer(
      duration: const Duration(milliseconds: 80),
      decoration: BoxDecoration(
        color: _hover.isEmpty ? colors.fill : colors.hover,
        borderRadius: TermulButtons.radius,
        boxShadow: _ring.isEmpty
            ? null
            : [BoxShadow(color: TermulInputs.ring(p), spreadRadius: 3)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.wide) Expanded(child: main) else Flexible(child: main),
          SizedBox(
            width: 1,
            height: size.height / 2,
            child: ColoredBox(color: colors.ink.withValues(alpha: .35)),
          ),
          Builder(
            builder: (_) => part(
              1,
              key: widget.moreKey,
              focusNode: widget.moreFocusNode,
              label: widget.moreLabel,
              padding: 8,
              onTap: () {
                logTap(context, widget.moreLogName, 'button');
                widget.onMore(context);
              },
              child: Icon(
                Icons.keyboard_arrow_down,
                size: TermulButtons.icon,
                color: colors.ink,
              ),
            ),
          ),
        ],
      ),
    );
    return Opacity(
      opacity: widget.unready ? TermulButtons.disabled : 1,
      child: button,
    );
  }
}

/// The card of what asks in a conversation, around whatever it asks: tinted and
/// edged in the warning colour while it waits for an answer, a quiet card for a
/// note of the same kind ([waiting] false).
class TuiAskFrame extends StatelessWidget {
  const TuiAskFrame({super.key, required this.child, this.waiting = true});

  final Widget child;
  final bool waiting;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      padding: TermulAsk.padding,
      decoration: BoxDecoration(
        color: waiting ? TermulAsk.waiting(p) : p.panel,
        border: Border.all(color: waiting ? p.yellow : p.border),
        borderRadius: TermulAsk.radius,
      ),
      child: child,
    );
  }
}

/// A call that waits for an answer: the tool, what it would do, and Allow
/// (with the arrow's other answers), Deny and, where [onTell] is given, "Tell
/// Claude…", which opens a one-line field whose words deny it.
class TuiAskCard extends StatefulWidget {
  const TuiAskCard({
    super.key,
    required this.tool,
    required this.command,
    required this.onAllow,
    required this.onDeny,
    this.said = '',
    this.notes = '',
    this.warning = '',
    this.open = false,
    this.onOpen,
    this.onSeen,
    this.onRead,
    this.onMore,
    this.moreKey,
    this.allowFocus,
    this.moreFocus,
    this.tell,
    this.onTell,
    this.onTellToggle,
    this.agentName = 'Claude',
    this.hint = keysHint,
    this.unready = false,
  });

  /// What a card whose keys answer says, and the room it keeps for the hint,
  /// so that it does not change its size as the wait ends.
  static const keysHint = '⏎ allow · esc deny';

  /// What the keys do now, said on a desktop; empty says nothing.
  final String hint;

  /// Allow reads as not ready.
  final bool unready;

  final String tool;

  /// What runs, shown whole: see [TuiCommand].
  final String command;

  /// What Claude says it is for, under the command.
  final String said;

  /// The call's other settings.
  final String notes;

  /// Said in the warning colour.
  final String warning;

  /// [command]'s own.
  final bool open;
  final VoidCallback? onOpen;
  final VoidCallback? onSeen;
  final VoidCallback? onRead;
  final VoidCallback onAllow;
  final VoidCallback onDeny;

  /// The arrow's menu; without it Allow is a plain button.
  final void Function(BuildContext anchor)? onMore;
  final Key? moreKey;
  final FocusNode? allowFocus;
  final FocusNode? moreFocus;

  /// What is being written to Claude; null while the field is closed.
  final TextEditingController? tell;

  /// Sends the field's words.
  final ValueChanged<String>? onTell;

  /// "Tell …" tapped, or Esc in its field.
  final VoidCallback? onTellToggle;

  /// Display name of the active agent backend (e.g. "Claude", "Antigravity").
  final String agentName;

  @override
  State<TuiAskCard> createState() => _TuiAskCardState();
}

class _TuiAskCardState extends State<TuiAskCard> {
  final _field = FocusNode();

  /// The field takes the focus from the button that had it.
  @override
  void didUpdateWidget(TuiAskCard old) {
    super.didUpdateWidget(old);
    if (old.tell != null || widget.tell == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _field.requestFocus();
    });
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final phone = TermulCards.phone(context);

    final Widget allow = widget.onMore == null
        ? TuiButton(
            label: 'Allow',
            logName: 'Agent allow',
            focusable: true,
            focusNode: widget.allowFocus,
            unready: widget.unready,
            centered: phone,
            onPressed: widget.onAllow,
          )
        : TuiSplitButton(
            label: 'Allow',
            moreLabel: 'More ways to allow',
            logName: 'Agent allow',
            moreLogName: 'Agent allow menu',
            moreKey: widget.moreKey,
            focusNode: widget.allowFocus,
            moreFocusNode: widget.moreFocus,
            wide: phone,
            unready: widget.unready,
            onPressed: widget.onAllow,
            onMore: widget.onMore!,
          );
    final deny = TuiButton(
      label: 'Deny',
      logName: 'Agent deny',
      variant: TuiButtonVariant.secondary,
      focusable: true,
      centered: phone,
      onPressed: widget.onDeny,
    );
    final tell = widget.onTell == null
        ? null
        : TuiButton(
            label: 'Tell ${widget.agentName}…',
            logName: 'Agent tell',
            variant: phone ? TuiButtonVariant.link : TuiButtonVariant.ghost,
            focusable: true,
            onPressed: widget.onTellToggle,
          );

    return TuiAskFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (widget.tool == 'Bash')
                ExcludeSemantics(
                  child: Text(
                    '>_',
                    style: _mono(p.yellow)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                )
              else
                Icon(_icon(widget.tool), size: 16, color: p.yellow),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.tool,
                  style: TermulInputs.row(p)
                      .copyWith(fontSize: 14, fontWeight: TermulButtons.weight),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Needs you',
                style: TermulInputs.note(
                  p,
                  p.yellow,
                ).copyWith(fontWeight: TermulButtons.weight),
              ),
            ],
          ),
          if (widget.warning.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(Icons.warning_amber, size: 16, color: p.yellow),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.warning,
                    style: TermulInputs.row(
                      p,
                      p.yellow,
                    ).copyWith(fontWeight: TermulButtons.weight),
                  ),
                ),
              ],
            ),
          ],
          if (widget.command.isNotEmpty) ...[
            const SizedBox(height: 10),
            TuiCommand(
              text: widget.command,
              open: widget.open,
              onOpen: widget.onOpen,
              onSeen: widget.onSeen,
              onRead: widget.onRead,
            ),
          ],
          if (widget.said.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(widget.said, style: TermulInputs.row(p, p.muted)),
          ],
          if (widget.notes.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(widget.notes, style: _mono(p.muted, 11)),
          ],
          const SizedBox(height: 14),
          if (phone) ...[
            Row(
              children: [
                Expanded(child: allow),
                const SizedBox(width: 8),
                Expanded(child: deny),
              ],
            ),
            if (tell != null) ...[
              const SizedBox(height: 8),
              Center(child: tell),
            ],
          ] else
            // The hint at the right, under the buttons where there is no room.
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 16,
              runSpacing: 8,
              children: [
                Wrap(spacing: 8, runSpacing: 8, children: [allow, deny, ?tell]),
                if (isDesktop)
                  Stack(
                    alignment: Alignment.centerRight,
                    children: [
                      // Rich text, so that it is not read as the hint said.
                      Visibility(
                        visible: false,
                        maintainSize: true,
                        maintainAnimation: true,
                        maintainState: true,
                        child: RichText(
                          textScaler: MediaQuery.textScalerOf(context),
                          text: TextSpan(
                            text: TuiAskCard.keysHint,
                            style: DefaultTextStyle.of(context).style
                                .merge(TermulInputs.note(p)),
                          ),
                        ),
                      ),
                      Text(widget.hint, style: TermulInputs.note(p)),
                    ],
                  ),
              ],
            ),
          if (widget.tell case final controller?) ...[
            const SizedBox(height: 10),
            CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape): () =>
                    widget.onTellToggle?.call(),
              },
              child: TuiInput(
                controller: controller,
                prompt: '',
                hint: 'Tell ${widget.agentName} what to do instead',
                focusNode: _field,
                onSubmitted: widget.onTell,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The stretches of something long that have been in view.
class TuiSeen {
  final _parts = <(double, double)>[];

  void clear() => _parts.clear();

  /// From [from] to [to] is in view.
  void add(double from, double to) {
    var (a, b) = (from, to);
    _parts.removeWhere((p) {
      if (p.$2 < a - 1 || p.$1 > b + 1) return false;
      if (p.$1 < a) a = p.$1;
      if (p.$2 > b) b = p.$2;
      return true;
    });
    _parts.add((a, b));
  }

  /// The last of it, [length] long, has been, whatever was jumped over.
  bool end(double length) => _parts.any((p) => p.$2 >= length - 1);

  /// All of it, [length] long, has been: no part jumped over.
  bool all(double length) => _parts.any((p) => p.$1 <= 1 && p.$2 >= length - 1);
}

/// A command or an input, never cut without saying so: past a few lines it
/// scrolls under a scrollbar, says where it is cut how much is below, and
/// opens to all of it. [onSeen] is told once the last of it has been in view,
/// [onRead] once every line has; both once it is opened.
class TuiCommand extends StatefulWidget {
  const TuiCommand({
    super.key,
    required this.text,
    this.open = false,
    this.onOpen,
    this.onSeen,
    this.onRead,
    this.size = 13,
  });

  final String text;
  final bool open;
  final VoidCallback? onOpen;
  final VoidCallback? onSeen;
  final VoidCallback? onRead;
  final double size;

  @override
  State<TuiCommand> createState() => _TuiCommandState();
}

class _TuiCommandState extends State<TuiCommand> {
  final _scroll = ScrollController();

  /// How many lines are below what shows.
  int _below = 0;

  /// What has been scrolled through, of a text [_length] long.
  final _seen = TuiSeen();
  double _length = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_measure);
    _measureSoon();
  }

  @override
  void didUpdateWidget(TuiCommand old) {
    super.didUpdateWidget(old);
    _measureSoon();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _measureSoon() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure());

  void _measure() {
    if (!mounted) return;
    if (widget.open) {
      widget.onSeen?.call();
      widget.onRead?.call();
      return;
    }
    if (!_scroll.hasClients || !_scroll.position.hasContentDimensions) return;
    final at = _scroll.position;
    final length = at.maxScrollExtent + at.viewportDimension;
    if (length != _length) {
      _length = length;
      _seen.clear();
    }
    _seen.add(at.pixels, at.pixels + at.viewportDimension);
    if (_seen.all(length)) widget.onRead?.call();
    final left = at.extentAfter;
    final line = MediaQuery.textScalerOf(context).scale(widget.size) * 1.45;
    final below = left < 1 ? 0 : (left / line).ceil();
    if (below == 0) widget.onSeen?.call();
    if (below != _below) setState(() => _below = below);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = SelectableText(widget.text, style: _mono(p.text, widget.size));
    if (widget.open) return text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(
            maxHeight: TermulAsk.maxCommandHeight,
          ),
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (_) {
              _measureSoon();
              return false;
            },
            child: ScrollConfiguration(
              // One scrollbar, this one, on every platform.
              behavior: ScrollConfiguration.of(context)
                  .copyWith(scrollbars: false),
              child: Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: _scroll,
                  primary: false,
                  child: text,
                ),
              ),
            ),
          ),
        ),
        if (_below > 0)
          Row(
            children: [
              Expanded(
                child: Text(
                  '… $_below more ${_below == 1 ? 'line' : 'lines'}',
                  style: TermulInputs.note(p),
                ),
              ),
              TuiButton(
                label: 'Show all',
                logName: 'Agent ask show all',
                variant: TuiButtonVariant.ghost,
                size: TuiButtonSize.small,
                focusable: true,
                onPressed: widget.onOpen,
              ),
            ],
          ),
      ],
    );
  }
}

/// A long reason: no taller than a few lines, scrolling past that.
class _Scrolled extends StatelessWidget {
  const _Scrolled(this.child);

  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: TermulAsk.maxCommandHeight),
    child: SingleChildScrollView(primary: false, child: child),
  );
}

/// How an ask ended, for [TuiAskRow]'s mark and ink.
enum TuiAskEnd { allowed, elsewhere, expired }

/// The one line an answered card shrinks to.
class TuiAskRow extends StatelessWidget {
  const TuiAskRow({
    super.key,
    required this.end,
    required this.words,
    this.detail = '',
    this.whole = false,
  });

  final TuiAskEnd end;
  final String words;

  /// The rules or the call, in the code font: [whole] shows all of it, else
  /// one line of it.
  final String detail;
  final bool whole;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final quiet = end != TuiAskEnd.allowed;
    return Container(
      padding: TermulAsk.rowPadding,
      decoration: BoxDecoration(
        color: p.panel,
        border: Border.all(color: p.border),
        borderRadius: TermulAsk.rowRadius,
      ),
      child: Row(
        children: [
          Icon(
            switch (end) {
              TuiAskEnd.allowed => Icons.check,
              TuiAskEnd.elsewhere => Icons.devices,
              TuiAskEnd.expired => Icons.history,
            },
            size: 16,
            color: quiet ? p.dim : p.green,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              words,
              style: TermulInputs.row(
                p,
                quiet ? p.dim : p.text,
              ).copyWith(fontWeight: TermulButtons.weight),
            ),
          ),
          if (detail.isNotEmpty) ...[
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                detail,
                maxLines: whole ? null : 1,
                overflow: whole ? null : TextOverflow.ellipsis,
                style: _mono(p.dim, 12),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A refused call: who refused it, what it was, what can be done about it
/// ([actions]) and, behind [whyLabel], what Claude was told.
class TuiDeniedRow extends StatefulWidget {
  const TuiDeniedRow({
    super.key,
    required this.title,
    required this.command,
    this.actions = const [],
    this.whyLabel = 'Details',
    this.reason = '',
    this.warning = '',
    this.note = '',
    this.answer = '',
    this.open = false,
    this.onOpen,
    this.onSeen,
    this.onRead,
  });

  final String title;

  /// Shown whole: see [TuiCommand], whose [open], [onOpen], [onSeen] and
  /// [onRead] these are.
  final String command;
  final bool open;
  final VoidCallback? onOpen;
  final VoidCallback? onSeen;
  final VoidCallback? onRead;
  final List<Widget> actions;
  final String whyLabel;
  final String reason;

  /// Said in the warning colour, above the command.
  final String warning;

  /// What a click that did not allow says, above the command too, where a
  /// card opened by it starts.
  final String note;

  /// What was done about it, above the buttons.
  final String answer;

  @override
  State<TuiDeniedRow> createState() => _TuiDeniedRowState();
}

class _TuiDeniedRowState extends State<TuiDeniedRow> {
  bool _why = false;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final buttons = [
      ...widget.actions,
      if (widget.reason.isNotEmpty)
        TuiButton(
          label: widget.whyLabel,
          logName: 'Agent denied why',
          variant: TuiButtonVariant.ghost,
          size: TuiButtonSize.small,
          focusable: true,
          onPressed: () => setState(() => _why = !_why),
        ),
    ];
    return Container(
      padding: TermulAsk.rowPadding,
      decoration: BoxDecoration(
        color: p.panel,
        border: Border.all(color: p.red),
        borderRadius: TermulAsk.rowRadius,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.close, size: 16, color: p.red),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.title,
                  style: TermulInputs.row(p)
                      .copyWith(fontWeight: TermulButtons.weight),
                ),
                for (final said in [widget.warning, widget.note])
                  if (said.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      said,
                      style: TermulInputs.row(
                        p,
                        p.yellow,
                      ).copyWith(fontWeight: TermulButtons.weight),
                    ),
                  ],
                if (widget.command.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  TuiCommand(
                    text: widget.command,
                    size: 12,
                    open: widget.open,
                    onOpen: widget.onOpen,
                    onSeen: widget.onSeen,
                    onRead: widget.onRead,
                  ),
                ],
                if (_why) ...[
                  const SizedBox(height: 6),
                  _Scrolled(
                    SelectableText(widget.reason, style: _mono(p.muted, 11)),
                  ),
                ],
                if (widget.answer.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(widget.answer, style: TermulInputs.row(p)),
                ],
                if (buttons.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(spacing: 8, runSpacing: 6, children: buttons),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
