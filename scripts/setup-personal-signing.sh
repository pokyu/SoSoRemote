#!/bin/bash
# One-time opt-in on the Apple silicon build Mac. No changes to system trust.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
profile="$HOME/Library/Application Support/SoSoRemoteSigning"
if [[ -L "$profile" ]]; then echo '请检查签名目录，不能使用符号链接。' >&2; exit 1; fi
if [[ -e "$profile" ]]; then
    if [[ ! -x "$profile/personal-signing" || ! -x "$profile/rcodesign" ]]; then
        echo '签名工具不完整，请先恢复原始工具目录，保留已有钥匙串项目。' >&2
        exit 1
    fi
    if [[ -s "$profile/personal.der" ]]; then
        echo '已有签名，未覆盖任何文件。后续打包请直接运行 build-internet-universal.sh。'
        exit 0
    fi
    case "${1:-}" in
        --restore-certificate) "$profile/personal-signing" restore-certificate ;;
        --retry-initialize) "$profile/personal-signing" initialize ;;
        *) echo '缺少公有证书。按 docs/自用签名.md 检查首次设置进度，未替换任何文件。' >&2; exit 1 ;;
    esac
    exit 0
fi
[[ $(uname -m) == arm64 ]] || { echo '此自用签名工具需要 Apple 芯片构建机。' >&2; exit 1; }
archive=${1:?请指定 apple-codesign-0.29.0-aarch64-apple-darwin.tar.gz}
expected=d1a532150adaf90048260d76359261aa716abafc45c53c5dc18845029184334a
[[ $(shasum -a 256 "$archive" | awk '{print $1}') == "$expected" ]] || {
    echo '签名工具包校验失败。' >&2
    exit 1
}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
folder=apple-codesign-0.29.0-aarch64-apple-darwin
tar -xzf "$archive" -C "$work" "$folder/rcodesign" "$folder/COPYING"
xcrun swiftc -O scripts/PersonalSigning.swift -o "$work/personal-signing"
# Finish assembling all tools before publishing the new directory.
ready=$(mktemp -d "$profile.setup.XXXXXXXX")
trap 'rm -rf "$work" "$ready"' EXIT
install -m 700 "$work/$folder/rcodesign" "$work/personal-signing" "$ready/"
install -m 600 "$work/$folder/COPYING" "$ready/"
[[ ! -e "$profile" && ! -L "$profile" ]] || exit 1
mv "$ready" "$profile"
"$profile/personal-signing" initialize
openssl x509 -inform der -in "$profile/personal.der" -noout -dates -fingerprint -sha256
