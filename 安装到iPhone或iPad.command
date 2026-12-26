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
read -r -a numbers -p '输入设备序号，多台用空格分隔（例如 1 2）：'
[[ ${#numbers[@]} -gt 0 ]] || exit 1
targets=()
echo '本次安装设备'
for number in "${numbers[@]}"; do
    [[ "$number" =~ ^[1-9][0-9]*$ ]] || { echo '设备序号格式不正确'; exit 1; }
    line=$(awk -v n="$number" 'NR==n' "$work/targets")
    udid=${line%% *}
    [[ "$udid" =~ ^[A-Fa-f0-9-]+$ ]] || { echo "未找到序号 $number"; exit 1; }
    if grep -Fxq -- "$udid" "$work/selected" 2>/dev/null; then continue; fi
    echo "$udid" >> "$work/selected"
    targets+=("$udid")
    printf '  %s\n' "$line"
done
team=${DEVELOPMENT_TEAM:-}
if [[ -z "$team" ]]; then read -r -p '输入 Apple 开发团队 Team ID（10 位）：' team; fi
[[ "$team" =~ ^[0-9A-Z]{10}$ ]] || { echo 'Team ID 格式不正确'; exit 1; }
bundle="dev.pokyu.sosoremote.t$team"
echo "将使用 $team 自动签名，按需向 Apple 注册设备并安装 ${bundle}。此版本不启用 iCloud 同步。"
read -r -p '继续安装？[y/N] ' action
[[ "$action" == y || "$action" == Y ]] || exit 0
build="$HOME/Library/Developer/Xcode/DerivedData/SoSoRemote-$team"
install_device() (
    set -e
    local udid=$1
    xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Release \
        -destination "platform=iOS,id=$udid" -derivedDataPath "$build" \
        -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
        "DEVELOPMENT_TEAM=$team" "OPENSCREENS_BUNDLE_ID=$bundle" CODE_SIGN_ENTITLEMENTS= \
        CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY='Apple Development' -quiet build
    app="$build/Build/Products/Release-iphoneos/OpenScreens.app"
    bash scripts/check-device-build.sh "$app"
    xcrun devicectl device install app --device "$udid" "$app"
)
failed=0
for udid in "${targets[@]}"; do
    echo "正在为 $udid 构建并安装"
    set +e
    install_device "$udid"
    result=$?
    set -e
    if (( result != 0 )); then
        echo "$udid 安装失败，请检查上方提示。"
        failed=$((failed + 1))
    else
        echo "$udid 安装成功"
    fi
done
echo "安装成功 $((${#targets[@]} - failed)) 台，失败 $failed 台。"
(( failed == 0 )) || exit 1
echo '请在设备上打开 OpenScreens。'
