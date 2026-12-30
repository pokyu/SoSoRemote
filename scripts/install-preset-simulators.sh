#!/bin/bash
# Install a separate build alongside existing demos. Leave accounts untouched.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
phone=${1:?iPhone simulator ID required}
pad=${2:?iPad simulator ID required}
bundle=dev.pokyu.sosoremote.internetpreview
url=https://remote.sosobase.com
for id in "$phone" "$pad"; do
    xcrun simctl bootstatus "$id" -b
done
config=(-project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug \
    -destination "platform=iOS Simulator,id=$phone" -jobs 6 ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGN_ENTITLEMENTS= \
    OPENSCREENS_BUNDLE_ID="$bundle" SOSOREMOTE_DIRECTORY_URL="$url")
app=$(xcodebuild "${config[@]}" -showBuildSettings -json | python3 -c '
import json, os, sys
settings, = [entry["buildSettings"] for entry in json.load(sys.stdin)
             if entry["buildSettings"].get("PRODUCT_BUNDLE_IDENTIFIER") == "dev.pokyu.sosoremote.internetpreview"]
print(os.path.join(settings["TARGET_BUILD_DIR"], settings["FULL_PRODUCT_NAME"]))')
xcodebuild "${config[@]}" -quiet build
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = "$bundle"
test "$(plutil -extract SoSoRemoteDirectoryURL raw "$app/Info.plist")" = "$url"
for id in "$phone" "$pad"; do
    xcrun simctl install "$id" "$app"
    installed=$(xcrun simctl get_app_container "$id" "$bundle" app)
    cmp "$app/OpenScreens" "$installed/OpenScreens"
    xcrun simctl launch --terminate-running-process "$id" "$bundle"
done
echo '在模拟器和目标 Mac 上登录同一账号，即可查看自己的设备。'
