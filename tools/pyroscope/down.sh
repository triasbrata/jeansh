#!/usr/bin/env bash
# Stops the Pyroscope up.sh started. Its profiles stay; delete the folder to
# drop them.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=common.sh
. "$here/common.sh"

if ! pid="$(running)"; then
  rm -f "$dir/pid"
  echo "Pyroscope does not run"
  exit 0
fi
kill "$pid"
deadline=$((SECONDS + 60))
while running >/dev/null; do
  if [ $SECONDS -ge $deadline ]; then
    echo "pid $pid is still running after 60 s" >&2
    exit 1
  fi
  sleep 1
done
rm -f "$dir/pid"
echo "Pyroscope stopped; profiles are in $dir/data"
