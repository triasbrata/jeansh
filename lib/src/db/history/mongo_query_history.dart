import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../wire.dart' show DbException;

/// What a collection's query bar held when it ran: each part as compact JSON
/// text, empty when it was not set. [size] is the page size, null for the
/// default.
class MongoSavedQuery {
  const MongoSavedQuery({
    this.filter = '{}',
    this.project = '',
    this.sort = '',
    this.size,
    this.skip = 0,
  });

  final String filter;
  final String project;
  final String sort;
  final int? size;
  final int skip;

  /// Two runs with the same parts are the same query.
  String get identity =>
      '$filter\u0000$project\u0000$sort\u0000$size\u0000$skip';

  Map<String, dynamic> toJson() => {
    'filter': filter,
    if (project.isNotEmpty) 'project': project,
    if (sort.isNotEmpty) 'sort': sort,
    'size': ?size,
    if (skip != 0) 'skip': skip,
  };

  factory MongoSavedQuery.fromJson(Map<String, dynamic> j) => MongoSavedQuery(
    filter: j['filter'] as String? ?? '{}',
    project: j['project'] as String? ?? '',
    sort: j['sort'] as String? ?? '',
    size: (j['size'] as num?)?.toInt(),
    skip: (j['skip'] as num?)?.toInt() ?? 0,
  );
}

class MongoRecentQuery {
  const MongoRecentQuery({
    required this.id,
    required this.at,
    required this.query,
  });

  final String id;
  final DateTime at;
  final MongoSavedQuery query;
}

class MongoFavoriteQuery extends MongoRecentQuery {
  const MongoFavoriteQuery({
    required super.id,
    required super.at,
    required super.query,
    required this.name,
  });

  final String name;
}

/// Where a store keeps one collection's queries: the connection, the
/// database and the collection.
String mongoQueryScope(String connectionId, String db, String collection) =>
    '$connectionId\u0001$db\u0001$collection';

const maxMongoRecents = 50;
const maxMongoFavorites = 200;
const maxMongoFavoriteName = 80;

/// The queries run in a collection, kept on this device only and per
/// collection. What is in them can name fields and values, so they are never
/// written to the app log or sent to a crash report: only the device's own
/// preferences hold them.
abstract class MongoQueryStore {
  /// Newest first.
  Future<List<MongoRecentQuery>> recents(String scope);

  /// Records a query that ran. An identical one moves to the top; the oldest
  /// past [maxMongoRecents] go.
  Future<void> record(String scope, MongoSavedQuery query);

  Future<void> removeRecent(String scope, String id);

  /// By name.
  Future<List<MongoFavoriteQuery>> favorites(String scope);

  /// Keeps [query] as [name]; a [DbException] for a blank or taken name.
  Future<MongoFavoriteQuery> addFavorite(
    String scope,
    String name,
    MongoSavedQuery query,
  );

  Future<void> renameFavorite(String scope, String id, String name);

  Future<void> removeFavorite(String scope, String id);

  /// Forgets everything of a collection or, with no scope, of every one.
  Future<void> clear([String? scope]);
}

class MongoScopeData {
  final recents = <MongoRecentQuery>[];
  final favorites = <MongoFavoriteQuery>[];

  bool get isEmpty => recents.isEmpty && favorites.isEmpty;
}

String _checkName(String name, Iterable<MongoFavoriteQuery> others) {
  final n = name.trim();
  if (n.isEmpty) throw const DbException('A favorite needs a name.');
  if (n.length > maxMongoFavoriteName) {
    throw const DbException('That name is too long (80 characters at most).');
  }
  if (others.any((f) => f.name.toLowerCase() == n.toLowerCase())) {
    throw DbException('There is already a favorite named "$n".');
  }
  return n;
}

/// The rules of both stores, over a scope's lists.
abstract class MongoStoreBase implements MongoQueryStore {
  Future<Map<String, MongoScopeData>> load();
  Future<void> save(Map<String, MongoScopeData> all);

  var _n = 0;
  String _id() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_n++}';

  @override
  Future<List<MongoRecentQuery>> recents(String scope) async => [
    ...((await load())[scope]?.recents ?? const <MongoRecentQuery>[]),
  ];

  @override
  Future<void> record(String scope, MongoSavedQuery query) async {
    final all = await load();
    final s = all.putIfAbsent(scope, MongoScopeData.new);
    s.recents
      ..removeWhere((r) => r.query.identity == query.identity)
      ..insert(
        0,
        MongoRecentQuery(id: _id(), at: DateTime.now(), query: query),
      );
    if (s.recents.length > maxMongoRecents) {
      s.recents.removeRange(maxMongoRecents, s.recents.length);
    }
    await save(all);
  }

  @override
  Future<void> removeRecent(String scope, String id) async {
    final all = await load();
    all[scope]?.recents.removeWhere((r) => r.id == id);
    await save(all);
  }

  @override
  Future<List<MongoFavoriteQuery>> favorites(String scope) async {
    final l = <MongoFavoriteQuery>[...?(await load())[scope]?.favorites];
    l.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return l;
  }

  @override
  Future<MongoFavoriteQuery> addFavorite(
    String scope,
    String name,
    MongoSavedQuery query,
  ) async {
    final all = await load();
    final s = all.putIfAbsent(scope, MongoScopeData.new);
    if (s.favorites.length >= maxMongoFavorites) {
      throw const DbException('Too many favorites in this collection.');
    }
    final f = MongoFavoriteQuery(
      id: _id(),
      at: DateTime.now(),
      query: query,
      name: _checkName(name, s.favorites),
    );
    s.favorites.add(f);
    await save(all);
    return f;
  }

  @override
  Future<void> renameFavorite(String scope, String id, String name) async {
    final all = await load();
    final s = all[scope];
    final i = s?.favorites.indexWhere((f) => f.id == id) ?? -1;
    if (s == null || i < 0) return;
    final n = _checkName(name, [
      for (final f in s.favorites)
        if (f.id != id) f,
    ]);
    final f = s.favorites[i];
    s.favorites[i] = MongoFavoriteQuery(
      id: id,
      at: f.at,
      query: f.query,
      name: n,
    );
    await save(all);
  }

  @override
  Future<void> removeFavorite(String scope, String id) async {
    final all = await load();
    all[scope]?.favorites.removeWhere((f) => f.id == id);
    await save(all);
  }

  @override
  Future<void> clear([String? scope]) async {
    final all = await load();
    if (scope == null) {
      all.clear();
    } else {
      all.remove(scope);
    }
    await save(all);
  }
}

class InMemoryMongoQueryStore extends MongoStoreBase {
  final _all = <String, MongoScopeData>{};

  @override
  Future<Map<String, MongoScopeData>> load() async => _all;

  @override
  Future<void> save(Map<String, MongoScopeData> all) async {}
}

/// The device's preferences hold them, one JSON map of scope → lists.
class PrefsMongoQueryStore extends MongoStoreBase {
  static const key = 'sshbox.db.mongo.queries';

  @override
  Future<Map<String, MongoScopeData>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final out = <String, MongoScopeData>{};
    try {
      final raw = prefs.getString(key);
      if (raw == null) return out;
      for (final MapEntry(:key, :value)
          in (jsonDecode(raw) as Map<String, dynamic>).entries) {
        final m = value as Map<String, dynamic>;
        final s = out[key] = MongoScopeData();
        for (final r in m['recents'] as List<dynamic>? ?? const []) {
          final j = r as Map<String, dynamic>;
          s.recents.add(
            MongoRecentQuery(
              id: j['id'] as String,
              at: DateTime.tryParse(j['at'] as String? ?? '') ?? DateTime(2000),
              query: MongoSavedQuery.fromJson(j['q'] as Map<String, dynamic>),
            ),
          );
        }
        for (final r in m['favorites'] as List<dynamic>? ?? const []) {
          final j = r as Map<String, dynamic>;
          s.favorites.add(
            MongoFavoriteQuery(
              id: j['id'] as String,
              name: j['name'] as String,
              at: DateTime.tryParse(j['at'] as String? ?? '') ?? DateTime(2000),
              query: MongoSavedQuery.fromJson(j['q'] as Map<String, dynamic>),
            ),
          );
        }
      }
    } on Object {
      // What this version cannot read is left out, not fatal.
    }
    return out;
  }

  @override
  Future<void> save(Map<String, MongoScopeData> all) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      key,
      jsonEncode({
        for (final MapEntry(:key, :value) in all.entries)
          if (!value.isEmpty)
            key: {
              'recents': [
                for (final r in value.recents)
                  {
                    'id': r.id,
                    'at': r.at.toIso8601String(),
                    'q': r.query.toJson(),
                  },
              ],
              'favorites': [
                for (final f in value.favorites)
                  {
                    'id': f.id,
                    'name': f.name,
                    'at': f.at.toIso8601String(),
                    'q': f.query.toJson(),
                  },
              ],
            },
      }),
    );
  }
}
