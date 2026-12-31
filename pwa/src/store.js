// Separate local files from the signed-in library. The cloud key, session,
// library metadata and explicit offline downloads are sealed at rest.
let db
const encoder = new TextEncoder()
const decoder = new TextDecoder()
export function openDB() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open('cavey-ios-' + new URL('.', location.href).pathname, 1)
    req.onupgradeneeded = () => {
      for (const name of ['device','files','cloud']) req.result.createObjectStore(name)
    }
    req.onerror = () => reject(req.error)
    req.onsuccess = () => {
      db = req.result
      db.onversionchange = () => db.close()
      resolve()
    }
  })
}
function access(store, method, ...args) {
  return new Promise((resolve, reject) => {
    const tx = db.transaction(store, method === 'get' || method === 'getAllKeys' ? 'readonly' : 'readwrite')
    const request = tx.objectStore(store)[method](...args)
    tx.oncomplete = () => resolve(request.result)
    tx.onabort = () => reject(tx.error)
  })
}
export const read = key => access('device', 'get', key)
export const write = (key, value) => access('device', 'put', value, key)
let blobWrites = true
export async function getFile(key) {
  const value = await access('files','get',key)
  return value?.bytes instanceof ArrayBuffer ? new Blob([value.bytes],{type:value.type}) : value
}
export async function putFile(key,file) {
  // Some WebKit data stores reject Blob values even in a secure context.
  if (blobWrites) {
    try { return await access('files','put',file,key) }
    catch (e) {
      if (e.name === 'QuotaExceededError') throw e
      blobWrites = false
    }
  }
  return access('files','put',{type:file.type,bytes:await file.arrayBuffer()},key)
}
export const dropFile = key => access('files', 'delete', key)
export const dropCloud = key => access('cloud', 'delete', key)
export const cloudKeys = () => access('cloud', 'getAllKeys')

let activeKey
async function getKey() {
  let key = await read('key')
  if (!key) {
    key = await crypto.subtle.generateKey({name:'AES-GCM',length:256}, false, ['encrypt','decrypt'])
    try { await access('device','add',key,'key') }
    catch (e) {
      if (e.name !== 'ConstraintError') throw e
      key = await read('key')
    }
  }
  return key
}
let epoch = 0
export async function seal(id, value) {
  const turn = epoch
  const key = await (activeKey ??= getKey())
  const iv = crypto.getRandomValues(new Uint8Array(12))
  const blob = value instanceof Blob
  const bytes = blob ? await value.arrayBuffer() : encoder.encode(JSON.stringify(value))
  const data = await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:encoder.encode(id)}, key, bytes)
  if (turn !== epoch) return
  await access('cloud','put',{iv,data,type:blob ? value.type : null},id)
}
export async function unseal(id) {
  const record = await access('cloud','get',id)
  if (!record) return
  const key = await (activeKey ??= getKey())
  const bytes = await crypto.subtle.decrypt({
    name:'AES-GCM',iv:record.iv,additionalData:encoder.encode(id)
  }, key, record.data)
  return record.type !== null ? new Blob([bytes],{type:record.type}) : JSON.parse(decoder.decode(bytes))
}
export async function clearCloud() {
  epoch++
  activeKey = null
  return new Promise((resolve,reject) => {
    const tx = db.transaction(['cloud','device'],'readwrite')
    tx.objectStore('cloud').clear()
    tx.objectStore('device').delete('key')
    tx.oncomplete = () => resolve()
    tx.onabort = () => reject(tx.error)
  })
}
export function audioKey(t) { return 'audio-' + JSON.stringify([t.id,t.version]) }
export function imageKey(t) { return 'cover-' + JSON.stringify([t.id,t.coverVersion || t.version]) }
