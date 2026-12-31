import {mediaResponse} from './ranges.js'

const scope = self.registration.scope
const prefix = 'cavey-web-' + new URL(scope).pathname + ':'
const cacheName = prefix + __VERSION__
const urls = __ASSETS__.map(path => new URL(path, scope).href)
const index = new URL('index.html', scope).href
const media = new Map()
self.addEventListener('install', event => {
  // Don't skip waiting. Replacing the worker mid-song can interrupt playback.
  event.waitUntil(caches.open(cacheName).then(cache =>
    cache.addAll(urls.map(url => new Request(url, {cache:'reload'})))))
})
self.addEventListener('activate', event => event.waitUntil((async () => {
  for (const name of await caches.keys()) {
    if (name.startsWith(prefix) && name !== cacheName) await caches.delete(name)
  }
  await self.clients.claim()
})()))
function remember(key,stream) {
  if (!media.has(key) && media.size >= 3) media.delete(media.keys().next().value)
  media.set(key,stream)
}
self.addEventListener('message', e => {
  const {type,key,blob}=e.data || {}
  if (type==='cavey:release') media.delete(key)
  if (type==='cavey:ready' && e.source?.url?.startsWith(scope) &&
      /^[\da-f-]{36}$/.test(key) && blob instanceof Blob && blob.size && !media.has(key)) {
    remember(key,Promise.resolve(blob))
  }
})
async function source(key, clientId) {
  // WebKit can omit clientId on internal media requests. Only the window
  // owning this random handle replies. No account data appears in the URL.
  const owner = clientId && await self.clients.get(clientId)
  const windows = owner ? [owner] : await self.clients.matchAll({type:'window'})
  if (!windows.length) return null
  return new Promise(resolve => {
    const ports = []
    const finish = blob => {
      clearTimeout(timer)
      ports.forEach(port => port.close())
      resolve(blob)
    }
    const timer = setTimeout(() => finish(null), 90000)
    for (const client of windows) {
      const pair = new MessageChannel()
      ports.push(pair.port1)
      pair.port1.onmessage = event => finish(event.data)
      client.postMessage({type:'cavey:media', key}, [pair.port2])
    }
  })
}
async function serveMedia(event, key) {
  if (!media.has(key)) remember(key,source(key, event.clientId))
  const blob = await media.get(key)
  if (!blob) {
    media.delete(key)
    return new Response(null, {status:404})
  }
  return mediaResponse(blob, event.request.headers.get('range'), event.request.method === 'HEAD')
}
self.addEventListener('fetch', event => {
  const {request} = event
  if (!['GET','HEAD'].includes(request.method) || !request.url.startsWith(scope)) return
  const key = /^_audio\/([\da-f-]{36})$/.exec(request.url.slice(scope.length))?.[1]
  if (key && request.destination === 'audio') {
    event.respondWith(serveMedia(event, key))
    return
  }
  const path = request.url === scope ? index : request.url
  if (request.method !== 'GET' || !urls.includes(path)) return
  event.respondWith(caches.open(cacheName).then(async cache => (await cache.match(path)) || fetch(request)))
})
