import {createServer} from 'node:http'
import {createServer as createTLS} from 'node:https'
import {readFileSync, readdirSync} from 'node:fs'
import {extname} from 'node:path'
import {fileURLToPath} from 'node:url'

export function preview({port = 4173, host = '127.0.0.1', cert, key} = {}) {
  const root = fileURLToPath(new URL('./dist/', import.meta.url))
  const files = new Set(readdirSync(root))
  const types = {
    '.html':'text/html; charset=utf-8','.webmanifest':'application/manifest+json',
    '.js':'text/javascript; charset=utf-8','.css':'text/css; charset=utf-8',
    '.png':'image/png','.ttf':'font/ttf','.txt':'text/plain; charset=utf-8'
  }
  function handle(req, res) {
    const name = req.url.split('?')[0].slice(1) || 'index.html'
    if (!files.has(name) || !['HEAD','GET'].includes(req.method)) {
      res.writeHead(404).end()
      return
    }
    res.writeHead(200, {
      'Content-Type':types[extname(name)],'X-Content-Type-Options':'nosniff',
      'X-Frame-Options':'DENY','Referrer-Policy':'no-referrer','Cache-Control':'no-cache'
    })
    res.end(req.method === 'HEAD' ? undefined : readFileSync(root + name))
  }
  if (host !== '127.0.0.1' && (!cert || !key)) throw new Error('Use HTTPS for non-loopback hosts')
  const server = cert && key
    ? createTLS({cert:readFileSync(cert),key:readFileSync(key)}, handle) : createServer(handle)
  return server.listen(port,host)
}
if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const {PORT, HOST, TLS_CERT, TLS_KEY} = process.env
  const server = preview({port:Number(PORT) || 4173,host:HOST,cert:TLS_CERT,key:TLS_KEY})
  server.on('listening', () => {
    const {address,port} = server.address()
    console.log((TLS_CERT ? 'https://' : 'http://') + address + ':' + port + '/')
  })
}
