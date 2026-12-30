// The model and effort menu (#1174), as the Claude app draws it: a row a model,
// then Effort and More models, each a second menu. The message box, the
// launcher and Settings all open this one, made of the shared menu's parts.

import 'package:flutter/material.dart';

import '../chat/claude_chat.dart' show ChatEffort, ChatModel;
import '../chat/claude_models.dart';
import 'composer_chips.dart';
import 'tui.dart';

/// What the menu gives back: a model for `setModel`, `default` being no pick,
/// or an effort level, null being no pick.
typedef ModelPick = ({bool effort, String? value});

const _sentence =
    'Higher effort means more thorough responses, but takes longer and uses '
    'your limits faster.';

/// The level as the menu names it.
String effortName(String level) => switch (level) {
  'xhigh' => 'Extra',
  _ => '${level[0].toUpperCase()}${level.substring(1)}',
};

/// The name of a picked model, where no session has said what runs.
String modelLabel(ModelCatalog catalog, String value) =>
    value == ChatModel.defaultAlias
    ? 'Default'
    : catalog.of(value)?.name ?? ChatModel.shortName(value) ?? value;

/// Opens the menu over [anchor], or as a sheet on a phone. [listenable] redraws
/// it while it is open with what [info] then says: a pick made elsewhere, the
/// list or the Ultracode state arriving. [efforts] false leaves Effort out.
Future<ModelPick?> showModelMenu(
  BuildContext context, {
  required BuildContext anchor,
  required Listenable listenable,
  required ComposerInfo Function() info,
  bool efforts = true,
  ValueChanged<bool>? onUltracode,
  bool flip = false,
  bool fromLeft = false,
}) => showComposerPopup<ModelPick>(
  context,
  anchor: anchor,
  width: 264,
  flip: flip,
  fromLeft: fromLeft,
  menu: true,
  builder: (ctx, close) => ListenableBuilder(
    listenable: listenable,
    builder: (ctx, _) => TuiMenuList<ModelPick>(
      entries: modelMenuEntries(
        info(),
        efforts: efforts,
        // A sheet has no keyboard to pick by.
        digits: MediaQuery.sizeOf(ctx).width >= composerSheetBelow,
        onUltracode: onUltracode,
      ),
      onPick: close,
    ),
  ),
);

/// The menu's rows for what [info] says.
List<TuiMenuEntry<ModelPick>> modelMenuEntries(
  ComposerInfo info, {
  bool efforts = true,
  bool digits = true,
  ValueChanged<bool>? onUltracode,
}) {
  final catalog = info.catalog;
  // With no default known, a row of its own takes a pick back.
  final none = catalog.defaultValue == null
      ? const ClaudeModel(value: ChatModel.defaultAlias, name: 'Default')
      : null;
  final used = _inUse(info, none);
  final (first, more) = _split(catalog);

  TuiMenuItem<ModelPick> model(ClaudeModel m, int at) {
    final isDefault = m.value == catalog.defaultValue;
    // The built-in table has no versions: the one in use says its own.
    final shown = info.shownName;
    final versioned =
        !catalog.reported &&
        identical(m, used) &&
        shown != null &&
        shown.split(' ').first.toLowerCase() == m.value;
    return TuiMenuItem(
      key: ValueKey('choice-${m.value}'),
      value: (
        effort: false,
        value: isDefault ? ChatModel.defaultAlias : m.value,
      ),
      label: versioned ? shown : m.name,
      enabled: info.canPickModel,
      checked: identical(m, used),
      badge: isDefault ? 'Default' : null,
      badgeIcon: isDefault ? Icons.info_outline : null,
      digit: digits && at < 9 ? at + 1 : null,
    );
  }

  return [
    for (final (i, m) in [?none, ...first].indexed) model(m, i),
    if (efforts && info.canPickEffort) ...[
      const TuiMenuDivider(),
      _effortRow(info, used, onUltracode),
    ],
    if (more.isNotEmpty) ...[
      const TuiMenuDivider(),
      TuiMenuSubmenu(
        key: const ValueKey('menu-more-models'),
        label: 'More models',
        value: more.contains(used) ? used!.name : null,
        entries: [for (final (i, m) in more.indexed) model(m, i)],
      ),
    ],
  ];
}

TuiMenuSubmenu<ModelPick> _effortRow(
  ComposerInfo info,
  ClaudeModel? used,
  ValueChanged<bool>? onUltracode,
) {
  final levels = used?.effortLevels ?? ChatEffort.levels;
  final recommended = levels.contains(info.recommendedEffort)
      ? info.recommendedEffort
      : null;
  final current = info.effort ?? recommended;
  final ultracode = info.ultracode;

  TuiMenuItem<ModelPick> level(String level) {
    final advised = level == recommended;
    final costly = level == 'max' && !advised;
    return TuiMenuItem(
      key: ValueKey('effort-$level'),
      // The one Claude uses by itself is picked by picking none.
      value: (effort: true, value: advised ? null : level),
      label: effortName(level),
      checked: level == current,
      badge: advised
          ? 'Recommended'
          : costly
          ? '5× or more usage'
          : null,
      badgeTone: costly ? TuiTextTone.yellow : TuiTextTone.muted,
      badgeIcon: costly ? Icons.warning_amber_rounded : null,
    );
  }

  return TuiMenuSubmenu(
    key: const ValueKey('menu-effort'),
    label: 'Effort',
    value: levels.isEmpty
        ? null
        : current == null
        ? ChatEffort.defaultLabel
        : effortName(current),
    enabled: levels.isNotEmpty,
    line: levels.isEmpty ? '${used!.name} takes no effort setting' : null,
    width: 300,
    entries: [
      const TuiMenuText(_sentence),
      // With no recommended level known, a row of its own takes a pick back.
      if (recommended == null)
        TuiMenuItem(
          key: const ValueKey('effort-default'),
          value: (effort: true, value: null),
          label: ChatEffort.defaultLabel,
          checked: info.effort == null,
        ),
      for (final l in levels) level(l),
      if (ultracode != null && onUltracode != null) ...[
        const TuiMenuDivider(),
        TuiMenuSwitch(
          key: const ValueKey('ultracode-switch'),
          label: 'Ultracode',
          line: 'Big coding tasks. Claude plans and runs the workflow.',
          on: ultracode,
          onChanged: onUltracode,
        ),
      ],
    ],
  );
}

/// The row of the model in use: the pick, else what Claude reports, else the
/// account's default, which is [none] where none is known.
ClaudeModel? _inUse(ComposerInfo info, ClaudeModel? none) {
  final catalog = info.catalog;
  ClaudeModel? find(String name) {
    for (final m in catalog.models) {
      if (m.value == name) return m;
    }
    for (final m in catalog.models) {
      final id = m.resolvedModel;
      if (id != null && _bare(id) == _bare(name)) return m;
    }
    // The built-in table names families alone.
    return catalog.reported ? null : catalog.of(_family(name));
  }

  final defaults = none ?? catalog.of(ChatModel.defaultAlias);
  final pick = info.modelAlias;
  if (pick == ChatModel.defaultAlias && none != null) return none;
  if (pick != null && pick != ChatModel.defaultAlias) return find(pick);
  final id = info.modelId ?? info.modelName?.split(' ').first.toLowerCase();
  if (id == null || id == ChatModel.defaultAlias) return defaults;
  final resolved = defaults?.resolvedModel;
  if (resolved != null && _bare(resolved) == _bare(id)) return defaults;
  return find(id);
}

/// The first menu's models, one of each family and the account's default, and
/// the rest: older ones, 1M contexts and any past the fourth.
(List<ClaudeModel>, List<ClaudeModel>) _split(ModelCatalog catalog) {
  final first = <ClaudeModel>[];
  final more = <ClaudeModel>[];
  final families = <String>{};
  for (final m in catalog.models) {
    final family = _family(m.resolvedModel) ?? _family(m.value) ?? m.value;
    final wide =
        m.value.endsWith(']') || (m.resolvedModel?.endsWith(']') ?? false);
    final isDefault = m.value == catalog.defaultValue;
    if (isDefault ||
        !wide && families.length < 4 && !families.contains(family)) {
      first.add(m);
      if (!wide) families.add(family);
    } else {
      more.add(m);
    }
  }
  return (first, more);
}

/// An id without its date and window: `claude-haiku-5-5-20261001[1m]`.
String _bare(String id) => id.replaceFirst(RegExp(r'(-\d{8})?(\[\w+\])?$'), '');

/// `opus` for `claude-opus-5-6` or `opus[1m]`.
String? _family(String? id) {
  if (id == null) return null;
  final m = RegExp(r'^claude-([a-z]+)-').firstMatch(id);
  return ChatModel.known(m?.group(1) ?? _bare(id));
}
