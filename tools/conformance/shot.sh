#!/usr/bin/env bash
# Saves the test app's window, and nothing else on the screen, as
# build/conformance/shots/<page>-<board>.png. Needs Screen Recording for the
# terminal it runs in.  shot.sh S15 hosts-dark
. "$(dirname "$0")/common.sh"
page="${1:?usage: shot.sh <page> <board>}"
board="${2:?usage: shot.sh <page> <board>}"
pid=$(cat "$STATE/app.pid")
window=$(swift -e 'import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
where w[kCGWindowOwnerPID as String] as! Int == pid && w[kCGWindowLayer as String] as! Int == 0 {
  print(w[kCGWindowNumber as String]!)
  break
}' "$pid")
[ -n "$window" ] || { echo "the test app has no window on screen" >&2; exit 1; }
mkdir -p "$SHOTS"
screencapture -x -o -l "$window" "$SHOTS/$page-$board.png"
echo "$SHOTS/$page-$board.png"
