// Loopback only. Exercise a slow lookup followed by a transient failure
// once per simulator login, then use the normal directory for the session.
import { directory } from '../Service/directory.mjs'

const server = directory(process.env.DIRECTORY_DB)
const [handle] = server.listeners('request')
server.off('request', handle)
const attempts = new Map()
const interrupted = new Map()
server.on('request', (req, res) => {
  if (process.env.TEST_RECOVERY === '1' && req.method === 'GET' && req.url === '/v1/devices') {
    const auth = req.headers.authorization
    const count = interrupted.get(auth) ?? 0
    if (count < 2) {
      interrupted.set(auth, count + 1)
      res.writeHead(503).end()
      return
    }
    if (count === 2) {
      interrupted.set(auth, 3)
      if (!req.headers.prefer) res.once('finish', () => {
        if ([200,204].includes(res.statusCode)) console.log('Immediate recovery')
      })
    }
  }
  if (req.method === 'POST' && req.url === '/v1/resolve') {
    const controller = req.headers.authorization
    const attempt = (attempts.get(controller) ?? 0) + 1
    attempts.set(controller, attempt)
    if (attempt === 1) {
      const timer = setTimeout(() => handle(req, res), 6500)
      res.once('close', () => {
        clearTimeout(timer)
        if (!res.writableEnded) console.log('Lookup cancelled')
      })
      return
    }
    if (attempt === 2) {
      req.resume()
      res.writeHead(503, {'Content-Type':'application/json'})
      res.end('{"status":503}')
      return
    }
  }
  return handle(req, res)
})
server.listen(8787, '127.0.0.1', () => console.log('Directory listening on 127.0.0.1:8787'))
