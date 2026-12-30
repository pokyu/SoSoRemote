#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:?Expected Apple silicon OpenScreens.app}
out=${2:?Expected new output folder}
url=${3:?Expected HTTPS account service URL}
python3 scripts/validate-directory.py "$url"
test ! -e "$out"
work=$(mktemp -d)
trap 'if mount | grep -Fq " on $work/mount "; then hdiutil detach "$work/mount" || exit 1; fi; rm -rf "$work"' EXIT
work=$(cd "$work" && pwd -P)
mkdir "$work/packages"
ios="$work/packages/SoSoRemote-iOS.zip"
mac="$work/packages/SoSoRemote-Mac.dmg"
scripts/package-ios-source.sh "$ios" "$url"
scripts/local-mac-dmg.sh "$app" "$mac" "$url"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/mount" "$mac"
bundle="$work/mount/SoSoRemote.app"
codesign --verify --strict --deep "$bundle"
test "$(plutil -extract SoSoRemoteDirectoryURL raw "$bundle/Contents/Info.plist")" = "$url"
python3 - "$ios" "$url" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as archive:
    assert archive.read('SoSoRemote/安装资源/账号服务.txt').decode().strip() == sys.argv[2]
PY
hdiutil detach -quiet "$work/mount"
mv "$work/packages" "$out"
echo "已核对 Mac、iPhone 和 iPad 的预设账号服务地址 $url"
