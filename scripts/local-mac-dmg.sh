#!/bin/bash
# Local Apple silicon test package. Never upload this ad-hoc build for distribution.
set -euo pipefail
cd "$(dirname "$0")/.."
source_app=${1:?Expected path to built OpenScreens.app}
destination=${2:?Expected output .dmg path}
runtime=$(command -v node)
test "$(node -p 'process.versions.node.split(".")[0]')" = 24
test "$(node -p process.arch)" = arm64
license=$(dirname "$runtime")/../LICENSE
grep -q 'Node.js' "$license"
if otool -L "$runtime" | tail -n +2 | grep -Ev '^[[:space:]]+/(System/Library/|usr/lib/)' ; then
    echo "Node requires non-system libraries" >&2; exit 1
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root="$work/image"
name=SoSoRemote
if [[ $(plutil -extract CFBundleIdentifier raw "$source_app/Contents/Info.plist") == dev.pokyu.sosoremote.lan ]]; then
    name="SoSoRemote LAN"
fi
app="$root/$name.app"
mkdir -p "$root"
ditto "$source_app" "$app"
# The embedded runtime ships only for arm64. Thin the staged executable
# before signing, leaving Xcode's build products untouched.
binary="$app/Contents/MacOS/OpenScreens"
xcrun lipo "$binary" -verify_arch arm64
if [[ $(xcrun lipo "$binary" -archs) != arm64 ]]; then
    xcrun lipo "$binary" -thin arm64 -output "$work/arm64"
    mv "$work/arm64" "$binary"
fi
test -x "$binary"
mkdir -p "$app/Contents/Helpers"
cp "$runtime" "$app/Contents/Helpers/node"
cp "$license" "$app/Contents/Resources/Node-LICENSE.txt"
if [[ "$name" == "SoSoRemote LAN" ]]; then
    mkdir -p "$app/Contents/Resources/LAN"
    cp Service/{directory,lan}.mjs "$app/Contents/Resources/LAN/"
    plutil -replace CFBundleName -string "$name" "$app/Contents/Info.plist"
else
    cp Service/directory.mjs "$app/Contents/Resources/"
fi
plutil -replace CFBundleDisplayName -string "$name" "$app/Contents/Info.plist"
plutil -replace SUEnableAutomaticChecks -bool NO "$app/Contents/Info.plist"
directory=${3:-$(plutil -extract SoSoRemoteDirectoryURL raw "$app/Contents/Info.plist" 2>/dev/null || true)}
if [[ -n "$directory" ]]; then
    python3 scripts/validate-directory.py "$directory"
    plutil -replace SoSoRemoteDirectoryURL -string "$directory" "$app/Contents/Info.plist"
fi
codesign --force --sign - "$app/Contents/Helpers/node"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
ln -s /Applications "$root/Applications"
cat >"$root/使用说明.txt" <<'TXT'
SoSoRemote 本机开发版 · Apple 芯片 · macOS 15 及以上
拖入 Applications 后打开。此开发版未经公证，部分界面沿用 OpenScreens 名称。
点击工具栏人像，用默认地址注册或登录。设备会自动加入账号。仅使用测试密码。
本机与同一台 Mac 的模拟器可用默认地址。退出应用后服务停止，恢复登录时自动启动。
其他设备需使用独立的 HTTPS 账号服务。本地服务不向局域网或公网开放。
测试数据位于 ~/Library/Application Support/dev.pokyu.sosoremote/directory.sqlite
TXT
if [[ -n "$directory" ]]; then
    sed -i '' '/^点击工具栏人像/,$d' "$root/使用说明.txt"
    printf '点击工具栏人像。请在三端核对预设账号服务 %s，确认服务已上线再使用同一账号登录。\n' "$directory" >> "$root/使用说明.txt"
    cat >>"$root/使用说明.txt" <<'LOCAL'
仅在本机体验时，点“使用本机服务”，再创建测试账号。登录时将自动启动服务。
本机服务只供这台 Mac 与本机模拟器使用。账号与预设服务相互独立，请勿使用常用密码。
切回预设服务请先退出本机账号。切换地址会清空密码和邀请码。
LOCAL
fi
if [[ "$name" == "SoSoRemote LAN" ]]; then
    cp docs/双Mac部署.txt "$root/使用说明.txt"
    bash scripts/check-lan.sh "$app/Contents/Helpers/node" "$app/Contents/Resources/LAN/lan.mjs"
fi
hdiutil create -quiet -volname "$name" -srcfolder "$root" -format UDZO "$destination"
hdiutil verify -quiet "$destination"
