#!/usr/bin/env bash
# Stops the test app and removes the containers and the whole test profile.
# The screenshots stay.
. "$(dirname "$0")/common.sh"

# Only the app this harness started: the pid must still be that binary.
if [ -f "$STATE/app.pid" ]; then
  pid=$(cat "$STATE/app.pid")
  case "$(ps -o command= -p "$pid" 2>/dev/null || true)" in
    "$APP"/*)
      kill "$pid"
      for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done ;;
  esac
fi
# Only these three names; anything else in `container` is left alone.
if command -v container >/dev/null; then
  for name in $CONTAINERS; do
    container delete --force "$name" >/dev/null 2>&1 || true
    ! container inspect "$name" >/dev/null 2>&1 ||
      { echo "could not remove the container $name" >&2; exit 1; }
  done
fi
if [ "$(uname -s)" = Darwin ]; then
  while security delete-generic-password -s "$ID" >/dev/null 2>&1; do :; done
  defaults delete "$ID" >/dev/null 2>&1 || true
  lib="$HOME/Library"
  rm -rf "$DATA" "$lib/Preferences/$ID.plist" "$lib/Caches/$ID" "$lib/HTTPStorages/$ID" \
    "$lib/WebKit/$ID" "$lib/Saved Application State/$ID.savedState"
fi
rm -rf "$STATE"
rmdir "$OUT" 2>/dev/null || true
echo "removed the test hosts and the test profile $ID"
