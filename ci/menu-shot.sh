#!/usr/bin/env bash
# Capture the Profile overflow menu on one pinned Android dp size.
# Used by .github/workflows/menu-shot.yml. The channel created on first launch is
# throwaway and remains local to the fresh emulator; no account or login is used.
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
adb shell settings put secure show_ime_with_hard_keyboard 0 || true
for ime in $(adb shell ime list -s 2>/dev/null | tr -d '\r'); do
  case "$ime" in
    com.google.android.inputmethod.latin/*) ;;
    *) adb shell ime disable "$ime" > /dev/null 2>&1 || true ;;
  esac
done
adb shell ime set com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME > /dev/null 2>&1 || true
sleep 2

steps=""
dump() {
  adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1
  adb pull /sdcard/ui.xml "$out/ui.xml" > /dev/null 2>&1
}
focus_now() { adb shell dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus|mFocusedApp' | tr -d '\r'; }
tap_xy() {
  adb shell input tap "$1" "$2" || true
  sleep 3
}
dismiss_dialog() {
  local i spot
  for i in 1 2 3 4; do
    dump
    if python3 ci/ui_find.py "$out/ui.xml" "choose input method" > /dev/null 2>&1; then
      spot=$(python3 ci/ui_find.py "$out/ui.xml" "gboard" 2>/dev/null | head -1)
      if [ -n "$spot" ]; then adb shell input tap $spot || true; else adb shell input keyevent KEYCODE_BACK || true; fi
      sleep 2
      continue
    fi
    if python3 ci/ui_find.py "$out/ui.xml" "isn't responding" > /dev/null 2>&1; then
      spot=$(python3 ci/ui_find.py "$out/ui.xml" "wait" 2>/dev/null | head -1)
      if [ -n "$spot" ]; then adb shell input tap $spot || true; else adb shell input keyevent KEYCODE_BACK || true; fi
      sleep 2
      continue
    fi
    return 0
  done
}
tap_text() {
  local pattern="$1" name="$2" spot
  dismiss_dialog
  dump
  spot=$(python3 ci/ui_find.py "$out/ui.xml" "$pattern" 2>/dev/null | head -1)
  [ -n "$spot" ] || return 1
  say "tap ${name}: ${spot}"
  steps="${steps}${name}@${spot}; "
  tap_xy $spot
}
fill_field() {
  local index="$1" text="$2" spot value try
  for try in 1 2 3; do
    dismiss_dialog
    dump
    spot=$(python3 ci/ui_find.py "$out/ui.xml" --class EditText --index "$index" 2>/dev/null | head -1)
    [ -n "$spot" ] || return 1
    adb shell input tap $spot || true
    sleep 2
    dismiss_dialog
    adb shell input text "$text" || true
    sleep 2
    dump
    value=$(python3 ci/ui_find.py "$out/ui.xml" --class EditText --index "$index" --text 2>/dev/null | head -1)
    [ -n "$value" ] && return 0
  done
  return 1
}
shot() { adb exec-out screencap -p > "$out/$1.png"; }

fail=0
verdict=""
adb logcat -c || true
adb shell monkey -p com.reels.app -c android.intent.category.LAUNCHER 1 > "$out/launch.txt" 2>&1 || true
sleep "${SETTLE:-25}"
dismiss_dialog
if ! focus_now | grep -q com.reels.app; then
  adb shell am start -n com.reels.app/.MainActivity > /dev/null 2>&1 || true
  sleep 15
  dismiss_dialog
fi
if ! focus_now | grep -q com.reels.app; then
  fail=1
  verdict="app not in foreground after launch"
fi

dump
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-launch.txt" 2>/dev/null || true
# The first-run channel form is local to this disposable emulator.
if python3 ci/ui_find.py "$out/ui.xml" "create your channel" > /dev/null 2>&1; then
  steps="${steps}onboarding; "
  if fill_field 0 "UNAT Preview" && fill_field 1 "unatpreview"; then
    dump
    tap_text "save" "save-channel" || adb shell input keyevent KEYCODE_ENTER || true
    sleep 6
    dismiss_dialog
  else
    fail=1
    verdict="could not complete local first-run channel setup"
  fi
fi

# Open Profile, then the three-dot overflow menu.
if ! tap_text "profile" "profile-tab"; then
  steps="${steps}profile-fallback; "
  adb shell input tap $((W * 88 / 100)) $((H * 95 / 100)) || true
  sleep 4
fi
dismiss_dialog
dump
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-profile.txt" 2>/dev/null || true
opened=0
for pattern in "more options" "more" "⋯" "menu"; do
  if tap_text "$pattern" "overflow"; then
    opened=1
    break
  fi
done
sleep 2
dismiss_dialog
dump
cp "$out/ui.xml" "$out/ui-overflow.xml"
python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-overflow.txt" 2>/dev/null || true
shot "menu"

expected=("Theme colour" "Share account" "Invite friends and family" "Settings" "Creator tools")
item_count=$(grep -c . "$out/texts-overflow.txt" || true)
missing=""
for item in "${expected[@]}"; do
  if ! grep -Fqi "$item" "$out/texts-overflow.txt"; then
    missing="${missing}${missing:+; }${item}"
  fi
done
if [ "$opened" -ne 1 ]; then
  fail=1
  verdict="overflow menu did not open"
elif [ -n "$missing" ]; then
  fail=1
  verdict="missing expected item(s): ${missing}; visible text rows: ${item_count}"
elif [ "$item_count" -ne 5 ]; then
  fail=1
  verdict="expected exactly 5 menu text rows, found ${item_count}"
else
  verdict="5 expected menu items present; no additional text rows"
fi
focus=$(focus_now)
adb logcat -d -v threadtime > "$out/logcat.txt" 2>&1 || true
crashes=$(grep -c 'FATAL EXCEPTION' "$out/logcat.txt" || echo 0)
if grep -A3 'FATAL EXCEPTION' "$out/logcat.txt" 2>/dev/null | grep -q 'com.reels.app'; then
  fail=1
  verdict="${verdict}; app fatal exception detected"
fi
if ! printf '%s' "$focus" | grep -q com.reels.app; then
  fail=1
  verdict="${verdict}; app not in foreground at capture"
fi
{
  echo "steps: ${steps:-none}"
  echo "focus: ${focus}"
  echo "visible text rows: ${item_count}"
  echo "missing expected items: ${missing:-none}"
  echo "fatal exceptions: ${crashes}"
  echo "result: $([ "$fail" -eq 0 ] && echo PASS || echo FAIL) ${verdict}"
} > "$out/verdict.txt"
say "row ${LABEL}: $(grep -m1 'result:' "$out/verdict.txt")"
ls -l "$out"/*.png || true
exit "$fail"
