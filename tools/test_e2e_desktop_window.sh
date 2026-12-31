#!/usr/bin/env bash
# window_phases in tools/e2e_desktop.sh, against a stand-in flutter and
# defaults: a Mac builds the window test's app once and drives it once a phase
# (#1376), and a drive that fails, or ran no test, fails the script. Linux
# still runs flutter test a phase.
# Usage: tools/test_e2e_desktop_window.sh [script]
set -u
cd "$(dirname "$0")/.."
script=${1:-tools/e2e_desktop.sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^window_phases() {/,/^}/p' "$script" >"$tmp/fn.sh"

fails=0
check() { # NAME WANT GOT
  if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1 (want '$2', got '$3')"; fails=1; fi
}

# run TARGET: window_phases with errexit on, as under E2E_WINDOW_ONLY. What
# flutter and defaults were asked is left in $tmp/calls; FAIL names a phase
# whose drive fails (or "build"), SKIP one whose drive passes running no test.
run() {
  : >"$tmp/calls"
  mkdir -p "$tmp/xdg/cloud.brata.terminal"
  XDG_DATA_HOME="$tmp/xdg" FAIL="${FAIL:-}" SKIP="${SKIP:-}" \
    CALLS="$tmp/calls" FN="$tmp/fn.sh" bash -c '
    set -euo pipefail
    flutter() {
      if [ "$1" = drive ]; then
        echo "drive $JEANSH_E2E_WINDOW $*" >>"$CALLS"
        [ "$JEANSH_E2E_WINDOW" != "$FAIL" ] || return 1
        [ "$JEANSH_E2E_WINDOW" = "$SKIP" ] ||
          printf %s "$JEANSH_E2E_WINDOW" >"$JEANSH_E2E_WINDOW_DONE"
      else
        echo "$*" >>"$CALLS"
        [ "$1" != "$FAIL" ] || return 1
      fi
    }
    defaults() {
      echo "defaults $*" >>"$CALLS"
      [ "$1" != read ] || echo kept
    }
    . "$FN"
    window_phases "$0"' "$1" >"$tmp/out" 2>&1
}
drives() { grep '^drive ' "$tmp/calls" | awk '{ print $2 }' | tr '\n' ' '; }
builds() { grep -c '^build ' "$tmp/calls"; }
# The window's saved frame is put back, however the phases ended.
restored() { grep -c '^defaults write .* NSWindow Frame Jeansh kept$' "$tmp/calls"; }

run macos
check "a Mac passes" 0 $?
check "one build" 1 "$(builds)"
check "the build reads its phase from the environment" 1 \
  "$(grep -c '^build macos --debug -t integration_test/window_place_test.dart --dart-define=JEANSH_E2E_WINDOW=env$' "$tmp/calls")"
check "every phase is driven, in order" "fresh move restore maximized offscreen " "$(drives)"
check "each on the built app" 5 \
  "$(grep -c '^drive .*--use-application-binary=build/macos/Build/Products/Debug/Wren.app$' "$tmp/calls")"
check "each said to have passed" 5 "$(grep -c '✅ window place:' "$tmp/out")"
check "the frame is put back" 1 "$(restored)"

FAIL=restore run macos
check "a failing drive fails the script" 1 $?
check "no phase after it" "fresh move restore " "$(drives)"
check "it is named" 1 "$(grep -c '❌ window place: restore failed' "$tmp/out")"
check "the frame is put back after it" 1 "$(restored)"

SKIP=move run macos
check "a drive that ran no test fails the script" 1 $?
check "it is named too" 1 "$(grep -c '❌ window place: move failed' "$tmp/out")"

FAIL=build run macos
check "a failed build fails the script" 1 $?
check "nothing is driven or touched" "" "$(grep -v '^build ' "$tmp/calls")"

run linux
check "Linux passes" 0 $?
check "Linux runs flutter test a phase" 5 \
  "$(grep -c '^test integration_test/window_place_test.dart -d linux --dart-define=JEANSH_E2E_WINDOW=' "$tmp/calls")"
check "Linux builds nothing apart" 0 "$(builds)"
exit "$fails"
