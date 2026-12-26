#!/bin/bash
# Launch an offline, touch-enabled desktop in a dedicated simulator.
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
app=${1:?Pass the path to a Debug simulator OpenScreens.app}
bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
name='SoSoRemote 体验版'
id=$(xcrun simctl list devices available | awk -F '[()]' -v name="$name" 'index($0,name" ("){print $2; exit}')
if [[ -z "$id" ]]; then
    id=$(xcrun simctl create "$name" "${DEMO_DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB}")
fi
xcrun simctl bootstatus "$id" -b
xcrun simctl install "$id" "$app"
SIMCTL_CHILD_OPENSCREENS_CONNECT=demo SIMCTL_CHILD_OPENSCREENS_TOUCH=touch \
SIMCTL_CHILD_OPENSCREENS_SILENT=1 xcrun simctl launch --terminate-running-process "$id" "$bundle"
open -a Simulator --args -CurrentDeviceUDID "$id"
