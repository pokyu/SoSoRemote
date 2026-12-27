import test from 'node:test'
import assert from 'node:assert/strict'
import { once } from 'node:events'
import { directory } from './directory.mjs'

test('account isolation, presence, revocation and expiry', async t => {
  let now = Date.now()
  const server = directory(':memory:', () => now).listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  async function request(method, path, body, token, expected = 200) {
    const res = await fetch('http://127.0.0.1:' + server.address().port + '/v1/' + path, {
      method, body: JSON.stringify(body), headers: token ? { Authorization: 'Bearer ' + token } : {}
    })
    assert.equal(res.status, expected)
    return res.json()
  }
  const form = { name: '工作室', platform: 'mac', email: 'a@example.org', password: 'test-only-password' }
  const mac = await request('POST', 'register', form)
  await request('POST', 'register', form, null, 409)
  await request('POST', 'login', {...form, password:'incorrect-password'}, null, 401)
  const phone = await request('POST', 'login', {...form, platform:'iPhone'})
  const other = await request('POST', 'register', {...form, email:'b@example.org'})
  const read = (user, status) => request('GET', 'devices', undefined, user.token, status)
  const remove = (user, status) => request('DELETE', 'devices/' + mac.deviceID.toUpperCase(), undefined, user.token, status)
  await request('POST', 'heartbeat', {canHost:true}, phone.token, 400)
  const resolve = (user, status) => request('POST', 'resolve', {deviceID:mac.deviceID}, user.token, status)
  await resolve(phone, 404)
  await request('POST', 'heartbeat', {canHost:true, hostname:'example.org'}, mac.token, 400)
  const publish = () => request('POST', 'heartbeat', {canHost:true, hostname:'studio.local'}, mac.token)
  await publish()
  const first = await resolve(phone)
  assert.equal(first.hostname, 'studio.local')
  assert.ok(first.generation)
  const rename = (user, name, status) => request('PATCH', 'devices/' + mac.deviceID.toUpperCase(),
    {name}, user.token, status)
  await rename(other, 'wrong', 404)
  for (const invalid of ['  ', 'x'.repeat(81), 'a\nb', null]) await rename(phone, invalid, 400)
  const before = await read(mac)
  const renamed = await rename(phone, '  家里的 Mac  ', 200)
  assert.equal(renamed.revision, before.revision + 1)
  assert.deepEqual(renamed.devices[0], {...before.devices[0], name:'家里的 Mac'})
  assert.deepEqual(await read(mac), renamed)
  assert.deepEqual(await resolve(phone), first)
  await publish()
  assert.deepEqual(await resolve(phone), first)
  await resolve(other, 404)
  await resolve(mac, 404)
  await request('POST', 'heartbeat', {canHost:false}, mac.token)
  await resolve(phone, 404)
  const snapshot = await publish()
  const second = await resolve(phone)
  assert.notEqual(second.generation, first.generation)
  assert.deepEqual(await read(phone), snapshot)
  assert.equal(snapshot.devices.length, 2)
  assert.equal(snapshot.devices[0].canHost, true)
  assert.equal(snapshot.devices[0].network, 'lan')
  assert.equal(snapshot.devices[1].network, undefined)
  assert.ok(!JSON.stringify(snapshot).includes('studio.local'))
  assert.equal(snapshot.devices[0].token, undefined)
  assert.equal((await read(other)).devices.length, 1)
  await remove(other, 404)
  const seen = snapshot.devices[0].lastSeenAt
  assert.equal(Date.parse(seen), Math.floor(now / 1000) * 1000)
  now += 46000
  assert.equal((await read(phone)).devices[0].lastSeenAt, seen)
  assert.ok(Date.parse((await read(phone)).devices[0].onlineUntil) < now)
  await resolve(phone, 404)
  await publish()
  assert.equal(Date.parse((await read(phone)).devices[0].lastSeenAt), Date.parse(seen) + 46000)
  assert.notEqual((await resolve(phone)).generation, second.generation)
  await remove(phone)
  await resolve(phone, 404)
  await read(mac, 401)
  const final = await read(phone)
  assert.equal(final.devices.length, 1)
  assert.equal(final.revision, snapshot.revision + 2)
  now += 31 * 86400000
  await read(phone, 401)
})

test('a busy account cannot consume the login budget of another account', async t => {
  let now = Date.now()
  const server = directory(':memory:', () => now).listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  const base = 'http://127.0.0.1:' + server.address().port + '/v1/'
  async function submit(route, email) {
    const response = await fetch(base + route, {
      method: 'POST',
      body: JSON.stringify({ email, password: 'directory-test-password', name: 'test', platform: 'mac' })
    })
    await response.text()
    return response
  }
  for (let i = 0; i < 20; i++) {
    const res = await submit('login', i % 2 ? ' A@example.org ' : 'a@example.org')
    assert.equal(res.status, i < 8 ? 401 : 429)
  }
  assert.equal((await submit('register', 'b@example.org')).status, 200)
  now += 12001
  const limited = await submit('register', 'a@example.org')
  assert.equal(limited.status, 429)
  assert.equal(limited.headers.get('retry-after'), '48')
  now += 47999
  assert.equal((await submit('register', 'a@example.org')).status, 200)
})

test('shared address limit leaves active device heartbeats available', async t => {
  let now = Date.now()
  const server = directory(':memory:', () => now).listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  const base = 'http://127.0.0.1:' + server.address().port + '/v1/'
  const create = i => fetch(base + 'register', {
    method: 'POST',
    body: JSON.stringify({ email: 'user' + i + '@example.org', password: 'directory-test-password',
      platform: 'iPhone', name: 'phone' })
  })
  const first = await (await create(0)).json()
  for (let i = 1; i < 31; i++) {
    const res = await create(i)
    assert.equal(res.status, 200)
    await res.text()
  }
  const pair = await Promise.all([create(31), create(32)])
  assert.deepEqual(pair.map(res => res.status).sort(), [200, 429])
  for (const res of pair) await res.text()
  const heartbeat = await fetch(base + 'heartbeat', {
    method: 'POST', headers: { authorization: 'Bearer ' + first.token }, body: '{"canHost":false}'
  })
  assert.equal(heartbeat.status, 200)
  assert.equal((await heartbeat.json()).devices.length, 1)
  now += 60000
  const next = await create(33)
  assert.equal(next.status, 200)
  await next.text()
})

test('expire old device sessions exactly once without removing offline siblings', async t => {
  let now = Date.now()
  const server = directory(':memory:', () => now).listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  const base = 'http://127.0.0.1:' + server.address().port + '/v1/'
  async function call(route, body, session, expected = 200) {
    const response = await fetch(base + route, {
      method: body ? 'POST' : 'GET',
      headers: session ? { authorization: 'Bearer ' + session.token } : {},
      body: JSON.stringify(body)
    })
    assert.equal(response.status, expected)
    return response.json()
  }
  const day = 86400000
  const form = { name:'Studio', platform:'mac', email:'expiry@example.org', password:'test-only-secret' }
  const mac = await call('register', form)
  await call('heartbeat', {canHost:true, hostname:'studio.local'}, mac)
  now += day
  const phone = await call('login', {...form, platform:'iPhone'})
  const pad = await call('login', {...form, platform:'iPad'})
  now += 29 * day - 1
  const capped = await call('heartbeat', {canHost:true, hostname:'studio.local'}, mac)
  assert.equal(capped.devices[0].lastSeenAt, null)
  const before = await call('devices', undefined, phone)
  assert.equal(before.devices.length, 3)
  assert.equal(Date.parse(before.serverTime), Math.floor(now / 1000) * 1000)
  now++
  const conditional = (user, revision) => fetch(base + 'devices', {
    headers: { authorization: 'Bearer ' + user.token, 'X-Directory-Revision': String(revision) }
  })
  const delta = await conditional(pad, before.revision)
  assert.equal(delta.status, 200)
  const after = await delta.json()
  const unchanged = await conditional(pad, after.revision)
  assert.equal(unchanged.status, 204)
  assert.equal(await unchanged.text(), '')
  const revoked = await conditional(mac, after.revision)
  assert.equal(revoked.status, 401)
  await revoked.text()
  assert.deepEqual(after.devices.map(d => d.id), [phone.deviceID, pad.deviceID])
  assert.equal(after.revision, before.revision + 1)
  assert.deepEqual(await call('devices', undefined, phone), after)
  await call('devices', undefined, mac, 401)
  await call('resolve', {deviceID:mac.deviceID}, pad, 404)
  now += day
  const fresh = await call('login', form)
  const restored = await call('devices', undefined, fresh)
  assert.deepEqual(restored.devices.map(d => d.id), [fresh.deviceID])
  assert.equal(restored.revision, after.revision + 1)
})

test('revoke other logins atomically, scoped to the confirmed membership and caller', async t => {
  const server = directory(':memory:').listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  async function call(path, body, user, status = 200) {
    const res = await fetch('http://127.0.0.1:' + server.address().port + '/v1/' + path, {
      method: body ? 'POST' : 'GET', body: JSON.stringify(body),
      headers: user ? {authorization: 'Bearer ' + user.token} : {}
    })
    assert.equal(res.status, status)
    return res.json()
  }
  const form = {email:'batch@example.org', password:'temporary-test-secret', name:'Studio', platform:'mac'}
  const mac = await call('register', form)
  const phone = await call('login', {...form, platform:'iPhone'})
  const other = await call('register', {...form, email:'separate@example.org'})
  const path = 'devices/revoke-others'
  const stale = await call('devices', undefined, phone)
  const pad = await call('login', {...form, platform:'iPad'})
  await call(path, {membership:stale.membership, keep:phone.deviceID}, phone, 409)
  const current = await call('devices', undefined, pad)
  assert.equal(current.devices.length, 3)
  const body = {membership:current.membership, keep:phone.deviceID}
  await call(path, body, undefined, 401)
  await call(path, body, mac, 400)
  await call(path, {...body, keep:other.deviceID}, other, 409)
  const before = await call('heartbeat', {canHost:true, hostname:'studio.local'}, mac)
  assert.equal(current.membership, before.membership)
  const result = await call(path, body, phone)
  assert.equal(result.revision, before.revision + 1)
  assert.deepEqual(result.devices.map(d => d.id), [phone.deviceID])
  await call('devices', undefined, mac, 401)
  await call('devices', undefined, pad, 401)
  await call('resolve', {deviceID:mac.deviceID}, phone, 404)
  await call(path, body, phone, 409)
  const updated = await call('devices', undefined, phone)
  assert.ok(Date.parse(updated.serverTime) >= Date.parse(result.serverTime))
  assert.deepEqual(updated, {...result, serverTime: updated.serverTime})
  assert.equal((await call('devices', undefined, other)).devices[0].id, other.deviceID)
})

test('one-time admission is bound to the controller, recipient and live publication', async t => {
  let now = Date.now()
  const server = directory(':memory:', () => now).listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  async function post(path, body, session, expected = 200) {
    const res = await fetch('http://127.0.0.1:' + server.address().port + '/v1/' + path, {
      method:'POST', body:JSON.stringify(body), headers:session ? {authorization:'Bearer ' + session.token} : {}
    })
    const data = await res.json()
    if (expected) assert.equal(res.status, expected, path)
    return expected ? data : res.status
  }
  const form = {name:'Studio', email:'grant@example.org', platform:'mac', password:'temporary-test-only'}
  const mac = await post('register', form)
  const peer = await post('login', form)
  const phone = await post('login', {...form, platform:'iPhone'})
  const other = await post('register', {...form, email:'different@example.org'})
  const publish = hostname => post('heartbeat', {canHost:true, hostname}, mac)
  await publish('studio.local')
  const deviceID = mac.deviceID
  const resolve = () => post('resolve', {deviceID}, phone)
  let {generation} = await resolve()
  const issue = (user = phone, status) => post('tickets', {deviceID, generation}, user, status)
  const redeem = ({ticket}, user = mac, status) => post('tickets/redeem', {ticket}, user, status)
  await issue(mac, 404)
  await issue(other, 404)
  const first = await issue()
  await redeem(first, peer, 404)
  await redeem(first, other, 404)
  await redeem(first, phone, 404)
  const race = await Promise.all([redeem(first, mac, 0), redeem(first, mac, 0)])
  assert.deepEqual(race.sort(), [200, 404])
  const replaced = await issue()
  const live = await issue()
  await redeem(replaced, mac, 404)
  assert.deepEqual(await redeem(live), {controllerID:phone.deviceID, hostID:deviceID, generation})
  const expired = await issue()
  now += 20000
  await redeem(expired, mac, 404)
  const rotated = await issue()
  await publish('new.local')
  await redeem(rotated, mac, 404)
  await issue(phone, 404)
  generation = (await resolve()).generation
  const withdrawn = await issue()
  await post('heartbeat', {canHost:false}, mac)
  await redeem(withdrawn, mac, 404)
  await publish('studio.local')
  generation = (await resolve()).generation
  now += 40000
  const offline = await issue()
  now += 5000
  await redeem(offline, mac, 404)
  await publish('studio.local')
  generation = (await resolve()).generation
  const revoked = await issue()
  const result = await post('devices/revoke-others', {keep:deviceID, membership:(await publish('studio.local')).membership}, mac)
  assert.equal(result.devices.length, 1)
  await redeem(revoked, mac, 404)
})

test('login automatically replaces only the matching account installation', async t => {
  const server = directory(':memory:').listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  async function call(method, path, body, session, expected = 200) {
    const res = await fetch('http://127.0.0.1:' + server.address().port + '/v1/' + path, {
      method, body: JSON.stringify(body), headers: session ? { Authorization: 'Bearer ' + session.token } : {}
    })
    assert.equal(res.status, expected)
    return res.json()
  }
  const form = { email: 'install@example.org', password: 'test-only-password', platform: 'mac',
    name: 'Mac', installation: '11111111-1111-4111-8111-111111111111' }
  const a = await call('POST', 'register', form)
  const b = await call('POST', 'login', {...form, installation: '22222222-2222-4222-8222-222222222222'})
  const other = await call('POST', 'register', {...form, email: 'second@example.org'})
  await call('PATCH', 'devices/' + a.deviceID, {name:'Studio'}, b)
  await call('POST', 'heartbeat', {canHost:true, hostname:'studio.local'}, a)
  await call('POST', 'login', {...form, password:'incorrect-password'}, null, 401)
  const original = (await call('GET', 'devices', undefined, a)).devices
  const picture = original.find(d => d.id === a.deviceID).pictureKey
  assert.match(picture, /^[0-9a-f]{64}$/)
  assert.notEqual(picture, original.find(d => d.id === b.deviceID).pictureKey)
  assert.notEqual(picture, (await call('GET', 'devices', undefined, other)).devices[0].pictureKey)
  const fresh = await call('POST', 'login', form)
  await call('GET', 'devices', undefined, a, 401)
  const rows = (await call('GET', 'devices', undefined, b)).devices
  assert.equal(rows.length, 2)
  const current = rows.find(row => row.id === fresh.deviceID)
  assert.notEqual(fresh.deviceID, a.deviceID)
  assert.equal(current.pictureKey, picture)
  await call('POST', 'resolve', {deviceID:a.deviceID}, b, 404)
  assert.equal(current.name, 'Studio')
  assert.equal(current.canHost, false)
  assert.equal((await call('GET', 'devices', undefined, other)).devices.length, 1)
  await call('DELETE', 'devices/' + fresh.deviceID, undefined, fresh)
  const again = await call('POST', 'login', form)
  const restored = (await call('GET', 'devices', undefined, again)).devices
  assert.equal(restored.length, 2)
  assert.equal(restored.find(d => d.id === again.deviceID).pictureKey, picture)
})

test('invite registration is atomic, expires and does not restrict subsequent logins', async t => {
  const { mkdtempSync, rmSync } = await import('node:fs')
  const { tmpdir } = await import('node:os')
  const { join } = await import('node:path')
  const { issueInvite } = await import('./directory.mjs')
  let now = Date.now()
  const folder = mkdtempSync(join(tmpdir(), 'soso-invites-'))
  const file = join(folder, 'test.db')
  t.after(() => rmSync(folder, {recursive:true, force:true}))
  assert.throws(() => directory(file, Date.now, undefined, 'typo'))
  let server
  async function start(mode) {
    server = directory(file, () => now, undefined, mode).listen(0, '127.0.0.1')
    await once(server, 'listening')
  }
  await start('invite')
  t.after(() => server.close())
  const form = {name:'Mac', platform:'mac', password:'temporary-password'}
  async function post(email, invitation, path='register') {
    const res = await fetch('http://127.0.0.1:' + server.address().port + '/v1/' + path,
      {method:'POST', body:JSON.stringify({...form, email, invitation})})
    await res.json()
    return res.status
  }
  const first = 'one@example.org', second = 'two@example.org'
  assert.equal(await post(first), 403)
  const expired = issueInvite(file, now)
  now += 86400000
  assert.equal(await post(first, expired), 403)
  const code = issueInvite(file, now)
  const statuses = await Promise.all([post(first, code), post(second, code)])
  assert.deepEqual([...statuses].sort(), [200,403])
  const [winner, other] = statuses[0] === 200 ? [first, second] : [second, first]
  const spare = issueInvite(file, now)
  assert.equal(await post(winner, spare), 409)
  assert.equal(await post(other, spare), 200)
  server.close()
  await once(server, 'close')
  await start('closed')
  assert.equal(await post('three@example.org', issueInvite(file, now)), 403)
  assert.equal(await post(winner, undefined, 'login'), 200)
})

test('password changes require current credentials, revoke siblings and isolate accounts', async t => {
  const server = directory(':memory:').listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  async function call(path, body, token, status = 200) {
    const res = await fetch('http://127.0.0.1:' + server.address().port + '/v1/' + path, {
      method:body ? 'POST':'GET', body:body ? JSON.stringify(body) : undefined,
      headers:token ? {authorization:'Bearer '+token}:{}
    })
    assert.equal(res.status,status)
    return res.json()
  }
  const form = {name:'Studio',platform:'mac',email:'studio@example.org',password:'current-secret'}
  const owner = await call('register',form)
  const phone = await call('login',{...form,platform:'iPhone'})
  const unrelated = await call('register',{...form,email:'other@example.org'})
  const change = {current:form.password, replacement:'replacement-secret'}
  await call('password',change,null,401)
  await call('password',{...change,replacement:''},owner.token,400)
  await call('password',{...change,replacement:change.current},owner.token,400)
  await call('password',{...change,current:'wrong-secret'},owner.token,403)
  assert.equal((await call('devices',null,phone.token)).devices.length,2)
  const updated = await call('password',change,owner.token)
  assert.deepEqual(updated.devices.map(d => d.id),[owner.deviceID])
  await call('devices',null,phone.token,401)
  await call('devices',null,unrelated.token)
  await call('login',form,null,401)
  const tablet = await call('login',{...form,password:change.replacement,platform:'iPad'})
  assert.equal(tablet.accountID, owner.accountID)
  assert.equal((await call('devices',null,owner.token)).devices.length,2)
})

test('concurrent password changes cannot resurrect a revoked device or accept a stale login', async t => {
  const server = directory(':memory:').listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  const form = {name:'Test',platform:'mac',email:'race@example.org',password:'current-secret'}
  async function call(path, body, token) {
    const res = await fetch('http://127.0.0.1:' + server.address().port + '/v1/' + path,{
      method:'POST', body:JSON.stringify(body),
      headers:token ? {authorization:'Bearer '+token}:{}
    })
    return {status:res.status, data:await res.json()}
  }
  const mac = (await call('register',form)).data
  const phone = (await call('login',{...form,platform:'iPhone'})).data
  const choices = [mac, phone]
  const results = await Promise.all([
    ...choices.map((session,i) => call('password',{current:form.password,replacement:'changed-secret-'+i},session.token)),
    call('login',{...form,platform:'iPad'})
  ])
  assert.deepEqual(results.slice(0,2).map(r => r.status).sort(),[200,401])
  const winner = results.findIndex(r => r.status === 200)
  const snapshot = await call('heartbeat',{canHost:false},choices[winner].token)
  assert.deepEqual(snapshot.data.devices.map(d => d.id),[choices[winner].deviceID])
  assert.ok([200,401].includes(results[2].status))
  if (results[2].status === 200) {
    assert.equal((await call('heartbeat',{canHost:false},results[2].data.token)).status,401)
  }
  assert.equal((await call('login',{...form,password:'changed-secret-'+winner})).status,200)
})

test('waiting readers see committed changes only for their account and lose access on removal', {timeout: 5000}, async t => {
  const server = directory(':memory:').listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => { server.close(); server.closeAllConnections() })
  const base = 'http://127.0.0.1:' + server.address().port + '/v1/'
  const form = {name:'Mac', platform:'mac', email:'watch@example.org', password:'test-only-password'}
  const send = async (path, body, token, method = 'POST') => {
    const response = await fetch(base + path, {method, body:JSON.stringify(body),
      headers: token ? {authorization:'Bearer ' + token} : {}})
    assert.equal(response.status, 200)
    return response.json()
  }
  const mac = await send('register', form)
  const other = await send('register', {...form, email:'other@example.org'})
  const initial = await send('devices', undefined, mac.token, 'GET')
  async function watch(revision) {
    const started = once(server, 'request')
    const result = fetch(base + 'devices', {headers: {authorization:'Bearer ' + mac.token,
      prefer:'wait=8', 'x-directory-revision':String(revision)}})
    await started
    return {result}
  }
  const pending = await watch(initial.revision)
  await send('heartbeat', {canHost:false}, other.token)
  const phone = await send('login', {...form, name:'Phone', platform:'iPhone'})
  const updated = await pending.result
  assert.equal(updated.status, 200)
  const snapshot = await updated.json()
  assert.deepEqual(snapshot.devices.map(d => d.name), ['Mac','Phone'])
  const revoked = await watch(snapshot.revision)
  await send('devices/' + mac.deviceID, undefined, phone.token, 'DELETE')
  assert.equal((await revoked.result).status, 401)
})

test('active desktop monitor reacts to withdrawal and controller removal', {timeout: 4500}, async t => {
  const server = directory(':memory:').listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => { server.close(); server.closeAllConnections() })
  const base = 'http://127.0.0.1:' + server.address().port + '/v1/'
  const send = (path, body, token) => fetch(base + path, {
    method: body ? 'POST' : 'DELETE', body: JSON.stringify(body),
    headers: token ? {authorization: 'Bearer ' + token} : {}
  })
  const form = {name:'Studio', platform:'mac', email:'monitor@example.org', password:'test-only-password'}
  const host = await (await send('register', form)).json()
  const phone = await (await send('login', {...form, platform:'iPhone'})).json()
  const target = {deviceID: host.deviceID}
  const announce = canHost => send('heartbeat', {canHost, hostname:'studio.local'}, host.token)
  async function monitor() {
    await announce(true)
    const {generation} = await (await send('resolve', target, phone.token)).json()
    assert.ok(generation)
    const started = once(server, 'request')
    const result = send('resolve', {...target, watchGeneration:generation}, phone.token)
    await started
    await send('heartbeat', {canHost:false}, phone.token)
    return {result}
  }
  const first = await monitor()
  await announce(false)
  assert.equal((await first.result).status, 404)
  const moved = await monitor()
  await send('heartbeat', {canHost:true, hostname:'new.local'}, host.token)
  assert.equal((await (await moved.result).json()).hostname, 'new.local')
  const second = await monitor()
  await send('devices/' + phone.deviceID, undefined, host.token)
  assert.equal((await second.result).status, 401)
})

test('only the configured gateway can separate source budgets, never the account budget', async t => {
  async function start(peer) {
    const server = directory(':memory:', Date.now, undefined, 'closed', peer).listen(0, '127.0.0.1')
    await once(server, 'listening')
    t.after(() => server.close())
    return async (id, address) => {
      const res = await fetch('http://127.0.0.1:' + server.address().port + '/v1/register', {
        method: 'POST', headers: {'X-Forwarded-For': address},
        body: JSON.stringify({email: id + '@example.org', password:'directory-test-password',
          platform:'mac', name:'Studio'})
      })
      await res.text()
      return res.status
    }
  }
  for (const peer of [undefined, '192.0.2.1']) {
    const direct = await start(peer)
    for (let i = 0; i < 33; i++) {
      assert.equal(await direct(i, '192.0.2.' + (i + 1)), i < 32 ? 403 : 429)
    }
  }
  const gateway = await start('127.0.0.1')
  for (let i = 0; i < 32; i++) assert.equal(await gateway(i, '192.0.2.2'), 403)
  assert.equal(await gateway(32, '192.0.2.2'), 429)
  assert.equal(await gateway(33, '192.0.2.3'), 403)
  assert.equal(await gateway(34, '192.0.2.3, 192.0.2.4'), 400)
  assert.equal(await gateway(35, 'not-an-address'), 400)
  for (let i = 0; i < 9; i++) {
    assert.equal(await gateway('same', '198.51.100.' + (i + 1)), i < 8 ? 403 : 429)
  }
})

test('Mac presence is independent of control and automatic names respect aliases', async t => {
  let now = Date.now()
  const server = directory(':memory:', () => now).listen(0,'127.0.0.1')
  await once(server,'listening')
  t.after(() => server.close())
  const call = async (path,user,body,method = body ? 'POST' : 'GET',status = 200) => {
    const res = await fetch('http://127.0.0.1:' + server.address().port + '/v1/' + path,{
      method, body:JSON.stringify(body),headers:{Authorization:'Bearer '+user?.token, Prefer:'wait=8'}
    })
    assert.equal(res.status,status)
    return res.json()
  }
  const form = {name:'Mac · 2484',email:'studio',password:'test',platform:'mac'}
  const a = await call('register',null,form)
  const b = await call('login',null,{...form,name:'Mac · B961'})
  const beat = (user,machineName) => call('heartbeat',user,{canHost:false,machineName})
  await beat(a,'Studio-Mac')
  await beat(b,'Notebook')
  now += 46000
  await call('devices',a)
  const result = await beat(b,'Notebook-2')
  assert.deepEqual(result.devices.map(d=>d.name),['Studio-Mac','Notebook-2'])
  assert.ok(result.devices.every(d=>!d.canHost && Date.parse(d.onlineUntil)>now))
  await call('resolve',a,{deviceID:b.deviceID},'POST',404)
  await call('devices/'+b.deviceID,a,{name:'办公室'},'PATCH')
  assert.equal((await beat(b,'New-Name')).devices[1].name,'办公室')
  await call('heartbeat',b,{canHost:false,machineName:'bad\nname'},'POST',400)
  await call('heartbeat',a,{canHost:true,hostname:'studio.local'})
  now += 46000
  assert.ok(Date.parse((await call('devices',a)).devices[0].onlineUntil)<now)
})
