#!/bin/sh
# Generates the Xcode project and runs the unit tests on a simulator.
cd "$(dirname "$0")/.." || exit 1
xcodegen generate -q || exit 1
LOG=$(mktemp)
if xcodebuild test -project SmartTello.xcodeproj -scheme SmartTello \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .derivedData -quiet CODE_SIGNING_ALLOWED=NO >"$LOG" 2>&1; then
  echo "tests passed"
else
  grep -E "error:|failed|FAIL" "$LOG" | head -30
  exit 1
fi
