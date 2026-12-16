import 'redis_ops.dart';

/// One entry of a stream: its ID and its field/value pairs, in order.
class StreamEntry {
  const StreamEntry(this.id, this.fields);

  final String id;
  final List<(String, String)> fields;

  /// Milliseconds since the epoch the ID was made at.
  int? get millis => int.tryParse(id.split('-').first);

  DateTime? get time => millis == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(millis!, isUtc: true);
}

/// One page of XRANGE: [next] is where the following page starts, null when
/// the stream ended.
class StreamPage {
  const StreamPage(this.entries, this.next);

  final List<StreamEntry> entries;
  final String? next;
}

/// A consumer group, as XINFO GROUPS gives it.
class StreamGroup {
  const StreamGroup({
    required this.name,
    required this.consumers,
    required this.pending,
    required this.lastDelivered,
  });

  final String name;
  final int consumers;
  final int pending;
  final String lastDelivered;
}

/// A consumer of a group, as XINFO CONSUMERS gives it.
class StreamConsumer {
  const StreamConsumer({
    required this.name,
    required this.pending,
    required this.idleMs,
  });

  final String name;
  final int pending;
  final int idleMs;
}

/// One delivered entry not yet acknowledged, as XPENDING lists it.
class PendingEntry {
  const PendingEntry({
    required this.id,
    required this.consumer,
    required this.idleMs,
    required this.deliveries,
  });

  final String id;
  final String consumer;
  final int idleMs;
  final int deliveries;
}

/// The id right after [id]: `1-5` is followed by `1-6`. Where XRANGE's
/// exclusive `(` is not known (before Redis 6.2) this is how a page goes on.
String nextStreamId(String id) {
  final parts = id.split('-');
  final ms = parts.first;
  final seq = parts.length > 1 ? BigInt.tryParse(parts[1]) : BigInt.zero;
  return '$ms-${(seq ?? BigInt.zero) + BigInt.one}';
}

/// XACK, as one command.
List<String> xackCommand(String key, String group, List<String> ids) => [
  'XACK',
  key,
  group,
  ...ids,
];

/// XCLAIM: [consumer] takes the entries, whatever their idle time ([minIdleMs]
/// 0), which is what moving a stuck entry on means.
List<String> xclaimCommand(
  String key,
  String group,
  String consumer,
  List<String> ids, {
  int minIdleMs = 0,
}) => ['XCLAIM', key, group, consumer, '$minIdleMs', ...ids];

/// XDEL, as one command.
List<String> xdelCommand(String key, List<String> ids) => ['XDEL', key, ...ids];

/// A stream's reads. The writes above are built here and sent by whoever has
/// asked the safety gate.
extension RedisStreamOps on RedisOps {
  Future<int> streamLength(String key) async =>
      (await client.command(['XLEN', key])) as int;

  /// Up to [count] entries from [start] (inclusive; `-` is the beginning).
  Future<StreamPage> streamPage(
    String key, {
    String start = '-',
    int count = 100,
  }) async {
    final reply = await client.command([
      'XRANGE',
      key,
      start,
      '+',
      'COUNT',
      '$count',
    ]) as List<Object?>;
    final entries = [
      for (final e in reply)
        if (e is List && e.length == 2)
          StreamEntry(e[0]! as String, _pairs(e[1] as List?)),
    ];
    return StreamPage(
      entries,
      entries.length < count ? null : nextStreamId(entries.last.id),
    );
  }

  /// The last [count] entries, newest first.
  Future<List<StreamEntry>> streamLast(String key, {int count = 100}) async {
    final reply = await client.command([
      'XREVRANGE',
      key,
      '+',
      '-',
      'COUNT',
      '$count',
    ]) as List<Object?>;
    return [
      for (final e in reply)
        if (e is List && e.length == 2)
          StreamEntry(e[0]! as String, _pairs(e[1] as List?)),
    ];
  }

  Future<List<StreamGroup>> streamGroups(String key) async {
    final reply =
        await client.command(['XINFO', 'GROUPS', key]) as List<Object?>;
    return [
      for (final g in reply)
        if (g is List)
          () {
            final m = _map(g);
            return StreamGroup(
              name: '${m['name']}',
              consumers: _int(m['consumers']),
              pending: _int(m['pending']),
              lastDelivered: '${m['last-delivered-id']}',
            );
          }(),
    ];
  }

  Future<List<StreamConsumer>> streamConsumers(String key, String group) async {
    final reply = await client.command([
      'XINFO',
      'CONSUMERS',
      key,
      group,
    ]) as List<Object?>;
    return [
      for (final c in reply)
        if (c is List)
          () {
            final m = _map(c);
            return StreamConsumer(
              name: '${m['name']}',
              pending: _int(m['pending']),
              idleMs: _int(m['idle']),
            );
          }(),
    ];
  }

  /// The group's first [count] pending entries.
  Future<List<PendingEntry>> streamPending(
    String key,
    String group, {
    int count = 100,
  }) async {
    final reply = await client.command([
      'XPENDING',
      key,
      group,
      '-',
      '+',
      '$count',
    ]) as List<Object?>;
    return [
      for (final e in reply)
        if (e is List && e.length >= 4)
          PendingEntry(
            id: '${e[0]}',
            consumer: '${e[1]}',
            idleMs: _int(e[2]),
            deliveries: _int(e[3]),
          ),
    ];
  }
}

List<(String, String)> _pairs(List? flat) => [
  if (flat != null)
    for (var i = 0; i + 1 < flat.length; i += 2)
      ('${flat[i]}', '${flat[i + 1]}'),
];

Map<String, Object?> _map(List flat) => {
  for (var i = 0; i + 1 < flat.length; i += 2) '${flat[i]}': flat[i + 1],
};

int _int(Object? v) => v is int ? v : int.tryParse('$v') ?? 0;
