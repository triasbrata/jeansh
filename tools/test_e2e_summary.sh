#!/usr/bin/env bash
# tools/e2e_summary.sh against the lines the GitHub reporter and the phases
# print.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fails=0
run() { # NAME RC LOG-TEXT
  printf '%s\n' "$3" >"$tmp/log"
  : >"$tmp/summary"
  GITHUB_STEP_SUMMARY=$tmp/summary bash tools/e2e_summary.sh job "$2" "$tmp/log" >"$tmp/out"
}
has() { # NAME FILE TEXT
  if grep -qF -- "$3" "$tmp/$2"; then echo "ok: $1"; else
    echo "FAIL: $1"; cat "$tmp/$2"; fails=1; fi
}

run pass 0 '🎉 54 tests passed.'
has 'a green run' summary '✅ job: 54 passed, 0 failed'
if [ -s "$tmp/out" ]; then echo 'FAIL: a green run annotated'; fails=1; else echo 'ok: no annotation when green'; fi

run grouped 0 '::group::✅ Passing tests
✅ agent mode: one
✅ agent mode: two
::endgroup::
::group::✅ agent mode: three
::endgroup::
🎉 3 tests passed.'
has 'the Passing tests group is in the total already' summary '✅ job: 3 passed, 0 failed'

run lost 1 '::group::✅ Passing tests
✅ agent mode: two
::endgroup::
🎉 1 test passed.
❌ never ran: agent mode: two'
has 'a test that never ran is not counted passed' summary '❌ job: 1 passed, 0 failed (exit 1)'
has 'and is named' summary '- never ran: agent mode: two'

run red 1 '::group::❌ agent mode: one (failed)
::endgroup::
::group::❌ agent mode: two (failed)
::error::52 tests passed, 2 failed.
🎉 3 tests passed.'
has 'totals add over several flutter tests' summary '❌ job: 55 passed, 2 failed'
has 'the failed tests are named' summary '- agent mode: two'
has 'one annotation' out '::error title=job::job: 55 passed, 2 failed — agent mode: one;agent mode: two'

run phase 1 '❌ multi-window: 3 of 10 A+B+C rounds'
has 'a failed phase' summary '- multi-window: 3 of 10 A+B+C rounds'
has 'with its exit code' summary '0 failed (exit 1)'

run crash 124 'Building Linux application...'
has 'a run that died with nothing said' out '::error title=job::job: 0 passed, 0 failed (exit 124)'

exit $fails
