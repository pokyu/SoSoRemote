#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d); work=$(cd "$work" && pwd -P)
trap 'if [ -d "$work/volume" ]; then hdiutil detach "$work/volume" || exit 1; fi; rm -rf "$work"' EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$work/volume" "$1"
app="$work/Test Applications/SoSoRemote.app"
mkdir -p "$work/Test Applications"
ditto "$work/volume/SoSoRemote.app" "$app"
cmp Service/directory.mjs "$app/Contents/Resources/directory.mjs"
codesign --verify --deep --strict "$app"
plist="$app/Contents/Info.plist"
test "$(plutil -extract CFBundleDisplayName raw "$plist")" = SoSoRemote
test "$(plutil -extract CFBundleName raw "$plist")" = SoSoRemote
test "$(plutil -extract SUEnableAutomaticChecks raw "$plist")" = false
if plutil -extract SUFeedURL raw "$plist" >/dev/null 2>&1; then
    echo "Unexpected update feed in local build" >&2; exit 1
fi
test "$(readlink "$work/volume/Applications")" = /Applications
swiftc -swift-version 6 -target arm64-apple-macos15 Packages/OpenScreensKit/Sources/OpenScreensCore/Models/{AccountDirectory,DirectoryClient}.swift Packages/OpenScreensKit/Sources/OpenScreensUI/Library/LocalDirectory.swift Service/CheckHelper.swift -o "$work/check"
"$work/check" "$app" "$work/test data"
"$work/check" "$app" "$work/test data" --exit
sleep 1
if curl --noproxy '*' -s --max-time 2 http://127.0.0.1:8787/v1/devices >/dev/null; then
    echo 'Port still active' >&2; exit 1
fi
echo "Parent exit cleanup passed"
