#!/bin/bash
# Validate what is inside the disk image. Optional second app checks an upgrade
# with each version's designated requirement evaluated against the other.
set -euo pipefail
app=${1:?Provide the packaged app}
previous=${2:-}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
id=dev.pokyu.sosoremote.internet
codesign --verify --strict --deep --all-architectures "$app"
xcrun lipo "$app/Contents/MacOS/OpenScreens" -verify_arch arm64 x86_64
python3 "$(dirname "$0")/check-internet-entitlements.py" "$app"
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$id" ]]
[[ ! -e "$app/Contents/Frameworks/Sparkle.framework" ]]
if [[ -n "$previous" ]]; then
    codesign --verify --strict --deep --all-architectures "$previous"
fi
for arch in arm64 x86_64; do
    leaf="$work/$arch-cert"
    codesign -d --arch "$arch" --extract-certificates="$leaf" "$app" 2>/dev/null
    [[ -s "${leaf}0" ]] || { echo '缺少签名证书，拒绝临时签名包。' >&2; exit 1; }
    codesign -dvv --arch "$arch" "$app" 2>&1 | grep 'flags=.*runtime' >/dev/null
    rule=$(codesign -d --arch "$arch" -r- "$app" 2>/dev/null | sed -n 's/^designated => //p')
    [[ -n "$rule" && "$rule" != *cdhash* ]]
    # A local signature must bind the identifier and the actual leaf, on both slices.
    digest=$(shasum -a 1 "${leaf}0" | cut -d' ' -f1)
    if [[ "$rule" == "identifier \"$id\" and certificate leaf = H\"$digest\"" ]]; then
        pin="$HOME/Library/Application Support/SoSoRemoteSigning/personal.der"
        if [[ -f "$pin" ]]; then cmp "$pin" "${leaf}0"; fi
        openssl x509 -inform der -in "${leaf}0" -noout -checkend 0 >/dev/null
        for lib in "$app"/Contents/Frameworks/*.dylib; do
            [[ -f "$lib" ]] || continue
            codesign --verify --strict --all-architectures -R='anchor apple' "$lib"
        done
    else
        codesign --verify --strict --arch "$arch" -R="identifier \"$id\" and anchor apple generic" "$app"
    fi
    if [[ -n "$previous" ]]; then
        old_rule=$(codesign -d --arch "$arch" -r- "$previous" 2>/dev/null | sed -n 's/^designated => //p')
        [[ -n "$old_rule" && "$old_rule" != *cdhash* ]]
        codesign --verify --strict --arch "$arch" -R="$old_rule" "$app"
        codesign --verify --strict --arch "$arch" -R="$rule" "$previous"
    fi
done
cmp "$work/arm64-cert0" "$work/x86_64-cert0"
echo "PASS: certificate-backed Mac signature on Intel and Apple silicon"
if [[ -n "$previous" ]]; then echo 'PASS: both Mac versions satisfy each other’s signing requirements'; fi
