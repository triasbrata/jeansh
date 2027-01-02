/// What a database gave an agent (#548): the JSON the app sends the helper,
/// which is also the tool's text, so every device draws its card from the
/// conversation itself.
library;

import 'dart:convert';

import '../safety/safety_gate.dart';
import 'db_identity.dart';

/// Where a question to the user stands.
enum DbAskState {
  asking,

  /// Tapped here; waiting to hear whether this tap was first.
  allowed,
  running,
  done,
  denied,
  elsewhere,
  gone,
  failed,
}

/// Tool name of the database query MCP tool.
const dbQueryTool = 'mcp__jeansh-db__query';

/// Maximum rows or documents kept on a parsed [DbAiResult] card.
const dbCardMaxRows = 50;

/// The word a masked value is replaced with.
const maskedValue = '••••••';

/// One result, already masked and cut down.
class DbAiResult {
  const DbAiResult({
    required this.name,
    required this.engine,
    required this.statement,
    this.connection = '',
    this.env = DbEnvironment.none,
    this.write = false,
    this.columns,
    this.rows = const [],
    this.docs,
    this.value,
    this.schema,
    this.rowCount = 0,
    this.affected = 0,
    this.truncated = false,
    this.masked = const [],
    this.ms = 0,
    this.ranOn = '',
    this.receivedCount,
    this.valueCount,
  });

  /// The first 16 characters of the connection's fingerprint.
  final String connection;
  final String name;
  final String engine;
  final DbEnvironment env;
  final String statement;
  final bool write;

  /// SQL's columns, `(name, type)`; null where the engine has none.
  final List<(String, String)>? columns;
  final List<List<Object?>> rows;

  /// MongoDB's documents.
  final List<Object?>? docs;

  /// Redis's reply.
  final Object? value;

  /// The schema tool's answer.
  final Object? schema;

  /// How many the query gave, which [rows] may not all hold.
  final int rowCount;
  final int affected;
  final bool truncated;
  final List<String> masked;
  final int ms;

  /// The device that ran it.
  final String ranOn;

  /// How many rows or documents were returned before capping, if capped.
  final int? receivedCount;

  /// How many items or fields a Redis [value] had before capping, if capped.
  final int? valueCount;

  /// How many rows or documents were returned before any card row cap.
  int get got => receivedCount ?? docs?.length ?? rows.length;

  /// Whether a Redis list or map [value] was capped for display.
  bool get hasPartialValue => valueCount != null;

  String get label => '$name · $engine';

  Map<String, dynamic> toJson() => {
    'connection': connection,
    'name': name,
    'engine': engine,
    'env': envWord(env),
    'statement': statement,
    'class': write ? 'write' : 'read',
    if (columns case final columns?) ...{
      'columns': [
        for (final (name, type) in columns) {'name': name, 'type': type},
      ],
      'rows': rows,
    },
    'docs': ?docs,
    'value': ?value,
    'schema': ?schema,
    'row_count': rowCount,
    'affected': affected,
    'truncated': truncated,
    'masked': masked,
    'ms': ms,
    'ran_on': ranOn,
  };

  /// Null for a tool's text that is not a result: a refusal is a plain
  /// sentence.
  ///
  /// When [maxRows] is positive, [rows], [docs], and Redis list/map [value]s
  /// are capped to at most [maxRows] items so long conversations keep bounded
  /// memory, while [rowCount] and [got] preserve the full counts.
  static DbAiResult? parse(String text, {int? maxRows = dbCardMaxRows}) {
    final trimmed = text.trimLeft();
    if (!trimmed.startsWith('{')) return null;
    final Object? json;
    try {
      json = jsonDecode(trimmed);
    } on FormatException {
      return null;
    }
    if (json is! Map<Object?, Object?> ||
        json['name'] is! String ||
        json['engine'] is! String ||
        json['statement'] is! String) {
      return null;
    }
    final map = json;
    int count(String key) => map[key] is int ? map[key] as int : 0;
    String text0(String key) => map[key] is String ? map[key] as String : '';
    final columns = map['columns'];
    final rawRows = map['rows'];
    final masked = map['masked'];
    final rawDocs = map['docs'];
    final parsedRows = rawRows is List
        ? [
            for (final r in rawRows)
              if (r is List) r,
          ]
        : const <List<Object?>>[];
    final cap = maxRows != null && maxRows > 0 ? maxRows : null;
    final rows = cap != null && parsedRows.length > cap
        ? parsedRows.sublist(0, cap)
        : parsedRows;
    final docs = rawDocs is List
        ? (cap != null && rawDocs.length > cap
              ? rawDocs.sublist(0, cap)
              : rawDocs)
        : null;
    var value = map['value'];
    int? receivedCount;
    int? valueCount;
    if (rawDocs is List) {
      if (rawDocs.length > docs!.length) receivedCount = rawDocs.length;
    } else if (rawRows is List) {
      if (parsedRows.length > rows.length) receivedCount = parsedRows.length;
    } else if (cap != null && value is List && value.length > cap) {
      valueCount = value.length;
      value = value.sublist(0, cap);
    } else if (cap != null && value is Map && value.length > cap) {
      valueCount = value.length;
      value = {
        for (final entry in value.entries.take(cap)) entry.key: entry.value,
      };
    }
    return DbAiResult(
      connection: text0('connection'),
      name: map['name'] as String,
      engine: map['engine'] as String,
      env: envOfLabel(map['env']),
      statement: map['statement'] as String,
      write: map['class'] == 'write',
      columns: columns is List
          ? [
              for (final c in columns)
                if (c is Map) ('${c['name']}', '${c['type'] ?? ''}'),
            ]
          : null,
      rows: rows,
      docs: docs,
      value: value,
      schema: map['schema'],
      rowCount: count('row_count'),
      affected: count('affected'),
      truncated: map['truncated'] == true,
      masked: masked is List ? [...masked.whereType<String>()] : const [],
      ms: count('ms'),
      ranOn: text0('ran_on'),
      receivedCount: receivedCount,
      valueCount: valueCount,
    );
  }
}

/// Parses [raw] as a [DbAiResult] for [toolName] when it succeeded, before any
/// display truncation is applied.
DbAiResult? parseDbToolResult(
  String toolName,
  String raw, {
  bool failed = false,
  bool skipped = false,
  int? maxRows = dbCardMaxRows,
}) {
  if (failed || skipped || toolName != dbQueryTool) return null;
  return DbAiResult.parse(raw, maxRows: maxRows);
}

/// `4,812`.
String thousands(int n) =>
    '$n'.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');

/// `34 ms`, `1.9 s`.
String took(int ms) =>
    ms < 1000 ? '$ms ms' : '${(ms / 1000).toStringAsFixed(1)} s';

String _count(int n, String one) => '${thousands(n)} $one${n == 1 ? '' : 's'}';

/// What a read gave, in the engine's words: `6 rows`, `2 documents`,
/// `4 fields`.
String dbSize(DbAiResult r) {
  if (r.docs != null) {
    return _count(r.rowCount > 0 ? r.rowCount : r.got, 'document');
  }
  if (r.columns != null) {
    return _count(r.rowCount > 0 ? r.rowCount : r.got, 'row');
  }
  if (r.schema != null) return 'Schema';
  return switch (r.value) {
    final Map map => _count(r.valueCount ?? map.length, 'field'),
    final List list => _count(r.valueCount ?? list.length, 'item'),
    null => 'No value',
    _ => '1 value',
  };
}

/// How a call ran that another device was tapped for.
typedef DbOutcome = ({bool allowed, int? affected, String error});

/// What a write did: `1,198 rows updated`.
String dbAffected(DbAiResult r) => dbChanged(r.engine, r.statement, r.affected);

/// [dbAffected] from what is known without a result.
String dbChanged(String engine, String statement, int affected) {
  final verb = switch (statement.trimLeft().split(RegExp(r'\s')).first) {
    final w when w.toUpperCase() == 'UPDATE' => 'updated',
    final w when w.toUpperCase() == 'DELETE' => 'deleted',
    final w when w.toUpperCase() == 'INSERT' => 'inserted',
    _ => 'affected',
  };
  // Redis mostly answers `OK` and counts nothing.
  if (engine == 'redis' && affected == 0) return 'Done';
  final one = switch (engine) {
    'mongodb' => 'document',
    'redis' => 'item',
    _ => 'row',
  };
  return '${_count(affected, one)} $verb';
}
