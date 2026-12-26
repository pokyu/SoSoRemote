#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sourcefile=Vendor/rootshell-vnc/Sources/RFBRendering/Video/VideoPlayoutClock.swift
git show "${1:-2943033}:$sourcefile" | sed 's/VideoPlayoutClock/BaselineClock/g;s/VideoFrameTiming/BaselineTiming/g' > "$work/Baseline.swift"
swiftc -O -whole-module-optimization "$work/Baseline.swift" "$sourcefile" scripts/playout/Compare.swift -o "$work/check"
"$work/check"
mkdir -p "$work/Sources/RFBRendering" "$work/Tests/ClockTests"
cp "$sourcefile" "$work/Sources/RFBRendering/"
cp Vendor/rootshell-vnc/Tests/rootshellVNCTests/VideoPlayoutClockTests.swift "$work/Tests/ClockTests/"
cat >"$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Clock", targets: [
    .target(name: "RFBRendering"),
    .testTarget(name: "ClockTests", dependencies: ["RFBRendering"])
])
SWIFT
swift test --package-path "$work"
