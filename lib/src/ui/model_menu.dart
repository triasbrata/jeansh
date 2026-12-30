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

/// The name of a picked model, where no session has said what runs: the
/// account's default by its own name where the list says which it is.
String modelLabel(ModelCatalog catalog, String value) =>
    catalog.of(value)?.name ?? unlistedModelName(value) ?? value;

/// The effort to show and to send: the picked level where the model in use
/// takes it, else the one Claude says it applies; null where neither does.
String? effortInUse(ComposerInfo info) {
  final levels = _levels(
    _inUse(info, info.catalog.defaultValue == null ? _none : null),
  );
  for (final level in [info.effort, info.appliedEffort]) {
    if (level != null && levels.contains(level)) return level;
  }
  return null;
}

/// What a new agent on [model] is given of [effort]: none where the model
/// does not take it.
String? startEffort(ModelCatalog catalog, String model, String? effort) =>
    effortInUse(
      ComposerInfo(catalog: catalog, modelAlias: model, effort: effort),
    );

/// The row that takes a pick back where no default is known.
const _none = ClaudeModel(value: ChatModel.defaultAlias, name: 'Default');

List<String> _levels(ClaudeModel? model) =>
    model?.effortLevels ?? ChatEffort.levels;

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
}) {
  OpenedMenu? opened;
  return showComposerPopup<ModelPick>(
    context,
    anchor: anchor,
    width: 264,
    flip: flip,
    fromLeft: fromLeft,
    menu: true,
    builder: (ctx, close) => ListenableBuilder(
      listenable: listenable,
      builder: (ctx, _) {
        final now = info();
        final entries = modelMenuEntries(
          now,
          efforts: efforts,
          // A sheet has no keyboard to pick by.
          digits: MediaQuery.sizeOf(ctx).width >= composerSheetBelow,
          onUltracode: onUltracode,
          opened: opened,
        );
        opened ??= OpenedMenu._of(now, entries);
        return TuiMenuList<ModelPick>(
          // What is learned while it is open moves no row from under the
          // pointer.
          hold: true,
          entries: entries,
          onPick: close,
        );
      },
    ),
  );
}

/// The model rows a menu opened with: what was in use, the row it was ticked
/// on, and whether that row was under More models.
class OpenedMenu {
  OpenedMenu._(this._inUse, this._rows, this._ticked, this._more);

  factory OpenedMenu._of(
    ComposerInfo info,
    List<TuiMenuEntry<ModelPick>> entries,
  ) {
    final rows = <String>{};
    String? ticked;
    var more = false;
    void read(List<TuiMenuEntry<ModelPick>> list, {required bool under}) {
      for (final entry in list.whereType<TuiMenuItem<ModelPick>>()) {
        final row = (entry.key! as ValueKey<String>).value;
        rows.add(row);
        if (entry.checked == true) (ticked, more) = (row, under);
      }
    }

    read(entries, under: false);
    for (final sub in entries.whereType<TuiMenuSubmenu<ModelPick>>()) {
      if (sub.key == const ValueKey('menu-more-models')) {
        read(sub.entries, under: true);
      }
    }
    return OpenedMenu._(_said(info), rows, ticked, more);
  }

  /// What names the model in use: the pick, whatever a turn then ran, else
  /// what Claude reports.
  static (String?, String?, String?) _said(ComposerInfo info) {
    final pick = info.modelAlias;
    return pick != null && pick != ChatModel.defaultAlias
        ? (pick, null, null)
        : (pick, info.modelId, info.modelName);
  }

  final (String?, String?, String?) _inUse;
  final Set<String> _rows;
  final String? _ticked;
  final bool _more;

  /// The row the model in use, [used], stays on while it is what was in use at
  /// the opening: a list that arrives may name it another way, put it under
  /// More models or leave it out, and rows only move at the next opening.
  /// Null where what is in use has changed.
  String? _rowFor(ComposerInfo info, String used) {
    final row = _ticked;
    if (row == null || _said(info) != _inUse) return null;
    // The `Default` of nothing known gives its tick to the row now known.
    final blank = row == 'choice-${ChatModel.defaultAlias}';
    return blank && _rows.contains('choice-$used') ? null : row;
  }
}

/// The menu's rows for what [info] says.
List<TuiMenuEntry<ModelPick>> modelMenuEntries(
  ComposerInfo info, {
  bool efforts = true,
  bool digits = true,
  ValueChanged<bool>? onUltracode,
  OpenedMenu? opened,
}) {
  final catalog = info.catalog;
  // With no default known, a row of its own takes a pick back.
  final none = catalog.defaultValue == null ? _none : null;
  final used = _inUse(info, none);
  final (first, more) = _split(catalog);
  // A pick the list does not have.
  if (used != null && used != none && !catalog.models.contains(used)) {
    first.add(used);
  }

  final kept = used == null ? null : opened?._rowFor(info, used.value);
  final top = [?none, ...first].map((m) => ('choice-${m.value}', m)).toList();
  final rest = more.map((m) => ('choice-${m.value}', m)).toList();
  if (kept != null) {
    final (there, other) = opened!._more ? (rest, top) : (top, rest);
    other.removeWhere((r) => r.$1 == kept);
    final at = there.indexWhere((r) => r.$1 == kept);
    at < 0 ? there.add((kept, used!)) : there[at] = (kept, used!);
  }

  TuiMenuItem<ModelPick> model((String, ClaudeModel) row, int at) {
    final (key, m) = row;
    final isDefault = m.value == catalog.defaultValue;
    // The built-in table has no versions: the one in use says its own.
    final shown = info.shownName;
    final versioned =
        !catalog.reported &&
        identical(m, used) &&
        shown != null &&
        shown.split(' ').first.toLowerCase() == m.value;
    return TuiMenuItem(
      key: ValueKey(key),
      value: (
        effort: false,
        value: isDefault ? ChatModel.defaultAlias : m.value,
      ),
      label: versioned ? shown : m.name,
      enabled: info.canPickModel,
      checked: kept == null ? identical(m, used) : key == kept,
      badge: isDefault ? 'Default' : null,
      badgeIcon: isDefault ? Icons.info_outline : null,
      digit: digits && at < 9 ? at + 1 : null,
    );
  }

  return [
    for (final (i, row) in top.indexed) model(row, i),
    if (efforts && info.canPickEffort) ...[
      const TuiMenuDivider(),
      _effortRow(info, used, onUltracode),
    ],
    if (rest.isNotEmpty) ...[
      const TuiMenuDivider(),
      TuiMenuSubmenu(
        key: const ValueKey('menu-more-models'),
        label: 'More models',
        value: (kept == null ? more.contains(used) : opened!._more)
            ? used!.name
            : null,
        entries: [for (final (i, row) in rest.indexed) model(row, i)],
      ),
    ],
  ];
}

TuiMenuSubmenu<ModelPick> _effortRow(
  ComposerInfo info,
  ClaudeModel? used,
  ValueChanged<bool>? onUltracode,
) {
  final levels = _levels(used);
  final recommended = levels.contains(info.recommendedEffort)
      ? info.recommendedEffort
      : null;
  final current = effortInUse(info) ?? recommended;
  // Nothing to tick where nothing says what the session is on.
  final onDefault = current == null && !info.effortUnknown;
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
    value: current != null
        ? effortName(current)
        : onDefault && levels.isNotEmpty
        ? ChatEffort.defaultLabel
        : null,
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
          checked: onDefault,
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
/// account's default, which is [none] where none is known. A pick the list
/// does not have is a row of its own, never taken for another.
ClaudeModel? _inUse(ComposerInfo info, ClaudeModel? none) {
  final catalog = info.catalog;
  ClaudeModel? find(String name) {
    for (final m in catalog.models) {
      if (m.value == name) return m;
    }
    for (final m in catalog.models) {
      if (m.resolvedModel == name) return m;
    }
    for (final m in catalog.models) {
      final id = m.resolvedModel;
      if (id != null && bareModelId(id) == bareModelId(name)) return m;
    }
    return null;
  }

  final defaults = none ?? catalog.of(ChatModel.defaultAlias);
  final pick = info.modelAlias;
  if (pick == ChatModel.defaultAlias && none != null) return none;
  if (pick != null && pick != ChatModel.defaultAlias) {
    // A window is part of what was picked.
    return (pick.endsWith(']') ? catalog.of(pick) : find(pick)) ??
        ClaudeModel(value: pick, name: unlistedModelName(pick) ?? pick);
  }
  final id = info.modelId ?? info.modelName?.split(' ').first.toLowerCase();
  if (id == null || id == ChatModel.defaultAlias) return defaults;
  // An id that says its window is that window's row. One that does not is the
  // default's model before any other row: a reply never says the window.
  final resolved = defaults?.resolvedModel;
  if (id.endsWith(']')) {
    if (resolved == id) return defaults;
    if (catalog.of(id) case final exact?) return exact;
  }
  if (resolved != null && bareModelId(resolved) == bareModelId(id)) {
    return defaults;
  }
  // The built-in table names families alone.
  final found = find(id) ?? (catalog.reported ? null : catalog.of(_family(id)));
  // A model the list does not have is a row of its own too.
  return found ??
      (ChatModel.sendable(id) == null
          ? null
          : ClaudeModel(value: id, name: unlistedModelName(id) ?? id));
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

/// `opus` for `claude-opus-5-6` or `opus[1m]`.
String? _family(String? id) {
  if (id == null) return null;
  final m = RegExp(r'^claude-([a-z]+)-').firstMatch(id);
  return ChatModel.known(m?.group(1) ?? bareModelId(id));
}
