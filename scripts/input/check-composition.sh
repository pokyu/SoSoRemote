#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
src=Packages/OpenScreensKit/Sources
{ echo 'import Foundation'; sed -n '/^public enum Keysym {/,/^}/p' "$src/OpenScreensCore/Input/RemoteKeys.swift"; } > "$work/Keysym.swift"
xcrun --sdk iphonesimulator swiftc -swift-version 6 -target arm64-apple-ios26.0-simulator \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  "$src/OpenScreensUI/Canvas/RemoteTypingSurface+iOS.swift" \
  "$work/Keysym.swift" scripts/input/Composition.swift -o "$work/check"
for device in "${@:-booted}"; do
    xcrun simctl spawn "$device" "$work/check"
done
