import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:shared_preferences/shared_preferences.dart';

import '../wire.dart' show DbException;

/// A query the user kept under a name, for one connection.
class FavoriteQuery {
  const FavoriteQuery({
    required this.id,
    required this.name,
    required this.sql,
    required this.at,
  });

  final String id;
  final String name;
  final String sql;
  final DateTime at;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'sql': sql,
    'at': at.toIso8601String(),
  };

  factory FavoriteQuery.fromJson(Map<String, dynamic> json) => FavoriteQuery(
    id: json['id'] as String,
    name: json['name'] as String,
    sql: json['sql'] as String,
    at: DateTime.tryParse(json['at'] as String? ?? '') ?? DateTime(2000),
  );
}

/// Counts the writes of the device's favorites, for what lists them.
final favoritesChanged = ValueNotifier(0);

/// Named queries, kept on this device only and per connection. What is in
/// them can name tables and values, so they are never written to the app
/// log or sent to a crash report: only the device's own preferences hold
/// them.
abstract class FavoriteQueries {
  /// A connection's favorites, by name.
  Future<List<FavoriteQuery>> list(String connectionId);

  /// Keeps [sql] as [name]. Throws a [DbException] for a blank name or
  /// query, or a name this connection already has.
  Future<FavoriteQuery> add(String connectionId, String name, String sql);

  /// Keeps [sql] in place of what favorite [id] held, under the same rules.
  Future<void> update(String connectionId, String id, String sql);

  /// Gives favorite [id] a new name, under the same rules.
  Future<void> rename(String connectionId, String id, String name);

  Future<void> remove(String connectionId, String id);

  /// Forgets a connection's favorites, as when the connection is deleted.
  Future<void> clear(String connectionId);
}

const maxFavoriteName = 80;
const maxFavoriteSql = 8000;

String _checkName(String name, Iterable<FavoriteQuery> others) {
  final n = name.trim();
  if (n.isEmpty) throw const DbException('A favorite needs a name.');
  if (n.length > maxFavoriteName) {
    throw const DbException('That name is too long (80 characters at most).');
  }
  if (others.any((f) => f.name.toLowerCase() == n.toLowerCase())) {
    throw DbException('There is already a favorite named "$n".');
  }
  return n;
}

String _checkSql(String sql) {
  final s = sql.trim();
  if (s.isEmpty) throw const DbException('There is no query to keep.');
  if (s.length > maxFavoriteSql) {
    throw const DbException('That query is too long to keep as a favorite.');
  }
  return s;
}

List<FavoriteQuery> _byName(Iterable<FavoriteQuery> all) =>
    all.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

class InMemoryFavoriteQueries implements FavoriteQueries {
  final _all = <String, List<FavoriteQuery>>{};
  var _next = 0;

  @override
  Future<List<FavoriteQuery>> list(String connectionId) async =>
      _byName(_all[connectionId] ?? const []);

  @override
  Future<FavoriteQuery> add(
    String connectionId,
    String name,
    String sql,
  ) async {
    final list = _all.putIfAbsent(connectionId, () => []);
    final f = FavoriteQuery(
      id: 'f${_next++}',
      name: _checkName(name, list),
      sql: _checkSql(sql),
      at: DateTime.now(),
    );
    list.add(f);
    return f;
  }

  @override
  Future<void> update(String connectionId, String id, String sql) async {
    final list = _all[connectionId] ?? [];
    final i = list.indexWhere((f) => f.id == id);
    if (i < 0) return;
    list[i] = FavoriteQuery(
      id: id,
      name: list[i].name,
      sql: _checkSql(sql),
      at: DateTime.now(),
    );
  }

  @override
  Future<void> rename(String connectionId, String id, String name) async {
    final list = _all[connectionId] ?? [];
    final i = list.indexWhere((f) => f.id == id);
    if (i < 0) return;
    final n = _checkName(name, [
      for (final f in list)
        if (f.id != id) f,
    ]);
    list[i] = FavoriteQuery(id: id, name: n, sql: list[i].sql, at: list[i].at);
  }

  @override
  Future<void> remove(String connectionId, String id) async =>
      _all[connectionId]?.removeWhere((f) => f.id == id);

  @override
  Future<void> clear(String connectionId) async => _all.remove(connectionId);
}

/// The device's preferences hold them, one JSON map of connection → list.
class PrefsFavoriteQueries implements FavoriteQueries {
  static const key = 'sshbox.db.favorites';

  Future<Map<String, List<FavoriteQuery>>> _read() async {
    final prefs = await SharedPreferences.getInstance();
    final out = <String, List<FavoriteQuery>>{};
    try {
      final raw = prefs.getString(key);
      if (raw == null) return out;
      for (final MapEntry(:key, :value)
          in (jsonDecode(raw) as Map<String, dynamic>).entries) {
        out[key] = [
          for (final f in value as List<dynamic>)
            FavoriteQuery.fromJson(f as Map<String, dynamic>),
        ];
      }
    } on Object {
      // What this version cannot read is left out, not fatal.
    }
    return out;
  }

  Future<void> _write(Map<String, List<FavoriteQuery>> all) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      key,
      jsonEncode({
        for (final MapEntry(:key, :value) in all.entries)
          if (value.isNotEmpty) key: [for (final f in value) f.toJson()],
      }),
    );
    favoritesChanged.value++;
  }

  @override
  Future<List<FavoriteQuery>> list(String connectionId) async =>
      _byName((await _read())[connectionId] ?? const []);

  @override
  Future<FavoriteQuery> add(
    String connectionId,
    String name,
    String sql,
  ) async {
    final all = await _read();
    final list = all.putIfAbsent(connectionId, () => []);
    final f = FavoriteQuery(
      id: DateTime.now().microsecondsSinceEpoch.toRadixString(36),
      name: _checkName(name, list),
      sql: _checkSql(sql),
      at: DateTime.now(),
    );
    list.add(f);
    await _write(all);
    return f;
  }

  @override
  Future<void> update(String connectionId, String id, String sql) async {
    final all = await _read();
    final list = all[connectionId] ?? [];
    final i = list.indexWhere((f) => f.id == id);
    if (i < 0) return;
    list[i] = FavoriteQuery(
      id: id,
      name: list[i].name,
      sql: _checkSql(sql),
      at: DateTime.now(),
    );
    await _write(all);
  }

  @override
  Future<void> rename(String connectionId, String id, String name) async {
    final all = await _read();
    final list = all[connectionId] ?? [];
    final i = list.indexWhere((f) => f.id == id);
    if (i < 0) return;
    final n = _checkName(name, [
      for (final f in list)
        if (f.id != id) f,
    ]);
    list[i] = FavoriteQuery(id: id, name: n, sql: list[i].sql, at: list[i].at);
    await _write(all);
  }

  @override
  Future<void> remove(String connectionId, String id) async {
    final all = await _read();
    all[connectionId]?.removeWhere((f) => f.id == id);
    await _write(all);
  }

  @override
  Future<void> clear(String connectionId) async {
    final all = await _read();
    all.remove(connectionId);
    await _write(all);
  }
}
