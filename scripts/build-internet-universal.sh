#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out=${1:?output directory}
config=(-project OpenScreens.xcodeproj -scheme OpenScreens -configuration Release
    -destination 'generic/platform=macOS' 'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO
    -jobs 6 "CODE_SIGN_IDENTITY=${SOSO_SIGN_IDENTITY:--}" CODE_SIGN_ENTITLEMENTS= DEVELOPMENT_TEAM=
    OPENSCREENS_BUNDLE_ID=dev.pokyu.sosoremote.internet)
xcodebuild "${config[@]}" build
app=$(xcodebuild "${config[@]}" -showBuildSettings -json | python3 -c '
import json, os, sys
target, = [t["buildSettings"] for t in json.load(sys.stdin) if t["target"] == "OpenScreens"]
print(os.path.join(target["TARGET_BUILD_DIR"],target["FULL_PRODUCT_NAME"]))')
bash scripts/internet-dmg.sh "$out" "$app"
