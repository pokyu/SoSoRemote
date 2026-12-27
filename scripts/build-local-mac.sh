#!/bin/bash
# Apple silicon local build. This does not use Developer ID or publish updates.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out=${1:?Expected a new .dmg path}
url=${2:-}
bundle=dev.pokyu.sosoremote
if [[ "$url" == --lan ]]; then bundle=dev.pokyu.sosoremote.lan; url=''; fi
[[ "$out" == *.dmg && ! -e "$out" ]] || { echo '请选择新的 .dmg 文件路径。' >&2; exit 1; }
[[ -z "$url" ]] || python3 scripts/validate-directory.py "$url"
config=(-project OpenScreens.xcodeproj -scheme OpenScreens -configuration Release
    -destination 'platform=macOS,arch=arm64' -jobs 6
    CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= DEVELOPMENT_TEAM=
    OPENSCREENS_BUNDLE_ID="$bundle")
app=$(xcodebuild "${config[@]}" -showBuildSettings -json | python3 -c '
import json, os, sys
settings, = [entry["buildSettings"] for entry in json.load(sys.stdin) if entry["target"] == "OpenScreens"]
if settings["CONFIGURATION"] != "Release" or settings["SWIFT_OPTIMIZATION_LEVEL"] == "-Onone":
    sys.exit("Expected optimized Release settings")
print(os.path.join(settings["TARGET_BUILD_DIR"], settings["FULL_PRODUCT_NAME"]))')
xcodebuild "${config[@]}" -quiet build
[[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") == "$bundle" ]]
[[ ! -e "$app/Contents/MacOS/OpenScreens.debug.dylib" ]]
xcrun lipo "$app/Contents/MacOS/OpenScreens" -verify_arch arm64
scripts/local-mac-dmg.sh "$app" "$out" "$url"
echo "已生成本地签名的 Release 安装包 $out"
