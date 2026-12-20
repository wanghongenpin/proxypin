#!/usr/bin/env bash
# Install the release APK on a running emulator, launch it and check it stays alive.
set -uo pipefail
APK="$1"
PKG=com.network.proxy
OUT=emulator-smoke
mkdir -p "$OUT"
status=0

echo "== adb devices"; adb devices
echo "== API level: $(adb shell getprop ro.build.version.sdk | tr -d '\r')"

echo "== install"
if ! adb install -r "$APK" 2>&1 | tee "$OUT/install.log" | grep -q "Success"; then
  echo "INSTALL FAILED"; status=1
fi

echo "== installed package check"
adb shell pm list packages "$PKG" | tee "$OUT/pm_list.txt"
grep -q "package:$PKG" "$OUT/pm_list.txt" || { echo "package not installed"; status=1; }

echo "== launch"
adb logcat -c
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >"$OUT/launch.log" 2>&1
sleep 20

PID=$(adb shell pidof "$PKG" | tr -d '\r')
echo "pid after 20s: '${PID}'"
[ -n "$PID" ] || { echo "app process not running after launch"; status=1; }

adb exec-out screencap -p > "$OUT/screen.png" || true
adb logcat -d > "$OUT/logcat.txt" || true
if grep -E "FATAL EXCEPTION|Process: ${PKG}.*(died|crash)" "$OUT/logcat.txt" >"$OUT/fatal.txt"; then
  echo "FATAL entries found:"; head -20 "$OUT/fatal.txt"; status=1
fi
echo "smoke status: $status"
exit $status
