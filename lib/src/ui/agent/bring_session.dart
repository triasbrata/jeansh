import 'package:flutter/material.dart';

import '../../agent/agent_import.dart';
import '../../agent/agent_workspaces.dart';
import '../tui.dart';

/// Taking a plain Claude Code session over into Wren (#1147): asked first
/// whenever it runs, read again right before it is stopped, and every refusal
/// and failure said. Gives the new agent; null where nothing was brought in.
Future<({String ws, String tab})?> bringSession(
  BuildContext context,
  AgentWorkspaces model, {

  /// The agent the session is known to, which asks.
  required String wsId,
  required String tabId,

  /// The name the other agent knows the session by.
  required String name,
  required String host,

  /// Told when the takeover starts and when it ends, the questions not
  /// counted.
  ValueChanged<bool>? onWorking,
}) async {
  Future<BringCheck?> look() async {
    try {
      return await model.checkBring(wsId, tabId, name);
    } catch (_) {
      return null;
    }
  }

  Future<void> say(String title, String message, [Object? why]) async {
    if (!context.mounted) return;
    await showTuiNoticeDialog(
      context,
      title: title,
      message: message,
      detail: why == null ? null : '$why',
    );
  }

  const notIn = 'Not brought in';
  BringCheck seen;
  try {
    seen = await model.checkBring(wsId, tabId, name);
  } catch (e) {
    await say(notIn, 'The host could not be asked. Nothing was stopped.', e);
    return null;
  }
  while (context.mounted) {
    if (!seen.ready) {
      await say(
        'Bring into Wren',
        seen.why.isEmpty ? 'Wren runs it already.' : seen.why,
      );
      return null;
    }
    var check = seen;
    var stop = false, force = false;
    if (seen.asks) {
      if (!context.mounted ||
          !await _ask(context, seen, name: name, host: host)) {
        return null;
      }
      // Read again right before stopping: a turn may have begun meanwhile.
      final now = await look();
      if (now == null) {
        await say(notIn, 'The host could not be asked. Nothing was stopped.');
        return null;
      }
      if (!now.ready || now.moreThan(seen)) {
        seen = now;
        continue;
      }
      check = now;
      stop = now.stops;
      force = stop && now.session!.busy && seen.session!.busy;
    }
    try {
      onWorking?.call(true);
      return await model.bringIn(
        wsId,
        tabId,
        name,
        check,
        stop: stop,
        force: force,
      );
    } catch (e) {
      onWorking?.call(false);
      final after = await look();
      final live = after?.session?.live ?? false;
      // It changed between the last look and the stop: asked again.
      if (after != null &&
          after.state == BringState.ready &&
          live &&
          (!stop || after.session!.busy && !force)) {
        seen = after;
        continue;
      }
      await say(notIn, switch (after) {
        null when stop =>
          '"$name" may have been stopped where it ran. Look at it on $host '
              'before you run it again.',
        null => 'Nothing was stopped.',
        BringCheck(state: BringState.inWren) =>
          'Wren runs "$name" already: look for it in the sidebar.',
        BringCheck(state: BringState.unlisted) =>
          '"$name" runs in Wren, but no workspace lists it. Choose Bring into '
              'Wren again to add it.',
        _ when live => '"$name" still runs where it was.',
        _ when stop =>
          '"$name" was stopped where it ran, but is not in Wren. Its '
              'conversation is kept: choose Bring into Wren again to go on.',
        _ => '"$name" is as it was.',
      }, e);
      return null;
    }
  }
  return null;
}

/// The question before a takeover, Cancel being its default.
Future<bool> _ask(
  BuildContext context,
  BringCheck check, {
  required String name,
  required String host,
}) {
  final s = check.session!;
  final busy = check.stops && s.busy, blocked = check.stops && s.blocked;
  final where = check.workspace.isEmpty
      ? ''
      : ' of the workspace ${check.workspace}';
  return showTuiConfirmDialog(
    context,
    title: 'Bring into Wren',
    message: 'Bring "$name" into Wren?',
    detail: [
      if (check.state == BringState.unlisted)
        'Wren runs it already, but no workspace lists it. Nothing is stopped.'
      else if (s.live)
        'It is running on $host. It is stopped where it runs now, and goes '
            'on in Wren with the same conversation.'
      else
        'It goes on in Wren with the same conversation.',
      if (busy)
        'It is in the middle of a turn: the work in progress is cut off.'
      else if (check.stops)
        'A turn begun at this very moment is cut off too.',
      if (blocked) 'A question it is waiting on is lost.',
      if (check.renamed) 'Claude Code lists this session as "${s.title}".',
      if (check.addsProject)
        'Adds the project ${check.project}$where, for ${s.cwd}.'
      else if (check.restores)
        'Brings back the archived project ${check.project}$where.'
      else
        'It goes into the project ${check.project}$where.',
    ].join('\n'),
    confirmLabel: busy
        ? 'Cut it off and bring it in'
        : check.stops
        ? 'Stop and bring in'
        : 'Bring it in',
    confirmVariant: busy || blocked
        ? TuiButtonVariant.danger
        : TuiButtonVariant.primary,
    cancelDefault: true,
  );
}
