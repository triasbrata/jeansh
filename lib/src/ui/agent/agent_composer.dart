import 'package:flutter/material.dart';

import '../termul/termul_theme.dart';
import '../termul/tui_text.dart';
import '../termul/tui_tooltip.dart';

/// The widest the composer and what sits above it grow, centred.
const agentColumnWidth = 640.0;

/// What the folder and machine of a running agent say about themselves.
const composerPlaceNote =
    'Folder and machine are set when the agent is created.';

/// Composer v2: where the agent works and how full its context is, above a box
/// holding what is attached, the message [field] and a row of controls.
class AgentComposer extends StatelessWidget {
  const AgentComposer({
    super.key,
    this.folder = '',
    this.folderPath = '',
    this.machine = '',
    this.places,
    this.ring,
    required this.attachments,
    required this.field,
    required this.focus,
    required this.lead,
    this.mode,
    required this.model,
    this.middle,
    required this.end,
    this.boxKey,
  }) : strip = true;

  /// Words alone, as for a sub-agent: no place above the box, and nothing in
  /// it but the [field] and [end].
  const AgentComposer.text({
    super.key,
    required this.field,
    required this.focus,
    required this.end,
  }) : strip = false,
       folder = '',
       folderPath = '',
       machine = '',
       places = null,
       ring = null,
       attachments = const SizedBox.shrink(),
       lead = const [],
       mode = null,
       model = const SizedBox.shrink(),
       middle = null,
       boxKey = null;

  /// Whether the folder, machine and ring are above the box.
  final bool strip;

  final String folder;
  final String folderPath;
  final String machine;

  /// The strip's left, where the place can still be chosen: a new agent's.
  /// Null says [folder] and [machine] as they are.
  final Widget? places;

  /// The context ring, at the strip's right end. A new agent has none.
  final Widget? ring;

  /// What is attached to the draft, inside the box above the words.
  final Widget attachments;

  /// The message field, without a frame of its own: the box is its frame.
  final Widget field;

  /// The field's focus, which the box's border follows.
  final FocusNode focus;

  /// The toolbar's left buttons.
  final List<Widget> lead;

  /// Claude's mode, where it has said one.
  final Widget? mode;

  final Widget model;

  /// Stands where the mode and the model do, while there is something else to
  /// show there.
  final Widget? middle;

  /// The toolbar's right buttons.
  final List<Widget> end;

  /// The box itself, which the history card opens over.
  final Key? boxKey;

  static const gap = 8.0;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (strip) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                // Said, not chosen: no chevron, no frame, nothing to press.
                Expanded(
                  child:
                      places ??
                      Row(
                        children: [
                          Flexible(
                            child: _Place(
                              key: const ValueKey('composer-folder'),
                              icon: Icons.folder_outlined,
                              name: folder,
                              tip: '$folderPath\n$composerPlaceNote',
                            ),
                          ),
                          const SizedBox(width: 16),
                          Flexible(
                            child: _Place(
                              key: const ValueKey('composer-machine'),
                              icon: Icons.dns_outlined,
                              name: machine,
                              tip: composerPlaceNote,
                            ),
                          ),
                        ],
                      ),
                ),
                const SizedBox(width: gap),
                ?ring,
              ],
            ),
          ),
          const SizedBox(height: 4),
        ],
        ListenableBuilder(
          key: boxKey,
          listenable: focus,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              attachments,
              field,
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 0, 8, 8),
                child: Row(
                  children: [
                    ...lead,
                    // The mode stays left and the model right. The mode takes
                    // what it needs, up to half, and the model the rest.
                    Expanded(
                      child:
                          middle ??
                          LayoutBuilder(
                            builder: (context, room) => Row(
                              children: [
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: room.maxWidth / 2,
                                  ),
                                  child: mode ?? const SizedBox.shrink(),
                                ),
                                // The gap is the model's own: beside a wide
                                // Send on a small phone there is no room for
                                // it.
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerRight,
                                    heightFactor: 1,
                                    child: Padding(
                                      padding: const EdgeInsets.only(left: gap),
                                      child: model,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                    ),
                    ...end,
                  ],
                ),
              ),
            ],
          ),
          builder: (context, child) => DecoratedBox(
            key: const ValueKey('composer-box'),
            decoration: BoxDecoration(
              color: p.sidebar,
              border: Border.all(color: focus.hasFocus ? p.accent : p.border),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Material(type: MaterialType.transparency, child: child),
          ),
        ),
      ],
    );
  }
}

class _Place extends StatelessWidget {
  const _Place({
    super.key,
    required this.icon,
    required this.name,
    required this.tip,
  });

  final IconData icon;
  final String name;
  final String tip;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return TuiTooltip(
      message: tip,
      // A tap says it too: a phone has no pointer to rest there.
      showOnTap: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: p.muted),
          const SizedBox(width: 6),
          Flexible(
            child: TuiText(
              name,
              size: 12,
              tone: TuiTextTone.muted,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
