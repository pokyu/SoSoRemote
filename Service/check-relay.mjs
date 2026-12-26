// Integration test on the private loopback fixture created by check-compose.sh.
import { request } from 'node:https'
import { once } from 'node:events'
import { readFileSync } from 'node:fs'
import { randomUUID, randomBytes } from 'node:crypto'
import { setTimeout as sleep } from 'node:timers/promises'
import assert from 'node:assert/strict'

const options = {hostname:'127.0.0.1', servername:process.env.SERVICE_NAME, port:process.env.SERVICE_PORT, agent:false}
const form = {email:'relay@example.invalid',password:randomUUID(),name:'Studio',platform:'mac'}
function send(path, user, body, extra={}, expected=200) {
  return new Promise((resolve,reject) => {
    const req = request({...options,path:'/v1/'+path,method:body?'POST':'GET',signal:AbortSignal.timeout(10000),
      headers:{host:options.servername,...(user?{authorization:'Bearer '+user.token}:{}),...extra}})
    req.on('error',reject)
    req.on('upgrade',(res,socket,head) => {
      socket.on('error', () => socket.destroy())
      if (head.length) socket.unshift(head)
      if (expected !== 101) { socket.destroy(); reject(new Error('unexpected upgrade')); return }
      socket.keepaliveNegotiated = res.headers['x-relay-keepalive']
      resolve(socket)
    })
    req.on('response',async res => {
      try {
        let data = ''
        for await (const part of res) data += part
        assert.equal(res.statusCode,expected,path)
        resolve(data ? JSON.parse(data) : null)
      } catch (error) { reject(error) }
    })
    req.end(body ? JSON.stringify(body) : undefined)
  })
}
const mac = await send('register',null,{...form,invitation:readFileSync(0,'utf8').trim()})
const phone = await send('login',null,{...form,platform:'iPhone'})
const pad = await send('login',null,{...form,platform:'iPad'})
await send('heartbeat',mac,{canHost:true,hostname:'studio.local',responds:true})
const target = await send('resolve',phone,{deviceID:mac.deviceID})
const state = async () => (await send('devices',pad)).devices.find(d => d.id === mac.deviceID).relayStatus
assert.equal(await state(), 'off')
const grant = async (allow = true) => {
  const inbox = send('tickets/inbox',mac,null,{Prefer:'relay'})
  await sleep(150)
  assert.equal(await state(), 'ready')
  const confirm = send('tickets/confirm',phone,{deviceID:mac.deviceID,generation:target.generation,relay:true},{},allow ? 200 : 403)
  const offer = await inbox
  assert.ok(offer.relay && offer.controllerID===phone.deviceID)
  if (!allow) {
    await send('tickets/redeem',mac,{ticket:offer.ticket}, {},403)
    await confirm
    return
  }
  const accepted = await send('tickets/redeem',mac,{ticket:offer.ticket,relay:true})
  assert.ok(accepted.relayID)
  assert.deepEqual(accepted,await confirm)
  return accepted.relayID
}
const join = (user,id,status=101,modern=true) => send('relay',user,null,{
  ...(modern ? {'X-Relay-Keepalive':'1'} : {}), Connection:'Upgrade', Upgrade:'sosoremote-v1', 'X-Relay-ID':id
},status)
async function transfer(from,to,bytes) {
  const chunks = []
  const received = new Promise((resolve,reject) => {
    let n = 0
    function read(chunk) {
      n += chunk.length
      chunks.push(chunk)
      if (n >= bytes.length) {
        to.off('data',read)
        to.off('close',reject)
        resolve(Buffer.concat(chunks))
      }
    }
    to.once('close',reject)
    to.on('data',read)
  })
  from.write(bytes)
  assert.ok(bytes.equals(await received))
}
const deadline = setTimeout(() => { throw new Error('relay check timed out') },15000)
await grant(false)
const first = await grant()
const [left,right] = await Promise.all([join(mac,first),join(phone,first)])
const renewed = send('tickets/inbox',mac,null,{Prefer:'relay'})
await sleep(150)
assert.equal(await state(), 'busy')
await send('tickets/confirm',pad,{deviceID:mac.deviceID,generation:target.generation,relay:true},{},409)
const ended = once(left,'close')
left.resume()
right.destroy()
await ended
assert.equal(await state(), 'ready')
const id = await grant()
assert.equal((await renewed).ticket, null)
assert.equal(await state(), 'busy')
await join(pad,id,403)
const [host,viewer] = await Promise.all([join(mac,id),join(phone,id)])
assert.equal(host.keepaliveNegotiated, '1')
assert.equal(viewer.keepaliveNegotiated, '1')
await join(phone,id,403)
await Promise.all([transfer(host,viewer,randomBytes(1024*1024)), transfer(viewer,host,Buffer.from('设计评审'))])
const closed = Promise.all([once(host,'close'),once(viewer,'close')])
await send('heartbeat',mac,{canHost:false})
await closed
assert.equal(await state(), 'off')
await join(mac,id,403)
await send('heartbeat',mac,{canHost:true,hostname:'studio.local',responds:true})
Object.assign(target,await send('resolve',phone,{deviceID:mac.deviceID}))
const another = await grant()
const [a,b] = await Promise.all([join(mac,another),join(phone,another,101,false)])
assert.equal(a.keepaliveNegotiated, undefined)
assert.equal(b.keepaliveNegotiated, undefined)
a.resume()
b.resume()
const revoked = Promise.all([once(a,'close'),once(b,'close')])
const snapshot = await send('devices',mac)
await send('devices/revoke-others',mac,{keep:mac.deviceID,membership:snapshot.membership})
await revoked
await join(phone,another,403)
clearTimeout(deadline)
console.log('Relay passed: authenticated pair, third device refused, duplex binary data, host consent, withdrawal, controller removal and replay rejection')
