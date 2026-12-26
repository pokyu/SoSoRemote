#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'if [ -n "${pid:-}" ]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi; rm -rf "$work"' EXIT
swiftc -warnings-as-errors -swift-version 6 Packages/OpenScreensKit/Sources/OpenScreensCore/Models/{AccountDirectory,DirectoryClient}.swift Service/Check.swift -o "$work/check"
"$work/check" --installation
suite="dev.pokyu.discovery.$(uuidgen)"
account=$(uuidgen)
device=$(uuidgen)
for phase in save restore cleared; do
    "$work/check" --discovery "$suite" "$account" "$device" "$phase"
done
SWIFT_DIRECTORY_CHECK="$work/check" node --test Service/directory.test.mjs Service/https.test.mjs Service/revalidation.test.mjs Service/relay.test.mjs
DIRECTORY_REGISTRATION=invite PORT=0 DIRECTORY_DB="$work/db" node Service/directory.mjs >"$work/address" &
pid=$!
for i in {1..100}; do
  [ -s "$work/address" ] && break
  sleep .05
done
address=$(awk '/^Directory listening on 127\.0\.0\.1:/{print $4}' "$work/address")
test -n "$address"
DIRECTORY_DB="$work/db" node Service/directory.mjs invite | "$work/check" "http://$address" --invite "$@"
