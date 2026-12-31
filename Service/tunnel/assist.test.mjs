import {test} from 'node:test'
import assert from 'node:assert/strict'
import {once} from 'node:events'
import {request} from 'node:https'
import {readFileSync,mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {execFileSync} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import {randomUUID,createECDH} from 'node:crypto'
import {setTimeout as delay} from 'node:timers/promises'
import {WebSocket} from 'ws'
import {directory} from '../directory.mjs'
import {assistance} from './assist.mjs'

const key = () => createECDH('prime256v1').generateKeys('base64','uncompressed')
function packet(id, n, count = 80) {
  const bytes = Buffer.alloc(count)
  bytes.write(id)
  bytes.writeBigUInt64BE(BigInt(n),36)
  return bytes
}
async function lab(t) {
  const cwd = mkdtempSync(join(tmpdir(),'soso-mobile-'))
  t.after(()=>rmSync(cwd,{recursive:true,force:true}))
  execFileSync('/bin/bash',[fileURLToPath(new URL('./origin-cert.sh',import.meta.url))],{cwd})
  let now = Date.now()
  const clock = () => now
  const assist = assistance({clock,invitationMs:2000,sessionMs:10000})
  const ca = readFileSync(join(cwd,'origin-cert.pem'))
  const service = directory(':memory:',clock,{cert:ca,key:readFileSync(join(cwd,'origin-key.pem'))},'open',undefined,undefined,assist)
  service.on('upgrade',(req,socket,head)=>{
    socket.on('error',()=>socket.destroy())
    assist.upgrade(req,socket,head)
  })
  service.listen(0,'127.0.0.1')
  await once(service,'listening')
  const clients = new Set()
  t.after(async ()=>{
    await Promise.all(Array.from(clients,async ws=>{
      if (ws.readyState === WebSocket.CLOSED) return
      const done = once(ws,'close')
      ws.close()
      await done
    }))
    service.close()
    service.closeAllConnections()
  })
  const port = service.address().port
  const options = {ca,servername:'localhost',host:'127.0.0.1',port,agent:false}
  const api = (path,body,token,method = body ? 'POST':'GET',expected = 200) => new Promise((resolve,reject)=>{
    const req = request({...options,path:'/v1/'+path,method,headers:token ? {authorization:'Bearer '+token} : {}},res=>{
      const parts = []
      res.on('data',chunk=>parts.push(chunk))
      res.once('end',()=>{
        if (res.statusCode !== expected) return reject(Error(path+' status '+res.statusCode))
        resolve(JSON.parse(Buffer.concat(parts)))
      })
    })
    req.on('error',reject)
    req.end(body && JSON.stringify(body))
  })
  const email = randomUUID(), password = randomUUID()
  const add = (platform, route='login', user=email, installation=randomUUID()) =>
    api(route,{email:user,password,platform,name:platform,installation})
  async function open(credential,extra={}) {
    const ws = new WebSocket('wss://127.0.0.1:'+port+'/v1/assist',{ca,servername:'localhost',
      headers:{Authorization:typeof credential === 'string' ? credential : 'Bearer '+credential.token,...extra}})
    const queue = []
    ws.on('message',(data,binary)=>queue.push(binary ? data : JSON.parse(data)))
    await once(ws,'open')
    clients.add(ws)
    return {ws,queue,send:m=>ws.send(Buffer.isBuffer(m) ? m : JSON.stringify(m)),
      take:async type=>{
        for (let i=0; i<300; i++) {
          const index = queue.findIndex(m=>type === 'binary' ? Buffer.isBuffer(m) : m.type === type)
          if (index >= 0) return queue.splice(index,1)[0]
          await delay(5)
        }
        throw Error('No '+type+' in '+queue.map(i=>i.type ?? 'record'))
      }}
  }
  return {open,api,add,advance:n=>{ now += n }}
}

test('authenticated roster, legacy membership, isolation and decline',async t=>{
  const {add,api,open} = await lab(t)
  const first = await add('android','register')
  const second = await add('iPad')
  const foreign = await add('iPhone','register',randomUUID())
  assert.equal((await api('status')).assistVersion,1)
  const list = (await api('devices',null,second.token)).devices
  assert.equal(list.length,2)
  assert.equal(list[0].deviceKind,'android')
  assert.equal(list[0].platform,'iPhone')
  assert.equal(list[0].canHost,false)
  await api('heartbeat',{canHost:true,hostname:'phone.local'},first.token,'POST',400)
  await assert.rejects(open('Bearer invalid'),/403/)
  await assert.rejects(open(first,{Origin:'https://example.com'}),/403/)
  await assert.rejects(open(await add('mac')),/403/)
  const a = await open(first)
  assert.deepEqual((await a.take('roster')).peers,[])
  const b = await open(second), c = await open(foreign)
  assert.equal((await b.take('roster')).peers[0].platform,'android')
  assert.deepEqual((await c.take('roster')).peers,[])
  for (const target of [first.deviceID,foreign.deviceID]) {
    a.send({type:'request',mode:'view',key:key(),target})
    await a.take('unavailable')
  }
  a.send({type:'request',mode:'control',key:key(),target:second.deviceID})
  await a.take('unavailable')
  b.send({type:'request',mode:'control',key:key(),target:first.deviceID})
  const {id} = await a.take('incoming')
  assert.equal((await b.take('pending')).id,id)
  b.send({type:'accept',mode:'control',key:key(),id})
  c.send({type:'end',id})
  b.send(packet(id,1))
  a.send({type:'end',id})
  assert.equal((await b.take('ended')).reason,'declined')
  assert(!a.queue.some(i=>Buffer.isBuffer(i) || i.type === 'connected'))
})
test('controlled gestures require Android consent, downgrade, role and sequence binding, revocation',async t=>{
  const {add,api,open} = await lab(t)
  const user = await add('iPhone','register'), peer = await add('android')
  const viewer = await open(user), host = await open(peer)
  for (const mode of ['view','control']) {
    viewer.send({type:'request',mode:'control',target:peer.deviceID,key:key()})
    const {id} = await host.take('incoming')
    host.send({type:'accept',mode,key:key(),id})
    assert.equal((await viewer.take('connected')).mode,mode)
    await host.take('connected')
    host.send(packet(id,2))
    host.send(packet(id,1))
    host.send(packet(id,2))
    host.send(packet(randomUUID(),3))
    host.send(packet(id,4))
    assert.deepEqual(await viewer.take('binary'),packet(id,2))
    assert.deepEqual(await viewer.take('binary'),packet(id,4))
    viewer.send({type:'displayed',id,frame:10})
    viewer.send({type:'displayed',id,frame:4,...(mode === 'control' ? {regions:1} : {})})
    viewer.send({type:'displayed',id,frame:3})
    const receipt = await host.take('displayed')
    assert.equal(receipt.frame,4)
    assert.equal(receipt.regions,mode === 'control' ? 1 : undefined)
    viewer.send(packet(id,1,2049))
    viewer.send(packet(id,2))
    viewer.send(packet(id,2))
    viewer.send(packet(id,1))
    if (mode === 'view') {
      viewer.send({type:'end',id})
      await host.take('ended')
      await viewer.take('ended')
    } else {
      assert.deepEqual(await host.take('binary'),packet(id,2))
      await api('devices/'+peer.deviceID,null,user.token,'DELETE')
      assert.equal((await viewer.take('ended')).reason,'revoked')
      await assert.rejects(open(peer),/403/)
    }
    assert(!host.queue.some(m=>Buffer.isBuffer(m) || m.type === 'displayed'))
  }
})
test('ReplayKit ticket is single-use, view only, app may detach, session expires',async t=>{
  const {add,open,advance} = await lab(t)
  const user = await add('android','register'), peer = await add('iPhone')
  const viewer = await open(user), host = await open(peer)
  viewer.send({type:'request',target:peer.deviceID,key:key(),mode:'view'})
  const {id} = await host.take('incoming')
  host.send({type:'accept',id,key:key(),mode:'view'})
  host.send({type:'prepare',id})
  const {ticket} = await host.take('prepared')
  assert(!viewer.queue.some(m=>m.type === 'connected'))
  host.ws.close()
  await once(host.ws,'close')
  const ext = await open('Broadcast '+ticket)
  assert.equal((await ext.take('broadcast')).id,id)
  await assert.rejects(open('Broadcast '+ticket),/403/)
  ext.send({type:'accept',id,key:key(),mode:'control'})
  ext.send({type:'accept',id,key:key(),mode:'view'})
  assert.equal((await viewer.take('connected')).mode,'view')
  const resumed = await open(peer)
  assert.equal((await resumed.take('sharing')).id,id)
  resumed.send(packet(id,1))
  ext.send(packet(id,2))
  assert.deepEqual(await viewer.take('binary'),packet(id,2))
  advance(10500)
  ext.send(packet(id,3))
  assert.equal((await viewer.take('ended')).reason,'timeout')
  assert(!viewer.queue.some(Buffer.isBuffer))
})
test('pending expiry and viewer disconnect invalidate broadcast handoff',async t=>{
  const {add,open,advance} = await lab(t)
  const user = await add('iPhone','register'), peer = await add('iPad')
  const viewer = await open(user), host = await open(peer)
  for (const reason of ['timeout','disconnected']) {
    viewer.send({type:'request',target:peer.deviceID,key:key(),mode:'view'})
    const {id} = await host.take('incoming')
    host.send({type:'prepare',id})
    const {ticket} = await host.take('prepared')
    if (reason === 'timeout') advance(3000)
    else { viewer.ws.close(); await once(viewer.ws,'close') }
    await assert.rejects(open('Broadcast '+ticket),/403/)
    assert.equal((await host.take('ended')).reason,reason)
  }
})

test('single opaque path offer per endpoint, after acceptance only, never to another account',async t=>{
  const {add,open} = await lab(t)
  const user = await add('iPhone','register'), peer = await add('android')
  const viewer = await open(user), host = await open(peer)
  const outsider = await open(await add('iPad','register',randomUUID()))
  viewer.send({type:'request',mode:'control',target:peer.deviceID,key:key()})
  const {id} = await host.take('incoming')
  const offer = {type:'candidate',id,hint:Buffer.alloc(34,8).toString('base64')}
  host.send(offer)
  host.send({type:'accept',mode:'control',key:key(),id})
  await viewer.take('connected')
  await host.take('connected')
  assert(!viewer.queue.some(m=>m.type === 'candidate'))
  viewer.send({...offer,hint:'bad'})
  viewer.send({...offer,id:randomUUID()})
  outsider.send(offer)
  viewer.send({...offer,canFallback:true})
  viewer.send(offer)
  assert.deepEqual(await host.take('candidate'),offer)
  host.send(offer)
  assert.deepEqual(await viewer.take('candidate'),offer)
  const fallback = {type:'fallback',id}
  outsider.send(fallback)
  host.send({...fallback,id:randomUUID()})
  host.send(fallback)
  host.send(fallback)
  assert.deepEqual(await viewer.take('fallback'),fallback)
  viewer.send(fallback)
  viewer.send({type:'end',id})
  await host.take('ended')
  assert(!host.queue.some(m=>m.type === 'candidate'))
  assert(!outsider.queue.some(m=>m.type === 'candidate'))
  for (const c of [viewer,host,outsider]) assert(!c.queue.some(m=>m.type === 'fallback'))
})

test('only the Android host may pause an unapproved control request for Settings',async t=>{
  const {add,open,advance} = await lab(t)
  const user = await add('iPad','register'), peer = await add('android')
  const viewer = await open(user), host = await open(peer)
  const offer = key()
  viewer.send({type:'request',mode:'control',target:peer.deviceID,key:offer})
  const prompt = await host.take('incoming')
  const {id} = prompt
  assert.equal(prompt.canPauseForSettings,true)
  viewer.send({type:'settings',id})
  const left = once(host.ws,'close')
  host.send({type:'settings',id})
  await left
  assert.equal(viewer.ws.readyState,WebSocket.OPEN)
  advance(1400)
  const other = await open(await add('android'))
  await other.take('roster')
  assert(!other.queue.some(m=>m.type === 'incoming'))
  const returned = await open(peer)
  assert.deepEqual(await returned.take('incoming'),prompt)
  assert(!viewer.queue.some(m=>m.type === 'ended' || m.type === 'connected'))
  viewer.send(packet(id,1))
  returned.send({type:'accept',id,mode:'view',key:key()})
  assert.equal((await viewer.take('connected')).mode,'view')
  await returned.take('connected')
  returned.send({type:'settings',id})
  returned.send(packet(id,1))
  assert.deepEqual(await viewer.take('binary'),packet(id,1))
  assert(!returned.queue.some(m=>Buffer.isBuffer(m)))
  returned.ws.close()
  assert.equal((await viewer.take('ended')).reason,'disconnected')
})

test('a Settings return cannot revive expired, cancelled or revoked invitations',async t=>{
  const {add,api,open,advance} = await lab(t)
  const user = await add('android','register'), peer = await add('android')
  const viewer = await open(user)
  let host = await open(peer)
  for (const reason of ['timeout','cancelled','revoked']) {
    viewer.send({type:'request',mode:'control',target:peer.deviceID,key:key()})
    const {id} = await host.take('incoming')
    advance(1700)
    const left = once(host.ws,'close')
    host.send({type:'settings',id})
    await left
    if (reason === 'timeout') advance(305)
    if (reason === 'cancelled') viewer.send({type:'end',id})
    if (reason === 'revoked') await api('devices/'+peer.deviceID,null,user.token,'DELETE')
    if (reason !== 'timeout') assert.equal((await viewer.take('ended')).reason,reason)
    if (reason === 'revoked') {
      await assert.rejects(open(peer),/403/)
      break
    }
    host = await open(peer)
    await host.take('roster')
    if (reason === 'timeout') assert.equal((await viewer.take('ended')).reason,reason)
    assert(!host.queue.some(m=>m.type === 'incoming' || m.type === 'connected'))
  }
})

const macViewer = {'X-SoSoRemote-Assist':'mac-viewer'}

test('Mac viewers never become targets, never break old rosters and only invite upgraded same-account phones',async t=>{
  const {add,open,api} = await lab(t)
  const mac = await add('mac','register'), mac2 = await add('mac'), mobile = await add('android')
  const old = await add('iPhone'), other = await add('android','register',randomUUID())
  await assert.rejects(open(mac,{'X-SoSoRemote-Assist':'unknown'}),/403/)
  const legacy = await open(old), host = await open(mobile,macViewer)
  await open(other,macViewer)
  const viewer = await open(mac,macViewer), laptop = await open(mac2,macViewer)
  for (const desktop of [viewer,laptop]) {
    const {peers} = await desktop.take('roster')
    assert.equal(peers.length,2)
    assert.equal(peers.find(p=>p.id===mobile.deviceID).acceptsMac,true)
    assert.equal(peers.find(p=>p.id===old.deviceID).acceptsMac,false)
  }
  for (const c of [legacy,host]) {
    for (const r of c.queue.filter(m=>m.type==='roster')) {
      assert(!r.peers.some(p=>p.platform==='mac' || 'acceptsMac' in p))
    }
    c.send({type:'request',key:key(),mode:'view',target:mac.deviceID})
    assert.equal((await c.take('unavailable')).reason,'offline')
  }
  for (const target of [mac2.deviceID,other.deviceID,mac.deviceID]) {
    viewer.send({type:'request',target,key:key(),mode:'view'})
    assert.equal((await viewer.take('unavailable')).reason,'offline')
  }
  viewer.send({type:'request',target:old.deviceID,key:key(),mode:'view'})
  assert.equal((await viewer.take('unavailable')).reason,'upgrade')
  assert(!legacy.queue.some(m=>m.type==='incoming'))
  viewer.send({type:'request',target:mobile.deviceID,key:key(),mode:'control'})
  const {id,peer} = await host.take('incoming')
  assert.equal(peer.id,mac.deviceID)
  assert.equal(peer.platform,'mac')
  viewer.send({type:'accept',mode:'control',key:key(),id})
  viewer.send(packet(id,1))
  laptop.send({type:'request',target:mobile.deviceID,key:key(),mode:'control'})
  assert.equal((await laptop.take('unavailable')).reason,'busy')
  host.send({type:'accept',mode:'control',key:key(),id})
  assert.equal((await host.take('connected')).peer.platform,'mac')
  assert.equal((await viewer.take('connected')).peer.id,mobile.deviceID)
  viewer.send(packet(id,2))
  assert.deepEqual(await host.take('binary'),packet(id,2))
  host.send(packet(id,3))
  assert.deepEqual(await viewer.take('binary'),packet(id,3))
  await api('devices/'+mac.deviceID,null,mobile.token,'DELETE')
  assert.equal((await host.take('ended')).reason,'revoked')
  await assert.rejects(open(mac,macViewer),/403/)
  assert(!legacy.queue.some(m=>m.type==='roster' && m.peers.some(p=>p.platform==='mac')))
})

test('Mac request cannot restore an incompatible host, override view-only, or inject into Apple broadcasts',async t=>{
  const {add,open} = await lab(t)
  const mac = await add('mac','register'), mobile = await add('android'), apple = await add('iPad')
  const host = await open(mobile,macViewer), viewer = await open(mac,macViewer), pad = await open(apple,macViewer)
  viewer.send({type:'request',mode:'control',key:key(),target:mobile.deviceID})
  const first = await host.take('incoming')
  host.send({type:'settings',id:first.id})
  await once(host.ws,'close')
  const old = await open(mobile)
  assert.equal((await viewer.take('ended')).reason,'upgrade')
  assert(!old.queue.some(m=>m.type==='incoming'))
  const phone = await open(mobile,macViewer)
  await phone.take('roster')
  viewer.send({type:'request',mode:'control',key:key(),target:mobile.deviceID})
  const second = await phone.take('incoming')
  phone.send({type:'accept',mode:'view',key:key(),id:second.id})
  assert.equal((await viewer.take('connected')).mode,'view')
  viewer.send(packet(second.id,2))
  viewer.send({type:'end',id:second.id})
  await phone.take('ended')
  await viewer.take('ended')
  assert(!phone.queue.some(Buffer.isBuffer))
  viewer.send({type:'request',mode:'control',key:key(),target:apple.deviceID})
  assert.equal((await viewer.take('unavailable')).reason,'offline')
  viewer.send({type:'request',mode:'view',key:key(),target:apple.deviceID})
  const {id,peer,mode} = await pad.take('incoming')
  assert.equal(peer.platform,'mac')
  assert.equal(mode,'view')
  pad.send({type:'prepare',id})
  const {ticket} = await pad.take('prepared')
  const ext = await open('Broadcast '+ticket)
  assert.equal((await ext.take('broadcast')).peer.id,mac.deviceID)
  ext.send({type:'accept',id,mode:'view',key:key()})
  assert.equal((await viewer.take('connected')).mode,'view')
  viewer.send(packet(id,1))
  ext.send(packet(id,2))
  assert.deepEqual(await viewer.take('binary'),packet(id,2))
  viewer.ws.close()
  assert.equal((await ext.take('ended')).reason,'disconnected')
  assert(!ext.queue.some(Buffer.isBuffer))
})
