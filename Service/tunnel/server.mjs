import {createServer} from 'node:http'
import {request} from 'node:https'
import {readFileSync} from 'node:fs'
import {once} from 'node:events'
import {isIP} from 'node:net'
import {WebSocketServer, createWebSocketStream} from 'ws'
import {directory} from '../directory.mjs'
import {relay} from '../relay.mjs'

process.umask(0o077)
const host = '127.0.0.1'
const cert = readFileSync('cert.pem')
const backend = directory('accounts.sqlite', Date.now, {cert,key:readFileSync('key.pem')},
  'invite',host,relay())
backend.listen(0,host)
await once(backend,'listening')
const options = {host,port:backend.address().port,ca:cert,servername:'localhost',agent:false}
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
