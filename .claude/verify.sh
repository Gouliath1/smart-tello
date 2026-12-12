#!/bin/sh
# Generates the Xcode project and runs the unit tests on a simulator.
# The simulator is sometimes still busy right after a previous run, so retry a few times on that error.
cd "$(dirname "$0")/.." || exit 1
xcodegen generate -q || exit 1
LOG=$(mktemp)
for attempt in 1 2 3; do
  xcrun simctl terminate booted com.gouliath.SmartTello >/dev/null 2>&1
  if xcodebuild test -project SmartTello.xcodeproj -scheme SmartTello \
    -destination 'platform=iOS Simulator,name=iPhone 17' \
    -derivedDataPath .derivedData -quiet CODE_SIGNING_ALLOWED=NO >"$LOG" 2>&1; then
    echo "tests passed"
    exit 0
  fi
  grep -q "Busy" "$LOG" || break   # a real failure: don't retry
  sleep 10
done
grep -E "error:|failed|FAIL" "$LOG" | head -30
exit 1
