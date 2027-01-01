#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'if [ -n "${pid:-}" ]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi; rm -rf "$work"' EXIT
printf '[req]\ndistinguished_name=dn\n[dn]\n[ext]\nsubjectAltName=IP:127.0.0.1,DNS:localhost\nextendedKeyUsage=serverAuth\nbasicConstraints=critical,CA:TRUE\n' > "$work/test.cnf"
openssl req -new -x509 -newkey rsa:2048 -nodes -config "$work/test.cnf" -extensions ext -subj "/CN=localhost" -days 1 -keyout "$work/key.pem" -out "$work/cert.pem" 2>"$work/key.log"
openssl x509 -in "$work/cert.pem" -outform der -out "$work/cert.der"
check=${1:-"$work/check"}
if [ $# -eq 0 ]; then
  swiftc -D SOSO_RELAY_TEST -warnings-as-errors -swift-version 6 Packages/OpenScreensKit/Sources/OpenScreensCore/Store/SecretStorage.swift Packages/OpenScreensKit/Sources/OpenScreensCore/Models/{AccountDirectory,DirectoryClient,RelayStream,SecureRelay}.swift Service/CheckRelay.swift -o "$check"
fi
DIRECTORY_BIND=127.0.0.1 DIRECTORY_RELAY=1 DIRECTORY_TLS_CERT="$work/cert.pem" DIRECTORY_TLS_KEY="$work/key.pem" DIRECTORY_REGISTRATION=invite PORT=0 DIRECTORY_DB="$work/db" node Service/directory.mjs >"$work/address" &
pid=$!
for i in {1..100}; do
  [ -s "$work/address" ] && break
  sleep .05
done
address=$(awk '/^Directory listening on https:/{print $4}' "$work/address")
test -n "$address"
for n in 1 2; do DIRECTORY_DB="$work/db" node Service/directory.mjs invite; done | "$check" "$address" "$work/cert.der"
