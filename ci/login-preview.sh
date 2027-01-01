#!/usr/bin/env bash
# Login-screen preview shots on one pinned dp size: Profile tab -> Settings ->
# "Login screen preview" -> light shot -> toggle Dark -> dark shot.
# Called by .github/workflows/login-preview.yml as a single line, because the emulator
# action runs each line of its `script:` in its own shell.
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

# Pin the dp size: dp = px / (dpi / 160).
adb shell wm size "${W}x${H}"
adb shell wm density "$D"
adb shell settings put global window_animation_scale 0 || true
adb shell settings put global transition_animation_scale 0 || true
adb shell settings put global animator_duration_scale 0 || true
sleep 5

model=$(adb shell getprop ro.product.model | tr -d '\r')
api=$(adb shell getprop ro.build.version.sdk | tr -d '\r')
wm_size=$(adb shell wm size | tr -d '\r' | tr '\n' ' ')
wm_density=$(adb shell wm density | tr -d '\r' | tr '\n' ' ')
{
  echo "| item | value |"
  echo "| --- | --- |"
  echo "| row | ${LABEL} |"
  echo "| device | ${model}, API ${api} |"
  echo "| screen | ${wm_size} |"
  echo "| density | ${wm_density} |"
} >> "$GITHUB_STEP_SUMMARY"
say "device ${model}, API ${api}, ${wm_size}, ${wm_density}"

if ! adb install -r -g app.apk > "$out/install.txt" 2>&1; then
  say "install FAILED on ${LABEL}"
  cat "$out/install.txt"
  echo "install FAILED" > "$out/verdict.txt"
  exit 1
fi
say "installed: $(grep -o 'Success' "$out/install.txt" | head -1)"

dump() {
  adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1
  adb pull /sdcard/ui.xml "$out/ui.xml" > /dev/null 2>&1
}

# Where the walker got to, for the report.
steps=""

# tap_text PATTERN [STEP NAME]: tap the first node whose text or content-desc contains PATTERN.
tap_text() {
  local pattern="$1" name="${2:-$1}"
  dump
  local spot
  spot=$(python3 ci/ui_find.py "$out/ui.xml" "$pattern" 2>/dev/null | head -1)
  if [ -z "$spot" ]; then
    return 1
  fi
  say "tap ${name}: ${spot}"
  steps="${steps}${name}@${spot}; "
  adb shell input tap $spot || true
  sleep 3
  return 0
}

# scroll_to PATTERN: swipe up until the node is on screen (and leave it on screen, untapped).
scroll_to() {
  local pattern="$1" i
  for i in $(seq 1 8); do
    dump
    if python3 ci/ui_find.py "$out/ui.xml" "$pattern" > /dev/null 2>&1; then
      return 0
    fi
    say "scroll ${i}: '${pattern}' not on screen yet"
    adb shell input swipe $((W / 2)) $((H * 3 / 4)) $((W / 2)) $((H / 2)) 300 || true
    sleep 2
  done
  return 1
}

shot() { adb exec-out screencap -p > "$out/$1.png"; }

fail=0
verdict=""

adb logcat -c || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 > "$out/launch.txt" 2>&1 || true
sleep "$SETTLE"

# 1. Profile tab (rightmost in the bottom bar).
if ! tap_text "profile" "profile-tab"; then
  # Some builds label the tab with the account name instead; try the rightmost bottom slot.
  say "no 'profile' node found, tapping the bottom-right corner"
  steps="${steps}profile-fallback@bottom-right; "
  adb shell input tap $((W * 88 / 100)) $((H * 95 / 100)) || true
  sleep 3
fi
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-profile.txt" 2>/dev/null || true

# 2. Settings row.
if ! tap_text "settings" "settings"; then
  fail=1
  verdict="settings entry not found"
fi
sleep 2
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-settings.txt" 2>/dev/null || true

# 3. "Login screen preview" sits below Levels and badges, so it may need a scroll.
if [ "$fail" -eq 0 ]; then
  if scroll_to "login screen preview"; then
    if ! tap_text "login screen preview" "login-preview"; then
      fail=1
      verdict="login preview row found but not tappable"
    fi
  else
    fail=1
    verdict="'Login screen preview' row not found in Settings"
  fi
fi

sleep 4
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-preview.txt" 2>/dev/null || true
shot "light"
light_sum=$(md5sum "$out/light.png" | cut -d' ' -f1)

# 4. Dark via the top-right toggle.
toggled=0
for pattern in "dark" "light / dark" "light/dark" "light"; do
  if tap_text "$pattern" "toggle-${pattern}"; then
    toggled=1
    break
  fi
done
sleep 4
shot "dark"
dark_sum=$(md5sum "$out/dark.png" | cut -d' ' -f1)
if [ "$toggled" -eq 0 ]; then
  verdict="${verdict:+$verdict; }dark toggle not found"
  fail=1
elif [ "$light_sum" = "$dark_sum" ]; then
  verdict="${verdict:+$verdict; }dark tap did not change the screen"
  fail=1
fi

focus=$(adb shell dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus|mFocusedApp' | tr -d '\r')
adb logcat -d -v threadtime > "$out/logcat.txt" 2>&1 || true
crashes=$(grep -c 'FATAL EXCEPTION' "$out/logcat.txt" || echo 0)

{
  echo "steps: ${steps:-none}"
  echo "focus: ${focus}"
  echo "light md5: ${light_sum}"
  echo "dark md5: ${dark_sum}"
  echo "fatal exceptions: ${crashes}"
  echo "result: $([ "$fail" -eq 0 ] && echo PASS || echo FAIL) ${verdict}"
} > "$out/verdict.txt"
say "row ${LABEL}: $(grep -m1 'result:' "$out/verdict.txt")"

if ! printf '%s' "$focus" | grep -q "$PKG"; then
  say "app is not in front: ${focus}"
fi

ls -l "$out"/*.png || true
exit $fail
