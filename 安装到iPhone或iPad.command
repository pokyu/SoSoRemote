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
read -r -p '可信 HTTPS 账号服务地址（留空后在 App 填写）：' directory
if [[ -n "$directory" ]]; then
    /usr/bin/python3 - "$directory" <<'VALIDATE'
import re, sys
from urllib.parse import urlsplit
value = sys.argv[1]
try:
    url = urlsplit(value)
    valid = (re.fullmatch(r'https://[a-zA-Z0-9.-]+(?::[0-9]+)?(?:/[a-zA-Z0-9._/-]*)?', value)
             and url.hostname and url.hostname not in ('localhost', 'localhost.')
             and not url.hostname.startswith('127.') and url.port != 0
             and all(re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', part)
                     for part in url.hostname.split('.')))
except ValueError:
    valid = False
if not valid:
    sys.exit('请填写有效的 HTTPS 服务地址，不要包含密码、参数、片段或本机回环地址。')
VALIDATE
    echo "所选设备将预填账号服务地址 ${directory}，确认后将从 Mac 检查服务是否可用。"
fi
bundle="dev.pokyu.sosoremote.t$team"
echo "将使用 $team 自动签名，按需向 Apple 注册设备并安装 ${bundle}。此版本不启用 iCloud 同步。"
read -r -p '继续安装？[y/N] ' action
[[ "$action" == y || "$action" == Y ]] || exit 0
if [[ -n "$directory" ]]; then
    status=$(curl -q --silent --show-error --proto '=https' --connect-timeout 4 --max-time 8 \
        --max-filesize 65536 --output "$work/status.json" --write-out '%{http_code}' \
        "${directory%/}/v1/status") || status=000
    if [[ "$status" == 200 ]] && /usr/bin/python3 - "$work/status.json" <<'CHECK'
import json, sys
try:
    with open(sys.argv[1], "rb") as stream:
        body = json.loads(stream.read(65537))
    ok = (isinstance(body, dict) and body.get("service") == "SoSoRemote-Directory"
          and type(body.get("api")) is int and body["api"] == 1)
except (OSError, ValueError, RecursionError):
    ok = False
sys.exit(0 if ok else 1)
CHECK
    then
        echo 'Mac 已连接账号服务，请确保移动设备也能访问。'
    else
        echo "未能确认账号服务（HTTP ${status}）。请检查网络、证书和服务地址。"
        read -r -p '保留此地址并继续安装？[y/N] ' proceed || exit 1
        [[ "$proceed" == y || "$proceed" == Y ]] || exit 1
    fi
fi
build="$HOME/Library/Developer/Xcode/DerivedData/SoSoRemote-$team"
app="$build/Build/Products/Release-iphoneos/OpenScreens.app"
can_reuse() {
    [[ -f "$work/verified" ]] || return 1
    security cms -D -i "$app/embedded.mobileprovision" 2>/dev/null |
        /usr/bin/python3 scripts/profile-covers.py "$team" "$bundle" "$1"
}
install_device() (
    set -e
    local udid=$1
    if can_reuse "$udid"; then
        echo "签名已覆盖此设备，复用本次构建。"
        if bash scripts/check-device-build.sh "$app" signed "$directory" "$bundle" &&
            xcrun devicectl device install app --device "$udid" "$app"; then
            exit 0
        fi
        echo "复用未成功，正在为此设备重新构建。"
    fi
    rm -f "$work/verified"
    xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Release \
        -destination "platform=iOS,id=$udid" -derivedDataPath "$build" \
        -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
        "SOSOREMOTE_DIRECTORY_URL=$directory" "DEVELOPMENT_TEAM=$team" "OPENSCREENS_BUNDLE_ID=$bundle" CODE_SIGN_ENTITLEMENTS= \
        CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY='Apple Development' -quiet build
    bash scripts/check-device-build.sh "$app" signed "$directory" "$bundle"
    touch "$work/verified"
    xcrun devicectl device install app --device "$udid" "$app"
)
failed=0
for udid in "${targets[@]}"; do
    echo "正在为 $udid 准备安装"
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
