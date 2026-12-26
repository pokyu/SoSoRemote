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
  const snapshot = await request('POST', 'heartbeat', {canHost:true}, mac.token)
  assert.deepEqual(await read(phone), snapshot)
  assert.equal(snapshot.devices.length, 2)
  assert.equal(snapshot.devices[0].canHost, true)
  assert.equal(snapshot.devices[0].token, undefined)
  assert.equal((await read(other)).devices.length, 1)
  await remove(other, 404)
  now += 46000
  assert.ok(Date.parse((await read(phone)).devices[0].onlineUntil) < now)
  await remove(phone)
  await read(mac, 401)
  const final = await read(phone)
  assert.equal(final.devices.length, 1)
  assert.equal(final.revision, snapshot.revision + 1)
  now += 31 * 86400000
  await read(phone, 401)
})
