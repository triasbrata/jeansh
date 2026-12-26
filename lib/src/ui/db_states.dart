import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'termul/components.dart';
import 'termul/termul_theme.dart';

/// Grey bars standing where rows will be, with [caption] above them: what a
/// database view shows while it reads.
class DbSkeleton extends StatelessWidget {
  const DbSkeleton({
    super.key,
    required this.caption,
    this.rows = 5,
    this.trailing,
  });

  final String caption;
  final int rows;

  /// A control beside the caption, such as Cancel.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    Widget bar(double f, double h) => FractionallySizedBox(
      alignment: Alignment.centerLeft,
      widthFactor: f,
      child: Container(height: h, color: p.surface),
    );
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '○ $caption',
                  style: TextStyle(
                    color: p.muted,
                    fontFamily: TermulFonts.mono,
                    fontSize: 12.5,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 14),
          for (var i = 0; i < rows; i++) ...[
            bar(i.isEven ? .8 : .5, 10),
            const SizedBox(height: 14),
          ],
        ],
      ),
    );
  }
}

/// A centred icon, a title and a line under it: an empty or failed view.
class DbStateMessage extends StatelessWidget {
  const DbStateMessage({
    super.key,
    required this.icon,
    required this.title,
    required this.text,
    this.error = false,
    this.action,
  });

  final IconData icon;
  final String title;
  final String text;
  final bool error;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 10,
            children: [
              Icon(icon, size: 28, color: error ? p.red : p.dim),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(color: p.text, fontSize: 14),
              ),
              Text(
                text,
                textAlign: TextAlign.center,
                style: TextStyle(color: p.muted, fontSize: 12.5),
              ),
              ?action,
            ],
          ),
        ),
      ),
    );
  }
}

/// The server's words in a red-edged strip, with Copy.
class DbErrorBanner extends StatelessWidget {
  const DbErrorBanner({super.key, required this.message, this.action});

  final String message;

  /// A control beside Copy, such as Refresh list.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: p.surface,
        border: Border(left: BorderSide(color: p.red, width: 3)),
      ),
      child: Row(
        children: [
          Icon(Icons.close, size: 14, color: p.red),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              key: const ValueKey('db-error-text'),
              style: TextStyle(
                color: p.text,
                fontFamily: TermulFonts.mono,
                fontSize: 12.5,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TuiButton(
            key: const ValueKey('db-error-copy'),
            label: 'Copy',
            logName: 'Database error copy',
            variant: TuiButtonVariant.secondary,
            onPressed: () => Clipboard.setData(ClipboardData(text: message)),
          ),
          ?action,
        ],
      ),
    );
  }
}

/// Phone-width windows: where the boards stack and use cards.
bool dbNarrow(BuildContext context) => MediaQuery.sizeOf(context).width < 600;
