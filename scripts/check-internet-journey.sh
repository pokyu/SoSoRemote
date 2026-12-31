#!/bin/bash
# Drive the release UI against one disposable account and a non-networked X11 desktop.
# Run only on the lab Mac, with the same prerequisites as desktop-lab.sh.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
id=${1:?iOS simulator UDID}
out=${2:?fresh result directory}
mkdir "$out"
out=$(cd "$out" && pwd -P)
bundle="dev.pokyu.journeycheck.run$(uuidgen | tr -d '-')"
runner="$bundle.uitests.xctrunner"
cleanup() {
    if [[ -n ${folder:-} && -d "$folder" ]]; then touch "$folder/verified"; fi
    if [[ -n ${recording:-} ]]; then
        kill -INT "$recording" 2>/dev/null || true
        wait "$recording" || true
    fi
    if [[ -n ${lab:-} ]]; then wait "$lab" || true; fi
    if [[ -n ${tests:-} ]]; then wait "$tests" || true; fi
    xcrun simctl uninstall "$id" "$bundle" >/dev/null 2>&1 || true
    xcrun simctl uninstall "$id" "$runner" >/dev/null 2>&1 || true
}
trap cleanup EXIT
xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug \
    -destination "platform=iOS Simulator,id=$id" -jobs 6 ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
    OPENSCREENS_BUNDLE_ID="$bundle" CODE_SIGN_ENTITLEMENTS= SOSOREMOTE_DIRECTORY_URL=https://remote.sosobase.com \
    -disableAutomaticPackageResolution -collect-test-diagnostics never -parallel-testing-enabled NO \
    -only-testing:"OpenScreens iOS UITests/LibraryUITests/testInternetJourney" test > "$out/test.log" 2>&1 &
tests=$!
for i in {1..360}; do
    kill -0 "$tests" 2>/dev/null || break
    root=$(xcrun simctl get_app_container "$id" "$runner" data 2>/dev/null || true)
    if [[ -n "$root" && -e "$root/Documents/prepare" ]]; then folder="$root/Documents"; break; fi
    sleep 1
done
[[ -n ${folder:-} ]] || { echo "The test runner did not start. Check $out/test.log"; exit 1; }
LAB_UI=1 LAB_RELAY_ONLY=1 LAB_MOBILE="$folder" bash scripts/desktop-lab.sh --test > "$out/lab.log" 2>&1 &
lab=$!
videoMark="$folder/record"
if [[ "${LAB_VIDEO:-0}" == library ]]; then videoMark="$folder/library-ready"; fi
for i in {1..365}; do
    kill -0 "$tests" 2>/dev/null || break
    if [[ "${LAB_VIDEO:-0}" =~ ^(1|library)$ && -e "$videoMark" && -z ${recording:-} && ! -e "$folder/stop-record" ]]; then
        xcrun simctl io "$id" recordVideo --codec=h264 "$out/interaction.mp4" > "$out/record.log" 2>&1 &
        recording=$!
    fi
    if [[ -n ${recording:-} && -e "$folder/stop-record" ]]; then
        kill -INT "$recording" 2>/dev/null || true
        wait "$recording" || true
        recording=''
    fi
    if [[ -e "$folder/verified" ]]; then break; fi
    sleep 1
done
for shot in devices favorites compact detail grouped search view-only desktop landscape controls keys functions trackpad zoomed connection fullscreen recent account; do
    if [[ -s "$folder/$shot.png" ]]; then cp "$folder/$shot.png" "$out/"; fi
done
touch "$folder/verified"
wait "$tests"
tests=''
wait "$lab"
lab=''
grep -E "testInternetJourney.*passed" "$out/test.log"
grep -E '^PASS: (X11 click|view-only)' "$out/lab.log"
