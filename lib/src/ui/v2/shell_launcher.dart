import 'package:flutter/material.dart';

import '../../agent/agent_cli.dart';
import '../../agent/agent_focus.dart';
import '../../agent/agent_install.dart' show agentConsent;
import '../../agent/agent_search.dart' show AgentRecent;
import '../../models/host_profile.dart';
import '../agent/agent_launcher.dart';
import 'home_store.dart';

/// ⌘T / Ctrl+T and "New agent" in the main window: the launcher over whatever
/// shows, on [host], the sidebar's. A host with no workspace gets the setup
/// card instead, and one not connected is connected first, as for the
/// sidebar's own changes.
///
/// Returns what was picked, for the host's agent view to carry out; null when
/// nothing was.
Future<AgentFocus?> launchFromShell(
  BuildContext context,
  HomeStore home,
  HostProfile host, {
  String? project,
  (String ws, String tab)? current,
}) async {
  await home.load();
  if (!context.mounted || home.host?.id != host.id) return null;
  // Connected first where there is a workspace to open over, or may be one:
  // the agent is there and the host was never read.
  final may =
      home.workspace != null ||
      (agentConsent.installedVersion(host.id) != null &&
          !home.knownEmpty(host.id));
  if (may && (!await home.ensureConnected(context) || !context.mounted)) {
    return null;
  }
  final ws = home.workspace;
  if (ws == null) {
    await home.createWorkspaceFor(context, host, onlyIfNone: true);
    return null;
  }
  final link = home.linkTo(host.id);
  final open = link?.open;
  if (link == null || open == null) return null;
  if (home.projects.isEmpty) {
    await home.addProject(context);
    return null;
  }
  final choice = await showHostLauncher(
    context,
    run: link.run,
    cli: AgentCli(link.run, device: link.device),
    open: open,
    recent: AgentRecent(host.id),
    workspaces: () => home.workspaces,
    status: (ws, tab) =>
        home.agentOn(host.id, ws, tab).status?.label.toLowerCase() ?? '',
    projects: home.projects,
    colours: {
      for (final p in home.projects)
        p.id: ?home.projectColourOf(host.id, ws, p.id)?.picked,
    },
    project:
        home.projects.where((p) => p.id == project).firstOrNull ?? home.project,
    openers: true,
    // Asked each time: a reconnect is another link, with files of its own.
    files: () => home.linkTo(host.id)?.browser,
    machine: host.displayName,
    current: current,
  );
  return choice == null ? null : AgentFocus(workspace: ws.id, launch: choice);
}
