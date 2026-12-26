import { get } from 'node:https'
import { readFileSync, existsSync } from 'node:fs'

// Connect inside the container and validate the certificate for the client-facing name.
const ca = '/tls/ca.pem'
const req = get({
  hostname: '127.0.0.1', port: 8787, servername: process.env.SERVICE_NAME,
  path: '/v1/status', agent: false,
  ca: existsSync(ca) ? readFileSync(ca) : undefined,
  signal: AbortSignal.timeout(3500)
}, async res => {
  let data = ''
  for await (const chunk of res) data += chunk
  const result = JSON.parse(data)
  if (res.statusCode !== 200 || result.service !== 'SoSoRemote-Directory' || result.api !== 1) {
    process.exitCode = 1
  }
})
req.on('error', error => {
  console.error(error.code || error.name)
  process.exitCode = 1
})
