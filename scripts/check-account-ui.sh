#!/bin/bash
# Two dedicated simulators, in phone then tablet order. No production login.
set -euo pipefail
cd "$(dirname "$0")/.."
phone=${1:?iPhone simulator UDID required}
pad=${2:?iPad simulator UDID required}
work=$(mktemp -d)
bundle="dev.pokyu.accountcheck.run$(uuidgen | tr -d '-')"
echo "Test logs: $work"
DIRECTORY_DB="$work/db" node Service/directory.mjs > "$work/service.log" &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
for i in {1..100}; do
    grep -q '^Directory listening on 127.0.0.1:8787$' "$work/service.log" && break
    sleep .05
done
grep -q '^Directory listening on 127.0.0.1:8787$' "$work/service.log"
for id in "$phone" "$pad"; do
    kill -0 "$pid"
    xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug \
        -destination "platform=iOS Simulator,id=$id" -jobs 6 ARCHS=arm64 \
        OPENSCREENS_BUNDLE_ID="$bundle" -only-testing:'OpenScreens iOS UITests/LibraryUITests/testAccountDirectory' \
        test > "$work/$id.log" 2>&1
    grep 'testAccountDirectory.*passed (' "$work/$id.log"
    xcrun simctl uninstall "$id" "$bundle"
done
test "$(sqlite3 -readonly "$work/db" 'SELECT count(*) FROM devices')" = 0
