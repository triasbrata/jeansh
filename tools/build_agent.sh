#!/usr/bin/env bash
# Builds jeansh-agent (agent/) as a static binary for every host the app can
# upload it to: build/agent/<os>-<arch>/jeansh-agent (jeansh-agent.exe on windows). JEANSH_AGENT_VERSION
# (X.Y.Z, the release's) is stamped into `jeansh-agent version`.
set -euo pipefail
stamp=""
[ -z "${JEANSH_AGENT_VERSION:-}" ] || stamp=" -X main.Version=$JEANSH_AGENT_VERSION"
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/agent"
for target in linux/amd64 linux/arm64 darwin/arm64 darwin/amd64 windows/amd64 windows/arm64; do
  os="${target%/*}"; arch="${target#*/}"
  exe=""; [ "$os" = windows ] && exe=".exe"
  out="$root/build/agent/$os-$arch"
  mkdir -p "$out"
  CGO_ENABLED=0 GOOS="$os" GOARCH="$arch" go build -trimpath -ldflags "-s -w$stamp" -o "$out/jeansh-agent$exe" .
  echo "$out/jeansh-agent$exe  $(wc -c <"$out/jeansh-agent$exe" | tr -d ' ') bytes"
done
