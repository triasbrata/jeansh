/// The VM's CPU samples, as `getPerfettoCpuSamples` gives them (a Perfetto
/// trace), rewritten as the pprof profile Pyroscope takes. Only the fields the
/// VM writes are read (`runtime/vm/profiler_service.cc`).
library;

import 'dart:convert';
import 'dart:typed_data';

class Pprof {
  const Pprof(this.bytes, {required this.samples, required this.fromMicros});

  final Uint8List bytes;
  final int samples;

  /// The first sample, in microseconds since the epoch.
  final int fromMicros;
}

/// Null when the trace holds no sample. [vmNowMicros] and [wallNowMicros] are
/// one moment on the VM's clock and on the wall's.
Pprof? perfettoToPprof(
  Uint8List trace, {
  required int periodMicros,
  required int vmNowMicros,
  required int wallNowMicros,
}) {
  final names = <int, String>{};
  final paths = <int, String>{};
  final mappings = <int, int>{}; // mapping → path
  final frames = <int, (int, int)>{}; // frame → (name, mapping)
  final stacks = <int, List<int>>{}; // callstack → frames, root first
  final counts = <int, int>{};
  int? firstNanos, lastNanos;

  void interned(Uint8List data) {
    for (final (field, value) in protoFields(data)) {
      if (value is! Uint8List) continue;
      var iid = 0, name = 0, mapping = 0;
      String? text;
      final list = <int>[];
      for (final (f, v) in protoFields(value)) {
        switch ((field, f)) {
          case (_, 1):
            iid = v as int;
          case (5 || 17, 2): // function_names, mapping_paths
            text = utf8.decode(v as Uint8List, allowMalformed: true);
          case (6, 2): // frames: the function's name
            name = v as int;
          case (6, 3): // frames: its mapping
            mapping = v as int;
          case (7, 2): // callstacks
            list.add(v as int);
          case (19, 7): // mappings: its path
            mapping = v as int;
        }
      }
      switch (field) {
        case 5:
          names[iid] = text ?? '';
        case 17:
          paths[iid] = text ?? '';
        case 6:
          frames[iid] = (name, mapping);
        case 7:
          stacks[iid] = list;
        case 19:
          mappings[iid] = mapping;
      }
    }
  }

  for (final (field, packet) in protoFields(trace)) {
    if (field != 1 || packet is! Uint8List) continue;
    var nanos = 0;
    int? stack;
    for (final (f, v) in protoFields(packet)) {
      switch (f) {
        case 8: // timestamp
          nanos = v as int;
        case 12: // interned_data
          interned(v as Uint8List);
        case 66: // perf_sample
          for (final (g, w) in protoFields(v as Uint8List)) {
            if (g == 4) stack = w as int; // callstack_iid
          }
      }
    }
    if (stack == null) continue;
    counts[stack] = (counts[stack] ?? 0) + 1;
    if (firstNanos == null || nanos < firstNanos) firstNanos = nanos;
    if (lastNanos == null || nanos > lastNanos) lastNanos = nanos;
  }
  if (counts.isEmpty) return null;

  final strings = <String, int>{'': 0};
  int str(String s) => strings.putIfAbsent(s, () => strings.length);
  List<int> valueType(String type, String unit) =>
      (ProtoWriter()
            ..number(1, str(type))
            ..number(2, str(unit)))
          .take();

  final out = ProtoWriter()
    ..bytes(1, valueType('samples', 'count'))
    ..bytes(1, valueType('cpu', 'nanoseconds'));
  var total = 0;
  final used = <int>{};
  for (final MapEntry(key: stack, value: count) in counts.entries) {
    total += count;
    final sample = ProtoWriter();
    // pprof wants the leaf first.
    for (final frame in (stacks[stack] ?? const <int>[]).reversed) {
      used.add(frame);
      sample.number(1, frame);
    }
    sample
      ..number(2, count)
      ..number(2, count * periodMicros * 1000);
    out.bytes(2, sample.take());
  }
  // One location and one function for each frame, numbered as the frame is.
  final at = RegExp(r':(\d+):\d+$');
  for (final frame in used) {
    final (name, mapping) = frames[frame] ?? (0, 0);
    var path = paths[mappings[mapping]] ?? '';
    final line = at.firstMatch(path);
    if (line != null) path = path.substring(0, line.start);
    out
      ..bytes(
        4,
        (ProtoWriter()
              ..number(1, frame)
              ..bytes(4, (ProtoWriter()..number(1, frame)).take()))
            .take(),
      )
      ..bytes(
        5,
        (ProtoWriter()
              ..number(1, frame)
              ..number(2, str(_shortName(names[name] ?? '?')))
              ..number(4, str(shortPath(path)))
              ..number(5, line == null ? 0 : int.parse(line[1]!)))
            .take(),
      );
  }
  final from = wallNowMicros - (vmNowMicros - firstNanos! ~/ 1000);
  out
    ..number(9, from * 1000)
    ..number(10, lastNanos! - firstNanos)
    ..bytes(11, valueType('cpu', 'nanoseconds'))
    ..number(12, periodMicros * 1000);
  for (final s in strings.keys) {
    out.bytes(6, utf8.encode(s));
  }
  return Pprof(out.take(), samples: total, fromMicros: from);
}

/// A source's path without where it sits on this machine, which names its
/// user: a file's starts at its package, at `lib/` for the app's own, and
/// outside any `lib` is its name alone. `package:` and `dart:` ones say
/// nothing of the machine.
String shortPath(String path) {
  if (!path.startsWith('file:') && !path.startsWith('/')) return path;
  final parts = [
    for (final part in path.split('/'))
      if (part.isNotEmpty && part != 'file:') part,
  ];
  final lib = parts.lastIndexOf('lib');
  if (lib < 1) return parts.isEmpty ? '' : parts.last;
  final rest = parts.sublist(lib).join('/');
  final package = parts[lib - 1];
  final under = lib < 2 ? '' : parts[lib - 2];
  if (under == 'packages') return 'flutter/packages/$package/$rest';
  if (under == 'third_party' ||
      under == 'pkg' ||
      parts.contains('.pub-cache')) {
    return '$package/$rest';
  }
  return rest;
}

/// A native frame is named for its library's whole path: the file alone.
String _shortName(String name) =>
    name.startsWith('[Native] ') && name.contains('/')
    ? '[Native] ${name.substring(name.lastIndexOf('/') + 1)}'
    : name;

/// The fields of one protobuf message: an int for a varint, the bytes for a
/// length-delimited one; fixed-width fields are passed over.
Iterable<(int, Object)> protoFields(Uint8List data) sync* {
  var i = 0;
  int varint() {
    var value = 0, shift = 0;
    while (true) {
      final b = data[i++];
      value |= (b & 0x7f) << shift;
      if (b < 0x80) return value;
      shift += 7;
    }
  }

  while (i < data.length) {
    final key = varint();
    switch (key & 7) {
      case 0:
        yield (key >> 3, varint());
      case 2:
        final length = varint();
        yield (key >> 3, Uint8List.sublistView(data, i, i += length));
      case 1:
        i += 8;
      case 5:
        i += 4;
      default:
        throw const FormatException('not a protobuf message');
    }
  }
}

class ProtoWriter {
  final _out = BytesBuilder();

  void _varint(int v) {
    while (v >= 0x80 || v < 0) {
      _out.addByte((v & 0x7f) | 0x80);
      v = v >>> 7;
    }
    _out.addByte(v);
  }

  void number(int field, int v) {
    _varint(field << 3);
    _varint(v);
  }

  void bytes(int field, List<int> v) {
    _varint(field << 3 | 2);
    _varint(v.length);
    _out.add(v);
  }

  Uint8List take() => _out.takeBytes();
}
