#!/usr/bin/env bash
# Login-screen preview shots on one pinned dp size.
# A fresh install opens on "Create your channel" (stored on the phone only), so the walker fills a
# throwaway channel name first, then: Profile tab -> Settings -> "Login screen preview" ->
# light shot -> Dark toggle -> dark shot. No account, no login, nothing leaves the emulator.
# Called by .github/workflows/login-preview.yml as a single line, because the emulator action runs
# each line of its `script:` in its own shell.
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
# A hardware-keyboard emulator pops the "Choose input method" dialog as soon as we type; keep it away.
adb shell settings put secure show_ime_with_hard_keyboard 0 || true
for ime in $(adb shell ime list -s 2>/dev/null | tr -d '\r'); do
  case "$ime" in
    com.google.android.inputmethod.latin/*) ;;
    *) say "disabling extra IME ${ime}"; adb shell ime disable "$ime" > /dev/null 2>&1 || true ;;
  esac
done
adb shell ime set com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME > /dev/null 2>&1 || true
sleep 2

dump() {
  adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1
  adb pull /sdcard/ui.xml "$out/ui.xml" > /dev/null 2>&1
}

focus_now() { adb shell dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus|mFocusedApp' | tr -d '\r'; }

steps=""

tap_xy() {
  adb shell input tap "$1" "$2" || true
  sleep 3
}

# tap_text PATTERN [STEP NAME]
tap_text() {
  local pattern="$1" name="${2:-$1}" spot
  dismiss_dialog
  dump
  spot=$(python3 ci/ui_find.py "$out/ui.xml" "$pattern" 2>/dev/null | head -1)
  [ -z "$spot" ] && return 1
  say "tap ${name}: ${spot}"
  steps="${steps}${name}@${spot}; "
  tap_xy $spot
  return 0
}

# wait_front SECONDS: wait until the app owns the focused window.
wait_front() {
  local limit="${1:-90}" i
  for i in $(seq 1 "$limit"); do
    if focus_now | grep -q "$PKG"; then
      return 0
    fi
    sleep 2
  done
  return 1
}

# dismiss_anr: "app isn't responding" dialogs block the walk on slow rows; tap Wait.
dismiss_anr() {
  local i
  for i in 1 2 3; do
    dump
    if python3 ci/ui_find.py "$out/ui.xml" "isn't responding" > /dev/null 2>&1; then
      say "ANR dialog on screen, tapping Wait"
      steps="${steps}anr-wait; "
      tap_text "wait" "anr-wait" || adb shell input keyevent KEYCODE_BACK || true
      sleep 2
    else
      return 0
    fi
  done
}

# dismiss_dialog: the IME picker or an ANR dialog steals the walk; clear it and carry on.
# Uses only dump + coordinates so tap_text can call it without recursing.
dismiss_dialog() {
  local i spot
  for i in 1 2 3 4; do
    dump
    if python3 ci/ui_find.py "$out/ui.xml" "choose input method" > /dev/null 2>&1; then
      say "IME picker on screen, picking Gboard"
      steps="${steps}ime-picker; "
      spot=$(python3 ci/ui_find.py "$out/ui.xml" "gboard" 2>/dev/null | head -1)
      if [ -n "$spot" ]; then adb shell input tap $spot || true; else adb shell input keyevent KEYCODE_BACK || true; fi
      sleep 2
      continue
    fi
    if python3 ci/ui_find.py "$out/ui.xml" "isn't responding" > /dev/null 2>&1; then
      say "ANR dialog on screen, tapping Wait"
      steps="${steps}anr-wait; "
      spot=$(python3 ci/ui_find.py "$out/ui.xml" "wait" 2>/dev/null | head -1)
      if [ -n "$spot" ]; then adb shell input tap $spot || true; else adb shell input keyevent KEYCODE_BACK || true; fi
      sleep 2
      continue
    fi
    return 0
  done
}

# scroll_to PATTERN: swipe up until the node is on screen.
scroll_to() {
  local pattern="$1" i
  for i in $(seq 1 16); do
    dump
    python3 ci/ui_find.py "$out/ui.xml" --list >> "$out/scroll-log.txt" 2>/dev/null || true
    echo "--- swipe ${i}" >> "$out/scroll-log.txt"
    if python3 ci/ui_find.py "$out/ui.xml" "$pattern" > /dev/null 2>&1; then
      return 0
    fi
    say "scroll ${i}: '${pattern}' not on screen yet"
    adb shell input swipe $((W / 2)) $((H * 8 / 10)) $((W / 2)) $((H * 25 / 100)) 400 || true
    sleep 2
  done
  return 1
}

# fill_field INDEX TEXT: type into the INDEX-th EditText on screen.
fill_field() {
  local index="$1" text="$2" spot value try
  for try in 1 2 3; do
    dismiss_dialog
    dump
    spot=$(python3 ci/ui_find.py "$out/ui.xml" --class EditText --index "$index" 2>/dev/null | head -1)
    [ -z "$spot" ] && return 1
    adb shell input tap $spot || true
    sleep 2
    dismiss_dialog
    adb shell input text "$text" || true
    sleep 2
    dump
    value=$(python3 ci/ui_find.py "$out/ui.xml" --class EditText --index "$index" --text 2>/dev/null | head -1)
    if [ -n "$value" ]; then
      say "field ${index} = ${value}"
      return 0
    fi
    say "field ${index} still empty, retry ${try}"
  done
  return 1
}

shot() { adb exec-out screencap -p > "$out/$1.png"; }

fail=0
verdict=""

adb logcat -c || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 > "$out/launch.txt" 2>&1 || true
sleep "$SETTLE"
dismiss_anr
if ! wait_front 60; then
  say "app not in front after launch, relaunching once"
  adb shell am start -n "$PKG/.MainActivity" > /dev/null 2>&1 || true
  sleep 15
  dismiss_anr
  wait_front 60 || true
fi
dump
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-launch.txt" 2>/dev/null || true

# First run: "Create your channel". Fill a throwaway channel so the profile and settings exist.
dismiss_dialog
if python3 ci/ui_find.py "$out/ui.xml" "create your channel" > /dev/null 2>&1; then
  say "onboarding: creating a throwaway channel"
  steps="${steps}onboarding; "
  fill_field 0 "UNAT Preview" && fill_field 1 "unatpreview" || say "could not fill the channel form"
  dump
  tap_text "save" "save-channel" || { adb shell input keyevent KEYCODE_ENTER || true; }
  sleep 6
  dismiss_dialog
  dump
  python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-after-save.txt" 2>/dev/null || true
  if grep -qi "create your channel" "$out/texts-after-save.txt"; then
    say "channel form still open, filling again"
    steps="${steps}onboarding-retry; "
    fill_field 0 "UNAT Preview" || true
    fill_field 1 "unatpreview" || true
    dump
    tap_text "save" "save-channel-2" || true
    sleep 6
    dismiss_dialog
  fi
  wait_front 60 || true
fi

# 1. Profile tab (rightmost in the bottom bar).
dismiss_dialog
if ! tap_text "profile" "profile-tab"; then
  say "no 'profile' node found, tapping the bottom-right slot"
  steps="${steps}profile-fallback@bottom-right; "
  adb shell input tap $((W * 88 / 100)) $((H * 95 / 100)) || true
  sleep 4
fi
dismiss_dialog
dump
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-profile.txt" 2>/dev/null || true
if grep -qi "create your channel" "$out/texts-profile.txt"; then
  say "profile tab still asks for a channel, creating it again"
  steps="${steps}channel-retry; "
  fill_field 0 "UNAT Preview" || true
  fill_field 1 "unatpreview" || true
  dump
  tap_text "save" "save-channel-3" || true
  sleep 6
  dismiss_dialog
  adb shell input tap $((W * 88 / 100)) $((H * 95 / 100)) || true
  sleep 4
  dismiss_dialog
  dump
  python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-profile.txt" 2>/dev/null || true
fi
if ! grep -qiE "profile|followers|posts" "$out/texts-profile.txt"; then
  say "profile page not visible yet, tapping the bottom-right slot again"
  steps="${steps}profile-retry; "
  adb shell input tap $((W * 88 / 100)) $((H * 95 / 100)) || true
  sleep 4
  dismiss_dialog
  dump
  python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-profile.txt" 2>/dev/null || true
fi

# 2. The overflow (three dots) menu on the profile page: dump it, then go to Settings from there.
dismiss_dialog
opened=0
for pattern in "more options" "more" "⋯" "menu"; do
  if tap_text "$pattern" "overflow"; then
    opened=1
    break
  fi
done
sleep 2
dump
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-overflow.txt" 2>/dev/null || true

if [ "$opened" -eq 0 ]; then
  fail=1
  verdict="overflow menu not found on the profile page"
elif python3 ci/ui_find.py "$out/ui.xml" "login screen preview" > /dev/null 2>&1; then
  # The entry can live in the overflow menu itself.
  in_settings=0
  tap_text "login screen preview" "login-preview" || { fail=1; verdict="login preview row not tappable"; }
else
  in_settings=1
  if ! tap_text "settings" "settings"; then
    fail=1
    verdict="settings entry not found"
  fi
fi
sleep 2
dump
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-settings.txt" 2>/dev/null || true

# 3. "Login screen preview" sits below Levels and badges, so it may need a scroll.
if [ "$fail" -eq 0 ] && [ "${in_settings:-0}" = "1" ]; then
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

sleep 5
dismiss_dialog
dump
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-preview.txt" 2>/dev/null || true
shot "light"
light_sum=$(md5sum "$out/light.png" | cut -d' ' -f1)

# 4. Dark via the top-right toggle.
toggled=0
for pattern in "dark" "light / dark" "light/dark" "theme" "light"; do
  if tap_text "$pattern" "toggle-${pattern}"; then
    toggled=1
    break
  fi
done
sleep 5
shot "dark"
dark_sum=$(md5sum "$out/dark.png" | cut -d' ' -f1)
if [ "$toggled" -eq 0 ]; then
  verdict="${verdict:+$verdict; }dark toggle not found"
  fail=1
elif [ "$light_sum" = "$dark_sum" ]; then
  verdict="${verdict:+$verdict; }dark tap did not change the screen"
  fail=1
fi

focus=$(focus_now)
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
