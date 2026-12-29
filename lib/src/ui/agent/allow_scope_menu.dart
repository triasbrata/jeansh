import 'package:flutter/widgets.dart';

import '../../agent/agent_permission_rules.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_menu.dart';
import '../v2/menu_sheet.dart';

/// Asks which scope an Allow has: a menu below [anchor], on a phone a sheet.
/// Null when closed. [rules] are what "Always for this project" (in
/// [project]) and "For this agent" would add: each row shows every one of
/// them, whole and one a line, so a rule is never added unseen. [withOnce]
/// adds "Allow once" first; a refused call has its own button for that.
Future<AllowScope?> pickAllowScope(
  BuildContext anchor, {
  required List<PermissionRule> rules,
  required String project,
  required bool withOnce,
}) {
  final shown = [for (final r in rules) visibleLine(r.text)].join('\n');
  final entries = [
    if (withOnce)
      TuiMenuItem(
        value: AllowScope.once,
        label: AllowScope.once.label,
        note: 'Only this call',
        logName: 'Agent allow once',
      ),
    TuiMenuItem(
      value: AllowScope.project,
      label: AllowScope.project.label,
      note: '${visibleLine(project)}\n$shown',
      noteMono: true,
      logName: 'Agent allow project',
    ),
    TuiMenuItem(
      value: AllowScope.session,
      label: AllowScope.session.label,
      note: 'Until it stops\n$shown',
      noteMono: true,
      logName: 'Agent allow session',
    ),
  ];
  return TermulCards.phone(anchor)
      ? showMenuSheet(anchor, entries)
      : showTuiMenu<AllowScope>(anchor, anchor: anchor, entries: entries);
}
