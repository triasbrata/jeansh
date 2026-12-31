// Jeansh's own, in termul's style: one version of a picture in a diff.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_text.dart';

/// A card holding one version of a picture: [label] and [detail] over it, the
/// picture on a ground it shows against, or [message] where there is none to
/// draw. [onTap] opens it.
class TuiPictureTile extends StatelessWidget {
  const TuiPictureTile({
    super.key,
    required this.label,
    this.detail,
    this.picture,
    this.message,
    this.onTap,
  });

  /// A mid grey behind a picture: what a transparent one leaves showing is as
  /// often white as black, and this is the one ground neither disappears
  /// into, light theme or dark.
  static const ground = Color(0xFF6E6E6E);

  /// How tall the picture is drawn.
  static const pictureHeight = 220.0;

  final String label;
  final String? detail;
  final Widget? picture;
  final String? message;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final radius = TermulInputs.fieldRadius(context);
    return Semantics(
      container: true,
      button: onTap != null,
      image: picture != null,
      label: '$label picture',
      child: Material(
        color: p.panel,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: p.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                child: Wrap(
                  spacing: 8,
                  children: [
                    TuiText(label, bold: true, size: 12),
                    if (detail case final detail?)
                      TuiText(detail, size: 12, tone: TuiTextTone.muted),
                  ],
                ),
              ),
              SizedBox(
                height: pictureHeight,
                child: picture != null
                    ? ColoredBox(color: ground, child: picture)
                    : Center(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: message == null
                              ? const SizedBox.shrink()
                              : TuiText(
                                  message!,
                                  size: 12,
                                  tone: TuiTextTone.muted,
                                ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
