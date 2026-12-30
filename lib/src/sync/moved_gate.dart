/// A saved password or key does not go to a place settings sync moved an item
/// to until the person says so. Whoever can write the sync folder can change
/// where a machine or a database connects.
///
/// Sync leaves a note of where each item it moved was before ([noteMoves]), and
/// every connect asks here before it reads a saved secret ([MovedGate.check]).
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/host_repository.dart';
import '../data/secret_store.dart';
import '../db/db_session.dart' show DbConnection;
import '../models/host_profile.dart';
import '../session/dartssh2_transport.dart' show jumpChain;
import '../session/terminal_session.dart';
import 'sync_local.dart' show SharedSyncPrefs, SyncPrefs, databasesKey;

/// The notes, by item: where it connected, where sync moved it, and its name.
/// This device's own, never synced.
const movedKey = 'sshbox.sync.moved';

/// The connect was refused: something on its way was moved by sync.
class MovedException extends SshSessionException {
  const MovedException(super.message);
}

/// A store that has the question asked elsewhere: the one on a connection's
/// isolate, which cannot show it.
abstract interface class AsksAboutMoves implements SecretStore {
  Future<void> askAboutMoves(List<HostProfile> chain);
}

/// [MovedGate.check] for the hosts a connect goes through, jump hosts first.
Future<void> askAboutMoves(SecretStore secrets, List<HostProfile> chain) =>
    secrets is AsksAboutMoves
    ? secrets.askAboutMoves(chain)
    : movedGate.check(secrets, chain: chain);

/// Where a machine connects, by the fields sync may change.
Map<String, Object> placeOfHost(HostProfile host) => {
  'host': host.host,
  'altHost': host.altHost,
  'port': host.port,
  'username': host.username,
  'jumpHostId': host.jumpHostId,
  'authMethod': host.authMethod.name,
};

/// Where a database connects.
Map<String, Object> placeOfDatabase(DbConnection db) => {
  'kind': db.kind.name,
  'hostId': db.hostId,
  'address': db.address,
  'port': db.port,
  'user': db.user,
};

/// Every saved machine (`h:<id>`) and database (`d:<id>`), where each
/// connects and what it is called.
typedef Places = Map<String, ({Map<String, Object?> at, String name})>;

Places placesIn(SyncPrefs prefs) {
  final places = <String, ({Map<String, Object?> at, String name})>{};
  void read(String key, void Function(Map<String, dynamic>) add) {
    try {
      for (final json in jsonDecode(prefs.get(key) as String) as List) {
        try {
          add(json as Map<String, dynamic>);
        } catch (_) {}
      }
    } catch (_) {}
  }

  read(HostRepository.storageKey, (json) {
    final host = HostProfile.fromJson(json);
    places['h:${host.id}'] = (at: placeOfHost(host), name: host.displayName);
  });
  read(databasesKey, (json) {
    final db = DbConnection.fromJson(json);
    places['d:${db.id}'] = (
      at: placeOfDatabase(db),
      name: db.displayName(null),
    );
  });
  return places;
}

Map<String, dynamic> _notes(SyncPrefs prefs) {
  try {
    return jsonDecode(prefs.get(movedKey) as String) as Map<String, dynamic>;
  } catch (_) {
    return {};
  }
}

bool _same(Object? a, Object? b) =>
    a is Map && b is Map ? mapEquals(a, b) : a == null && b == null;

/// After sync wrote, with [before] read just ahead of it: keeps where each
/// item it moved connected. Null where there is nothing to keep.
///
/// Several moves keep the first place; going back to it drops the note. An item
/// sync removed keeps one too: its secrets stay here, and it may come back
/// somewhere else.
Future<void>? noteMoves(SyncPrefs prefs, Places before) {
  final after = placesIn(prefs);
  final notes = _notes(prefs);
  var changed = false;
  for (final id in {...before.keys, ...after.keys}) {
    final was = before[id];
    final now = after[id];
    if (was != null && now != null && _same(was.at, now.at)) continue;
    final note = notes[id] as Map<String, dynamic>?;
    // An item new to this device has no secret here.
    if (was == null && note == null) continue;
    // A change by hand since the note was made starts it over.
    final old = note != null && (was == null || _same(note['new'], was.at))
        ? note['old']
        : was!.at;
    changed = true;
    if (now != null && _same(now.at, old)) {
      notes.remove(id);
    } else {
      notes[id] = {'old': old, 'new': now?.at, 'name': (now ?? was)!.name};
    }
  }
  return changed ? prefs.set(movedKey, jsonEncode(notes)) : null;
}

/// The one question every connect goes through before it reads a saved secret.
class MovedGate {
  MovedGate({Future<SyncPrefs> Function()? prefs})
    : _load =
          prefs ??
          (() async => SharedSyncPrefs(await SharedPreferences.getInstance()));

  final Future<SyncPrefs> Function() _load;

  /// Puts the question to the person: true for "Use it". Set by the app; with
  /// none, a moved item is refused.
  Future<bool> Function(String message)? ask;

  /// The questions on screen, so one move is asked about once however many
  /// connects meet it.
  final _asking = <String, Future<bool>>{};

  /// The settings, or null with no store to read: sync wrote no note then.
  Future<SyncPrefs?> _prefs() async {
    try {
      return await _load();
    } catch (_) {
      return null;
    }
  }

  Future<SyncPrefs?> _noted() async {
    final prefs = await _prefs();
    return prefs == null || _notes(prefs).isEmpty ? null : prefs;
  }

  /// Lets a connect through [chain] (jump hosts first) and, for a database,
  /// [db] go ahead, or throws [MovedException]. Call it before anything saved
  /// is read. With [quiet], for a connect nobody opened, nothing is asked.
  ///
  /// A moved item is asked about only where this connect would read a secret
  /// saved here for it, or for what is reached through it — or, with
  /// [asking], where one is about to be typed for it.
  Future<void> check(
    SecretStore secrets, {
    List<HostProfile> chain = const [],
    DbConnection? db,
    bool quiet = false,
    bool asking = false,
  }) async {
    final prefs = await _noted();
    if (prefs == null) return;
    for (var i = 0; i < chain.length; i++) {
      await _item(
        prefs,
        secrets,
        id: 'h:${chain[i].id}',
        to: placeOfHost(chain[i]),
        hosts: chain.sublist(i),
        db: db,
        quiet: quiet,
        asking: asking,
      );
    }
    if (db != null) {
      await _item(
        prefs,
        secrets,
        id: 'd:${db.id}',
        to: placeOfDatabase(db),
        hosts: const [],
        db: db,
        quiet: quiet,
        asking: asking,
      );
    }
  }

  /// [check] for one machine, its jump hosts found here.
  Future<void> checkHost(
    SecretStore secrets,
    HostProfile host, {
    bool quiet = false,
  }) async {
    if (await _noted() == null) return;
    await check(
      secrets,
      chain: [
        if (host.jumpHostId.isNotEmpty)
          ...jumpChain(host, await HostRepository(secrets).load()),
        host,
      ],
      quiet: quiet,
    );
  }

  /// [check] for a database, its machine and that one's jump hosts found here.
  Future<void> checkDatabase(
    SecretStore secrets,
    DbConnection db, {
    bool quiet = false,
  }) async {
    if (await _noted() == null) return;
    var chain = <HostProfile>[];
    if (!db.direct) {
      final hosts = await HostRepository(secrets).load();
      final host = hosts.where((h) => h.id == db.hostId).firstOrNull;
      if (host != null) chain = [...jumpChain(host, hosts), host];
    }
    await check(secrets, chain: chain, db: db, quiet: quiet);
  }

  /// A duplicate takes its original's secrets along, so its question too.
  Future<void> copy(HostProfile from, HostProfile to) async {
    final prefs = await _noted();
    if (prefs == null) return;
    final notes = _notes(prefs);
    final note = notes['h:${from.id}'] as Map<String, dynamic>?;
    if (note == null || !_same(note['new'], placeOfHost(from))) return;
    notes['h:${to.id}'] = {
      ...note,
      'new': placeOfHost(to),
      'name': to.displayName,
    };
    await prefs.set(movedKey, jsonEncode(notes));
  }

  Future<void> _item(
    SyncPrefs prefs,
    SecretStore secrets, {
    required String id,
    required Map<String, Object> to,
    required List<HostProfile> hosts,
    required DbConnection? db,
    required bool quiet,
    required bool asking,
  }) async {
    final note = _notes(prefs)[id] as Map<String, dynamic>?;
    if (note == null) return;
    final places = placesIn(prefs);
    final saved = places[id];
    final old = note['old'];
    // Changed by hand on this device, or back where it was: nothing to ask.
    if (saved != null &&
        (!_same(saved.at, note['new']) || _same(saved.at, old))) {
      await _put(prefs, id, null);
      return;
    }
    if (old is! Map || _same(to, old)) return;
    if (!asking && !await _holds(secrets, hosts, db)) return;

    final name = '${note['name']}';
    final was = old.cast<String, Object?>();
    if (quiet ||
        !await _answer(
          '$id ${jsonEncode(to)}',
          '$name was changed on another Mac. It used to connect to '
              '${_describe(was, to, places)}, now to '
              '${_describe(to, was, places)}. '
              '${asking ? 'Connect there?' : 'Use the saved password there?'}',
        )) {
      throw MovedException(
        'Not connected: $name was changed on another Mac. Open it to choose '
        'whether to use the saved password.',
      );
    }
    // Read again: sync may have moved it on while the question was up. What
    // was allowed is this place and no other.
    final now = placesIn(prefs)[id];
    await _put(
      prefs,
      id,
      now != null && _same(now.at, to)
          ? null
          : {'old': to, 'new': now?.at, 'name': name},
    );
  }

  Future<void> _put(SyncPrefs prefs, String id, Map<String, Object?>? note) {
    final notes = _notes(prefs);
    if (note == null) {
      notes.remove(id);
    } else {
      notes[id] = note;
    }
    return prefs.set(movedKey, jsonEncode(notes));
  }

  Future<bool> _answer(String key, String message) =>
      _asking[key] ??= _tell(message).whenComplete(() {
        _asking.remove(key);
      });

  Future<bool> _tell(String message) async {
    try {
      return await ask?.call(message) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Whether a secret saved here would be read for [hosts] or [db], asked
  /// without reading it. A store that cannot say counts as holding one.
  Future<bool> _holds(
    SecretStore secrets,
    List<HostProfile> hosts,
    DbConnection? db,
  ) async {
    final keys = [
      for (final host in hosts)
        ?switch (host.authMethod) {
          SshAuthMethod.password => SecretKeys.password(host.id),
          SshAuthMethod.privateKey => SecretKeys.privateKey(host.id),
          _ => null,
        },
      if (db != null) DbConnection.passwordKey(db.id),
    ];
    final Object store = secrets;
    for (final key in keys) {
      if (store is! SecretPresence || await store.has(key)) return true;
    }
    return false;
  }

  /// [at] as the question says it; [other] is what it is compared with.
  String _describe(
    Map<String, Object?> at,
    Map<String, Object?> other,
    Places places,
  ) {
    String machine(Object? id) => places['h:$id']?.name ?? 'another machine';
    if (at['host'] case final String host) {
      final user = '${at['username']}';
      return [
        '${user.isEmpty ? '' : '$user@'}$host:${at['port']}',
        if ('${at['altHost']}'.isNotEmpty) '(or ${at['altHost']})',
        if ('${at['jumpHostId']}'.isNotEmpty)
          'through ${machine(at['jumpHostId'])}',
        if (at['authMethod'] != other['authMethod'])
          switch (at['authMethod']) {
            'password' => 'with a password',
            'privateKey' => 'with a key',
            _ => 'with Tailscale',
          },
      ].join(' ');
    }
    final user = '${at['user']}';
    return [
      if (at['kind'] != other['kind']) '${at['kind']}',
      '${user.isEmpty ? '' : '$user@'}${at['address']}:${at['port']}',
      '${at['hostId']}'.isEmpty
          ? 'from this Mac'
          : 'through ${machine(at['hostId'])}',
    ].join(' ');
  }
}

/// The app's own gate.
final movedGate = MovedGate();
