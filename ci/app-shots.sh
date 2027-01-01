#!/usr/bin/env bash
# One app on one 360dp phone: install the APK, launch it, save screenshots and logcat.
# Called by .github/workflows/app-shots.yml as a single line, because the emulator action
# runs each line of its `script:` in its own shell.
set -uo pipefail

out="results/${LABEL:?LABEL is not set}"
mkdir -p "$out"
say() { echo "::notice::$*"; }

adb wait-for-device
for i in $(seq 1 180); do
  [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
  sleep 5
done
adb shell input keyevent KEYCODE_WAKEUP || true
adb shell wm dismiss-keyguard || true

# 360dp: 1080 px wide at 480 dpi -> 360 dp.
adb shell wm size "${W}x${H}"
adb shell wm density "$D"
adb shell settings put global window_animation_scale 0 || true
adb shell settings put global transition_animation_scale 0 || true
adb shell settings put global animator_duration_scale 0 || true
sleep 5

wm_size=$(adb shell wm size | tr -d '\r' | tr '\n' ' ')
wm_density=$(adb shell wm density | tr -d '\r' | tr '\n' ' ')
model=$(adb shell getprop ro.product.model | tr -d '\r')
api=$(adb shell getprop ro.build.version.sdk | tr -d '\r')
say "device $model, API $api, $wm_size, $wm_density"
{
  echo "| item | value |"
  echo "| --- | --- |"
  echo "| app | ${APP_NAME:-$PKG} (\`$PKG\`) |"
  echo "| device | $model, API $api |"
  echo "| screen | $wm_size |"
  echo "| density | $wm_density |"
} >> "$GITHUB_STEP_SUMMARY"

if ! adb install -r -g app.apk > "$out/install.txt" 2>&1; then
  say "install FAILED on ${LABEL}"
  cat "$out/install.txt"
  echo "| install | FAILED |" >> "$GITHUB_STEP_SUMMARY"
  exit 1
fi
say "installed: $(grep -o 'Success' "$out/install.txt" | head -1)"
if ! adb shell pm list packages | tr -d '\r' | grep -qx "package:${PKG}"; then
  say "package ${PKG} not on the device after install"
  echo "| package | MISSING |" >> "$GITHUB_STEP_SUMMARY"
  exit 1
fi

# Optional: put some photos on the phone so a gallery app has something to show.
if [ "${SEED_PHOTOS:-0}" = "1" ]; then
  mkdir -p /tmp/seed
  i=1
  for spec in "#0ea5e9-#7c3aed" "#f97316-#db2777" "#22c55e-#0ea5e9" "#f59e0b-#ef4444" "#6366f1-#22d3ee" "#ec4899-#f59e0b" "#14b8a6-#6366f1" "#ef4444-#7c3aed" "#84cc16-#0ea5e9"; do
    convert -size 1080x1920 "gradient:${spec}" -gravity center -pointsize 90 -fill white -annotate 0 "Sample $i" "/tmp/seed/photo$i.jpg" 2>/dev/null || true
    i=$((i + 1))
  done
  ls -l /tmp/seed || true
  adb push /tmp/seed/. /sdcard/Pictures/ > "$out/push.txt" 2>&1 || true
  # API 29+ ignores the MEDIA_SCANNER_SCAN_FILE broadcast, so ask MediaProvider to scan the volume.
  adb shell content call --uri content://media --method scan_volume --arg external_primary > "$out/scan.txt" 2>&1 || true
  for f in $(seq 1 9); do
    adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file:///sdcard/Pictures/photo$f.jpg" >/dev/null 2>&1 || true
  done
  sleep 8
  {
    echo "seed files made: $(ls /tmp/seed 2>/dev/null | wc -l)"
    echo "files on device: $(adb shell ls /sdcard/Pictures 2>/dev/null | tr -d '\r' | wc -l)"
    echo "mediastore rows: $(adb shell content query --uri content://media/external/images/media --projection _id 2>/dev/null | tr -d '\r' | wc -l)"
    echo "--- push ---"; cat "$out/push.txt" 2>/dev/null || true
    echo "--- scan ---"; cat "$out/scan.txt" 2>/dev/null || true
  } > "$out/seed.txt" 2>&1
  say "seeded: $(grep -m1 'files on device' "$out/seed.txt") / $(grep -m1 'mediastore rows' "$out/seed.txt")"
fi

adb logcat -c || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 > "$out/launch.txt" 2>&1 || true
sleep "$SETTLE"

shot() { adb exec-out screencap -p > "$out/$1.png"; }
shot "01-launch"
cx=$((W / 2)); y1=$((H * 3 / 4)); y2=$((H / 4)); n=2
for i in 1 2 3; do
  adb shell input swipe "$cx" "$y1" "$cx" "$y2" 250 || true
  sleep 4
  shot "0${n}-swipe${i}"
  n=$((n + 1))
done
ls -l "$out"/*.png || true

focus=$(adb shell dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus|mFocusedApp' | tr -d '\r')
adb shell dumpsys activity activities 2>/dev/null | grep -m2 -E 'topResumedActivity|mResumedActivity' | tr -d '\r' > "$out/activity.txt" || true
adb logcat -d -v threadtime > "$out/logcat.txt" 2>&1 || true
crashes=$(grep -c 'FATAL EXCEPTION' "$out/logcat.txt" || echo 0)
shots=$(ls "$out"/*.png 2>/dev/null | wc -l)
say "focus: $focus | fatal exceptions: $crashes | screenshots: $shots"
cat "$out/launch.txt" 2>/dev/null || true
cat "$out/activity.txt" 2>/dev/null || true

fail=0
if printf '%s' "$focus" | grep -q "$PKG"; then
  verdict="app in front"
else
  verdict="app NOT in front"
  fail=1
fi
if grep -A3 'FATAL EXCEPTION' "$out/logcat.txt" 2>/dev/null | grep -q "$PKG"; then
  verdict="$verdict, crashed"
  fail=1
fi
{
  echo "| launch | $verdict |"
  echo "| focus | \`$focus\` |"
  echo "| screenshots | $shots |"
  echo "| fatal exceptions | $crashes |"
  echo "| result | $([ $fail -eq 0 ] && echo PASS || echo FAIL) |"
  echo ""
} >> "$GITHUB_STEP_SUMMARY"

if [ "$fail" -ne 0 ]; then
  echo "::group::why it failed on ${LABEL}"
  echo "launch output:"; cat "$out/launch.txt" 2>/dev/null || true
  echo "app lines from logcat:"
  grep -iE "AndroidRuntime|ActivityManager|Force finishing|FATAL" "$out/logcat.txt" | tail -40 || true
  echo "::endgroup::"
fi
echo "$verdict" > "$out/verdict.txt"
exit $fail
