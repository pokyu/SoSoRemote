#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [[ $(uname -m) != arm64 || ! -d "$DEVELOPER_DIR/Applications/Simulator.app" ]]; then
    echo '此体验包需要 Apple 芯片 Mac 和 Xcode 26 的 iOS 模拟器。'
    exit 1
fi
product=SoSoRemote
bundle=dev.pokyu.sosoremote.internetpreview
app="运行资源/$product.app"
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" == "$bundle" ]]
codesign --verify --strict --deep "$app"
if [[ "$0" == *iPad.command ]]; then family=iPad; else family=iPhone; fi
id=$(xcrun simctl list devices available -j | /usr/bin/python3 -c '
import json,sys,re
family=sys.argv[1]
available=[]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    version=re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+)-(\d+)(?:-\d+)?",runtime)
    if not version or int(version[1])<26: continue
    for d in devices:
        if not d.get("isAvailable") or not d.get("deviceTypeIdentifier","").split(".")[-1].startswith(family+"-"): continue
        available.append((d["state"]=="Booted",int(version[1]),int(version[2]),"Pro" in d["name"],d["name"],d["udid"]))
if not available: sys.exit("请先在 Xcode 安装 iOS 26 或更新版本的 "+family+" 模拟器。")
print(max(available)[-1])' "$family")
echo "正在打开 ${family}。首次启动需要一点时间。"
xcrun simctl bootstatus "$id" -b >/dev/null
installed=$(xcrun simctl get_app_container "$id" "$bundle" app 2>/dev/null || true)
if [[ -z "$installed" ]] || ! cmp -s "$app/_CodeSignature/CodeResources" "$installed/_CodeSignature/CodeResources" || ! cmp -s "$app/OpenScreens" "$installed/OpenScreens"; then
    xcrun simctl install "$id" "$app"
fi
open "$DEVELOPER_DIR/Applications/Simulator.app" --args -CurrentDeviceUDID "$id"
xcrun simctl launch "$id" "$bundle"
echo '登录同一账号，在「手机协助」里选择设备，或在 Mac 卡片上点「进入桌面」。'
