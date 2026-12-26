import { createServer } from 'node:http'
import { once } from 'node:events'
import { spawn } from 'node:child_process'
import assert from 'node:assert/strict'
import test from 'node:test'

test('Swift session checks recover from outages but fail closed on revocation', {
  skip: !process.env.SWIFT_DIRECTORY_CHECK, timeout: 20000
}, async t => {
  const original = {
    id: '00000000-0000-4000-8000-000000000001', hostname: 'studio.local',
    generation: '00000000-0000-4000-8000-000000000002'
  }
  const cases = [
    [original], [503, 502, original], [401], [404], [403],
    [{...original, hostname: 'other.local'}],
    [{...original, generation: '00000000-0000-4000-8000-000000000003'}],
    [504, 504, 504], [503], ['stall']
  ]
  const replies = cases.flatMap((attempts, index) => attempts.map((value, attempt) => ({
    value, watch: index > 0 && attempt === 0
  })))
  let requests = 0
  const server = createServer(async (req, res) => {
    assert.equal(req.method, 'POST')
    assert.equal(req.url, '/v1/resolve')
    assert.equal(req.headers.authorization, 'Bearer fixture')
    let data = ''
    for await (const chunk of req) data += chunk
    const body = JSON.parse(data)
    assert.equal(body.deviceID, original.id)
    // Initial resolution and retries must never wait for changes.
    const {value, watch} = replies[requests++]
    assert.equal(body.watchGeneration?.toLowerCase(), watch ? original.generation : undefined)
    if (value === 'stall') return
    res.statusCode = typeof value === 'number' ? value : 200
    res.end(JSON.stringify(value))
  }).listen(0, '127.0.0.1')
  t.after(() => { server.close(); server.closeAllConnections() })
  await once(server, 'listening')
  const child = spawn(process.env.SWIFT_DIRECTORY_CHECK, [
    'http://127.0.0.1:' + server.address().port, '--revalidate'
  ], { stdio: 'inherit' })
  t.after(() => child.kill())
  const [code] = await once(child, 'exit')
  assert.equal(code, 0)
  assert.equal(requests, replies.length)
})

test('directory probe uses no credentials and distinguishes legacy, redirected and unrelated services', {
  skip: !process.env.SWIFT_DIRECTORY_CHECK, timeout: 10000
}, async t => {
  const replies = [401, 404, 302, {service:'other',api:1}, {service:'SoSoRemote-Directory',api:2},
    {service:'SoSoRemote-Directory',api:1}, {service:'SoSoRemote-Directory',api:1,registration:'closed',relay:true}]
  const server = createServer(async (req, res) => {
    assert.equal(req.method, 'GET')
    assert.equal(req.url, '/v1/status')
    assert.equal(req.headers.authorization, undefined)
    assert.equal(req.headers.cookie, undefined)
    for await (const chunk of req) assert.equal(chunk.length, 0)
    const reply = replies.shift()
    if (reply === 302) res.setHeader('Location', '/unexpected')
    res.statusCode = typeof reply === 'number' ? reply : 200
    res.end(JSON.stringify(reply))
  }).listen(0, '127.0.0.1')
  t.after(() => { server.close(); server.closeAllConnections() })
  await once(server, 'listening')
  const child = spawn(process.env.SWIFT_DIRECTORY_CHECK, [
    'http://127.0.0.1:' + server.address().port, '--probe'
  ], {stdio:'inherit'})
  t.after(() => child.kill())
  const [code] = await once(child, 'exit')
  assert.equal(code, 0)
  assert.equal(replies.length, 0)
})
