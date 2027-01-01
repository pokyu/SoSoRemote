#!/bin/bash
# Launch a disposable X11 desktop through SoSoRemote's native Mac viewer.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
root="$HOME/Library/Application Support/SoSoRemoteServer"
export DIRECTORY_DB="$root/accounts.sqlite"
work=$(mktemp -d)
export PROBE="lab$(openssl rand -hex 16)" LAB_VM="soso-$(openssl rand -hex 8)"
node=$(plutil -extract ProgramArguments.0 raw "$HOME/Library/LaunchAgents/dev.pokyu.sosoremote.server.plist")
cleanup() {
    if [[ -n ${monitor:-} ]]; then kill "$monitor" 2>/dev/null || true; fi
    docker rm -f "$LAB_VM" >/dev/null 2>&1 || true
    sqlite3 -cmd '.timeout 5000' "$DIRECTORY_DB" "PRAGMA foreign_keys=ON;BEGIN IMMEDIATE;
      DELETE FROM devices WHERE owner=(SELECT id FROM accounts WHERE email='$PROBE');
      DELETE FROM accounts WHERE email='$PROBE';COMMIT;"
    rm -rf "$work"
}
trap cleanup EXIT
export LAB_RESULT="${LAB_RESULT:-$work/frame.png}"
plutil -create xml1 "$work/info.plist"
plutil -insert CFBundleIdentifier -string dev.pokyu.sosoremote.internet "$work/info.plist"
plutil -insert SoSoRemoteDirectoryURL -string https://remote.sosobase.com "$work/info.plist"
src=Packages/OpenScreensKit/Sources
xcrun swiftc -swift-version 6 -D SOSO_DESKTOP_LAB \
    "$src"/OpenScreensCore/Models/{AccountDirectory,DirectoryClient,RelayStream,SecureRelay,DesktopPath,DesktopVideo,MediaCongestion,NativeDesktop}.swift \
    "$src"/OpenScreensCore/Store/SecretStorage.swift "$src"/OpenScreensUI/Library/{DesktopInteraction,DesktopTextInput+macOS,NativeDesktopWindow}.swift \
    Service/DesktopLab/Lab.swift -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
    -Xlinker "$work/info.plist" -o "$work/SoSoRemoteLab"
if [[ ${1:-} == --compile-only ]]; then exit 0; fi
docker build -t soso-desktop-lab Service/DesktopLab
if [[ ${1:-} == --test ]]; then export LAB_TEST=1; fi
if [[ ${LAB_TEST:-0} == 1 ]]; then
    (
        attempts=120
        if [[ "${LAB_UI:-0}" == 1 ]]; then attempts=337; fi
        for ((i=0; i<attempts; i++)); do
            point=$(docker exec "$LAB_VM" cat /tmp/user/click 2>/dev/null || true)
            if [[ "${LAB_UI:-0}" == 1 ]]; then
                if [[ -e "$LAB_MOBILE/expect-pad" ]]; then
                    if [[ ! -e "$LAB_MOBILE/protected" ]]; then
                        [[ -e "$LAB_MOBILE/view-tapped" ]] || { sleep 1; continue; }
                        # Allow a click through the relay to arrive before resuming.
                        sleep 1
                        docker exec "$LAB_VM" test ! -e /tmp/user/first-inputs || { echo "FAIL: input reached X11 while viewing" >&2; exit 1; }
                        echo "PASS: view-only tap and two-finger tap suppressed"
                        touch "$LAB_MOBILE/protected"
                    elif [[ ! -e "$LAB_MOBILE/pad-clicked" ]]; then
                        if awk 'NF == 2 && $1 >= 514 && $1 <= 525 && $2 >= 319 && $2 <= 330 { ok=1 } END { exit !ok }' <<<"$point"; then
                            docker exec "$LAB_VM" grep -qx 'down up' /tmp/user/first-inputs || { echo "FAIL: unexpected input before intended click" >&2; exit 1; }
                            echo "PASS: X11 click at $point from portrait trackpad"
                            touch "$LAB_MOBILE/pad-clicked"
                        fi
                    elif [[ ! -e "$LAB_MOBILE/pad-moved" ]]; then
                        if awk 'NF == 2 && $1 >= 600 && $1 <= 820 && $2 >= 300 && $2 <= 349 { ok=1 } END { exit !ok }' <<<"$point"; then
                            echo "PASS: X11 click at $point after relative swipe and left button"
                            touch "$LAB_MOBILE/pad-moved"
                        fi
                    elif [[ ! -e "$LAB_MOBILE/right-clicked" ]]; then
                        secondary=$(docker exec "$LAB_VM" cat /tmp/user/right-click 2>/dev/null || true)
                        if [[ "$secondary" == "$point" && -n "$point" ]]; then
                            echo "PASS: X11 click at $secondary from right button"
                            touch "$LAB_MOBILE/right-clicked"
                        fi
                    elif [[ ! -e "$LAB_MOBILE/zoom-clicked" ]]; then
                        if awk 'NF == 2 && $1 >= 577 && $1 <= 587 && $2 >= 293 && $2 <= 304 { ok=1 } END { exit !ok }' <<<"$point"; then
                            echo "PASS: X11 click at $point while zoomed after panning and showing extra keys"
                            touch "$LAB_MOBILE/zoom-clicked"
                        fi
                    fi
                    # The direct touch must use the image origin after fitting, not the window.
                    awk 'NF == 2 && $1 >= 514 && $1 <= 525 && $2 >= 254 && $2 <= 266 { ok=1 } END { exit !ok }' <<<"$point" || { sleep 1; continue; }
                else
                    awk 'NF == 2 && $1 >= 505 && $1 <= 535 && $2 >= 140 && $2 <= 440 { ok=1 } END { exit !ok }' <<<"$point" || { sleep 1; continue; }
                fi
            elif [[ "$point" != "416 260" ]]; then
                sleep 1
                continue
            fi
            if docker exec "$LAB_VM" grep -qx 'remote ready 123' /tmp/user/Remote-Test.txt 2>/dev/null; then
                echo "PASS: X11 click at $point and Mousepad saved the text inside the isolated VM"
                if [[ -n "${LAB_MOBILE:-}" ]]; then
                    touch "$LAB_MOBILE/saved"
                    if [[ "${LAB_UI:-0}" == 1 && -e "$LAB_MOBILE/expect-rotation" ]]; then
                        # A second tap right of centre in landscape must hit the editor.
                        for tick in {1..35}; do
                            point=$(docker exec "$LAB_VM" cat /tmp/user/click 2>/dev/null || true)
                            if awk 'NF == 2 && $1 >= 659 && $1 <= 671 && $2 >= 319 && $2 <= 330 { ok=1 } END { exit !ok }' <<<"$point"; then
                                echo "PASS: X11 click at $point after rotating to landscape"
                                touch "$LAB_MOBILE/rotated-click"
                                break
                            fi
                            sleep 1
                        done
                        [[ -e "$LAB_MOBILE/rotated-click" ]] || { echo "FAIL: landscape tap landed at $point" >&2; exit 1; }
                    fi
                fi
                touch "$work/passed"
                exit 0
            fi
            sleep 1
        done
        echo "FAIL: no saved text" >&2
        docker stop -t 1 "$LAB_VM" >/dev/null 2>&1 || true
    ) &
    monitor=$!
fi
"$node" "$root/directory.mjs" invite | "$work/SoSoRemoteLab"
if [[ -n ${monitor:-} ]]; then
    if [[ ! -f "$work/passed" ]]; then
        echo "FAIL: desktop closed before both file and click checks passed" >&2
        exit 1
    fi
    wait "$monitor"
    unset monitor
fi
