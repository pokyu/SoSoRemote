// Replace the app in place on two disposable simulators. Never uninstall it
// between launches or supply a second login. Use only local demo credentials.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { createHash, randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { readFile, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'
import { promisify } from 'node:util'
import { directory } from '../Service/directory.mjs'

const run = promisify(execFile)
const sim = async (...args) => (await run('xcrun', ['simctl', ...args], {timeout: args[0] === 'bootstatus' ? 420000 : 150000})).stdout.trim()
const bundle = 'dev.pokyu.sosoremote.desk'
const apps = process.argv.slice(2).map(path => resolve(path))
assert.equal(apps.length, 2, 'Pass previous and current simulator .app paths')
const digest = value => createHash('sha256').update(value).digest('hex')
const binary = async app => digest(await readFile(join(app, 'OpenScreens.debug.dylib')))
for (const app of apps) {
  await run('codesign', ['--verify', app])
  const info = await run('plutil', ['-extract','CFBundleIdentifier','raw',join(app,'Info.plist')])
  assert.equal(info.stdout.trim(), bundle)
}
const hashes = await Promise.all(apps.map(binary))
assert.notEqual(hashes[0], hashes[1], 'Use distinct app builds')
const targets = [
  {platform:'iPhone', type:'iPhone-17-Pro', name:'随身手机'},
  {platform:'iPad', type:'iPad-Pro-11-inch-M5-12GB', name:'工作平板'}
]
const server = directory(':memory:').listen(0, '127.0.0.1')
await once(server, 'listening')
const port = String(server.address().port)
const secret = randomUUID()
let observer
let logins = 0
const beats = []
server.on('request', (req,res) => {
  if (['/v1/login','/v1/register'].includes(req.url)) logins++
  if (req.url === '/v1/heartbeat') res.once('finish', () => {
    if (res.statusCode === 200) beats.push(digest(req.headers.authorization))
  })
})
async function api(path, method='GET', body) {
  const result = await fetch('http://127.0.0.1:' + port + '/v1/' + path, {
    method, body: JSON.stringify(body), signal: AbortSignal.timeout(8000),
    headers: observer ? {authorization:'Bearer ' + observer.token} : {}
  })
  assert.equal(result.status, 200, path)
  return result.json()
}
async function install(target, version) {
  const id = target.id
  await sim('install', id, apps[version])
  const installed = await sim('get_app_container', id, bundle, 'app')
  assert.equal(await binary(installed), hashes[version])
  const home = await sim('get_app_container', id, bundle, 'data')
  const file = join(home, 'Documents', 'demo-login.json')
  if (!version) await writeFile(file, JSON.stringify({secret,port}), {mode:0o600, flag:'wx'})
  else await assert.rejects(readFile(file), {code:'ENOENT'})
  const before = beats.length
  await sim('launch', id, bundle)
  for (let n=0; n<300 && beats.length === before; n++) await sleep(100)
  assert.ok(beats.length > before, target.platform + ' missing authenticated heartbeat')
  if (!version) target.login = beats[before]
  else assert.ok(target.login === beats[before], 'Login changed on upgrade')
  await sim('terminate', id, bundle)
  console.log(target.platform, version ? 'updated, same login' : 'first login passed')
}
try {
  for (const target of targets) {
    target.id = await sim('create','SoSoRemote Upgrade ' + randomUUID(),
                          'com.apple.CoreSimulator.SimDeviceType.' + target.type)
    console.log('Booting isolated', target.platform)
    await sim('bootstatus', target.id, '-b')
    await install(target, 0)
    await sim('shutdown', target.id)
  }
  observer = await api('login', 'POST', {email:'demo@example.invalid',password:secret,name:'Observer',platform:'mac'})
  const initial = await api('devices')
  assert.equal(initial.devices.length, 3)
  assert.equal(new Set(targets.map(t => t.login)).size, 2)
  for (const target of targets) {
    target.device = initial.devices.find(d => d.platform === target.platform).id
    await api('devices/' + target.device, 'PATCH', {name:target.name})
  }
  const count = logins
  for (const target of targets) {
    await sim('bootstatus', target.id, '-b')
    await install(target, 1)
    await sim('shutdown', target.id)
  }
  assert.equal(logins, count, 'Upgrade performed another login')
  const final = await api('devices')
  assert.equal(final.devices.length, 3)
  assert.equal(final.membership, initial.membership)
  for (const target of targets) {
    const row = final.devices.find(d => d.id === target.device)
    assert.equal(row.platform, target.platform)
    assert.equal(row.name, target.name)
  }
  console.log('Upgrade passed on iPhone and iPad. Names and IDs retained, no duplicate registration.')
} finally {
  server.close()
  server.closeAllConnections()
  for (const {id} of targets) {
    if (!id) continue
    await sim('shutdown', id).catch(() => {})
    await sim('delete', id)
  }
}
