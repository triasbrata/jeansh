// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_switch.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// The switch is a node of its own, so its label is not run together with
// the text beside it.
// A [TuiSwitch.semanticLabel] names a switch drawn without a label of its own,
// beside a name the page draws.
// Drawn as the v2 design's switch and setting row (TermulInputs).

import 'package:flutter/material.dart';

import '../../telemetry/tap_log.dart';

import 'termul_theme.dart';

/// Pill toggle — settings style.
class TuiSwitch extends StatelessWidget {
  const TuiSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.label,
    this.hint,
    this.logName,
    this.semanticLabel,
  });

  final bool value;

  /// The name a tap is logged under: a fixed word from code.
  final String? logName;
  final ValueChanged<bool>? onChanged;
  final String? label;
  final String? hint;

  /// Said by a screen reader when there is no [label] drawn.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final enabled = onChanged != null;
    final phone = TermulCards.phone(context);

    final track = Semantics(
      container: true,
      toggled: value,
      enabled: enabled,
      label: label ?? semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled
            ? () {
                logTap(context, logName, 'switch');
                onChanged!(!value);
              }
            : null,
        child: Opacity(
          opacity: enabled ? 1 : TermulInputs.disabled,
          child: TuiHover(
            builder: (context, hovered) {
              final fill = value ? p.accent : TermulInputs.strong(p);
              // Wider and taller than the pill, for a finger.
              return SizedBox(
                width: 44,
                height: 28,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    width: phone ? 38 : 36,
                    height: phone ? 22 : 20,
                    padding: EdgeInsets.all(phone ? 3 : 2),
                    decoration: ShapeDecoration(
                      shape: const StadiumBorder(),
                      color: hovered && enabled
                          ? Color.alphaBlend(TermulButtons.iconHover(p), fill)
                          : fill,
                    ),
                    alignment: value
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: const DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white,
                        boxShadow: [
                          BoxShadow(
                            offset: Offset(0, 1),
                            blurRadius: 2,
                            color: Color(0x33000000),
                          ),
                        ],
                      ),
                      child: SizedBox.square(dimension: 16),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );

    if (label == null && hint == null) return track;

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (label != null)
                Text(
                  label!,
                  style: TermulInputs.text(p).copyWith(
                    fontWeight: FontWeight.w500,
                    color: enabled ? p.text : p.dim,
                  ),
                ),
              if (hint != null) ...[
                const SizedBox(height: 2),
                Text(hint!, style: TermulInputs.note(p)),
              ],
            ],
          ),
        ),
        const SizedBox(width: 12),
        track,
      ],
    );
  }
}
