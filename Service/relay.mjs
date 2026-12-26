import {randomUUID} from 'node:crypto'
import {Transform} from 'node:stream'

// A shared schedule for each account and direction. Delaying the transform
// callback applies backpressure instead of accumulating an unbounded queue.
function paced(schedule, bytesPerMs) {
  let timer
  return new Transform({
    highWaterMark: 16384,
    transform(chunk, encoding, done) {
      const now = performance.now()
      // Allow 32 KiB of initial credit for small interactive updates.
      const start = Math.max(schedule.next, now - 32768 / bytesPerMs)
      schedule.next = start + chunk.length / bytesPerMs
      const delay = schedule.next - now
      if (delay < 1) return done(null, chunk)
      timer = setTimeout(done, Math.ceil(delay), null, chunk)
    },
    destroy(error, done) {
      clearTimeout(timer)
      done(error)
    }
  })
}

// One paired stream per explicit grant. No destination address or dial-out.
export function relay(clock = Date.now, rate = '0') {
  if (!/^(0|[1-9][0-9]{0,3})$/.test(rate)) {
    throw new Error('DIRECTORY_RELAY_MBPS must be an integer from 0 to 9999')
  }
  const bytesPerMs = Number(rate) * 125
  const budgets = new Map()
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
    for (const limiter of pair.limiters ?? []) limiter.destroy()
    if (pair.limiters) {
      const budget = budgets.get(pair.owner)
      if (--budget.active === 0) budgets.delete(pair.owner)
    }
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
      const a = pair.sockets.get(pair.hostID)
      const b = pair.sockets.get(pair.controllerID)
      const capability = pair.keepalive ? 'X-Relay-Keepalive: 1\r\n' : ''
      for (const stream of [a,b]) {
        stream.write('HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: sosoremote-v1\r\n' + capability + '\r\n')
      }
      if (!bytesPerMs) {
        a.pipe(b)
        b.pipe(a)
        return
      }
      // Screen updates cannot consume the return path's input allowance.
      const budget = budgets.get(pair.owner) ?? {
        active: 0, screen: {next: -Infinity}, input: {next: -Infinity}
      }
      budget.active++
      budgets.set(pair.owner, budget)
      const screen = paced(budget.screen, bytesPerMs)
      const input = paced(budget.input, bytesPerMs)
      pair.limiters = [screen, input]
      a.pipe(screen).pipe(b)
      b.pipe(input).pipe(a)
    })
  }
  return {attach, issue, check, busy}
}
