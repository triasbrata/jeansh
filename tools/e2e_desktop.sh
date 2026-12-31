#!/usr/bin/env bash
# Runs integration_test/ against the real desktop app, natively and unattended.
#
# One script, three platforms, because each is headless in a different way:
#
#   Linux    a virtual framebuffer, so genuinely no display at all
#   Windows  a window in the runner's own session that nobody looks at
#   macOS    the same
#
# Only Linux is headless in the strict sense. Saying otherwise would be a lie
# a CI log would eventually tell on.
#
#   tools/e2e_desktop.sh            # this machine's platform
#   tools/e2e_desktop.sh linux      # or windows, macos
#   tools/e2e_desktop.sh linux --plain-name 'a diff'   # the rest goes to
#                                   # flutter test, here to run one test
#
# Exits non-zero if any test fails, which is what a release gate reads.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# On CI, the whole run again with its output kept, and what failed written to
# the run's summary page (tools/e2e_summary.sh). Through a process
# substitution, not a pipe: a process left running would hold a pipe open.
if [ -n "${GITHUB_STEP_SUMMARY:-}" ] && [ -z "${E2E_SUMMARISING:-}" ]; then
  log=$(mktemp)
  rc=0
  E2E_SUMMARISING=1 bash "$ROOT/tools/e2e_desktop.sh" "$@" > >(tee "$log") 2>&1 || rc=$?
  sleep 2
  bash "$ROOT/tools/e2e_summary.sh" "${GITHUB_JOB:-desktop}" "$rc" "$log" || true
  exit "$rc"
fi

target="${1:-}"
if [ -z "$target" ]; then
  case "$(uname -s)" in
    Linux) target=linux ;;
    Darwin) target=macos ;;
    MINGW* | MSYS* | CYGWIN*) target=windows ;;
    *) echo "Unknown platform $(uname -s); pass linux, windows or macos" >&2
       exit 2 ;;
  esac
fi
shift $(($# > 0 ? 1 : 0))

tests=${E2E_TESTS:-integration_test/desktop_smoke_test.dart}

# A run narrowed to some tests, or the no-portal one, is that run alone:
# the window phases follow only a whole run.
phases=1
[ -n "${JEANSH_E2E_NO_PORTAL:-}" ] && phases=
[ -n "${E2E_TESTS:-}" ] && phases=
# One share of the tests (JEANSH_E2E_SHARD=i/n): the window phases follow
# share 0 alone, so a split run still has them once.
case "${JEANSH_E2E_SHARD:-0/1}" in 0/*) ;; *) phases= ;; esac
for arg in "$@"; do
  case "$arg" in --plain-name* | --name* | -n) phases= ;; esac
done
export JEANSH_E2E_PHASES=$phases

# integration_test/window_place_test.dart, once a phase, each a fresh start
# of the app on the same data folder: on a Mac it first opens with nothing
# saved (fresh), then the window is moved, comes back,
# maximized comes back, and a rectangle saved off every screen comes back on
# the one there is — that last one written here, between runs, where the app
# keeps it. A Mac builds that app once and starts it for each phase with
# flutter drive: flutter test builds it anew for every run, 70 to 100 s each
# (#1376). Nothing of a Jeansh used on this machine is touched: Linux runs in
# the run's own data folder (below), Windows in a throwaway %APPDATA%, and on
# a Mac the two keys the window keeps are put back as they were. The
# arguments given to this script are the smoke tests' alone.
window_phases() {
  local target=$1 rc=0 data="" marker=""
  local app=build/macos/Build/Products/Debug/Wren.app
  if [ "$target" = macos ]; then
    # 'env': which phase a run is, the run's environment says.
    flutter build macos --debug -t integration_test/window_place_test.dart \
      --dart-define=JEANSH_E2E_WINDOW=env || {
      echo "❌ window place: the app did not build"
      return 1
    }
    data=$(mktemp -d)
    marker=$data/done
  fi
  if [ "$target" = windows ]; then
    data=$(mktemp -d)
    mkdir -p "$data/cloud.brata/Jeansh"
  fi
  local domain=dev.triasbrata.sshbox frame='NSWindow Frame Jeansh'
  local full=JeanshWindowFullScreen kept_frame="" kept_full=""
  if [ "$target" = macos ]; then
    kept_frame=$(defaults read "$domain" "$frame" 2>/dev/null) || kept_frame=""
    kept_full=$(defaults read "$domain" "$full" 2>/dev/null) || kept_full=""
    defaults delete "$domain" "$frame" 2>/dev/null || true
    defaults delete "$domain" "$full" 2>/dev/null || true
  fi
  # oversize (#155, window 4): a rectangle saved bigger than the screen, which
  # the window must come back fitted to. Linux always; Windows and macOS when
  # E2E_EXTRA_WINDOW_PHASES names it.
  local phases="move restore maximized offscreen ${E2E_EXTRA_WINDOW_PHASES:-}"
  [ "$target" = linux ] && phases="$phases oversize"
  # fresh (#1091) is the Mac runner's size for a first start; the keys it
  # reads were cleared above.
  [ "$target" = macos ] && phases="fresh $phases"
  for phase in $phases; do
    if [ "$phase" = oversize ]; then
      case "$target" in
        linux)
          # No window manager: under openbox a window larger than the screen is
          # cut to it by the manager whatever the runner asked for (a runner that
          # never fitted it came back 1280x900 all the same), so the fit is only
          # the runner's own with none to do it.
          [ -z "${WP_WM_PID:-}" ] || kill "$WP_WM_PID" 2>/dev/null || true
          sleep 1
          printf '%s\n' '100 100 5000 4000 0 0' \
            >"$XDG_DATA_HOME/cloud.brata.terminal/window.txt" ;;
        windows) printf '%s\n' '0 0 8000 6000 0' \
                   >"$data/cloud.brata/Jeansh/window.txt" ;;
        macos) defaults write "$domain" "$frame" \
                 '0 0 8000 6000 0 0 1440 900 ' ;;
      esac
    fi
    if [ "$phase" = offscreen ]; then
      case "$target" in
        linux) printf '%s\n' '-5000 -5000 760 520 0 0' \
                 >"$XDG_DATA_HOME/cloud.brata.terminal/window.txt" ;;
        windows) printf '%s\n' '-6000 -6000 -5240 -5480 0' \
                   >"$data/cloud.brata/Jeansh/window.txt" ;;
        macos) defaults write "$domain" "$frame" \
                 '-6000 -6000 760 520 0 0 1440 900 ' ;;
      esac
    fi
    if [ "$target" = windows ]; then
      APPDATA=$(cygpath -w "$data") flutter test \
        integration_test/window_place_test.dart -d windows \
        --dart-define=JEANSH_E2E_WINDOW=$phase || { rc=1; break; }
    elif [ "$target" = macos ]; then
      # The test writes its phase there after its checks: a run that skipped
      # it ends "All tests passed" too.
      rm -f "$marker"
      if JEANSH_E2E_WINDOW=$phase JEANSH_E2E_WINDOW_DONE=$marker \
        flutter drive --no-pub -d macos \
        --driver=test_driver/integration_test.dart \
        --target=integration_test/window_place_test.dart \
        --use-application-binary="$app" &&
        [ "$(cat "$marker" 2>/dev/null)" = "$phase" ]; then
        echo "✅ window place: $phase passed"
      else
        echo "❌ window place: $phase failed"
        rc=1
        break
      fi
    else
      flutter test integration_test/window_place_test.dart -d "$target" \
        --dart-define=JEANSH_E2E_WINDOW=$phase || { rc=1; break; }
    fi
  done
  if [ "$target" = macos ]; then
    defaults delete "$domain" "$frame" 2>/dev/null || true
    defaults delete "$domain" "$full" 2>/dev/null || true
    [ -n "$kept_frame" ] && defaults write "$domain" "$frame" "$kept_frame"
    [ -n "$kept_full" ] && defaults write "$domain" "$full" -bool "$kept_full"
  fi
  [ -n "$data" ] && rm -rf "$data"
  return $rc
}

# lost_result OUT DONE_NOW DONE_BEFORE: whether a phase that exited non-zero
# is only a result flutter_tools lost: its output holds the finalization error
# for the listener dir and no failed test, and the test wrote a new "phase X
# done" line (DONE_NOW above DONE_BEFORE) after its checks. tools/
# test_e2e_desktop_lost.sh holds each of these to its word.
lost_result() {
  grep -q 'unhandled error during finalization of test' "$1" &&
    grep -q 'PathNotFoundException.*flutter_test_listener' "$1" &&
    ! grep -q '❌' "$1" && ! grep -q 'Some tests failed' "$1" &&
    [ "$2" -gt "$3" ]
}

# quit_by_itself RUNNER_LOG: whether the last launch in the Linux runner's log
# ended by quitting: its exit is there, and no fatal signal (#779).
quit_by_itself() {
  awk '/---- start/ { quit = 0; died = 0 }
    /atexit: process exiting/ { quit = 1 }
    /fatal signal:/ { died = 1 }
    END { exit !(quit && !died) }' "$1" 2>/dev/null
}

# last_launch RUNNER_LOG: what the runner wrote since its last start.
last_launch() {
  awk '/---- start/ { n = 0 } { line[n++] = $0 }
    END { for (i = 0; i < n; i++) print line[i] }' "$1" 2>/dev/null
}

# crash_count RUNNER_LOG: how many launches in it ended by a fatal signal. The
# app's stderr does not reach flutter test's output, so this is where a crash
# is counted (#779).
crash_count() {
  grep -c 'fatal signal:' "$1" 2>/dev/null || true
}

# last_verdict NOTE RUNNER_LOG: the phase whose end is the app's end. Nothing
# and 0 when that end is the wanted one, otherwise what went wrong instead.
last_verdict() {
  if ! grep -q ready "$1" 2>/dev/null; then
    echo "the app ended before the last window was closed"
  elif grep -q asked "$1"; then
    echo "closing the last window asked a question"
  elif ! grep -q ended "$1" && grep -q 'windows left' "$1"; then
    echo "the last window was closed and the process did not end"
  elif ! quit_by_itself "$2"; then
    echo "the process ended by a crash, not by quitting"
  else
    return 0
  fi
  return 1
}

# phase_verdict TRACE PHASE DONE_BEFORE FAILED_BEFORE: for a phase that exited
# non-zero, whether its test failed or the app went from under it: a test that
# fails says so in the trace, an app that dies says nothing.
phase_verdict() {
  local done failed
  done=$(grep -c "phase $2 done," "$1" 2>/dev/null || true)
  failed=$(grep -c "phase $2 failed," "$1" 2>/dev/null || true)
  if [ "${failed:-0}" -gt "$4" ]; then
    echo "the test failed"
  elif [ "${done:-0}" -gt "$3" ]; then
    echo "the phase finished, and flutter test still failed"
  else
    echo "the app ended before the phase was done"
  fi
}

# How the app of a phase ended: the runner's own log, and the kernel's word on
# a crash that left no line there (#779).
app_end() { # RUNNER_LOG
  echo "--- the last launch in runner.log:"
  last_launch "$1" | head -n 120
  echo "--- the kernel on a crash, if it saw one:"
  sudo -n dmesg 2>/dev/null |
    grep -iE 'segfault|general protection|traps:' | tail -n 5
}

# integration_test/multi_window_phases_test.dart, several windows (#344): a
# phase a fresh start of the app on a data folder of its own, under a window
# manager. The last phase ends with the app quitting, since its last window
# closes, so flutter test is expected to fail there: what it must have seen
# is written to a file by the test and by a watcher that outlives it, and
# read here.
mw_phases() {
  local rc=0 lost=0 data note out done_before done_now failed_before why
  local runner_log
  data=$(mktemp -d)
  note="$data/jeansh-e2e-mw-last.txt"
  for phase in ${E2E_MW_PHASES:-t1 t2 t3 t4 save restore buttons churn drop last}; do
    echo "experiment: ${JEANSH_WIN_EXPERIMENT:-control} phase: $phase"
    # A drag between windows is run with no window manager, as the smoke
    # tests' file drops are: under openbox the same drag reached no window.
    if [ "$phase" = drop ] && [ -n "${MW_WM_PID:-}" ]; then
      kill "$MW_WM_PID" 2>/dev/null
      MW_WM_PID=
      sleep 1
    fi
    if [ "$phase" = last ]; then
      JEANSH_E2E_MW_DIR=$data XDG_DATA_HOME=$data timeout 240 flutter test \
        integration_test/multi_window_phases_test.dart -d linux \
        --dart-define=JEANSH_E2E_MWINDOW=$phase 2>&1 | tee "$data/last.log" || true
      # The process is gone when the test never got to write "windows left"
      # (3 s after the click) or the watcher saw it end; and no question; and
      # it went by quitting, not by a crash.
      runner_log=$data/cloud.brata.terminal/runner.log
      if why=$(last_verdict "$note" "$runner_log"); then
        echo "✅ multi-window: the last window closed with no question and the process ended"
      else
        echo "❌ multi-window: the last window: $why: $(cat "$note" 2>/dev/null | tr '\n' ' ')"
        echo "trace: $(cat "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tr '\n' ' ')"
        echo "--- the last phase's output, its tail:"
        tail -n 80 "$data/last.log"
        app_end "$runner_log"
        rc=1
      fi
    elif [ "$phase" = bisect ]; then
      JEANSH_E2E_MW_DIR=$data XDG_DATA_HOME=$data timeout 240 flutter test \
        integration_test/multi_window_phases_test.dart -d linux \
        --dart-define=JEANSH_E2E_MWINDOW=$phase 2>&1 | tee "$data/bisect.log" || true
      echo "BISECT RESULT: $(grep -a bisect "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tr '\n' ' ')"
      if [ -n "$BISECT_LOG" ]; then
        echo "--- the jeansh: lines of the app's stderr, in order:"
        grep -a "jeansh:" "$data/bisect.log" | tail -n 600
        echo "--- the last 60 lines of the output:"
        tail -n 60 "$data/bisect.log"
      fi
      rm -f "$data/jeansh-e2e-mw-trace.txt"
    elif [ "$phase" = churn ]; then
      # A repeated churn phase (E2E_MW_PHASES="churn churn …")
      # starts from an empty trace, so each run counts its own rounds. A data
      # folder of its own: it starts from one window, and the phases before it
      # leave two saved.
      rm -f "$data/jeansh-e2e-mw-trace.txt"
      home=$(mktemp -d)
      JEANSH_E2E_MW_DIR=$data XDG_DATA_HOME=$home timeout 400 flutter test \
        integration_test/multi_window_phases_test.dart -d linux \
        --dart-define=JEANSH_E2E_MWINDOW=$phase || true
      rounds=$(grep -c 'churn round' "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null)
      echo "churn run result: $rounds of 10 rounds"
      grep -a 'win:' "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tail -n 12 | sed 's/^/last win line: /'
      crashes=$(crash_count "$home/cloud.brata.terminal/runner.log")
      crashes=${crashes:-0}
      if [ "$rounds" = 10 ] && [ "$crashes" = 0 ]; then
        echo "✅ multi-window: 10 of 10 A+B+C rounds, no crash"
      else
        echo "❌ multi-window: $rounds of 10 A+B+C rounds, $crashes crashes"
        echo "trace: $(cat "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tr '\n' ' ' | tail -c 6000)"
        app_end "$home/cloud.brata.terminal/runner.log"
        rc=1
      fi
    else
      # The first four checks are independent: a data folder each, so one
      # that fails leaves no window behind for the next.
      case "$phase" in
        t[1-4] | drop | mv2 | mv3) home=$(mktemp -d) ;;
        *) home=$data ;;
      esac
      # flutter_tools sometimes loses the result of a test that ran: its own
      # temp dir is deleted by its shutdown hook before the listener
      # finalizer, which then fails ("unhandled error during finalization"),
      # and flutter test exits 1 with "0 tests passed" although the test's
      # checks all ran (the app was alive and quiet at its last close in the
      # runner log of passing and failing phases alike). Exactly that, and
      # only that, is accepted, and only when the test wrote its "phase X
      # done" line after its checks, which it does after _runPhase returns:
      # a failed check throws first and writes "failed" instead.
      out=$data/$phase.log
      done_before=$(grep -c "phase $phase done," "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null || true)
      failed_before=$(grep -c "phase $phase failed," "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null || true)
      if ! JEANSH_E2E_MW_DIR=$data XDG_DATA_HOME=$home timeout 420 flutter test \
        integration_test/multi_window_phases_test.dart -d linux \
        --dart-define=JEANSH_E2E_MWINDOW=$phase 2>&1 | tee "$out"; then
        done_now=$(grep -c "phase $phase done," "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null || true)
        if lost_result "$out" "${done_now:-0}" "${done_before:-0}"; then
          lost=$((lost + 1))
          echo "⚠ phase $phase: result lost by flutter_tools, accepted on its finished marker"
          echo "::warning::multi-window phase $phase: result lost by flutter_tools, accepted on its finished marker"
        else
          rc=1
          # flutter test's own group for a test the app died under says ✅, so
          # the phase is named here.
          echo "❌ multi-window: phase $phase: $(phase_verdict "$data/jeansh-e2e-mw-trace.txt" "$phase" "${done_before:-0}" "${failed_before:-0}")"
          echo "trace: $(cat "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tr '\n' ' ')"
          app_end "$home/cloud.brata.terminal/runner.log"
        fi
      fi
    fi
  done
  [ "$lost" = 0 ] || echo "multi-window: $lost phase result(s) lost by flutter_tools in this job, accepted on their finished markers"
  rm -rf "$data"
  return $rc
}

if [ "$target" = mw-phases ]; then
  openbox >/dev/null 2>&1 &
  wm=$!
  MW_WM_PID=$wm
  sleep 1
  rc=0
  mw_phases || rc=1
  # The drop phase stops the window manager itself, so there may be none left
  # to kill; under `set -e` that failed kill would end the script with 1.
  kill $wm 2>/dev/null || true
  exit $rc
fi

# The several-windows phases on Windows (#344), the ones that prove the
# Windows runner's own windows: the key that opens one, the close button of
# each, the first closing while another stays, and the windows coming back
# after a restart. Win32 calls from the app's own process (integration_test/
# win_desk.dart) press the keys and click; no window manager here, no
# maximize or minimize, no file drag. A data folder (APPDATA) a phase for the
# independent ones, one for the phases that follow each other.
mw_phases_windows() {
  local rc=0 data home note phase rounds flutter_rc
  # A phase that ends with the app killed exits non-zero: the loop goes on.
  set +e
  data=$(mktemp -d)
  note="$data/jeansh-e2e-mw-last.txt"
  for phase in ${E2E_MW_PHASES:-t1 t2 t3 t4 save restore churn last}; do
    echo "experiment: windows phase: $phase"
    # No window of a phase before is left on the screen to be counted.
    taskkill //F //IM Wren.exe >/dev/null 2>&1
    # The app's saved windows and tabs live in the user's own profile, whatever
    # APPDATA says: a phase that is not the second half of one starts without
    # them.
    case "$phase" in
      restore | mvr) ;;
      *) rm -rf "$APPDATA/cloud.brata" ;;
    esac
    case "$phase" in
      t[1-4] | last | mv2 | mv3 | wbuttons | wbuttons_side | whit | walt | wdrop) home=$(mktemp -d) ;;
      *) home=$data ;;
    esac
    # The runner's own log of what it does to each window and how the process
    # ends (appended, one "---- start, pid N" a launch), under the APPDATA the
    # phase runs with: emptied before a phase, shown after it.
    runner_log="$(cygpath -u "$home")/cloud.brata/Jeansh/runner.log"
    rm -f "$runner_log"
    JEANSH_E2E_MW_DIR=$(cygpath -m "$data") APPDATA=$(cygpath -w "$home") \
      timeout 300 flutter test integration_test/multi_window_phases_test.dart \
      -d windows --dart-define=JEANSH_E2E_MWINDOW=$phase 2>&1 | tee "$data/$phase.log"
    flutter_rc=${PIPESTATUS[0]}
    echo "exit: phase $phase flutter test exit code $flutter_rc"
    echo "--- runner.log after phase $phase:"
    tail -n 80 "$runner_log" 2>&1 | cut -c1-240
    echo "--- end of runner.log"
    # What Windows says of a Wren.exe that crashed in this phase: an
    # Application Error event carries the exception code (0xc0000005 is an
    # access violation); no event means the process left by itself.
    powershell -NoProfile -Command "Get-WinEvent -FilterHashtable @{LogName='Application'; StartTime=(Get-Date).AddMinutes(-8)} -ErrorAction SilentlyContinue | Where-Object { \$_.Id -in 1000,1001,1002 -or \$_.Message -match 'Wren|Jeansh' } | ForEach-Object { \$m = (\$_.Message -replace '\\s+',' '); 'event: ' + \$_.TimeCreated.ToString('HH:mm:ss') + ' id ' + \$_.Id + ' ' + \$_.ProviderName + ' ' + \$m.Substring(0, [Math]::Min(700, \$m.Length)) }" 2>&1 | head -12
    echo "bad state: $(grep "phase $phase .*bad state tolerated" "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tail -1)"
    echo "trace tail: $(tail -n 14 "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tr '\n' '|' | cut -c1-1800)"
    case "$phase" in
      last)
        if grep -q ready "$note" 2>/dev/null && ! grep -q asked "$note" &&
          { grep -q ended "$note" || ! grep -q 'windows left' "$note"; }; then
          echo "✅ multi-window: the last window closed with no question and the process ended"
        else
          echo "❌ multi-window: the last window: $(tr '\n' ' ' <"$note" 2>/dev/null)"
          echo "trace: $(tr '\n' ' ' <"$data/jeansh-e2e-mw-trace.txt" 2>/dev/null)"
          rc=1
        fi ;;
      churn)
        rounds=$(grep -c 'churn round' "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null)
        if [ "$rounds" = 10 ]; then
          echo "✅ multi-window: 10 of 10 A+B+C rounds, no quit"
        else
          echo "❌ multi-window: $rounds of 10 A+B+C rounds"
          echo "trace: $(tr '\n' ' ' <"$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tail -c 6000)"
          rc=1
        fi ;;
      *)
        if [ "$flutter_rc" != 0 ]; then
          rc=1
          echo "trace: $(tr '\n' ' ' <"$data/jeansh-e2e-mw-trace.txt" 2>/dev/null)"
        fi ;;
    esac
  done
  rm -rf "$data"
  return $rc
}

# The several-windows phases on macOS: the key that opens a window (Cmd+N),
# each window's close (Cmd+W), the first closing while another stays, the
# windows coming back after a restart, and A+B+C opened and closed ten times.
# Real mouse and key events come from tools/mw_mac_tool.swift, compiled here
# once. The app's saved windows and tabs live in its defaults domain: a phase
# that is not the second half of one starts with that cleared.
mw_phases_macos() {
  local rc=0 data note phase rounds flutter_rc tool domain=dev.triasbrata.sshbox
  local runner_log="$HOME/Library/Application Support/$domain/runner.log"
  # A phase that ends with the app quitting exits non-zero: the loop goes on.
  set +e
  data=$(mktemp -d)
  note="$data/jeansh-e2e-mw-last.txt"
  tool="$data/mwtool"
  # macOS has no timeout of its own; coreutils' is gtimeout, and none is fine.
  local mwtimeout=""
  if command -v timeout >/dev/null 2>&1; then mwtimeout="timeout 600"
  elif command -v gtimeout >/dev/null 2>&1; then mwtimeout="gtimeout 600"; fi
  swiftc -O "$ROOT/tools/mw_mac_tool.swift" -o "$tool" || {
    echo "❌ multi-window: the mac input tool did not compile"
    return 1
  }
  for phase in ${E2E_MW_PHASES:-t1 t2 t3 t4 save restore churn wf last}; do
    echo "experiment: macos phase: $phase"
    case "$phase" in
      restore | mvr) ;;
      # The profile card is done: its Continue is tapped through the test
      # binding's own first view, which a runner with several views has not.
      *) defaults delete "$domain" >/dev/null 2>&1
         defaults write "$domain" flutter.sshbox.profile.named -bool true
         # The close chain's phases that count presses and not questions.
         case "$phase" in
           mc4) defaults write "$domain" flutter.sshbox.close.ask -bool true ;;
         esac ;;
    esac
    rm -f "$runner_log"
    JEANSH_E2E_MW_DIR="$data" JEANSH_E2E_MW_TOOL="$tool" \
      ${mwtimeout:-} flutter test integration_test/multi_window_phases_test.dart \
      -d macos --dart-define=JEANSH_E2E_MWINDOW=$phase 2>&1 | tee "$data/$phase.log"
    flutter_rc=${PIPESTATUS[0]}
    echo "exit: phase $phase flutter test exit code $flutter_rc"
    echo "--- runner.log after phase $phase:"
    tail -n 80 "$runner_log" 2>&1 | cut -c1-240
    echo "--- end of runner.log"
    echo "runner.log counts after phase $phase: released $(grep -c 'NSWindow released' "$runner_log" 2>/dev/null), still held $(grep -c 'STILL HELD' "$runner_log" 2>/dev/null)"
    # What macOS says of a Jeansh that crashed in this phase.
    ls -t "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i "jeansh\|sshbox" | head -3 | sed 's/^/crash report: /'
    echo "bad state: $(grep "phase $phase .*bad state tolerated" "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tail -1)"
    echo "trace tail: $(tail -n 14 "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tr '\n' '|' | cut -c1-1800)"
    case "$phase" in
      last)
        if grep -q ready "$note" 2>/dev/null && ! grep -q asked "$note" &&
          { grep -q ended "$note" || ! grep -q 'windows left' "$note"; }; then
          echo "✅ multi-window: the last window closed with no question and the process ended"
        else
          echo "❌ multi-window: the last window: $(tr '\n' ' ' <"$note" 2>/dev/null)"
          echo "trace: $(tr '\n' ' ' <"$data/jeansh-e2e-mw-trace.txt" 2>/dev/null)"
          rc=1
        fi ;;
      churn)
        rounds=$(grep -c 'churn round' "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null)
        if [ "$rounds" = 10 ]; then
          echo "✅ multi-window: 10 of 10 A+B+C rounds, no quit"
        else
          echo "❌ multi-window: $rounds of 10 A+B+C rounds"
          echo "trace: $(tr '\n' ' ' <"$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tail -c 6000)"
          rc=1
        fi ;;
      wf)
        # #394: the verdict is the trace's own line, not flutter's exit code.
        if grep -q 'wf: held' "$data/jeansh-e2e-mw-trace.txt" 2>/dev/null; then
          echo "✅ window-focus: one click switched windows, and no window took the key back"
        else
          echo "❌ window-focus: $(tr '\n' ' ' <"$data/jeansh-e2e-mw-trace.txt" 2>/dev/null | tail -c 5000)"
          rc=1
        fi ;;
      *)
        if [ "$flutter_rc" != 0 ]; then
          rc=1
          echo "trace: $(tr '\n' ' ' <"$data/jeansh-e2e-mw-trace.txt" 2>/dev/null)"
        fi ;;
    esac
  done
  # What the phases left in the app's defaults (the windows the last of them
  # saved, the first-run flag) is not left for the tests that follow: a second
  # saved window shows a second Home in the keychain test.
  defaults delete "$domain" >/dev/null 2>&1
  rm -f "$runner_log"
  rm -rf "$data"
  return $rc
}

# Closing and moving panes on macOS (#385), the ⌘ variants: a Local shell in
# tmux (brew's, on a server of its own), real mouse and key events from
# tools/mw_mac_tool.swift, tmux asked what it holds. A phase says "done" in a
# file of its own, read here rather than flutter test's exit code.
pane_phases_macos() {
  local rc=0 data phase tool domain=dev.triasbrata.sshbox
  set +e
  data=$(mktemp -d)
  tool="$data/mwtool"
  swiftc -O "$ROOT/tools/mw_mac_tool.swift" -o "$tool" || {
    echo "❌ pane-close-move: the mac input tool did not compile"
    return 1
  }
  TMUX_TMPDIR=$(mktemp -d)
  export TMUX_TMPDIR
  unset TMUX TMUX_PANE
  for phase in ${E2E_PANE_PHASES:-m1 m2}; do
    echo "experiment: pane phase: $phase"
    # h5 is the app started again on h4's data and tmux server (#393).
    if [ "$phase" != h5 ]; then
      tmux kill-server 2>/dev/null
      defaults delete "$domain" >/dev/null 2>&1
      defaults write "$domain" flutter.sshbox.profile.named -bool true
    fi
    rm -f "$data/pane-$phase.result"
    JEANSH_E2E_PANE_DIR="$data" JEANSH_E2E_MW_TOOL="$tool" flutter test \
      integration_test/pane_close_move_test.dart -d macos \
      --dart-define=JEANSH_E2E_PANE=$phase 2>&1 | tee "$data/$phase.log"
    if [ "$(cat "$data/pane-$phase.result" 2>/dev/null)" = done ]; then
      echo "✅ pane-close-move: $phase passed"
    else
      echo "❌ pane-close-move: $phase failed: $(cat "$data/pane-$phase.result" 2>/dev/null)"
      echo "trace: $(tr '\n' '|' <"$data/pane-trace.txt" 2>/dev/null | tail -c 3000)"
      rc=1
    fi
    if [ "$phase" != h4 ]; then
      tmux kill-server 2>/dev/null
    fi
    sleep 3
  done
  defaults delete "$domain" >/dev/null 2>&1
  rm -rf "$data" "$TMUX_TMPDIR"
  return $rc
}

# flutter_tools deletes its own temporary folder as it shuts down, and the test
# listener's cleanup can then find it gone: a job failed with every test passed
# (runs 51010039696, 51014234507, 51016854057). True only when the run ended in
# that one error and nothing else went wrong.
cleanup_only_failure() { # LOG
  [ "$(grep -c 'unhandled error during finalization of test' "$1")" = 1 ] &&
    grep -q 'PathNotFoundException: Deletion failed.*flutter_test_listener' "$1" &&
    grep -qE '🎉 [0-9]+ tests? passed\.|All tests passed!' "$1" &&
    ! grep -qE '❌|Some tests failed|[0-9]+ tests? passed, [0-9]+ failed|[0-9]+ tests? failed' "$1"
}

# When the app is lost mid-run, flutter test still lists every test left as ✅
# but leaves them out of its total: they never ran (runs 51319333281,
# 51848037656). Prints a ❌ line for each of them, by name where the file's
# tests print "time: … | name" as they end. Silent when the lists add up.
never_ran() { # LOG
  # A listed test is a group of its own or a line of the "Passing tests" group:
  # a ✅ a test prints among its output is neither.
  awk '
    function list(name) {
      sub(/^(✅|❌) /, "", name)
      if (name ~ /\(failed after test completion\)$/) return
      sub(/ \(failed\)$/, "", name)
      if (name !~ /^loading / && name !~ /^\((setUpAll|tearDownAll)\)$/)
        listed[++n] = name
    }
    { sub(/\r$/, "") }
    /^time: / { i = index($0, " | "); if (i) { ran[substr($0, i + 3)] = 1; timed = 1 } next }
    /^(::group::|##\[group\])/ {
      name = $0
      sub(/^(::group::|##\[group\])/, "", name)
      passing = name == "✅ Passing tests"
      if (!passing && name ~ /^(✅|❌) /) list(name)
      next
    }
    /^(::endgroup::|##\[endgroup\])/ { passing = 0; next }
    passing && /^✅ / { list($0); next }
    /^(🎉 |::error::|##\[error\])[0-9]+ tests? passed/ {
      line = $0
      sub(/^[^0-9]*/, "", line)
      total = line + 0
      if (match(line, /, [0-9]+ failed/)) total += substr(line, RSTART + 2) + 0
      if (n > total) {
        named = 0
        for (i = 1; i <= n && timed; i++)
          if (!(listed[i] in ran)) { print "❌ never ran: " listed[i]; named = 1 }
        if (!named) print "❌ never ran: " (n - total) " of " n " tests listed"
      }
      for (i in ran) delete ran[i]
      n = 0; timed = 0
    }
  ' "$1"
}

smoke_run() { # DEVICE TESTS [flutter test arguments...]
  local device=$1 tests=$2 log status lost
  shift 2
  log=$(mktemp)
  status=0
  flutter test "$tests" -d "$device" "$@" 2>&1 | tee "$log" || status=1
  lost=$(never_ran "$log")
  if [ -n "$lost" ]; then
    printf '%s\n' "$lost"
    echo "::error::the app was lost before the end of the run: tests listed as passed never ran"
    # How far the app got, and how it ended (#779): the Linux runner's own log,
    # in the data folder this run throws away.
    local runner_log=${XDG_DATA_HOME:-$HOME/.local/share}/cloud.brata.terminal/runner.log
    if [ -f "$runner_log" ]; then
      echo "--- the end of runner.log:"
      tail -n 40 "$runner_log"
      echo "--- end of runner.log"
    fi
    status=1
  elif [ "$status" != 0 ] && cleanup_only_failure "$log"; then
    echo "::warning::every test passed; flutter_tools failed only to delete its temporary folder, accepted"
    status=0
  fi
  rm -f "$log"
  return "$status"
}

# The smoke run inside the Linux display, its target already taken off above.
if [ "$target" = smoke ]; then
  smoke_run "$@"
  exit $?
fi

# The Linux run's second half, inside its Xvfb (below), with a window
# manager to maximize under, there from the start as on a desktop.
if [ "$target" = window-phases ]; then
  openbox >/dev/null 2>&1 &
  wm=$!
  WP_WM_PID=$wm
  sleep 1
  rc=0
  window_phases linux || rc=1
  kill $wm 2>/dev/null || true
  exit $rc
fi

# Closing and moving panes (#385), a process each: a Local shell in tmux, real
# X input from xdotool under a window manager, and tmux asked what it holds.
# A phase writes "done" to a file of its own after its checks, which is read
# here rather than flutter test's exit code, since flutter_tools sometimes
# loses the result of a test that ran ("unhandled error during finalization").
if [ "$target" = pane-phases ]; then
  openbox >/dev/null 2>&1 &
  wm=$!
  sleep 1
  rc=0
  data=$(mktemp -d)
  set +e
  for phase in ${E2E_PANE_PHASES:-p1 p2 p3 p4 p5 p6 p7 c1}; do
    echo "experiment: pane phase: $phase"
    # No tmux server of a phase before, and a clean app: no tab restored; but
    # h5 is the app started again on h4's data and tmux server (#393).
    if [ "$phase" != h5 ]; then
      tmux kill-server 2>/dev/null
      home=$(mktemp -d)
    fi
    rm -f "$data/pane-$phase.result"
    JEANSH_E2E_PANE_DIR=$data XDG_DATA_HOME=$home timeout 300 flutter test \
      integration_test/pane_close_move_test.dart -d linux \
      --dart-define=JEANSH_E2E_PANE=$phase 2>&1 | tee "$data/$phase.log"
    if [ "$(cat "$data/pane-$phase.result" 2>/dev/null)" = done ]; then
      echo "✅ pane-close-move: $phase passed"
    else
      echo "❌ pane-close-move: $phase failed: $(cat "$data/pane-$phase.result" 2>/dev/null)"
      echo "trace: $(tr '\n' '|' <"$data/pane-trace.txt" 2>/dev/null | tail -c 3000)"
      rc=1
    fi
    if [ "$phase" != h4 ]; then
      rm -rf "$home"
      # Its tmux server gone before the next app starts one.
      tmux kill-server 2>/dev/null
    fi
    sleep 3
  done
  rm -rf "$data"
  kill $wm 2>/dev/null || true
  exit $rc
fi

# Reordering tabs and the Tab layout setting (#392, #1006), a process a phase: real
# X input from xdotool under a window manager. r2 and s2 are the app started
# again on the data folder r1 and s1 left; every other phase has a clean one.
# A phase writes "done" to a file of its own after its checks, read here rather
# than flutter test's exit code.
if [ "$target" = strip-phases ]; then
  openbox >/dev/null 2>&1 &
  wm=$!
  sleep 1
  rc=0
  data=$(mktemp -d)
  home=
  set +e
  for phase in ${E2E_STRIP_PHASES:-r1 r2 s1 s2 s3 g1 g2 g3 g4}; do
    echo "experiment: strip phase: $phase"
    case "$phase" in r2 | s2 | g4) ;; *) rm -rf "$home"; home=$(mktemp -d) ;; esac
    rm -f "$data/strip-$phase.result"
    JEANSH_E2E_STRIP_DIR=$data XDG_DATA_HOME=$home timeout 300 flutter test \
      integration_test/tab_strip_test.dart -d linux \
      --dart-define=JEANSH_E2E_STRIP=$phase 2>&1 | tee "$data/$phase.log"
    if [ "$(cat "$data/strip-$phase.result" 2>/dev/null)" = done ]; then
      echo "✅ tab-strip: $phase passed"
    else
      echo "❌ tab-strip: $phase failed: $(cat "$data/strip-$phase.result" 2>/dev/null)"
      echo "trace: $(tr '\n' '|' <"$data/strip-trace.txt" 2>/dev/null | tail -c 3000)"
      rc=1
    fi
    sleep 2
  done
  rm -rf "$data" "$home"
  kill $wm 2>/dev/null || true
  exit $rc
fi

# The close chord and Ask before closing (#391), a process a phase: real X
# keys from xdotool under a window manager, a clean data folder each. A phase
# writes "done" to a file of its own after its checks, or "ready" when its last
# step is the app ending (the last window closing), read here rather than
# flutter test's exit code.
if [ "$target" = close-phases ]; then
  openbox >/dev/null 2>&1 &
  wm=$!
  sleep 1
  rc=0
  data=$(mktemp -d)
  home=
  set +e
  for phase in ${E2E_CLOSE_PHASES:-k1 k2 k3 k4}; do
    echo "experiment: close phase: $phase"
    rm -rf "$home"; home=$(mktemp -d)
    rm -f "$data/close-$phase.result"
    JEANSH_E2E_CLOSE_DIR=$data XDG_DATA_HOME=$home timeout 300 flutter test \
      integration_test/close_chain_test.dart -d linux \
      --dart-define=JEANSH_E2E_CLOSE=$phase 2>&1 | tee "$data/$phase.log"
    verdict=$(cat "$data/close-$phase.result" 2>/dev/null)
    if [ "$verdict" = done ] || [ "$verdict" = ready ]; then
      echo "✅ close-chain: $phase passed ($verdict)"
    else
      echo "❌ close-chain: $phase failed: $verdict"
      echo "trace: $(tr '\n' '|' <"$data/close-trace.txt" 2>/dev/null | tail -c 3000)"
      rc=1
    fi
    sleep 2
  done
  rm -rf "$data" "$home"
  kill $wm 2>/dev/null || true
  exit $rc
fi

case "$target" in
  linux)
    for tool in xvfb-run dbus-run-session gnome-keyring-daemon dunst; do
      command -v "$tool" >/dev/null || {
        echo "$tool is missing. On Debian/Ubuntu:" >&2
        echo "  sudo apt-get install -y xvfb dbus-x11 gnome-keyring dunst" >&2
        exit 2
      }
    done
    # Its own D-Bus, because the app asks for notifications and for
    # org.freedesktop.secrets, where saved passwords live. And on that bus
    # what every desktop session has: a Secret Service, unlocked with an empty
    # password, and a notification server, dunst. Without them libsecret times
    # out and a transfer's notification fails, and either reads as an app bug
    # rather than a runner missing half a desktop.
    #
    # All in a data folder of the run's own, gone after it: the keyring's
    # files, the app's own preferences and saved tabs, and the tmux server a
    # Local shell starts, killed as the run ends. A run starts from a clean
    # app, as on CI, and never opens this machine's keyring, leaves a restored
    # tab behind for a Jeansh someone uses here, or touches their tmux.
    #
    # And only the virtual display. xvfb-run sets DISPLAY but leaves
    # WAYLAND_DISPLAY, and GTK tries Wayland first: on a machine with a
    # Wayland session — WSLg has one — the app drew on the real desktop and
    # copied to the real clipboard, which WSLg shares with Windows, over
    # whatever the user had copied.
    #
    # JEANSH_E2E_NO_PORTAL=1 leaves every XDG portal off that bus, as on a
    # desktop that runs none: the bus offers the services the machine has,
    # less each *portal* one, so nothing can start one.
    bus=()
    if [ -n "${JEANSH_E2E_NO_PORTAL:-}" ]; then
      services=$(mktemp -d)
      for service in /usr/share/dbus-1/services/*.service; do
        case "$service" in *portal*) ;; *) ln -s "$service" "$services/" ;; esac
      done
      config=$(mktemp)
      sed "s#<standard_session_servicedirs */>#<servicedir>$services</servicedir>#" \
        /usr/share/dbus-1/session.conf > "$config"
      bus=(--config-file="$config")
    fi
    # Not exec when a no-portal bus was made, so its files go with the run.
    if [ -n "${JEANSH_E2E_NO_PORTAL:-}" ]; then
      trap 'rm -rf "$services" "$config"' EXIT
      run=
    else
      run=exec
    fi
    # The several-windows phases put two windows side by side, each wide
    # enough for v2's strip (720 and up), which 1280 does not hold.
    screen=1280x900
    [ -z "${E2E_MW_ONLY:-}" ] || screen=1700x900
    $run xvfb-run -a --server-args="-screen 0 ${screen}x24" \
      dbus-run-session "${bus[@]}" -- sh -c '
        unset WAYLAND_DISPLAY && export GDK_BACKEND=x11
        XDG_DATA_HOME=$(mktemp -d) && export XDG_DATA_HOME
        TMUX_TMPDIR=$XDG_DATA_HOME && export TMUX_TMPDIR
        unset TMUX TMUX_PANE
        trap "kill \$notifier 2>/dev/null; tmux kill-server 2>/dev/null; rm -rf \"$XDG_DATA_HOME\"" EXIT
        # A throwaway password and a default keyring named login: with an
        # empty one the first secret written pops a prompt nobody sees, and
        # saving a host hangs for ever.
        mkdir -p "$XDG_DATA_HOME/keyrings" && printf login >"$XDG_DATA_HOME/keyrings/default"
        printf e2e | gnome-keyring-daemon --unlock --components=secrets >/dev/null
        dunst >/dev/null 2>&1 & notifier=$!
        # Paused: it takes every notification and draws none. A popup sits at
        # the top right, over the ⋯ button and the pane buttons, and takes the
        # next click meant for the app, which only closes it: the app then saw
        # the pointer leave and come back, and no press (run 51810517443).
        for _ in $(seq 50); do
          dunstctl set-paused true >/dev/null 2>&1 && break
          sleep 0.1
        done
        [ "$(dunstctl is-paused)" = true ] || { echo "dunst did not pause" >&2; exit 1; }
        tests=$1 && shift
        # E2E_MW_ONLY=1: the several-windows phases alone, no smoke run.
        [ -z "$E2E_MW_ONLY" ] || exec "$0" mw-phases
        # E2E_PANE_ONLY=1: the pane phases alone, no smoke run.
        [ -z "$E2E_PANE_ONLY" ] || exec "$0" pane-phases
        # E2E_STRIP_ONLY=1: the tab strip phases alone.
        [ -z "$E2E_STRIP_ONLY" ] || exec "$0" strip-phases
        # E2E_CLOSE_ONLY=1: the close chain phases alone.
        [ -z "$E2E_CLOSE_ONLY" ] || exec "$0" close-phases
        rc=0
        "$0" smoke linux "$tests" "$@" || rc=1
        # Only after a whole run, as above.
        [ -z "$JEANSH_E2E_PHASES" ] || "$0" window-phases || rc=1
        # E2E_NO_MW: the several-windows phases are a job of their own.
        [ -z "$JEANSH_E2E_PHASES" ] || [ -n "${E2E_NO_MW:-}" ] || "$0" mw-phases || rc=1
        exit $rc' "$ROOT/tools/e2e_desktop.sh" "$tests" "$@"
    ;;
  windows | macos)
    # E2E_MW_ONLY=1: the several-windows phases alone, no smoke run.
    if [ -n "${E2E_WINDOW_ONLY:-}" ]; then
      # No window of a run before is saved in the profile to come back.
      [ "$target" != windows ] || rm -rf "$APPDATA/cloud.brata"
      window_phases "$target"
      exit $?
    fi
    if [ -n "${E2E_MW_ONLY:-}" ] && [ "$target" = windows ]; then
      mw_phases_windows
      exit $?
    fi
    if [ -n "${E2E_MW_ONLY:-}" ] && [ "$target" = macos ]; then
      mw_phases_macos
      exit $?
    fi
    if [ -n "${E2E_PANE_ONLY:-}" ] && [ "$target" = macos ]; then
      pane_phases_macos
      exit $?
    fi
    rc=0
    smoke_run "$target" "$tests" "$@" || rc=1
    # Only after a whole run, as above.
    [ -z "$JEANSH_E2E_PHASES" ] || window_phases "$target" || rc=1
    [ -z "$JEANSH_E2E_PHASES" ] || [ "$target" != windows ] || mw_phases_windows || rc=1
    [ -z "$JEANSH_E2E_PHASES" ] || [ "$target" != macos ] || [ -n "${E2E_NO_MW:-}" ] || mw_phases_macos || rc=1
    exit $rc
    ;;
  *)
    echo "Unknown target '$target'; expected linux, windows or macos" >&2
    exit 2
    ;;
esac
