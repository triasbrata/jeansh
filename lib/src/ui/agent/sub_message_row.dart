import 'package:flutter/material.dart';

import '../../chat/claude_chat.dart';
import '../tui.dart';

/// A message for a sub-agent in the main conversation: one short row, never
/// the words that ask the agent to pass it on.
class SubMessageRow extends StatelessWidget {
  const SubMessageRow({
    super.key,
    required this.said,
    required this.name,
    required this.words,
    this.footer,
  });

  final ChatSaid said;
  final String name;
  final String words;

  /// Under the row, as under a bubble: the queued line.
  final Widget? footer;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 8, left: 48),
        child: TuiText(
          'To $name: ${words.replaceAll(RegExp(r'\s+'), ' ')}',
          key: const ValueKey('sub-message-row'),
          size: 12,
          tone: TuiTextTone.muted,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      if (said.why case final why?)
        TuiText(why, size: 11, tone: TuiTextTone.red),
      ?footer,
    ],
  );
}
