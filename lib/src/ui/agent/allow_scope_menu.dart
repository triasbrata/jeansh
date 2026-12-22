import 'package:flutter/widgets.dart';

import '../../agent/agent_permission_rules.dart';
import '../termul/tui_button.dart';
import '../termul/tui_menu.dart';

/// Opens the menu of scopes an Allow may have, below [anchor], and says which
/// the person picked, or null when they closed it. [rules] are what "This
/// agent" and "Always in this project" would add: shown in the menu, so a rule
/// is never added unseen. [withOnce] adds "Once" first, for a refused call,
/// where it is a choice; on a card plain Allow is already once.
Future<AllowScope?> pickAllowScope(
  BuildContext anchor, {
  required List<PermissionRule> rules,
  required bool withOnce,
}) {
  var shown = rules.map((r) => r.text).join(', ');
  if (shown.length > 70) shown = '${shown.substring(0, 70)}…';
  return showTuiMenu<AllowScope>(
    anchor,
    anchor: anchor,
    minWidth: 220,
    entries: [
      if (withOnce)
        TuiMenuItem(
          value: AllowScope.once,
          label: AllowScope.once.label,
          logName: 'Agent allow once',
        ),
      TuiMenuItem(
        value: AllowScope.session,
        label: AllowScope.session.label,
        logName: 'Agent allow session',
      ),
      TuiMenuItem(
        value: AllowScope.project,
        label: AllowScope.project.label,
        logName: 'Agent allow project',
      ),
      const TuiMenuDivider(),
      TuiMenuItem(
        value: AllowScope.once,
        label: 'Adds $shown',
        enabled: false,
      ),
    ],
  );
}

/// The button on a refused tool row: "Allow and retry", which opens the scopes
/// and hands back the one picked.
class AllowRetryButton extends StatelessWidget {
  const AllowRetryButton({
    super.key,
    required this.rules,
    required this.onPick,
  });

  final List<PermissionRule> rules;
  final void Function(AllowScope scope) onPick;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (context) => TuiButton(
      label: 'Allow and retry',
      logName: 'Agent allow retry',
      onPressed: () async {
        final scope = await pickAllowScope(
          context,
          rules: rules,
          withOnce: true,
        );
        if (scope != null) onPick(scope);
      },
    ),
  );
}
