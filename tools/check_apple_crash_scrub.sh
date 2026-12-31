#!/usr/bin/env bash
# Crashes a real sentry-cocoa, started by apple/NativeCrashes.swift exactly as
# the Runner starts it, and holds what reaches a stand-in for Sentry to the
# allowlist: first with no beforeSend, the way sentry_flutter used to start it,
# to show what leaks and that the check sees it, then with the scrub.
#
# Needs a Mac and the Sentry.xcframework a macOS build fetches:
#   fvm flutter build macos --debug && tools/check_apple_crash_scrub.sh
# Nothing is sent anywhere but 127.0.0.1, and nothing is left but build/.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
XCF="$ROOT/build/macos/SourcePackages/artifacts/sentry-cocoa/Sentry/Sentry.xcframework/macos-arm64_arm64e_x86_64"
[ -d "$XCF" ] || { echo "no $XCF: run fvm flutter build macos --debug first" >&2; exit 1; }
WORK="$ROOT/build/apple_crash_scrub"
rm -rf "$WORK" && mkdir -p "$WORK"

# An Info.plist in the binary, so the release and dist come out as the app's.
cat >"$WORK/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>cloud.brata.terminal</string>
  <key>CFBundleShortVersionString</key><string>1.0.79</string>
  <key>CFBundleVersion</key><string>83</string>
</dict></plist>
EOF
xcrun swiftc -O -F "$XCF" -framework Sentry -lc++ -lz \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$WORK/Info.plist" \
  "$ROOT/apple/NativeCrashes.swift" "$ROOT/tools/apple_crash_scrub/main.swift" \
  -o "$WORK/check"

PORT=$((20000 + RANDOM % 20000))
DSN="http://public@127.0.0.1:$PORT/1"
python3 "$ROOT/tools/apple_crash_scrub/sink.py" serve "$PORT" "$WORK/sent" &
SINK=$!
trap 'kill $SINK 2>/dev/null' EXIT
# Not a guess at how long the sink takes: no app starts until a connect to it
# has succeeded, and the check fails saying so if none ever does.
python3 "$ROOT/tools/apple_crash_scrub/sink.py" wait "$PORT" || { echo "sink never listened on $PORT" >&2; exit 1; }

status=0
"$WORK/check" hang "$DSN" "$WORK/cache-hang" || status=1
# One crash and the start that sends it, held to the mode's verdicts.
run() {
  local mode="$1" cache="$WORK/cache-$1" report code=0
  rm -rf "$cache"
  : >"$WORK/sent"
  # Dies of EXC_BAD_ACCESS, as it should.
  "$WORK/check" crash "$DSN" "$cache" $mode 2>"$WORK/crash-$mode.log" || true
  # SentryCrash makes a report's id from the clock, and in one second of every
  # 512 that id is 0, which its next start never reads and deletes unsent
  # (getsentry/sentry-cocoa#8216, fixed in 9.19.1). Give such a report id 1.
  for report in "$cache"/SentryCrash/*/Reports/*-report-0000000000000000.json; do
    [ -e "$report" ] || continue
    mv "$report" "${report%0.json}1.json"
    echo "the $mode crash's report got id 0, which the SDK never sends: renamed to id 1"
  done
  # set -e does not reach into a function called before ||: said here instead.
  SENTRY_DEBUG=1 "$WORK/check" send "$DSN" "$cache" $mode >"$WORK/send-$mode.log" 2>&1 || {
    echo "the $mode send run failed"; tail -n 60 "$WORK/send-$mode.log"; return 1
  }
  python3 "$ROOT/tools/apple_crash_scrub/sink.py" check "$WORK/sent" $mode || {
    code=$?
    # What the SDK itself said, for a run that sent nothing.
    echo "--- the SDK on its crash reports, $mode send ---"
    grep -E 'crash report|Startup crash' "$WORK/send-$mode.log" || true
    echo "--- the SDK's log, $mode send ---"; tail -n 60 "$WORK/send-$mode.log"
    echo "--- the crash run's stderr, $mode ---"; tail -n 20 "$WORK/crash-$mode.log"
  }
  return $code
}

code=0
run raw || code=$?
# The control only, and only when its crash never arrived (the sink's 2).
if [ $code -eq 2 ]; then
  echo "the control's crash did not arrive: running the control once more"
  code=0
  run raw || code=$?
fi
[ $code -eq 0 ] || status=1
run scrubbed || status=1
exit $status
