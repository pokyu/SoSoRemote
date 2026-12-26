#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
file=Vendor/rootshell-vnc/Sources/rootshellVNC/API/SessionInputQueue.swift
# Use the same protocol module as the macOS Debug build.
products=${1:-$(xcodebuild -project OpenScreens.xcodeproj -scheme OpenScreens -configuration Debug -destination 'platform=macOS,arch=arm64' -showBuildSettings | awk '/^ +BUILT_PRODUCTS_DIR = / && !seen++ {sub(/^ +BUILT_PRODUCTS_DIR = /,"");print}')}
test -f "$products/RFBProtocol.o" || { echo "Build OpenScreens for macOS Debug first" >&2; exit 1; }
git show "73ae8e6:$file" | sed -n '/^struct SessionInputQueue/,$p' | sed 's/struct SessionInputQueue/struct OriginalQueue/' >"$work/body"
printf 'import Foundation\nimport RFBProtocol\n' >"$work/Original.swift"
cat "$work/body" >>"$work/Original.swift"
swiftc -O -whole-module-optimization -I "$products" "$products/RFBProtocol.o" -lz "$work/Original.swift" "$file" scripts/input/Compare.swift -o "$work/check"
"$work/check"
