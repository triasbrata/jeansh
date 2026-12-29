import 'package:flutter/material.dart';

import '../../app_name.dart';
import '../../models/project_colour.dart';
import '../tab_order.dart';
import '../termul/tui_look.dart';
import '../termul/tui_on_colour.dart';
import '../tui.dart';
import '../v2/sidebar_row.dart';

/// The app as the answers will have it: an agent at work, with the tabs of two
/// projects in their colours. A picture of shared components over fixed words:
/// it starts nothing and takes no tap.
class SetupPreview extends StatelessWidget {
  const SetupPreview({
    super.key,
    required this.look,
    required this.solid,
    required this.tabs,
    required this.machine,
  });

  final LookPaint look;
  final bool solid;
  final TabLayout tabs;

  /// This machine's name, as the sidebar lists it.
  final String machine;

  static const size = Size(660, 430);

  /// The tabs: what each is called, its icon and its project's colour.
  static final _tabs = [
    ('Fix the login test', Icons.auto_awesome, ProjectColour.given[0]),
    ('api', Icons.terminal, ProjectColour.given[0]),
    ('Release notes', Icons.auto_awesome, ProjectColour.given[1]),
  ];

  Widget _tab(int i) {
    final (label, icon, colour) = _tabs[i];
    return SidebarRow(
      label: label,
      icon: icon,
      colour: Color(colour),
      neutral: true,
      selected: i == 0,
    );
  }

  Widget _sidebar(BuildContext context) => Padding(
    padding: const EdgeInsets.all(8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SidebarRow(label: 'Home', icon: Icons.home_outlined),
        const SizedBox(height: 12),
        const TuiText('MACHINES', tone: TuiTextTone.muted, size: 11),
        const SizedBox(height: 4),
        SidebarRow(label: machine, icon: Icons.computer_outlined),
        if (tabs == TabLayout.vertical) ...[
          const SizedBox(height: 12),
          const TuiText('TABS', tone: TuiTextTone.muted, size: 11),
          const SizedBox(height: 4),
          for (var i = 0; i < _tabs.length; i++) _tab(i),
        ],
      ],
    ),
  );

  Widget _page() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (tabs == TabLayout.horizontal)
        Padding(
          key: const ValueKey('setup-preview-tabs'),
          padding: const EdgeInsets.all(6),
          child: Row(
            spacing: 4,
            children: [
              for (var i = 0; i < _tabs.length; i++) Expanded(child: _tab(i)),
            ],
          ),
        ),
      const Expanded(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TuiChatBubble(
                text: 'Why does the login test fail?',
                selectable: false,
              ),
              TuiChatAnswer(
                text: 'It still expects the old message. Running it to check.',
              ),
              TuiToolRow(name: 'Bash', summary: 'bun test login'),
              TuiChatAnswer(text: 'Fixed. All 12 tests pass.'),
            ],
          ),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: 'Preview of $appName at work',
    excludeSemantics: true,
    child: ExcludeFocus(
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            TuiOnColour(
              ink: look.ink,
              child: const TuiGlass(child: SizedBox.expand()),
            ),
            Padding(
              padding: const EdgeInsets.all(32),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: SizedBox.fromSize(
                  size: size,
                  child: TuiRaised(
                    radius: TermulCards.dialogRadius,
                    base: true,
                    child: TuiLookSurface(
                      look: look,
                      solid: solid,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: 180,
                            child: TuiOnColour(
                              ink: look.ink,
                              child: TuiSidebarGround(
                                fill: tuiHardestFill(look),
                                child: Builder(builder: _sidebar),
                              ),
                            ),
                          ),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(0, 6, 6, 6),
                              child: TuiRaised(
                                radius: TermulCards.dialogRadius,
                                base: true,
                                child: _page(),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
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
