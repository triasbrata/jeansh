import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../agent/agent_cli.dart';
import '../../agent/agent_draft_store.dart';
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

/// The agents being closed, by host, workspace and id: no second close and no
/// second question for one, while its host is still answering.
final _closing = <(String, String, String)>{};

/// The agents whose close is currently waiting on the host (checking status,
/// reading database grants, stopping, or writing the workspace).
final _closingProgress = ValueNotifier<Set<(String, String, String)>>(const {});
ValueListenable<Set<(String, String, String)>> get closingAgents =>
    _closingProgress;

/// Whether the close of [tab] in [workspace] on [hostId] is waiting on the
/// host right now.
bool isClosingAgent(String hostId, String workspace, String tab) =>
    _closingProgress.value.contains((hostId, workspace, tab));

Future<T> _whileClosing<T>(
  (String, String, String) key,
  Future<T> Function() work,
) async {
  _closingProgress.value = {..._closingProgress.value, key};
  try {
    return await work();
  } finally {
    _closingProgress.value = {
      for (final other in _closingProgress.value)
        if (other != key) other,
    };
  }
}

/// Closes the agent [tab] of [workspace]: the one way, for the sidebar's ✕ and
/// menu and for the agent window's. It is stopped and leaves the list on every
/// device; its conversation stays on the host.
///
/// Asked first only where something would be lost, [running] being the jobs the
/// caller knows of beyond what the host lists, or a message not yet sent. Where
/// nothing on the host would be, Undo is offered. Where the host does not
/// answer, or the agent does not stop, it stays.
///
/// [undone] runs once an Undo has put it back. False where it was not closed.
Future<bool> closeAgent(
  BuildContext context,
  AgentWorkspaces model, {
  required String hostId,
  required String workspace,
  required AgentTab tab,
  int running = 0,
  AgentDraftStore? drafts,
  VoidCallback? undone,
}) async {
  final key = (hostId, workspace, tab.id);
  if (!_closing.add(key)) return false;
  try {
    return await _close(
      context,
      model,
      hostId: hostId,
      workspace: workspace,
      tab: tab,
      running: running,
      drafts: drafts ?? AgentDraftScope.maybeOf(context),
      undone: undone,
    );
  } finally {
    _closing.remove(key);
  }
}

Future<bool> _close(
  BuildContext context,
  AgentWorkspaces model, {
  required String hostId,
  required String workspace,
  required AgentTab tab,
  required int running,
  required AgentDraftStore? drafts,
  required VoidCallback? undone,
}) async {
  final key = (hostId, workspace, tab.id);
  final cli = model.cli;
  Future<AgentInfo?> look() async => (await cli.agents())
      .where((a) => a.ws == workspace && a.tab == tab.id)
      .firstOrNull;
  final AgentInfo? info;
  try {
    info = await _whileClosing(key, look);
  } catch (_) {
    if (context.mounted) _cannot(context, tab);
    return false;
  }
  if (!context.mounted) return false;
  // Read while its box is there: closing takes its views.
  final draft = drafts?.agentDraftForClose(hostId, workspace, tab.id);
  final unsent = drafts?.hasUnsentForAgent(hostId, workspace, tab.id) ?? false;
  // What the host would lose.
  var lost = _lost(info, running);
  Future<bool> ask() => showTuiConfirmDialog(
    context,
    title: 'Close agent',
    message: 'Close ${tab.name}?',
    detail:
        'It ${_and([...lost, if (unsent) 'has a message you have not sent'])}. '
        'Closing stops it. Its conversation is kept.',
    confirmLabel: 'Close',
    cancelLabel: 'Keep it',
  );
  if ((lost.isNotEmpty || unsent) && !await ask()) return false;
  if (!context.mounted) return false;
  // As the host had it when it went, which may have been named or given its
  // conversation since this was read.
  ({AgentTab tab, String project, int at})? was;
  // Null where it was to cut nothing off and the agent is working.
  Future<bool?> remove({required bool ifIdle}) async {
    try {
      return await model.removeTab(
        workspace,
        tab.id,
        ifIdle: ifIdle,
        removed: (t, project, at) => was = (tab: t, project: project, at: at),
      );
    } on AgentCliException catch (e) {
      return e.code == AgentCliException.busy ? null : false;
    } catch (_) {
      return false;
    }
  }

  // Its database grants go with it, so an Undo gives them back.
  var grants = const <DbGrant>[];
  AgentInfo? now;
  // Where the host had nothing to lose, it says in the same step whether a
  // turn has begun since it was looked at.
  var gone = await _whileClosing(key, () async {
    if (lost.isEmpty) {
      try {
        grants = (await cli.dbGrants(workspace)).agents[tab.id] ?? const [];
      } catch (_) {
        // A host with no database access has none.
      }
    }
    final result = await remove(ifIdle: lost.isEmpty);
    if (result == null) {
      try {
        now = await look();
      } catch (_) {}
    }
    return result;
  });
  if (gone == null) {
    lost = _lost(now, running);
    if (lost.isEmpty) lost = ['has started working'];
    if (!context.mounted || !await ask()) return false;
    gone = await _whileClosing(key, () => remove(ifIdle: false));
  }
  if (gone != true) {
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
  drafts?.dropAgent(hostId, workspace, tab.id);
  closedAgent.value = ClosedAgent(hostId, workspace, tab.id);
  if (was case final was? when lost.isEmpty && context.mounted) {
    final name = was.tab.name;
    showToast(
      context,
      'Closed $name',
      duration: closeUndoFor,
      action: (
        label: 'Undo',
        onPressed: () async {
          // A model of its own: the one that closed may be gone with its view.
          final back = AgentWorkspaces(cli);
          var put = TabRestore.gone;
          try {
            put = await back.restoreTab(
              workspace,
              was.project,
              was.tab,
              was.at,
            );
            if (put == TabRestore.back) {
              if (draft != null) {
                drafts?.giveBackAgent((
                  hostId: hostId,
                  workspaceId: workspace,
                  agentId: was.tab.id,
                ), draft);
              }
              for (final grant in grants) {
                await cli.dbGrant(workspace, was.tab.id, grant);
              }
            }
          } catch (_) {}
          back.dispose();
          if (put == TabRestore.back) {
            undone?.call();
          } else if (context.mounted) {
            showToast(
              context,
              put == TabRestore.alreadyOpen
                  ? '$name was not put back: its conversation is open already.'
                  : '$name could not be put back.',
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
  // Every state but these two has a claude, or is getting one.
  final up = info != null && info.state != 'sleeping' && info.state != 'exited';
  final jobs = [
    running,
    info?.bg ?? 0,
    info?.jobs ?? 0,
  ].reduce((a, b) => a > b ? a : b);
  return [
    if (up && info.asking > 0)
      'is waiting for your answer'
    else if (up && info.turn == true)
      'is in the middle of a turn'
    else if (up && info.state == 'waking')
      'is waking up for a message'
    // An older helper on the host does not say.
    else if (up && info.turn == null)
      'may be in the middle of a turn',
    if (jobs > 0) 'has $jobs ${jobs == 1 ? 'job' : 'jobs'} running',
    if ((info?.cron ?? 0) > 0 || (info?.nextRun ?? 0) > 0) 'has a schedule',
  ];
}

String _and(List<String> parts) => parts.length < 2
    ? parts.single
    : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
