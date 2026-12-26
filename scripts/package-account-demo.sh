#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:?Pass an accountdemo Debug simulator app}
dest=${2:?Pass a new output directory}
bundle=dev.pokyu.sosoremote.accountdemo
label=双端
if [[ "${3:-}" == --shared ]]; then
    bundle=dev.pokyu.sosoremote.desk
    label=共享桌面
elif [[ -n "${3:-}" ]]; then
    test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$3/Contents/Info.plist")" = dev.pokyu.sosoremote.triomac
    codesign --verify "$3"
    bundle=dev.pokyu.sosoremote.trio
    label=三端
fi
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")" = "$bundle"
codesign --verify "$app"
runtime=$(command -v node)
test "$(node -p 'process.versions.node.split(".")[0]')" = 24
test "$(node -p process.arch)" = arm64
mkdir "$dest"
ditto "$app" "$dest/OpenScreens.app"
if [[ "$label" == 三端 ]]; then ditto "$3" "$dest/MacDemo.app"; fi
if [[ "$label" == 共享桌面 ]]; then
    swiftc -O -swift-version 6 Packages/OpenScreensKit/Sources/RFBTestServer/RFBTestServer.swift \
        Service/SharedDesk.swift -o "$dest/SharedDesk"
    python3 scripts/check-shared-desk.py "$dest/SharedDesk"
fi
cp Service/{directory,demo-pair}.mjs "$dest/"
cp "$runtime" "$dest/node"
cp "$(dirname "$runtime")/../LICENSE" "$dest/Node-LICENSE.txt"
cp LICENSE "$dest/"
cat >"$dest/启动${label}账号演示.command" <<'LAUNCH'
#!/bin/bash
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [[ -x SharedDesk ]]; then exec ./node demo-pair.mjs OpenScreens.app --shared; fi
if [[ -d MacDemo.app ]]; then exec ./node demo-pair.mjs OpenScreens.app MacDemo.app; fi
exec ./node demo-pair.mjs
LAUNCH
chmod +x "$dest/启动${label}账号演示.command"
ditto -c -k --sequesterRsrc --keepParent "$dest" "$dest.zip"
unzip -tq "$dest.zip"
