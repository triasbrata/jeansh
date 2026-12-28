import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/outbox.dart';
import '../models/host_profile.dart';
import '../models/os_info.dart';
import 'draft_store.dart';
import 'profile_store.dart';
import 'secret_store.dart';

/// Persists the non-secret half of a host profile. The matching secrets live
/// in [SecretStore]; deleting a host clears both.
class HostRepository {
  HostRepository(this._secrets);

  /// Public for `PortForwards.load`, which reads what hosts kept before the
  /// Port forwarding page from here.
  static const storageKey = 'sshbox.hosts.v1';

  final SecretStore _secrets;

  /// Counts the saves, so what lists hosts outside Home reads them again.
  final ValueNotifier<int> changes = ValueNotifier(0);

  /// The same for every repository there is, for what has none of the app's.
  static final ValueNotifier<int> saves = ValueNotifier(0);

  Future<List<HostProfile>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return [];

    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(HostProfile.fromJson)
          .toList();
    } on FormatException {
      // A corrupt blob should cost the user their host list, not the app.
      return [];
    }
  }

  /// The hosts of the profile showing: what a list draws. A lookup by id
  /// uses [load], a tab or a link being able to name any profile's host.
  Future<List<HostProfile>> inProfile([String? profileId]) async => [
    for (final host in await load())
      if (host.profile == (profileId ?? profileStore.activeId)) host,
  ];

  Future<void> _persist(List<HostProfile> hosts) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      storageKey,
      jsonEncode(hosts.map((host) => host.toJson()).toList()),
    );
    changes.value++;
    saves.value++;
  }

  /// Inserts, or replaces in place so the list order stays stable while editing.
  /// A new host joins the profile showing; a saved one stays in its own.
  Future<List<HostProfile>> upsert(HostProfile host) async {
    final hosts = await load();
    final index = hosts.indexWhere((existing) => existing.id == host.id);
    if (index >= 0) {
      hosts[index] = host.copyWith(
        profileId: host.profileId ?? hosts[index].profileId,
      );
    } else {
      hosts.add(host.copyWith(profileId: host.profileId ?? profileStore.stamp));
    }
    await _persist(hosts);
    return hosts;
  }

  /// Saves what a host said it runs, and says whether that changed anything:
  /// a reconnect to the same machine writes nothing.
  Future<bool> saveOs(String hostId, OsInfo os) async {
    final hosts = await load();
    final index = hosts.indexWhere((host) => host.id == hostId);
    if (index < 0 || hosts[index].os == os) return false;
    hosts[index] = hosts[index].copyWith(os: os);
    await _persist(hosts);
    return true;
  }

  /// Saves a MAC found for the host by auto discovery, with the date, and
  /// says whether that changed anything. A host set to a typed one keeps it.
  Future<bool> saveFoundMac(String hostId, String mac, DateTime when) async {
    final hosts = await load();
    final index = hosts.indexWhere((host) => host.id == hostId);
    if (index < 0 || !hosts[index].wolAuto || hosts[index].wolMac == mac) {
      return false;
    }
    hosts[index] = hosts[index].copyWith(
      wolMac: mac,
      wolFound: when.toUtc().toIso8601String().substring(0, 10),
    );
    await _persist(hosts);
    return true;
  }

  /// Writes the folder [hostId]'s file tree opens at, and returns the profile
  /// as saved. The profile is read back from storage rather than taken from a
  /// session: writing the session's copy would undo anything edited since.
  Future<HostProfile> saveFileRoot(String hostId, String root) async {
    final hosts = await load();
    final index = hosts.indexWhere((host) => host.id == hostId);
    if (index < 0) throw StateError('This host is no longer saved.');
    hosts[index] = hosts[index].copyWith(fileRoot: root);
    await _persist(hosts);
    return hosts[index];
  }

  Future<List<HostProfile>> delete(String hostId) async {
    final hosts = await load();
    hosts.removeWhere((host) => host.id == hostId);
    await _persist(hosts);
    await _secrets.purgeHost(hostId);
    await DraftStore.purgeLegacy(hostId);
    // What was kept unsent for the host's chats goes with it.
    await OutboxStore.shared.deleteHost(hostId);
    return hosts;
  }
}
