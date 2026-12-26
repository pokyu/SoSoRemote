import test from 'node:test'
import {verifyStatus} from './check-public.mjs'
import assert from 'node:assert/strict'
import { request } from 'node:https'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { spawn, execFileSync } from 'node:child_process'
import { once } from 'node:events'
import { fileURLToPath } from 'node:url'
import { listenerOptions } from './directory.mjs'

test('non-local and partial TLS configuration never fall back to HTTP', () => {
  assert.deepEqual(listenerOptions({}), { host: '127.0.0.1' })
  for (const bind of ['0.0.0.0', '::', '192.168.1.4', 'localhost', '']) {
    assert.throws(() => listenerOptions({ DIRECTORY_BIND: bind }))
  }
  assert.throws(() => listenerOptions({ DIRECTORY_TLS_KEY: 'only-key' }))
  assert.throws(() => listenerOptions({ DIRECTORY_TLS_CERT: 'only-cert' }))
})

test('HTTPS CLI and account lifecycle with a test-only trust anchor', { timeout: 20000 }, async t => {
  const work = mkdtempSync(join(tmpdir(), 'soso-tls-'))
  t.after(() => rmSync(work, { recursive: true }))
  const cert = join(work, 'cert.pem')
  const key = join(work, 'key.pem')
  const config = join(work, 'openssl.cnf')
  writeFileSync(config, '[req]\ndistinguished_name=dn\n[dn]\n[extensions]\nsubjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\n')
  execFileSync('openssl', ['req', '-new', '-x509', '-newkey', 'rsa:2048', '-nodes',
    '-config', config, '-extensions', 'extensions', '-subj', '/CN=localhost',
    '-days', '1', '-keyout', key, '-out', cert], {stdio:'ignore'})
  const child = spawn(process.execPath, [fileURLToPath(new URL('./directory.mjs', import.meta.url))], {
    cwd: work, env: { PORT: '0', DIRECTORY_BIND: '127.0.0.1', DIRECTORY_TLS_CERT: cert, DIRECTORY_TLS_KEY: key }
  })
  t.after(() => child.kill())
  const [line] = await once(child.stdout, 'data')
  const endpoint = line.toString().trim().split(' ').at(-1)
  assert.match(endpoint, /^https:\/\/127\.0\.0\.1:\d+$/)
  if (process.env.SWIFT_DIRECTORY_CHECK) {
    execFileSync(process.env.SWIFT_DIRECTORY_CHECK, [endpoint, '--expect-untrusted'], {stdio:'inherit', timeout: 10000})
  }
  const ca = readFileSync(cert)
  function call(path, body, token, trusted = true) {
    return new Promise((resolve, reject) => {
      const req = request(endpoint + '/v1/' + path, {
        ca: trusted ? ca : undefined, agent: false,
        method: body ? 'POST' : path.startsWith('devices/') ? 'DELETE' : 'GET',
        headers: token ? { authorization: 'Bearer ' + token } : {}
      }, async res => {
        let data = ''
        for await (const chunk of res) data += chunk
        resolve({ status: res.statusCode, value: JSON.parse(data) })
      })
      req.on('error', reject)
      req.end(body ? JSON.stringify(body) : undefined)
    })
  }
  await assert.rejects(call('devices', null, null, false), { code: 'DEPTH_ZERO_SELF_SIGNED_CERT' })
  assert.deepEqual(await call('status'), {status:200, value:{service:'SoSoRemote-Directory', api:1, registration:'invite', relay:false}})
  const form = { email:'tls@example.org', password:'local-test-password', platform:'mac', name:'Studio' }
  assert.equal((await call('register', form)).status, 403)
  const invitation = execFileSync(process.execPath, [fileURLToPath(new URL('./directory.mjs', import.meta.url)), 'invite'],
    {cwd:work, env:{}, encoding:'utf8'}).trim()
  const mac = (await call('register', {...form, invitation})).value
  assert.equal((await call('register', {...form, email:'new@example.org', invitation})).status, 403)
  const pad = (await call('login', {...form, platform:'iPad', name:'Tablet'})).value
  assert.equal((await call('heartbeat', {canHost:true, hostname:'studio.local'}, mac.token)).status, 200)
  assert.equal((await call('devices', null, pad.token)).value.devices.length, 2)
  const publication = (await call('resolve', {deviceID:mac.deviceID}, pad.token)).value
  assert.equal(publication.hostname, 'studio.local')
  const grant = await call('tickets', {deviceID:mac.deviceID, generation:publication.generation}, pad.token)
  assert.equal(grant.status, 200)
  const redeem = () => call('tickets/redeem', {ticket:grant.value.ticket}, mac.token)
  assert.deepEqual(await redeem(), {status:200, value:{
    controllerID:pad.deviceID, hostID:mac.deviceID, generation:publication.generation
  }})
  assert.equal((await redeem()).status, 404)
  const ready = await call('heartbeat', {canHost:true, hostname:'studio.local', responds:true}, mac.token)
  assert.equal(ready.value.ticketInbox, true)
  assert.equal((await call('tickets/inbox', null, pad.token)).status, 404)
  const offer = call('tickets/inbox', null, mac.token)
  const active = (await call('resolve', {deviceID:mac.deviceID}, pad.token)).value
  assert.equal(active.responds, true)
  const confirmation = call('tickets/confirm', {deviceID:mac.deviceID, generation:active.generation}, pad.token)
  const delivered = (await offer).value
  assert.ok(delivered.ticket)
  assert.equal((await call('tickets/redeem', delivered, pad.token)).status, 404)
  assert.equal((await call('tickets/redeem', delivered, mac.token)).status, 200)
  assert.deepEqual(await confirmation, {status:200, value:{
    controllerID:pad.deviceID, hostID:mac.deviceID, generation:active.generation
  }})
  const dns = 'studio.tail-example.ts.net'
  assert.equal((await call('heartbeat', {canHost:true, hostname:dns}, mac.token)).status, 200)
  assert.equal((await call('resolve', {deviceID:mac.deviceID}, pad.token)).value.hostname, dns)
  assert.equal((await call('devices/' + mac.deviceID, null, pad.token)).status, 200)
  assert.equal((await call('devices', null, mac.token)).status, 401)
})

test('strict deployment check requires invitation and relay support together', () => {
  const legacy = {service:'SoSoRemote-Directory',api:1}
  assert.match(verifyStatus(legacy), /未知/)
  for (const registration of ['closed','open',undefined]) {
    assert.throws(() => verifyStatus({...legacy,registration,relay:true},true), /邀请/)
  }
  for (const relay of [false,undefined,'true']) {
    assert.throws(() => verifyStatus({...legacy,registration:'invite',relay},true), /中继/)
  }
})
