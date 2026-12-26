import 'dart:async';

import 'package:flutter/material.dart';

import '../data/host_repository.dart';
import '../data/known_host_store.dart';
import '../data/secret_store.dart';
import '../models/host_profile.dart';
import '../platform.dart';
import '../session/session_manager.dart';
import 'connect_sheet.dart';
import 'host_edit_page.dart';
import 'terminal_page.dart' show openUrl;
import 'tui.dart';

/// A new host's secrets while it is not saved: what [commit] writes to the
/// real store with the host, and what is dropped with it otherwise. Once
/// committed, it is the real store.
class DraftSecrets implements SecretStore {
  DraftSecrets(this._real);

  final SecretStore _real;
  final _draft = <String, String>{};
  bool _committed = false;

  bool get committed => _committed;

  /// Saves [host] and everything written for it so far.
  Future<void> commit(HostRepository repository, HostProfile host) async {
    if (_committed) return;
    _committed = true;
    await repository.upsert(host);
    for (final MapEntry(:key, :value) in _draft.entries) {
      await _real.write(key, value);
    }
    _draft.clear();
  }

  @override
  Future<String?> read(String key) async =>
      _draft[key] ?? await _real.read(key);

  @override
  Future<void> write(String key, String? value) async {
    if (_committed) return _real.write(key, value);
    if (value == null) {
      _draft.remove(key);
    } else {
      _draft[key] = value;
    }
  }

  @override
  Future<void> purgeHost(String hostId) async {
    for (final key in SecretKeys.allFor(hostId)) {
      _draft.remove(key);
    }
    if (_committed) await _real.purgeHost(hostId);
  }
}

/// "Add host": the editor, then the connect that says whether the host is
/// kept. Nothing is saved until the user trusts the host's key, the host
/// comes up, or they say to save it without connecting; refusing its key, or
/// giving up before that, leaves nothing behind.
///
/// [open] shows a saved host as a card's tap does, for an Agent mode host,
/// whose window makes a connection of its own. [transport] is a test's, as
/// [SessionManager.create] takes one.
Future<void> addHostAndConnect(
  BuildContext context, {
  required HostRepository repository,
  required SecretStore secrets,
  required SessionManager sessions,
  required Future<void> Function(String hostId) open,
  TransportMaker? transport,
}) async {
  final drafted = DraftSecrets(secrets);
  HostProfile? host;
  while (true) {
    if (!context.mounted) break;
    host = await showHostEditor(
      context,
      HostEditPage(
        repository: repository,
        secrets: drafted,
        existing: host,
        notifyKeys: sessions.notifyKeys,
        connects: true,
      ),
    );
    if (host == null || !context.mounted) break;
    final added = host;
    Future<void> keep() => drafted.commit(repository, added);
    // An Agent mode host has no tab of its own: the connection here only
    // settles its key and its sign-in, and its window makes the next.
    final session = sessions.create(
      added,
      transport: transport,
      filesOnly: added.agentMode,
    );
    if (!context.mounted) break;
    final end = await connectNewHost(
      context,
      session,
      secrets: drafted,
      keep: keep,
      inTab: (url) {
        sessions.add(session);
        if (isDesktop) {
          unawaited(openUrl(context, url));
        } else {
          sessions.openWeb(session.id, url);
        }
      },
    );
    switch (end) {
      case NewHostEnd.up:
        await keep();
        // One sent to sign in has its tab already.
        if (sessions.sessions.contains(session)) return;
        if (added.agentMode) {
          session.dispose();
          await open(added.id);
        } else {
          sessions.add(session);
        }
        return;
      case NewHostEnd.save:
        await keep();
        session.dispose();
        return;
      case NewHostEnd.edit:
        session.dispose();
        if (!drafted.committed) continue;
        // Saved already, so this is an edit of it.
        if (!context.mounted) return;
        await showHostEditor(
          context,
          HostEditPage(
            repository: repository,
            secrets: secrets,
            existing: added,
            notifyKeys: sessions.notifyKeys,
            onSaved: sessions.updateHost,
          ),
        );
        return;
      case NewHostEnd.drop:
        session.dispose();
        if (!drafted.committed) break;
        return;
    }
    break;
  }
  // Given up with nothing saved: the connects may have asked for a push key.
  if (host != null && !drafted.committed) {
    unawaited(sessions.notifyKeys?.revoke(host.id));
    await secrets.purgeHost(host.id);
  }
}

/// "Delete host…": asks, then removes [host] with its sessions, secrets and
/// push key, and offers to forget its host key too. True when it went.
Future<bool> deleteHost(
  BuildContext context, {
  required HostRepository repository,
  required SessionManager sessions,
  required HostProfile host,
}) async {
  final confirmed = await showTuiConfirmDialog(
    context,
    title: 'Delete host',
    message: 'Delete ${host.displayName}?',
    detail:
        'Every open session for this host is closed, its saved password or '
        'private key is removed from the device keystore, and its '
        'notification key is revoked.',
    confirmLabel: 'Delete',
    cancelLabel: 'Cancel',
  );
  if (confirmed != true) return false;
  await sessions.closeHost(host.id);
  // Not waited for: the relay may be slow or out of reach. The key goes to
  // no host from now on either way, and waits to be revoked until the
  // relay confirms.
  unawaited(sessions.notifyKeys?.revoke(host.id));
  final remaining = await repository.delete(host.id);
  // Another profile's host at the same address has pins of its own.
  if (context.mounted) {
    await _offerToForgetKeys(context, host, [
      for (final other in remaining)
        if (other.profile == host.profile) other,
    ]);
  }
  return true;
}

Future<void> _offerToForgetKeys(
  BuildContext context,
  HostProfile host,
  List<HostProfile> remaining,
) async {
  final store = KnownHostStore(host.profile);
  final pins = [
    for (final pin in await store.pinsFor(host))
      if (!remaining.any(
        (other) => other.port == pin.port && other.addresses.contains(pin.host),
      ))
        pin,
  ];
  if (pins.isEmpty || !context.mounted) return;
  final addresses = {for (final pin in pins) pin.host}.join(', ');
  final forget = await showTuiConfirmDialog(
    context,
    title: 'Known host',
    message: 'Forget its host key too?',
    detail:
        'The key of $addresses is still trusted. Forgetting it makes a '
        'new host at that address ask again; keeping it warns you if '
        'whatever answers there ever shows a different key.',
    confirmLabel: 'Forget',
    cancelLabel: 'Keep',
  );
  if (forget != true) return;
  for (final pin in {for (final pin in pins) (pin.host, pin.port)}) {
    await store.forget(pin.$1, pin.$2);
  }
}
