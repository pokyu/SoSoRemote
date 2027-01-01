#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out=${1:?output directory}
export SOSOREMOTE_PERSONAL_BUILD=1
if [[ "${SOSO_SIGN_IDENTITY:-}" == "-" ]]; then
    echo '互联网版安装包不能使用临时签名。' >&2
    exit 1
fi
if [[ -z "${SOSO_SIGN_IDENTITY:-}" && ! -x "$HOME/Library/Application Support/SoSoRemoteSigning/personal-signing" ]]; then
    echo '请先按 docs/自用签名.md 设置本机签名。' >&2
    exit 1
fi
config=(-project OpenScreens.xcodeproj -scheme OpenScreens -configuration Release
    -destination 'generic/platform=macOS' 'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO
    -disableAutomaticPackageResolution -skipPackageUpdates -jobs 6
    "CODE_SIGN_IDENTITY=${SOSO_SIGN_IDENTITY:--}" CODE_SIGN_ENTITLEMENTS= CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO DEVELOPMENT_TEAM=
    OPENSCREENS_BUNDLE_ID=dev.pokyu.sosoremote.internet)
xcodebuild "${config[@]}" build
app=$(xcodebuild "${config[@]}" -showBuildSettings -json | python3 -c '
import json, os, sys
target, = [t["buildSettings"] for t in json.load(sys.stdin) if t["target"] == "OpenScreens"]
print(os.path.join(target["TARGET_BUILD_DIR"],target["FULL_PRODUCT_NAME"]))')
bash scripts/internet-dmg.sh "$out" "$app"
