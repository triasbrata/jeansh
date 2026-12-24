#!/usr/bin/env bash
# Makes one of the two ed25519 key pairs that release signatures are checked
# against, once, on the project owner's own machine. Run it from the
# repository root:
#
#   tools/feed_key.sh main  [private-key-file]
#   tools/feed_key.sh spare [private-key-file]
#
# It writes the PRIVATE key to a file (default ~/.jeansh-<main|spare>-signing-key.pem,
# mode 0600, never overwritten), prints only the PUBLIC key, and writes it to
# lib/src/update/release_keys.dart, which is the one change to commit. The
# private keys are never printed and never put in the repository.
#
# The MAIN key is the one CI signs with:
#
#   gh secret set UPDATE_FEED_SIGNING_KEY --env release < ~/.jeansh-main-signing-key.pem
#
# The SPARE is given to nothing. Keep it offline, apart from the main one. If
# the main key is lost or leaks, set the secret to the spare and release: every
# installed app already trusts it. Then make a new pair for the next one.
#
# Needs OpenSSL 3 or newer (macOS's own LibreSSL cannot make ed25519 keys:
# `brew install openssl`, and put it first on PATH).
#
# Rollout. The first release that carries real keys reaches users through the
# OLD updater, which ignores signatures, so that release installs; from it on,
# every update and every jeansh-agent download is checked. Order: run this
# script for both, set the secret, commit release_keys.dart, let CI release.
set -euo pipefail
umask 077

which=${1:-}
case $which in
  main) name=mainPublicKey ;;
  spare) name=sparePublicKey ;;
  *) echo "usage: tools/feed_key.sh main|spare [private-key-file]" >&2; exit 2 ;;
esac
key=${2:-$HOME/.jeansh-$which-signing-key.pem}
src=lib/src/update/release_keys.dart
[ -f "$src" ] || { echo "run this from the repository root ($src not found)" >&2; exit 1; }
[ ! -e "$key" ] || { echo "$key exists; not overwriting it (pass another path to make a new key)" >&2; exit 1; }

openssl genpkey -algorithm ed25519 -out "$key" 2> /dev/null ||
  { echo "this openssl cannot make ed25519 keys; install OpenSSL 3 or newer" >&2; rm -f "$key"; exit 1; }
chmod 600 "$key"

# A raw ed25519 public key is the last 32 bytes of its DER encoding.
pub=$(openssl pkey -in "$key" -pubout -outform DER | tail -c 32 | base64 | tr -d '\n')
[ ${#pub} -eq 44 ] || { echo "could not read the public key back" >&2; exit 1; }

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
sed "s|^const $name = .*|const $name = '$pub';|" "$src" > "$tmp"
grep -q "^const $name = '$pub';\$" "$tmp" || { echo "could not write $src" >&2; exit 1; }
cat "$tmp" > "$src"

echo "Public $which key (now in $src, to commit):"
echo "  $pub"
echo
echo "Private key: $key  (keep it; it is not printed and not in the repository)"
if [ "$which" = main ]; then
  echo "Give it to CI once:"
  echo "  gh secret set UPDATE_FEED_SIGNING_KEY --env release < $key"
else
  echo "Keep this one offline. CI is not given it."
fi
