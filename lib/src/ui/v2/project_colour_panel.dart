import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/workspace.dart';
import '../../app_name.dart';
import '../../data/profile_store.dart';
import '../../models/project_colour.dart';
import '../settings_page.dart' show reduceTransparency;
import '../termul/tui_look.dart';
import '../termul/tui_look_panel.dart';
import '../termul/tui_on_colour.dart';
import '../termul/tui_popover.dart';
import '../termul/tui_text.dart';
import 'home_store.dart';
import 'sidebar_row.dart';

/// "Colour…" of a project's menu: the profile's colour panel beside the row of
/// [row], one dot and no grain, and under it the row as the sidebar will show
/// it. What is picked is kept as the drag ends.
Future<void> pickProjectColour(
  BuildContext row,
  HomeStore store,
  String hostId,
  String wsId,
  AgentProject project,
) async {
  // The row may be gone by the time the host answers; its sidebar stays.
  final sidebar = Navigator.of(row).context;
  final box = row.findRenderObject()! as RenderBox;
  final rowAt = box.localToGlobal(Offset.zero);
  final at = rowAt + Offset(box.size.width + 8, 0);
  final onLook = TuiSidebarGround.maybeOf(row) != null;
  if (!await store.ensureConnected(row)) return;
  final ws = store.workspace;
  if (!sidebar.mounted || ws == null || ws.id != wsId) return;
  final colour = store.projectColourOf(hostId, ws, project.id);
  if (colour == null) return;
  await showTuiPopover<void>(
    sidebar,
    at: at,
    width: TuiLookPanel.width,
    framed: false,
    builder: (_) => _ProjectColourPanel(
      store: store,
      hostId: hostId,
      name: project.name,
      start: colour,
      onLook: onLook,
      rowAt: rowAt,
      onPicked: (picked) => unawaited(
        store.setProjectColour(sidebar, hostId, wsId, project.id, picked),
      ),
    ),
  );
}

class _ProjectColourPanel extends StatefulWidget {
  const _ProjectColourPanel({
    required this.store,
    required this.hostId,
    required this.name,
    required this.start,
    required this.onLook,
    required this.rowAt,
    required this.onPicked,
  });

  final HomeStore store;
  final String hostId;
  final String name;
  final ProjectColour start;

  /// Whether the sidebar stands on the profile's look.
  final bool onLook;

  /// Where the row stands in the window.
  final Offset rowAt;

  final ValueChanged<ProjectColour> onPicked;

  @override
  State<_ProjectColourPanel> createState() => _ProjectColourPanelState();
}

class _ProjectColourPanelState extends State<_ProjectColourPanel> {
  late var _look = widget.start.look;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) => TuiLookPanel(
      texture: false,
      oneColour: true,
      look: _look,
      onChanged: (look) => setState(() => _look = look),
      onChangeEnd: (look) {
        setState(() => _look = look);
        widget.onPicked(ProjectColour.of(look));
      },
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          TuiSidebarPreview(
            look: widget.onLook
                ? lookPaint(
                    profileStore.active.look,
                    Theme.of(context).brightness,
                  )
                : null,
            solid: reduceTransparency.value,
            at: widget.rowAt,
            child: SidebarRow(
              label: widget.name,
              icon: Icons.folder_outlined,
              colour: ProjectColour.of(_look).picked,
            ),
          ),
          if (widget.store.coloursLost(widget.hostId))
            const TuiText(
              'jeansh-agent on this host is older: the colour lasts until '
              'you close $appName.',
              tone: TuiTextTone.dim,
              size: 11,
            ),
        ],
      ),
    ),
  );
}
