#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d /tmp/soso-compose.XXXXXXXX)
export DIRECTORY_REGISTRATION=invite
export SERVICE_IP=127.0.0.1 SERVICE_NAME=${1:-localhost} SERVICE_DATA="$work/data" SERVICE_TLS="$work/tls"
[[ "${#SERVICE_NAME}" -le 253 && "$SERVICE_NAME" =~ ^[a-zA-Z0-9]+([.-][a-zA-Z0-9]+)*$ && "$SERVICE_NAME" != wrong.invalid ]] || exit 2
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
printf '[req]\ndistinguished_name=dn\n[dn]\n[ext]\nsubjectAltName=DNS:%s\nextendedKeyUsage=serverAuth\n' "$SERVICE_NAME" >"$work/test.cnf"
openssl req -new -x509 -newkey rsa:2048 -nodes -config "$work/test.cnf" -extensions ext -subj "/CN=$SERVICE_NAME" -days 1 \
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
import {request} from 'node:https'
const name = process.env.SERVICE_NAME
const form = {email:'compose@example.org', password:'local-only-test', name:'Studio', platform:'mac'}
async function call(path, body, token) {
  // Check SNI and certificate identity without resolving or contacting the real domain.
  const res = await new Promise((resolve, reject) => {
    const req = request({hostname:'127.0.0.1', servername:name, port:process.env.SERVICE_PORT,
      path:'/v1/'+path, method:body?'POST':'GET', signal:AbortSignal.timeout(5000),
      headers:{host:name, ...(token?{authorization:'Bearer '+token}:{})}}, resolve)
    req.on('error', reject)
    req.end(body ? JSON.stringify(body) : undefined)
  })
  assert.equal(res.statusCode, 200)
  let data = ''
  for await (const chunk of res) data += chunk
  return JSON.parse(data)
}
const replacement = 'changed-local-test'
if (mode === 'register') {
  const mac = await call('register',{...form, invitation:readFileSync(file+'.invite','utf8').trim()})
  writeFileSync(file,JSON.stringify(mac))
  await call('heartbeat',{canHost:true,hostname:'studio.local'},mac.token)
} else if (mode === 'resume') {
  const mac = JSON.parse(readFileSync(file))
  for (const platform of ['iPhone','iPad']) {
    const device = await call('login',{...form,name:platform,platform})
    assert.equal(device.accountID,mac.accountID)
    assert.equal((await call('resolve',{deviceID:mac.deviceID},device.token)).hostname,'studio.local')
  }
  assert.equal((await call('devices',null,mac.token)).devices.length,3)
  console.log('HTTPS account, persistent Mac login and mobile discovery passed')
  const changed = await call('password',{current:form.password,replacement},mac.token)
  assert.deepEqual(changed.devices.map(d => d.id),[mac.deviceID])
} else {
  const mac = JSON.parse(readFileSync(file))
  assert.deepEqual((await call('devices',null,mac.token)).devices.map(d => d.id),[mac.deviceID])
  const phone = await call('login',{...form,password:replacement,name:'Phone',platform:'iPhone'})
  assert.equal(phone.accountID,mac.accountID)
  console.log('New password, retained device and revoked sibling state survived restart')
}
JS
}
if compose exec -T -e SERVICE_NAME=wrong.invalid directory node /app/health.mjs >"$work/wrong" 2>&1; then
    echo "Unexpected acceptance of wrong certificate hostname"; exit 1
fi
grep -q ERR_TLS_CERT_ALTNAME_INVALID "$work/wrong"
compose exec -T directory node /app/directory.mjs invite >"$work/session.invite"
probe register
compose down --timeout 3
start
probe resume
compose down --timeout 3
start
probe changed
