#!/bin/bash
# Run only against the isolated simulator build. Each test creates a disposable account.
set -euo pipefail
cd "$(dirname "$0")/.."
id=${1:?simulator UDID}
app=${2:?simulator app}
out=${3:?result screenshot path}
bundle=dev.pokyu.sosoremote.mobilelab
[[ $(plutil -extract CFBundleIdentifier raw "$app/Info.plist") == "$bundle" ]]
xcrun simctl uninstall "$id" "$bundle" 2>/dev/null || true
xcrun simctl install "$id" "$app"
export LAB_MOBILE="$(xcrun simctl get_app_container "$id" "$bundle" data)/Documents"
mkdir -p "$LAB_MOBILE"
export LAB_RELAY_ONLY=1
(
    for i in {1..90}; do
        if [[ -s "$LAB_MOBILE/lab.json" ]]; then
            xcrun simctl launch "$id" "$bundle"
            sleep 22
            xcrun simctl io "$id" screenshot "$out"
            touch "$LAB_MOBILE/verified"
            exit
        fi
        sleep 1
    done
    exit 1
) &
launcher=$!
trap 'kill "$launcher" 2>/dev/null || true; xcrun simctl uninstall "$id" "$bundle" >/dev/null 2>&1 || true' EXIT
bash scripts/desktop-lab.sh --test
wait "$launcher"
