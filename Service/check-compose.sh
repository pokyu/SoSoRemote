#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d /tmp/soso-compose.XXXXXXXX)
export SERVICE_IP=127.0.0.1 SERVICE_NAME=localhost SERVICE_DATA="$work/data" SERVICE_TLS="$work/tls"
export SERVICE_UID=$(id -u) SERVICE_GID=$(id -g)
[[ "$SERVICE_UID" != 0 ]] || { echo 'Run as a non-root user'; exit 1; }
export SERVICE_PORT=$(node -e "const s=require('net').createServer().listen(0,'127.0.0.1',()=>{console.log(s.address().port);s.close()})")
project="sosocheck$(basename "$work" | tr -cd '[:alnum:]' | tr '[:upper:]' '[:lower:]')"
compose() { docker compose --project-name "$project" -f compose.yaml "$@"; }
cleanup() {
    compose down --timeout 3
    node -e "require('fs').rmSync(process.argv[1],{recursive:true,force:true})" "$work"
}
trap cleanup EXIT
umask 077
mkdir "$SERVICE_DATA" "$SERVICE_TLS"
printf '[req]\ndistinguished_name=dn\n[dn]\n[ext]\nsubjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\n' >"$work/test.cnf"
openssl req -new -x509 -newkey rsa:2048 -nodes -config "$work/test.cnf" -extensions ext -subj /CN=localhost -days 1 \
    -keyout "$SERVICE_TLS/privkey.pem" -out "$SERVICE_TLS/fullchain.pem" 2>"$work/openssl.log"
cp "$SERVICE_TLS/fullchain.pem" "$SERVICE_TLS/ca.pem"
start() {
    compose up -d --wait --wait-timeout 35 || { compose logs; return 1; }
    [[ $(compose port directory 8787) == "127.0.0.1:$SERVICE_PORT" ]]
}
start
export NODE_EXTRA_CA_CERTS="$SERVICE_TLS/ca.pem"
probe() {
node --input-type=module - "$work/session" "$1" <<'JS'
import {readFileSync,writeFileSync} from 'node:fs'
import assert from 'node:assert/strict'
const [, , file, mode] = process.argv
const base = 'https://localhost:' + process.env.SERVICE_PORT + '/v1/'
const form = {email:'compose@example.org', password:'local-only-test', name:'Studio', platform:'mac'}
async function call(path, body, token) {
  const res = await fetch(base + path, {method:body?'POST':'GET',
    body:body ? JSON.stringify(body) : undefined, headers:token?{authorization:'Bearer '+token}:{}})
  assert.equal(res.status, 200)
  return res.json()
}
if (mode === 'register') {
  const mac = await call('register',form)
  writeFileSync(file,JSON.stringify(mac))
  await call('heartbeat',{canHost:true,hostname:'studio.local'},mac.token)
} else {
  const mac = JSON.parse(readFileSync(file))
  for (const platform of ['iPhone','iPad']) {
    const device = await call('login',{...form,name:platform,platform})
    assert.equal(device.accountID,mac.accountID)
    assert.equal((await call('resolve',{deviceID:mac.deviceID},device.token)).hostname,'studio.local')
  }
  assert.equal((await call('devices',null,mac.token)).devices.length,3)
  console.log('HTTPS account, persistent Mac login and mobile discovery passed')
}
JS
}
if compose exec -T -e SERVICE_NAME=wrong.invalid directory node /app/health.mjs >"$work/wrong" 2>&1; then
    echo "Unexpected acceptance of wrong certificate hostname"; exit 1
fi
grep -q ERR_TLS_CERT_ALTNAME_INVALID "$work/wrong"
probe register
compose down --timeout 3
start
probe resume
