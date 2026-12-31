#!/bin/bash
# Use only the two dedicated emulator profiles prepared on this development Mac.
# Never grant permissions or install on hardware, unrelated AVDs or a reused port.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
apk="$PWD/SoSoRemote-Android.apk"
tools="$HOME/Library/Caches/SoSoRemoteDev"
export ANDROID_HOME="$tools/android"
export ANDROID_USER_HOME="$tools/android-prefs"
export ANDROID_AVD_HOME="$tools/avd"
adb="$ANDROID_HOME/platform-tools/adb"
emulator="$ANDROID_HOME/emulator/emulator"
fail() { echo "$*" >&2; exit 1; }
[[ -r "$apk" ]] || fail '请把此脚本和 SoSoRemote-Android.apk 放在同一文件夹。'
[[ "$(uname -m)" == arm64 && -x "$adb" && -x "$emulator" ]] ||
    fail '这个启动器需要本机配置好的 Apple 芯片 Mac 和 Android 开发工具。其他设备可直接使用 APK。'
for n in 1 2; do
    [[ -f "$ANDROID_AVD_HOME/SoSoPhone$n.ini" ]] || fail "未找到专用 Android 模拟器 SoSoPhone$n。"
done

# Follow an existing local macOS web proxy, if enabled. Never change system
# preferences, pass credentials or select an external proxy in this script.
proxy=$(/usr/sbin/scutil --proxy | awk '
    $1=="HTTPEnable" {enabled=$3}
    $1=="HTTPProxy" {host=$3}
    $1=="HTTPPort" {port=$3}
    END {if (enabled==1 && (host=="127.0.0.1" || host=="localhost") &&
            port ~ /^[0-9]+$/ && port>0 && port<65536) print "http://127.0.0.1:" port}')
"$adb" start-server
profile() { "$adb" -s "$1" emu avd name 2>/dev/null | tr -d '\r' | head -1; }
expected_profile() { [[ "$(profile "$1" || true)" == "$2" ]] || fail "模拟器名称不匹配，已停止安装。"; }
# Both prepared emulators reset their position to (100, 100) on exit.
# Only move a closed profile at that default. Leave custom positions alone.
screen=$(/usr/bin/osascript -l JavaScript -e '
    ObjC.import("AppKit");
    var s = $.NSScreen.screens.firstObject, v = s.visibleFrame;
    [Math.floor(v.origin.x), Math.ceil(s.frame.size.height-v.origin.y-v.size.height),
     Math.floor(v.size.width), Math.floor(v.size.height)].join(" ")
' 2>/dev/null || true)
place_window() {
    local dir="$ANDROID_AVD_HOME/$1.avd" n="$2" left top width height x y
    local prefs="$dir/emulator-user.ini"
    [[ "$screen" =~ ^[0-9]+\ [0-9]+\ [0-9]+\ [0-9]+$ ]] || return 0
    read -r left top width height <<<"$screen"
    [[ "$width" -ge 980 && ! -L "$dir" && ! -e "$dir/hardware-qemu.ini.lock" ]] || return 0
    [[ -f "$prefs" && ! -L "$prefs" ]] || return 0
    grep -qx 'window\.x = 100' "$prefs" && grep -qx 'window\.y = 100' "$prefs" || return 0
    # These 720 x 1440 profiles occupy 402 points plus a 54-point toolbar.
    x=$(( left + (width - 974)/2 + (n-1)*518 ))
    y=$(( top + (height > 922 ? (height - 922)/2 : 0) ))
    sed -i '' -e "s/^window\\.x = 100$/window.x = $x/" -e "s/^window\\.y = 100$/window.y = $y/" "$prefs"
}
started=0
for n in 1 2; do
    port=$((5562 + 2*n))
    serial=emulator-$port
    name=SoSoPhone$n
    if "$adb" devices | awk -v id="$serial" '$1==id {found=1} END{exit !found}'; then
        expected_profile "$serial" "$name"
    else
        echo "正在打开第 $n 台 Android 模拟器…"
        place_window "$name" "$n" || echo "请手动把两个窗口移到屏幕两边。"
        args=(-avd "$name" -port "$port" -no-boot-anim -no-snapshot -no-audio
              -gpu swiftshader -cores 2 -memory 2290 -no-metrics)
        if [[ -n "$proxy" ]]; then args+=(-http-proxy "$proxy"); fi
        nohup "$emulator" "${args[@]}" </dev/null >"$tools/$name.log" 2>&1 &
        pid=$!
        started=1
        for attempt in {1..150}; do
            if [[ "$("$adb" -s "$serial" get-state 2>/dev/null || true)" == device ]]; then break; fi
            kill -0 "$pid" 2>/dev/null || fail "启动失败，请查看 $tools/$name.log"
            sleep 1
        done
        expected_profile "$serial" "$name"
    fi
    ready=false
    for attempt in {1..150}; do
        if [[ "$("$adb" -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)" == 1 ]]; then
            ready=true
            break
        fi
        sleep 1
    done
    [[ "$ready" == true ]] || fail "$name 启动超时。可稍后重新打开启动器。"
    expected_profile "$serial" "$name"
    package=dev.pokyu.sosoremote
    installed=$("$adb" -s "$serial" shell pm path "$package" | head -1 | sed -e 's/^package://' -e 's/\r//' || true)
    if [[ -n "$installed" && ! "$installed" =~ ^/data/app/[a-zA-Z0-9_~+=/-]+/dev\.pokyu\.sosoremote-[a-zA-Z0-9_~+=-]+/base\.apk$ ]]; then
        fail "$name 的应用路径不符合预期，已停止安装。"
    fi
    if [[ -z "$installed" ]] || ! "$adb" -s "$serial" exec-out cat "$installed" | cmp -s - "$apk"; then
        "$adb" -s "$serial" install -r "$apk" || fail "$name 安装失败，已保留现有数据。"
    fi
    expected_profile "$serial" "$name"
    result=$("$adb" -s "$serial" shell am start -W -n "$package/.MainActivity" 2>&1) ||
        fail "无法启动 $name 中的 SoSoRemote。"
    [[ "$result" == *'Status: ok'* ]] || fail "启动超时，请在 $name 中点 SoSoRemote 图标。"
    echo "$name 已就绪"
done
echo '两台手机登录同一账号，选择对方，点「请求操作」或「查看屏幕」。两台型号相同时，可在账号页修改设备名。'
echo '模拟器会保留本机登录。用完请退出账号，然后关闭模拟器窗口。'
if [[ "$started" == 1 ]]; then
    echo '使用期间请保留此终端窗口。模拟器全部关闭后会自动结束。'
    wait
fi
