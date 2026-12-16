import 'dart:convert';

/// One slice of a field's bar: a type, or a value when the field takes few.
class SchemaSegment {
  const SchemaSegment(this.label, this.count, this.filter);

  /// `string`, or `"free"`.
  final String label;
  final int count;

  /// The Find filter that picks the documents of this slice.
  final Map<String, Object?> filter;
}

/// What a sample says about one field.
class SchemaField {
  const SchemaField({
    required this.path,
    required this.present,
    required this.sampled,
    required this.types,
    required this.values,
  });

  /// `email`, or `address.city` for a field inside an object.
  final String path;

  /// Documents of the sample that have it.
  final int present;
  final int sampled;

  /// Type name to how many documents have the field as that type (a field
  /// that is an array of mixed things counts once, as `array`).
  final Map<String, int> types;

  /// Value text to count, when the field took few different values; empty
  /// otherwise.
  final List<SchemaSegment> values;

  int get missing => sampled - present;

  double share(int count) => sampled == 0 ? 0 : count / sampled;

  /// The slices the bar shows: the values when there are few, else the types.
  List<SchemaSegment> get segments => values.isNotEmpty
      ? values
      : [for (final e in types.entries) _typeSegment(e.key, e.value)];

  SchemaSegment _typeSegment(String type, int count) => SchemaSegment(
    type,
    count,
    type == 'null'
        ? {path: null}
        : {
            path: {r'$type': _bsonAlias[type] ?? type},
          },
  );

  /// Documents that lack the field.
  Map<String, Object?> get missingFilter => {
    path: {r'$exists': false},
  };
}

/// The result of reading a sample.
class SchemaReport {
  const SchemaReport({required this.sampled, required this.fields});

  final int sampled;
  final List<SchemaField> fields;
}

const _bsonAlias = {
  'string': 'string',
  'ObjectId': 'objectId',
  'date': 'date',
  'long': 'long',
  'int': 'int',
  'double': 'double',
  'decimal': 'decimal',
  'bool': 'bool',
  'object': 'object',
  'array': 'array',
  'binData': 'binData',
  'regex': 'regex',
};

/// The BSON type name of a value as the Extended JSON reader hands it over.
String mongoTypeName(Object? v) => switch (v) {
  null => 'null',
  String _ => 'string',
  bool _ => 'bool',
  int _ => 'int',
  double _ => 'double',
  List _ => 'array',
  {r'$oid': _} => 'ObjectId',
  {r'$date': _} => 'date',
  {r'$numberLong': _} => 'long',
  {r'$numberInt': _} => 'int',
  {r'$numberDouble': _} => 'double',
  {r'$numberDecimal': _} => 'decimal',
  {r'$binary': _} => 'binData',
  {r'$regularExpression': _} => 'regex',
  Map _ => 'object',
  _ => 'other',
};

const _maxFields = 200;
const _maxDepth = 2;

/// Reads [docs] (a sample) into a per-field report: which types each field
/// has and in how many documents it is there at all. A field with few
/// different scalar values gets those values as its slices. Fields inside
/// objects are listed by dotted path, down two levels.
SchemaReport analyzeSchema(List<Map<String, Object?>> docs) {
  final order = <String>[];
  final present = <String, int>{};
  final types = <String, Map<String, int>>{};
  final values = <String, Map<String, int>>{};
  final raw = <String, Map<String, Object?>>{};
  // Values of a field in one document are counted once per document.
  for (final doc in docs) {
    final seen = <String>{};
    void walk(Map<String, Object?> m, String prefix, int depth) {
      for (final e in m.entries) {
        final path = prefix.isEmpty ? e.key : '$prefix.${e.key}';
        if (!present.containsKey(path)) {
          if (order.length >= _maxFields) continue;
          order.add(path);
          present[path] = 0;
          types[path] = {};
          values[path] = {};
          raw[path] = {};
        }
        if (!seen.add(path)) continue;
        present[path] = present[path]! + 1;
        final t = mongoTypeName(e.value);
        types[path]![t] = (types[path]![t] ?? 0) + 1;
        if (t == 'string' || t == 'bool' || t == 'int' || t == 'double') {
          final key = jsonEncode(e.value);
          values[path]![key] = (values[path]![key] ?? 0) + 1;
          raw[path]![key] = e.value;
        }
        if (t == 'object' && depth < _maxDepth) {
          walk((e.value! as Map).cast<String, Object?>(), path, depth + 1);
        }
      }
    }

    walk(doc, '', 1);
  }
  final fields = <SchemaField>[];
  for (final path in order) {
    final p = present[path]!;
    final t = types[path]!;
    final v = values[path]!;
    final scalar = t.keys.every(
      (k) => k == 'string' || k == 'bool' || k == 'int' || k == 'double',
    );
    final few = scalar && v.isNotEmpty && v.length <= 5 && v.length * 2 <= p;
    final sorted = [for (final e in t.entries) e]
      ..sort((a, b) => b.value.compareTo(a.value));
    fields.add(
      SchemaField(
        path: path,
        present: p,
        sampled: docs.length,
        types: {for (final e in sorted) e.key: e.value},
        values: few
            ? [
                for (final e
                    in (v.entries.toList()
                      ..sort((a, b) => b.value.compareTo(a.value))))
                  SchemaSegment(e.key, e.value, {path: raw[path]![e.key]}),
              ]
            : const [],
      ),
    );
  }
  return SchemaReport(sampled: docs.length, fields: fields);
}
