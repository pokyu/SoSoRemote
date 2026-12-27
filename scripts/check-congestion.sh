#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 6 -warnings-as-errors Packages/OpenScreensKit/Sources/OpenScreensCore/Models/MediaCongestion.swift Service/CheckCongestion.swift -o "$work/check"
"$work/check"
