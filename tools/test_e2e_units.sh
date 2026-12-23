#!/usr/bin/env bash
# Every unit in tools/e2e_android.sh's UNITS has a u_<unit> function. A unit
# without one made every shard exit at "no u_<unit> for unit <unit>" after
# the emulator was up and the app installed, failing the release gate for
# hours (v1.0.122). The script cannot be run off the emulator, so this takes
# the definitions at its end (from u_smoke to the script's own check, nothing
# but function definitions and the loop that evals some) and runs that alone.
set -eu
cd "$(dirname "$0")/.."
script=${1:-tools/e2e_android.sh}
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
{
  echo 'UNITS=('
  E2E_UNITS=list bash "$script"
  echo ')'
  sed -n '/^u_smoke()/,/^  declare -F "u_\$unit"/p' "$script"
  echo 'done'
} >"$tmp"
bash "$tmp"
echo "every unit has its function"

# A block defined below the E2E_ONLY branch cannot be asked for alone (e2e.yml's
# `block`): only the helpers of a whole run may be there, and each u_<unit>.
below=$(sed -n '/^if \[ -n "${E2E_ONLY:-}" \]; then/,$p' "$script" |
  grep -oE '^[a-z_0-9]+\(\)' | tr -d '()' |
  grep -vE '^(u_.*|report|report_bare|gating|gate|gate_bare|keep_chat_shots|stand_in_flow|unit_limit|run_unit)$' || true)
if [ -n "$below" ]; then
  echo "::error::defined below the E2E_ONLY branch, move above it:" $below
  exit 1
fi
echo "no block is defined below the E2E_ONLY branch"
