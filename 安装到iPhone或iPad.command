#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [[ ! -x "$DEVELOPER_DIR/usr/bin/xcodebuild" ]]; then
    echo '请安装 Xcode 26.6 或更高版本并首次启动。'; exit 1
fi
echo 'SoSoRemote · iPhone / iPad 本机开发安装'
echo '请先解锁设备、连接 Mac、信任此电脑，并在 Xcode 登录 Apple 账号。'
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun devicectl list devices --json-output "$work/devices.json" >/dev/null
/usr/bin/python3 - "$work/devices.json" > "$work/targets" <<'PY'
import json,sys
for device in json.load(open(sys.argv[1]))['result']['devices']:
    hardware=device['hardwareProperties']
    if hardware.get('platform') not in ('iOS','iPadOS'): continue
    if device.get('connectionProperties',{}).get('pairingState') != 'paired': continue
    udid=hardware.get('udid')
    if not udid: continue
    print(udid, hardware.get('marketingName',''), device['deviceProperties'].get('name','').replace('\n',' '))
PY
if [[ ! -s "$work/targets" ]]; then echo '未找到配对的 iPhone 或 iPad。请在 Xcode 的 Devices and Simulators 确认设备可用。'; exit 1; fi
cat -n "$work/targets"
read -r -p '输入目标设备序号：' number
[[ "$number" =~ ^[1-9][0-9]*$ ]] || exit 1
udid=$(awk -v n="$number" 'NR==n {print $1}' "$work/targets")
[[ "$udid" =~ ^[A-Fa-f0-9-]+$ ]] || exit 1
team=${DEVELOPMENT_TEAM:-}
if [[ -z "$team" ]]; then read -r -p '输入 Apple 开发团队 Team ID（10 位）：' team; fi
[[ "$team" =~ ^[0-9A-Z]{10}$ ]] || { echo 'Team ID 格式不正确'; exit 1; }
bundle="dev.pokyu.sosoremote.t$team"
echo "将使用 $team 自动签名，按需向 Apple 注册设备并安装 $bundle。此版本不启用 iCloud 同步。"
read -r -p '继续安装？[y/N] ' action
[[ "$action" == y || "$action" == Y ]] || exit 0
build="$HOME/Library/Developer/Xcode/DerivedData/SoSoRemote-$team"
xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Release \
    -destination "platform=iOS,id=$udid" -derivedDataPath "$build" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    "DEVELOPMENT_TEAM=$team" "OPENSCREENS_BUNDLE_ID=$bundle" CODE_SIGN_ENTITLEMENTS= \
    CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY='Apple Development' -quiet build
app="$build/Build/Products/Release-iphoneos/OpenScreens.app"
bash scripts/check-device-build.sh "$app"
xcrun devicectl device install app --device "$udid" "$app"
echo '安装完成。请在设备上打开 OpenScreens。'
