#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/Sources"
cp Packages/OpenScreensKit/Sources/RFBTestServer/RFBTestServer.swift "$work/Sources/"
cp Packages/OpenScreensKit/Sources/OpenScreensCore/Store/SecretStorage.swift Packages/OpenScreensKit/Sources/OpenScreensCore/Models/{AccountDirectory,DirectoryClient,RelayStream,SecureRelay,DesktopPath,DesktopVideo,MediaCongestion,NativeDesktop,RelayDesktopConnection}.swift Service/{CheckRelay,CheckDesktop}.swift "$work/Sources/"
if [ -z "${RELAY_CHECKOUTS:-}" ]; then cp Packages/OpenScreensKit/Package.resolved "$work/"; fi
ln -s "$PWD/Vendor/rootshell-vnc" "$work/rootshell-vnc"
cat >"$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
import Foundation
var dependencies: [Package.Dependency] = [.package(path: "rootshell-vnc")]
if let root = ProcessInfo.processInfo.environment["RELAY_CHECKOUTS"] {
    for name in ["BigInt", "swift-nio", "swift-nio-ssl", "swift-nio-transport-services",
                 "swift-atomics", "swift-system", "swift-collections"] {
        dependencies.append(.package(path: root + "/" + name))
    }
}
let package = Package(name: "RelayCheck", platforms: [.macOS(.v15)],
    dependencies: dependencies,
    targets: [.executableTarget(name: "RelayCheck", dependencies: [
        .product(name: "RFBProtocol", package: "rootshell-vnc"),
        .product(name: "RFBTransport", package: "rootshell-vnc")
    ], path: "Sources", swiftSettings: [.define("SOSO_RELAY_TEST"), .define("SOSO_DESKTOP_TEST")])])
SWIFT
build=(--package-path "$work" --scratch-path "$PWD/.build/relay-check" -j 6)
swift build "${build[@]}"
bash scripts/check-native-relay.sh "$(swift build "${build[@]}" --show-bin-path)/RelayCheck"
