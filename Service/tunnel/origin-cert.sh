#!/bin/bash
# Run in the server working directory. Keep the previous gateway keys for rollback.
set -euo pipefail
umask 077
openssl=/opt/homebrew/opt/openssl/bin/openssl
if [[ -s origin-key.pem && -s origin-cert.pem ]] && "$openssl" x509 -in origin-cert.pem -noout -checkend 2592000 >/dev/null; then exit 0; fi
stage=$(mktemp -d ./origin.XXXXXX)
trap 'rm -rf "$stage"' EXIT
"$openssl" req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 365 \
  -subj /CN=localhost -addext subjectAltName=DNS:localhost -addext basicConstraints=critical,CA:FALSE \
  -addext extendedKeyUsage=serverAuth -addext keyUsage=critical,digitalSignature \
  -keyout "$stage/key.pem" -out "$stage/cert.pem"
mv "$stage/key.pem" origin-key.pem
mv "$stage/cert.pem" origin-cert.pem
