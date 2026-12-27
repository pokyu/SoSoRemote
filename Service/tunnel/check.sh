#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
base=$PWD
trap 'kill "$pid" 2>/dev/null || true; rm -rf "$work"' EXIT
cd "$work"
/opt/homebrew/opt/openssl/bin/openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=localhost -addext subjectAltName=DNS:localhost -keyout key.pem -out cert.pem
export TUNNEL_PORT=47989
node "$base/server.mjs" &
pid=$!
sleep 1
kill -0 "$pid"
DIRECTORY_DB=accounts.sqlite node "$base/../directory.mjs" invite | node "$base/check.mjs"
