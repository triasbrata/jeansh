#!/usr/bin/env bash
# e2e_wol_android.sh: Wake-on-LAN on the emulator (#521). Run inside
# android-emulator-runner's script, with the APK built with
# --dart-define=JEANSH_WOL_TARGET=10.0.2.2:40009 (read by debug builds only).
#
# The host is seeded straight into the app's preferences (the editor is covered
# by widget tests): an unreachable TEST-NET address, a typed MAC, the option on,
# signed in by Tailscale so no secret is wanted (the dial times out first).
# A listener on the runner takes the packet the app sends at 10.0.2.2. A real
# broadcast cannot be proved here: the emulator's network is NAT behind the
# runner, so nothing on it would hear one.
set -uo pipefail

PKG=cloud.brata.terminal
APK="${APK:-build/app/outputs/flutter-apk/app-debug.apk}"
EVIDENCE=build/e2e-evidence
GOT=build/e2e-evidence/wol-received.hex
mkdir -p "$EVIDENCE"
rc=0

adb wait-for-device
adb install -r -t "$APK" || { echo "❌ the APK did not install"; exit 1; }

python3 - <<'PY' > build/wol-prefs.xml
import html, json
hosts = [{
    "id": "wol1", "label": "wolbox", "host": "192.0.2.1", "username": "x",
    "port": 22, "authMethod": "tailscale", "wol": True, "wolAuto": False,
    "wolMac": "a8:bb:cc:dd:ee:f0",
}]
print('<?xml version="1.0" encoding="utf-8" standalone="yes" ?>')
print("<map>")
print('<string name="flutter.sshbox.hosts.v1">%s</string>' % html.escape(json.dumps(hosts), quote=True))
print('<boolean name="flutter.sshbox.onboarding.done" value="true" />')
print('<boolean name="flutter.sshbox.telemetry.notice" value="true" />')
print('<boolean name="flutter.sshbox.telemetry.on" value="false" />')
print("</map>")
PY
adb shell am force-stop "$PKG"
adb push build/wol-prefs.xml /data/local/tmp/wol-prefs.xml >/dev/null
adb shell "run-as $PKG sh -c 'mkdir -p shared_prefs && cp /data/local/tmp/wol-prefs.xml shared_prefs/FlutterSharedPreferences.xml'" ||
  { echo "❌ the preferences were not written"; exit 1; }

# The runner's listener, for the whole flow and a little after.
python3 tools/e2e_udp_listener.py 40009 "$GOT" 360 &
listener=$!
sleep 1

echo "=== Wake and retry"
if timeout 600 maestro test .maestro/wol.yaml; then
  echo "✅ Wake and retry shows, Waking, the retry"
else
  echo "❌ Wake and retry"
  rc=1
fi
sleep 2
kill "$listener" 2>/dev/null

want="$(python3 -c 'print("ff"*6 + "a8bbccddeef0"*16)')"
if [ -s "$GOT" ] && grep -qx "$want" "$GOT"; then
  echo "✅ the magic packet reached the runner: $(wc -l <"$GOT") datagram(s), 6 x FF and the MAC 16 times"
else
  echo "❌ no magic packet with the right bytes reached the runner:"
  cat "$GOT" 2>/dev/null
  rc=1
fi
exit $rc
