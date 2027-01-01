#!/usr/bin/env bash
# One device of the emulator matrix: pin the screen to an exact dp size, install the release
# APK, launch it, save screenshots and logcat. Exits non-zero when the app did not come to the
# front or crashed.
# Called by .github/workflows/emulator-matrix.yml as a single line, because the emulator action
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

# Pin the screen to the dp size this row claims: dp = px / (dpi / 160).
adb shell wm size "${W}x${H}"
adb shell wm density "$D"
adb shell settings put global window_animation_scale 0 || true
adb shell settings put global transition_animation_scale 0 || true
adb shell settings put global animator_duration_scale 0 || true
sleep 5

wm_size=$(adb shell wm size | tr -d '\r' | tr '\n' ' ')
wm_density=$(adb shell wm density | tr -d '\r' | tr '\n' ' ')
api=$(adb shell getprop ro.build.version.sdk | tr -d '\r')
model=$(adb shell getprop ro.product.model | tr -d '\r')
say "device $model, API $api, $wm_size, $wm_density"
{
  echo "| device | $model, API $api |"
  echo "| AVD profile | ${PROFILE_USED:-unknown} |"
  echo "| screen (wm) | $wm_size |"
  echo "| density (wm) | $wm_density |"
} >> "$GITHUB_STEP_SUMMARY"

if ! adb install -r -g app.apk > "$out/install.txt" 2>&1; then
  say "install failed on ${LABEL}"
  cat "$out/install.txt"
  echo "| install | FAILED |" >> "$GITHUB_STEP_SUMMARY"
  exit 1
fi
say "installed: $(grep -o 'Success' "$out/install.txt" | head -1)"
adb shell pm list packages > "$out/packages.txt" 2>&1 || true
if ! grep -qx "package:${PKG}" "$out/packages.txt"; then
  say "package ${PKG} not found after install"
  echo "| package | MISSING |" >> "$GITHUB_STEP_SUMMARY"
  exit 1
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
  grep -iE "reels|AndroidRuntime|ActivityManager|Force finishing" "$out/logcat.txt" | tail -40 || true
  echo "::endgroup::"
fi
# What the phone's own home screen shows for the app (launcher icon), after the app checks.
adb shell input keyevent KEYCODE_HOME || true
sleep 4
shot "05-home"

echo "$verdict" > "$out/verdict.txt"
exit $fail
