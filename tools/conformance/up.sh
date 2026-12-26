#!/usr/bin/env bash
# Starts the throwaway SSH hosts in Apple `container`, on loopback ports with a
# password of this run's, and writes the seed run.sh hands the app.
. "$(dirname "$0")/common.sh"
for tool in container go nc openssl; do
  command -v "$tool" >/dev/null || { echo "up.sh needs $tool" >&2; exit 2; }
done
"$HERE/down.sh" >/dev/null # a second up starts from nothing
# `container ls`, not `system status`: the latter can say "not running" from a
# background session while the service answers.
container ls >/dev/null 2>&1 || container system start --enable-kernel-install

umask 077
mkdir -p "$STATE/conf" "$STATE/home"
password=$(openssl rand -hex 16)
printf %s "$password" >"$STATE/conf/password"
cp "$HERE/host.sh" "$STATE/conf/"
arch=$(uname -m)
[ "$arch" != x86_64 ] || arch=amd64
(cd "$ROOT/agent" &&
  CGO_ENABLED=0 GOOS=linux GOARCH=$arch go build -trimpath -ldflags "-X main.Version=${VERSION%%+*}" -o "$STATE/conf/jeansh-agent" . &&
  CGO_ENABLED=0 GOOS=linux GOARCH=$arch go build -trimpath -o "$STATE/conf/claude" ./internal/fakeclaude)

free_port() {
  local port
  while port=$((40000 + RANDOM % 9000)); nc -z 127.0.0.1 "$port" 2>/dev/null; do :; done
  echo "$port"
}

seed=$(sed "s/__PASSWORD__/$password/g" "$HERE/seed.json")
ports=()
for name in $CONTAINERS; do
  role=${name#jeansh-conf-}
  port=$(free_port)
  ports+=("$port")
  container run -d --progress none --name "$name" -p "127.0.0.1:$port:22" -v "$STATE/conf:/conf" \
    docker.io/library/alpine:3.21 sh /conf/host.sh "$role" >/dev/null
  seed=${seed//\"__PORT_${role}__\"/$port}
done
printf '%s\n' "$seed" >"$STATE/seed.json"

# sshd's own greeting: the published port answers before sshd does. Read with a
# time limit of bash's own; nc on a Mac waits for the server to hang up.
greets() { (exec 3<>"/dev/tcp/127.0.0.1/$1" && read -r -t 3 line <&3 && [[ $line == SSH-* ]]) 2>/dev/null; }
deadline=$((SECONDS + 300))
i=0
for name in $CONTAINERS; do
  until greets "${ports[$i]}"; do
    if [ $SECONDS -ge $deadline ]; then
      echo "$name did not start:" >&2
      container logs "$name" 2>&1 | tail -n 20 >&2
      exit 1
    fi
    sleep 1
  done
  echo "$name: ssh demo@127.0.0.1:${ports[$i]}"
  i=$((i + 1))
done
