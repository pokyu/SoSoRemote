#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
pid=''
cleanup() {
    if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" || true; fi
    rm -rf "$work"
}
trap cleanup EXIT
export LAN_CHECK_ROOT="$work/client" LAN_TEST_SECRET="$(uuidgen)"
mkdir "$work/server" "$work/client" "$work/other"
swiftc -swift-version 6 -D SOSO_LAN_TEST Packages/OpenScreensKit/Sources/OpenScreensCore/Models/{AccountDirectory,DirectoryClient}.swift Service/CheckLAN.swift -o "$work/check"
runtime=${1:-$(command -v node)}
script=${2:-Service/lan.mjs}
start() {
    "$runtime" "$script" "$work/$1" "${LAN_TEST_MODE:---loopback-test}" > "$work/$1.json" &
    pid=$!
    for i in {1..100}; do
        if grep -q '"profile":' "$work/$1.json" 2>/dev/null; then return; fi
        kill -0 "$pid" || exit 1
        sleep .1
    done
    exit 1
}
stop() { kill "$pid"; wait "$pid" || true; pid=''; }
start other
stop
start server
"$work/check" --reject < "$work/other.json"
"$work/check" < "$work/server.json"
stop
start server
"$work/check" < "$work/server.json"
