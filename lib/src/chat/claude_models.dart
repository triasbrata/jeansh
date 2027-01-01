/// The models Claude Code itself lists (`initialize`'s `models`, or the
/// relay's `claude_models` event), for the model and effort menu (#1174).
library;

import 'package:flutter/foundation.dart';

import 'claude_chat.dart' show ChatEffort, ChatModel;

/// One row of the CLI's own model list.
class ClaudeModel {
  const ClaudeModel({
    required this.value,
    required this.name,
    this.resolvedModel,
    this.effortLevels = ChatEffort.levels,
  });

  /// What `set_model` and `--model` take.
  final String value;

  /// `Opus 5.6`, with ` · 1M` where the model has that window.
  final String name;

  /// `claude-opus-5-6`.
  final String? resolvedModel;

  /// Empty: the model takes no effort.
  final List<String> effortLevels;
}

/// An id without its date and window: `claude-haiku-5-5-20261001[1m]`.
String bareModelId(String id) =>
    id.replaceFirst(RegExp(r'(-\d{8})?(\[\w+\])?$'), '');

/// What a model no list names is called: `Opus · 1M` for `opus[1m]`, its
/// window said. Null where [value] says no more than itself.
String? unlistedModelName(String value) {
  final window = ModelCatalog._window(value, null);
  if (window == null) return ChatModel.shortName(value);
  final bare = bareModelId(value);
  return '${ChatModel.shortName(bare) ?? bare} · $window';
}

class ModelCatalog {
  const ModelCatalog({
    required this.models,
    this.defaultValue,
    this.reported = true,
  });

  /// Never holds the `default` row, but where no other row is that model.
  final List<ClaudeModel> models;

  /// The value of the row that is the account's default.
  final String? defaultValue;

  /// False: the built-in table, not what a session said.
  final bool reported;

  static const fallback = ModelCatalog(
    models: [
      ClaudeModel(value: 'opus', name: 'Opus'),
      ClaudeModel(value: 'fable', name: 'Fable'),
      ClaudeModel(value: 'sonnet', name: 'Sonnet'),
      ClaudeModel(value: 'haiku', name: 'Haiku'),
    ],
    reported: false,
  );

  /// An empty catalog for a non-Claude backend before its session lists models.
  static const empty = ModelCatalog(models: [], reported: false);

  /// What the host sends is kept short and plain.
  static const _most = 32;

  /// The CLI's `models`, or null when there are none. The `default` row becomes
  /// [defaultValue]: the row with the same resolved model, else itself, kept
  /// first.
  static ModelCatalog? parse(
    Object? models, {
    String backend = defaultModelBackend,
  }) {
    if (models is! List) return null;
    final rows = <ClaudeModel>[];
    ClaudeModel? defaults;
    for (final row in models) {
      if (row is! Map || rows.length >= _most) continue;
      final value = row['value'];
      if (value is! String || !_plain(value, backend)) continue;
      if (value == ChatModel.defaultAlias) {
        defaults ??= _row(value, row, backend);
      } else if (!rows.any((m) => m.value == value)) {
        rows.add(_row(value, row, backend));
      }
    }
    String? defaultValue;
    if (defaults != null) {
      final id = defaults.resolvedModel;
      final twins = [
        for (final m in rows)
          if (id != null && (m.resolvedModel == id || m.value == id)) m,
      ];
      if (twins.isEmpty) {
        rows.insert(0, defaults);
        defaultValue = defaults.value;
      } else {
        // Two rows can name one model, with and without the 1M window.
        final wide = _window(defaults.value, id);
        defaultValue = twins
            .firstWhere(
              (m) => _window(m.value, m.resolvedModel) == wide,
              orElse: () => twins.first,
            )
            .value;
      }
    }
    if (rows.isEmpty) return null;
    return ModelCatalog(models: rows, defaultValue: defaultValue);
  }

  /// The row for an alias or a full id.
  ClaudeModel? of(String? valueOrId) {
    if (valueOrId == null) return null;
    final wanted = valueOrId == ChatModel.defaultAlias
        ? defaultValue
        : valueOrId;
    // No default known: not the first row with no resolved model either.
    if (wanted == null) return null;
    for (final m in models) {
      if (m.value == wanted) return m;
    }
    for (final m in models) {
      if (m.resolvedModel == wanted) return m;
    }
    return null;
  }

  static bool _plain(String value, [String backend = defaultModelBackend]) =>
      ChatModel.sendable(value, backend: backend) != null;

  static String? _window(String value, String? id) {
    final tag = RegExp(r'\[(\w+)\]$');
    return (tag.firstMatch(value) ?? tag.firstMatch(id ?? ''))
        ?.group(1)
        ?.toUpperCase();
  }

  static ClaudeModel _row(
    String value,
    Map<Object?, Object?> row,
    String backend,
  ) {
    final id = row['resolvedModel'];
    final resolved = id is String && _plain(id, backend) ? id : null;
    final display = row['displayName'];
    var shown = display is String
        ? display.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), '')
        : '';
    if (shown.length > 64) shown = shown.substring(0, 64);
    var name = ChatModel.shortName(resolved) ?? (shown.isEmpty ? value : shown);
    final window = _window(value, resolved);
    if (window != null && !name.toUpperCase().contains(window)) {
      name = '$name · $window';
    }
    // The relay names the levels as `effortLevels`, the CLI as two fields.
    var levels = row['effortLevels'];
    if (levels is! List) {
      final named = row['supportedEffortLevels'];
      levels = row['supportsEffort'] != true
          ? const <String>[]
          : named is List && named.isNotEmpty
          ? named
          : ChatEffort.levels;
    }
    return ClaudeModel(
      value: value,
      name: name,
      resolvedModel: resolved,
      effortLevels: [
        for (final level in ChatEffort.levels)
          if (levels.contains(level)) level,
      ],
    );
  }
}

/// The backend used when a caller does not specify one.
const defaultModelBackend = 'claude';

/// The last list any Claude session reported, for Settings, whose default
/// model is every host's. In memory only.
final lastModelCatalog = ValueNotifier<ModelCatalog>(ModelCatalog.fallback);

/// Incremented whenever any host/backend catalog is reported or forgotten, so
/// callers that render per-backend catalogs (like the launcher) redraw without
/// overwriting Claude's [lastModelCatalog].
final modelCatalogVersion = ValueNotifier<int>(0);

/// The last list each host's sessions reported, keyed by `(host, backend)`, so
/// Claude and Antigravity models never overwrite each other on the same host.
final _hostCatalogs = <(String, String), ModelCatalog>{};

/// A session on [host] (running [backend]) listed [models].
void reportModelCatalog(
  ModelCatalog models, {
  String? host,
  String backend = defaultModelBackend,
}) {
  if (host != null) _hostCatalogs[(host, backend)] = models;
  // After the map: what listens here reads it.
  if (backend == defaultModelBackend) {
    lastModelCatalog.value = models;
  }
  modelCatalogVersion.value++;
}

/// [host]'s list for [backend]: the built-in Claude table for `claude` (or an
/// empty catalog for other backends) until one of its sessions has reported.
ModelCatalog hostModelCatalog(
  String host, {
  String backend = defaultModelBackend,
}) =>
    _hostCatalogs[(host, backend)] ??
    (backend == defaultModelBackend
        ? ModelCatalog.fallback
        : ModelCatalog.empty);

@visibleForTesting
void forgetModelCatalogs() {
  _hostCatalogs.clear();
  lastModelCatalog.value = ModelCatalog.fallback;
  modelCatalogVersion.value++;
}
