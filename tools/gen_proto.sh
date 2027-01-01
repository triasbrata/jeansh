#!/usr/bin/env bash
# Generates Go (agent/proto/gen/) and Dart (lib/src/agent/proto/) Protobuf and
# gRPC bindings from agent/proto/wren_agent.proto.
#
# Usage:
#   tools/gen_proto.sh          Generate bindings in place.
#   tools/gen_proto.sh --check  Regenerate into a temp dir and fail if stale.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROTO_DIR="$ROOT/agent/proto"
PROTO_FILE="$PROTO_DIR/wren_agent.proto"
GO_OUT="$PROTO_DIR/gen"
DART_OUT="$ROOT/lib/src/agent/proto"

# Pinned plugin versions for reproducible codegen across machines & CI.
PROTOC_GEN_GO_VERSION="v1.36.6"
PROTOC_GEN_GO_GRPC_VERSION="v1.5.1"
PROTOC_PLUGIN_DART_VERSION="25.1.0"

CHECK_MODE=0
for arg in "$@"; do
  case "$arg" in
    --check) CHECK_MODE=1 ;;
    -h|--help)
      sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "gen_proto.sh: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

# Ensure GOPATH/bin and pub-cache/bin are on PATH so installed plugins are found.
if command -v go >/dev/null 2>&1; then
  GOPATH_BIN="$(go env GOPATH)/bin"
  export PATH="$GOPATH_BIN:$PATH"
fi
PUB_CACHE_BIN="${PUB_CACHE:-$HOME/.pub-cache}/bin"
export PATH="$PUB_CACHE_BIN:$PATH"

ensure_tools() {
  if ! command -v protoc >/dev/null 2>&1; then
    echo "gen_proto.sh: protoc not found in PATH." >&2
    echo "  macOS:  brew install protobuf" >&2
    echo "  Ubuntu: sudo apt-get install -y protobuf-compiler" >&2
    exit 1
  fi

  if ! command -v protoc-gen-go >/dev/null 2>&1; then
    echo "gen_proto.sh: installing protoc-gen-go@${PROTOC_GEN_GO_VERSION}..." >&2
    go install "google.golang.org/protobuf/cmd/protoc-gen-go@${PROTOC_GEN_GO_VERSION}"
  fi

  if ! command -v protoc-gen-go-grpc >/dev/null 2>&1; then
    echo "gen_proto.sh: installing protoc-gen-go-grpc@${PROTOC_GEN_GO_GRPC_VERSION}..." >&2
    go install "google.golang.org/grpc/cmd/protoc-gen-go-grpc@${PROTOC_GEN_GO_GRPC_VERSION}"
  fi

  if ! command -v protoc-gen-dart >/dev/null 2>&1; then
    echo "gen_proto.sh: installing protoc_plugin ${PROTOC_PLUGIN_DART_VERSION}..." >&2
    dart pub global activate protoc_plugin "$PROTOC_PLUGIN_DART_VERSION" >/dev/null
  fi
}

generate_into() {
  local go_dest="$1"
  local dart_dest="$2"
  mkdir -p "$go_dest" "$dart_dest"

  protoc \
    -I "$PROTO_DIR" \
    --go_out="$go_dest" \
    --go_opt=paths=source_relative \
    --go-grpc_out="$go_dest" \
    --go-grpc_opt=paths=source_relative \
    --dart_out="grpc:$dart_dest" \
    "$PROTO_FILE"
}

ensure_tools

if [ "$CHECK_MODE" -eq 1 ]; then
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  generate_into "$TMP_DIR/go" "$TMP_DIR/dart"

  stale=0
  # Ignore only the protoc patch-version comment line in Go headers so macOS
  # and Linux CI runners with slightly different libprotoc versions agree.
  if ! diff -ruN -I '^//[[:space:]-]*protoc[[:space:]][[:space:]]*v[0-9]' "$TMP_DIR/go" "$GO_OUT"; then
    echo "gen_proto.sh: Go bindings in agent/proto/gen/ are stale. Run tools/gen_proto.sh." >&2
    stale=1
  fi
  if ! diff -ruN "$TMP_DIR/dart" "$DART_OUT"; then
    echo "gen_proto.sh: Dart bindings in lib/src/agent/proto/ are stale. Run tools/gen_proto.sh." >&2
    stale=1
  fi
  if [ "$stale" -ne 0 ]; then
    exit 1
  fi
  echo "gen_proto.sh: Go and Dart protobuf bindings are up to date."
  exit 0
fi

# Clean target directories before regenerating so removed files don't linger.
rm -rf "$GO_OUT" "$DART_OUT"
generate_into "$GO_OUT" "$DART_OUT"
echo "gen_proto.sh: generated Go bindings in agent/proto/gen/ and Dart bindings in lib/src/agent/proto/."
