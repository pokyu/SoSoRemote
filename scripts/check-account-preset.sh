#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
phone=${1:?iPhone simulator ID required}
pad=${2:?iPad simulator ID required}
bundle="dev.pokyu.presetcheck.run$(uuidgen | tr -d '-')"
work=$(mktemp -d)
env -i PATH="$PATH" DIRECTORY_DB="$work/db" TEST_RECOVERY=1 node scripts/account-ui-service.mjs > "$work/service.log" &
pid=$!
cleanup() {
    kill "$pid" 2>/dev/null || true
    wait "$pid" || true
    for id in "$phone" "$pad"; do xcrun simctl uninstall "$id" "$bundle" >/dev/null 2>&1 || true; done
    rm -rf "$work"
}
trap cleanup EXIT
for i in {1..100}; do
    grep -q '^Directory listening on 127.0.0.1:8787$' "$work/service.log" && break
    sleep 0.05
done
grep -q '^Directory listening on 127.0.0.1:8787$' "$work/service.log"
for id in "$phone" "$pad"; do
    xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug \
        -destination "platform=iOS Simulator,id=$id" -jobs 6 ARCHS=arm64 \
        OPENSCREENS_BUNDLE_ID="$bundle" SOSOREMOTE_DIRECTORY_URL=https://sosoremote.tmuly.com \
        -only-testing:"OpenScreens iOS UITests/LibraryUITests/testAccountPreset" test
done
test "$(sqlite3 -readonly "$work/db" 'SELECT count(*) FROM devices')" = 3
test "$(sqlite3 -readonly "$work/db" 'SELECT count(DISTINCT owner) FROM devices')" = 1
test "$(grep -c '^Immediate recovery$' "$work/service.log")" = 2
echo 'Three devices on one local account passed'
