#!/bin/bash
# Verify a Release build retains its bundle contents and executable permissions.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:?path to OpenScreens.app}
mode=${2:?signed or unsigned}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bash scripts/check-device-build.sh "$app" "$mode"
python3 scripts/device-archive.py pack "$app" "$work/test.ipa"
python3 scripts/device-archive.py extract "$work/test.ipa" "$work/restore"
restored="$work/restore/Payload/OpenScreens.app"
diff -rq "$app" "$restored"
test -x "$restored/$(plutil -extract CFBundleExecutable raw "$restored/Info.plist")"
bash scripts/check-device-build.sh "$restored" "$mode"
echo "IPA archive and extraction matched the original $mode Release app."
