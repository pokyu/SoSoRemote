#!/bin/bash
# Run the actual accumulator without linking the graphics stack.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
file=Vendor/rootshell-vnc/Sources/rootshellVNC/API/VNCSession.swift
mkdir -p "$work/Sources/rootshellVNC" "$work/Tests/Bands"
{
    echo 'import Foundation'
    sed -n '/^final class DecodedBandTracker:/,/^}/p; /^struct AtomicBandFrameAccumulator</,/^}/p' "$file"
} > "$work/Sources/rootshellVNC/Bands.swift"
cp Vendor/rootshell-vnc/Tests/rootshellVNCTests/CompoundBandFrameBatcherTests.swift "$work/Tests/Bands/"
cat > "$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Bands", targets: [
    .target(name: "rootshellVNC"),
    .testTarget(name: "Bands", dependencies: ["rootshellVNC"])
])
SWIFT
swift test --package-path "$work"
git show "${1:-7f0837e}:$file" | sed -n '/^struct AtomicBandFrameAccumulator</,/^}/p' | sed 's/AtomicBandFrameAccumulator/Previous/g' > "$work/Previous.swift"
cat > "$work/main.swift" <<'SWIFT'
for count in [1, 2, 4] {
    for burst in [1, 2, 4, 8] {
        var paced = AtomicBandFrameAccumulator<Int>(expectedSourceCount: count)
        var old = Previous<Int>(expectedSourceCount: count)
        var new = AtomicBandFrameAccumulator<Int>(expectedSourceCount: count)
        for frame in 1...burst {
            for source in 0..<UInt32(count) {
                paced.submit(source: source, value: frame)
                old.submit(source: source, value: frame)
                new.submit(source: source, value: frame, preferLatest: true)
            }
        }
        // Resume after all deadlines, with a partial next picture in flight.
        if count > 1 { paced.submit(source: 0, value: burst + 1) }
        let resumed = paced.takeSynchronizedFrame { $0.values.allSatisfy { $0 <= burst } }!
        precondition(resumed.count == count && resumed.values.allSatisfy { $0 == burst })
        precondition(paced.takeSynchronizedFrame() == nil)
        if count > 1 { precondition(paced.takeLatestPendingSnapshot()?[0] == burst + 1) }
        let before = old.takeSynchronizedFrame()!
        let after = new.takeSynchronizedFrame()!
        precondition(before.count == count && after.count == count)
        precondition(before.values.allSatisfy { $0 == 1 })
        precondition(after.values.allSatisfy { $0 == burst })
        precondition(new.takeSynchronizedFrame() == nil)
        print(count, "bands,", burst, "queued pictures, first commit age (frames)", burst - before[0]!, "->", burst - after[0]!, "paced after stall", burst - resumed[0]!)
    }
}
SWIFT
swiftc -O "$work/Sources/rootshellVNC/Bands.swift" "$work/Previous.swift" "$work/main.swift" -o "$work/compare"
"$work/compare"
