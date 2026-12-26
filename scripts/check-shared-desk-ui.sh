#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
phone=${1:?Pass the running demo iPhone simulator UDID}
pad=${2:?Pass the running demo iPad simulator UDID}
work=$(mktemp -d)
echo "Test logs: $work"
for id in "$phone" "$pad"; do
    xcrun simctl get_app_container "$id" dev.pokyu.sosoremote.desk app >/dev/null
    xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug \
        -destination "platform=iOS Simulator,id=$id" -jobs 6 ARCHS=arm64 \
        OPENSCREENS_BUNDLE_ID=dev.pokyu.deskcheck.runner \
        -only-testing:'OpenScreens iOS UITests/LibraryUITests/testSharedDeskFromAccountPanel' \
        test >"$work/$id.log" 2>&1
    grep 'testSharedDeskFromAccountPanel.*passed (' "$work/$id.log"
done
