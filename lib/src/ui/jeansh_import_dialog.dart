// Import from Jeansh (#1246): where from, which kinds, and what came. Settings
// and the first start's setup open it.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_name.dart';
import '../sync/jeansh_import.dart';
import '../sync/reload_synced.dart';
import '../sync/settings_sync.dart';
import '../sync/sync_keys.dart';
import '../sync/sync_local.dart' show SharedSyncPrefs;
import 'tui.dart';

/// Set while an import looks, reads or writes, with no dialog up: the entry
/// points show it, and a second press does nothing.
final jeanshBusy = ValueNotifier(false);

Future<T> _busy<T>(Future<T> work) async {
  jeanshBusy.value = true;
  try {
    return await work;
  } finally {
    jeanshBusy.value = false;
  }
}

/// Every stored key an import may write.
final _synced = {
  for (final MapEntry(:key, :value) in syncKeys.entries)
    if (value != null) key,
};

/// Runs the import over [context]. The stored keys it wrote, or null when
/// nothing was imported.
Future<Set<String>?> showJeanshImport(BuildContext context) async {
  if (jeanshBusy.value) return null;
  Future<void> notice(String title, String message) async {
    if (!context.mounted) return;
    await showTuiNoticeDialog(context, title: title, message: message);
  }

  // The same reload settings sync has, with the app's list of hosts.
  Future<void> reload(Set<String> keys) =>
      settingsSync.onApplied?.call(keys) ?? reloadSynced(keys, hosts: () {});

  JeanshSettings? found;
  var broken = false;
  try {
    found = await _busy(JeanshSettings.onThisMac());
  } on JeanshRefusal {
    broken = true;
  }
  if (!context.mounted) return null;
  final fromFile = await _whereFrom(
    context,
    found: found != null,
    broken: broken,
  );
  if (fromFile == null) return null;
  try {
    var settings = found;
    if (fromFile) {
      settings = await _busy(() async {
        final path = await jeanshSource.pickFile();
        return path == null ? null : JeanshSettings.fromFile(path);
      }());
    }
    if (settings == null || !context.mounted) return null;
    final picked = await _which(context, settings);
    if (picked == null) return null;
    final prefs = await SharedPreferences.getInstance();
    Map<String, String> stored() => {
      for (final key in _synced) key: jsonEncode(prefs.get(key)),
    };
    final before = stored();
    final ImportResult result;
    try {
      result = await _busy(() async {
        final result = await importJeansh(
          settings!,
          picked,
          SharedSyncPrefs(prefs),
        );
        await reload(result.keys);
        return result;
      }());
    } on JeanshWriteFailure {
      // What is shown is what is stored.
      await prefs.reload();
      await reload(_synced);
      await notice(
        'Import did not finish',
        'Not everything could be saved, so part of the import is missing.',
      );
      final after = stored();
      return {
        for (final key in _synced)
          if (after[key] != before[key]) key,
      };
    }
    await notice('Imported from Jeansh', jeanshSummary(result));
    return result.keys;
  } on JeanshRefusal catch (refusal) {
    await notice('Nothing was imported', refusal.message);
    return null;
  }
}

/// True for a file, false for Jeansh here, null to leave.
Future<bool?> _whereFrom(
  BuildContext context, {
  required bool found,
  required bool broken,
}) => showDialog<bool>(
  context: context,
  builder: (context) => TuiDialog(
    title: 'Import from Jeansh',
    message: broken
        ? 'Jeansh is on this Mac, but its settings are damaged or too '
              'large to import.'
        : 'Adds its profiles, machines, databases and settings to '
              '$appName. Nothing in Jeansh changes.',
    detail:
        'From another Mac: copy '
        '~/Library/Preferences/$jeanshDomain.plist here, then pick it.',
    actions: [
      TuiButton(
        label: 'Cancel',
        variant: TuiButtonVariant.secondary,
        focusable: true,
        onPressed: () => Navigator.pop(context),
      ),
      TuiButton(
        label: 'From a file…',
        logName: 'Import from a file',
        variant: found ? TuiButtonVariant.secondary : TuiButtonVariant.primary,
        focusable: true,
        autofocus: !found,
        onPressed: () => Navigator.pop(context, true),
      ),
      if (found)
        TuiButton(
          label: 'Jeansh on this Mac',
          logName: 'Import from this Mac',
          focusable: true,
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
        ),
    ],
  ),
);

const _kinds = {
  ImportKind.profiles: 'Profiles',
  ImportKind.machines: 'Machines',
  ImportKind.databases: 'Databases',
  ImportKind.queries: 'Favorite queries',
  ImportKind.appearance: 'Appearance',
  ImportKind.shortcuts: 'Shortcuts',
};

/// The kinds there are any of, each with its count and all on.
Future<Set<ImportKind>?> _which(BuildContext context, JeanshSettings settings) {
  final picked = {
    for (final kind in ImportKind.values)
      if (settings.count(kind) > 0) kind,
  };
  final offered = picked.toList();
  return showDialog<Set<ImportKind>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => TuiDialog(
        title: 'What to import',
        message: 'What is already here stays as it is.',
        actions: [
          TuiButton(
            label: 'Cancel',
            variant: TuiButtonVariant.secondary,
            focusable: true,
            onPressed: () => Navigator.pop(context),
          ),
          TuiButton(
            label: 'Import',
            logName: 'Import picked',
            focusable: true,
            autofocus: true,
            onPressed: picked.isEmpty
                ? null
                : () => Navigator.pop(context, picked),
          ),
        ],
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final kind in offered)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: TuiCheckbox(
                    label:
                        '${_kinds[kind]} · ${settings.count(kind)}'
                        '${kind == ImportKind.appearance || kind == ImportKind.shortcuts ? ' · replaces the ones here' : ''}',
                    value: picked.contains(kind),
                    onChanged: (on) => setState(
                      () => on! ? picked.add(kind) : picked.remove(kind),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

String _count(int n, String one, [String? many]) =>
    '$n ${n == 1 ? one : many ?? '${one}s'}';

String _list(Map<ImportKind, int> of) {
  final parts = [
    for (final (kind, one, many) in const [
      (ImportKind.profiles, 'profile', null),
      (ImportKind.machines, 'machine', null),
      (ImportKind.databases, 'database', null),
      (ImportKind.queries, 'favorite query', 'favorite queries'),
      (ImportKind.appearance, 'appearance setting', null),
      (ImportKind.shortcuts, 'shortcut setting', null),
    ])
      if (of[kind]! > 0) _count(of[kind]!, one, many),
  ];
  return parts.length < 2
      ? parts.join()
      : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
}

/// What an import did, a line each.
String jeanshSummary(ImportResult result) {
  final added = _list(result.added);
  final brought = _list(result.brought);
  final ask = _list({
    for (final kind in ImportKind.values) kind: 0,
    ImportKind.machines: result.askMachines,
    ImportKind.databases: result.askDatabases,
  });
  return [
    added.isEmpty ? 'Nothing new to add.' : 'Imported $added.',
    if (brought.isNotEmpty)
      'That includes $brought you did not pick, which the rest needs.',
    if (result.alreadyHere > 0)
      '${_count(result.alreadyHere, 'item')} already here, kept as before.',
    if (result.leftOut > 0)
      '${_count(result.leftOut, 'item')} left out: not valid here, or in need '
          'of one that is missing.',
    if (result.back == 1)
      '1 of these machines was deleted before, so it is back.'
    else if (result.back > 1)
      '${result.back} of these machines were deleted before, so they are back.',
    if (result.filesElsewhere == 1)
      '1 database is a file on the other Mac, so it stays there.',
    if (result.filesElsewhere > 1)
      '${result.filesElsewhere} databases are files on the other Mac, so they '
          'stay there.',
    if (ask.isNotEmpty)
      'No passwords or keys come over. Enter them again for $ask: edit each '
          'before you connect.',
    'Agents and workspaces live on each machine, so they show up with it.',
  ].join('\n\n');
}
