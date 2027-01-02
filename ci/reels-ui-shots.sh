#!/usr/bin/env bash
# Capture UNAT Reels UI screenshots and verdicts on one pinned Android dp size.
# No app source is changed. Any channel values entered here are throwaway on the emulator.
set -uo pipefail

out="results/${LABEL:?LABEL is not set}"
mkdir -p "$out"
: > "$out/verdict.txt"
say() { echo "::notice::$*"; }
record() { printf '%s\n' "$*" >> "$out/verdict.txt"; }

adb wait-for-device
for i in $(seq 1 180); do
  [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
  sleep 5
done
adb shell input keyevent KEYCODE_WAKEUP || true
adb shell wm dismiss-keyguard || true
adb shell wm size "${W}x${H}"
adb shell wm density "$D"
adb shell settings put secure immersive_mode_confirmations confirmed || true
adb shell settings put global window_animation_scale 0 || true
adb shell settings put global transition_animation_scale 0 || true
adb shell settings put global animator_duration_scale 0 || true
sleep 3

model=$(adb shell getprop ro.product.model | tr -d '\r')
api=$(adb shell getprop ro.build.version.sdk | tr -d '\r')
wm_size=$(adb shell wm size | tr -d '\r' | tr '\n' ' ')
wm_density=$(adb shell wm density | tr -d '\r' | tr '\n' ' ')
{
  echo "| item | value |"
  echo "| --- | --- |"
  echo "| build | ${VERSION_NAME:-unknown} (${VERSION_CODE:-unknown}) |"
  echo "| row | ${LABEL} |"
  echo "| device | ${model}, API ${api} |"
  echo "| screen | ${wm_size} |"
  echo "| density | ${wm_density} |"
} >> "$GITHUB_STEP_SUMMARY"
say "device ${model}, API ${api}, ${wm_size}, ${wm_density}"

if ! adb install -r -g app.apk > "$out/install.txt" 2>&1; then
  cat "$out/install.txt"
  record "INSTALL: FAIL"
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
script_fail=0
dump() {
  adb shell uiautomator dump /sdcard/ui.xml > "$out/ui-dump-status.txt" 2>&1 || true
  adb pull /sdcard/ui.xml "$out/ui.xml" > /dev/null 2>&1 || true
}
labels_to() {
  dump
  python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-$1.txt" 2>/dev/null || true
}
has_text() {
  python3 ci/ui_find.py "$out/ui.xml" "$1" > /dev/null 2>&1
}
focus_now() { adb shell dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus|mFocusedApp' | tr -d '\r'; }
shot() { adb exec-out screencap -p > "$out/$1.png"; }
tap_xy() {
  adb shell input tap "$1" "$2" || true
  sleep 2
}
dismiss_dialog() {
  local i spot
  for i in 1 2 3 4; do
    dump
    if has_text "choose input method"; then
      spot=$(python3 ci/ui_find.py "$out/ui.xml" "gboard" 2>/dev/null | head -1)
      if [ -n "$spot" ]; then adb shell input tap $spot || true; else adb shell input keyevent KEYCODE_BACK || true; fi
      sleep 2
      continue
    fi
    if has_text "isn't responding"; then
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
  return 0
}
read_visible_toggle() {
  python3 - "$out/ui.xml" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET
bounds_re = re.compile(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]")
try:
    root = ET.parse(sys.argv[1]).getroot()
except (OSError, ET.ParseError):
    raise SystemExit(1)
candidates = []
for node in root.iter("node"):
    cls = node.attrib.get("class", "")
    low = cls.lower()
    checkable = node.attrib.get("checkable", "").lower() == "true"
    switch_class = "switch" in low or "compoundbutton" in low
    if not (checkable or switch_class) or node.attrib.get("enabled", "true").lower() == "false":
        continue
    match = bounds_re.search(node.attrib.get("bounds", ""))
    if not match:
        continue
    x1, y1, x2, y2 = map(int, match.groups())
    if x2 <= x1 or y2 <= y1:
        continue
    state = node.attrib.get("checked", "unknown").lower()
    if state not in ("true", "false"):
        state = "unknown"
    rank = (0 if switch_class else 1, 0 if state != "unknown" else 1, (y1+y2)//2, (x1+x2)//2)
    text = (node.attrib.get("text") or node.attrib.get("content-desc") or "").replace("\t", " ")
    cls = cls.replace("\t", " ")
    candidates.append((rank, x1, y1, x2, y2, state, text, cls))
if candidates:
    _, x1, y1, x2, y2, state, text, cls = min(candidates, key=lambda row: row[0])
    print("%d\t%d\t%s\t%s\t%s\t%d\t%d\t%d\t%d" % ((x1+x2)//2, (y1+y2)//2, state, text, cls, x1, y1, x2, y2))
PY
}
find_visible_toggle() {
  local i found
  for i in $(seq 1 20); do
    dump
    found=$(read_visible_toggle 2>/dev/null || true)
    if [ -n "$found" ]; then
      printf '%s\n' "$found"
      return 0
    fi
    adb shell input swipe $((W / 2)) $((H * 8 / 10)) $((W / 2)) $((H * 25 / 100)) 350 || true
    sleep 1
  done
  return 1
}
capture_settings_toggle() {
  local theme="${1:-default}" toggle tx ty state label cls x1 y1 x2 y2 press_pid
  local off_image="settings-toggle-off-${theme}" on_image="settings-toggle-on-${theme}" pressed_image="settings-toggle-pressed-${theme}"
  local off_x="" on_x="" delta="" off_text=0 on_text=0
  # The toggle lives below the first Settings view. Scroll explicitly through ADMIN to its row.
  scroll_to "ADMIN" || true
  if ! scroll_to "Ads in the feed"; then
    record "SETTINGS TOGGLE (${LABEL}, ${theme}): FAIL, ADMIN / Ads in the feed row not found while scrolling Settings"
    shot "settings-toggle-missing-${theme}"
    script_fail=1
    return 1
  fi
  if ! toggle=$(find_visible_toggle); then
    record "SETTINGS TOGGLE (${LABEL}, ${theme}): FAIL, no accessible checkable toggle found at Ads in the feed"
    shot "settings-toggle-missing-${theme}"
    script_fail=1
    return 1
  fi
  IFS=$'\t' read -r tx ty state label cls x1 y1 x2 y2 <<< "$toggle"
  if [ "$state" = "unknown" ]; then
    record "SETTINGS TOGGLE: FAIL, accessible control has no readable checked state (label=${label:-none}, class=${cls:-unknown})"
    shot "settings-toggle-unverified-${theme}"
    script_fail=1
    return 1
  fi
  if [ "$state" = "true" ]; then
    tap_xy "$tx" "$ty"
    dump
    toggle=$(read_visible_toggle 2>/dev/null || true)
    if [ -n "$toggle" ]; then
      IFS=$'\t' read -r tx ty state label cls x1 y1 x2 y2 <<< "$toggle"
    else
      state="unknown"
    fi
  fi
  if [ "$state" != "false" ]; then
    record "SETTINGS TOGGLE OFF (${LABEL}, ${theme}): FAIL, could not establish OFF state (label=${label:-none}, state=${state:-missing})"
    shot "settings-toggle-unverified-${theme}"
    script_fail=1
    return 1
  fi
  labels_to "settings-toggle-off-${theme}"
  off_text=0
  grep -Eiq '(^|[^[:alpha:]])off([^[:alpha:]]|$)' "$out/texts-settings-toggle-off-${theme}.txt" && off_text=1
  shot "$off_image"
  off_x=$(python3 ci/png_knob_left.py "$out/${off_image}.png" "$x1" "$y1" "$x2" "$y2" 2> "$out/${off_image}-measure-error.txt" || true)
  if [[ "$off_x" =~ ^[0-9]+$ && "$off_text" -eq 1 ]]; then
    record "SETTINGS TOGGLE OFF (${LABEL}, ${theme}): PASS, Off text visible; knob left-edge x=${off_x}px"
  else
    record "SETTINGS TOGGLE OFF (${LABEL}, ${theme}): FAIL, Off text visible=${off_text}; knob left edge=${off_x:-unavailable}"
    script_fail=1
  fi
  adb shell input tap "$tx" "$ty" || true
  sleep 2
  dump
  toggle=$(read_visible_toggle 2>/dev/null || true)
  if [ -n "$toggle" ]; then
    IFS=$'\t' read -r tx ty state label cls x1 y1 x2 y2 <<< "$toggle"
  else
    state="unknown"
  fi
  if [ "$state" != "true" ]; then
    record "SETTINGS TOGGLE ON (${LABEL}, ${theme}): FAIL, checked state did not become true (label=${label:-none}, state=${state:-missing})"
    shot "settings-toggle-on-failed-${theme}"
    script_fail=1
    return 1
  fi
  labels_to "settings-toggle-on-${theme}"
  on_text=0
  grep -Eiq '(^|[^[:alpha:]])on([^[:alpha:]]|$)' "$out/texts-settings-toggle-on-${theme}.txt" && on_text=1
  shot "$on_image"
  on_x=$(python3 ci/png_knob_left.py "$out/${on_image}.png" "$x1" "$y1" "$x2" "$y2" 2> "$out/${on_image}-measure-error.txt" || true)
  if [[ "$on_x" =~ ^[0-9]+$ && "$on_text" -eq 1 ]]; then
    record "SETTINGS TOGGLE ON (${LABEL}, ${theme}): PASS, On text visible; knob left-edge x=${on_x}px"
  else
    record "SETTINGS TOGGLE ON (${LABEL}, ${theme}): FAIL, On text visible=${on_text}; knob left edge=${on_x:-unavailable}"
    script_fail=1
  fi
  if [[ "$off_x" =~ ^[0-9]+$ && "$on_x" =~ ^[0-9]+$ ]]; then
    delta=$((on_x - off_x))
    [ "$delta" -lt 0 ] && delta=$((-delta))
    if [ "$delta" -ge 24 ]; then
      record "SETTINGS TOGGLE KNOB MOVEMENT (${LABEL}, ${theme}): PASS, OFF x=${off_x}px; ON x=${on_x}px; difference=${delta}px (required >=24px)"
    else
      record "SETTINGS TOGGLE KNOB MOVEMENT (${LABEL}, ${theme}): FAIL, OFF x=${off_x}px; ON x=${on_x}px; difference=${delta}px (required >=24px)"
      script_fail=1
    fi
  else
    record "SETTINGS TOGGLE KNOB MOVEMENT (${LABEL}, ${theme}): FAIL, OFF/ON pixel positions unavailable"
    script_fail=1
  fi
  adb shell input swipe "$tx" "$ty" "$tx" "$ty" 900 > "$out/toggle-press-${theme}.txt" 2>&1 &
  press_pid=$!
  sleep 0.20
  shot "$pressed_image"
  wait "$press_pid" || true
  record "SETTINGS TOGGLE PRESS (${LABEL}, ${theme}): captured during held pointer; visually verify knob squash"
  return 0
}
capture_settings_cache_size() {
  local theme="${1:-default}" text_file="texts-settings-cache-size-${1:-default}.txt"
  local row
  adb shell input swipe $((W / 2)) $((H * 25 / 100)) $((W / 2)) $((H * 80 / 100)) 350 || true
  sleep 1
  if ! scroll_to "Storage used by downloaded reels"; then
    if ! scroll_to "cache"; then scroll_to "storage" || true; fi
  fi
  dump
  labels_to "settings-cache-size-${theme}"
  shot "settings-cache-size-${theme}"
  row=$(grep -Ei 'storage|cache' "$out/$text_file" 2>/dev/null | head -1 || true)
  if [ -n "$row" ] && printf '%s\n' "$row" | grep -Eqi '[0-9]+([.][0-9]+)?[[:space:]]*(MB|GB).*/[[:space:]]*(Auto|[0-9]+([.][0-9]+)?[[:space:]]*(MB|GB))' && ! printf '%s\n' "$row" | grep -Eqi '/[[:space:]]*0([.]0)?[[:space:]]*MB'; then
    record "SETTINGS CACHE SIZE (${LABEL}, ${theme}): PASS, used amount appears before cap: ${row}"
    record "SETTINGS STORAGE (${LABEL}, ${theme}): PASS, bottom storage line visible: ${row}"
  else
    record "SETTINGS CACHE SIZE (${LABEL}, ${theme}): FAIL, expected visible used / cap row; captured text: ${row:-none}"
    record "SETTINGS STORAGE (${LABEL}, ${theme}): FAIL, bottom storage line missing or malformed; captured text: ${row:-none}"
    script_fail=1
  fi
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
scroll_to() {
  local pattern="$1" i
  for i in $(seq 1 14); do
    dump
    if has_text "$pattern"; then return 0; fi
    adb shell input swipe $((W / 2)) $((H * 8 / 10)) $((W / 2)) $((H * 25 / 100)) 350 || true
    sleep 1
  done
  return 1
}
wait_front() {
  local i
  for i in $(seq 1 30); do
    focus_now | grep -q com.reels.app && return 0
    sleep 1
  done
  return 1
}
wait_visible_text() {
  local pattern="$1" limit="${2:-12}" i
  for i in $(seq 1 "$limit"); do
    dump
    if has_text "$pattern"; then return 0; fi
    sleep 1
  done
  return 1
}
open_profile() {
  if ! wait_front; then
    adb shell monkey -p com.reels.app -c android.intent.category.LAUNCHER 1 > /dev/null 2>&1 || true
    sleep 5
  fi
  # The profile tab is the rightmost app tab. The emulator has no user account.
  tap_xy $((W * 88 / 100)) $((H * 95 / 100))
  steps="${steps}profile-tab; "
}
open_home() {
  tap_xy $((W * 12 / 100)) $((H * 95 / 100))
  steps="${steps}home-tab; "
}
open_reels() {
  tap_xy $((W * 50 / 100)) $((H * 95 / 100))
  steps="${steps}reels-tab; "
}
open_overflow() {
  local pattern
  for pattern in "more options" "⋯" "more" "menu"; do
    if tap_text "$pattern" "overflow"; then return 0; fi
  done
  # Fallback to the standard top-right profile overflow position.
  tap_xy $((W * 94 / 100)) $((68 * D / 160))
  dump
  has_text "Theme colour"
}
apply_theme() {
  local mode="$1"
  open_profile
  if ! open_overflow; then return 1; fi
  if ! tap_text "Theme colour" "theme-colour"; then return 1; fi
  sleep 2
  dump
  python3 ci/ui_find.py "$out/ui.xml" --list > "$out/texts-theme-picker.txt" 2>/dev/null || true
  if ! grep -Fqi "$mode" "$out/texts-theme-picker.txt"; then return 1; fi
  if ! tap_text "$mode" "theme-${mode}"; then return 1; fi
  adb shell input keyevent KEYCODE_BACK || true
  sleep 2
  open_profile
  return 0
}

# Record the splash while launching, then choose a video frame containing the wordmark.
# If OCR misses the stylized text, retain a timed candidate for visual review.
temp_frames="$RUNNER_TEMP/unat-splash-${LABEL}"
mkdir -p "$temp_frames"
adb shell rm -f /sdcard/unat-launch.mp4 || true
adb shell screenrecord --time-limit 8 /sdcard/unat-launch.mp4 > "$out/screenrecord.txt" 2>&1 &
rec_pid=$!
sleep 1
adb shell monkey -p com.reels.app -c android.intent.category.LAUNCHER 1 > "$out/launch.txt" 2>&1 || true
sleep 8
wait "$rec_pid" 2>/dev/null || true
adb pull /sdcard/unat-launch.mp4 "$RUNNER_TEMP/unat-launch-${LABEL}.mp4" > "$out/record-pull.txt" 2>&1 || true
video="$RUNNER_TEMP/unat-launch-${LABEL}.mp4"
selected=""
if [ -s "$video" ] && command -v ffmpeg >/dev/null 2>&1; then
  ffmpeg -y -loglevel error -i "$video" -vf fps=10 "$temp_frames/frame-%03d.png" > "$out/frame-extract.txt" 2>&1 || true
  if command -v tesseract >/dev/null 2>&1; then
    for frame in "$temp_frames"/frame-*.png; do
      [ -f "$frame" ] || continue
      ocr=$(tesseract "$frame" stdout --psm 11 2>/dev/null | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')
      if [[ "$ocr" == *UNAT* && "$ocr" == *REELS* ]]; then
        selected="$frame"
        break
      fi
    done
  fi
  if [ -z "$selected" ] && [ -f "$temp_frames/frame-020.png" ]; then selected="$temp_frames/frame-020.png"; fi
  if [ -z "$selected" ]; then selected=$(find "$temp_frames" -maxdepth 1 -name 'frame-*.png' | sort | head -1); fi
fi
if [ -n "$selected" ] && [ -f "$selected" ]; then
  cp "$selected" "$out/splash.png"
  if command -v tesseract >/dev/null 2>&1; then
    tesseract "$selected" stdout --psm 11 > "$out/splash-ocr.txt" 2>&1 || true
  fi
  record "SPLASH: captured video frame $(basename "$selected"); verify gradient and wordmark visually"
else
  wait_front || true
  shot "splash"
  record "SPLASH: fallback screencap captured; verify it is the brief splash visually"
fi

# First-run prompts are local to this empty emulator. Choose the viewer path and a throwaway channel.
for i in 1 2 3 4; do
  dump
  if has_text "choose your path"; then
    if ! tap_text "Become a Reel Scroller" "choose-reel-scroller"; then tap_text "Reel Scroller" "choose-reel-scroller" || true; fi
    sleep 3
    continue
  fi
  if has_text "create your channel"; then
    if fill_field 0 "UNAT Preview" && fill_field 1 "unatpreview"; then
      tap_text "save" "save-channel" || adb shell input keyevent KEYCODE_ENTER || true
      sleep 5
      continue
    fi
    record "FIRST RUN: FAIL, local channel form could not be completed"
    script_fail=1
    break
  fi
  break
done
wait_front || true
sleep "${SETTLE:-20}"
adb shell settings put secure show_ime_with_hard_keyboard 0 || true

capture_theme_set() {
  local theme="$1" avx avy menu_opened=0 rows=0 missing="" item avatar_ok=0 avatar_attempt=0 attempt wait
  local expected=("Theme colour" "Share account" "Invite friends and family" "Settings")
  record "--- ${theme} theme ---"

  open_home
  dump
  labels_to "home-${theme}"
  shot "home-${theme}"
  record "HOME (${theme}): screenshot captured; visually inspect first six cards for any black tile, and check that no Android navigation pill is visible"

  open_reels
  sleep 2
  dump
  labels_to "reel-${theme}-frame1"
  shot "reel-${theme}-frame1"
  sleep 2
  shot "reel-${theme}-frame2"
  record "REEL (${theme}): two frames captured; visually check video movement and absence of neon border"

  open_profile
  dump
  labels_to "profile-${theme}"
  shot "profile-${theme}"
  record "PROFILE (${theme}): screenshot captured; top hairline and hidden system navigation require visual check"

  # Wait for the profile surface, then retry the avatar coordinate once if the dialog does not appear.
  avx=$((W * 18 / 100))
  avy=$((H * 44 / 100))
  if wait_visible_text "Edit profile" 15; then
    for attempt in 1 2; do
      avatar_attempt="$attempt"
      say "tap profile-avatar attempt ${attempt}: ${avx} ${avy}"
      steps="${steps}profile-avatar-attempt${attempt}@${avx},${avy}; "
      tap_xy "$avx" "$avy"
      for wait in $(seq 1 8); do
        labels_to "profile-avatar-story-${theme}-attempt${attempt}"
        if grep -Fqi "new story" "$out/texts-profile-avatar-story-${theme}-attempt${attempt}.txt" && grep -Fqi "camera" "$out/texts-profile-avatar-story-${theme}-attempt${attempt}.txt" && grep -Fqi "gallery" "$out/texts-profile-avatar-story-${theme}-attempt${attempt}.txt"; then
          avatar_ok=1
          break
        fi
        sleep 1
      done
      shot "profile-avatar-new-story-${theme}-attempt${attempt}"
      cp "$out/profile-avatar-new-story-${theme}-attempt${attempt}.png" "$out/profile-avatar-new-story-${theme}.png"
      if [ "$avatar_ok" -eq 1 ]; then break; fi
      if [ "$attempt" -eq 1 ]; then
        adb shell input keyevent KEYCODE_BACK || true
        sleep 2
        open_profile
        wait_visible_text "Edit profile" 15 || true
      fi
    done
  else
    shot "profile-avatar-new-story-${theme}"
    record "PROFILE AVATAR STORY (${LABEL}, ${theme}): FAIL, profile did not finish loading (Edit profile not visible); avatar was not tapped"
    script_fail=1
  fi
  if [ "$avatar_ok" -eq 1 ]; then
    record "PROFILE AVATAR STORY (${LABEL}, ${theme}): PASS, New story with Camera and Gallery visible after profile-avatar tap attempt ${avatar_attempt}"
  elif [ "$avatar_attempt" -gt 0 ]; then
    record "PROFILE AVATAR STORY (${LABEL}, ${theme}): FAIL, New story with Camera and Gallery not visible after ${avatar_attempt} attempts"
    script_fail=1
  fi
  adb shell input keyevent KEYCODE_BACK || true
  sleep 2

  # The Home screen's first story tile is the user's own avatar and the entry point for Camera/Gallery.
  open_home
  if ! tap_text "Your story" "story-avatar"; then
    record "STORY COMPOSER (${theme}): FAIL, own-story tile was not found on Home"
    script_fail=1
    return 0
  fi
  sleep 4
  dump
  labels_to "story-composer-${theme}"
  shot "story-composer-${theme}"
  if grep -Fqi "camera" "$out/texts-story-composer-${theme}.txt" && grep -Fqi "gallery" "$out/texts-story-composer-${theme}.txt"; then
    record "STORY COMPOSER (${theme}): PASS, Camera and Gallery are visible after avatar tap"
  else
    record "STORY COMPOSER (${theme}): FAIL, Camera and Gallery were not both visible after avatar tap"
    script_fail=1
  fi
  adb shell input keyevent KEYCODE_BACK || true
  sleep 2
  open_profile

  if open_overflow; then menu_opened=1; fi
  sleep 2
  dump
  labels_to "overflow-${theme}"
  shot "overflow-menu-${theme}"
  if [ -f "$out/texts-overflow-${theme}.txt" ]; then rows=$(wc -l < "$out/texts-overflow-${theme}.txt"); fi
  for item in "${expected[@]}"; do
    if ! grep -Fqi "$item" "$out/texts-overflow-${theme}.txt" 2>/dev/null; then
      missing="${missing}${missing:+; }${item}"
    fi
  done
  if [ "$menu_opened" -ne 1 ]; then
    record "OVERFLOW MENU (${LABEL}, ${theme}): FAIL, menu was not opened"
    script_fail=1
  elif [ -n "$missing" ]; then
    record "OVERFLOW MENU (${LABEL}, ${theme}): FAIL, missing ${missing}; distinct UI labels=${rows}"
    script_fail=1
  else
    record "OVERFLOW MENU (${LABEL}, ${theme}): four expected labels present; visually verify exactly four visible rows and no navigation pill"
  fi

  if ! tap_text "Settings" "settings"; then
    record "SETTINGS PAGE (${LABEL}, ${theme}): FAIL, Settings entry not tappable"
    script_fail=1
  else
    sleep 3
    labels_to "settings-page-${theme}"
    shot "settings-page-${theme}"
    adb shell input swipe $((W / 2)) $((H * 80 / 100)) $((W / 2)) $((H * 38 / 100)) 350 || true
    sleep 1
    labels_to "settings-page-scroll-${theme}"
    shot "settings-page-scroll-${theme}"
    record "SETTINGS PAGE (${LABEL}, ${theme}): screenshots captured; visually verify white background and visible rows"
    capture_settings_toggle "$theme" || true
    capture_settings_cache_size "$theme"
    if ! has_text "help and about"; then scroll_to "help and about" || true; fi
    if tap_text "help and about" "help-and-about" || tap_text "help & about" "help-and-about"; then
      sleep 3
    else
      scroll_to "help and about" || true
    fi
    if ! has_text "login screen preview"; then scroll_to "login screen preview" || true; fi
    dump
    labels_to "help-about-${theme}"
    shot "help-about-${theme}"
    if grep -Fqi "login screen preview" "$out/texts-help-about-${theme}.txt"; then
      record "HELP/ABOUT (${theme}): PASS, Login screen preview row is visible"
    else
      record "HELP/ABOUT (${theme}): FAIL, Login screen preview row not visible"
      script_fail=1
    fi
  fi

  # Return to the profile for the next theme pass.
  adb shell input keyevent KEYCODE_BACK || true
  sleep 1
  adb shell input keyevent KEYCODE_BACK || true
  sleep 2
  open_profile
}

# Discover whether the app exposes explicit light and dark choices through Theme colour.
open_profile
if open_overflow && tap_text "Theme colour" "theme-colour"; then
  sleep 2
  dump
  labels_to "theme-picker"
else
  : > "$out/texts-theme-picker.txt"
fi
if grep -Fqi "light" "$out/texts-theme-picker.txt" && grep -Fqi "dark" "$out/texts-theme-picker.txt"; then
  record "THEMES: explicit Light and Dark choices found"
  adb shell input keyevent KEYCODE_BACK || true
  sleep 1
  if apply_theme "Light"; then
    capture_theme_set "light"
    if apply_theme "Dark"; then
      capture_theme_set "dark"
    else
      record "THEMES: FAIL, Dark choice was visible but could not be selected"
      script_fail=1
    fi
  else
    record "THEMES: FAIL, Light choice was visible but could not be selected"
    script_fail=1
    adb shell input keyevent KEYCODE_BACK || true
    capture_theme_set "default"
  fi
else
  record "THEMES: no explicit Light and Dark pair found; captured the app's default theme"
  adb shell input keyevent KEYCODE_BACK || true
  capture_theme_set "default"
fi

focus=$(focus_now)
adb logcat -d -v threadtime > "$out/logcat.txt" 2>&1 || true
crashes=$(grep -c 'FATAL EXCEPTION' "$out/logcat.txt" || echo 0)
if grep -A3 'FATAL EXCEPTION' "$out/logcat.txt" 2>/dev/null | grep -q com.reels.app; then
  record "APP: FAIL, fatal exception detected"
  script_fail=1
else
  record "APP: no fatal exception detected"
fi
if ! printf '%s' "$focus" | grep -q com.reels.app; then
  record "APP: FAIL, app was not foreground at final check"
  script_fail=1
fi
record "STEPS: ${steps:-none}"
record "FATAL EXCEPTIONS: ${crashes}"
record "FINAL FOCUS: ${focus}"
say "${LABEL}: captured UI screens; see verdict.txt and per-screen text dumps"
ls -l "$out"/*.png || true
exit "$script_fail"
