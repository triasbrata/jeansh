#!/usr/bin/env bash
# Operates the running test app from inside it, for a terminal with no
# Accessibility or Screen Recording permission. drive.dart lists the commands.
#   drive.sh tap Files
#   drive.sh shot S2 files    build/conformance/shots/S2-files-{dark,light}.png
# An open menu keeps the colours it opened with, so `shot`, which switches the
# theme under it, draws it dark on dark in light. For a menu in light: `drive.sh
# theme light`, open the menu, then `drive.sh shot <file.png>`, one argument.
. "$(dirname "$0")/common.sh"
[ $# -gt 0 ] || { echo "usage: drive.sh <command> [words…]" >&2; exit 2; }
folder="$STATE/drive"
[ -d "$folder" ] || { echo "the test app is not running: run.sh first" >&2; exit 1; }
# One command to the app; prints its answer.
send() {
  local name deadline answer
  name="$folder/$(date +%s)-$$"
  printf '%s\0' "$@" >"$name.part"
  mv "$name.part" "$name.cmd"
  deadline=$((SECONDS + 30))
  until [ -f "$name.out" ]; do
    [ $SECONDS -lt $deadline ] || { echo "the test app did not answer" >&2; return 1; }
    sleep 0.1
  done
  answer=$(cat "$name.out")
  rm -f "$name.out"
  printf '%s\n' "$answer"
  [[ $answer != error:* ]]
}
# `shot <file.png>` is the app's own command: one shot, the theme as it is.
if [ "$1" != shot ] || [ $# -eq 2 ]; then
  send "$@"
  exit
fi
# A board is shot in both themes, and the app left dark.
[ $# -eq 3 ] || { echo "usage: drive.sh shot <page> <board>" >&2; exit 2; }
for theme in light dark; do
  send theme $theme >/dev/null
  send shot "$SHOTS/$2-$3-$theme.png" >/dev/null
done
echo "$SHOTS/$2-$3-{dark,light}.png"
