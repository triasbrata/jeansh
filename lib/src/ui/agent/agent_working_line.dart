/// The last row of an agent's conversation while a turn runs: a spinner and,
/// in one place, how long the turn has run or the tokens it has used.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/message_time.dart';
import '../../chat/claude_chat.dart' show ChatProgress;
import '../settings_page.dart' show symbolFontFamily;
import '../termul/termul_theme.dart';

/// The braille spinner of command line tools. The bundled symbols font has all
/// of braille, so it draws on every platform, and none of it is an emoji.
const workingGlyphs = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏'];

/// How long the time or the tokens are shown before the other takes its place.
const workingSlot = Duration(seconds: 3);

const _frame = Duration(milliseconds: 120);

class AgentWorkingLine extends StatefulWidget {
  const AgentWorkingLine({
    super.key,
    this.started,
    this.tokensIn = 0,
    this.tokensOut = 0,
  });

  /// When the turn began.
  final DateTime? started;

  /// What the turn has sent and received; neither known, only the time shows.
  final int tokensIn;
  final int tokensOut;

  @override
  State<AgentWorkingLine> createState() => _AgentWorkingLineState();
}

class _AgentWorkingLineState extends State<AgentWorkingLine> {
  Timer? _tick;
  int _glyph = 0;
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.disableAnimationsOf(context);
    if (_tick != null && still == _still) return;
    _still = still;
    _glyph = 0;
    _tick?.cancel();
    _tick = Timer.periodic(
      still ? const Duration(seconds: 1) : _frame,
      (_) => setState(() {
        if (!_still) _glyph = (_glyph + 1) % workingGlyphs.length;
      }),
    );
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    var elapsed = messageNow().difference(widget.started ?? messageNow());
    // The host's clock stamps the start of a turn joined in the middle.
    if (elapsed.isNegative) elapsed = Duration.zero;
    final counted = widget.tokensIn > 0 || widget.tokensOut > 0;
    final tokens =
        counted && (elapsed.inMilliseconds ~/ workingSlot.inMilliseconds).isOdd;
    final text = tokens
        ? '↑${ChatProgress.count(widget.tokensIn)} '
              '↓${ChatProgress.count(widget.tokensOut)}'
        : ChatProgress.elapsed(elapsed);
    final style = TextStyle(
      fontFamily: TermulFonts.mono,
      fontFamilyFallback: const [symbolFontFamily],
      fontSize: 12,
      color: p.muted,
    );
    return Semantics(
      label: 'Working, $text',
      excludeSemantics: true,
      child: Row(
        children: [
          SizedBox(
            width: 12,
            child: Text(
              workingGlyphs[_glyph],
              key: const ValueKey('working-glyph'),
              style: style.copyWith(color: p.accent),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ClipRect(
              child: AnimatedSwitcher(
                duration: _still
                    ? Duration.zero
                    : const Duration(milliseconds: 300),
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [...previous, ?current],
                ),
                // The new one comes from below as the old one leaves upwards.
                transitionBuilder: (child, animation) => SlideTransition(
                  position: Tween(
                    begin: Offset(0, child.key == ValueKey(tokens) ? 1 : -1),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
                child: Text(
                  text,
                  key: ValueKey(tokens),
                  style: style,
                  maxLines: 1,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
