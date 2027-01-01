#!/bin/bash
# Check what a user will actually receive, without starting their app or account.
set -euo pipefail
cd "$(dirname "$0")/.."
out=${1:?Provide the internet package directory}
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
trap 'if [[ -n "${mounted:-}" ]]; then hdiutil detach -quiet "$work/dmg" || exit 1; fi; rm -rf "$work"' EXIT
(cd "$out" && shasum -a 256 -c SHA256SUMS)
if [[ -f "$out/SoSoRemote-Android.apk" || -f "$out/打开两台 Android.command" ]]; then
    bash scripts/test-android-launcher.sh "$out"
    if [[ -n "${3:-}" || -n "${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}" ]]; then
        bash scripts/verify-android-preview.sh "$out/SoSoRemote-Android.apk" "${3:-}"
    fi
fi
hdiutil verify -quiet "$out/SoSoRemote-Mac.dmg"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/dmg" "$out/SoSoRemote-Mac.dmg"
mounted=1
app="$work/dmg/SoSoRemote Internet.app"
plist="$app/Contents/Info.plist"
read_value() { plutil -extract "$1" raw "$plist"; }
[[ "$(read_value CFBundleIdentifier)" == dev.pokyu.sosoremote.internet ]]
[[ "$(read_value SoSoRemoteDirectoryURL)" == https://remote.sosobase.com ]]
[[ "$(read_value CFBundleShortVersionString)" == "$(awk '/^MARKETING_VERSION = /{print $3}' Config/Base.xcconfig)" ]]
[[ "$(read_value CFBundleVersion)" == "$(awk '/^CURRENT_PROJECT_VERSION = /{print $3}' Config/Base.xcconfig)" ]]
[[ "$(readlink "$work/dmg/Applications")" == /Applications ]]
cmp "$work/dmg/快速开始.txt" docs/双Mac互联网部署.txt
test -z "$(find "$work/dmg" -iname '*.command' -o -iname '*.sqlite' -o -name 'lab.json')"
python3 scripts/check-mac-deployment.py "$app"
bash scripts/verify-internet-signing.sh "$app" "${2:-}"
echo "PASS: Mac $(read_value CFBundleShortVersionString) ($(read_value CFBundleVersion)), arm64 and x86_64, account service and quick start"
if [[ -f "$out/SoSoRemote-iPhone-iPad.zip" ]]; then
    archive="$out/SoSoRemote-iPhone-iPad.zip"
    unzip -tq "$archive"
    # Check Finder-compatible extraction and the macOS command-line unzip.
    ditto -x -k "$archive" "$work/finder"
    /usr/bin/unzip -q "$archive" -d "$work/shell"
    for method in finder shell; do
        tree="$work/$method/SoSoRemote"
        test -x "$tree/安装到iPhone或iPad.command"
        cmp "$tree/安装到iPhone或iPad.command" scripts/launch-ios-installer.command
        test -x "$tree/安装资源/安装到iPhone或iPad.command"
        test -d "$tree/安装资源/OpenScreens.xcodeproj"
        cmp "$tree/安装资源/docs/互联网版服务管理.txt" docs/互联网版服务管理.txt
        cmp "$tree/真机安装说明.md" 真机安装说明.md
    done
    python3 - "$archive" <<'PY'
from pathlib import Path
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    assert {name.split('/')[1] for name in z.namelist()} == {'安装资源','安装到iPhone或iPad.command','真机安装说明.md'}
    assert z.read('SoSoRemote/安装资源/账号服务.txt').decode().strip() == 'https://remote.sosobase.com'
    for name in ['安装到iPhone或iPad.command','真机安装说明.md','Config/Base.xcconfig','scripts/check-device-build.sh',
                 'Apps/Broadcast/Info.plist','Apps/Broadcast/SampleHandler.swift','Apps/iOS/Internet.entitlements',
                 'scripts/check-ios-broadcast.py','scripts/profile-covers.py']:
        assert z.read('SoSoRemote/安装资源/'+name) == Path(name).read_bytes()
    assert not any(name.endswith(('/lab.json','/accounts.sqlite','/Signing.xcconfig','.p12','.mobileprovision')) for name in z.namelist())
print("PASS: iPhone/iPad installer and bundled preset")
PY
fi
if [[ -f "$out/SoSoRemote-Simulator.zip" ]]; then
    archive="$out/SoSoRemote-Simulator.zip"
    unzip -tq "$archive"
    ditto -x -k "$archive" "$work/simulator"
    preview="$work/simulator/SoSoRemote-模拟器"
    binary="$preview/运行资源/SoSoRemote.app"
    sim_info="$binary/Info.plist"
    [[ "$(plutil -extract CFBundleIdentifier raw "$sim_info")" == dev.pokyu.sosoremote.internetpreview ]]
    [[ "$(plutil -extract CFBundleSupportedPlatforms.0 raw "$sim_info")" == iPhoneSimulator ]]
    for key in CFBundleShortVersionString CFBundleVersion SoSoRemoteDirectoryURL; do
        [[ "$(plutil -extract "$key" raw "$sim_info")" == "$(read_value "$key")" ]]
    done
    codesign --verify --strict --deep "$binary"
    xcrun lipo "$binary/OpenScreens" -verify_arch arm64
    /usr/bin/python3 scripts/check-ios-broadcast.py "$binary" simulator
    # Run each extracted launcher through the system Bash, including localized output.
    # Intercept Simulator operations so release validation never touches the user's devices.
    mkdir "$work/stubs"
    cat > "$work/stubs/xcrun" <<'STUB'
#!/bin/bash
set -eu
[[ "$1" == simctl ]] || exit 1
case "$2" in
    list)
        echo '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-5":[{"name":"iPhone 17","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17","isAvailable":true,"state":"Booted","udid":"phone"},{"name":"iPad Pro","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPad-Pro","isAvailable":true,"state":"Shutdown","udid":"tablet"}]}}' ;;
    get_app_container) exit 1 ;;
    bootstatus) [[ "$3" == "$EXPECTED" && "$4" == -b ]] ;;
    install) [[ "$3" == "$EXPECTED" && -x "$4/OpenScreens" ]] ;;
    launch) [[ "$3" == "$EXPECTED" && "$4" == dev.pokyu.sosoremote.internetpreview ]] && echo "launched-$3" ;;
    *) exit 1 ;;
esac
STUB
    printf '%s\n' '#!/bin/bash' '[[ "$4" == "$EXPECTED" ]]' > "$work/stubs/open"
    printf '%s\n' '#!/bin/bash' 'echo arm64' > "$work/stubs/uname"
    chmod +x "$work/stubs/"*
    for kind in iPhone iPad; do
        script="$preview/打开 $kind.command"
        test -x "$script"
        cmp "$script" scripts/launch-internet-simulator.command
        if [[ -d "$out/SoSoRemote-模拟器" ]]; then
            cmp "$script" "$out/SoSoRemote-模拟器/打开 $kind.command"
        fi
        bash -n "$script"
        if [[ "$kind" == iPhone ]]; then expected=phone; else expected=tablet; fi
        output=$(PATH="$work/stubs:$PATH" EXPECTED="$expected" LC_ALL=C.UTF-8 "$script")
        grep -Fq "正在打开 ${kind}。" <<< "$output"
        grep -Fxq "launched-$expected" <<< "$output"
    done
    test -z "$(find "$preview" -iname '*.sqlite' -o -name 'lab.json' -o -name '*.mobileprovision')"
    echo "PASS: simulator app signature, platform, version, account service and both launchers"
fi
