#!/usr/bin/env bash
# What the Mac app holds in memory, at a fixed window size with a fixed load
# (#1293). It runs in a test profile with its own bundle id, built and started
# by tools/conformance/: its own home, no hosts, a mocked keychain, never the
# user's app, sessions or settings. It opens a window: keep it in sight, or
# nothing is drawn and the numbers are too low.
#
#   mem_macos.sh             build, open one shell tab with 500 lines, wait, print, remove the profile
#   TABS=15 mem_macos.sh     the same with that many shell tabs, 500 lines in each
#   mem_macos.sh --wide      the same with the engine's wide colour, to compare with
#   mem_macos.sh --pid <pid> the table of a process that already runs
#   mem_macos.sh --dry-run   print what would be run, and do nothing
# SIZE is the window in points (1680x960), SETTLE the seconds at rest (20),
# TABS the shell tabs (1).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
size="${SIZE:-1680x960}"
settle="${SETTLE:-20}"
tabs="${TABS:-1}"
case "$tabs" in '' | *[!0-9]* | 0*) echo "TABS must be a number from 1, not '$tabs'" >&2; exit 2 ;; esac

# A window-size block is one at least half the size of the window's own buffer,
# the largest IOSurface.
table() {
  python3 -I - <(footprint "$1") <(vmmap "$1" 2>/dev/null) <<'PY'
import re, sys

UNIT = {'B': 1 / 2**20, 'K': 1 / 1024, 'KB': 1 / 1024, 'M': 1, 'MB': 1, 'G': 1024, 'GB': 1024}
MB = lambda number, unit: float(number) * UNIT[unit]
print_, map_ = (open(f, errors='replace').read() for f in sys.argv[1:])

# footprint's first size of a line is the dirty one, what counts to the total.
kinds = {}
for line in print_.splitlines():
    m = re.match(r'\s*([\d.]+) ([KMG]?B)\s+[\d.]+ [KMG]?B\s+[\d.]+ [KMG]?B\s+\d+\s+(.+)', line)
    if m:
        kinds[m[3].strip()] = kinds.get(m[3].strip(), 0) + MB(m[1], m[2])

# The window as it came up, which a smaller screen makes smaller than asked.
window = re.findall(r"IOSurface.*?\s(\d{3,}x\d{3,})\s.*'FlutterMacOS'", map_)

blocks = []
for line in map_.splitlines():
    m = re.match(r'(IOSurface|IOAccelerator|owned)(.*?)\s+(?:[0-9a-f]+-[0-9a-f]+|unmapped-unmapped)\s+\[\s*([\d.]+)([KMG])', line)
    if m:
        blocks.append((m[1], MB(m[3], m[4])))
surfaces = [mb for name, mb in blocks if name == 'IOSurface']
floor = max(surfaces, default=0) / 2
big = [mb for name, mb in blocks if name != 'IOSurface' and floor and mb >= floor]
buffers = [mb for mb in surfaces if mb >= floor > 0]

total = re.search(r'phys_footprint: ([\d.]+) ([KMG]B)', print_)
peak = re.search(r'phys_footprint_peak: ([\d.]+) ([KMG]B)', print_)
if not total or not peak or not kinds:
    raise SystemExit('could not read what footprint printed')
total, peak = MB(*total.groups()), MB(*peak.groups())
of = lambda word: sum(mb for name, mb in kinds.items() if word in name)
graphics, iosurface, malloc, untagged = of('(graphics)'), of('IOSurface'), of('Malloc'), of('Untagged')

rows = [
    (f'{len(big)} window-size textures', sum(big)),
    (f'{len(buffers)} window buffers (IOSurface)', sum(buffers)),
    ('other graphics', graphics + iosurface - sum(big) - sum(buffers)),
    ('malloc', malloc),
    ('untagged', untagged),
    ('else', total - graphics - iosurface - malloc - untagged),
    ('footprint', total),
    ('peak', peak),
]
print(f'window buffer: {window[0] if window else "none found"} pixels\n')
print('| | MB |\n|---|---|')
for name, mb in rows:
    print(f'| {name} | {mb:.0f} |')
PY
}

if [ "${1:-}" = --pid ]; then
  table "${2:?the pid}"
  exit
fi
case "${1:-}" in '' | --wide | --dry-run) ;; *) echo "usage: mem_macos.sh [--wide|--dry-run|--pid <pid>]" >&2; exit 2 ;; esac

export CONFORMANCE_BUNDLE_ID=dev.triasbrata.sshbox.conformance.memory
export CONFORMANCE_CONTAINERS=""
export CONFORMANCE_WINDOW="20 40 ${size%x*} ${size#*x} 0 0 ${size%x*} ${size#*x} "
. "$here/conformance/common.sh"

if [ "${1:-}" = --dry-run ]; then
  "$here/conformance/run.sh" --dry-run
  echo "window: $CONFORMANCE_WINDOW"
  echo "settle: ${settle}s"
  echo "tabs: $tabs"
  exit
fi

# Another run's state is not this one's to remove.
[ ! -e "$STATE" ] || {
  echo "$STATE exists. Left by this script:" >&2
  echo "  CONFORMANCE_BUNDLE_ID=$ID CONFORMANCE_CONTAINERS= tools/conformance/down.sh" >&2
  echo "Left by a conformance pass: finish it, and its own tools/conformance/down.sh" >&2
  exit 1
}
trap '"$here/conformance/down.sh" >/dev/null' EXIT
mkdir -p "$STATE/home"
echo '{"hosts":[],"databases":[]}' >"$STATE/seed.json"
"$here/conformance/run.sh" --no-launch
if [ "${1:-}" = --wide ]; then
  /usr/libexec/PlistBuddy -c "Set :FLTEnableWideGamut true" "$APP/Contents/Info.plist"
  codesign --force --sign - --entitlements "$ROOT/macos/Runner/Release.entitlements" "$APP"
fi
"$here/conformance/run.sh" --start
pid="$(cat "$STATE/app.pid")"

drive() { "$here/conformance/drive.sh" "$@"; }
# The load: shells of this machine, with 500 lines in each.
# Until the app is still up and there is time left.
waiting() {
  if [ $SECONDS -ge $deadline ] || ! kill -0 "$pid" 2>/dev/null; then
    echo "$1; on screen:" >&2
    drive list >&2 || true
    exit 1
  fi
  sleep 1
}
fill() {
  until drive term 'seq 1 500\n' >/dev/null 2>&1; do
    drive tap 'Not now' >/dev/null 2>&1 || true # no agent on this machine
    waiting "no shell came up"
  done
}
# Home's card, not the sidebar's "This machine", which opens no shell. Pressed
# once: a second press could open a second tab, another load.
deadline=$((SECONDS + 90))
until drive tap 'A shell on this machine' >/dev/null 2>&1; do waiting "Home did not come up"; done
fill
for ((tab = 2; tab <= tabs; tab++)); do
  deadline=$((SECONDS + 90))
  until drive tap 'Local shell' right >/dev/null 2>&1; do waiting "no tab to duplicate"; done
  until drive tap 'Duplicate session' >/dev/null 2>&1; do waiting "no Duplicate session in the tab's menu"; done
  sleep 2 # the new tab's page, before it is typed into
  fill
done
sleep "$settle" # at rest: what stays is what is measured
echo "Asked for a window of $size points, shell tabs: $tabs, 500 lines in each, ${settle}s at rest$([ "${1:-}" != --wide ] || echo ', wide colour')"
table "$pid"
