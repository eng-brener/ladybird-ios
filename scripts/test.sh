#!/bin/bash
# Runs ios/tests in a simulator, with the app that `build.sh simulator` made. Screenshots end up in build/test/shots.
#   test.sh <simulator>   its UDID (xcrun simctl list devices)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
DEVICE="${1:?usage: test.sh <simulator UDID>}"
APP="$ROOT/build/iphonesimulator/Ladybird.app"
OUT="$ROOT/build/test"
[ -d "$APP" ] || { echo "Run scripts/build.sh simulator first." >&2; exit 1; }

mkdir -p "$OUT"; rm -rf "$OUT/result.xcresult" "$OUT/shots"
cmake -G Xcode -S "$ROOT/ios/tests" -B "$OUT/project" -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphonesimulator \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=17.4 >"$OUT/build.log"
(cd "$OUT/project" && xcodebuild build-for-testing -scheme UITests -destination "id=$DEVICE") >>"$OUT/build.log" 2>&1 \
  || { grep error: "$OUT/build.log" >&2; exit 1; }

cat > "$OUT/project/ui.xctestrun" <<X
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>UITests</key><dict>
<key>IsUITestBundle</key><true/><key>IsXCTRunnerHostedTestBundle</key><true/>
<key>TestBundlePath</key><string>__TESTHOST__/PlugIns/UITests.xctest</string>
<key>TestHostPath</key><string>__TESTROOT__/Debug-iphonesimulator/UITests-Runner.app</string>
<key>TestHostBundleIdentifier</key><string>org.ladybird.ios.uitests.xctrunner</string>
<key>UITargetAppPath</key><string>$APP</string>
<key>ProductModuleName</key><string>UITests</string>
<key>TestingEnvironmentVariables</key><dict>
<key>DYLD_FRAMEWORK_PATH</key><string>__TESTROOT__/Debug-iphonesimulator:__PLATFORMS__/iPhoneSimulator.platform/Developer/Library/Frameworks</string>
<key>DYLD_LIBRARY_PATH</key><string>__TESTROOT__/Debug-iphonesimulator:__PLATFORMS__/iPhoneSimulator.platform/Developer/usr/lib</string>
</dict></dict></dict></plist>
X

xcrun simctl bootstatus "$DEVICE" -b >/dev/null
codesign -s - -f --deep "$APP" 2>/dev/null
xcrun simctl install "$DEVICE" "$APP"
python3 "$ROOT/ios/tests/server.py" >"$OUT/server.log" 2>&1 &
SERVER=$!
trap 'kill $SERVER 2>/dev/null || true' EXIT

RESULT=0
TEST_RUNNER_LADYBIRD_LOG="$OUT/app.log" xcodebuild test-without-building -xctestrun "$OUT/project/ui.xctestrun" \
  -destination "id=$DEVICE" -resultBundlePath "$OUT/result.xcresult" >"$OUT/test.log" 2>&1 || RESULT=$?
xcrun xcresulttool export attachments --path "$OUT/result.xcresult" --output-path "$OUT/shots" >/dev/null 2>&1 || true
grep -E 'error:|^Test Case|^\*\* ' "$OUT/test.log" || true
echo "What the page reported is in $OUT/server.log, and the output of the app in $OUT/app.log."
exit $RESULT
