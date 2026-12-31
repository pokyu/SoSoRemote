import {execFileSync} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import {X509Certificate,createHash} from 'node:crypto'
import {createServer} from 'node:http'
import {request} from 'node:https'
import {readFileSync, writeFileSync, renameSync} from 'node:fs'
import {once} from 'node:events'
import {isIP} from 'node:net'
import {WebSocketServer, createWebSocketStream} from 'ws'
import {directory} from '../directory.mjs'
import {relay} from '../relay.mjs'
import {assistance} from './assist.mjs'

process.umask(0o077)
const host = '127.0.0.1'
const renew = () => execFileSync('/bin/bash',[fileURLToPath(new URL('./origin-cert.sh',import.meta.url))])
renew()
const cert = readFileSync('origin-cert.pem')
const transport = relay()
const assist = assistance()
transport.originCertificateSHA256 = createHash('sha256').update(new X509Certificate(cert).raw).digest('base64')
const backend = directory('accounts.sqlite', Date.now, {cert,key:readFileSync('origin-key.pem')},
  'invite',host,transport,assist)
backend.listen(0,host)
await once(backend,'listening')
// Same-user local clients may use the existing TLS listener. Never expose
// this hint over HTTP. Network clients still go through the public gateway.
const hint = 'origin-port.'+process.pid
writeFileSync(hint, String(backend.address().port), {mode:0o600,flag:'wx'})
renameSync(hint,'origin-port')
const options = {host,port:backend.address().port,ca:cert,servername:'localhost',agent:false}
// Rotate before expiry without interrupting active relay streams.
setInterval(() => {
  try {
    renew()
    const next = readFileSync('origin-cert.pem')
    if (next.equals(options.ca)) return
    const fingerprint = createHash('sha256').update(new X509Certificate(next).raw).digest('base64')
    backend.setSecureContext({cert:next,key:readFileSync('origin-key.pem')})
    options.ca = next
    transport.originCertificateSHA256 = fingerprint
  } catch {
    console.error('Origin certificate renewal failed, retrying tomorrow')
  }
},86400000).unref()
const headers = req => {
  const ip = req.headers['cf-connecting-ip']
  const filtered = {'x-forwarded-for':isIP(ip) ? ip : host}
  for (const key of ['authorization','prefer','x-directory-revision','x-relay-id','content-type']) {
    if (req.headers[key]) filtered[key] = req.headers[key]
  }
  return filtered
}
const gateway = createServer((req,res) => {
  if (!req.url.startsWith('/v1/') || !(['GET','POST'].includes(req.method) ||
      (['PATCH','DELETE'].includes(req.method) && /^\/v1\/devices\/[a-f0-9-]{36}$/i.test(req.url)))) {
    res.writeHead(404).end()
    return
  }
  const upstream = request({...options,method:req.method,path:req.url,headers:headers(req)}, response => {
    res.writeHead(response.statusCode,{'content-type':'application/json','cache-control':'no-store'})
    response.pipe(res)
    response.on('error',()=>res.destroy())
  })
  upstream.on('error',()=>res.destroy())
  res.once('close',()=>upstream.destroy())
  req.pipe(upstream)
})
const server = new WebSocketServer({noServer:true,maxPayload:262144,perMessageDeflate:false})
gateway.on('upgrade',(req,socket,head)=>{
  socket.on('error',()=>socket.destroy())
  if (req.url === '/v1/assist') return assist.upgrade(req,socket,head)
  if (req.url !== '/v1/relay' || req.headers.origin || head.length ||
      req.headers.upgrade?.toLowerCase() !== 'websocket') return socket.destroy()
  const upstream = request({...options,path:'/v1/relay',headers:{...headers(req),
    connection:'Upgrade',upgrade:'sosoremote-v1','x-relay-keepalive':'1'}})
  socket.once('close',()=>upstream.destroy())
  upstream.on('error',()=>socket.destroy())
  upstream.on('response',response=>{
    response.resume()
    socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')
  })
  upstream.on('upgrade',(_,peer,buffer)=>{
    peer.on('error',()=>socket.destroy())
    peer.once('close',()=>socket.destroy())
    socket.once('close',()=>peer.destroy())
    if (socket.destroyed) return peer.destroy()
    server.handleUpgrade(req,socket,head,ws=>{
      const stream = createWebSocketStream(ws)
      stream.on('error',()=>peer.destroy())
      ws.once('close',()=>peer.destroy())
      ws.send(Buffer.from([1]))
      if (buffer.length) ws.send(buffer)
      peer.pipe(stream).pipe(peer)
    })
  })
  upstream.end()
})
gateway.listen(Number(process.env.TUNNEL_PORT ?? 47880),host)
