// Wire compatibility with lib/core/cloud/vps_vault.dart and lib/core/vps/e2ee.dart.
// The root key is used only by Web Crypto. No key or plaintext goes to Drive.
export class GatewayError extends Error {
  constructor(code, message, status = 400) {
    super(message)
    this.name = 'GatewayError'
    this.code = code
    this.status = status
  }
}

export function checkAbort(signal) {
  if (signal?.aborted) throw new DOMException('Запрос отменён', 'AbortError')
}

export const utf8 = new TextEncoder()
export const hex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('')

export function decode64(value) {
  const raw = atob(value.replace(/-/g, '+').replace(/_/g, '/'))
  return Uint8Array.from(raw, c => c.charCodeAt(0))
}

export function validKey(value) {
  const key = String(value ?? '').trim().toLowerCase()
  if (!/^[\da-f]{64}$/.test(key)) {
    throw new GatewayError('invalid_key', 'Нужен ключ библиотеки Cavey из 64 шестнадцатеричных символов.')
  }
  return key
}

const CHUNK = 256 * 1024
const HEADER = 36
const TAG = 16
const BLOCK = CHUNK + TAG
const HEADER_MAGIC = 'CAVEY02!'
const AES = {name: 'AES-GCM', length: 256}
const damaged = () => new GatewayError('corrupt_file', 'Не удалось проверить целостность файла Cavey.', 422)

async function openKey(root, info, salt = new Uint8Array(32), mac = false) {
  return crypto.subtle.deriveKey(
    {name: 'HKDF', hash: 'SHA-256', salt, info: utf8.encode(info)},
    root, mac ? {name: 'HMAC', hash: 'SHA-256', length: 256} : AES,
    false, mac ? ['sign'] : ['decrypt','encrypt']
  )
}

async function decrypt(key, iv, additionalData, cipher) {
  try {
    const bytes = await crypto.subtle.decrypt({name: 'AES-GCM', iv, additionalData, tagLength: 128}, key, cipher)
    return new Uint8Array(bytes)
  } catch {
    throw damaged()
  }
}

export async function makeVault(key) {
  if (!globalThis.crypto?.subtle) {
    throw new GatewayError('secure_context', 'Откройте Cavey через HTTPS для защищённого доступа к библиотеке.')
  }
  const bytes = Uint8Array.from(validKey(key).match(/../g), s => parseInt(s, 16))
  const root = await crypto.subtle.importKey('raw', bytes, 'HKDF', false, ['deriveKey'])
  bytes.fill(0)
  const [metaKey, tagKey] = await Promise.all([
    openKey(root, 'cavey/v2/meta'),
    openKey(root, 'cavey/v2/name-tag', undefined, true)
  ])
  return {
    async nameTag(name) {
      const mac = await crypto.subtle.sign('HMAC', tagKey, utf8.encode(name))
      return hex(new Uint8Array(mac, 0, 16))
    },
    // Match VpsVault.sealMeta and sealContent for immutable journal entries
    // and cover images. These are bounded by the gateway inline limit.
    async create(id, parent, name, mimeType, bytes) {
      const body = {id, parent, nameTag:await this.nameTag(name)}
      const metadata = {name,mimeType}
      if (bytes) {
        if (bytes.length === 0 || bytes.length > 2000000) {
          throw new GatewayError('too_large','Выберите изображение размером до 2 МБ.')
        }
        metadata.size = bytes.length
        const header = new Uint8Array(HEADER)
        header.set(utf8.encode(HEADER_MAGIC))
        new DataView(header.buffer).setUint32(8,CHUNK)
        new DataView(header.buffer).setUint32(16,bytes.length)
        crypto.getRandomValues(header.subarray(20))
        const dataKey = await openKey(root,'cavey/v2/object/' + id,header.subarray(20))
        const parts = [header]
        const idBytes = utf8.encode(id)
        const additionalData = new Uint8Array(HEADER + idBytes.length + 4)
        additionalData.set(header)
        additionalData.set(idBytes,HEADER)
        for (let offset=0;offset<bytes.length;offset+=CHUNK) {
          const iv = new Uint8Array(12)
          new DataView(iv.buffer).setUint32(8,offset/CHUNK)
          additionalData.set(iv.subarray(8),additionalData.length-4)
          parts.push(await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData},
            dataKey,bytes.subarray(offset,offset+CHUNK)))
        }
        body.content = await encodeParts(parts)
      } else body.folder = true
      const iv = crypto.getRandomValues(new Uint8Array(12))
      const additionalData = utf8.encode('cavey/meta/v1/' + id)
      const encrypted = await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData},metaKey,
        utf8.encode(JSON.stringify(metadata)))
      body.meta = await encodeParts([Uint8Array.of(1),iv,encrypted])
      return body
    },
    async metadata(entry) {
      try {
        const raw = decode64(entry.meta)
        if (raw.length < 29 || raw[0] !== 1) throw damaged()
        const clear = await decrypt(metaKey, raw.subarray(1, 13),
          utf8.encode('cavey/meta/v1/' + entry.id), raw.subarray(13))
        const obj = JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(clear))
        if (typeof obj?.name !== 'string') throw damaged()
        return obj
      } catch {
        throw new GatewayError('invalid_metadata', 'Не удалось открыть карточку файла. Проверьте ключ библиотеки.', 422)
      }
    },
    read(entry, fetchBytes, options) {
      return readObject(root, entry, fetchBytes, options)
    }
  }
}

// Fetch receives one bounded range or the entire object. A cover embedded
// near the beginning of a track needs only the first authenticated records.
async function readObject(root, entry, fetchBytes, {offset = 0, length, signal, onProgress} = {}) {
  const size = entry.size
  const partial = length !== undefined
  if (!Number.isSafeInteger(size) || size <= HEADER + TAG || !entry.id ||
      !Number.isSafeInteger(offset) || offset < 0 ||
      (partial && (!Number.isSafeInteger(length) || length < 1 || offset + length > size))) throw damaged()
  const first = Math.floor(offset / CHUNK)
  const last = partial ? Math.floor((offset + length - 1) / CHUNK) : Math.ceil((size - HEADER) / BLOCK) - 1
  const start = HEADER + first * BLOCK
  const end = Math.min(size, HEADER + (last + 1) * BLOCK)
  const separate = partial && first > 0
  let header
  if (separate) {
    header = await fetchBytes([0, HEADER], resp => consume(resp, 0, HEADER, size,
      async take => take(HEADER), signal))
  }
  const begin = separate ? start : 0
  return fetchBytes(partial ? [begin, end] : null, resp => consume(resp, begin, end, size,
    async take => {
      const raw = header ?? await take(HEADER)
      const view = new DataView(raw.buffer, raw.byteOffset, raw.byteLength)
      const plain = view.getUint32(12) * 4294967296 + view.getUint32(16)
      const count = Math.ceil(plain / CHUNK)
      if (String.fromCharCode(...raw.subarray(0, 8)) !== HEADER_MAGIC ||
          view.getUint32(8) !== CHUNK || plain <= 0 || count > 4294967296 ||
          HEADER + plain + count * TAG !== size || (partial && offset + length > plain)) throw damaged()
      const key = await openKey(root, 'cavey/v2/object/' + entry.id, raw.subarray(20))
      const id = utf8.encode(entry.id)
      const iv = new Uint8Array(12)
      const aad = new Uint8Array(HEADER + id.length + 4)
      aad.set(raw)
      aad.set(id, HEADER)
      const parts = []
      const total = length ?? plain
      let loaded = 0
      for (let i = first; i <= last; i++) {
        checkAbort(signal)
        const recordStart = i * CHUNK
        const n = Math.min(CHUNK, plain - recordStart)
        const cipher = await take(n + TAG)
        new DataView(iv.buffer).setUint32(8, i)
        aad.set(iv.subarray(8), aad.length - 4)
        const record = await decrypt(key, iv, aad, cipher)
        checkAbort(signal)
        const slice = record.subarray(Math.max(0, offset - recordStart), Math.min(n, offset + total - recordStart))
        // Blob parts let WebKit retain completed records outside the JS heap.
        parts.push(new Blob([slice]))
        loaded += slice.length
        onProgress?.({phase: 'audio', loaded, total})
      }
      if (loaded !== total) throw damaged()
      return new Blob(parts)
    }, signal))
}

// The encrypted body is consumed one record at a time. Never expose a
// partially decrypted object if a late record or the declared length fails.
async function consume(response, start, end, size, read, signal) {
  const contentRange = response.headers.get('content-range')
  if (response.status === 206 && contentRange && contentRange !== `bytes ${start}-${end - 1}/${size}`) throw damaged()
  if (response.status !== 206 && (response.status !== 200 || start !== 0)) throw damaged()
  const reader = response.body?.getReader()
  let buf = reader ? new Uint8Array() : new Uint8Array(await response.arrayBuffer())
  let consumed = 0
  async function take(n) {
    if (consumed + n > end - start) throw damaged()
    const out = new Uint8Array(n)
    for (let pos = 0; pos < n;) {
      checkAbort(signal)
      if (buf.length === 0) {
        const chunk = await reader?.read()
        if (!chunk || chunk.done) throw damaged()
        buf = chunk.value
        continue
      }
      const len = Math.min(n - pos, buf.length)
      out.set(buf.subarray(0, len), pos)
      pos += len
      buf = buf.subarray(len)
    }
    consumed += n
    return out
  }
  try {
    const result = await read(take)
    if (consumed !== end - start) throw damaged()
    if (response.status === 206 || end === size) {
      if (buf.length || (reader && !(await reader.read()).done)) throw damaged()
    }
    return result
  } finally {
    await reader?.cancel().catch(() => {})
  }
}

async function encodeParts(parts) {
  const arr = new Uint8Array(await new Blob(parts).arrayBuffer())
  let raw = ''
  for (let i=0;i<arr.length;i+=8192) raw += String.fromCharCode(...arr.subarray(i,i+8192))
  return btoa(raw)
}
