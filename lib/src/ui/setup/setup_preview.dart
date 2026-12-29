// The picture beside the setup: a small window of the app, built from the
// app's own components over fixed data, in the look picked so far.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_name.dart';
import '../../chat/claude_chat.dart';
import '../../data/profile_store.dart';
import '../../models/project_colour.dart';
import '../agent/agent_composer.dart';
import '../chat_page.dart' show drawAgentEntry;
import '../composer_chips.dart';
import '../tab_order.dart';
import '../tabs_shell.dart' show TabStripPicture;
import '../termul/tui_look.dart';
import '../termul/tui_on_colour.dart';
import '../tui.dart';
import '../v2/home_mode.dart' show SidebarSection, SidebarStatus;
import '../v2/machine_picker.dart' show PlaceField;
import '../v2/profile_bar.dart';
import '../v2/shell.dart' show V2Shell;
import '../v2/sidebar_row.dart';

class SetupPreview extends StatefulWidget {
  const SetupPreview({
    super.key,
    required this.look,
    required this.solid,
    required this.tabs,
    required this.machine,
    required this.profile,
  });

  final LookPaint look;
  final bool solid;
  final TabLayout tabs;

  /// What this machine is called, "This Mac".
  final String machine;

  /// The profile as answered so far, for its dot.
  final Profile profile;

  /// The window's own size, scaled to the room there is.
  static const size = Size(880, 540);

  /// How much of the panel's width the window takes.
  static const share = .82;

  @override
  State<SetupPreview> createState() => _SetupPreviewState();
}

class _SetupPreviewState extends State<SetupPreview> {
  static final _api = Color(ProjectColour.given[0]);
  static final _web = Color(ProjectColour.given[1]);

  /// The conversation on show: enough to fill the window.
  static final _entries = <ChatEntry>[
    ChatSaid('Why does the login test fail?', mine: true),
    ChatSaid(
      'The form now says “Wrong email or password”, and the test still looks '
      'for the old message. Running it to check.',
      mine: false,
    ),
    ChatToolRun(
      id: 'preview-run',
      name: 'Bash',
      input: const {'command': 'bun test login'},
    )..result = '1 fail',
    ChatSaid('I updated the test. All **12 tests** pass.', mine: false),
    ChatSaid('Add one for an empty password too.', mine: true),
    ChatSaid('Done. All **13 tests** pass.', mine: false),
  ];

  final _field = FocusNode(debugLabel: 'Preview', canRequestFocus: false);

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  static void _none() {}

  Widget _sidebar(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    Widget agent(
      String name,
      Color colour,
      String state,
      Color dot, {
      bool open = false,
      bool selected = false,
    }) => SidebarRow(
      label: name,
      icon: Icons.auto_awesome,
      colour: colour,
      selected: selected,
      openMark: open,
      subtitle: SidebarStatus(state, dot: dot),
      logName: 'Agent',
      onTap: _none,
    );
    Widget project(String name, Color colour) => SidebarRow(
      label: name,
      icon: Icons.folder_outlined,
      colour: colour,
      logName: 'Project',
      onTap: _none,
    );
    // A picture's buttons have no names: a "Settings" here would pass for the
    // app's own, and say the shell is up.
    Widget spot(IconData icon) =>
        TuiSidebarSpot(icon: icon, tooltip: '', onPressed: _none);
    return SizedBox(
      width: V2Shell.width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 40,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [spot(Icons.search)],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
            child: PlaceField(
              machine: widget.machine,
              workspace: 'shop',
              onHome: _none,
              onTap: _none,
              onMenu: (_) {},
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 8),
                  const SidebarSection(
                    'Projects',
                    add: 'New project',
                    onAdd: _none,
                  ),
                  const SidebarRow(
                    label: 'All projects',
                    icon: Icons.layers_outlined,
                    bold: true,
                    selected: true,
                    logName: 'All projects',
                    onTap: _none,
                  ),
                  project('api', _api),
                  project('web', _web),
                  const Padding(
                    padding: EdgeInsets.fromLTRB(8, 6, 8, 6),
                    child: TuiDivider(),
                  ),
                  const SidebarRow(
                    label: 'New Tab',
                    icon: Icons.add,
                    trailing: SidebarAction(
                      icon: Icons.expand_more,
                      tooltip: 'New tab menu',
                      logName: 'New tab menu',
                      onPressed: _none,
                    ),
                    logName: 'New tab',
                    onTap: _none,
                  ),
                  agent(
                    'Fix the login test',
                    _api,
                    'Running · api',
                    p.green,
                    open: true,
                    selected: true,
                  ),
                  SidebarRow(
                    label: 'bun dev',
                    icon: Icons.terminal,
                    colour: _api,
                    neutral: true,
                    openMark: true,
                    subtitle: const SidebarStatus('Terminal · api'),
                    logName: 'Terminal',
                    onTap: _none,
                  ),
                  const SizedBox(height: 6),
                  agent('Release notes', _web, 'Needs you · web', p.yellow),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(10),
            child: TuiSidebarFoot(
              child: Row(
                children: [
                  spot(Icons.file_download_outlined),
                  Expanded(
                    child: Center(
                      child: ProfileDots(
                        onDelete: (_) async {},
                        picture: [
                          for (final profile in profileStore.profiles)
                            profile.id == widget.profile.id
                                ? widget.profile
                                : profile,
                        ],
                      ),
                    ),
                  ),
                  spot(Icons.settings_outlined),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _page() {
    final horizontal = widget.tabs == TabLayout.horizontal;
    Widget button({bool mirrored = false}) => TuiSidebarSpot(
      icon: Icons.view_sidebar_outlined,
      mirrored: mirrored,
      tooltip: '',
      onPressed: _none,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TabStripPicture(
          key: horizontal ? const ValueKey('setup-preview-tabs') : null,
          sidebarButton: button(mirrored: true),
          panelButton: button(),
          tabs: horizontal
              ? [
                  (
                    icon: Icons.auto_awesome,
                    label: 'Fix the login test',
                    colour: _api,
                    agent: true,
                    selected: true,
                  ),
                  (
                    icon: Icons.terminal,
                    label: 'bun dev',
                    colour: _api,
                    agent: false,
                    selected: false,
                  ),
                ]
              : null,
        ),
        // As a chat scrolled to its end: the newest at the foot.
        Expanded(
          child: ClipRect(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: OverflowBox(
                alignment: Alignment.bottomCenter,
                minHeight: 0,
                maxHeight: double.infinity,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final entry in _entries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: drawAgentEntry(entry, onTapLink: (_, _, _) {}),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: AgentComposer(
            focus: _field,
            folder: 'api',
            machine: widget.machine,
            ring: InfoChip(
              part: InfoChipPart.ring,
              radius: 8,
              listenable: const AlwaysStoppedAnimation(0),
              info: () => const ComposerInfo(
                contextTokens: 46000,
                contextWindow: 200000,
              ),
            ),
            attachments: const SizedBox.shrink(),
            field: TuiInput(
              focusNode: _field,
              framed: false,
              prompt: '',
              hint: 'Message Fix the login test — @ for files, / for commands',
            ),
            lead: const [
              IconButton(
                tooltip: 'Attach a file or picture',
                visualDensity: VisualDensity.compact,
                iconSize: 20,
                onPressed: _none,
                icon: Icon(Icons.add),
              ),
              SizedBox(width: 4),
            ],
            mode: ModeChip(
              radius: 8,
              mode: ChatPermission.acceptEdits,
              onPick: (_) {},
            ),
            model: InfoChip(
              part: InfoChipPart.model,
              radius: 8,
              listenable: const AlwaysStoppedAnimation(0),
              info: () => const ComposerInfo(),
            ),
            end: const [
              SizedBox(width: 4),
              TuiButton(
                label: 'Send',
                logName: 'Agent send',
                icon: Icons.arrow_upward,
                variant: TuiButtonVariant.secondary,
                onPressed: _none,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _window() {
    final look = widget.look;
    return TuiRaised(
      radius: TermulCards.dialogRadius,
      base: true,
      child: TuiLookSurface(
        look: look,
        solid: widget.solid,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TuiOnColour(
              ink: look.ink,
              child: TuiSidebarGround(
                fill: tuiHardestFill(look),
                child: Builder(builder: _sidebar),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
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
    );
  }

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: 'Preview of $appName at work',
    excludeSemantics: true,
    // A picture: nothing in it is reached or pressed.
    child: ExcludeFocus(
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            TuiOnColour(
              ink: widget.look.ink,
              child: const TuiGlass(child: SizedBox.expand()),
            ),
            LayoutBuilder(
              builder: (context, box) {
                const size = SetupPreview.size;
                // Its share of the width, or what the height has room for.
                final width = math.max(
                  0.0,
                  math.min(
                    box.maxWidth * SetupPreview.share,
                    (box.maxHeight - 48) * size.aspectRatio,
                  ),
                );
                return Center(
                  child: SizedBox(
                    width: width,
                    height: width / size.aspectRatio,
                    child: FittedBox(
                      child: SizedBox.fromSize(
                        size: size,
                        // Sized to the window, not to the text size asked for.
                        child: MediaQuery.withNoTextScaling(child: _window()),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    ),
  );
}
