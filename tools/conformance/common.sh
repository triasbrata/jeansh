# Sourced by up.sh, run.sh, drive.sh and down.sh: where the test profile lives.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
# The real app's bundle id, never used here. A macOS app's preferences and
# Application Support folder are named by its bundle id, and the keychain
# service below is too: another id is another profile.
DEFAULT_ID=dev.triasbrata.sshbox
ID="${CONFORMANCE_BUNDLE_ID:-$DEFAULT_ID.conformance}"
DATA="$HOME/Library/Application Support/$ID"
OUT="$ROOT/build/conformance"
STATE="$OUT/state" # passwords, ports, the built app: down.sh removes it
SHOTS="$OUT/shots" # the screenshots: kept
APP="$STATE/Jeansh Conformance.app"
# Set but empty (mem_macos.sh, which starts none): down.sh leaves containers be.
CONTAINERS="${CONFORMANCE_CONTAINERS-jeansh-conf-shell jeansh-conf-agent jeansh-conf-db}"

# down.sh deletes all of $ID's data, so only an id of the test profile passes.
# Compared without case, as the Mac's disk is, and with no path in it.
lower=$(printf %s "$ID" | tr '[:upper:]' '[:lower:]')
case "$lower" in
  *[!a-z0-9.-]*) lower= ;;
esac
case "$lower" in
  "$DEFAULT_ID".conformance*) ;;
  *)
    echo "refusing: '$ID' is not a test profile ($DEFAULT_ID.conformance…); its data folder would be '$DATA'" >&2
    exit 2
    ;;
esac

# The version the app is built as, and the agent on the host: the same, so
# Agent mode installs and downloads nothing.
VERSION=$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml")
