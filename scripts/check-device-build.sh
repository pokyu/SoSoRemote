#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:?provide the full path to an iOS Release .app}
mode=${2:-signed}
plist="$app/Info.plist"
read_key() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
[[ $(read_key CFBundleDisplayName) == SoSoRemote && $(read_key CFBundleName) == SoSoRemote ]]
[[ $(read_key CFBundleSupportedPlatforms:0) == iPhoneOS ]] || { echo 'Expected an iPhoneOS build' >&2; exit 1; }
[[ $(read_key UIDeviceFamily:0) == 1 && $(read_key UIDeviceFamily:1) == 2 ]]
if [[ $# -ge 3 ]]; then
    actual=$(read_key SoSoRemoteDirectoryURL)
    [[ "$actual" == "$3" ]] || { echo '账号服务地址与安装选择不符，已停止安装。' >&2; exit 1; }
fi
if [[ $# -ge 4 && $(read_key CFBundleIdentifier) != "$4" ]]; then
    echo '应用标识与所选开发团队不符，已停止安装。' >&2
    exit 1
fi
binary="$app/$(read_key CFBundleExecutable)"
xcrun lipo "$binary" -verify_arch arm64
xcrun vtool -show-build "$binary" | grep -Eq 'platform IOS$'
bash scripts/check-ios-app.sh "$app"
/usr/bin/python3 scripts/check-ios-broadcast.py "$app" "$mode"
case "$mode" in
  signed)
    test -s "$app/embedded.mobileprovision"
    codesign --verify --strict --deep "$app"
    if [[ ${4:-} == dev.pokyu.sosoremote.t* ]]; then
        codesign -dv "$app" 2>&1 | grep -Fx "TeamIdentifier=${4#dev.pokyu.sosoremote.t}" >/dev/null ||
            { echo '签名团队不匹配，已停止安装。' >&2; exit 1; }
    fi ;;
  unsigned)
    [[ ! -f "$app/embedded.mobileprovision" ]]
    if codesign -d "$app" 2>/dev/null; then echo 'Unexpected signature' >&2; exit 1; fi ;;
  *) exit 2 ;;
esac
echo "iPhone + iPad · iOS $(read_key MinimumOSVersion)+ · arm64 · $mode"
