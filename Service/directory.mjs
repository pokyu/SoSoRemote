import { createServer } from 'node:http'
import { createServer as createSecureServer } from 'node:https'
import { readFileSync } from 'node:fs'
import { isIP } from 'node:net'
import { DatabaseSync } from 'node:sqlite'
import { createHash, randomBytes, randomUUID, scrypt, timingSafeEqual } from 'node:crypto'
import { promisify } from 'node:util'

const leaseMs = 45000
const timestamp = ms => new Date(ms).toISOString().split('.')[0] + 'Z'
const derive = promisify(scrypt)
const passwordKey = (password, salt) => derive(password, salt, 32, { N: 32768, maxmem: 67108864 })
const validPassword = value => typeof value === 'string' && value.length > 0 && value.length <= 256
const digest = token => createHash('sha256').update(token).digest('hex')
const requireValue = (ok, status = 400) => { if (!ok) throw status }

function validHost(name) {
  if (typeof name !== 'string') return false
  const parts = name.split('.')
  const labels = parts.length === 2 && parts[1] === 'local' ? 1
    : parts.length === 4 && parts[2] === 'ts' && parts[3] === 'net' ? 2 : 0
  return labels > 0 && parts.slice(0, labels).every(label =>
    /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i.test(label))
}

export function listenerOptions(env) {
  const host = env.DIRECTORY_BIND ?? '127.0.0.1'
  if (!isIP(host)) throw new Error('DIRECTORY_BIND must be a numeric IP address')
  const cert = env.DIRECTORY_TLS_CERT
  const key = env.DIRECTORY_TLS_KEY
  if (host === '127.0.0.1' && cert === undefined && key === undefined) return { host }
  if (!cert || !key) throw new Error('HTTPS requires both DIRECTORY_TLS_CERT and DIRECTORY_TLS_KEY')
  return { host, tls: { cert: readFileSync(cert), key: readFileSync(key), minVersion: 'TLSv1.2' } }
}

// Only a server operator with direct database access can issue invitations.
export function issueInvite(file, now = Date.now()) {
  const db = new DatabaseSync(file, {timeout: 3000})
  try {
    const code = randomBytes(18).toString('base64url')
    db.prepare('DELETE FROM invitations WHERE expires<=?').run(now)
    db.prepare('INSERT INTO invitations VALUES(?,?)').run(digest(code), now + 86400000)
    return code
  } finally { db.close() }
}

export function directory(file, clock = Date.now, tls, registration = tls ? 'invite' : 'open', trustedGateway, relay, assist) {
  if ((relay || assist) && !tls) throw new Error('Relay requires HTTPS')
  if (trustedGateway !== undefined && !isIP(trustedGateway)) throw new Error('Invalid DIRECTORY_GATEWAY_IP')
  function source(req) {
    const peer = req.socket.remoteAddress
    if (!trustedGateway || peer !== trustedGateway) return peer
    // The dedicated proxy overwrites incoming forwarding headers with a
    // single socket address. Reject missing values, lists and scoped IPv6.
    const forwarded = req.headers['x-forwarded-for']
    requireValue(typeof forwarded === 'string' && !forwarded.includes('%') && isIP(forwarded))
    return forwarded
  }
  if (!['invite', 'open', 'closed'].includes(registration)) throw new Error('Invalid DIRECTORY_REGISTRATION')
  const db = new DatabaseSync(file)
  db.exec(`
    PRAGMA foreign_keys=ON;
    CREATE TABLE IF NOT EXISTS invitations(fingerprint TEXT PRIMARY KEY, expires INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS accounts(
      id TEXT PRIMARY KEY, email TEXT UNIQUE NOT NULL, salt BLOB, verifier BLOB, revision INTEGER DEFAULT 0);
    CREATE TABLE IF NOT EXISTS devices(
      id TEXT PRIMARY KEY, owner TEXT REFERENCES accounts(id), name TEXT, platform TEXT,
      hosting INTEGER, token TEXT UNIQUE, expires INTEGER, presence INTEGER);
    CREATE TABLE IF NOT EXISTS device_naming(
      device TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE, automatic INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS installations(
      owner TEXT NOT NULL, installation TEXT NOT NULL,
      device TEXT UNIQUE NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
      PRIMARY KEY(owner, installation));
    CREATE TABLE IF NOT EXISTS mobile_kinds(
      device TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE, kind TEXT NOT NULL CHECK(kind='android'));
    CREATE TABLE IF NOT EXISTS relay_keys(
      device TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE, public_key TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS lan_hosts(
      device TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE, hostname TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS publications(
      device TEXT PRIMARY KEY REFERENCES lan_hosts(device) ON DELETE CASCADE, generation TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS responding_hosts(
      host TEXT PRIMARY KEY REFERENCES publications(device) ON DELETE CASCADE);
    CREATE TABLE IF NOT EXISTS connection_tickets(
      fingerprint TEXT PRIMARY KEY,
      controller TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
      host TEXT NOT NULL REFERENCES publications(device) ON DELETE CASCADE,
      generation TEXT NOT NULL, expires INTEGER NOT NULL,
      UNIQUE(controller, host));
    CREATE INDEX IF NOT EXISTS by_ticket_expiry ON connection_tickets(expires);
    CREATE INDEX IF NOT EXISTS by_ticket_host ON connection_tickets(host);
    CREATE INDEX IF NOT EXISTS by_owner ON devices(owner);
    CREATE INDEX IF NOT EXISTS by_owner_expiry ON devices(owner, expires);
  `)
  const query = sql => db.prepare(sql)
  // One authenticated long poll per published Mac. A controller waits only
  // for the matching redemption, never for a later publication or login.
  const inboxes = new Map()
  const receipts = new Map()
  // One pending directory read per device, grouped by account for fan-out.
  const watchers = new Map()
  function waitFor(map, key, res, milliseconds, generation) {
    return new Promise(resolve => {
      const finish = value => {
        clearTimeout(timer)
        res.off('close', cancel)
        map.delete(key)
        resolve(value)
      }
      const cancel = () => finish(null)
      const timer = setTimeout(cancel, milliseconds)
      res.once('close', cancel)
      map.set(key, {generation, finish})
    })
  }
  async function waitForChange(owner, key, res, timeout) {
    const group = watchers.get(owner) ?? new Map()
    if (group.has(key) || res.destroyed) return false
    watchers.set(owner, group)
    await waitFor(group, key, res, timeout)
    if (!group.size && watchers.get(owner) === group) watchers.delete(owner)
    return true
  }
  const membership = owner => digest(JSON.stringify(
    query('SELECT id FROM devices WHERE owner=? ORDER BY id').all(owner).map(d => d.id)))
  // All mutations are synchronous after authentication. Publish one revision per change.
  function change(owner, mutate) {
    db.exec('BEGIN IMMEDIATE')
    try {
      mutate()
      query('UPDATE accounts SET revision=revision+1 WHERE id=?').run(owner)
      db.exec('COMMIT')
    } catch (err) {
      db.exec('ROLLBACK')
      throw err
    }
    relay?.check(owner)
    assist?.check(owner)
    wakeReaders(owner)
  }
  function wakeReaders(owner) {
    const group = watchers.get(owner)
    if (group) {
      watchers.delete(owner)
      for (const reader of group.values()) reader.finish(null)
    }
  }
  // Presence is not permission. Only an opted-in inbox can accept a relay.
  // Bridge the gap between consecutive long polls without flickering the list.
  const ready = new Map()
  function relayChanged(owner, host) {
    clearTimeout(ready.get(host)?.timer)
    ready.delete(host)
    query('UPDATE accounts SET revision=revision+1 WHERE id=?').run(owner)
    wakeReaders(owner)
  }
  function trackInbox(owner, host, inbox) {
    if (!relay) return
    const previous = ready.get(host)
    if (!inbox.relay || relay.busy(host, inbox.generation)) {
      if (previous) relayChanged(owner, host)
      return
    }
    if (previous?.generation !== inbox.generation) relayChanged(owner, host)
    clearTimeout(previous?.timer)
    ready.set(host, inbox)
  }
  function relayStatus(id, generation) {
    if (!relay) return 'unsupported'
    if (generation && relay.busy(id, generation)) return 'busy'
    return generation && ready.get(id)?.generation === generation ? 'ready' : 'off'
  }
  // Presence expires in seconds, membership only when the login expires.
  // Cascades also retire the LAN address and its publication generation.
  const expired = query('SELECT 1 FROM devices WHERE owner=? AND expires<=? LIMIT 1')
  const purge = query('DELETE FROM devices WHERE owner=? AND expires<=?')
  let attempts = []
  // Bound memory even when every request uses a different account.
  // Reserve before awaiting scrypt so concurrent requests share the limits.
  function admit(email, address, now, res) {
    attempts = attempts.filter(entry => entry.time > now - 60000)
    const account = digest(email)
    const scopes = [
      [attempts.filter(entry => entry.account === account), 8],
      [attempts.filter(entry => entry.address === address), 32],
      [attempts, 240]
    ]
    let retry = 0
    for (const [entries, limit] of scopes) {
      if (entries.length >= limit) retry = Math.max(retry, entries[0].time + 60000 - now)
    }
    if (retry > 0) {
      res.setHeader('Retry-After', Math.ceil(retry / 1000))
      throw 429
    }
    attempts.push({ account, address, time: now })
  }
  async function handle(req, res) {
    const route = req.method + ' ' + req.url
    const chunks = []
    let bytes = 0
    for await (const part of req) {
      bytes += part.length
      requireValue(bytes <= 4096, 413)
      chunks.push(part)
    }
    let body
    try { body = JSON.parse(Buffer.concat(chunks).toString() || '{}') } catch { throw 400 }
    requireValue(body && typeof body === 'object' && !Array.isArray(body))
    if (route === 'GET /v1/status') {
      query('SELECT 1 FROM accounts LIMIT 1').get()
      return { service: 'SoSoRemote-Directory', api: 1, registration, relay: Boolean(relay), assistVersion: assist ? 1 : undefined, macViewer: assist ? true : undefined }
    }
    let now = clock()
    if (['POST /v1/register', 'POST /v1/login'].includes(route)) {
      const { password, platform, name, installation } = body
      if (installation !== undefined) requireValue(typeof installation === 'string' &&
        /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(installation))
      const email = typeof body.email === 'string' ? body.email.trim().toLowerCase() : ''
      requireValue(email.length <= 254 && email.length > 0 && !/[\s\p{Cc}]/u.test(email))
      requireValue(validPassword(password))
      requireValue(typeof name === 'string' && name.trim() && name.length <= 80)
      requireValue(['mac', 'iPhone', 'iPad', 'android'].includes(platform))
      admit(email, source(req), now, res)
      const register = route.endsWith('/register')
      if (register) requireValue(registration !== 'closed', 403)
      const invited = register && registration === 'invite'
      if (invited) requireValue(typeof body.invitation === 'string' && /^[A-Za-z0-9_-]{24}$/.test(body.invitation)
        && query('SELECT 1 FROM invitations WHERE fingerprint=? AND expires>?').get(digest(body.invitation), now), 403)
      const user = query('SELECT * FROM accounts WHERE email=?').get(email)
      const salt = user?.salt ?? randomBytes(16)
      const key = await passwordKey(password, salt)
      if (!register) requireValue(user && timingSafeEqual(user.verifier, key), 401)
      const accountID = register ? randomUUID() : user.id
      const deviceID = randomUUID()
      const token = randomBytes(32).toString('base64url')
      change(accountID, () => {
        // Concurrent attempts may both pass the early check. Consume exactly once
        // in the same transaction as account and initial device creation.
        if (invited) requireValue(query('DELETE FROM invitations WHERE fingerprint=? AND expires>?')
          .run(digest(body.invitation), clock()).changes, 403)
        if (register) requireValue(query('INSERT OR IGNORE INTO accounts(id,email,salt,verifier) VALUES(?,?,?,?)')
          .run(accountID, email, salt, key).changes, 409)
        if (!register) {
          // An old password check can finish after a concurrent password change.
          requireValue(query('SELECT 1 FROM accounts WHERE id=? AND verifier=?').get(accountID, user.verifier), 401)
          purge.run(accountID, now)
        }
        const identity = installation && digest(platform + '/' + installation.toLowerCase())
        const previous = identity && query(`SELECT d.id,d.name,n.automatic FROM installations i LEFT JOIN device_naming n ON n.device=i.device
          JOIN devices d ON d.id=i.device WHERE i.owner=? AND i.installation=?`).get(accountID, identity)
        if (previous) query('DELETE FROM devices WHERE id=? AND owner=?').run(previous.id, accountID)
        // Version 1 Apple decoders reject the entire account for unknown enum cases.
        // Keep the legacy handheld discriminator, including on server rollback.
        const legacy = platform === 'android' ? 'iPhone' : platform
        query('INSERT INTO devices VALUES(?,?,?,?,?,?,?,?)').run(deviceID, accountID,
          previous?.name ?? name.trim(), legacy, 0, digest(token), now + 30 * 86400000, now + leaseMs)
        if (platform === 'android') query('INSERT INTO mobile_kinds VALUES(?,?)').run(deviceID, platform)
        if (previous?.automatic != null) query('INSERT INTO device_naming VALUES(?,?)').run(deviceID, previous.automatic)
        if (identity) query('INSERT INTO installations VALUES(?,?,?)').run(accountID, identity, deviceID)
      })
      return { accountID, deviceID, token }
    }
    const token = /^Bearer ([\w-]{43})$/.exec(req.headers.authorization ?? '')?.[1]
    const me = token && query('SELECT * FROM devices WHERE token=? AND expires>?').get(digest(token), now)
    requireValue(me, 401)
    const owner = me.owner
    if (expired.get(owner, now)) change(owner, () => purge.run(owner, now))
    // Older Mac viewers long-poll but never explicitly renew their presence.
    // Never keep a host publication alive through a directory read.
    if (route === 'GET /v1/devices' && req.headers.prefer === 'wait=8' &&
        me.platform === 'mac' && !me.hosting && me.presence <= now + 20000 && me.presence < me.expires) {
      change(owner, () => query('UPDATE devices SET presence=? WHERE id=?')
        .run(Math.min(now + leaseMs, me.expires), me.id))
    }
    if (route === 'POST /v1/identity') {
      requireValue(relay && tls, 404)
      const { publicKey, deviceID } = body
      requireValue(typeof publicKey === 'string' && /^[A-Za-z0-9+/]{43}=$/.test(publicKey)
        && Buffer.from(publicKey, 'base64').toString('base64') === publicKey)
      requireValue(typeof deviceID === 'string' && /^[a-f0-9-]{36}$/i.test(deviceID))
      query('INSERT OR IGNORE INTO relay_keys(device,public_key) VALUES(?,?)').run(me.id, publicKey)
      requireValue(query('SELECT public_key FROM relay_keys WHERE device=?').get(me.id).public_key === publicKey, 409)
      const peer = query(`SELECT d.id,k.public_key FROM devices d LEFT JOIN relay_keys k ON k.device=d.id
        WHERE d.owner=? AND d.id=? AND d.expires>?`).get(owner, deviceID.toLowerCase(), now)
      requireValue(peer, 404)
      return {deviceID: peer.id, publicKey: peer.public_key}
    }
    if (route === 'POST /v1/password') {
      const { current, replacement } = body
      requireValue(validPassword(current) && validPassword(replacement) && current !== replacement)
      const account = query('SELECT email,salt,verifier FROM accounts WHERE id=?').get(owner)
      admit(account.email, source(req), now, res)
      requireValue(timingSafeEqual(await passwordKey(current, account.salt), account.verifier), 403)
      const salt = randomBytes(16)
      const verifier = await passwordKey(replacement, salt)
      change(owner, () => {
        requireValue(query('SELECT 1 FROM devices WHERE id=? AND owner=? AND token=? AND expires>?')
          .get(me.id, owner, me.token, clock()), 401)
        requireValue(query('UPDATE accounts SET salt=?, verifier=? WHERE id=? AND verifier=?')
          .run(salt, verifier, owner, account.verifier).changes, 409)
        query('DELETE FROM devices WHERE owner=? AND id<>?').run(owner, me.id)
      })
    } else if (route === 'POST /v1/heartbeat') {
      requireValue(typeof body.canHost === 'boolean' && (!body.canHost || me.platform === 'mac'))
      const machineName = body.machineName
      if (machineName !== undefined) requireValue(me.platform === 'mac' && typeof machineName === 'string' &&
        machineName.length <= 80 && machineName.trim() && !/[\p{Cc}\p{Zl}\p{Zp}]/u.test(machineName))
      if (body.canHost) requireValue(validHost(body.hostname) ||
        (relay && tls && body.responds === true && body.hostname === me.id + '.relay.invalid'))
      change(owner, () => {
        if (machineName !== undefined) {
          const mode = query('SELECT automatic FROM device_naming WHERE device=?').get(me.id)
          const automatic = mode ? mode.automatic : (me.name === machineName || /^Mac · [A-F0-9]{4}$/.test(me.name))
          if (!mode) query('INSERT INTO device_naming VALUES(?,?)').run(me.id, Number(automatic))
          if (automatic && me.name !== machineName) {
            query('UPDATE devices SET name=? WHERE id=?').run(machineName.trim(), me.id)
          }
        }
        query('UPDATE devices SET hosting=?,presence=? WHERE id=?')
          .run(Number(body.canHost), Math.min(now + leaseMs, me.expires), me.id)
        if (body.canHost) {
          const previous = query('SELECT hostname FROM lan_hosts WHERE device=?').get(me.id)
          if (previous?.hostname !== body.hostname || me.presence <= now) {
            query('INSERT OR REPLACE INTO lan_hosts VALUES(?,?)').run(me.id, body.hostname)
          }
          query('INSERT OR IGNORE INTO publications VALUES(?,?)').run(me.id, randomUUID())
          if (body.responds === true) query('INSERT OR IGNORE INTO responding_hosts VALUES(?)').run(me.id)
          else query('DELETE FROM responding_hosts WHERE host=?').run(me.id)
        } else query('DELETE FROM lan_hosts WHERE device=?').run(me.id)
      })
    } else if (route === 'POST /v1/devices/revoke-others') {
      requireValue(typeof body.membership === 'string' && typeof body.keep === 'string' && body.keep.toLowerCase() === me.id)
      change(owner, () => {
        requireValue(body.membership === membership(owner), 409)
        query('DELETE FROM devices WHERE owner=? AND id<>?').run(owner, me.id)
      })
    } else if (route === 'GET /v1/tickets/inbox') {
      const live = query(`SELECT generation FROM publications JOIN responding_hosts ON device=host
        WHERE host=?`).get(me.id)
      requireValue(live && me.presence > now && me.hosting, 404)
      inboxes.get(me.id)?.finish(null)
      const waiting = waitFor(inboxes, me.id, res, 9000, live.generation)
      const inbox = inboxes.get(me.id)
      inbox.relay = !!relay && req.headers.prefer === 'relay'
      trackInbox(owner, me.id, inbox)
      const offer = await waiting
      if (ready.get(me.id) === inbox) {
        inbox.timer = setTimeout(() => {
          if (ready.get(me.id) === inbox) relayChanged(owner, me.id)
        }, 1500).unref()
      }
      return offer ?? {ticket:null}
    } else if (route === 'POST /v1/tickets/redeem') {
      requireValue(typeof body.ticket === 'string' && /^[A-Za-z0-9_-]{43}$/.test(body.ticket))
      // A wrong recipient cannot burn a valid ticket. Validation and consumption
      // must be a single statement, including the current publication check.
      const accepted = query(`DELETE FROM connection_tickets
        WHERE fingerprint=? AND host=? AND expires>?
        AND EXISTS (SELECT 1 FROM devices c JOIN devices h ON c.owner=h.owner
          JOIN publications p ON p.device=h.id
          WHERE c.id=connection_tickets.controller AND h.id=connection_tickets.host
            AND p.generation=connection_tickets.generation AND h.platform='mac'
            AND h.hosting=1 AND h.presence>? AND h.expires>? AND c.expires>?)
        RETURNING controller AS controllerID, host AS hostID, generation`)
        .get(digest(body.ticket), me.id, now, now, now, now)
      requireValue(accepted, 404)
      const pending = receipts.get(digest(body.ticket))
      if (pending?.relay) {
        if (body.relay !== true) { pending.finish({denied:403}); throw 403 }
        if (relay.originCertificateSHA256) accepted.originCertificateSHA256 = relay.originCertificateSHA256
        try { accepted.relayID = relay.issue(owner, accepted) }
        catch (error) { pending.finish({denied:Number.isInteger(error) ? error : 500}); throw error }
      } else if (body.relay) throw 409
      pending?.finish(accepted)
      return accepted
    } else if (route === 'POST /v1/resolve' || route === 'POST /v1/tickets' || route === 'POST /v1/tickets/confirm') {
      requireValue(typeof body.deviceID === 'string')
      const lookup = query(`SELECT d.id, h.hostname, p.generation, d.presence, d.expires FROM devices d JOIN lan_hosts h ON h.device=d.id
        JOIN publications p ON p.device=d.id
        WHERE d.owner=? AND d.id=? AND d.id<>? AND d.platform='mac' AND d.hosting=1
        AND d.presence>? AND d.expires>?`)
      const published = () => {
        const row = lookup.get(owner, body.deviceID.toLowerCase(), me.id, now, now)
        requireValue(row, 404)
        const {presence, expires, ...host} = row
        if (query('SELECT 1 FROM responding_hosts WHERE host=?').get(host.id)) host.responds = true
        return {host, until: Math.min(presence, expires, me.expires)}
      }
      let {host, until} = published()
      if (route === 'POST /v1/resolve' && typeof body.watchGeneration === 'string'
          && body.watchGeneration.toLowerCase() === host.generation) {
        const deadline = performance.now() + 5000
        const key = me.id + '/' + host.id
        while (!res.destroyed) {
          const remaining = Math.min(deadline - performance.now(), until - now)
          if (remaining <= 0) break
          const waited = await waitForChange(owner, key, res, remaining)
          if (res.destroyed) return
          now = clock()
          requireValue(query('SELECT 1 FROM devices WHERE id=? AND owner=? AND token=? AND expires>?')
            .get(me.id, owner, digest(token), now), 401)
          const next = published()
          if (!waited || next.host.generation !== host.generation || next.host.hostname !== host.hostname
              || next.host.responds !== host.responds) return next.host
          until = next.until
        }
      }
      const responds = host.responds === true
      const confirm = route === 'POST /v1/tickets/confirm'
      if (route === 'POST /v1/tickets' || confirm) {
        const inbox = inboxes.get(host.id)
        if (confirm) requireValue(responds && inbox?.generation === host.generation, 409)
        requireValue(typeof body.generation === 'string' && body.generation.toLowerCase() === host.generation, 404)
        if (body.relay === true) requireValue(confirm && relay && inbox?.relay && !relay.busy(host.id, host.generation), 409)
        const ticket = randomBytes(32).toString('base64url')
        query('DELETE FROM connection_tickets WHERE expires<=?').run(now)
        query(`INSERT OR REPLACE INTO connection_tickets(fingerprint,controller,host,generation,expires)
          VALUES(?,?,?,?,?)`).run(digest(ticket), me.id, host.id, host.generation, now + 20000)
        if (confirm) {
          const key = digest(ticket)
          const receipt = waitFor(receipts, key, res, 8000)
          receipts.get(key).relay = body.relay === true
          inbox.finish(body.relay === true ? {ticket, relay:true, controllerID:me.id, generation:host.generation} : {ticket})
          const result = await receipt
          if (!result) query('DELETE FROM connection_tickets WHERE fingerprint=?').run(key)
          requireValue(result, 504)
          if (result.denied) throw result.denied
          return result
        }
        return {ticket, hostID:host.id, controllerID:me.id, generation:host.generation}
      }
      return host
    } else if (req.method === 'PATCH' && /^\/v1\/devices\/[a-f0-9-]{36}$/i.test(req.url)) {
      const target = req.url.split('/').pop().toLowerCase()
      requireValue(typeof body.name === 'string' && body.name.trim().length > 0 &&
        body.name.length <= 80 && !/[\p{Cc}\p{Zl}\p{Zp}]/u.test(body.name))
      change(owner, () => {
        requireValue(query('UPDATE devices SET name=? WHERE owner=? AND id=?')
          .run(body.name.trim(), owner, target).changes, 404)
        query('INSERT OR REPLACE INTO device_naming VALUES(?,0)').run(target)
      })
    } else if (req.method === 'DELETE' && /^\/v1\/devices\/[a-f0-9-]{36}$/i.test(req.url)) {
      const target = req.url.split('/').pop().toLowerCase()
      change(owner, () => requireValue(query('DELETE FROM devices WHERE owner=? AND id=?')
        .run(owner, target).changes, 404))
      return { removed: target }
    } else requireValue(route === 'GET /v1/devices', 404)
    const currentRevision = () => query('SELECT revision FROM accounts WHERE id=?').get(owner).revision
    if (route === 'GET /v1/devices' && req.headers['prefer'] === 'wait=8'
        && req.headers['x-directory-revision'] === String(currentRevision())) {
      if (await waitForChange(owner, me.id, res, Math.min(8000, me.expires - now))) {
        if (res.destroyed) return
        now = clock()
        requireValue(query('SELECT 1 FROM devices WHERE id=? AND owner=? AND token=? AND expires>?')
          .get(me.id, owner, digest(token), now), 401)
        if (expired.get(owner, now)) change(owner, () => purge.run(owner, now))
      }
    }
    const revision = currentRevision()
    // Only skip a read after authenticating and purging expired memberships.
    if (route === 'GET /v1/devices' && req.headers['x-directory-revision'] === String(revision)) {
      res.statusCode = 204
      return
    }
    const devices = query(`SELECT d.id,d.name,d.platform,d.hosting,d.presence,d.expires,i.installation,h.hostname,p.generation,k.kind
      FROM devices d LEFT JOIN installations i ON i.device=d.id AND i.owner=d.owner
      LEFT JOIN mobile_kinds k ON k.device=d.id
      LEFT JOIN lan_hosts h ON h.device=d.id
      LEFT JOIN publications p ON p.device=d.id
      WHERE d.owner=? ORDER BY d.rowid`)
      .all(owner).map(({ id, name, platform, hosting, presence, expires, installation, hostname, generation, kind }) =>
        ({ id, name, platform, deviceKind: kind ?? undefined, canHost: Boolean(hosting), onlineUntil: timestamp(presence),
           relayStatus: platform === 'mac' ? relayStatus(id, generation) : undefined,
           // The device list describes the selected network, not the address.
           network: hosting && hostname && !hostname.endsWith('.relay.invalid') ? (hostname.endsWith('.ts.net') ? 'tailscale' : 'lan') : undefined,
           // Local picture settings only. Never accept this as a connection or device ID.
           pictureKey: platform === 'mac' && installation ? digest('picture/' + owner + '/' + installation) : undefined,
           // A lease capped by session expiry has no recoverable start time.
           lastSeenAt: presence < expires ? timestamp(presence - leaseMs) : null }))
    return { accountID: owner, revision, serverTime: timestamp(now), devices, membership: membership(owner),
      ticketInbox: !!query('SELECT 1 FROM responding_hosts WHERE host=?').get(me.id) }
  }
  const respond = async (req, res) => {
    res.setHeader('Cache-Control', 'no-store')
    res.setHeader('Content-Type', 'application/json')
    try { res.end(JSON.stringify(await handle(req, res))) }
    catch (err) {
      res.statusCode = Number.isInteger(err) ? err : 500
      res.end(JSON.stringify({ status: res.statusCode }))
    }
  }
  const server = tls ? createSecureServer(tls, respond) : createServer(respond)
  if (assist) {
    // The bridge never holds a directory credential. Revocation deletes a
    // device row, and a fresh login always gets a different random device ID.
    const peer = 'SELECT d.id,d.owner,d.name,coalesce(k.kind,d.platform) AS platform ' +
      'FROM devices d LEFT JOIN mobile_kinds k ON k.device=d.id WHERE d.expires>? AND '
    const identify = query(peer + 'd.token=?')
    const member = query(peer + 'd.id=? AND d.owner=?')
    assist.bind(header => {
      const token = /^Bearer ([\w-]{43})$/.exec(header ?? '')?.[1]
      return token && identify.get(clock(),digest(token))
    }, device => member.get(clock(),device.id,device.owner))
  }
  if (relay) {
    const active = query(`SELECT 1 FROM devices c JOIN devices h ON c.owner=h.owner
      JOIN publications p ON p.device=h.id JOIN responding_hosts r ON r.host=h.id
      WHERE c.owner=? AND c.id=? AND h.id=? AND p.generation=? AND h.hosting=1
      AND h.presence>? AND c.expires>? AND h.expires>?`)
    const identify = query('SELECT id,owner FROM devices WHERE token=? AND expires>?')
    relay.attach(server, (pair, time) => active.get(pair.owner, pair.controllerID, pair.hostID,
      pair.generation, time, time, time), (header,time) => {
        const token = /^Bearer ([\w-]{43})$/.exec(header ?? '')?.[1]
        return token && identify.get(digest(token), time)
      }, (owner, host) => {
        relayChanged(owner, host)
        // The Mac may have resumed polling before the previous socket closed.
        const current = inboxes.get(host)
        if (current?.relay && !relay.busy(host, current.generation)) ready.set(host, current)
      })
  }
  server.on('close', () => {
    for (const inbox of ready.values()) clearTimeout(inbox.timer)
    ready.clear()
    assist?.close()
    db.close()
  })
  return server
}

if (process.argv[1] && import.meta.main) {
  process.umask(0o077)
  const file = process.env.DIRECTORY_DB || 'directory.sqlite'
  if (process.argv[2] === 'invite') {
    console.log(issueInvite(file))
    process.exit(0)
  }
  const { host, tls } = listenerOptions(process.env)
  const relay = process.env.DIRECTORY_RELAY === '1' ? (await import('./relay.mjs')).relay(Date.now, process.env.DIRECTORY_RELAY_MBPS) : undefined
  const server = directory(file, Date.now, tls, process.env.DIRECTORY_REGISTRATION, process.env.DIRECTORY_GATEWAY_IP, relay)
  server.on('error', error => {
    console.error(error.code)
    process.exit(error.code === 'EADDRINUSE' ? 98 : 1)
  })
  if (process.env.DIRECTORY_PARENT_PID) {
    const parent = Number(process.env.DIRECTORY_PARENT_PID)
    const stop = () => {
      clearInterval(timer)
      server.close()
      server.closeAllConnections()
    }
    const timer = setInterval(() => { if (process.ppid !== parent) stop() }, 500)
    process.once('SIGTERM', stop)
  }
  const address = isIP(host) === 6 ? '[' + host + ']' : host
  server.listen(Number(process.env.PORT ?? 8787), host, () =>
    console.log('Directory listening on ' + (tls ? 'https://' : '') + address + ':' + server.address().port))
}
