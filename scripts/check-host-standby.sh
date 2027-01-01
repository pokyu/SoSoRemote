#!/bin/bash
# Over one production lease using two isolated Mac registrations and a loopback
# TLS relay. Never record a desktop, inject input or put the computer to sleep.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
src=Packages/OpenScreensKit/Sources
xcrun swiftc -D SOSO_RELAY_TEST -D SOSO_STANDBY_TEST -warnings-as-errors -swift-version 6 \
  "$src"/OpenScreensCore/Store/SecretStorage.swift \
  "$src"/OpenScreensCore/Models/{AccountDirectory,DirectoryClient,RelayStream,SecureRelay,DesktopPath,DesktopVideo,MediaCongestion,NativeDesktop}.swift \
  "$src"/OpenScreensUI/Library/HostWakefulness.swift Service/{CheckRelay,CheckStandby}.swift -o "$work/check"
bash scripts/check-native-relay.sh "$work/check"
