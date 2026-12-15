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

MARKER=""
# Screens whose ready marker never came: the run still captures the rest, then fails (HY-11).
NOT_READY=""

# Launches the app on one demo screen (the screen's name is also the file's), waits until the app says the screen
# is set up (it writes $MARKER once the demo days are built and the screen's animations have settled), then gives
# the map `settle` seconds for tiles.
capture() {
  local name="$1" settle="$2" waited=0
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  if [ -n "$MARKER" ]; then rm -f "$MARKER"; fi
  xcrun simctl launch "$UDID" "$BUNDLE" -ContourDemo YES -ContourScreen "$name" >/dev/null
  if [ -z "$MARKER" ]; then
    # The data container exists once the app has launched; it stays the same for later launches.
    MARKER="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/tmp/contour-screen-ready"
  fi
  while [ ! -f "$MARKER" ] && [ "$waited" -lt 120 ]; do
    sleep 1
    waited=$((waited + 1))
  done
  if [ -f "$MARKER" ]; then
    echo "$name ready after ${waited}s"
  else
    echo "warning: $name not ready after ${waited}s; capturing anyway"
    NOT_READY="$NOT_READY $name"
    # Where the app is stuck: sample its main thread (simulator apps are ordinary processes on the Mac).
    local pid
    pid=$(pgrep -f "Contour.app/Contour" | head -1 || true)
    if [ -n "$pid" ]; then sample "$pid" 3 -file "$OUT/hang-$name.txt" >/dev/null 2>&1 || true; fi
  fi
  sleep "$settle"
  xcrun simctl io "$UDID" screenshot "$OUT/$name.png" >/dev/null
  echo "captured $name"
}

# The first launch also warms up map tiles.
capture timeline 6
capture timeline 4
capture close 4
capture trip 4
capture ski 8
capture skiday 6
capture fog 4
capture insights 3
capture places 3
capture photo 3
capture full 3
capture visit 3
capture tripfull 4
capture paused 3
capture settings 3
capture settingsend 3
capture developer 3
capture storage 2

xcrun simctl spawn "$UDID" log show --last 20m --style compact \
  --predicate 'subsystem == "app.contour" OR (process == "Contour" AND messageType == error)' > "$OUT/app-log.txt" 2>&1 || true
ls -la "$OUT"

if [ -n "$NOT_READY" ]; then
  echo "error: never ready:$NOT_READY (see hang-*.txt and app-log.txt)"
  exit 1
fi
