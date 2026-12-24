#!/usr/bin/env bash
# The test files of shard I (from 0) of N, for ci.yml's `test` jobs: the
# biggest files dealt out first, each to the shard with the least so far, by
# size, which stands in for how long a file takes. `flutter test
# --total-shards` is not used: it splits the tests inside each file, so every
# shard would still compile every file.
#
# usage: tool/test_shard.sh I N     the shard's files, one a line
#        tool/test_shard.sh check N every file is in exactly one of N shards
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C

all() { find test -name '*_test.dart' | sort; }

if [ "$1" = check ]; then
  diff <(all) <(for ((i = 0; i < $2; i++)); do "tool/test_shard.sh" "$i" "$2"; done | sort)
  echo "every test file is in exactly one of $2 shards"
  exit 0
fi

out=$(all | while read -r f; do echo "$(wc -c <"$f") $f"; done |
  sort -k1,1rn -k2 |
  awk -v s="$1" -v n="$2" '{
    m = 0
    for (i = 1; i < n; i++) if (load[i] < load[m]) m = i
    load[m] += $1
    if (m == s) print $2
  }')
# Nothing to run would be `flutter test` with no file, which runs them all.
[ -n "$out" ] || { echo "shard $1 of $2 has no test file" >&2; exit 1; }
echo "$out"
