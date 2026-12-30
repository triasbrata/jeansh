import 'package:flutter/widgets.dart';

import '../../agent/agent_permission_rules.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_menu.dart';
import '../v2/menu_sheet.dart';

/// What fits under an entry's words, so that the whole entry is one look. Past
/// either, the rules are listed above the entries that add them, and no entry
/// is reached before the last rule.
const _rowRules = 3;
const _rowLetters = 160;

/// Asks which scope an Allow has: a menu below [anchor], on a phone a sheet.
/// Null when closed. [rules] are what "Always for this project" (in
/// [project]) and "For this agent" would add: every one of them is shown,
/// whole and one a line, so a rule is never added unseen; more than one and
/// the two entries say how many. [withOnce] adds "Allow once" first; a
/// refused call has its own button for that.
Future<AllowScope?> pickAllowScope(
  BuildContext anchor, {
  required List<PermissionRule> rules,
  required String project,
  required bool withOnce,
}) {
  final shown = [for (final r in rules) visibleLine(r.text)].join('\n');
  final long = rules.length > _rowRules || shown.length > _rowLetters;
  final count = rules.length == 1 ? '1 rule' : '${rules.length} rules';
  final note = fileRuleNote(rules);
  TuiMenuItem<AllowScope> adds(AllowScope scope, String where, String log) {
    final head = long || rules.length > 1 ? '$where · $count' : where;
    return TuiMenuItem(
      value: scope,
      label: scope.label,
      line: long ? head : '$head\n$shown',
      lineMono: !long,
      logName: log,
    );
  }

  final entries = <TuiMenuEntry<AllowScope>>[
    if (withOnce)
      TuiMenuItem(
        value: AllowScope.once,
        label: AllowScope.once.label,
        line: 'Only this call',
        logName: 'Agent allow once',
      ),
    if (long) ...[
      if (withOnce) const TuiMenuDivider(),
      const TuiMenuHeader('Rules these add', caps: false),
      TuiMenuText(shown, mono: true),
    ],
    adds(AllowScope.project, visibleLine(project), 'Agent allow project'),
    adds(AllowScope.session, 'Until it stops', 'Agent allow session'),
    // Of the two above.
    if (note != null) TuiMenuText(note),
  ];
  return TermulCards.phone(anchor)
      ? showMenuSheet(anchor, entries)
      : showTuiMenu<AllowScope>(anchor, anchor: anchor, entries: entries);
}
