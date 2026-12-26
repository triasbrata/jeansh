/// Which shard each desktop smoke test runs in (JEANSH_E2E_SHARD=i/n),
/// balanced by the seconds in e2e/desktop_durations.tsv: the longest first,
/// each to the shard with the least so far. test/e2e_shard_plan_test.dart
/// holds it to that.
library;

/// The table's line for what shard 0 runs beside its tests.
const shardZeroExtra = '@shard0';

/// {name: seconds} from `seconds<TAB>name` lines; blank lines and # comments
/// are skipped, and any other line throws.
Map<String, double> readDurations(String table) {
  final seconds = <String, double>{};
  for (final line in table.split('\n').map((l) => l.trimRight())) {
    if (line.isEmpty || line.startsWith('#')) continue;
    final tab = line.indexOf('\t');
    if (tab < 0) throw FormatException('want "seconds<TAB>name"', line);
    seconds[line.substring(tab + 1)] = double.parse(line.substring(0, tab));
  }
  return seconds;
}

/// {name: shard} for every test of [seconds]. The same table gives the same
/// plan in every shard's process.
Map<String, int> planShards(Map<String, double> seconds, int shards) {
  final load = List<double>.filled(shards, 0);
  load[0] = seconds[shardZeroExtra] ?? 0;
  final names = seconds.keys.where((n) => n != shardZeroExtra).toList()
    ..sort((a, b) {
      final longer = seconds[b]!.compareTo(seconds[a]!);
      return longer != 0 ? longer : a.compareTo(b);
    });
  final plan = <String, int>{};
  for (final name in names) {
    var least = 0;
    for (var i = 1; i < shards; i++) {
      if (load[i] < load[least]) least = i;
    }
    plan[name] = least;
    load[least] += seconds[name]!;
  }
  return plan;
}

/// The shard of the test [name], the [declared]th of its file: the plan's, or
/// by its place for a test the table does not know (a new or renamed one, or
/// one Linux skips), so that no test is left out.
int shardOf(Map<String, int> plan, String name, int declared, int shards) =>
    plan[name] ?? declared % shards;
