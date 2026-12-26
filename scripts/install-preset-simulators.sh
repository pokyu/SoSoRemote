#!/bin/bash
# Install a separate build alongside existing demos. Leave accounts untouched.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
phone=${1:?iPhone simulator ID required}
pad=${2:?iPad simulator ID required}
bundle=dev.pokyu.sosoremote.tmuly
url=https://sosoremote.tmuly.com
for id in "$phone" "$pad"; do
    xcrun simctl bootstatus "$id" -b
done
config=(-project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug \
    -destination "platform=iOS Simulator,id=$phone" -jobs 6 ARCHS=arm64 \
    OPENSCREENS_BUNDLE_ID="$bundle" SOSOREMOTE_DIRECTORY_URL="$url")
app=$(xcodebuild "${config[@]}" -showBuildSettings -json | python3 -c '
import json, os, sys
settings, = [entry["buildSettings"] for entry in json.load(sys.stdin)
             if entry["buildSettings"].get("PRODUCT_BUNDLE_IDENTIFIER") == "dev.pokyu.sosoremote.tmuly"]
print(os.path.join(settings["TARGET_BUILD_DIR"], settings["FULL_PRODUCT_NAME"]))')
xcodebuild "${config[@]}" -quiet build
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = "$bundle"
test "$(plutil -extract SoSoRemoteDirectoryURL raw "$app/Info.plist")" = "$url"
for id in "$phone" "$pad"; do
    xcrun simctl install "$id" "$app"
    installed=$(xcrun simctl get_app_container "$id" "$bundle" app)
    cmp "$app/OpenScreens" "$installed/OpenScreens"
    xcrun simctl launch "$id" "$bundle"
done
echo '在 Mac 开启本机服务后，在模拟器的账号页选择“使用 Mac 本机服务”。'
