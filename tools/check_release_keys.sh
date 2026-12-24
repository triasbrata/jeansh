#!/usr/bin/env bash
# Fails while lib/src/update/release_keys.dart does not hold two real public
# keys. Run by ci.yml, so the placeholders cannot be merged unnoticed, and by
# release.yml before any desktop build, feed or jeansh-agent is made: an app
# built without keys would take no update and install no agent.
set -euo pipefail

src=${1:-lib/src/update/release_keys.dart}
read_key() { sed -n "s/^const $1 = '\\(.*\\)';\$/\\1/p" "$src"; }

keys=()
for name in mainPublicKey sparePublicKey; do
  key=$(read_key "$name")
  [ -n "$key" ] || { echo "::error::$src has no $name" >&2; exit 1; }
  case $key in
    OWNER-MAKES-*)
      echo "::error::$src still holds a placeholder for $name. The project owner runs tools/feed_key.sh ${name%PublicKey} once and commits the file." >&2
      exit 1 ;;
  esac
  bytes=$(printf '%s' "$key" | base64 -d 2> /dev/null | wc -c | tr -d ' ')
  [ "$bytes" = 32 ] || { echo "::error::$name is not a 32-byte base64 key" >&2; exit 1; }
  keys+=("$key")
done
[ "${keys[0]}" != "${keys[1]}" ] ||
  { echo "::error::the spare key is the main key, so it spares nothing" >&2; exit 1; }
echo "both release keys are real"
