#!/usr/bin/env bash
# Starts one local Pyroscope for the dev builds (docs/profiling.md): the
# official macOS release, every port on 127.0.0.1, its own data folder, profiles
# kept for WREN_PYROSCOPE_KEEP (72h). No system service: down.sh ends it.
#
#   WREN_PYROSCOPE_PORT  the web page and ingest port (4040); the three after it
#                        are used too
#   WREN_PYROSCOPE_DIR   binary, data, log and pid
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=common.sh
. "$here/common.sh"

version=2.5.1
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) arch=arm64; sum=670e08bc5ceaec5f4b75899bc43c08488924c4b35fbee12a03cbc463a6baf1a9 ;;
  Darwin-x86_64) arch=amd64; sum=4cd91c1e8d41deb4eac11bbd0624530adb876755f2927531c7cba42d60a72bc5 ;;
  *) echo "up.sh is for macOS only" >&2; exit 1 ;;
esac
keep="${WREN_PYROSCOPE_KEEP:-72h}"

if pid="$(running)"; then
  echo "Pyroscope already runs (pid $pid): http://127.0.0.1:$port"
  exit 0
fi
for p in "$port" $((port + 1)) $((port + 2)) $((port + 3)); do
  if lsof -nP -iTCP:"$p" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "port $p is taken; set WREN_PYROSCOPE_PORT" >&2
    exit 1
  fi
done

mkdir -p "$dir/data"
chmod 700 "$dir"
if [ ! -x "$bin" ] || [ "$("$bin" -version 2>/dev/null | awk '/^pyroscope, version/{print $3}')" != "$version" ]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL --proto '=https' -o "$tmp/pyroscope.tar.gz" \
    "https://github.com/grafana/pyroscope/releases/download/v$version/pyroscope_${version}_darwin_$arch.tar.gz"
  echo "$sum  $tmp/pyroscope.tar.gz" | shasum -a 256 -c - >/dev/null
  tar -xzf "$tmp/pyroscope.tar.gz" -C "$tmp" pyroscope
  mkdir -p "$(dirname "$bin")"
  mv "$tmp/pyroscope" "$bin"
fi

local=127.0.0.1
grpc=$((port + 1))
gossip=$((port + 2))
raft=$((port + 3))
data="$dir/data"
# usage-stats is on by default and reports to grafana.com: off.
nohup "$bin" -target=all -architecture.storage=v2 \
  -usage-stats.enabled=false -self-profiling.disable-push \
  -server.http-listen-address=$local -server.http-listen-port="$port" \
  -server.grpc-listen-address=$local -server.grpc-listen-port=$grpc \
  -memberlist.bind-addr=$local -memberlist.bind-port=$gossip \
  -memberlist.advertise-addr=$local -memberlist.advertise-port=$gossip \
  -metastore.address=$local:$grpc -query-backend.address=$local:$grpc \
  -metastore.raft.bind-address=$local:$raft -metastore.raft.advertise-address=$local:$raft \
  -metastore.raft.server-id=$local:$raft \
  -segment-writer.lifecycler.addr=$local -distributor.ring.instance-addr=$local \
  -query-frontend.instance-addr=$local \
  -metastore.min-ready-duration=0s -segment-writer.min-ready-duration=0s \
  -storage.backend=filesystem -storage.filesystem.dir="$data/shared" \
  -metastore.data-dir="$data/metastore" -metastore.raft.dir="$data/raft" \
  -metastore.raft.snapshots-dir="$data/raft" -compaction-worker.temp-dir="$data/tmp" \
  -retention-period="$keep" >"$dir/server.log" 2>&1 </dev/null &
pid=$!
echo "$pid" >"$dir/pid"

deadline=$((SECONDS + 90))
until curl -sf -m 2 "http://127.0.0.1:$port/ready" >/dev/null; do
  if ! kill -0 "$pid" 2>/dev/null || [ $SECONDS -ge $deadline ]; then
    kill "$pid" 2>/dev/null || true
    rm -f "$dir/pid"
    echo "Pyroscope did not start:" >&2
    tail -n 5 "$dir/server.log" | cut -c1-200 >&2
    exit 1
  fi
  sleep 1
done
# A release that opened a port elsewhere is not left running.
if lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN -Fn | grep '^n' | grep -qv '^n127\.0\.0\.1:'; then
  lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN >&2
  kill "$pid"
  rm -f "$dir/pid"
  echo "Pyroscope listened beyond 127.0.0.1 and was stopped" >&2
  exit 1
fi
echo "Pyroscope $version: http://127.0.0.1:$port  (profiles kept $keep in $data)"
echo "stop it with $here/down.sh"
