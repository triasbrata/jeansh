// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_field.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// Drawn as the v2 design's text field (TermulInputs), its label as written.
// Takes what Jeansh's forms need: a validator with its error drawn under
// the box in termul's error ink, helper text, several lines, a suffix
// (a secret's eye), a focus node, the keyboard's learning switches, an
// error found outside a form, a switch to turn it off, and the terminal's
// font for code typed into it.
// The caption is left out of accessibility; the field is named by its
// label.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'termul_theme.dart';
import 'tui_menu.dart';

/// Form field — paper surface, rounded hairline, mono label.
class TuiField extends StatelessWidget {
  const TuiField({
    super.key,
    required this.label,
    required this.controller,
    this.hint,
    this.obscure = false,
    this.keyboardType,
    this.textInputAction,
    this.inputFormatters,
    this.autofocus = false,
    this.onSubmitted,
    this.validator,
    this.helper,
    this.maxLines = 1,
    this.minLines,
    this.suffix,
    this.focusNode,
    this.onChanged,
    this.autocorrect = true,
    this.enableSuggestions = true,
    this.enableIMEPersonalizedLearning = true,
    this.errorText,
    this.enabled = true,
    this.readOnly = false,
    this.mono = false,
  });

  final String label;
  final TextEditingController controller;
  final String? hint;
  final bool obscure;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final List<TextInputFormatter>? inputFormatters;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;

  /// Jeansh: a [Form]'s check, its message drawn under the box.
  final FormFieldValidator<String>? validator;

  /// Jeansh: a line or two under the box saying what the field is for.
  final String? helper;
  final int? maxLines;
  final int? minLines;

  /// Jeansh: drawn at the box's right, as a secret's show/hide eye.
  final Widget? suffix;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final bool autocorrect;
  final bool enableSuggestions;
  final bool enableIMEPersonalizedLearning;

  /// Jeansh: an error found outside a [Form], drawn as [validator]'s is.
  final String? errorText;
  final bool enabled;
  final bool readOnly;

  /// Jeansh: the text and its hint in the terminal's font, as for a value or
  /// a piece of code.
  final bool mono;

  // The app's own field borders would win over this one's, which is the only
  // one that knows the pointer is on the box.
  @override
  Widget build(BuildContext context) => Theme(
    data: Theme.of(context).copyWith(
      visualDensity: VisualDensity.standard,
      inputDecorationTheme: const InputDecorationThemeData(),
    ),
    child: Opacity(
      opacity: enabled ? 1 : TermulInputs.disabled,
      child: _field(context),
    ),
  );

  Widget _field(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final phone = TermulCards.phone(context);
    final height = phone ? TermulInputs.phoneHeight : TermulInputs.height;
    final text = mono
        ? TermulInputs.text(p).copyWith(fontFamily: TermulFonts.mono)
        : TermulInputs.text(p);
    return Semantics(
      textField: true,
      label: label,
      child: Column(
        // As tall as its lines: a dialog around one field stays a card.
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(child: Text(label, style: TermulInputs.label(p))),
          const SizedBox(height: 6),
          TextFormField(
            controller: controller,
            focusNode: focusNode,
            obscureText: obscure,
            autofocus: autofocus,
            keyboardType: keyboardType,
            textInputAction: textInputAction,
            inputFormatters: inputFormatters,
            maxLines: obscure ? 1 : maxLines,
            minLines: minLines,
            autocorrect: autocorrect,
            enableSuggestions: enableSuggestions,
            enableIMEPersonalizedLearning: enableIMEPersonalizedLearning,
            validator: validator,
            onChanged: onChanged,
            enabled: enabled,
            readOnly: readOnly,
            contextMenuBuilder: tuiTextContextMenu,
            cursorColor: p.accent,
            style: text,
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: p.panel,
              hoverColor: Colors.transparent,
              contentPadding: EdgeInsets.symmetric(
                horizontal: 12,
                // One line of the text in the box's height.
                vertical: (height - 14 * 1.4) / 2,
              ),
              border: TermulInputs.field(p, TermulInputs.fieldRadius(context)),
              hintText: hint,
              hintStyle: text.copyWith(color: p.dim),
              helperText: helper,
              helperMaxLines: 6,
              helperStyle: TermulInputs.note(p),
              errorStyle: TermulInputs.note(p, p.red),
              errorMaxLines: 3,
              errorText: errorText,
              // Its own size in the box's middle, not stretched to the
              // box's height.
              suffixIcon: suffix == null
                  ? null
                  : Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      // Jeansh: an icon button here is as anywhere else, not
                      // the field's own 24.
                      child: IconButtonTheme(
                        data: IconButtonTheme.of(context),
                        child: suffix!,
                      ),
                    ),
              // As tall as the box, which an eye's own 48 would stretch.
              suffixIconConstraints: BoxConstraints(
                minWidth: height,
                minHeight: height,
                maxHeight: height,
              ),
            ),
            onFieldSubmitted: onSubmitted,
          ),
        ],
      ),
    );
  }
}
