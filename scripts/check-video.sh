#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 6 Packages/OpenScreensKit/Sources/OpenScreensCore/Models/DesktopVideo.swift Service/CheckVideo.swift -o "$work/verify"
"$work/verify"
