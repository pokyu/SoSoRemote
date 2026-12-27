import {WebSocket} from 'ws'
import {once} from 'node:events'
import {readFileSync} from 'node:fs'
import {randomBytes} from 'node:crypto'
import assert from 'node:assert/strict'
const base = 'http://127.0.0.1:'+process.env.TUNNEL_PORT+'/v1/'
async function send(path,user,body,headers={}) {
  if(user) headers.authorization='Bearer '+user.token
  const r=await fetch(base+path,{method:body?'POST':'GET',headers,body:body ? JSON.stringify(body) : undefined})
  assert.equal(r.status,200,path)
  return r.json()
}
const form={email:'测试',password:'a',platform:'mac',name:'A'}
const a=await send('register',null,{...form,invitation:readFileSync(0,'utf8').trim()})
const b=await send('login',null,{...form,name:'B'})
const rename = await fetch(base+'devices/'+b.deviceID,{
  method:'PATCH',headers:{authorization:'Bearer '+a.token},body:JSON.stringify({name:'Office'})
})
assert.equal(rename.status,200)
const listed=await send('heartbeat',b,{canHost:false,machineName:'Office-Mac'})
assert.equal(listed.devices.find(d=>d.id===b.deviceID).name,'Office')
await send('heartbeat',a,{canHost:true,hostname:a.deviceID+'.relay.invalid',responds:true})
const target=await send('resolve',b,{deviceID:a.deviceID})
const inbox=send('tickets/inbox',a,null,{Prefer:'relay'})
await new Promise(r=>setTimeout(r,150))
const confirm=send('tickets/confirm',b,{deviceID:a.deviceID,generation:target.generation,relay:true})
const grant=await send('tickets/redeem',a,{ticket:(await inbox).ticket,relay:true})
assert.deepEqual(await confirm,grant)
const [left,right]=await Promise.all([a,b].map(async user=>{
  const ws=new WebSocket(base.replace('http','ws')+'relay',{headers:{authorization:'Bearer '+user.token,'x-relay-id':grant.relayID}})
  assert.deepEqual((await once(ws,'message'))[0],Buffer.from([1]))
  return ws
}))
for(const [src,dst] of [[left,right],[right,left]]){
  const bytes=randomBytes(65556)
  let result=Buffer.alloc(0)
  const done=new Promise(resolve=>dst.on('message',chunk=>{
    result=Buffer.concat([result,chunk])
    if(result.length>=bytes.length)resolve()
  }))
  src.send(bytes)
  await done
  assert.deepEqual(result,bytes)
}
left.terminate()
right.terminate()
console.log('WebSocket two-Mac fixture passed')
