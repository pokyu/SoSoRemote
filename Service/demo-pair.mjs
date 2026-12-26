// Local simulator fixture. No shell interpolation, remote listeners or disk database.
import { directory } from './directory.mjs'
import { execFile, spawn } from 'node:child_process'
import { randomUUID, createHash } from 'node:crypto'
import { once } from 'node:events'
import { readFile, writeFile, unlink, mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { promisify } from 'node:util'
import { setTimeout as sleep } from 'node:timers/promises'

const run = promisify(execFile)
const app = resolve(process.argv[2] || 'OpenScreens.app')
const shared = process.argv[3] === '--shared'
const mac = !shared && process.argv[3] && resolve(process.argv[3])
const bundle = shared ? 'dev.pokyu.sosoremote.desk' : mac ? 'dev.pokyu.sosoremote.trio' : 'dev.pokyu.sosoremote.accountdemo'
if (mac) {
  const info = await run('/usr/libexec/PlistBuddy', ['-c','Print :CFBundleIdentifier', join(mac,'Contents/Info.plist')])
  if (info.stdout.trim() !== 'dev.pokyu.sosoremote.triomac') throw Error('需要专用 Mac 演示版')
}
const sim = async (...args) => (await run('xcrun', ['simctl', ...args])).stdout.trim()
const info = await run('/usr/libexec/PlistBuddy', ['-c', 'Print :CFBundleIdentifier', join(app, 'Info.plist')])
if (info.stdout.trim() !== bundle) throw Error('需要专用的双端账号演示版')
const devices = Object.values(JSON.parse(await sim('list','devices','available','-j')).devices).flat()
const secret = randomUUID()
const server = directory(':memory:').listen(0, '127.0.0.1')
await once(server, 'listening')
const port = String(server.address().port)
const beats = new Set()
server.on('request', (req, res) => {
  if (req.url === '/v1/heartbeat') res.once('finish', () => {
    if (res.statusCode === 200) beats.add(createHash('sha256').update(req.headers.authorization).digest('hex'))
  })
})
const reports = []
function fixture(folder, platform) {
  if (!mac) return JSON.stringify({port,secret})
  const marker = randomUUID().toUpperCase()
  reports.push({platform, file:join(folder,marker + '.json')})
  return JSON.stringify({port,secret,marker})
}
async function verifyTrio() {
  const results = await Promise.all(reports.map(async ({platform,file}) => {
    for (let n = 0; n < 150; n++) {
      try {
        const result = JSON.parse(await readFile(file,'utf8'))
        await unlink(file)
        if (result.platform !== platform) throw Error('设备类型不符 ' + platform)
        return result
      } catch (error) {
        if (error.code !== 'ENOENT') throw error
        await sleep(100)
      }
    }
    throw Error(platform + ' 未同步完整设备列表')
  }))
  const ids = results.map(r => r.local).sort()
  if (results.length !== 3 || new Set(ids).size !== 3 ||
      results.some(r => !r.account || r.account !== results[0].account || r.devices !== ids.join(','))) {
    throw Error('三端账号或设备列表不一致')
  }
  console.log('已核对 Mac、iPhone 和 iPad 的账号及全部三台设备。')
}
async function launch(model, platform) {
  const target = devices.find(d => d.name === model && d.state === 'Booted')
    ?? devices.find(d => d.name === model)
  if (!target) throw Error('请先在 Xcode 创建 ' + model + ' 模拟器')
  const id = target.udid
  console.log('正在准备', model)
  await sim('bootstatus', id, '-b')
  await sim('install', id, app)
  const home = await sim('get_app_container', id, bundle, 'data')
  const file = join(home, 'Documents', 'demo-login.json')
  await writeFile(file, fixture(join(home, "Documents"), platform), {mode:0o600})
  const first = beats.size
  try {
    await sim('launch', '--terminate-running-process', id, bundle)
    for (let n = 0; n < 120 && beats.size === first; n++) await sleep(100)
    if (beats.size === first) throw Error(model + ' 登录超时，请重新打开演示。')
  } finally {
    await unlink(file).catch(error => { if (error.code !== 'ENOENT') throw error })
  }
}
let desktop
async function launchSharedDesk() {
  desktop = spawn(resolve('SharedDesk'), [], {stdio:['ignore','pipe','inherit']})
  const [line] = await once(desktop.stdout,'data',{signal:AbortSignal.timeout(8000)})
  const rfb = Number(line.toString().trim())
  if (!Number.isInteger(rfb) || rfb < 1 || rfb > 65535) throw Error('桌面启动失败')
  process.env.SIMCTL_CHILD_OPENSCREENS_ACCOUNT_FIXTURE = String(rfb)
}
async function publishDesk() {
  let token
  async function call(path, body) {
    const response = await fetch('http://127.0.0.1:' + port + '/v1/' + path, {
      method:body ? 'POST' : 'GET', headers:token ? {authorization:'Bearer ' + token} : {},
      body:body ? JSON.stringify(body) : undefined, signal:AbortSignal.timeout(12000)
    })
    if (!response.ok) throw Error('共享清单已停止，账号服务返回 ' + response.status)
    return response.json()
  }
  token = (await call('login', {email:'demo@example.invalid', password:secret, platform:'mac',
    name:'共享清单 · 模拟桌面'})).token
  const heartbeat = () => call('heartbeat',{canHost:true, hostname:'shared-demo.local', responds:true})
  await heartbeat()
  async function respond() {
    while (server.listening && desktop.exitCode === null) {
      const offer = await call('tickets/inbox')
      if (offer.ticket) await call('tickets/redeem', offer)
      await heartbeat()
    }
  }
  respond().catch(error => {
    if (server.listening) console.error(error.message)
    if (desktop.exitCode === null) desktop.kill()
  })
}
async function launchMac() {
  console.log('正在准备 Mac')
  const root = await mkdtemp(join(tmpdir(), 'SoSoRemote-demo-'))
  const first = beats.size
  try {
    await writeFile(join(root,'demo-login.json'), fixture(root, 'mac'), {mode:0o600})
    desktop = spawn(join(mac,'Contents/MacOS/OpenScreens'), ['-ApplePersistenceIgnoreState','YES'], {
      env: {HOME:process.env.HOME, PATH:'/usr/bin:/bin', TMPDIR:tmpdir(), OPENSCREENS_DATA_DIR:root},
      stdio:'ignore'
    })
    await once(desktop,'spawn')
    desktop.once('exit', () => rm(root,{recursive:true,force:true}))
    for (let n = 0; n < 200 && beats.size === first && desktop.exitCode === null; n++) await sleep(100)
    if (beats.size === first) throw Error('Mac 登录超时，请确认演示应用可以打开。')
  } catch (error) {
    if (!desktop?.pid) await rm(root,{recursive:true,force:true})
    throw error
  }
}
function stop() {
  if (desktop?.pid && desktop.exitCode === null) desktop.kill()
  server.close()
  server.closeAllConnections()
}
for (const signal of ['SIGINT','SIGTERM','SIGHUP']) process.once(signal, stop)
try {
  if (shared) await launchSharedDesk()
  await launch('iPhone 17 Pro', 'iPhone')
  if (shared) await publishDesk()
  await launch('iPad Pro 11-inch (M5)', 'iPad')
  await run('open', ['-a','Simulator'])
  if (mac) { await launchMac(); await verifyTrio() }
  console.log((mac ? '三端' : '双端') + '账号演示已启动。可改名、移除设备或退出其他设备。重新运行可重置演示。')
  if (shared) console.log('在两端点共享清单旁的连接。演示仅限本机，切勿输入私人数据。')
  console.log('按 Control+C 停止。两小时后自动结束，临时账号随服务清除。')
  setTimeout(stop, 7200000).unref()
} catch (error) {
  stop()
  throw error
}
