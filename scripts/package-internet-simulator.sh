#!/bin/bash
# Package the native simulator client. It has a separate bundle ID and no demo account.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:?Expected a built iOS simulator .app}
out=${2:?Expected the output directory}
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
check_value() { [[ "$(plutil -extract "$1" raw "$app/Info.plist")" == "$2" ]]; }
check_value CFBundleIdentifier dev.pokyu.sosoremote.internetpreview
check_value SoSoRemoteDirectoryURL https://remote.sosobase.com
check_value CFBundleSupportedPlatforms.0 iPhoneSimulator
check_value UIDeviceFamily.0 1
check_value UIDeviceFamily.1 2
xcrun lipo "$app/OpenScreens" -verify_arch arm64
codesign --verify --strict --deep "$app"
folder="$out/SoSoRemote-模拟器"
test ! -e "$folder"
mkdir -p "$folder/运行资源"
ditto "$app" "$folder/运行资源/SoSoRemote.app"
cat > "$folder/打开 iPhone.command" <<'LAUNCH'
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
LAUNCH
chmod +x "$folder/打开 iPhone.command"
cp -p "$folder/打开 iPhone.command" "$folder/打开 iPad.command"
cat > "$folder/先读我.txt" <<'DOC'
适用于已安装 Xcode 26 及 iOS 26 模拟器的 Apple 芯片 Mac。
解压后双击「打开 iPhone」或「打开 iPad」。首次启动需等待模拟器准备完成。
使用独立的模拟器应用，不含演示账号。登录与被控 Mac 相同的账号即可控制已授权的 Mac。
测试手机协助时，在 Android 安装同版本 APK，两端登录同一个账号并打开 App。
在「手机协助」点「请求操作」，由 Android 机主同意本次操作并完成系统授权。也可以点「查看屏幕」。
iPhone 与 iPad 的屏幕直播需要签名真机验证。模拟器可以作为控制端。
若控制当前 Mac，可能看见画面递归。推荐连接另一台 Mac 体验。
退出后可在模拟器中再次使用 SoSoRemote 图标。安装到真机请使用单独的 iPhone 和 iPad 安装工程。
DOC
ditto -c -k --keepParent "$folder" "$out/SoSoRemote-Simulator.zip"
unzip -tq "$out/SoSoRemote-Simulator.zip"
