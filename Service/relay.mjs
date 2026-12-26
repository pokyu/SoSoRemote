import {randomUUID} from 'node:crypto'

// One paired stream per explicit grant. No destination address or dial-out.
export function relay(clock = Date.now) {
  const grants = new Map()
  let valid, authenticate, changed
  function busy(host, generation) {
    for (const pair of grants.values()) {
      if (pair.hostID === host && pair.generation === generation) return true
    }
    return false
  }
  function drop(pair) {
    if (!grants.delete(pair.id)) return
    clearTimeout(pair.deadline)
    changed?.(pair.owner, pair.hostID)
    for (const socket of pair.sockets.values()) socket.destroy()
  }
  function check(owner) {
    for (const pair of grants.values()) {
      if ((!owner || owner === pair.owner) && !valid(pair, clock())) drop(pair)
    }
  }
  function issue(owner, accepted) {
    if (busy(accepted.hostID, accepted.generation)) throw 409
    if (grants.size >= 128 || Array.from(grants.values()).filter(p => p.owner === owner).length >= 4) throw 429
    const pair = {...accepted, id:randomUUID(), owner, sockets:new Map(), expires:clock()+12000}
    if (!valid(pair, clock())) throw 404
    grants.set(pair.id, pair)
    changed(owner, pair.hostID)
    pair.deadline = setTimeout(() => drop(pair), 12000).unref()
    return pair.id
  }
  function attach(server, isValid, identify, notify) {
    changed = notify
    valid = isValid
    authenticate = identify
    const timer = setInterval(() => check(), 1000).unref()
    server.once('close', () => {
      changed = undefined
      clearInterval(timer)
      for (const pair of grants.values()) drop(pair)
    })
    server.on('upgrade', (req, socket, head) => {
      socket.on('error', () => socket.destroy())
      const reject = () => socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')
      if (!socket.encrypted || req.method !== 'GET' || req.url !== '/v1/relay'
          || req.headers.upgrade !== 'sosoremote-v1' || head.length
          || req.headers['transfer-encoding'] || req.headers['content-length']) return reject()
      const pair = grants.get(req.headers['x-relay-id'])
      if (!pair || pair.expires <= clock() || pair.sockets.size >= 2) return reject()
      const peer = authenticate(req.headers.authorization, clock())
      if (!peer || peer.owner !== pair.owner || pair.sockets.has(peer.id)
          || ![pair.hostID, pair.controllerID].includes(peer.id) || !valid(pair, clock())) return reject()
      socket.pause()
      socket.setNoDelay(true)
      socket.setTimeout(60000, () => drop(pair))
      socket.once('close', () => drop(pair))
      socket.once('end', () => drop(pair))
      // Advertise empty authenticated records only if both clients support them.
      pair.keepalive = pair.keepalive !== false && req.headers['x-relay-keepalive'] === '1'
      pair.sockets.set(peer.id, socket)
      if (pair.sockets.size !== 2) return
      clearTimeout(pair.deadline)
      const [a,b] = pair.sockets.values()
      const capability = pair.keepalive ? 'X-Relay-Keepalive: 1\r\n' : ''
      for (const stream of [a,b]) {
        stream.write('HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: sosoremote-v1\r\n' + capability + '\r\n')
      }
      a.pipe(b)
      b.pipe(a)
    })
  }
  return {attach, issue, check, busy}
}
