#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:?Pass an accountdemo Debug simulator app}
dest=${2:?Pass a new output directory}
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")" = dev.pokyu.sosoremote.accountdemo
codesign --verify "$app"
runtime=$(command -v node)
test "$(node -p 'process.versions.node.split(".")[0]')" = 24
test "$(node -p process.arch)" = arm64
mkdir "$dest"
ditto "$app" "$dest/OpenScreens.app"
cp Service/{directory,demo-pair}.mjs "$dest/"
cp "$runtime" "$dest/node"
cp "$(dirname "$runtime")/../LICENSE" "$dest/Node-LICENSE.txt"
cp LICENSE "$dest/"
cat >"$dest/启动双端账号演示.command" <<'LAUNCH'
#!/bin/bash
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
exec ./node demo-pair.mjs
LAUNCH
chmod +x "$dest/启动双端账号演示.command"
ditto -c -k --sequesterRsrc --keepParent "$dest" "$dest.zip"
unzip -tq "$dest.zip"
