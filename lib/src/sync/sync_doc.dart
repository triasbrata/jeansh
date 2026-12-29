/// What settings sync keeps: items, when each of their fields changed, and how
/// two devices' copies become one. No files and no settings here.
library;

import 'dart:convert';

/// The year 10000 in milliseconds: a time past it is nonsense.
const _maxMs = 253402300800000;

/// When something changed, on a clock that never goes backwards: the time, a
/// count for changes the time cannot tell apart, and the device, which settles
/// a tie the same way everywhere.
class Stamp implements Comparable<Stamp> {
  const Stamp(this.ms, this.count, this.device);

  /// Older than any change: a value nobody chose.
  static const zero = Stamp(0, 0, '');

  final int ms;
  final int count;
  final String device;

  @override
  int compareTo(Stamp other) => ms != other.ms
      ? ms.compareTo(other.ms)
      : count != other.count
      ? count.compareTo(other.count)
      : device.compareTo(other.device);

  bool isAfter(Stamp other) => compareTo(other) > 0;

  List<Object> toJson() => [ms, count, device];

  static Stamp? fromJson(Object? json) {
    if (json case [final int ms, final int count, final String device]
        when ms >= 0 &&
            ms < _maxMs &&
            count >= 0 &&
            count < 0x7fffffff &&
            device.length <= 64) {
      return Stamp(ms, count, device);
    }
    return null;
  }
}

/// Hands out [Stamp]s, each after every one it has handed out or [observe]d,
/// whatever the wall clock says.
class SyncClock {
  SyncClock(this.device, this.now, {this.ms = 0, this.count = 0});

  final String device;
  final DateTime Function() now;
  int ms;
  int count;

  Stamp next() {
    final wall = now().millisecondsSinceEpoch;
    if (wall > ms) {
      ms = wall;
      count = 0;
    } else {
      count++;
    }
    return Stamp(ms, count, device);
  }

  void observe(Stamp seen) {
    if (seen.ms > ms || seen.ms == ms && seen.count > count) {
      ms = seen.ms;
      count = seen.count;
    }
  }
}

typedef SyncField = ({Stamp at, Object? value});

/// One host, profile, setting or query: its fields, each with the time it last
/// changed, and the mark a deletion leaves.
class SyncItem {
  SyncItem({Map<String, SyncField>? fields, this.gone}) : fields = fields ?? {};

  final Map<String, SyncField> fields;

  /// When it was deleted. A field changed since brings it back.
  Stamp? gone;

  bool get alive =>
      fields.isNotEmpty &&
      (gone == null || fields.values.any((f) => f.at.isAfter(gone!)));

  Map<String, Object?> get values => {
    for (final e in fields.entries) e.key: e.value.value,
  };

  /// Every stamp in it, for the clock to see.
  Iterable<Stamp> get stamps => [?gone, for (final f in fields.values) f.at];

  /// Takes what is newer in [other].
  void merge(SyncItem other) {
    if (other.gone case final theirs?
        when gone == null || theirs.isAfter(gone!)) {
      gone = theirs;
    }
    for (final e in other.fields.entries) {
      final mine = fields[e.key];
      if (mine == null || e.value.at.isAfter(mine.at)) fields[e.key] = e.value;
    }
  }

  /// A deleted item is its mark alone, unless [whole].
  Map<String, Object?> toJson({bool whole = false}) => {
    'gone': ?gone?.toJson(),
    if (alive || whole && fields.isNotEmpty)
      'f': {
        for (final e in fields.entries)
          e.key: [e.value.at.toJson(), e.value.value],
      },
  };

  /// What [toJson] wrote, as it is: whether its values are acceptable is the
  /// reader's to check.
  static SyncItem fromJson(Object? json) {
    final item = SyncItem();
    if (json is! Map) return item;
    item.gone = Stamp.fromJson(json['gone']);
    if (json['f'] case final Map<dynamic, dynamic> fields) {
      for (final e in fields.entries) {
        if (e.value case [final at, final value]) {
          final stamp = Stamp.fromJson(at);
          if (stamp != null) {
            item.fields['${e.key}'] = (at: stamp, value: value);
          }
        }
      }
    }
    return item;
  }
}

/// [value] as JSON with every map's keys in order, so equal values read equal.
String canonical(Object? value) => jsonEncode(_sorted(value));

Object? _sorted(Object? value) => switch (value) {
  final Map<dynamic, dynamic> map => {
    for (final key in map.keys.map((k) => '$k').toList()..sort())
      key: _sorted(map[key]),
  },
  final List<dynamic> list => [for (final e in list) _sorted(e)],
  _ => value,
};
