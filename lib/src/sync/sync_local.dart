/// This device's side of settings sync: what of each stored key is sent (an
/// allow list of fields), what is accepted from the folder, and how what
/// arrives is written back. Nothing not named here ever leaves or arrives.
library;

import 'dart:convert';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm2/xterm.dart' show TerminalCursorType;

import '../data/host_repository.dart';
import '../data/profile_store.dart';
import '../db/db_session.dart';
import '../db/history/favorite_queries.dart';
import '../db/history/mongo_query_history.dart';
import '../db/safety/safety_settings.dart';
import '../models/host_profile.dart';
import '../terminal_prefs.dart' show TerminalScrollbackSetting;
import '../ui/key_bar.dart' show parseKeyCombo;
import '../ui/settings_page.dart'
    show LinkModifier, UiFont, customKeyPrefix, maxFontSize, minFontSize;
import '../ui/tab_order.dart' show TabLayout, TabPosition;
import '../ui/text_size.dart' show UiTextSize;
import 'sync_doc.dart';
import 'sync_keys.dart';

const databasesKey = 'sshbox.databases.v1';
const _forwardsKey = 'sshbox.forwards.v1';
const _keyBarKey = 'sshbox.keyBar.v1';
const _order = '#order';

/// The stored settings, as sync reads and writes them. A [set] is seen by the
/// next [get] at once.
abstract class SyncPrefs {
  Object? get(String key);

  /// Null removes [key].
  Future<void> set(String key, Object? value);
}

class SharedSyncPrefs implements SyncPrefs {
  SharedSyncPrefs(this.prefs);

  final SharedPreferences prefs;

  @override
  Object? get(String key) => prefs.get(key);

  @override
  Future<void> set(String key, Object? value) => switch (value) {
    null => prefs.remove(key),
    final bool v => prefs.setBool(key, v),
    final int v => prefs.setInt(key, v),
    final double v => prefs.setDouble(key, v),
    final List<String> v => prefs.setStringList(key, v),
    final v => prefs.setString(key, v as String),
  };
}

typedef SyncValues = Map<String, Object?>;

// What a value from the folder has to be. A check gives the value back, or
// [_bad].

const Object _bad = Object();
typedef _Check = Object? Function(Object? v);

final _control = RegExp(r'[\x00-\x1f\x7f]');
final _controlButLines = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');
final _idChars = RegExp(r'^[A-Za-z0-9_:-][A-Za-z0-9_.:-]{0,63}$');

bool _isId(Object? v) => v is String && _idChars.hasMatch(v);

_Check _str(int max, {bool blank = true, bool lines = false}) =>
    (v) =>
        v is String &&
            v.length <= max &&
            (blank || v.isNotEmpty) &&
            !(lines ? _controlButLines : _control).hasMatch(v)
        ? v
        : _bad;

/// A host name or address: no spaces either.
Object? _address(Object? v) =>
    v is String &&
        v.isNotEmpty &&
        v.length <= 255 &&
        !_control.hasMatch(v) &&
        !v.contains(' ')
    ? v
    : _bad;

_Check _int(int min, int max) =>
    (v) => v is int && v >= min && v <= max ? v : _bad;

_Check _num(double min, double max) =>
    (v) => v is num && v >= min && v <= max ? v.toDouble() : _bad;

Object? _bool(Object? v) => v is bool ? v : _bad;

_Check _oneOf(Iterable<Object> of) =>
    (v) => of.contains(v) ? v : _bad;

_Check _orNull(_Check check) =>
    (v) => v == null ? null : check(v);

_Check _blankOr(_Check check) =>
    (v) => v == '' ? v : check(v);

_Check _match(String pattern) {
  final re = RegExp(pattern);
  return (v) => v is String && re.hasMatch(v) ? v : _bad;
}

Object? _id(Object? v) => _isId(v) ? v : _bad;

/// [raw]'s fields named in [schema] that pass, or null when one of [required]
/// does not.
SyncValues? _record(
  SyncValues raw,
  Map<String, _Check> schema,
  Iterable<String> required,
) {
  final out = <String, Object?>{};
  for (final e in schema.entries) {
    if (!raw.containsKey(e.key)) continue;
    final value = e.value(raw[e.key]);
    if (!identical(value, _bad)) out[e.key] = value;
  }
  return required.every(out.containsKey) ? out : null;
}

final Map<String, _Check> _machine = {
  'label': _str(200),
  'host': _address,
  'username': _str(128),
  'port': _int(1, 65535),
  'altHost': _blankOr(_address),
  'authMethod': _oneOf([for (final m in SshAuthMethod.values) m.name]),
  'fileRoot': _str(4096),
  'useTmux': _bool,
  'agentMode': _bool,
  'jumpHostId': _blankOr(_id),
  'wol': _bool,
  'wolAuto': _bool,
  'wolMac': _blankOr(_match(r'^([0-9a-f]{2}:){5}[0-9a-f]{2}$')),
  'wolFound': _blankOr(_match(r'^\d{4}-\d\d-\d\d$')),
  'environment': _orNull(
    _oneOf([for (final e in HostEnvironment.values) e.name]),
  ),
  'spaceColour': _orNull(
    _oneOf([for (final c in ProfileColour.values) c.name]),
  ),
  'profileId': _orNull(_id),
};

/// Not here, and so never synced: `forwardPorts`, `recordPanes` and
/// `installOpenCommand`, which open a port or write on the host at the next
/// connect, and `os`, which each device reads for itself.
SyncValues _machineFields(HostProfile h) => {
  'label': h.label,
  'host': h.host,
  'username': h.username,
  'port': h.port,
  'altHost': h.altHost,
  'authMethod': h.authMethod.name,
  'fileRoot': h.fileRoot,
  'useTmux': h.useTmux,
  'agentMode': h.agentMode,
  'jumpHostId': h.jumpHostId,
  'wol': h.wol,
  'wolAuto': h.wolAuto,
  'wolMac': h.wolMac,
  'wolFound': h.wolFound,
  'environment': h.environment?.name,
  'spaceColour': h.spaceColour?.name,
  'profileId': h.profileId,
};

final Map<String, _Check> _database = {
  'kind': _oneOf([for (final k in DbKind.values) k.name]),
  'hostId': _blankOr(_id),
  'name': _str(200),
  'address': _blankOr(_address),
  'port': _int(0, 65535),
  'user': _str(128),
  'database': _str(4096),
  'env': _oneOf([for (final e in DbEnvironment.values) e.name]),
  'readOnly': _bool,
  'level': _int(1, 5),
  'createIfMissing': _bool,
  'profileId': _orNull(_id),
};

/// Not here: the password, what agents may see and what was trusted to run
/// without asking.
SyncValues _databaseFields(DbConnection db) => {
  'kind': db.kind.name,
  'hostId': db.hostId,
  'name': db.name,
  'address': db.address,
  'port': db.port,
  'user': db.user,
  'database': db.database,
  'env': db.safety.env.name,
  'readOnly': db.safety.readOnly,
  'level': db.safety.level,
  'createIfMissing': db.createIfMissing,
  'profileId': db.profileId,
};

/// A SQLite file with no host is a path on this device.
bool _localFile(Object? kind, Object? hostId) =>
    kind == DbKind.sqlite.name && hostId == '';

final Map<String, _Check> _profile = {
  'name': _str(100, blank: false),
  'colour': _oneOf([for (final c in ProfileColour.presets) c.name]),
  'look': (v) =>
      v is Map ? ProfileLook.fromJson(ProfileColour.blue, v).toJson() : _bad,
};

SyncValues _profileFields(Profile p) {
  // The preset's name is the colour's; the look holds the rest.
  final json = p.toJson();
  return {'name': p.name, 'colour': json['colour'], 'look': json['look']};
}

final Map<String, _Check> _sqlFavorite = {
  'name': _str(maxFavoriteName, blank: false),
  'sql': _str(maxFavoriteSql, blank: false, lines: true),
  'at': _str(40),
};

final Map<String, _Check> _mongoFavorite = {
  'name': _str(80, blank: false),
  'at': _str(40),
  'q': (v) {
    if (v is! Map) return _bad;
    final parts = [v['filter'], v['project'], v['sort']];
    final numbers = [v['size'], v['skip']];
    if (parts.any(
          (p) => p != null && identical(_str(8000, lines: true)(p), _bad),
        ) ||
        numbers.any((n) => n != null && (n is! int || n < 0))) {
      return _bad;
    }
    return MongoSavedQuery.fromJson(v.cast<String, dynamic>()).toJson();
  },
};

/// The key bar with what could run a command left out: a key the user made is
/// sent only as a key combination, never as text it types.
Object? _keyBar(Object? v) {
  if (v is! List || v.length > 200) return _bad;
  final out = <Object>[];
  for (final entry in v) {
    if (entry is! Map) continue;
    final id = entry['id'];
    if (id is! String || id.length > 64 || _control.hasMatch(id)) continue;
    if (entry['shown'] == false) {
      out.add({'id': id, 'shown': false});
    } else if (!id.startsWith(customKeyPrefix)) {
      out.add({'id': id, 'shown': true});
    } else if (entry
        case {'label': final String label, 'combo': final String combo}
        when label.length <= 32 && !_control.hasMatch(label)) {
      final mac = entry['layout'] == 'mac';
      if (parseKeyCombo(combo, mac: mac) == null) continue;
      out.add({
        'id': id,
        'shown': true,
        'label': label,
        'send': '',
        'combo': combo,
        if (mac) 'layout': 'mac',
      });
    }
  }
  return out;
}

/// The user's keys on this device that type text, which sync leaves alone.
List<Object> _textKeys(Object? raw) {
  try {
    return [
      for (final e in jsonDecode(raw as String) as List)
        if (e case {'id': final String id, 'send': final String _}
            when id.startsWith(customKeyPrefix) &&
                e['combo'] == null &&
                e['shown'] != false)
          e as Object,
    ];
  } catch (_) {
    return const [];
  }
}

final Map<String, _Check> _settings = {
  'sshbox.theme.mode': _oneOf([for (final m in ThemeMode.values) m.name]),
  'sshbox.theme.scheme': _str(64),
  'sshbox.theme.uiFont': _oneOf([for (final f in UiFont.values) f.name]),
  'sshbox.ui.reduceTransparency': _bool,
  'sshbox.ui.textScale': _num(UiTextSize.min, UiTextSize.max),
  'sshbox.ui.contentTextSize': _num(minFontSize, maxFontSize),
  'sshbox.terminal.fontFamily': _str(200),
  'sshbox.terminal.fontSize': _num(minFontSize, maxFontSize),
  'sshbox.terminal.cursor': _oneOf([
    for (final c in TerminalCursorType.values) c.name,
  ]),
  'sshbox.terminal.scrollback': _oneOf(TerminalScrollbackSetting.choices),
  'sshbox.terminal.ligatures': _bool,
  'sshbox.terminal.copyOnSelect': _bool,
  'sshbox.terminal.closeKeepsTmux': _bool,
  'sshbox.terminal.tmuxSessionLimit': _int(0, 1000),
  'sshbox.tabs.position': _oneOf([
    for (final l in TabLayout.values) l.name,
    for (final p in TabPosition.values) p.name,
  ]),
  'editor.fontSize': _num(9, 24),
  _keyBarKey: _keyBar,
  'sshbox.keyBar.layout': _oneOf(const ['mac', 'pc']),
  'sshbox.terminal.linkModifier': _oneOf([
    for (final m in LinkModifier.values) m.name,
  ]),
  'sshbox.chat.enterSends': _bool,
};

/// The fields of the item [id] of [kind] that are acceptable, from [raw], or
/// null when the item is not: the one gate for what is sent and what arrives.
/// [localFiles] is for what stays on this Mac, Import from Jeansh: sync never
/// sets it.
SyncValues? checkItem(
  SyncKind kind,
  String id,
  SyncValues raw, {
  bool localFiles = false,
}) {
  switch (kind) {
    case SyncKind.machines:
      return _isId(id)
          ? _record(raw, _machine, const [
              'host',
              'username',
              'port',
              'authMethod',
            ])
          : null;
    case SyncKind.profiles:
      if (id == _order) {
        final ids = raw['ids'];
        return ids is List && ids.length <= 200 && ids.every(_isId)
            ? {'ids': ids}
            : null;
      }
      return _isId(id) ? _record(raw, _profile, _profile.keys) : null;
    case SyncKind.databases:
      if (id.startsWith('c:')) {
        if (!_isId(id.substring(2))) return null;
        final db = _record(raw, _database, const [
          'kind',
          'hostId',
          'address',
          'port',
        ]);
        return db == null || !localFiles && _localFile(db['kind'], db['hostId'])
            ? null
            : db;
      }
      final parts = _queryId(id);
      if (parts == null) return null;
      return id.startsWith('s:')
          ? _record(raw, _sqlFavorite, const ['name', 'sql'])
          : _record(raw, _mongoFavorite, const ['name', 'q']);
    case SyncKind.appearance || SyncKind.shortcuts:
      return syncKeys[id] == kind
          ? _record(raw, {'v': ?_settings[id]}, const ['v'])
          : null;
  }
}

/// A saved query's item id, `s:` or `m:` and its place and own id.
(String, String)? _queryId(String id) {
  if (!id.startsWith('s:') && !id.startsWith('m:')) return null;
  try {
    if (jsonDecode(id.substring(2)) case [final String place, final String own]
        when place.isNotEmpty && place.length <= 1000 && _isId(own)) {
      return (place, own);
    }
  } on FormatException {
    return null;
  }
  return null;
}

List<Map<String, dynamic>> _list(SyncPrefs prefs, String key) {
  final raw = prefs.get(key);
  if (raw == null) return [];
  return [
    for (final e in jsonDecode(raw as String) as List)
      e as Map<String, dynamic>,
  ];
}

Map<String, dynamic> _map(SyncPrefs prefs, String key) {
  final raw = prefs.get(key);
  return raw == null ? {} : jsonDecode(raw as String) as Map<String, dynamic>;
}

/// Whether a host, database or port forward here belongs to profile [id]; also
/// when that cannot be told.
bool profileInUse(SyncPrefs prefs, String id) =>
    [HostRepository.storageKey, databasesKey, _forwardsKey].any((key) {
      try {
        return _list(
          prefs,
          key,
        ).any((m) => (m['profileId'] ?? defaultProfileId) == id);
      } catch (_) {
        return true;
      }
    });

/// Whether [id] is the profile every install has, as it comes: nobody chose
/// that.
bool untouched(SyncKind kind, String id, SyncValues values) =>
    kind == SyncKind.profiles &&
    id == defaultProfileId &&
    canonical(values) == canonical(_profileFields(Profile.personal));

/// What [kind] holds here, item id to fields, checked as [checkItem] does. A
/// null is an item that is here and is not synced: it is neither sent, nor
/// taken as deleted, nor written over. Throws when a stored list cannot be
/// read, so that an unreadable one is never taken for an emptied one.
Map<String, SyncValues?> readLocal(
  SyncKind kind,
  SyncPrefs prefs, {
  bool localFiles = false,
}) {
  final out = <String, SyncValues?>{};
  // One field that would be refused holds the whole item back: sending the
  // rest would have the older value written over it here.
  void add(String id, SyncValues fields) {
    final checked = checkItem(kind, id, fields, localFiles: localFiles);
    out[id] = checked?.length == fields.length ? checked : null;
  }

  switch (kind) {
    case SyncKind.machines:
      for (final json in _list(prefs, HostRepository.storageKey)) {
        final host = HostProfile.fromJson(json);
        add(host.id, _machineFields(host));
      }
    case SyncKind.profiles:
      final saved = _map(prefs, ProfileStore.storageKey)['profiles'] as List?;
      if (saved == null) break;
      final profiles = [
        for (final p in saved) Profile.fromJson(p as Map<String, dynamic>),
      ];
      for (final p in profiles) {
        add(p.id, _profileFields(p));
      }
      add(_order, {
        'ids': [for (final p in profiles) p.id],
      });
    case SyncKind.databases:
      for (final json in _list(prefs, databasesKey)) {
        final db = DbConnection.fromJson(json);
        add('c:${db.id}', _databaseFields(db));
      }
      for (final MapEntry(key: conn, value: list) in _map(
        prefs,
        PrefsFavoriteQueries.key,
      ).entries) {
        for (final f in list as List) {
          final q = FavoriteQuery.fromJson(f as Map<String, dynamic>).toJson();
          add('s:${jsonEncode([conn, q.remove('id')])}', q);
        }
      }
      for (final MapEntry(key: scope, value: held) in _map(
        prefs,
        PrefsMongoQueryStore.key,
      ).entries) {
        for (final f in (held as Map)['favorites'] as List? ?? const []) {
          final q = {...f as Map<String, dynamic>};
          add('m:${jsonEncode([scope, q.remove('id')])}', q);
        }
      }
    case SyncKind.appearance || SyncKind.shortcuts:
      for (final key in _settings.keys) {
        if (syncKeys[key] != kind) continue;
        final raw = prefs.get(key);
        if (raw == null) continue;
        Object? value = raw;
        if (key == _keyBarKey) {
          try {
            value = jsonDecode(raw as String);
          } catch (_) {
            value = null;
          }
        }
        add(key, {'v': value});
      }
  }
  return out;
}

/// Makes what is stored match: each of [alive] added or changed, each of [dead]
/// removed, everything else left. All of it is in memory when this returns:
/// the keys written, and when they are on disk.
({Set<String> keys, Future<void> done}) writeLocal(
  SyncKind kind,
  SyncPrefs prefs,
  Map<String, SyncValues> alive,
  Set<String> dead,
) {
  final writes = <String, Object?>{};
  void put(String key, Object? value) {
    final next = value is Map || value is List ? jsonEncode(value) : value;
    if (next != prefs.get(key)) writes[key] = next;
  }

  switch (kind) {
    case SyncKind.machines:
      _writeRecords(
        prefs,
        HostRepository.storageKey,
        alive,
        dead,
        put,
        fields: (json) => _machineFields(HostProfile.fromJson(json)),
        build: (id, old, values) {
          final next = {
            ...old ??
                HostProfile(id: id, label: '', host: '', username: '').toJson(),
          };
          for (final e in values.entries) {
            e.value == null ? next.remove(e.key) : next[e.key] = e.value;
          }
          return HostProfile.fromJson(next).toJson();
        },
      );
    case SyncKind.databases:
      _writeRecords(
        prefs,
        databasesKey,
        {
          for (final e in alive.entries)
            if (e.key.startsWith('c:')) e.key.substring(2): e.value,
        },
        {
          for (final id in dead)
            if (id.startsWith('c:')) id.substring(2),
        },
        put,
        fields: (json) => _databaseFields(DbConnection.fromJson(json)),
        build: _buildDatabase,
      );
      _writeQueries(prefs, PrefsFavoriteQueries.key, 's:', alive, dead, put);
      _writeQueries(prefs, PrefsMongoQueryStore.key, 'm:', alive, dead, put);
    case SyncKind.profiles:
      _writeProfiles(prefs, alive, dead, put);
    case SyncKind.appearance || SyncKind.shortcuts:
      for (final MapEntry(key: key, value: item) in alive.entries) {
        var value = item['v'];
        if (key == _keyBarKey) {
          final raw = prefs.get(key);
          if (raw != null &&
              canonical(readLocal(kind, prefs)[key]?['v']) ==
                  canonical(value)) {
            continue;
          }
          value = [...value as List, ..._textKeys(raw)];
        }
        put(key, value);
      }
      for (final key in dead.where((key) => syncKeys[key] == kind)) {
        // Back to the default, unless that would lose a key that types text.
        if (key == _keyBarKey && _textKeys(prefs.get(key)).isNotEmpty) continue;
        put(key, null);
      }
  }
  // All at once: each is in memory as soon as it is asked for.
  return (
    keys: writes.keys.toSet(),
    done: Future.wait([
      for (final e in writes.entries) prefs.set(e.key, e.value),
    ]),
  );
}

/// Where each id is in [list], the first one where two are alike: looked up
/// once per item, not searched for.
Map<Object?, int> _placesById(List<dynamic> list) => {
  for (var i = list.length - 1; i >= 0; i--) (list[i] as Map)['id']: i,
};

/// A list of records under [key]. A record is rewritten only when a synced
/// field differs, and keeps every field sync does not carry.
void _writeRecords(
  SyncPrefs prefs,
  String key,
  Map<String, SyncValues> alive,
  Set<String> dead,
  void Function(String, Object?) put, {
  required SyncValues Function(Map<String, dynamic>) fields,
  required Map<String, dynamic> Function(
    String id,
    Map<String, dynamic>? old,
    SyncValues values,
  )
  build,
}) {
  final list = _list(prefs, key);
  var changed = list.any((m) => dead.contains(m['id']));
  list.removeWhere((m) => dead.contains(m['id']));
  final places = _placesById(list);
  for (final MapEntry(key: id, value: values) in alive.entries) {
    final at = places[id];
    final old = at == null ? null : list[at];
    final next = build(id, old, values);
    if (old != null && canonical(fields(old)) == canonical(fields(next))) {
      continue;
    }
    if (at == null) {
      places[id] = list.length;
      list.add(next);
    } else {
      list[at] = next;
    }
    changed = true;
  }
  if (changed) put(key, list);
}

Map<String, dynamic> _buildDatabase(
  String id,
  Map<String, dynamic>? old,
  SyncValues values,
) {
  final base =
      old ??
      DbConnection(id: id, kind: DbKind.postgres, hostId: '', port: 0).toJson();
  final next = {...base};
  for (final e in values.entries) {
    if (const {'env', 'readOnly', 'level'}.contains(e.key)) continue;
    e.value == null ? next.remove(e.key) : next[e.key] = e.value;
  }
  final safety = DbSafety.fromJson(base['safety']);
  next['safety'] = safety
      .copyWith(
        env: DbEnvironment.values.asNameMap()[values['env']],
        readOnly: values['readOnly'] as bool?,
        level: values['level'] as int?,
      )
      .toJson();
  return DbConnection.fromJson(next).toJson();
}

/// Saved queries: a map of place to its queries under [key], or, for MongoDB,
/// to its recent ones, never synced, and its favorites.
void _writeQueries(
  SyncPrefs prefs,
  String key,
  String prefix,
  Map<String, SyncValues> alive,
  Set<String> dead,
  void Function(String, Object?) put,
) {
  final mongo = prefix == 'm:';
  final all = _map(prefs, key);
  var changed = false;
  List<dynamic> listOf(String place) {
    if (!mongo) return all.putIfAbsent(place, () => <dynamic>[]) as List;
    final held = all.putIfAbsent(place, () => <String, dynamic>{}) as Map;
    held.putIfAbsent('recents', () => <dynamic>[]);
    return held.putIfAbsent('favorites', () => <dynamic>[]) as List;
  }

  for (final id in dead) {
    final parts = id.startsWith(prefix) ? _queryId(id) : null;
    if (parts == null || !all.containsKey(parts.$1)) continue;
    final list = listOf(parts.$1);
    final before = list.length;
    list.removeWhere((f) => (f as Map)['id'] == parts.$2);
    changed |= list.length != before;
  }
  final placesOf = <String, Map<Object?, int>>{};
  for (final MapEntry(key: id, value: values) in alive.entries) {
    final parts = id.startsWith(prefix) ? _queryId(id) : null;
    if (parts == null) continue;
    final list = listOf(parts.$1);
    final places = placesOf.putIfAbsent(parts.$1, () => _placesById(list));
    final at = places[parts.$2];
    final next = <String, dynamic>{'at': '', ...values, 'id': parts.$2};
    if (at != null && canonical(list[at]) == canonical(next)) continue;
    if (at == null) {
      places[parts.$2] = list.length;
      list.add(next);
    } else {
      list[at] = next;
    }
    changed = true;
  }
  if (changed) put(key, all);
}

void _writeProfiles(
  SyncPrefs prefs,
  Map<String, SyncValues> alive,
  Set<String> dead,
  void Function(String, Object?) put,
) {
  final saved = _map(prefs, ProfileStore.storageKey);
  final profiles = [
    for (final p in saved['profiles'] as List? ?? const [])
      Profile.fromJson(p as Map<String, dynamic>),
  ];
  if (profiles.isEmpty) {
    // Nothing to write on a device that never saved any and gets none.
    if (!alive.keys.any((id) => id != _order)) return;
    profiles.add(Profile.personal);
  }
  String shape(List<Profile> list) =>
      canonical([for (final p in list) p.toJson()]);
  final before = shape(profiles);

  for (final MapEntry(key: id, value: values) in alive.entries) {
    if (id == _order) continue;
    final next = Profile.fromJson({'id': id, ...values});
    final at = profiles.indexWhere((p) => p.id == id);
    at < 0 ? profiles.add(next) : profiles[at] = next;
  }
  for (final id in dead) {
    if (profiles.length < 2 || profileInUse(prefs, id)) continue;
    profiles.removeWhere((p) => p.id == id);
  }
  if (alive[_order]?['ids'] case final List<dynamic> ids) {
    // Those the order does not name go last, by id: the same on every device.
    int rank(Profile p) {
      final at = ids.indexOf(p.id);
      return at < 0 ? ids.length : at;
    }

    profiles.sort((a, b) {
      final by = rank(a).compareTo(rank(b));
      return by != 0 ? by : a.id.compareTo(b.id);
    });
  }
  if (shape(profiles) == before) return;
  final active = saved['active'];
  put(ProfileStore.storageKey, {
    'active': profiles.any((p) => p.id == active) ? active : profiles.first.id,
    'profiles': [for (final p in profiles) p.toJson()],
  });
}
