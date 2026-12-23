import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../chat/claude_chat.dart';
import '../../telemetry/tap_log.dart';
import '../termul/termul_theme.dart';
import '../v2/sidebar_row.dart';

/// The words of [entry] where it is something the user sent, else null.
String? promptOf(ChatEntry entry) {
  if (entry is ChatCommand) return '/${entry.name} ${entry.args}'.trim();
  if (entry is! ChatSaid || !entry.mine) return null;
  final text = entry.text.trim();
  // What starts with < is the program's own, not typed.
  return text.isEmpty || text.startsWith('<') ? null : entry.text;
}

/// What the pin says and where its arrows go: whether it is on show, the
/// prompt it names (null where a jump left that prompt on screen), and the
/// prompts before and after the one being read.
typedef PromptPin = ({
  bool shown,
  ChatEntry? pinned,
  ChatEntry? previous,
  ChatEntry? next,
});

/// The pin for a view whose first row on show is [first], [firstTop] below
/// the view's top (negative where it began above it). [jumped] is the prompt a
/// jump went to, while the view is still where it left it.
PromptPin pinFor(
  List<ChatEntry> entries, {
  required int first,
  required double firstTop,
  ChatEntry? jumped,
}) {
  // The last row that began above the view.
  final above = firstTop < -0.5 ? first : first - 1;
  var pinned = -1;
  for (var k = above; k >= 0; k--) {
    if (promptOf(entries[k]) != null) {
      pinned = k;
      break;
    }
  }
  final target = jumped == null ? -1 : entries.indexOf(jumped);
  // The prompt being read: where a jump went, else the pinned one, else one
  // at the very top of the view.
  final current = target >= 0
      ? target
      : pinned >= 0
      ? pinned
      : promptOf(entries[first]) != null
      ? first
      : first - 1;
  ChatEntry? previous, next;
  for (var k = current - 1; k >= 0 && previous == null; k--) {
    if (promptOf(entries[k]) != null) previous = entries[k];
  }
  for (var k = current + 1; k < entries.length && next == null; k++) {
    if (promptOf(entries[k]) != null) next = entries[k];
  }
  return (
    shown: pinned >= 0 || target >= 0,
    pinned: pinned < 0 ? null : entries[pinned],
    previous: previous,
    next: next,
  );
}

/// One line over the top of the conversation: the prompt being answered, and
/// ↑ ↓ to the ones around it. The line slides up as the next prompt reaches
/// it; the arrows stay.
class PromptPinBar extends StatelessWidget {
  const PromptPinBar({
    super.key,
    required this.pin,
    required this.scroll,
    required this.push,
    required this.onJump,
    required this.touch,
  });

  final ValueListenable<PromptPin?> pin;

  /// Moves the line again, with no rebuild, as the list scrolls.
  final Listenable scroll;

  /// How far up the line is pushed now, from 0 to minus its height.
  final double Function(ChatEntry pinned, double height) push;
  final void Function(ChatEntry prompt) onJump;

  /// Sized for a thumb, as on a phone.
  final bool touch;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: pin,
    builder: (context, state, _) {
      if (state == null || !state.shown) return const SizedBox.shrink();
      final p = TermulThemeData.of(context).palette;
      final height = touch ? SidebarRow.touchHeight : 30.0;
      final pinned = state.pinned;
      final keys = defaultTargetPlatform == TargetPlatform.macOS ? '⌥' : 'Alt+';
      Widget arrow(String name, String key, IconData icon, ChatEntry? to) =>
          SidebarAction(
            icon: icon,
            tooltip: touch ? name : '$name ($keys$key)',
            logName: name,
            touch: touch,
            onPressed: to == null ? null : () => onJump(to),
          );
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: SizedBox(
              height: height,
              child: pinned == null
                  ? null
                  : Flow(
                      delegate: _Pushed(
                        () => push(pinned, height),
                        repaint: scroll,
                      ),
                      children: [
                        Material(
                          key: const ValueKey('prompt-pin'),
                          color: p.sidebar,
                          shape: Border(bottom: BorderSide(color: p.border)),
                          child: InkWell(
                            onTap: () {
                              logTap(context, 'Pinned prompt', 'button');
                              onJump(pinned);
                            },
                            child: Padding(
                              padding: const EdgeInsets.only(
                                left: 24,
                                right: 8,
                              ),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  promptOf(pinned)!
                                      .trim()
                                      .replaceAll(RegExp(r'\s+'), ' '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall!
                                      .copyWith(color: p.muted),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          Material(
            color: p.sidebar,
            child: SizedBox(
              height: height,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    arrow(
                      'Previous prompt',
                      '↑',
                      Icons.arrow_upward,
                      state.previous,
                    ),
                    arrow('Next prompt', '↓', Icons.arrow_downward, state.next),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// Paints its child higher by what [offset] says when it paints, so the line
/// keeps step with the list in the same frame.
class _Pushed extends FlowDelegate {
  _Pushed(this.offset, {required super.repaint});

  final double Function() offset;

  @override
  void paintChildren(FlowPaintingContext context) => context.paintChild(
    0,
    transform: Matrix4.translationValues(
      0,
      math.min(0, offset()).toDouble(),
      0,
    ),
  );

  @override
  bool shouldRepaint(_Pushed old) => true;
}
