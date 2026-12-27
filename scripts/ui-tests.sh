#!/bin/zsh
# Runs the UI tests of UITests/ against a build of the app in a simulator: the ways into "Sources", taken as a finger
# takes them.
#
#   scripts/ui-tests.sh [simulator] [test]
#
# simulator: the name or the UDID of a simulator ("iPhone 18 Pro" when none is given). Its language must be English:
#            the tests find the system's own menu items by their English names.
# test:      one test of the suite, "SourcesTests/testCopyOfASelectedWord"; all of them when none is given.
#
# The app is built for the simulator and installed there, with the dictionary and its sources as they lie in
# DictKI/Resources. The tests are a project of their own, UITests/SourcesUITests.xcodeproj, and drive the installed
# app: the app's project has no test target.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { print -u2 "ui-tests: $1"; exit 1; }
DEVICE=${1:-iPhone 18 Pro}
ONLY=${2:+-only-testing:SourcesUITests/$2}
for f in dict.sqlite dict-sources.sqlite; do
  [[ -s DictKI/Resources/$f ]] || fail "DictKI/Resources/$f is missing: the tests look words up and open their sources"
done
if [[ $DEVICE =~ '^[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}$' ]]; then
  UDID=$DEVICE
else
  UDID=$(xcrun simctl list devices available | sed -n "s/^ *$DEVICE (\([0-9A-F-]*\)) .*/\1/p" | head -1)
  [[ -n $UDID ]] || fail "no simulator is called $DEVICE (xcrun simctl list devices available)"
fi
xcrun simctl bootstatus "$UDID" -b >/dev/null || fail "the simulator $DEVICE does not start"

LOG=$(mktemp -d)
trap 'rm -rf "$LOG"' EXIT
print "ui-tests: building the app for the simulator"
xcodebuild -project DictKI.xcodeproj -scheme DictKI -configuration Debug -destination "id=$UDID" -derivedDataPath .xcbuild-sim \
    -skipMacroValidation -skipPackagePluginValidation build >"$LOG/build.log" 2>&1 ||
  { grep -m 20 -E "error:" "$LOG/build.log" || tail -20 "$LOG/build.log"; fail "the app did not build"; }
xcrun simctl install "$UDID" .xcbuild-sim/Build/Products/Debug-iphonesimulator/DictKI.app || fail "the app was not installed"
print "ui-tests: running the tests"
xcodebuild test -project UITests/SourcesUITests.xcodeproj -scheme SourcesUITests -destination "id=$UDID" \
    -derivedDataPath .xcbuild-sim/UITests $ONLY >"$LOG/test.log" 2>&1 && st=0 || st=$?
grep -E "^Test Case .* (passed|failed)|: error: " "$LOG/test.log" | sed -E 's/^Test Case .-\[SourcesUITests\.(.*)\]. /\1 /' || true
(( st == 0 )) || fail "tests failed"
print "ui-tests: all passed"
