#!/usr/bin/env bash
# A dry run of release signing, with throwaway keys in a scratch copy:
# tools/feed_key.sh makes the two pairs and prints only public halves,
# tools/check_release_keys.sh fails until both are there,
# tools/sign_release.sh signs with either and the signature verifies, and a
# changed file or another key does not. Needs OpenSSL 3+. Nothing here touches
# the real keys or the committed file.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

openssl genpkey -algorithm ed25519 -out "$work/probe.pem" 2> /dev/null ||
  { echo "SKIP: this openssl cannot make ed25519 keys"; exit 0; }

# A copy with the placeholders back, whatever is committed by now.
mkdir -p "$work/repo/lib/src/update"
keys="$work/repo/lib/src/update/release_keys.dart"
sed -e "s|^const mainPublicKey = .*|const mainPublicKey = 'OWNER-MAKES-THE-MAIN-KEY';|" \
    -e "s|^const sparePublicKey = .*|const sparePublicKey = 'OWNER-MAKES-THE-SPARE-KEY';|" \
  "$root/lib/src/update/release_keys.dart" > "$keys"
check() { "$root/tools/check_release_keys.sh" "$keys" > /dev/null 2>&1; }
check && fail "the placeholders were accepted"

for which in main spare; do
  out=$(cd "$work/repo" && "$root/tools/feed_key.sh" $which "$work/$which.pem")
  [ "$(stat -c %a "$work/$which.pem" 2> /dev/null || stat -f %Lp "$work/$which.pem")" = 600 ] ||
    fail "the $which private key is not 0600"
  case $out in *PRIVATE*) fail "feed_key.sh printed key material" ;; esac
  secret=$(sed -n '2p' "$work/$which.pem")
  case $out in *"$secret"*) fail "feed_key.sh printed the $which private key" ;; esac
  [ $which = spare ] || { check && fail "one key was enough"; }
done
check || fail "two real keys were refused"
(cd "$work/repo" && "$root/tools/feed_key.sh" main "$work/main.pem") > /dev/null 2>&1 &&
  fail "feed_key.sh overwrote an existing key"
(cd "$work/repo" && "$root/tools/feed_key.sh" other "$work/x.pem") > /dev/null 2>&1 &&
  fail "feed_key.sh took a key that is neither main nor spare"
main_line=$(grep "^const mainPublicKey" "$keys")
sed "s|^const sparePublicKey = .*|${main_line/mainPublicKey/sparePublicKey}|" "$keys" > "$work/twice.dart"
"$root/tools/check_release_keys.sh" "$work/twice.dart" > /dev/null 2>&1 && fail "one key twice was accepted"

# Sign with each, verify, tamper.
export RELEASE_KEYS_SOURCE="$keys"
printf '{"version":"9.9.9","build":1}\n' > "$work/latest.json"
printf '{"version":"9.9.9","build":2}\n' > "$work/tampered.json"
for which in main spare; do
  UPDATE_FEED_SIGNING_KEY=$(cat "$work/$which.pem") \
    "$root/tools/sign_release.sh" "$work/latest.json" "$work/$which.sig" > /dev/null
  openssl base64 -d -A < "$work/$which.sig" > "$work/sig.bin"
  [ "$(wc -c < "$work/sig.bin" | tr -d ' ')" = 64 ] || fail "the signature is not 64 bytes"
  openssl pkey -in "$work/$which.pem" -pubout -out "$work/pub.pem"
  openssl pkeyutl -verify -rawin -pubin -inkey "$work/pub.pem" -in "$work/latest.json" -sigfile "$work/sig.bin" > /dev/null ||
    fail "the $which signature does not verify"
  openssl pkeyutl -verify -rawin -pubin -inkey "$work/pub.pem" -in "$work/tampered.json" -sigfile "$work/sig.bin" > /dev/null 2>&1 &&
    fail "a changed file verifies"
done

# A key that is not a committed one never signs.
openssl genpkey -algorithm ed25519 -out "$work/other.pem" 2> /dev/null
for bad in "$(cat "$work/other.pem")" '' 'not a key'; do
  UPDATE_FEED_SIGNING_KEY=$bad "$root/tools/sign_release.sh" "$work/latest.json" "$work/bad.sig" > /dev/null 2>&1 &&
    fail "signed with a key that is not committed"
  [ ! -e "$work/bad.sig" ] || fail "a signature was left behind by a refused signing"
done
echo "release signing: ok"
