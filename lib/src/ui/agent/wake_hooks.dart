/// Putting the wake hooks (#569) into a host's ~/.claude/settings.json and
/// taking them out: the question and the doing, one for the agent window and
/// Settings › Agents.
library;

import 'package:flutter/material.dart';

import '../../agent/agent_cli.dart';
import '../../agent/agent_wake_hooks.dart';
import '../toast.dart';
import '../tui.dart';

const _detail =
    'Claude Code looks a message\'s receiver up among running sessions, and '
    'a sleeping agent is none, so the sender is told it does not exist. The '
    'hook runs just before a send, wakes the agent it is for and waits a '
    'moment, so the message arrives. It is a line for SendMessage and one '
    'for ListAgents in settings.json; every other setting stays as it is, '
    'the old file is kept as settings.json.jeansh-bak, and it can be '
    'removed again from the alarm button of the top bar. Messages between '
    'sessions of different permission modes may still be held for approval '
    'by Claude Code.';

/// Why [AgentCli.hookState] could not be answered where the host said nothing
/// better.
const noWakeHooks =
    'This host\'s jeansh-agent has no wake hooks, or its settings.json '
    'is not valid JSON.';

/// Asks before the hooks go into [hostName]'s settings.json, or, when they are
/// [installed], before they come out of it.
Future<bool> confirmWakeHooks(
  BuildContext context, {
  required String hostName,
  required bool installed,
}) => showTuiConfirmDialog(
  context,
  title: 'Wake sleeping agents',
  message: installed
      ? 'The wake hook is in ~/.claude/settings.json on $hostName. Remove it?'
      : 'Add a hook to ~/.claude/settings.json on $hostName so a sleeping '
            'agent wakes up when another Claude session sends it a message?',
  detail: _detail,
  confirmLabel: installed ? 'Remove' : 'Install',
  cancelLabel: installed ? 'Keep it' : 'Not now',
  confirmVariant: installed
      ? TuiButtonVariant.danger
      : TuiButtonVariant.primary,
);

/// Installs or removes the hooks over [cli], remembers it and says how it went
/// in a toast. Gives why it failed, and null when it did not.
Future<String?> changeWakeHooks(
  BuildContext context,
  AgentCli cli,
  String hostId, {
  required bool install,
}) async {
  String? why;
  try {
    if (install) {
      await cli.hookInstall();
    } else {
      await cli.hookUninstall();
    }
    await AgentWakeHooks.remember(hostId, install ? 'installed' : 'declined');
  } on AgentCliException catch (e) {
    why = e.message;
  } catch (_) {
    why = 'The host did not take that.';
  }
  if (context.mounted) {
    showToast(
      context,
      why ??
          (install
              ? 'A sleeping agent now wakes for another session\'s message.'
              : 'The wake hooks are removed from settings.json.'),
      type: why == null ? TuiToastType.info : TuiToastType.warning,
    );
  }
  return why;
}
