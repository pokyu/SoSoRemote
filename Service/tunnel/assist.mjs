import {randomBytes,randomUUID} from 'node:crypto'
import {WebSocketServer,WebSocket} from 'ws'

const frameLimit = 512 * 1024
// macOS is an initiator only. Older phone clients reject the entire
// roster if a desktop appears, and cannot decode a desktop invitation.
const isPhone = device => ['android','iPhone','iPad'].includes(device.platform)
const brief = ({id,name,platform}) => ({id,name,platform})
function publicKey(value) {
  if (typeof value !== 'string' || value.length !== 88) return false
  const bytes = Buffer.from(value,'base64')
  return bytes.length === 65 && bytes[0] === 4 && bytes.toString('base64') === value
}

// Only a current, foreground account connection can invite another phone.
// The one-use Broadcast credential carries no account or invitation rights.
export function assistance({clock = Date.now, invitationMs = 90000, sessionMs = 900000} = {}) {
  const server = new WebSocketServer({noServer:true,maxPayload:frameLimit,perMessageDeflate:false})
  const online = new Map(), busy = new Map(), tickets = new Map(), invites = new Map()
  let authenticate, member, stopped = false

  function send(client, value) {
    const ws = client?.ws
    if (!ws || ws.readyState !== WebSocket.OPEN) return
    if (ws.bufferedAmount > frameLimit * 2) return ws.terminate()
    ws.send(JSON.stringify(value))
  }
  function roster(owner) {
    if (stopped) return
    const group = Array.from(online.values()).filter(c => c.device.owner === owner)
    const phones = group.filter(c => isPhone(c.device))
    const peers = phones.map(({device}) => ({...brief(device),busy:busy.has(device.id)}))
    const targets = peers.map((p,i) => ({...p,acceptsMac:phones[i].macViewer}))
    for (const c of group) {
      send(c,{type:'roster',peers:c.device.platform === 'mac' ? targets : peers.filter(p => p.id !== c.device.id)})
    }
  }
  function finish(s, reason) {
    if (!s || busy.get(s.viewer.id) !== s) return
    busy.delete(s.viewer.id)
    busy.delete(s.host.id)
    tickets.delete(s.ticket)
    for (const c of [online.get(s.viewer.id),online.get(s.host.id),s.extension]) {
      send(c,{type:'ended',id:s.id,reason})
    }
    s.extension?.ws.close(1000,'Ended')
    roster(s.host.owner)
  }
  function detach(c, reason) {
    const id = c.device.id
    const s = busy.get(id)
    if (c.broadcast) {
      if (s?.extension === c) finish(s,reason)
    } else if (online.get(id) === c) {
      online.delete(id)
      // A mobile host may explicitly leave to approve an OS permission.
      // Keep only the original, unaccepted invitation until its deadline.
      // ReplayKit may also run independently of its containing app.
      const away = s?.host.id === id && (s.ticket || s.extension || (!s.active && s.inSettings))
      if (s && !away) finish(s,reason)
      else roster(c.device.owner)
    }
  }
  function valid(s) {
    if (!s) return false
    if (clock() >= s.until) { finish(s,'timeout'); return false }
    if (!member(s.viewer) || !member(s.host)) { finish(s,'revoked'); return false }
    return true
  }
  function check(owner) {
    if (stopped) return
    let changed = false
    for (const c of online.values()) {
      if (c.device.owner !== owner) continue
      const current = member(c.device)
      if (!current) {
        finish(busy.get(c.device.id),'revoked')
        detach(c,'revoked')
        c.ws.close(4001,'Revoked')
      } else if (c.device.name !== current.name) { c.device = current; changed = true }
    }
    for (const s of new Set(busy.values())) if (s.host.owner === owner) valid(s)
    if (changed) roster(owner)
  }
  function incoming(c,s) {
    const setup = s.mode === 'control' && s.host.platform === 'android'
    send(c,{type:'incoming',id:s.id,mode:s.mode,key:s.viewerKey,peer:brief(s.viewer),
      ...(setup ? {canPauseForSettings:true} : {})})
  }
  function invite(c, msg) {
    const viewer = c.device
    const target = online.get(msg.target)
    const host = target?.device
    const fail = reason => send(c,{type:'unavailable',reason})
    if (!host || !isPhone(host) || host.id === viewer.id || host.owner !== viewer.owner || !member(host) ||
        !publicKey(msg.key) || (msg.mode !== 'view' && !(msg.mode === 'control' && host.platform === 'android'))) {
      return fail('offline')
    }
    if (viewer.platform === 'mac' && !target.macViewer) return fail('upgrade')
    if (busy.has(viewer.id) || busy.has(host.id)) return fail('busy')
    const now = clock()
    const recent = (invites.get(viewer.id) ?? []).filter(t => now - t < 60000)
    if (recent.length >= 6) return fail('slow')
    invites.set(viewer.id,[...recent,now])
    const s = {viewer,host,id:randomUUID(),mode:msg.mode,viewerKey:msg.key,until:now+invitationMs,
      frame:0n,touch:0n,displayed:0,active:false}
    busy.set(viewer.id,s)
    busy.set(host.id,s)
    send(c,{type:'pending',id:s.id,mode:s.mode,peer:brief(host)})
    incoming(online.get(host.id),s)
    roster(viewer.owner)
  }
  function signal(c, msg) {
    if (!msg || typeof msg.type !== 'string') return c.ws.close(4000,'Invalid')
    if (msg.type === 'request' && !c.broadcast) return invite(c,msg)
    const s = busy.get(c.device.id)
    if (!s || s.id !== msg.id || !valid(s)) return
    if (msg.type === 'end') return finish(s,s.active ? 'ended' : c.device.id === s.host.id ? 'declined' : 'cancelled')
    // Endpoints exchange one encrypted public mapping after local consent.
    // The server never interprets it or forwards anything to a supplied IP.
    // A stalled public path is terminal for this invitation. Notify the
    // other endpoint before forwarding retry frames on the reliable path.
    if (s.active && !s.relayOnly && msg.type === 'fallback') {
      const viewer = c.device.id === s.viewer.id
      const host = s.extension ?? online.get(s.host.id)
      if (!viewer && host !== c) return
      s.relayOnly = true
      if (viewer ? s.hostFallback : s.viewerFallback) {
        send(viewer ? host : online.get(s.viewer.id),{type:'fallback',id:s.id})
      }
      return
    }
    if (s.active && !s.relayOnly && msg.type === 'candidate') {
      const viewer = c.device.id === s.viewer.id
      if (!viewer && (s.extension ?? online.get(s.host.id)) !== c) return
      const slot = viewer ? 'viewerCandidate' : 'hostCandidate'
      if (s[slot] || typeof msg.hint !== 'string' || !/^[A-Za-z0-9+/]{46}==$/.test(msg.hint)) return
      s[slot] = true
      s[viewer ? 'viewerFallback' : 'hostFallback'] = msg.canFallback === true
      send(viewer ? s.extension ?? online.get(s.host.id) : online.get(s.viewer.id),
        {type:'candidate',id:s.id,hint:msg.hint})
      return
    }
    if (s.active && msg.type === 'displayed' && c.device.id === s.viewer.id &&
        Number.isSafeInteger(msg.frame) && msg.frame > s.displayed && BigInt(msg.frame) <= s.frame) {
      s.displayed = msg.frame
      const receipt = {type:'displayed',id:s.id,frame:msg.frame}
      // Only upgraded viewers can apply a cumulative region to an image
      // newer than the sender's last acknowledgement. Omit it for old clients.
      if (s.host.platform === 'android' && msg.regions === 1) receipt.regions = 1
      return send(s.extension ?? online.get(s.host.id),receipt)
    }
    if (s.active || c.device.id !== s.host.id) return
    const android = s.host.platform === 'android'
    if (msg.type === 'settings' && android && s.mode === 'control' && !c.broadcast) {
      // Android may freeze the app in Settings, so deliberately detach
      // instead of relying on a background ping. No media or permission
      // is retained and the invitation lifetime is never extended.
      s.inSettings = true
      detach(c,'disconnected')
      c.ws.close(1000,'Settings')
      return
    }
    if (msg.type === 'prepare' && !android && !c.broadcast && !s.ticket && !s.extension) {
      s.ticket = randomBytes(32).toString('base64url')
      tickets.set(s.ticket,s)
      s.until = clock() + Math.min(60000,invitationMs)
      return send(c,{type:'prepared',id:s.id,ticket:s.ticket,ttl:s.until - clock()})
    }
    if (msg.type !== 'accept' || (!android && s.extension !== c) || !publicKey(msg.key) ||
        !(msg.mode === 'view' || (android && s.mode === 'control' && msg.mode === 'control'))) return
    s.active = true
    s.mode = msg.mode
    s.until = clock() + sessionMs
    send(online.get(s.viewer.id),{type:'connected',id:s.id,mode:s.mode,key:msg.key,peer:brief(s.host)})
    send(c,{type:'connected',id:s.id,mode:s.mode,key:s.viewerKey,peer:brief(s.viewer)})
    if (c.broadcast) send(online.get(s.host.id),{type:'sharing',id:s.id,peer:brief(s.viewer)})
  }

  // Opaque records are scoped to the current pair. The endpoints bind this
  // entire header into AES-GCM and enforce independent sequence numbers too.
  function route(c, data) {
    const s = busy.get(c.device.id)
    if (!s?.active || data.length < 61 || data.toString('latin1',0,36) !== s.id) return
    const viewer = c.device.id === s.viewer.id
    if (viewer && (s.mode !== 'control' || s.host.platform !== 'android' || data.length > 2048)) return
    if (!viewer && (s.extension ?? online.get(s.host.id)) !== c) return
    const key = viewer ? 'touch' : 'frame'
    const seq = data.readBigUInt64BE(36)
    if (seq <= s[key] || seq > BigInt(Number.MAX_SAFE_INTEGER) || !valid(s)) return
    s[key] = seq
    const peer = viewer ? online.get(s.host.id) : online.get(s.viewer.id)
    if (!peer || peer.ws.readyState !== WebSocket.OPEN) return finish(s,'disconnected')
    // Prefer a recent frame. Do not replay stale touches after a stalled link.
    if (peer.ws.bufferedAmount > (viewer ? 8192 : 131072)) return
    peer.ws.send(data,{binary:true})
  }
  function attach(ws, device, broadcast, macViewer) {
    const c = {ws,device,macViewer,broadcast:!!broadcast,last:clock(),window:clock(),count:0}
    ws.on('error',()=>ws.terminate())
    ws.on('close',()=>detach(c,'disconnected'))
    ws.on('pong',()=>{ c.last = clock() })
    ws.on('message',(buf,binary)=>{
      if (stopped || ws.readyState !== WebSocket.OPEN) return
      if (c.broadcast ? busy.get(device.id)?.extension !== c : online.get(device.id) !== c) return ws.terminate()
      const now = clock()
      if (now - c.window >= 1000) { c.count = 0; c.window = now }
      if (++c.count > 72 || (!binary && buf.length > 2048)) return ws.close(4000,'Limit')
      if (binary) return route(c,buf)
      if (!member(c.device)) return ws.close(4001,'Revoked')
      let msg
      try { msg = JSON.parse(buf.toString()) } catch { return ws.close(4000,'Invalid') }
      signal(c,msg)
    })
    if (broadcast) {
      tickets.delete(broadcast.ticket)
      delete broadcast.ticket
      broadcast.extension = c
      send(c,{type:'broadcast',id:broadcast.id,peer:brief(broadcast.viewer),key:broadcast.viewerKey})
    } else {
      const previous = online.get(device.id)
      if (previous) { detach(previous,'disconnected'); previous.ws.close(4002,'Replaced') }
      online.set(device.id,c)
      const s = busy.get(device.id)
      if (s && s.host.id === device.id && valid(s)) {
        // A replacement connection may be an older build. Never redeliver
        // a Mac request or broadcast status to an incompatible host.
        if (s.viewer.platform === 'mac' && !c.macViewer) return finish(s,'upgrade')
        if (!s.active && s.inSettings) {
          delete s.inSettings
          incoming(c,s)
        } else send(c,{type:s.active ? 'sharing' : 'starting',id:s.id,peer:brief(s.viewer)})
      }
      roster(device.owner)
    }
  }
  // Even on a direct path a current, revocable session is required. Clients
  // abandon the fast path when these messages stop (suspension or network loss).
  const leases = setInterval(()=>{
    for (const s of new Set(busy.values())) {
      if (s.relayOnly || !s.viewerCandidate || !s.hostCandidate || !valid(s)) continue
      for (const endpoint of [online.get(s.viewer.id),s.extension ?? online.get(s.host.id)]) {
        send(endpoint,{type:'lease',id:s.id})
      }
    }
  },3000)
  leases.unref()
  const timer = setInterval(()=>{
    const now = clock()
    for (const [id,times] of invites) if (now - times.at(-1) > 60000) invites.delete(id)
    for (const s of new Set(busy.values())) valid(s)
    for (const c of [...online.values(),...new Set([...busy.values()].map(s=>s.extension).filter(Boolean))]) {
      if (now - c.last > 35000) c.ws.terminate()
      else if (!member(c.device)) c.ws.close(4001,'Revoked')
      else if (c.ws.readyState === WebSocket.OPEN) c.ws.ping()
    }
  },10000)
  timer.unref()
  return {
    bind(identify,lookup) { authenticate = identify; member = lookup },
    check,
    upgrade(req,socket,head) {
      const reject = () => socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')
      if (stopped || !authenticate || req.method !== 'GET' || req.url !== '/v1/assist' || req.headers.origin ||
          head.length || req.headers.upgrade?.toLowerCase() !== 'websocket' || server.clients.size >= 2048) return reject()
      const header = req.headers.authorization
      const ticket = /^Broadcast ([\w-]{43})$/.exec(header ?? '')?.[1]
      const s = ticket ? tickets.get(ticket) : undefined
      if (ticket && (!s || !valid(s) || s.extension || s.active)) return reject()
      const device = ticket ? s.host : authenticate(header)
      const macViewer = req.headers['x-sosoremote-assist'] === 'mac-viewer'
      // The capability only signals wire compatibility. The authenticated
      // directory entry decides the role, never a field from the client.
      if (!device || (!isPhone(device) && !(device.platform === 'mac' && macViewer && !ticket))) return reject()
      server.handleUpgrade(req,socket,head,ws=>attach(ws,device,s,macViewer))
    },
    close() {
      stopped = true
      clearInterval(timer)
      clearInterval(leases)
      for (const ws of server.clients) ws.terminate()
      server.close()
      tickets.clear()
      online.clear()
      busy.clear()
      invites.clear()
    }
  }
}
