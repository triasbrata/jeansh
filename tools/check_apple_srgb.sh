#!/usr/bin/env bash
# The Mac window is drawn in 8 bits because the runner's SRGBProject answers a
# getter of the engine's that no public header declares (#1293). This compiles
# that class against the real engine and asks. It needs no P3 screen: on an sRGB
# one, as CI's, the window's surface is 8 bits with or without the class.
#
# Needs a Mac and the framework a macOS build leaves:
#   fvm flutter build macos --debug && tools/check_apple_srgb.sh
# No window is shown and nothing is left but build/.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUNNER="$ROOT/macos/Runner/MainFlutterWindow.swift"
FRAMEWORKS="$ROOT/build/macos/Build/Products/Debug"
[ -d "$FRAMEWORKS/FlutterMacOS.framework" ] ||
  { echo "no $FRAMEWORKS/FlutterMacOS.framework: run fvm flutter build macos --debug first" >&2; exit 1; }
WORK="$ROOT/build/apple_srgb"
rm -rf "$WORK" && mkdir -p "$WORK"

# Both places that start an engine must choose it.
uses=$(grep -c 'project: SRGBProject.chosen()' "$RUNNER" || true)
[ "$uses" -eq 2 ] ||
  { echo "❌ sRGB window: $uses of 2 engines start from SRGBProject.chosen()"; exit 1; }

# The class alone: the rest of the runner needs the whole app.
{
  printf 'import Cocoa\nimport FlutterMacOS\n\n'
  sed -n '/^final class SRGBProject/,/^}/p' "$RUNNER"
} >"$WORK/SRGBProject.swift"
xcrun swiftc -F "$FRAMEWORKS" -framework FlutterMacOS \
  -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
  "$WORK/SRGBProject.swift" "$ROOT/tools/apple_srgb/main.swift" -o "$WORK/check"
"$WORK/check"
