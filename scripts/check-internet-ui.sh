#!/bin/bash
# This test only opens registration to inspect its policy, never submits it.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
phone=${1:?iPhone simulator ID required}
pad=${2:?iPad simulator ID required}
bundle="dev.pokyu.internetcheck.run$(uuidgen | tr -d '-')"
work=$(mktemp -d)
cleanup() {
    for id in "$phone" "$pad"; do
        xcrun simctl uninstall "$id" "$bundle" >/dev/null 2>&1 || true
        xcrun simctl uninstall "$id" "$bundle.uitests.xctrunner" >/dev/null 2>&1 || true
    done
    rm -rf "$work"
}
trap cleanup EXIT
for id in "$phone" "$pad"; do
    xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug \
        -destination "platform=iOS Simulator,id=$id" -jobs 6 ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
        OPENSCREENS_BUNDLE_ID="$bundle" CODE_SIGN_ENTITLEMENTS= SOSOREMOTE_DIRECTORY_URL=https://remote.sosobase.com \
        -disableAutomaticPackageResolution -collect-test-diagnostics never -parallel-testing-enabled NO -only-testing:"OpenScreens iOS UITests/LibraryUITests/testInternetFirstUse" test | tee "$work/result"
    grep -q "testInternetFirstUse.*passed (" "$work/result"
done
echo "PASS: internet onboarding on both form factors"
