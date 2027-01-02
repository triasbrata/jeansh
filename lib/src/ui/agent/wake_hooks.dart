/// Putting the wake hooks (#569) into a host's ~/.claude/settings.json and
/// taking them out: the question and the doing, for Settings › Agents and the
/// workspace menu.
library;

import 'package:flutter/material.dart';

import '../../agent/agent_cli.dart';
import '../../agent/agent_wake_hooks.dart';
import '../toast.dart';
import '../tui.dart';

const _detail =
    'Claude Code looks a message\'s receiver up among running sessions, and '
    'a sleeping agent is none, so the sender is told it does not exist. The '
    'hook runs just before SendMessage and ListAgents, wakes the agent it '
    'is for and waits a moment, so the message arrives. Messages between '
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
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierColor: TermulCards.scrim(TermulThemeData.page(context).palette),
    builder: (ctx) =>
        _WakeHooksDialog(hostName: hostName, installed: installed),
  );
  return result ?? false;
}

class _WakeHooksDialog extends StatefulWidget {
  const _WakeHooksDialog({required this.hostName, required this.installed});

  final String hostName;
  final bool installed;

  @override
  State<_WakeHooksDialog> createState() => _WakeHooksDialogState();
}

class _WakeHooksDialogState extends State<_WakeHooksDialog> {
  bool _showDetails = false;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final body = TermulCards.body(p);
    final question = widget.installed
        ? 'The wake hook is in ~/.claude/settings.json on ${widget.hostName}. '
              'Remove it?'
        : 'Add a hook to ~/.claude/settings.json on ${widget.hostName} so a '
              'sleeping agent wakes up when another Claude session sends it a '
              'message?';
    final summary = widget.installed
        ? 'Removes two lines from ~/.claude/settings.json; other settings '
              'stay as they are. Add it again in Settings › Agents or the '
              'workspace menu.'
        : 'Adds two lines to ~/.claude/settings.json (backup: '
              'settings.json.jeansh-bak). Remove it in Settings › Agents or '
              'the workspace menu.';
    return TuiDialog(
      title: 'Wake sleeping agents',
      actions: [
        TuiButton(
          label: widget.installed ? 'Keep it' : 'Not now',
          variant: TuiButtonVariant.secondary,
          onPressed: () => Navigator.pop(context, false),
        ),
        TuiButton(
          label: widget.installed ? 'Remove' : 'Install',
          variant: widget.installed
              ? TuiButtonVariant.danger
              : TuiButtonVariant.primary,
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
      child: TuiDialogScroll(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(question, style: body),
            const SizedBox(height: TermulCards.titleGap),
            Text(summary, style: body),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TuiButton(
                label: _showDetails ? 'Hide details' : 'Details',
                variant: TuiButtonVariant.link,
                size: TuiButtonSize.small,
                logName: _showDetails ? 'Hide wake details' : 'Wake details',
                onPressed: () => setState(() => _showDetails = !_showDetails),
              ),
            ),
            if (_showDetails) ...[
              const SizedBox(height: 6),
              const TuiText(_detail, tone: TuiTextTone.muted),
            ],
          ],
        ),
      ),
    );
  }
}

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
