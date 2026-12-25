import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../telemetry/app_log.dart' show appLog;
import '../db_session.dart' show DbAiAccess;

/// What Settings › Database says agents may do with databases, on this device:
/// one answer for every host, and a host's own where it has one. A database's
/// own Never, in its editor, wins over both.
class DbAiPolicy extends ChangeNotifier {
  static const _defaultKey = 'sshbox.db.aiDefault';
  static const _hostsKey = 'sshbox.db.aiHosts';

  DbAiAccess _general = DbAiAccess.ask;
  Map<String, DbAiAccess> _hosts = const {};

  /// The answer for a host with none of its own.
  DbAiAccess get general => _general;

  /// The answer for the databases reached through host [hostId].
  DbAiAccess of(String hostId) => _hosts[hostId] ?? _general;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _general = _read(prefs.getString(_defaultKey)) ?? DbAiAccess.ask;
    final hosts = <String, DbAiAccess>{};
    try {
      final saved = jsonDecode(prefs.getString(_hostsKey) ?? '{}');
      if (saved is Map<String, dynamic>) {
        for (final e in saved.entries) {
          // Something that is not an answer is taken for the careful one.
          hosts[e.key] = _read(e.value) ?? DbAiAccess.never;
        }
      }
    } on FormatException {
      // Unreadable: nothing of a host's own is known.
    }
    _hosts = hosts;
    // No notifying: the bridge reads this while listing, and would be told
    // to list again. Only a pick here is a change.
  }

  static DbAiAccess? _read(Object? value) => switch (value) {
    'ask' => DbAiAccess.ask,
    'never' => DbAiAccess.never,
    _ => null,
  };

  Future<void> setGeneral(DbAiAccess access) async {
    _general = access;
    appLog.add('setting ai database access ${access.name}');
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_defaultKey, access.name);
  }

  Future<void> setHost(String hostId, DbAiAccess access) async {
    _hosts = {..._hosts, hostId: access};
    appLog.add('setting ai database access of a host ${access.name}');
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _hostsKey,
      jsonEncode({for (final e in _hosts.entries) e.key: e.value.name}),
    );
  }
}

/// The app's one, read before the bridge lists its connections.
final dbAiPolicy = DbAiPolicy();
