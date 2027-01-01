#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=${1:?output directory}
source_app=${2:?Release app}
mkdir -p "$out"
[[ ! -e "$out/SoSoRemote-Mac.dmg" ]] || { echo "目标目录已有 Mac 安装包，请使用新版本目录。" >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/SoSoRemote Internet.app"
ditto "$source_app" "$app"
info="$app/Contents/Info.plist"
[[ $(plutil -extract CFBundleIdentifier raw "$info") == dev.pokyu.sosoremote.internet ]]
# Reject single-architecture executables, dynamic libraries and nested helpers.
xcrun lipo "$app/Contents/MacOS/OpenScreens" -verify_arch arm64 x86_64
while IFS= read -r -d '' binary; do
    if [[ $(file -b "$binary") == *Mach-O* ]]; then
        xcrun lipo "$binary" -verify_arch arm64 x86_64 || {
            echo "Missing required architecture in $binary" >&2
            exit 1
        }
    fi
done < <(find "$app" -type f -print0)
python3 scripts/check-mac-deployment.py "$app"
python3 scripts/check-internet-entitlements.py "$app"
plutil -replace CFBundleDisplayName -string 'SoSoRemote Internet' "$info"
plutil -replace SUEnableAutomaticChecks -bool NO "$info"
plutil -replace SoSoRemoteDirectoryURL -string https://remote.sosobase.com "$info"
# Sign only after the final plist is in place. Xcode's intermediate signature
# must never become the identity of a delivered package.
[[ ! -e "$app/Contents/Frameworks/Sparkle.framework" ]] || {
    echo '请用 build-internet-universal.sh 构建互联网专用版本。' >&2
    exit 1
}
if [[ -n "${SOSO_SIGN_IDENTITY:-}" ]]; then
    [[ "$SOSO_SIGN_IDENTITY" != "-" ]] || { echo '拒绝临时签名。' >&2; exit 1; }
    codesign --force --options runtime --sign "$SOSO_SIGN_IDENTITY" "$app"
else
    profile="$HOME/Library/Application Support/SoSoRemoteSigning"
    [[ -x "$profile/personal-signing" && -s "$profile/personal.der" ]] || {
        echo '找不到原有自用签名，请检查 docs/自用签名.md。' >&2
        exit 1
    }
    # The local identity has no Apple team. Restore the matching Apple-signed
    # Swift runtime from Xcode, keeping library validation and hardened runtime.
    toolchain=$(dirname "$(xcrun --find swiftc)")/../lib
    slices() { xcrun dwarfdump --uuid "$1" | awk '/\((x86_64|arm64)\)/ {print $2,$3}' | sort; }
    for lib in "$app"/Contents/Frameworks/*.dylib; do
        [[ -f "$lib" ]] || continue
        found=
        for original in "$toolchain"/swift*/macosx/"$(basename "$lib")"; do
            [[ -f "$original" && "$(slices "$original")" == "$(slices "$lib")" ]] || continue
            codesign --verify --strict --all-architectures -R='anchor apple' "$original"
            xcrun lipo "$original" -verify_arch arm64 x86_64
            cp "$original" "$lib"
            found=1
            break
        done
        [[ -n "$found" ]] || { echo "找不到对应的 Apple 原签名运行库 $(basename "$lib")" >&2; exit 1; }
    done
    "$profile/personal-signing" sign "$app"
fi
bash scripts/verify-internet-signing.sh "$app"
ln -s /Applications "$work/Applications"
cp docs/双Mac互联网部署.txt "$work/快速开始.txt"
cp docs/双Mac互联网部署.txt "$out/快速开始.txt"
mkdir -p "$out/仅限服务器"
cp docs/互联网版服务管理.txt "$out/仅限服务器/"
cat >"$out/仅限服务器/生成注册邀请码.command" <<'SCRIPT'
#!/bin/bash
set -euo pipefail
if [[ ! -f "$HOME/Library/Application Support/SoSoRemoteServer/accounts.sqlite" ]]; then
    echo '请在安装了账号服务的 Mac 上生成邀请码。已有账号请直接在应用内登录。'
    exit 1
fi
cd "$HOME/Library/Application Support/SoSoRemoteServer"
echo '请在应用的「创建账号」页面填写以下一次性邀请码，有效期 24 小时。'
node=$(plutil -extract ProgramArguments.0 raw "$HOME/Library/LaunchAgents/dev.pokyu.sosoremote.server.plist")
DIRECTORY_DB=accounts.sqlite "$node" directory.mjs invite
SCRIPT
chmod 700 "$out/仅限服务器/生成注册邀请码.command"
hdiutil create -quiet -volname "SoSoRemote" -srcfolder "$work" -format UDZO "$out/SoSoRemote-Mac.dmg"
cd "$out"
hdiutil verify -quiet SoSoRemote-Mac.dmg
shasum -a 256 SoSoRemote-Mac.dmg >SHA256SUMS
