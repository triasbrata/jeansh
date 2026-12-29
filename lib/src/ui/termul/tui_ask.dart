// Jeansh's own, not termul's: what asks in a conversation, as "Spaces ·
// Components", Permission card, draws it. The card that waits (with its split
// Allow button), the one line it shrinks to once answered, and the red row of
// a refused call. Every colour, corner and size is from the theme.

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
    this.moreKey,
    this.logName,
    this.moreLogName,
    this.wide = false,
  });

  final String label;

  /// What the arrow is called, for a reader of the screen.
  final String moreLabel;
  final VoidCallback onPressed;
  final void Function(BuildContext anchor) onMore;

  /// The main part's.
  final FocusNode? focusNode;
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
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: FocusableActionDetector(
        focusNode: focusNode,
        includeFocusSemantics: false,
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

    return AnimatedContainer(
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
    this.details,
    this.onMore,
    this.moreKey,
    this.allowFocus,
    this.tell,
    this.onTell,
    this.onTellToggle,
  });

  final String tool;

  /// Shown whole, scrolling where it is long.
  final String command;

  /// The call's whole input, behind "Details"; null when [command] is all of
  /// it.
  final String? details;
  final VoidCallback onAllow;
  final VoidCallback onDeny;

  /// The arrow's menu; without it Allow is a plain button.
  final void Function(BuildContext anchor)? onMore;
  final Key? moreKey;
  final FocusNode? allowFocus;

  /// What is being written to Claude; null while the field is closed.
  final TextEditingController? tell;

  /// Sends the field's words.
  final ValueChanged<String>? onTell;

  /// "Tell Claude…" tapped, or Esc in its field.
  final VoidCallback? onTellToggle;

  @override
  State<TuiAskCard> createState() => _TuiAskCardState();
}

class _TuiAskCardState extends State<TuiAskCard> {
  bool _details = false;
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
            wide: phone,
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
            label: 'Tell Claude…',
            logName: 'Agent tell',
            variant: phone ? TuiButtonVariant.link : TuiButtonVariant.ghost,
            focusable: true,
            onPressed: widget.onTellToggle,
          );

    return Container(
      padding: TermulAsk.padding,
      decoration: BoxDecoration(
        color: TermulAsk.waiting(p),
        border: Border.all(color: p.yellow),
        borderRadius: TermulAsk.radius,
      ),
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
          if (widget.command.isNotEmpty) ...[
            const SizedBox(height: 10),
            _Scrolled(SelectableText(widget.command, style: _mono(p.text))),
          ],
          if (widget.details case final details?) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TuiButton(
                label: _details ? 'Hide details' : 'Details',
                logName: 'Agent ask details',
                variant: TuiButtonVariant.ghost,
                size: TuiButtonSize.small,
                focusable: true,
                onPressed: () => setState(() => _details = !_details),
              ),
            ),
            if (_details)
              _Scrolled(SelectableText(details, style: _mono(p.muted, 11))),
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
                  Text('⏎ allow · esc deny', style: TermulInputs.note(p)),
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
                hint: 'Tell Claude what to do instead',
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

/// A long command or input: no taller than a few lines, scrolling past that.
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
  });

  final TuiAskEnd end;
  final String words;

  /// The rule or the call, in the code font.
  final String detail;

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
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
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
  });

  final String title;
  final String command;
  final List<Widget> actions;
  final String whyLabel;
  final String reason;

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
                if (widget.command.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    widget.command,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: _mono(p.text, 12),
                  ),
                ],
                if (_why) ...[
                  const SizedBox(height: 6),
                  _Scrolled(
                    SelectableText(widget.reason, style: _mono(p.muted, 11)),
                  ),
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
