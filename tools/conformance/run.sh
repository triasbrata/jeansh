#!/usr/bin/env bash
# Builds the Mac app as a test profile and starts it with up.sh's hosts.
#   run.sh             build, start, leave running (down.sh stops it)
#   run.sh --no-launch build and sign the app, and stop there
#   run.sh --start     start the app built before, without building it again
#   run.sh --dry-run   print what would be started, and do nothing
. "$(dirname "$0")/common.sh"

pinned=$(sed -n 's/.*"flutter"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$ROOT/.fvmrc" 2>/dev/null || true)
flutter="${FLUTTER:-${FVM_CACHE_PATH:-$HOME/fvm}/versions/$pinned/bin/flutter}"
build=("$flutter" build macos --release -t tools/conformance/app.dart
  "--dart-define=MACOS_KEYCHAIN_SERVICE=$ID" "--dart-define=JEANSH_VERSION=$VERSION")
# Nothing of this shell's environment goes in: no Claude settings, no SSH
# agent, and a home of the harness's own for the Local shell and Files.
launch=(env -i "HOME=$STATE/home" "TMPDIR=${TMPDIR:-/tmp}" "TMUX_TMPDIR=$STATE/home"
  "USER=${USER:-demo}" LANG=en_US.UTF-8 PATH=/usr/bin:/bin:/usr/sbin:/sbin
  "JEANSH_CONFORMANCE_SEED=$STATE/seed.json" "JEANSH_CONFORMANCE_DRIVE=$STATE/drive"
  "$APP/Contents/MacOS/Jeansh")

if [ "${1:-}" = --dry-run ]; then
  echo "data folder: $DATA"
  printf 'build:'; printf ' %q' "${build[@]}"; echo
  printf 'run:'; printf ' %q' "${launch[@]}"; echo
  exit 0
fi

[ -f "$STATE/seed.json" ] || { echo "no hosts: run tools/conformance/up.sh first" >&2; exit 1; }
[ ! -f "$STATE/app.pid" ] || ! kill -0 "$(cat "$STATE/app.pid")" 2>/dev/null ||
  { echo "the test app is already running, pid $(cat "$STATE/app.pid")" >&2; exit 1; }
cd "$ROOT"
if [ "${1:-}" != --start ]; then
  "${build[@]}"
  # Its own bundle id is what gives it its own data folder; signed again for it.
  # The build product, which has the real id, is not left to be opened.
  rm -rf "$APP"
  mv build/macos/Build/Products/Release/Wren.app "$APP"
  plist="$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" -c "Set :CFBundleName Jeansh Conformance" \
    -c "Set :CFBundleDisplayName Jeansh Conformance" "$plist"
  codesign --force --sign - --entitlements macos/Runner/Release.entitlements "$APP"
fi
[ "${1:-}" != --no-launch ] || { echo "built $APP"; exit 0; }

# The boards are 1440x900: the window is opened at that size, where it fits.
defaults write "$ID" "NSWindow Frame Jeansh" \
  "${CONFORMANCE_WINDOW:-100 100 1440 900 0 0 1440 900 }"
mkdir -p "$STATE/drive"
nohup "${launch[@]}" >"$STATE/app.log" 2>&1 &
echo $! >"$STATE/app.pid"
echo "Jeansh Conformance is running, pid $!, data in $DATA"
