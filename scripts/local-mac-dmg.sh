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
app="$root/SoSoRemote.app"
mkdir -p "$root"
ditto "$source_app" "$app"
mkdir -p "$app/Contents/Helpers"
cp "$runtime" "$app/Contents/Helpers/node"
cp "$license" "$app/Contents/Resources/Node-LICENSE.txt"
cp Service/directory.mjs "$app/Contents/Resources/"
plutil -replace CFBundleDisplayName -string SoSoRemote "$app/Contents/Info.plist"
plutil -replace SUEnableAutomaticChecks -bool NO "$app/Contents/Info.plist"
codesign --force --sign - "$app/Contents/Helpers/node"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
ln -s /Applications "$root/Applications"
cat >"$root/使用说明.txt" <<'TXT'
SoSoRemote 本机开发版 · Apple 芯片 · macOS 15 及以上
拖入 Applications 后打开。此开发版未经公证，部分界面沿用 OpenScreens 名称。
点击工具栏人像 → 启动本地服务 → 等待运行中 → 创建账号。仅使用测试密码。
本机与同一台 Mac 的模拟器可用默认地址。退出应用后服务停止，重开需重新启动。
其他设备需使用独立的 HTTPS 账号服务。本地服务不向局域网或公网开放。
测试数据位于 ~/Library/Application Support/dev.pokyu.sosoremote/directory.sqlite
TXT
hdiutil create -quiet -volname SoSoRemote -srcfolder "$root" -format UDZO "$destination"
hdiutil verify -quiet "$destination"
