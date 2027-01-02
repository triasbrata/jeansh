// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_input.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// An empty prompt takes no room, a widget can stand in its place, and a
// field can start taller than one line and say what is typed in it.
// Drawn as the v2 design's search box (TermulInputs).

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_menu.dart';
import 'tui_text.dart';

class TuiInput extends StatefulWidget {
  const TuiInput({
    super.key,
    this.controller,
    this.prompt = '❯',
    this.hint = '',
    this.onSubmitted,
    this.onChanged,
    this.autofocus = false,
    this.focusNode,
    this.keyboardType,
    this.textInputAction = TextInputAction.send,

    /// When true, blocks the OS soft keyboard (use with [TuiTerminalKeyboard]).
    this.useCustomKeyboard = false,
    this.onTap,
    this.maxLines = 1,
    this.minLines = 1,
    this.leading,
    this.trailing,
    this.framed = true,
    this.dense = false,
    this.touch = false,
    this.readOnly = false,
    this.obscureText = false,
    this.selectAllOnFocus,
    this.onEditingComplete,
    this.onTapOutside,
    this.contextMenuBuilder,
  });

  final TextEditingController? controller;
  final String prompt;
  final String hint;
  final ValueChanged<String>? onSubmitted;

  /// Jeansh: each edit the user makes.
  final ValueChanged<String>? onChanged;
  final bool autofocus;
  final FocusNode? focusNode;
  final TextInputType? keyboardType;
  final TextInputAction textInputAction;
  final bool useCustomKeyboard;
  final VoidCallback? onTap;

  /// 1 keeps the one line that scrolls sideways; more makes the field wrap,
  /// grow a line at a time up to this many, and scroll upwards inside past it.
  final int maxLines;

  /// Jeansh: how many lines tall the box starts.
  final int minLines;

  /// Jeansh: drawn in the prompt's place, such as an icon.
  final Widget? leading;

  /// Jeansh: drawn at the end of the field, such as a cancel button on touch.
  final Widget? trailing;

  /// Jeansh: false where the field sits in a box of the caller's own.
  final bool framed;

  /// Jeansh: a compact single-line field that fits inside a 28–30px row.
  final bool dense;

  /// Jeansh: sized for a finger (44px high) when [dense] is set.
  final bool touch;

  final bool readOnly;
  final bool obscureText;
  final bool? selectAllOnFocus;
  final VoidCallback? onEditingComplete;
  final TapRegionCallback? onTapOutside;
  final EditableTextContextMenuBuilder? contextMenuBuilder;

  @override
  State<TuiInput> createState() => _TuiInputState();
}

class _TuiInputState extends State<TuiInput> {
  late final TextEditingController _controller;
  late final FocusNode _focus;
  bool _ownedController = false;
  bool _ownedFocus = false;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _ownedController = widget.controller == null;
    _ownedFocus = widget.focusNode == null;
    _controller = widget.controller ?? TextEditingController();
    _focus = widget.focusNode ?? FocusNode();
    _focus.addListener(_onFocus);
  }

  // A focus node given by the caller outlives this widget: the listener must go
  // with it, or the node's next change sets the state of a disposed widget.
  void _onFocus() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    if (_ownedFocus) _focus.dispose();
    if (_ownedController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: _box(context),
  );

  Widget _box(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final focused = _focus.hasFocus;
    final dense = widget.dense;

    return Semantics(
      textField: true,
      label: widget.hint.isNotEmpty ? widget.hint : 'command input',
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        constraints: dense
            ? BoxConstraints(
                minHeight: widget.touch ? TermulInputs.phoneHeight : 28,
              )
            : null,
        padding: !widget.framed
            ? const EdgeInsets.fromLTRB(14, 12, 14, 10)
            : dense
            ? EdgeInsets.only(left: 8, right: widget.trailing == null ? 8 : 0)
            : EdgeInsets.symmetric(
                horizontal: 12,
                vertical: TermulCards.phone(context) ? 12 : 8,
              ),
        decoration: widget.framed
            ? BoxDecoration(
                color: dense ? p.bg : p.panel,
                borderRadius: dense
                    ? TermulInputs.rowRadius
                    : TermulInputs.radius,
                border: Border.all(
                  color: focused
                      ? p.accent
                      : _hovered
                      ? TermulInputs.strong(p)
                      : p.border,
                ),
                // The second shadow leaves 1 clear between box and ring.
                boxShadow: !dense && focused
                    ? [
                        BoxShadow(color: TermulInputs.ring(p), spreadRadius: 3),
                        BoxShadow(color: p.bg, spreadRadius: 1),
                      ]
                    : null,
              )
            : null,
        child: Row(
          crossAxisAlignment: dense
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          children: [
            if (widget.leading != null) ...[
              widget.leading!,
              SizedBox(width: dense ? 7 : 8),
            ] else if (widget.prompt.isNotEmpty) ...[
              TuiText(widget.prompt, tone: TuiTextTone.accent, bold: true),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                autofocus: widget.autofocus,
                readOnly: widget.readOnly,
                obscureText: widget.obscureText,
                selectAllOnFocus: widget.selectAllOnFocus,
                // Hide OS keyboard when driving a custom terminal keyboard.
                keyboardType: widget.useCustomKeyboard
                    ? TextInputType.none
                    : (widget.keyboardType ??
                          (widget.maxLines > 1 && !widget.obscureText
                              ? TextInputType.multiline
                              : TextInputType.text)),
                minLines: widget.obscureText ? 1 : widget.minLines,
                maxLines: widget.obscureText ? 1 : widget.maxLines,
                textInputAction: widget.textInputAction,
                showCursor: true,
                enableInteractiveSelection:
                    !widget.readOnly || !widget.obscureText,
                contextMenuBuilder:
                    widget.contextMenuBuilder ?? tuiTextContextMenu,
                cursorColor: p.accent,
                cursorWidth: 1.5,
                cursorHeight: dense ? 16 : 18,
                style: dense
                    ? TermulInputs.row(p).copyWith(fontWeight: FontWeight.w400)
                    : TermulInputs.text(p).copyWith(height: 1.3),
                // The frame is this widget's own box above: the app theme's
                // enabled/focused borders would draw a second box inside it.
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  disabledBorder: InputBorder.none,
                  errorBorder: InputBorder.none,
                  focusedErrorBorder: InputBorder.none,
                  hintText: widget.hint,
                  hintStyle: TextStyle(color: p.dim, fontSize: dense ? 13 : 14),
                  contentPadding: EdgeInsets.zero,
                ),
                onTap: () {
                  _focus.requestFocus();
                  widget.onTap?.call();
                },
                onChanged: widget.onChanged,
                onSubmitted: widget.onSubmitted,
                onEditingComplete: widget.onEditingComplete,
                onTapOutside: widget.onTapOutside,
              ),
            ),
            ?widget.trailing,
          ],
        ),
      ),
    );
  }
}
