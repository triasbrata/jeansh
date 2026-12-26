import 'dart:async';

import 'package:flutter/material.dart';

import '../../chat/claude_chat.dart';
import '../tui.dart';

/// How long the relay counts, for the bar's full length.
const _count = Duration(seconds: 10);

/// What a reload stopped and jeansh-agent starts again: a row each, a way to
/// say not to while it counts down, and afterwards how each one went.
class RestoreCard extends StatefulWidget {
  const RestoreCard({super.key, required this.restore, required this.onCancel});

  final ChatRestore restore;

  /// One item by its id, or all with none.
  final void Function([String? item]) onCancel;

  @override
  State<RestoreCard> createState() => _RestoreCardState();
}

class _RestoreCardState extends State<RestoreCard> {
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String get _title {
    final r = widget.restore;
    return switch (r.phase) {
      'waiting' => 'Restarts after this turn',
      'counting' =>
        'Restarting after reload in ${(_left.inMilliseconds / 1000).ceil()} s',
      'asking' => 'Restarting after reload…',
      _ =>
        r.items.any((i) => i.state == 'restarted')
            ? 'Restarted after reload'
            : 'Nothing restarted',
    };
  }

  Duration get _left {
    final left = widget.restore.due?.difference(chatNow()) ?? Duration.zero;
    return left.isNegative ? Duration.zero : left;
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final r = widget.restore;
    // Redrawn as the count runs, and not otherwise.
    if (r.phase == 'counting') {
      _tick ??= Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => setState(() {}),
      );
    } else {
      _tick?.cancel();
      _tick = null;
    }
    final cancellable =
        (r.phase == 'waiting' || r.phase == 'counting') &&
        r.items.any((i) => i.state == 'pending');
    return Container(
      key: ValueKey('restore-${r.id}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border.all(color: p.border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TuiText(_title, bold: true),
          if (r.phase == 'counting') ...[
            const SizedBox(height: 8),
            TuiProgressBar(
              height: 3,
              value: (_left.inMilliseconds / _count.inMilliseconds).clamp(0, 1),
            ),
          ],
          for (final item in r.items) _row(context, item),
          if (cancellable) ...[
            const SizedBox(height: 10),
            TuiButton(
              label: "Don't restart any",
              variant: TuiButtonVariant.secondary,
              size: TuiButtonSize.small,
              logName: 'Agent restore cancel all',
              onPressed: () => widget.onCancel(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _row(BuildContext context, RestoreItem item) {
    final p = TermulThemeData.of(context).palette;
    final phase = widget.restore.phase;
    final done = phase == 'done';
    final out = item.state == 'skipped' || item.state == 'cant';
    final (icon, kind) = switch (item.kind) {
      'monitor' => (Icons.search, 'Monitor'),
      'cron' => (Icons.refresh, 'Cron'),
      'loop' => (Icons.refresh, 'Loop'),
      'agent' => (Icons.auto_awesome, 'Sub-agent'),
      _ => (Icons.terminal, 'Shell'),
    };
    final Widget end = switch (item.state) {
      'pending' => TuiButton(
        label: "Don't restart",
        variant: TuiButtonVariant.secondary,
        size: TuiButtonSize.small,
        logName: 'Agent restore cancel',
        onPressed: () => widget.onCancel(item.id),
      ),
      'skipped' when !done => _word("Won't restart", TuiTextTone.muted),
      'cant' when !done => _word("Can't be restarted", TuiTextTone.muted),
      'starting' => const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TuiSpinner(size: 12),
          SizedBox(width: 6),
          TuiText('Starting', tone: TuiTextTone.muted, size: 11),
        ],
      ),
      'restarted' => _word('Restarted', TuiTextTone.green),
      'failed' => _word('Failed', TuiTextTone.red, item.reason),
      _ => _word(
        'Not restarted',
        TuiTextTone.muted,
        item.state == 'cant' ? "can't restart" : item.reason,
      ),
    };
    return Padding(
      key: ValueKey('restore-item-${item.id}'),
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Icon(icon, size: 14, color: p.muted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TuiText(kind, tone: TuiTextTone.muted, size: 11),
                Text(
                  item.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: TermulFonts.mono,
                    fontSize: 12,
                    color: out ? p.muted : p.text,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          end,
        ],
      ),
    );
  }

  Widget _word(String word, TuiTextTone tone, [String why = '']) =>
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 160),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            TuiText(word, tone: tone, size: 12),
            if (why.isNotEmpty)
              Text(
                why,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontSize: 11,
                  color: TermulThemeData.of(context).palette.muted,
                ),
              ),
          ],
        ),
      );
}

/// The message Claude was sent, folded to one line that opens to its words.
class AskedRow extends StatefulWidget {
  const AskedRow({super.key, required this.asked});

  final ChatAsked asked;

  @override
  State<AskedRow> createState() => _AskedRowState();
}

class _AskedRowState extends State<AskedRow> {
  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final asked = widget.asked;
    final n = asked.count;
    return Container(
      decoration: BoxDecoration(
        color: p.sidebar,
        borderRadius: const BorderRadius.all(Radius.circular(8)),
      ),
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => asked.open = !asked.open),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: TuiText(
                '↑ Asked Claude to restart $n ${n == 1 ? 'item' : 'items'} '
                '${asked.open ? '⌄' : '›'}',
                tone: TuiTextTone.muted,
                size: 12,
              ),
            ),
          ),
          if (asked.open)
            Padding(
              padding: const EdgeInsets.fromLTRB(30, 0, 10, 10),
              child: SelectableText(
                asked.text,
                style: TextStyle(
                  fontFamily: TermulFonts.mono,
                  fontSize: 11,
                  color: p.muted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
