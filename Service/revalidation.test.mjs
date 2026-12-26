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
  const replies = cases.flat()
  let requests = 0
  const server = createServer(async (req, res) => {
    assert.equal(req.method, 'POST')
    assert.equal(req.url, '/v1/resolve')
    assert.equal(req.headers.authorization, 'Bearer fixture')
    let data = ''
    for await (const chunk of req) data += chunk
    assert.equal(JSON.parse(data).deviceID, original.id)
    const value = replies[requests++]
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
