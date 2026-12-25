#!/usr/bin/env bash
# Emulator smoke test for the Java-only debug APK (no native .so inside).
# Collects screenshots, UI dumps, logcat and OCR into emulator-results/.
# Never hard-fails mid-run: every step records its outcome in summary.txt so
# the results branch always shows how far the app got.
set -u

OUT="emulator-results"
APK="apps/android/app/build/outputs/apk/debug/app-debug.apk"
PKG="cn.crossdesk.mobile"
mkdir -p "$OUT"
SUMMARY="$OUT/summary.txt"
: > "$SUMMARY"

log() { echo "$*" | tee -a "$SUMMARY"; }

# Print "x y" center of the first UI node whose text/content-desc contains
# $2 but not $3 (exclusion, may be empty). Exit 1 when not found.
find_tap() {
  python3 - "$1" "$2" "${3:-}" << 'PY'
import re, sys
import xml.etree.ElementTree as ET

path, needle, exclude = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    root = ET.parse(path).getroot()
except Exception:
    sys.exit(1)
for node in root.iter("node"):
    label = (node.get("text") or "") + " " + (node.get("content-desc") or "")
    if needle in label and (not exclude or exclude not in label):
        m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds") or "")
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PY
}

dump_ui() { # $1 = output xml path
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  adb pull /sdcard/ui.xml "$1" >/dev/null 2>&1 || echo "<dump failed/>" > "$1"
}

shot() { adb exec-out screencap -p > "$1" 2>/dev/null || true; }

alive() { # $1 = label
  local pid
  pid="$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r')"
  if [ -n "$pid" ]; then log "process alive after $1: pid $pid"; else log "process NOT running after $1"; fi
}

log "== CrossDesk emulator smoke (Java-only APK, no native libs) =="
log "date: $(date -u +%FT%TZ)"
adb wait-for-device
log "device: $(adb shell getprop ro.build.version.release | tr -d '\r') / $(adb shell getprop ro.product.cpu.abi | tr -d '\r')"

log "-- install --"
adb install -r "$APK" 2>&1 | tee "$OUT/install.txt" >> "$SUMMARY"

adb logcat -c || true

log "-- launch MainActivity --"
adb shell am start -n "$PKG/.MainActivity" 2>&1 | tee -a "$SUMMARY"
sleep 8
shot "$OUT/01-launch.png"
dump_ui "$OUT/ui-01-launch.xml"
alive "launch"

log "-- consent dialog: tick checkbox, tap agree --"
if xy="$(find_tap "$OUT/ui-01-launch.xml" "I have read")" || xy="$(find_tap "$OUT/ui-01-launch.xml" "我已阅读")"; then
  log "tapping checkbox at $xy"
  adb shell input tap $xy
  sleep 2
  dump_ui "$OUT/ui-01b-checked.xml"
else
  log "checkbox 'I have read/我已阅读' not found in UI dump; see ui-01-launch.xml"
  cp "$OUT/ui-01-launch.xml" "$OUT/ui-01b-checked.xml"
fi
if xy="$(find_tap "$OUT/ui-01b-checked.xml" "Agree and continue" "Not now")" || xy="$(find_tap "$OUT/ui-01b-checked.xml" "同意并继续" "暂不同意")"; then
  log "tapping agree button at $xy"
  adb shell input tap $xy
else
  log "agree button not found in UI dump; not tapping blind coordinates"
fi
sleep 6
shot "$OUT/02-after-agree.png"
dump_ui "$OUT/ui-02-after-agree.xml"
alive "agree tap (native load is expected to fail gracefully, not crash)"

log "-- launch HostActivity --"
# HostActivity is exported=false; google_apis images allow adb root.
adb root >/dev/null 2>&1 || true
adb wait-for-device
adb shell am start -n "$PKG/.HostActivity" 2>&1 | tee -a "$SUMMARY"
sleep 5
shot "$OUT/03-host.png"
dump_ui "$OUT/ui-03-host.xml"
alive "HostActivity launch"
if grep -q "关闭面板" "$OUT/ui-03-host.xml"; then
  log "host panel close button '关闭面板（返回）' present in UI dump"
else
  log "host panel close button NOT found in UI dump; see ui-03-host.xml"
fi

log "-- logcat --"
adb logcat -d > "$OUT/logcat.txt" 2>/dev/null || true
if grep -q "FATAL EXCEPTION" "$OUT/logcat.txt"; then
  grep -A 30 "FATAL EXCEPTION" "$OUT/logcat.txt" > "$OUT/crash.txt" || true
  log "CRASH: FATAL EXCEPTION found, see crash.txt"
else
  echo "no FATAL EXCEPTION in logcat" > "$OUT/crash.txt"
  log "no FATAL EXCEPTION in logcat"
fi

log "-- OCR --"
: > "$OUT/ocr.txt"
if command -v tesseract >/dev/null 2>&1; then
  for img in "$OUT"/0*.png; do
    [ -f "$img" ] || continue
    echo "===== $img =====" >> "$OUT/ocr.txt"
    tesseract "$img" stdout -l chi_sim+eng 2>/dev/null >> "$OUT/ocr.txt" || \
      tesseract "$img" stdout 2>/dev/null >> "$OUT/ocr.txt" || \
      echo "(ocr failed)" >> "$OUT/ocr.txt"
  done
  log "OCR written to ocr.txt"
else
  echo "tesseract not available on runner; OCR skipped" > "$OUT/ocr.txt"
  log "tesseract not available; OCR skipped"
fi

log "== smoke done =="
ls -la "$OUT" >> "$SUMMARY"

# Fail the step (after collecting everything) if the app crashed.
grep -q "FATAL EXCEPTION" "$OUT/logcat.txt" && exit 1
exit 0
