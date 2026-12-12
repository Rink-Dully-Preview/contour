#!/usr/bin/env bash
# Boots an iPhone simulator, installs the built app and captures each demo screen.
# Usage: scripts/screenshots.sh <path to Contour.app> <output folder>
set -euo pipefail

APP="$1"
OUT="$2"
mkdir -p "$OUT"
BUNDLE=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Info.plist")

# Newest available iPhone simulator (Pro models first).
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)["devices"]
best = None
for runtime, devices in data.items():
    if "iOS" not in runtime:
        continue
    version = tuple(int(x) for x in runtime.split("iOS-")[-1].split("-") if x.isdigit())
    for d in devices:
        if not d["name"].startswith("iPhone"):
            continue
        score = (version, "Pro" in d["name"] and "Max" not in d["name"], d["name"])
        if best is None or score > best[0]:
            best = (score, d["udid"], d["name"], runtime)
print(best[1])
print(best[2] + " / " + best[3], file=sys.stderr)
')
echo "Simulator: $UDID"

xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 \
  --cellularMode active --cellularBars 4 --wifiBars 3 || true
xcrun simctl ui "$UDID" appearance dark || true
xcrun simctl install "$UDID" "$APP"

capture() {
  local screen="$1" wait="$2"
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -ContourDemo YES -ContourScreen "$screen" >/dev/null
  sleep "$wait"
  xcrun simctl io "$UDID" screenshot "$OUT/$screen.png" >/dev/null
  echo "captured $screen"
}

# The first launch also warms up map tiles.
capture timeline 20
capture timeline 12
capture trip 14
capture ski 16
capture skiday 12
capture fog 14
capture insights 10
capture places 9
capture photo 12
capture full 9

xcrun simctl spawn "$UDID" log show --last 10m --style compact \
  --predicate 'subsystem == "app.contour" OR (process == "Contour" AND messageType == error)' > "$OUT/app-log.txt" 2>&1 || true
ls -la "$OUT"
