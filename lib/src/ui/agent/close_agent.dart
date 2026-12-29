import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_cli.dart';
import '../../agent/agent_workspaces.dart';
import '../../agent/workspace.dart';
import '../../db/ai/db_identity.dart';
import '../termul/tui_dialog.dart';
import '../toast.dart';

/// How long "Closed `<name>`" offers Undo.
const closeUndoFor = Duration(seconds: 6);

/// The last agent closed from any view, so that every agent window drops it
/// from what it has read: it polls the agents' states alone, and would else
/// start again one it still lists.
final closedAgent = ValueNotifier<ClosedAgent?>(null);

/// One close: an object of its own, so that the same agent closed again, after
/// an Undo, is said again.
class ClosedAgent {
  ClosedAgent(this.hostId, this.workspace, this.tab);

  final String hostId;
  final String workspace;
  final String tab;
}

/// Closes the agent [tab] of [workspace]: the one way, for the sidebar's ✕ and
/// menu and for the agent window's. It is stopped and leaves the list on every
/// device; its conversation stays on the host.
///
/// Asked first only where something would be lost, [running] being the jobs the
/// caller knows of beyond what the host lists. Where nothing would, it closes
/// at once and offers Undo. Where the host does not answer, nothing is done.
///
/// [closing] runs once it is going ahead, and [undone] once it is back. False
/// where it was not closed.
Future<bool> closeAgent(
  BuildContext context,
  AgentWorkspaces model, {
  required String hostId,
  required String workspace,
  required AgentTab tab,
  int running = 0,
  VoidCallback? closing,
  VoidCallback? undone,
}) async {
  final cli = model.cli;
  final AgentInfo? info;
  try {
    info = (await cli.agents())
        .where((a) => a.ws == workspace && a.tab == tab.id)
        .firstOrNull;
  } catch (_) {
    if (context.mounted) _cannot(context, tab);
    return false;
  }
  if (!context.mounted) return false;
  final lost = _lost(info, running);
  if (lost.isNotEmpty) {
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Close agent',
      message: 'Close ${tab.name}?',
      detail:
          'It ${_and(lost)}. Closing stops it. Its conversation is '
          'kept.',
      confirmLabel: 'Close',
      cancelLabel: 'Keep it',
    );
    if (!ok || !context.mounted) return false;
  }
  // Its database grants go with it, so an Undo gives them back.
  var grants = const <DbGrant>[];
  if (lost.isEmpty) {
    try {
      grants = (await cli.dbGrants(workspace)).agents[tab.id] ?? const [];
    } catch (_) {
      // A host with no database access has none.
    }
  }
  final project = model.workspaces
      .where((w) => w.id == workspace)
      .firstOrNull
      ?.projectOfTab(tab.id);
  final at = project?.tabs.indexWhere((t) => t.id == tab.id) ?? -1;
  // As it is listed now, which may have been named since it was asked about.
  final was = at < 0 ? tab : project!.tabs[at];
  closing?.call();
  var gone = false;
  try {
    gone = await model.removeTab(workspace, tab.id);
  } catch (_) {}
  if (!gone) {
    final why = model.notice;
    model.notice = null;
    if (context.mounted) {
      showToast(
        context,
        why ?? '${tab.name} could not be closed.',
        type: TuiToastType.warning,
      );
    }
    return false;
  }
  closedAgent.value = ClosedAgent(hostId, workspace, tab.id);
  if (lost.isEmpty && project != null && context.mounted) {
    showToast(
      context,
      'Closed ${was.name}',
      duration: closeUndoFor,
      action: (
        label: 'Undo',
        onPressed: () async {
          // A model of its own: the one that closed may be gone with its view.
          final back = AgentWorkspaces(cli);
          var there = false;
          try {
            there = await back.restoreTab(workspace, project.id, was, at);
            for (final grant in there ? grants : const <DbGrant>[]) {
              await cli.dbGrant(workspace, was.id, grant);
            }
          } catch (_) {}
          back.dispose();
          if (there) {
            undone?.call();
          } else if (context.mounted) {
            showToast(
              context,
              '${was.name} could not be put back.',
              type: TuiToastType.warning,
            );
          }
        },
      ),
    );
  }
  return true;
}

void _cannot(BuildContext context, AgentTab tab) => showToast(
  context,
  '${tab.name} cannot be closed now: the host does not answer.',
  type: TuiToastType.warning,
);

/// What closing an agent the host says [info] of would lose, in words.
List<String> _lost(AgentInfo? info, int running) {
  final up = info?.state == 'running';
  final jobs = [
    running,
    info?.bg ?? 0,
    info?.jobs ?? 0,
  ].reduce((a, b) => a > b ? a : b);
  return [
    if (up && info!.asking > 0)
      'is waiting for your answer'
    else if (up && info!.turn == true)
      'is in the middle of a turn'
    // An older helper on the host does not say.
    else if (up && info!.turn == null)
      'may be in the middle of a turn',
    if (jobs > 0) 'has $jobs ${jobs == 1 ? 'job' : 'jobs'} running',
    if ((info?.cron ?? 0) > 0 || (info?.nextRun ?? 0) > 0) 'has a schedule',
  ];
}

String _and(List<String> parts) => parts.length < 2
    ? parts.single
    : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
