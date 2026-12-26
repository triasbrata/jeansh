import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/shard_plan.dart';

void main() {
  test('reads seconds and names, and refuses any other line', () {
    expect(readDurations('# head\n\n456\t@shard0\n1.5\ta: b | c, d\r\n'), {
      '@shard0': 456,
      'a: b | c, d': 1.5,
    });
    expect(() => readDurations('12 a name'), throwsFormatException);
  });

  test('gives the longest first to the shard with the least, shard 0 '
      'starting with what it runs besides', () {
    final seconds = {'@shard0': 50.0, 'a': 60.0, 'b': 40.0, 'c': 30.0};
    expect(planShards(seconds, 2), {'a': 1, 'b': 0, 'c': 1});
  });

  test('a test the table does not know goes by its place in the file', () {
    final plan = planShards({'a': 1}, 3);
    expect(shardOf(plan, 'a', 7, 3), 0);
    expect(shardOf(plan, 'new', 7, 3), 1);
  });

  // With the real table and the workflow's own shard count: every test in one
  // shard, and no shard far from its share, which is what a run's wait is.
  test('the desktop table splits evenly across the shards e2e.yml runs', () {
    final seconds = readDurations(
      File('e2e/desktop_durations.tsv').readAsStringSync(),
    );
    final workflow = File('.github/workflows/e2e.yml').readAsStringSync();
    final job = workflow.substring(workflow.indexOf('\n  desktop:\n'));
    final shards = RegExp(r'shard: \[([\d, ]+)\]')
        .firstMatch(job)![1]!
        .split(',')
        .length;
    final plan = planShards(seconds, shards);
    expect(plan.length, seconds.length - 1);

    final load = List<double>.filled(shards, 0);
    load[0] = seconds[shardZeroExtra]!;
    plan.forEach((name, shard) => load[shard] += seconds[name]!);
    final share = load.reduce((a, b) => a + b) / shards;
    for (final s in load) {
      expect(s, closeTo(share, share * 0.05), reason: '$load');
    }
    // Setup and the build take about 4 minutes more of the 25 a shard has.
    expect(share, lessThan(21 * 60), reason: 'add a shard');
  });
}
