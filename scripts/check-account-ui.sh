#!/bin/bash
# Two dedicated simulators, in phone then tablet order. No production login.
set -euo pipefail
cd "$(dirname "$0")/.."
phone=${1:?iPhone simulator UDID required}
pad=${2:?iPad simulator UDID required}
work=$(mktemp -d)
bundle="dev.pokyu.accountcheck.run$(uuidgen | tr -d '-')"
echo "Test logs: $work"
DIRECTORY_DB="$work/db" node scripts/account-ui-service.mjs > "$work/service.log" &
pid=$!
cleanup() {
    if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi
    for target in "$phone" "$pad"; do xcrun simctl uninstall "$target" "$bundle" >/dev/null 2>&1 || true; done
}
trap cleanup EXIT
for i in {1..100}; do
    grep -q '^Directory listening on 127.0.0.1:8787$' "$work/service.log" && break
    sleep .05
done
grep -q '^Directory listening on 127.0.0.1:8787$' "$work/service.log"
run_case() {
    local id=$1 name=$2
    xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug \
        -destination "platform=iOS Simulator,id=$id" -jobs 6 ARCHS=arm64 \
        OPENSCREENS_BUNDLE_ID="$bundle" -only-testing:"OpenScreens iOS UITests/LibraryUITests/$name" \
        test > "$work/$id-$name.log" 2>&1
    if [[ "$name" == testAccountDirectory ]]; then
        grep -E "Authorized transport recovery:|Desktop disconnect after removal" "$work/$id-$name.log"
    fi
    grep "$name.*passed (" "$work/$id-$name.log"
}
run_case "$phone" testAccountDirectory
run_case "$pad" testAccountDirectory
test "$(grep -c '^Lookup cancelled$' "$work/service.log")" = 2
test "$(sqlite3 -readonly "$work/db" 'SELECT count(*) FROM devices')" = 0
run_case "$phone" testRevokedPhoneReturns
kill "$pid"
wait "$pid" || true
pid=''
run_case "$phone" testOfflineSignOut
test "$(sqlite3 -readonly "$work/db" 'SELECT count(*) FROM devices')" = 1
