// Read-only projection of the Drive layout in tools/gateway/Code.gs.
// A mobile client needs the index and its journal first. Look up media by
// Cavey ID on demand, so a first launch does not scan every encrypted song.
import { GatewayError, checkAbort } from './gateway-crypto.js'

export const safeId = id => typeof id === 'string' && /^[\w-]{1,200}$/.test(id)
const FIELDS = 'id,description,properties,size,createdTime,modifiedTime'
const ROOT = 'https://www.googleapis.com/drive/v3/files'
const notFound = () => new GatewayError('file_not_found', 'Файл не найден в этой библиотеке.', 404)
const incomplete = () => new GatewayError('incomplete_catalog', 'Google Диск вернул неполный каталог. Попробуйте обновить библиотеку.', 503)

function entryFromFile(file) {
  const props = file.properties
  if (!safeId(file.id) || !safeId(props?.c)) return null
  return {
    id: props.c,
    gid: file.id,
    tag: props.g,
    parent: props.p || '',
    folder: props.f === '1',
    state: props.s || '',
    meta: file.description,
    created: Date.parse(file.createdTime) || 0,
    modified: Date.parse(file.modifiedTime) || 0,
    size: Number(file.size || 0)
  }
}

export const signature = file => `${file.id}:${file.modified}:${file.size}`

export async function pool(items, limit, fn, signal) {
  let index = 0
  const out = new Array(items.length)
  await Promise.all(Array.from({length: Math.min(limit, items.length)}, async () => {
    while (index < items.length) {
      checkAbort(signal)
      const i = index++
      out[i] = await fn(items[i])
    }
  }))
  return out
}

export class DriveStore {
  constructor(store, vault, get) {
    if (!safeId(store)) throw incomplete()
    this.id = store
    this.vault = vault
    this.get = get
    this.media = new Map()
  }

  async list(property, values, signal) {
    const ids = new Set(values.filter(safeId))
    if (!ids.size) return []
    if (!['c', 'p', 'g'].includes(property)) throw incomplete()
    const filters = [...ids].map(id => `properties has { key='${property}' and value='${id}' }`)
    const q = `'${this.id}' in parents and trashed = false and (${filters.join(' or ')})`
    const entries = new Map()
    const seen = new Set()
    let page
    do {
      checkAbort(signal)
      const params = new URLSearchParams({q, fields: `nextPageToken,incompleteSearch,files(${FIELDS})`, pageSize: '1000'})
      if (page) params.set('pageToken', page)
      const data = await this.get(ROOT + '?' + params, null, r => r.json(), signal)
      if (!data || data.incompleteSearch || !Array.isArray(data.files)) throw incomplete()
      for (const file of data.files) {
        const item = entryFromFile(file)
        if (!item || !ids.has(file.properties[property])) continue
        if ((entries.get(item.id)?.modified ?? -1) <= item.modified) entries.set(item.id, item)
      }
      page = data.nextPageToken
      if (page && seen.has(page)) throw incomplete()
      seen.add(page)
    } while (page)
    return [...entries.values()].filter(item => item.state === '')
  }

  async named(names, signal) {
    const tags = await Promise.all(names.map(name => this.vault.nameTag(name)))
    const files = await this.list('g', tags, signal)
    // An index tag is only a lookup aid. Confirm the authenticated file name.
    const entries = await pool(files, 5, async item => {
      const meta = await this.vault.metadata(item)
      if (meta.name !== names[tags.indexOf(item.tag)]) return null
      return {...item, name: meta.name}
    }, signal)
    return entries.filter(Boolean)
  }

  async version(file, signal) {
    const meta = await this.get(ROOT + '/' + file.gid + '?fields=' + encodeURIComponent(FIELDS),
      null, r => r.json(), signal)
    const latest = entryFromFile(meta)
    if (!latest || latest.id !== file.id || latest.state || latest.parent !== file.parent ||
        latest.tag !== file.tag || latest.folder !== file.folder) throw notFound()
    return latest
  }

  // Load IDs in small groups for a visible row of album covers. Sharing only
  // metadata keeps cancelling one image independent of another image request.
  async locate(id, signal) {
    checkAbort(signal)
    if (!safeId(id)) throw notFound()
    let found = this.media.get(id)
    if (found) return found
    if (!this.pending) {
      this.pending = []
      // IndexedDB thumbnail misses complete in different tasks. Group them
      // into a single lookup, also sharing the audio and its embedded art.
      setTimeout(() => this.flushLookups(), 6)
    }
    const job = new Promise((resolve, reject) => this.pending.push({id, resolve, reject}))
    this.media.set(id, job)
    try {
      return await job
    } catch (error) {
      if (this.media.get(id) === job) this.media.delete(id)
      throw error
    }
  }

  async flushLookups() {
    const requests = this.pending
    this.pending = null
    while (requests.length) {
      const batch = requests.splice(0, 10)
      try {
        const rows = await this.list('c', batch.map(req => req.id))
        const entries = new Map(rows.filter(item => !item.folder).map(item => [item.id, item]))
        for (const req of batch) {
          const entry = entries.get(req.id)
          if (entry) req.resolve(entry)
          else req.reject(notFound())
        }
      } catch (error) {
        for (const req of batch) req.reject(error)
      }
    }
  }

  async read(entry, options = {}) {
    const url = ROOT + '/' + entry.gid + '?alt=media'
    const fetchBytes = (range, read) => this.get(url, range, read, options.signal, options.priority)
    return this.vault.read(entry, fetchBytes, options)
  }

  async json(entry, signal) {
    const data = await this.read(entry, {signal})
    checkAbort(signal)
    try {
      return JSON.parse(await data.text())
    } catch {
      throw new GatewayError('invalid_data', 'Повреждён файл данных Cavey.', 422)
    }
  }
}

const mediaTypes = {
  mp3: 'audio/mpeg', m4a: 'audio/mp4', mp4: 'audio/mp4', alac: 'audio/mp4',
  aac: 'audio/aac', flac: 'audio/flac', wav: 'audio/wav', opus: 'audio/ogg',
  ogg: 'audio/ogg', oga: 'audio/ogg', aiff: 'audio/aiff', webm: 'audio/webm'
}

async function typedBlob(blob, image, meta) {
  const bytes = new Uint8Array(await blob.slice(0, 16).arrayBuffer())
  const head = String.fromCharCode(...bytes)
  let mime
  if (image) {
    if (head.startsWith('\xff\xd8\xff')) mime = 'image/jpeg'
    else if (head.startsWith('\x89PNG\r\n\x1a\n')) mime = 'image/png'
    else if (head.startsWith('GIF87a') || head.startsWith('GIF89a')) mime = 'image/gif'
    else if (head.startsWith('RIFF') && head.slice(8, 12) === 'WEBP') mime = 'image/webp'
    else if (/ftyp(?:avif|avis)/.test(head)) mime = 'image/avif'
    else if (/ftyp(?:heic|heix|heim|mif1)/.test(head)) mime = 'image/heic'
    else if (head.startsWith('BM')) mime = 'image/bmp'
    else return null
  } else {
    if (head.startsWith('fLaC')) mime = 'audio/flac'
    else if (head.slice(4, 8) === 'ftyp') mime = 'audio/mp4'
    else if (head.startsWith('OggS')) mime = 'audio/ogg'
    else if (head.startsWith('RIFF') && head.slice(8, 12) === 'WAVE') mime = 'audio/wav'
    else if (head.startsWith('ID3')) mime = 'audio/mpeg'
    else if (bytes[0] === 255 && (bytes[1] & 246) === 240) mime = 'audio/aac'
    else if (bytes[0] === 255 && (bytes[1] & 224) === 224) mime = 'audio/mpeg'
    else {
      const extension = meta.name.split('.').pop().toLowerCase()
      if (Object.hasOwn(mediaTypes, extension)) mime = mediaTypes[extension]
      else if (/^audio\/[\w.+-]+$/i.test(meta.mimeType)) mime = meta.mimeType
      else throw new GatewayError('unsupported_audio', 'Формат этой записи не поддерживается.', 415)
    }
  }
  return blob.slice(0, blob.size, mime)
}

export async function readMedia(store, source, image, {signal, onProgress, priority}) {
  if (!source && image) return null
  if (!source) throw notFound()
  const file = await store.locate(source.id, signal)
  checkAbort(signal)
  const meta = await store.vault.metadata(file)
  const blob = await store.read(file, {signal, onProgress, priority, offset: source.offset, length: source.length})
  checkAbort(signal)
  return typedBlob(blob, image, meta)
}
