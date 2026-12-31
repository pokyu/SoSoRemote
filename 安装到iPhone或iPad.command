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
settings="$HOME/Library/Application Support/SoSoRemote/Installer"
saved="$settings/last-install"
archives="$settings/Development-IPAs"
forget_install() {
    /usr/bin/python3 scripts/device-archive.py clear "$archives"
    rm -f "$saved"
}
if [[ ! -s "$work/targets" && -f "$saved" ]]; then
    echo '未找到配对的 iPhone 或 iPad。'
    read -r -p '输入 d 清除本机安装记录，其他输入退出：' choice
    if [[ "$choice" == d ]]; then
        forget_install
        echo '已清除本机安装记录。'
        exit 0
    fi
    exit 1
fi
if [[ ! -s "$work/targets" ]]; then echo '未找到配对的 iPhone 或 iPad。请在 Xcode 的 Devices and Simulators 确认设备可用。'; exit 1; fi
cat -n "$work/targets"
repeat=0
subset=0
if [[ -f "$saved" ]]; then
    echo '输入 r 更新上次全部设备，输入 r 加当前序号（如 r 2）只更新指定的已保存设备，输入 d 删除记录。'
fi
echo '输入 a 选择全部已配对设备。只有一台时可直接回车。'
read -r -a numbers -p '输入设备序号，多台用空格分隔（例如 1 2）：'
if [[ ${#numbers[@]} == 0 && $(awk 'END { print NR }' "$work/targets") == 1 ]]; then numbers=(1); fi
if [[ ${#numbers[@]} == 1 && ${numbers[0]} == a ]]; then
    numbers=()
    while IFS= read -r index; do numbers+=("$index"); done < <(awk '{ print NR }' "$work/targets")
fi
[[ ${#numbers[@]} -gt 0 ]] || exit 1
if [[ ${#numbers[@]} == 1 && ${numbers[0]} == d ]]; then
    forget_install
    echo '已清除本机安装记录。'
    exit 0
fi
if [[ ${numbers[0]} == r ]]; then
    [[ -f "$saved" ]] || { echo '没有保存过安装记录。'; exit 1; }
    repeat=1
    if (( ${#numbers[@]} > 1 )); then
        subset=1
        numbers=("${numbers[@]:1}")
    else
        numbers=()
    fi
    {
        IFS= read -r team
        IFS= read -r directory
        while IFS= read -r id; do
            [[ "$id" =~ ^[A-Fa-f0-9-]+$ ]] || exit 1
            if (( subset )); then
                echo "$id" >> "$work/remembered"
                continue
            fi
            index=$(awk -v id="$id" '("id" $1)==("id" id) {print NR; exit}' "$work/targets")
            [[ -n "$index" ]] || { echo "上次选择的设备 $id 未配对或不可用，请重新选择。"; exit 1; }
            numbers+=("$index")
        done
    } < "$saved"
    [[ ${#numbers[@]} -gt 0 ]] || exit 1
    if [[ -n "${DEVELOPMENT_TEAM:-}" && "$DEVELOPMENT_TEAM" != "$team" ]]; then
        echo '开发团队已变化，请重新选择设备和团队。'; exit 1
    fi
fi
targets=()
echo '本次安装设备'
for number in "${numbers[@]}"; do
    [[ "$number" =~ ^[1-9][0-9]*$ ]] || { echo '设备序号格式不正确'; exit 1; }
    line=$(awk -v n="$number" 'NR==n' "$work/targets")
    udid=${line%% *}
    [[ "$udid" =~ ^[A-Fa-f0-9-]+$ ]] || { echo "未找到序号 $number"; exit 1; }
    if (( subset )) && ! grep -Fxq -- "$udid" "$work/remembered" 2>/dev/null; then
        echo "序号 $number 对应的设备未保存在上次记录中，请手动选择设备。"
        exit 1
    fi
    if grep -Fxq -- "$udid" "$work/selected" 2>/dev/null; then continue; fi
    echo "$udid" >> "$work/selected"
    targets+=("$udid")
    printf '  %s\n' "$line"
done
if (( !repeat )); then
    team=${DEVELOPMENT_TEAM:-}
    if [[ -z "$team" ]]; then
        /usr/bin/python3 scripts/development-teams.py > "$work/teams"
        count=$(awk 'END { print NR }' "$work/teams")
        if (( count == 1 )); then
            detected=$(cat "$work/teams")
            read -r -p "已识别开发团队 ${detected}，回车使用或输入其他 Team ID：" team
            team=${team:-$detected}
        elif (( count > 1 )); then
            echo '可用的 Apple 开发团队'
            cat -n "$work/teams"
            read -r -p '选择团队序号，或输入其他 10 位 Team ID：' team
            if [[ "$team" =~ ^[1-9][0-9]{0,8}$ ]]; then
                team=$(awk -v n="$team" 'NR==n {print; exit}' "$work/teams")
            fi
        else
            read -r -p '未检测到可用的开发签名，请输入 Apple 开发团队 Team ID（10 位）：' team
        fi
    fi
fi
[[ "$team" =~ ^[0-9A-Z]{10}$ ]] || { echo 'Team ID 格式不正确'; exit 1; }
internet="https://remote.sosobase.com"
preset="$internet"
if [[ -f 账号服务.txt ]]; then
    preset=$(cat 账号服务.txt)
    /usr/bin/python3 scripts/validate-directory.py "$preset"
    case "$(printf '%s' "$preset" | tr '[:upper:]' '[:lower:]')" in
        "$internet"|"$internet/"|"$internet:443"|"$internet:443/") preset=$internet ;;
    esac
fi
if (( repeat )); then
    if [[ -f 账号服务.txt || "${SOSOREMOTE_CHOOSE_SERVICE:-0}" != 1 ]]; then
        if [[ "$directory" != "$preset" ]]; then
            echo '安装包预设服务已变化，请重新选择设备并核对账号服务。'; exit 1
        fi
    fi
elif [[ "$preset" == "$internet" && "${SOSOREMOTE_CHOOSE_SERVICE:-0}" != 1 ]]; then
    directory=$internet
    echo '互联网版已就绪，登录后会自动添加设备。'
elif [[ -f 账号服务.txt ]]; then
    echo "此安装包预设账号服务为 $preset"
    read -r -p '请核对地址，回车使用预设，也可输入其他 HTTPS 地址：' directory
    directory=${directory:-$preset}
else
    read -r -p '自定义 HTTPS 账号服务地址（留空使用旧版设备库）：' directory
fi
if [[ -n "$directory" ]]; then
    /usr/bin/python3 scripts/validate-directory.py "$directory"
    echo "所选设备将预填账号服务地址 ${directory}，确认后将从 Mac 检查服务是否可用。"
fi
bundle="dev.pokyu.sosoremote.t$team"
echo "将使用 $team 自动签名，按需向 Apple 注册设备并安装 ${bundle}。此版本不启用 iCloud 同步。"
if (( subset )); then
    echo '本次只更新所选设备，保留原来的设备清单和签名包。'
    read -r -p '继续安装？[y 安装 / N 取消] ' action
    [[ "$action" != [sS] ]] || { echo '如需替换保存的设备清单，请手动选择设备。'; exit 1; }
    [[ "$action" == [yY] ]] || exit 0
else
    echo '输入 s 安装并在全部成功后将设备标识、团队、服务地址和签名 IPA 保存在此 Mac，供下次更新。'
    read -r -p '继续安装？[y 仅安装 / s 安装并记住 / N 取消] ' action
    [[ "$action" == [yYsS] ]] || exit 0
fi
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
key=""
if (( repeat )) || [[ "$action" == [sS] ]]; then
    key=$(/usr/bin/python3 scripts/device-archive.py key "$team" "$directory") || key=""
fi
mkdir "$work/packages"
profile_covers() {
    security cms -D -i "$1/embedded.mobileprovision" 2>/dev/null |
        /usr/bin/python3 scripts/profile-covers.py "$team" "$bundle" "$2" || return 1
    security cms -D -i "$1/PlugIns/SoSoBroadcast.appex/embedded.mobileprovision" 2>/dev/null |
        /usr/bin/python3 scripts/profile-covers.py "$team" "$bundle.broadcast" "$2"
}
install_verified() {
    local candidate=$1 device=$2
    xcrun devicectl device install app --device "$device" "$candidate" || return 1
    if [[ "$action" == [sS] && -n "$key" ]]; then
        /usr/bin/python3 scripts/device-archive.py pack "$candidate" "$work/packages/$device.ipa" ||
            echo "设备安装成功，未能保存 IPA。"
    fi
    return 0
}
install_device() (
    set -e
    local udid=$1
    local cached="$work/$udid/Payload/OpenScreens.app"
    if (( repeat )) && [[ -n "$key" && -f "$archives/$udid.ipa" && -f "$archives/source" ]] &&
        [[ "$(cat "$archives/source")" == "$key" ]]; then
        if /usr/bin/python3 scripts/device-archive.py extract "$archives/$udid.ipa" "$work/$udid" &&
            profile_covers "$cached" "$udid" &&
            bash scripts/check-device-build.sh "$cached" signed "$directory" "$bundle" &&
            install_verified "$cached" "$udid"; then
            echo "已从本机签名 IPA 重装，无需编译。"
            exit 0
        fi
        echo "本机 IPA 不可用，正在检查本次构建。"
    fi
    if [[ -f "$work/verified" ]] && profile_covers "$app" "$udid"; then
        echo "签名已覆盖此设备，复用本次构建。"
        if bash scripts/check-device-build.sh "$app" signed "$directory" "$bundle" &&
            install_verified "$app" "$udid"; then
            exit 0
        fi
        echo "复用未成功，正在为此设备重新构建。"
    fi
    rm -f "$work/verified"
    xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Release \
        -destination "platform=iOS,id=$udid" -derivedDataPath "$build" \
        -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
        "SOSOREMOTE_DIRECTORY_URL=$directory" "DEVELOPMENT_TEAM=$team" "OPENSCREENS_BUNDLE_ID=$bundle" SOSO_IOS_ENTITLEMENTS=Apps/iOS/Internet.entitlements \
        CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY='Apple Development' -quiet build
    bash scripts/check-device-build.sh "$app" signed "$directory" "$bundle"
    touch "$work/verified"
    install_verified "$app" "$udid"
)
pending=("${targets[@]}")
while true; do
    failed=()
    for udid in "${pending[@]}"; do
        label=$(awk -v id="$udid" '$1 == id {print; exit}' "$work/targets")
        echo "正在为 $label 准备安装"
        # Keep errexit active inside the build subshell even when one device fails.
        set +e
        install_device "$udid"
        result=$?
        set -e
        if (( result != 0 )); then
            echo "$label 安装失败，请检查上方提示。"
            failed+=("$udid")
        else
            echo "$label 安装成功"
        fi
    done
    echo "安装成功 $((${#targets[@]} - ${#failed[@]})) 台，失败 ${#failed[@]} 台。"
    (( ${#failed[@]} )) || break
    echo '请确认失败设备已解锁、连接并信任此 Mac，或检查 Xcode 签名提示。'
    read -r -p '只重试失败设备？[y/N] ' retry || exit 1
    [[ "$retry" == [yY] ]] || exit 1
    pending=("${failed[@]}")
done
if [[ "$action" == [sS] ]]; then
    if ! (
        umask 077
        mkdir -p "$settings" || exit 1
        tmp=$(mktemp "$settings/install.XXXXXX") || exit 1
        trap 'rm -f "$tmp"' EXIT
        printf '%s\n' "$team" "$directory" "${targets[@]}" > "$tmp" && mv -f "$tmp" "$saved"
    ); then
        echo '安装已完成，但未能保存安装记录。'
    else
        echo '已保存。下次选择设备时输入 r 即可复用。'
        if [[ -n "$key" ]] && [[ "$key" == "$(/usr/bin/python3 scripts/device-archive.py key "$team" "$directory")" ]] &&
            printf '%s\n' "$key" > "$work/packages/source" &&
            /usr/bin/python3 scripts/device-archive.py save "$work/packages" "$archives"; then
            echo "开发版安装包目录 $archives"
        else
            echo '未更新签名 IPA，下次将重新检查。'
        fi
    fi
fi
if [[ "$directory" == "$internet" ]]; then
    echo '打开 SoSoRemote，登录和 Mac 相同的账号。请在被控 Mac 的本机卡片上点「启用远控」，再在手机或平板点「进入桌面」。'
else
    echo '请在设备上打开 SoSoRemote。'
fi
