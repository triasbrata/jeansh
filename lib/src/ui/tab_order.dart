import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../telemetry/app_log.dart';
import 'tab_groups.dart';

/// Where a `TabStrip` draws itself. The app keeps it on top; left and right
/// are the old side columns, which [TabLayout.vertical] replaced.
enum TabPosition { top, left, right }

/// How a window lists its open tabs: along the top, or as the sidebar's rows.
/// With no sidebar showing they are along the top (or in a phone's bar)
/// whatever is picked.
enum TabLayout { horizontal, vertical }

/// The app's one choice of [TabLayout], saved for the next start.
class TabLayoutSetting extends ValueNotifier<TabLayout> {
  TabLayoutSetting() : super(TabLayout.horizontal);

  /// The key of the old Top, Left and Right choice, which it takes over.
  static const _key = 'sshbox.tabs.position';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    value = switch (prefs.getString(_key)) {
      'vertical' || 'left' || 'right' => TabLayout.vertical,
      _ => TabLayout.horizontal,
    };
  }

  Future<void> choose(TabLayout layout) async {
    value = layout;
    appLog.add('setting tab layout ${layout.name}');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, layout.name);
  }
}

final tabLayout = TabLayoutSetting();

/// [ids] (the tabs in their natural order) laid out as [order] — stable keys
/// of the tabs, as the user last dragged them — says. A tab [order] does not
/// name, one opened since, goes right after the tab before it in the natural
/// order, so a file stays beside its shell wherever the shell was dragged to.
/// With no [order] the natural order is kept.
List<String> applyTabOrder(
  List<String> ids,
  String Function(String id) keyOf,
  List<String> order,
) {
  if (order.isEmpty) return ids;
  final rank = {for (final (i, key) in order.indexed) key: i};
  final known = ids.where((id) => rank.containsKey(keyOf(id))).toList()
    ..sort((a, b) => rank[keyOf(a)]!.compareTo(rank[keyOf(b)]!));
  final result = [...known];
  String? before;
  for (final id in ids) {
    if (rank.containsKey(keyOf(id))) {
      before = id;
      continue;
    }
    final at = before == null ? 0 : result.indexOf(before) + 1;
    result.insert(at, id);
    before = id;
  }
  return result;
}

/// Keys made unique: a key met again gets `#2`, `#3`… so two tabs with the
/// same stable key (two pages open on one address) keep an order apiece.
Map<String, String> uniqueKeys(Map<String, String> keyOfId) {
  final seen = <String, int>{};
  return {
    for (final e in keyOfId.entries)
      e.key: () {
        final n = seen.update(e.value, (n) => n + 1, ifAbsent: () => 1);
        return n == 1 ? e.value : '${e.value}#$n';
      }(),
  };
}

/// [slots] (a tab's id on its own, or a [TabGroup]) with the slot at [from]
/// moved to the place [to] names, counted in the list as it was; the ids that
/// come out, a group's tabs together in pane order.
List<String> moveSlot(List<Object> slots, int from, int to) {
  final list = [...slots];
  final slot = list.removeAt(from);
  final at = to > from ? to - 1 : to;
  list.insert(at.clamp(0, list.length), slot);
  return [
    for (final s in list)
      if (s is TabGroup) ...s.ids else s as String,
  ];
}
