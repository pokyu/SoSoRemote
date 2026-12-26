#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d /tmp/soso-compose.XXXXXXXX)
export DIRECTORY_REGISTRATION=invite DIRECTORY_RELAY=1 DIRECTORY_RELAY_MBPS=8
export SERVICE_IP=127.0.0.1 SERVICE_NAME=${1:-localhost} SERVICE_DATA="$work/data" SERVICE_TLS="$work/tls"
[[ "${#SERVICE_NAME}" -le 253 && "$SERVICE_NAME" =~ ^[a-zA-Z0-9]+([.-][a-zA-Z0-9]+)*$ && "$SERVICE_NAME" != wrong.invalid ]] || exit 2
export SERVICE_UID=$(id -u) SERVICE_GID=$(id -g)
[[ "$SERVICE_UID" != 0 ]] || { echo 'Run as a non-root user'; exit 1; }
export SERVICE_PORT=$(node -e "const s=require('net').createServer().listen(0,'127.0.0.1',()=>{console.log(s.address().port);s.close()})")
project="sosocheck$(basename "$work" | tr -cd '[:alnum:]' | tr '[:upper:]' '[:lower:]')"
export CHECK_GATEWAY=0
files=(-f compose.yaml)
if [[ ${2:-} == gateway ]]; then
    [[ $SERVICE_NAME == sosoremote.tmuly.com ]] || exit 2
    export CHECK_GATEWAY=1
    export GATEWAY_IP=127.0.0.1 GATEWAY_PORT="$SERVICE_PORT" GATEWAY_TLS="$work/edge"
    files+=(-f compose.gateway.yaml)
fi
compose() { docker compose --project-name "$project" "${files[@]}" "$@"; }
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
if [[ ${2:-} == gateway ]]; then
    mkdir "$GATEWAY_TLS"
    cp "$SERVICE_TLS/ca.pem" "$GATEWAY_TLS/upstream-ca.pem"
    openssl req -new -x509 -newkey rsa:2048 -nodes -config "$work/test.cnf" -extensions ext -subj "/CN=$SERVICE_NAME" -days 1 \
        -keyout "$GATEWAY_TLS/privkey.pem" -out "$GATEWAY_TLS/fullchain.pem" 2>>"$work/openssl.log"
fi
start() {
    compose up -d --wait --wait-timeout 35 || { compose logs; return 1; }
    if [[ ${#files[@]} == 4 ]]; then
        [[ $(compose port gateway 8443) == "127.0.0.1:$SERVICE_PORT" ]]
        [[ -z $(docker port "$(compose ps -q directory)") ]]
        for i in {1..30}; do
            if curl -q -fsS --noproxy '*' --resolve "$SERVICE_NAME:$SERVICE_PORT:127.0.0.1" \
                --cacert "$GATEWAY_TLS/fullchain.pem" --max-time 2 "https://$SERVICE_NAME:$SERVICE_PORT/v1/status" \
                2>/dev/null | grep -q SoSoRemote-Directory; then return 0; fi
            sleep .2
        done
        compose logs gateway; return 1
    fi
    [[ $(compose port directory 8787) == "127.0.0.1:$SERVICE_PORT" ]]
}
start
export NODE_EXTRA_CA_CERTS="$SERVICE_TLS/ca.pem"
if [[ ${2:-} == gateway ]]; then export NODE_EXTRA_CA_CERTS="$GATEWAY_TLS/fullchain.pem"; fi
probe() {
node --input-type=module - "$work/session" "$1" <<'JS'
import {readFileSync,writeFileSync} from 'node:fs'
import assert from 'node:assert/strict'
const [, , file, mode] = process.argv
import {request} from 'node:https'
const name = process.env.SERVICE_NAME
const form = {email:'compose@example.org', password:'local-only-test', name:'Studio', platform:'mac'}
async function call(path, body, token, expected = 200, extra = {}) {
  // Check SNI and certificate identity without resolving or contacting the real domain.
  const res = await new Promise((resolve, reject) => {
    const req = request({hostname:'127.0.0.1', servername:name, port:process.env.SERVICE_PORT,
      path:'/v1/'+path, method:body?'POST':'GET', signal:AbortSignal.timeout(5000),
      headers:{host:name, ...extra, ...(token?{authorization:'Bearer '+token}:{})}}, resolve)
    req.on('error', reject)
    req.end(body ? JSON.stringify(body) : undefined)
  })
  assert.equal(res.statusCode, expected)
  let data = ''
  for await (const chunk of res) data += chunk
  return JSON.parse(data)
}
const replacement = 'changed-local-test'
const {verifyStatus} = await import('./check-public.mjs')
assert.equal(verifyStatus(await call('status'), true), '注册需要邀请码 · 服务端已开启中继')
if (mode === 'register') {
  const mac = await call('register',{...form, invitation:readFileSync(file+'.invite','utf8').trim()})
  writeFileSync(file,JSON.stringify(mac))
  await call('heartbeat',{canHost:true,hostname:'studio.local'},mac.token)
} else if (mode === 'resume') {
  const mac = JSON.parse(readFileSync(file))
  const clients = []
  for (const platform of ['iPhone','iPad']) {
    const device = await call('login',{...form,name:platform,platform})
    assert.equal(device.accountID,mac.accountID)
    const target = await call('resolve',{deviceID:mac.deviceID},device.token)
    assert.equal(target.hostname,'studio.local')
    clients.push({token:device.token, generation:target.generation})
  }
  assert.equal((await call('devices',null,mac.token)).devices.length,3)
  console.log('HTTPS account, persistent Mac login and mobile discovery passed')
  const waiting = clients.map(({token,generation}) =>
    call('resolve',{deviceID:mac.deviceID,watchGeneration:generation},token,401))
  const update = async () => {
    await new Promise(resolve => setTimeout(resolve, 300))
    return call('password',{current:form.password,replacement},mac.token)
  }
  const [changed] = await Promise.all([update(), ...waiting])
  console.log('Both active controllers received revocation through HTTPS')
  assert.deepEqual(changed.devices.map(d => d.id),[mac.deviceID])
} else {
  const mac = JSON.parse(readFileSync(file))
  assert.deepEqual((await call('devices',null,mac.token)).devices.map(d => d.id),[mac.deviceID])
  const phone = await call('login',{...form,password:replacement,name:'Phone',platform:'iPhone'})
  assert.equal(phone.accountID,mac.accountID)
  if (process.env.CHECK_GATEWAY === '1') {
    // This origin has used one login since restart. Client-controlled
    // forwarding headers must not change the origin seen by the directory.
    for (let i = 0; i < 32; i++) {
      await call('register', {...form,email:'budget'+i+'@example.org'}, null, i < 31 ? 403 : 429,
        {'X-Forwarded-For':'192.0.2.'+(i+1)})
    }
    await call('devices',null,mac.token)
  }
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
compose exec -T directory node /app/directory.mjs invite >"$work/relay.invite"
if [[ ${RELAY_LOAD_CHECK:-0} == 1 ]]; then
    for i in {1..8}; do
        compose exec -T directory node /app/directory.mjs invite >>"$work/relay.invite"
    done
fi
node check-relay.mjs <"$work/relay.invite"
compose down --timeout 3
start
probe resume
compose down --timeout 3
start
probe changed

if [[ $CHECK_GATEWAY == 1 ]]; then
    # Reach the same gateway from the isolated network with a different source.
    compose exec -T directory node --input-type=module -e '
        import {request} from "node:https"
        import {readFileSync} from "node:fs"
        import assert from "node:assert/strict"
        const name = process.env.SERVICE_NAME
        const req = request({hostname:"gateway", servername:name, port:8443,
            method:"POST", path:"/v1/register", headers:{host:name},
            signal:AbortSignal.timeout(5000), ca:readFileSync(0)}, res => {
            res.resume()
            assert.equal(res.statusCode,403)
            console.log("Gateway kept distinct source budgets and overwrote client forwarding headers")
        })
        req.end(JSON.stringify({email:"different@example.org",password:"local-only-test",
            name:"Studio",platform:"mac"}))
    ' < "$GATEWAY_TLS/fullchain.pem"
fi
