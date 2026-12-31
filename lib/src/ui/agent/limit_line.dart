/// The line over the message box while the plan's usage limit has cut an agent
/// off: what jeansh-agent will do about it, and the choice.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_limit.dart';
import '../../chat/claude_chat.dart' show chatNow;
import '../tui.dart';

class LimitLine extends StatefulWidget {
  const LimitLine({
    super.key,
    required this.limit,
    required this.waking,
    required this.busy,
    required this.onChoose,
  });

  final AgentLimit limit;

  /// Claude is being woken: the relay refuses `now` until it runs.
  final bool waking;

  /// A turn runs or a question is open: the relay sends nothing past either.
  final bool busy;

  /// Takes `off`, `on` or `now`, as the relay's `jeansh_limit` does; null
  /// while no attach is up.
  final ValueChanged<String>? onChoose;

  @override
  State<LimitLine> createState() => _LimitLineState();
}

class _LimitLineState extends State<LimitLine> {
  Timer? _turn;

  @override
  void dispose() {
    _turn?.cancel();
    super.dispose();
  }

  /// Draws again once the line's time has come: the words change there.
  void _watch(DateTime? at) {
    _turn?.cancel();
    _turn = at == null || !at.isAfter(chatNow())
        ? null
        : Timer(at.difference(chatNow()), () => setState(() {}));
  }

  @override
  Widget build(BuildContext context) {
    final limit = widget.limit;
    final at = limit.at, reset = limit.reset;
    final now = chatNow();
    final ahead = reset != null && reset.isAfter(now);
    const day = Duration(hours: 24);
    final farOff = reset != null && reset.difference(now) > day;
    // The next moment the words change.
    _watch(
      limit.waiting
          ? at
          : limit.why == 'far' && farOff
          ? reset.subtract(day)
          : reset,
    );
    final name = switch (limit.window) {
      'five_hour' => '5-hour limit',
      final w when w.startsWith('seven_day') => 'Weekly limit',
      _ => 'Usage limit',
    };
    final due = limit.waiting && at != null && !at.isAfter(now);
    final words = switch (limit) {
      // Neither "now" nor later: a turn that ends well drops the wait.
      _ when due && widget.busy => null,
      _ when due => 'Continuing now. A message you send takes its place',
      AgentLimit(waiting: true) when at != null =>
        'Continues by itself at ${limitClock(at)}',
      AgentLimit(waiting: true) => 'Continues by itself once it resets',
      AgentLimit(why: 'far') when farOff =>
        'Resets ${limitClock(reset)}, more than a day away',
      AgentLimit(why: 'no_reset') => 'No reset time was given',
      AgentLimit(why: 'tries') => 'Tried 3 times without finishing a turn',
      _ when ahead =>
        'Will not continue by itself · resets ${limitClock(reset)}',
      _ => 'Will not continue by itself',
    };
    // Where the reset is still to come the relay can be told to wait for it;
    // else only the line itself can be sent.
    const stop = ('off', 'Don\'t continue');
    const later = ('on', 'Continue when it resets');
    final go = widget.waking || widget.busy ? null : ('now', 'Continue');
    final choices = [
      if (limit.waiting) ...[
        if (due) ?go,
        stop,
      ] else if (ahead && (limit.why == 'far' || limit.why == 'off'))
        later
      else
        ?go,
    ];
    final said = words == null
        ? '$name reached'
        : limit.why == 'passed'
        ? 'The ${name.toLowerCase()} has reset · $words'
        : '$name reached · $words';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TuiText(said, size: 12, tone: TuiTextTone.red),
          for (final (action, label) in choices)
            TuiButton(
              key: ValueKey('limit-$action'),
              label: label,
              variant: TuiButtonVariant.link,
              size: TuiButtonSize.small,
              focusable: true,
              logName: 'Agent limit $action',
              onPressed: widget.onChoose == null
                  ? null
                  : () => widget.onChoose!(action),
            ),
        ],
      ),
    );
  }
}
