#!/usr/bin/env bash
# Signs a release's metadata: base64 of the raw ed25519 signature over the
# file's exact bytes, which is what the app checks
# (lib/src/update/feed_signature.dart). latest.json and
# jeansh-agent.SHA256SUMS are signed this way.
#
#   UPDATE_FEED_SIGNING_KEY=<PEM> tools/sign_release.sh file file.sig
#
# The key is the PEM text of a private key tools/feed_key.sh made, from the
# release environment's secret UPDATE_FEED_SIGNING_KEY; it only ever touches a
# 0600 file that is removed on exit. Before signing, the key is held to the
# public keys committed in lib/src/update/release_keys.dart (override the file
# with RELEASE_KEYS_SOURCE, for a dry run), so a wrong secret fails here rather
# than making a release the apps would refuse. The signature is then verified
# with openssl, so a bad one is never published.
set -euo pipefail
umask 077

file=${1:?usage: sign_release.sh file file.sig}
out=${2:?usage: sign_release.sh file file.sig}
source_file=${RELEASE_KEYS_SOURCE:-lib/src/update/release_keys.dart}
[ -n "${UPDATE_FEED_SIGNING_KEY:-}" ] || { echo "::error::UPDATE_FEED_SIGNING_KEY is not set" >&2; exit 1; }
[ -s "$file" ] || { echo "::error::$file is missing or empty" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf '%s\n' "$UPDATE_FEED_SIGNING_KEY" > "$work/key.pem"

openssl pkey -in "$work/key.pem" -pubout -out "$work/pub.pem" 2> /dev/null ||
  { echo "::error::UPDATE_FEED_SIGNING_KEY is not a private key" >&2; exit 1; }
have=$(openssl pkey -in "$work/key.pem" -pubout -outform DER | tail -c 32 | base64 | tr -d '\n')
committed=$(sed -E -n "s/^const (main|spare)PublicKey = '(.*)';\$/\\2/p" "$source_file")
[ -n "$committed" ] || { echo "::error::no public keys in $source_file" >&2; exit 1; }
printf '%s\n' "$committed" | grep -qxF -- "$have" ||
  { echo "::error::UPDATE_FEED_SIGNING_KEY is not a key whose public half is committed in $source_file" >&2; exit 1; }

openssl pkeyutl -sign -rawin -inkey "$work/key.pem" -in "$file" -out "$work/sig.bin"
openssl pkeyutl -verify -rawin -pubin -inkey "$work/pub.pem" -in "$file" -sigfile "$work/sig.bin" > /dev/null ||
  { echo "::error::the signature made does not verify" >&2; exit 1; }
base64 < "$work/sig.bin" | tr -d '\n' > "$out"
echo "signed $file -> $out"
