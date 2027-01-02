/// Settings › Sync (macOS only): keeps chosen kinds in sync through iCloud
/// Drive using [SettingsSync]. Passwords, keys, trust and local paths never
/// leave this Mac.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../sync/settings_sync.dart';
import 'settings_index.dart';
import 'settings_rows.dart';
import 'tui.dart';

/// Display metadata for each [SyncKind], in the order the page lists them.
const _kinds = <({SyncKind kind, String id, String title, String subtitle})>[
  (
    kind: SyncKind.profiles,
    id: 'sync.profiles',
    title: 'Profiles',
    subtitle: 'Names, colours, looks and order.',
  ),
  (
    kind: SyncKind.machines,
    id: 'sync.machines',
    title: 'Machines',
    subtitle:
        'Names, addresses, logins and settings. No passwords, keys or port '
        'forwarding.',
  ),
  (
    kind: SyncKind.appearance,
    id: 'sync.appearance',
    title: 'Appearance and terminal',
    subtitle:
        'Theme, fonts, sizes, terminal colours, cursor, scrollback and tab '
        'layout.',
  ),
  (
    kind: SyncKind.shortcuts,
    id: 'sync.shortcuts',
    title: 'Keyboard shortcuts',
    subtitle:
        'Key bar, link key and Enter sends. Custom keys that type text stay '
        'here.',
  ),
  (
    kind: SyncKind.databases,
    id: 'sync.databases',
    title: 'Databases',
    subtitle:
        'Connections and saved queries. No passwords, trust or local SQLite '
        'files.',
  ),
];

/// Settings › Sync section.
class SyncSection extends StatefulWidget {
  const SyncSection({super.key, this.sync, this.now});

  /// Defaults to the app's [settingsSync].
  final SettingsSync? sync;

  /// Defaults to [DateTime.now]; injectable for deterministic relative times.
  final DateTime Function()? now;

  @override
  State<SyncSection> createState() => _SyncSectionState();
}

class _SyncSectionState extends State<SyncSection> {
  bool _syncing = false;
  bool _toggling = false;

  SettingsSync get _sync => widget.sync ?? settingsSync;
  DateTime get _now => (widget.now ?? DateTime.now)();

  Future<void> _setOn(bool value) async {
    if (_toggling) return;
    setState(() => _toggling = true);
    try {
      await _sync.setOn(value);
    } finally {
      if (mounted) setState(() => _toggling = false);
    }
  }

  Future<void> _syncNow() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      await _sync.syncNow();
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _removeDevice(BuildContext context, SyncDevice device) async {
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Remove ${device.name}?',
      message:
          'Its file will be removed from iCloud Drive. Its changes stay here, '
          'and it comes back if that Mac syncs again.',
      confirmLabel: 'Remove',
      confirmVariant: TuiButtonVariant.danger,
      cancelDefault: true,
    );
    if (ok && mounted) await _sync.forgetDevice(device.id);
  }

  String _statusLine(SettingsSync sync) {
    if (!sync.available) return 'Not available on this Mac.';
    if (!sync.on) return 'Off';
    if (_syncing) return 'Syncing…';
    final at = sync.lastSync;
    if (at == null) return 'Not synced yet';
    return 'Last synced ${_formatTime(at, _now)}';
  }

  String _deviceLine(DateTime? at) {
    if (at == null) return 'Not synced yet';
    return 'Last synced ${_formatTime(at, _now)}';
  }

  @override
  Widget build(BuildContext context) {
    final sync = _sync;
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final unavailable = sync.unavailable;
        final error = sync.lastError;
        final canToggle = !_toggling && (sync.available || sync.on);
        final canSync = sync.on && sync.available && !_syncing;
        final canToggleKinds = sync.on && sync.available;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (unavailable != null) ...[
              TuiNotice(
                tone: TuiNoticeTone.warning,
                icon: Icons.cloud_off_outlined,
                title: 'iCloud Drive is unavailable',
                detail: unavailable,
              ),
              const SizedBox(height: 12),
            ],
            if (error != null && error != unavailable) ...[
              TuiNotice(
                tone: TuiNoticeTone.warning,
                icon: Icons.warning_amber_outlined,
                title: 'Sync problem',
                detail: error,
              ),
              const SizedBox(height: 12),
            ],
            const TuiNotice(
              icon: Icons.lock_outline,
              title: 'Passwords and keys are never synced',
              detail:
                  'Secrets, trusted host keys, local paths and open tabs stay '
                  'on this Mac. Machines and databases that arrive ask for '
                  'their password or key.',
            ),
            const SizedBox(height: 4),
            SettingAnchor(
              id: 'sync.icloud',
              child: SettingRow(
                title: 'Sync with iCloud',
                subtitle: _statusLine(sync),
                control: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.end,
                  children: [
                    TuiButton(
                      label: _syncing ? 'Syncing…' : 'Sync now',
                      logName: 'Sync now',
                      variant: TuiButtonVariant.secondary,
                      leading: _syncing ? const TuiSpinner(size: 12) : null,
                      onPressed: canSync ? () => unawaited(_syncNow()) : null,
                    ),
                    TuiSwitch(
                      semanticLabel: 'Sync with iCloud',
                      logName: 'Sync with iCloud',
                      value: sync.on,
                      onChanged: canToggle ? (v) => unawaited(_setOn(v)) : null,
                    ),
                  ],
                ),
              ),
            ),
            for (final item in _kinds)
              SettingAnchor(
                id: item.id,
                child: SettingRow(
                  title: item.title,
                  subtitle: item.subtitle,
                  control: TuiSwitch(
                    semanticLabel: item.title,
                    logName: 'Sync ${item.kind.name}',
                    value: sync.kinds.contains(item.kind),
                    onChanged: canToggleKinds
                        ? (v) => unawaited(sync.setKind(item.kind, v))
                        : null,
                  ),
                ),
              ),
            SettingAnchor(
              id: 'sync.devices',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingRow(
                    title: 'Devices',
                    subtitle: sync.devices.isNotEmpty
                        ? 'Macs that have synced with this iCloud Drive folder.'
                        : sync.on
                        ? 'No devices seen yet.'
                        : 'Turn on Sync with iCloud to see your Macs.',
                  ),
                  for (final device in sync.devices)
                    SettingRow(
                      key: ValueKey('sync-device:${device.id}'),
                      title: device.name,
                      subtitle: _deviceLine(device.at),
                      control: device.self
                          ? const TuiBadge(label: 'This Mac')
                          : TuiButton(
                              label: 'Remove',
                              logName: 'Remove sync device',
                              variant: TuiButtonVariant.secondary,
                              onPressed: () =>
                                  unawaited(_removeDevice(context, device)),
                            ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Human-friendly relative timestamp for sync status and devices.
String _formatTime(DateTime at, DateTime now) {
  final diff = now.difference(at);
  if (diff.isNegative || diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes == 1) return '1 minute ago';
  if (diff.inMinutes < 60) return '${diff.inMinutes} minutes ago';
  if (diff.inHours == 1) return '1 hour ago';
  if (diff.inHours < 24) return '${diff.inHours} hours ago';
  if (diff.inDays == 1) return 'yesterday';
  if (diff.inDays < 7) return '${diff.inDays} days ago';
  final m = at.month.toString().padLeft(2, '0');
  final d = at.day.toString().padLeft(2, '0');
  return '${at.year}-$m-$d';
}
