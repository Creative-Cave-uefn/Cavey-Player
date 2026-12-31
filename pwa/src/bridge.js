// Start the first play() inside the original tap, even if Drive or IndexedDB
// has not delivered the bytes yet. Other clients cannot guess this per-play URL.
export function mediaBridge(sw) {
  if (!sw) return
  const streams = new Map()
  sw.addEventListener('message', event => {
    if (event.data?.type !== 'cavey:media' || !event.ports[0]) return
    const promise = streams.get(event.data.key)
    if (!promise) return
    const reply = blob => event.ports[0].postMessage(blob)
    promise.then(reply, () => reply(null))
  })
  return {
    register(promise) {
      if (!sw.controller) return null
      const key = crypto.randomUUID()
      const url = new URL('./_audio/' + key, document.baseURI).href
      streams.set(key, promise)
      return {url, prime(blob) {
        // A locked page may not answer a new MessageChannel request in time.
        // Pass a reference to the immutable Blob while the page is running.
        if (streams.has(key)) sw.controller?.postMessage({type:'cavey:ready',key,blob})
      }, remove() {
        streams.delete(key)
        sw.controller?.postMessage({type:'cavey:release', key})
      }}
    }
  }
}
