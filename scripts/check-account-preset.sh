#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
phone=${1:?iPhone simulator ID required}
pad=${2:?iPad simulator ID required}
bundle="dev.pokyu.presetcheck.run$(uuidgen | tr -d '-')"
for id in "$phone" "$pad"; do
    trap 'xcrun simctl uninstall "$id" "$bundle" >/dev/null 2>&1 || true' EXIT
    xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug \
        -destination "platform=iOS Simulator,id=$id" -jobs 6 ARCHS=arm64 \
        OPENSCREENS_BUNDLE_ID="$bundle" SOSOREMOTE_DIRECTORY_URL=https://sosoremote.tmuly.com \
        -only-testing:"OpenScreens iOS UITests/LibraryUITests/testAccountPreset" test
    xcrun simctl uninstall "$id" "$bundle"
    trap - EXIT
done
