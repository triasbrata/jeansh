#!/usr/bin/env bash
# How tools/e2e_desktop.sh reads the end of a Linux multi-window phase (#779):
# last_verdict passes only an app that quit by itself, and phase_verdict tells
# a failed test from an app that died under it.
# Usage: tools/test_e2e_desktop_end.sh [script]
set -u
cd "$(dirname "$0")/.."
script=${1:-tools/e2e_desktop.sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for fn in last_launch crash_count quit_by_itself last_verdict phase_verdict; do
  sed -n "/^$fn() {/,/^}/p" "$script"
done >"$tmp/fn.sh"
# shellcheck disable=SC1091
. "$tmp/fn.sh"

fails=0
check() { # NAME WANT GOT
  if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1 (want '$2', got '$3')"; fails=1; fi
}

start="10:00:00.000 [7] ---- start"
closed="10:00:01.000 [7] call close 0, extras 0"
quit="10:00:01.000 [7] application shutdown
10:00:01.100 [7] atexit: process exiting"
ended="ready
ended"

last() { # NAME WANT NOTE RUNNER_LOG
  printf '%s\n' "$3" >"$tmp/note"
  printf '%s\n' "$4" >"$tmp/log"
  got=$(last_verdict "$tmp/note" "$tmp/log")
  check "$1" "$2" "$? $got"
}
last "quit by itself" "0 " "$ended" "$start
$closed
$quit"
last "gone before the test could say the windows left" "0 " "ready" "$start
$quit"
crash="1 the process ended by a crash, not by quitting"
last "a trap at the close, no line after it" "$crash" "$ended" "$start
$closed"
last "a fatal signal" "$crash" "$ended" "$start
$closed
fatal signal: SIGSEGV"
last "a fatal signal while exiting" "$crash" "$ended" "$start
$quit
fatal signal: SIGABRT"
last "an earlier launch's quit is not this one's" "$crash" "$ended" "$start
$quit
$start
$closed"
last "an earlier launch's crash is not this one's" "0 " "$ended" "$start
fatal signal: SIGSEGV
$start
$quit"
last "gone before the last close" "1 the app ended before the last window was closed" "" "$start"
last "asked" "1 closing the last window asked a question" "ready
asked" "$start
$quit"
last "still running" "1 the last window was closed and the process did not end" "ready
windows left 1" "$start"

printf '%s\n' "$start" "fatal signal: SIGTRAP" "$start" "$closed" >"$tmp/log"
check "only the last launch is shown" "$start
$closed" "$(last_launch "$tmp/log")"
check "a crash is counted" 1 "$(crash_count "$tmp/log")"
printf '%s\n' "$start" "$quit" >"$tmp/log"
check "a quit is not a crash" 0 "$(crash_count "$tmp/log")"

phase() { # NAME WANT TRACE DONE_BEFORE FAILED_BEFORE
  printf '%s\n' "$3" >"$tmp/trace"
  check "$1" "$2" "$(phase_verdict "$tmp/trace" t1 "$4" "$5")"
}
phase "no word from the test" "the app ended before the phase was done" "t1: opened" 0 0
phase "only an earlier run's marker" "the app ended before the phase was done" "phase t1 done, x" 1 0
phase "the test said it failed" "the test failed" "phase t1 failed, x" 0 0
phase "finished, then flutter test failed" "the phase finished, and flutter test still failed" "phase t1 done, x" 0 0
exit "$fails"
