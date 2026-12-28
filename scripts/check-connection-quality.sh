#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
src=Packages/OpenScreensKit/Sources
sed -n '/^public enum NativeQuality:/,/^}/p' "$src/OpenScreensCore/Models/NativeDesktop.swift" > "$work/Quality.swift"
sed '/^import OpenScreensCore/d' "$src/OpenScreensUI/Library/ConnectionQuality.swift" >> "$work/Quality.swift"
cat >"$work/Test.swift" <<'SWIFT'
@main struct QualityTest {
    @MainActor static func main() {
        for lowPower in [false,true] {
            for constrained in [false,true] {
                for choice in NativeQuality.allCases {
                    let expected: NativeQuality = choice == .balanced && (lowPower || constrained) ? .saver : choice
                    precondition(ConnectionQuality.resolve(choice,constrained:constrained,lowPower:lowPower) == expected)
                }
            }
        }
        print("PASS: 12 quality combinations")
    }
}
SWIFT
xcrun swiftc -swift-version 6 "$work"/*.swift -o "$work/check"
"$work/check"
