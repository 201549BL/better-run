#!/usr/bin/env bash
# Builds the BetterRun scheme and runs its UI tests on a simulator that is already booted.
# SIM_UDID chooses it. Extra arguments go to xcodebuild, such as -only-testing:BetterRunUITests/AccountTests.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${SIM_UDID:?Set SIM_UDID to a booted simulator from: xcrun simctl list devices booted}"
destination="platform=iOS Simulator,id=$SIM_UDID"

xcodebuild -project BetterRun.xcodeproj -scheme BetterRun -destination "$destination" \
    -derivedDataPath .build/simulator CODE_SIGNING_ALLOWED=NO build-for-testing

products=.build/simulator/Build/Products
xcrun simctl install "$SIM_UDID" "$products/DebugRune-iphonesimulator/BetterRun.app"
xcrun simctl privacy "$SIM_UDID" grant location no.eirikbjorndal.BetterRun
# Recording needs a fix that keeps moving, for longer than the tests take.
xcrun simctl location "$SIM_UDID" clear
route=(59.9139,10.7522 59.9189,10.7622 59.9239,10.7522)
xcrun simctl location "$SIM_UDID" start --speed=3.5 --interval=1 "${route[@]}" "${route[@]}" "${route[@]}"

xcodebuild -project BetterRun.xcodeproj -scheme BetterRun -destination "$destination" \
    -derivedDataPath .build/simulator CODE_SIGNING_ALLOWED=NO test-without-building "$@"
