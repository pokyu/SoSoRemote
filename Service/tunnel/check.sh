#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
base=$PWD
trap 'kill "$pid" 2>/dev/null || true; rm -rf "$work"' EXIT
if [[ $(uname) == Darwin ]]; then
  export CHECK_ORIGIN="$work/origin"
  src=../../Packages/OpenScreensKit/Sources/OpenScreensCore/Models
  xcrun swiftc -swift-version 6 "$src"/{AccountDirectory,DirectoryClient,RelayStream,SecureRelay}.swift "$src/../Store/SecretStorage.swift" ../CheckOrigin.swift -o "$CHECK_ORIGIN"
fi
cd "$work"
umask 077
bash "$base/origin-cert.sh"
export TUNNEL_PORT=47989
node "$base/server.mjs" &
pid=$!
sleep 1
kill -0 "$pid"
DIRECTORY_DB=accounts.sqlite node "$base/../directory.mjs" invite | node "$base/check.mjs"
if [[ -n ${CHECK_ORIGIN:-} ]]; then
  DIRECTORY_DB=accounts.sqlite node "$base/../directory.mjs" invite | CHECK_ORIGIN='' node "$base/check.mjs"
fi
