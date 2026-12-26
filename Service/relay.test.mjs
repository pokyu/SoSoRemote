import test from 'node:test'
import assert from 'node:assert/strict'
import { request, createServer } from 'node:https'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { execFileSync } from 'node:child_process'
import { once, EventEmitter } from 'node:events'
import {randomBytes, randomUUID} from 'node:crypto'
import {relay} from './relay.mjs'

function endpoints() {
  return {hostID:randomUUID(), controllerID:randomUUID(), generation:randomUUID()}
}

test('relay configuration and global admission', t => {
  for (const rate of ['-1','', '0.2','NaN','10000']) assert.throws(() => relay(Date.now,rate), /MBPS/)
  const server = new EventEmitter()
  const pool = relay()
  pool.attach(server, () => true, () => {}, () => {})
  t.after(() => server.emit('close'))
  const first = endpoints()
  pool.issue('a', first)
  assert.throws(() => pool.issue('a', first), e => e === 409)
  for (let i=1; i<128; i++) pool.issue(randomUUID(), endpoints())
  assert.throws(() => pool.issue('b', endpoints()), e => e === 429)
})

test('TLS relay shares screen bandwidth by owner and isolates input', {timeout:15000}, async t => {
  const work = mkdtempSync(join(tmpdir(), 'soso-tls-'))
  t.after(() => rmSync(work, { recursive: true }))
  const cert = join(work, 'cert.pem')
  const key = join(work, 'key.pem')
  const config = join(work, 'openssl.cnf')
  writeFileSync(config, '[req]\ndistinguished_name=dn\n[dn]\n[extensions]\nsubjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\n')
  execFileSync('openssl', ['req', '-new', '-x509', '-newkey', 'rsa:2048', '-nodes',
    '-config', config, '-extensions', 'extensions', '-subj', '/CN=localhost',
    '-days', '1', '-keyout', key, '-out', cert], {stdio:'ignore'})
  const ca = readFileSync(cert)
  const server = createServer({key:readFileSync(key),cert:ca})
  const peers = new Map(), sockets = new Set(), revoked = new Set()
  const pool = relay(Date.now,'8')
  pool.attach(server, p => !revoked.has(p.hostID), auth => peers.get(auth), () => {})
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  t.after(() => {
    for (const socket of sockets) socket.destroy()
    server.close()
  })
  async function open(owner, reverse=false) {
    const pair = endpoints()
    const grant = pool.issue(owner,pair)
    function joinPeer(id) {
      peers.set('Bearer '+id,{owner,id})
      return new Promise((resolve,reject) => {
        const req = request({host:'127.0.0.1',port:server.address().port,ca,agent:false,
          path:'/v1/relay',signal:AbortSignal.timeout(10000),headers:{
            Connection:'Upgrade',Upgrade:'sosoremote-v1','X-Relay-ID':grant,Authorization:'Bearer '+id
          }})
        req.on('upgrade',(_,socket,head) => {
          sockets.add(socket)
          socket.on('error', () => socket.destroy())
          if (head.length) socket.unshift(head)
          resolve(socket)
        })
        req.on('response',res => reject(new Error(String(res.statusCode))))
        req.on('error',reject)
        req.end()
      })
    }
    const ids = [pair.hostID,pair.controllerID]
    const streams = await Promise.all((reverse ? ids.reverse() : ids).map(joinPeer))
    const [host,viewer] = reverse ? streams.reverse() : streams
    return {host,viewer,...pair}
  }
  const a = await open('a'), b = await open('a',true)
  pool.issue('a',endpoints())
  pool.issue('a',endpoints())
  assert.throws(() => pool.issue('a',endpoints()), e => e === 429)
  const c = await open('b')
  function send(src,dest,size) {
    const data = randomBytes(size)
    return new Promise((resolve,reject) => {
      let offset = 0
      function receive(chunk) {
        if (!chunk.equals(data.subarray(offset,offset+chunk.length))) return reject(new Error('data mismatch'))
        offset += chunk.length
        if (offset === size) {
          dest.off('data',receive)
          resolve(performance.now())
        }
      }
      dest.on('data',receive)
      src.write(data)
    })
  }
  const start = performance.now()
  const screens = [a,b,c].map(p => send(p.host,p.viewer,1048576))
  await new Promise(resolve => setTimeout(resolve,100))
  const input = await send(b.viewer,b.host,1024)
  const [x,y,z] = await Promise.all(screens)
  assert.ok(Math.max(x,y)-start >= 1950)
  assert.ok(z-start >= 940 && z < Math.max(x,y))
  assert.ok(input < Math.min(x,y,z))
  const closed = [a.host,a.viewer].map(socket => new Promise(resolve => socket.once('close',resolve)))
  a.host.write(randomBytes(262144))
  await new Promise(resolve => setTimeout(resolve,20))
  revoked.add(a.hostID)
  pool.check('a')
  await Promise.all(closed)
  pool.issue('a',endpoints())
})
