#!/usr/bin/env bash
# One run of tools/e2e_desktop.sh in a few lines, on the run's summary page:
# e2e_summary.sh <job> <exit code> <log>. The desktop jobs are
# continue-on-error, so a run says success however many tests failed. It only
# reports: nothing here changes a job's result.
job=$1 rc=$2 log=$3

# The GitHub reporter's totals, over every flutter test of the run, and a ❌
# line for each test or phase that failed.
passed=$(grep -aoE '[0-9]+ tests? passed' "$log" | awk '{ n += $1 } END { print n + 0 }')
# The reporter lists some passed tests under one "Passing tests" group and
# leaves them out of its total (run 51319333281: 7 of 63).
grouped=$(awk '/group.*Passing tests/ { g = 1; next }
  /::endgroup::|##\[endgroup\]/ { g = 0 }
  g && /^✅ / { n++ } END { print n + 0 }' "$log")
passed=$((passed + grouped))
failed=$(grep -aoE 'tests? passed, [0-9]+ failed' "$log" | awk '{ n += $(NF - 1) } END { print n + 0 }')
names=$(grep -a '❌' "$log" | sed -e 's/\r$//' -e 's/^.*❌ *//' -e 's/ (failed)$//' | sort -u)

head="$job: $passed passed, $failed failed"
if [ "$rc" != 0 ] || [ "$failed" != 0 ] || [ -n "$names" ]; then
  [ "$failed" = 0 ] && head="$head (exit $rc)"
  # An annotation is one line.
  echo "::error title=$job::$head$([ -n "$names" ] && printf '%s' " — $names" | tr '\n' ';' | cut -c1-600)"
  mark=❌
else
  mark=✅
fi
{
  echo "$mark $head"
  if [ -n "$names" ]; then printf '%s\n' "$names" | cut -c1-200 | sed 's/^/- /'; fi
  echo
} >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
