#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
family="${1:-iPhone}"
appearance="${2:-light}"
case "$family" in iPhone|iPad) ;; *) echo "Invalid family" >&2; exit 2;; esac
case "$appearance" in light|dark) ;; *) echo "Invalid appearance" >&2; exit 2;; esac
mkdir -p acceptance-results
udid="$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
family = sys.argv[1]
devices = json.load(sys.stdin)["devices"]
for runtime in sorted(devices, key=lambda x: tuple(map(int,re.findall(r"\d+",x))), reverse=True):
    if "SimRuntime.iOS-" not in runtime:
        continue
    matches = [d for d in devices[runtime] if d.get("isAvailable",True) and d["name"].startswith(family)]
    if matches:
        print(matches[0]["udid"])
        break
else:
    sys.exit("No available " + family + " simulator")
' "$family")"
echo "Acceptance simulator $family: $udid"
xcrun simctl boot "$udid" || true
xcrun simctl bootstatus "$udid" -b
xcrun simctl ui "$udid" appearance "$appearance"
if [[ "$appearance" == dark ]]; then
    xcrun simctl ui "$udid" content_size accessibility-extra-extra-extra-large
else
    xcrun simctl ui "$udid" content_size large
fi
xcrun simctl ui "$udid" appearance
xcrun simctl ui "$udid" content_size
result="acceptance-results/${family}-${appearance}-$(date +%s).xcresult"
# Dark/max-text exercises actual OS appearance and Dynamic Type, not a mock view.
tests=(-project SmartHome.xcodeproj -scheme SmartHome -configuration Debug)
if [[ "$appearance" == dark ]]; then
    tests+=(-only-testing:SmartHomeUITests/StudioAcceptanceTests/testHomeAndDevice)
fi
xcodebuild "${tests[@]}" \
  -destination "platform=iOS Simulator,id=$udid" -parallel-testing-enabled NO \
  -resultBundlePath "$result" CODE_SIGNING_ALLOWED=NO test
