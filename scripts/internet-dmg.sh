#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=${1:?output directory}
source_app=${2:?Release app}
mkdir -p "$out"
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
plutil -replace CFBundleDisplayName -string 'SoSoRemote Internet' "$info"
plutil -replace SUEnableAutomaticChecks -bool NO "$info"
plutil -replace SoSoRemoteDirectoryURL -string https://remote.sosobase.com "$info"
# Keep the configured signing identity when packaging subsequent updates.
# A missing requested certificate must fail rather than silently use ad hoc.
codesign --force --sign "${SOSO_SIGN_IDENTITY:--}" "$app"
codesign --verify --deep --strict "$app"
ln -s /Applications "$work/Applications"
cp docs/双Mac互联网部署.txt "$work/"
cp docs/双Mac互联网部署.txt "$out/"
cat >"$out/生成注册邀请码.command" <<'SCRIPT'
#!/bin/bash
set -euo pipefail
cd "$HOME/Library/Application Support/SoSoRemoteServer"
node=$(plutil -extract ProgramArguments.0 raw "$HOME/Library/LaunchAgents/dev.pokyu.sosoremote.server.plist")
DIRECTORY_DB=accounts.sqlite "$node" directory.mjs invite
SCRIPT
chmod 700 "$out/生成注册邀请码.command"
hdiutil create -quiet -volname "SoSoRemote Presence" -srcfolder "$work" -format UDZO "$out/SoSoRemote-Presence.dmg"
cd "$out"
hdiutil verify -quiet SoSoRemote-Presence.dmg
shasum -a 256 SoSoRemote-Presence.dmg >SHA256SUMS
