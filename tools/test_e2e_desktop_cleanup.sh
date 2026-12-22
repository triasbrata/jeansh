#!/usr/bin/env bash
# smoke_run in tools/e2e_desktop.sh turns a non-zero flutter test into a pass
# only when flutter_tools failed to delete its own temporary folder and every
# test passed. Run against a stand-in flutter. Usage:
# tools/test_e2e_desktop_cleanup.sh [script]
set -u
cd "$(dirname "$0")/.."
script=${1:-tools/e2e_desktop.sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^cleanup_only_failure() {/,/^}/p;/^smoke_run() {/,/^}/p' "$script" >"$tmp/fn.sh"
# shellcheck disable=SC1091
. "$tmp/fn.sh"
flutter() { cat "$tmp/out"; return "$code"; }

err="unhandled error during finalization of test:
/x/integration_test/desktop_smoke_test.dart
PathNotFoundException: Deletion failed, path = '/tmp/flutter_tools.A/flutter_test_listener.B' (OS Error)"
fails=0
expect() { # NAME WANT(0 passed | 1 failed) FLUTTER_STATUS OUT
  code=$3
  printf '%s\n' "$4" >"$tmp/out"
  set -o pipefail
  smoke_run linux x.dart >/dev/null
  got=$?
  if [ "$got" = "$2" ]; then echo "ok: $1"; else echo "FAIL: $1 (want $2, got $got)"; fails=1; fi
}
expect "everything passed, only the listener's folder"  0 1 "🎉 49 tests passed.
$err"
expect "the compact reporter's words"                   0 1 "All tests passed!
$err"
expect "a clean run"                                    0 0 "🎉 49 tests passed."
expect "a failed test and the listener's folder"        1 1 "##[group]❌ agent mode: x (failed)
##[error]52 tests passed, 2 failed.
$err"
expect "tests failed, compact reporter"                 1 1 "Some tests failed.
$err"
expect "no summary at all"                              1 1 "$err"
expect "another finalization error"                     1 1 "🎉 49 tests passed.
unhandled error during finalization of test:
SomethingElse: boom"
expect "two finalization errors, one of them another"   1 1 "🎉 49 tests passed.
$err
unhandled error during finalization of test:
SomethingElse: boom"
expect "a failed run with no finalization error"        1 1 "🎉 49 tests passed."
exit "$fails"
