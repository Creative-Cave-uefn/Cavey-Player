// Read-only compatibility with ListenBook, ListenReplica and ImportedListens.
// Drive stores daily counters, never a native playback timestamp. The UI can
// present a day but must not treat a bucket as one precise listening event.
import { GatewayError, checkAbort, decode64, hex, utf8 } from './gateway-crypto.js'
import { pool, signature } from './gateway-drive.js'
import {background} from './background.js'

const partKey = /^([cli])\.([a-f0-9]{24})\.(\d{4}-(?:0[1-9]|1[0-2])|all|meta)$/
const dayKey = /^\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])$/
const invalid = () => new GatewayError('invalid_history', 'Не удалось проверить часть истории прослушиваний.', 422)
const entries = obj => Object.entries(obj ?? {})
const positive = n => Number.isSafeInteger(n) && n > 0 ? n : 0
const add = (a, b) => a + b
const minus = (a, b) => Math.max(0, a - b)
const word = s => s.trim().toLowerCase().replace(/\s+/g, ' ').replaceAll('’', "'")
const songKey = (artist, title) => word(artist) + '\x00' + word(title)

function bucket(map, key) {
  if (!map.has(key)) map.set(key, new Map())
  return map.get(key)
}

function combine(target, from, op = Math.max) {
  for (const [k, row] of from) {
    const prev = target.get(k)
    const value = {plays: op(prev?.plays ?? 0, row.plays), ms: op(prev?.ms ?? 0, row.ms)}
    target.set(k, value)
  }
  return target
}

function counters(data, month) {
  const values = new Map()
  for (const [field, days] of [['plays', data?.p], ['ms', data?.t]]) {
    for (const [day, tracks] of entries(days)) {
      if (!dayKey.test(day) || (month && !day.startsWith(month + '-'))) throw invalid()
      for (const [id, n] of entries(tracks)) {
        const key = day + id
        if (!values.has(key)) values.set(key, {plays: 0, ms: 0})
        values.get(key)[field] = positive(n)
      }
    }
  }
  return values
}

function matchSongs(index) {
  const exact = new Map(), primary = new Map()
  for (const track of index.byId.values()) {
    const key = songKey(track.artist, track.title)
    if (!exact.has(key) || track.id < exact.get(key)) exact.set(key, track.id)
    if (track.artists.length > 1) {
      const first = songKey(track.artists[0], track.title)
      primary.set(first, primary.has(first) && primary.get(first) !== track.id ? null : track.id)
    }
  }
  return key => exact.get(key) ?? primary.get(key)
}

async function unpack(input) {
  if (typeof input !== 'string' || !input.startsWith('gz:')) return input
  if (typeof DecompressionStream === 'undefined') throw invalid()
  // Same decompression limit as the native client.
  const reader = new Blob([decode64(input.slice(3))]).stream()
    .pipeThrough(new DecompressionStream('gzip')).getReader()
  const pieces = []
  let length = 0
  try {
    for (;;) {
      const {done, value} = await reader.read()
      if (done) break
      length += value.length
      if (length > 48 * 1024 * 1024) throw invalid()
      pieces.push(value)
    }
    return JSON.parse(await new Blob(pieces).text())
  } finally {
    await reader.cancel().catch(() => {})
  }
}

function importDays(chunks) {
  // A generation marker with no songs can explicitly disconnect an account.
  const latest = [...chunks].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? 1 : a[0] > b[0] ? -1 : 0))[0]
  const songs = new Map()
  if (!latest?.[0]) return songs
  for (const [account, , rows] of chunks) {
    if (account !== latest[0]) continue
    for (const [artist, title, , days, duration] of rows) {
      const key = songKey(artist, title)
      if (!songs.has(key)) songs.set(key, {duration, days: new Map()})
      const song = songs.get(key)
      song.duration ??= duration
      for (const [day, raw] of entries(days)) {
        if (!dayKey.test(day)) continue
        if (!song.days.has(day)) song.days.set(day, {n: 0, sp: 0, ms: 0, events: new Map()})
        const row = song.days.get(day)
        const [n, sp, ms, tokens] = Array.isArray(raw) ? raw : [raw]
        row.n = Math.max(row.n, positive(n))
        row.sp = Math.max(row.sp, positive(sp))
        row.ms = Math.max(row.ms, positive(ms))
        for (const [token, heard] of entries(tokens)) {
          if (token.length === 24 && (heard === -1 || positive(heard) && heard <= 86400000)) {
            row.events.set(token, Math.max(row.events.get(token) ?? -1, heard))
          }
        }
      }
    }
  }
  return songs
}

function addImports(out, index, sources, exact, near) {
  if (sources.length === 0) return
  const songs = importDays(sources)
  const imported = new Set()
  for (const song of songs.values()) {
    for (const row of song.days.values()) {
      for (const key of row.events.keys()) imported.add(key)
    }
  }
  // Prefer an exact native play, then absorb a single closest imported play
  // at ±1, ±2 or ±3 seconds. Two devices may upload the same listen.
  const used = new Set(exact)
  const matched = new Set([...exact].filter(k => imported.has(k)))
  const keys = [...near.keys()].filter(k => exact.has(k)).sort()
  for (let distance = 0; distance < 3; distance++) {
    for (const key of keys) {
      if (matched.has(key)) continue
      for (const side of [0, 1]) {
        const start = 48 * distance + 24 * side
        const adjacent = near.get(key).slice(start, start + 24)
        if (!used.has(adjacent) && imported.has(adjacent)) {
          used.add(adjacent)
          matched.add(key)
          break
        }
      }
    }
  }

  const match = matchSongs(index)
  for (const [key, song] of songs) {
    const id = match(key)
    if (!id) continue // This API returns listens for playable library tracks.
    const duration = index.byId.get(id).durationMs || positive(song.duration) || 210000
    const seen = new Set()
    for (const day of [...song.days.keys()].sort()) {
      const row = song.days.get(day)
      let n = 0, sp = 0, ms = 0, repeated = 0, repeatedSp = 0, repeatedMs = 0
      for (const [token, heard] of row.events) {
        const duplicate = seen.has(token) || used.has(token)
        seen.add(token)
        if (heard === -1) {
          n++
          if (duplicate) repeated++
        } else {
          ms += heard
          if (duplicate) repeatedMs += heard
          if (heard >= 30000) {
            sp++
            if (duplicate) repeatedSp++
          }
        }
      }
      n = Math.max(n, row.n) - repeated
      sp = Math.max(sp, row.sp) - repeatedSp
      ms = Math.max(ms, row.ms) - repeatedMs
      const estimate = Math.max(n - sp, 0) * duration
      const dest = out.get(day + id) ?? {plays: 0, ms: 0, estimatedMs: 0}
      dest.plays += Math.max(n, sp)
      dest.ms += ms + estimate
      dest.estimatedMs += estimate
      out.set(day + id, dest)
    }
  }
}

async function digest(data) {
  return hex(new Uint8Array(await crypto.subtle.digest('SHA-256', utf8.encode(JSON.stringify(data))))).slice(0, 24)
}

export async function projectHistory(index, me, parts) {
  const streams = new Map(), old = new Map(), base = new Map(), floor = new Map()
  const exact = new Set(), near = new Map(), sources = []
  for (const {key, row} of parts) {
    let source
    if (!key) {
      if (row.email && row.email !== me) throw invalid()
      const total = counters({p: row.plays, t: row.lt})
      combine(floor, total)
      const devices = entries(row.dv)
      if (devices.length) {
        const saved = new Map()
        for (const [id, counts] of devices) {
          const values = counters(counts)
          combine(saved, values, add)
          combine(bucket(old, id), values)
        }
        combine(base, combine(total, saved, minus))
      }
      source = row.lf
    } else {
      const match = partKey.exec(key)
      const data = row.data
      if (!match || row.v !== 3 || row.member !== me || row.key !== key || !data ||
          row.hash !== await digest(data)) throw invalid()
      const [, type, stream, month] = match
      if (type === 'c') {
        if (month.length !== 7) throw invalid()
        combine(bucket(streams, stream), counters(data, month))
        for (const token of data.keys ?? []) if (typeof token === 'string' && token.length === 24) exact.add(token)
        for (const [token, value] of entries(data.near)) {
          if (typeof value === 'string' && value.length === 144) near.set(token, value)
        }
      } else if (type === 'l') {
        if (stream !== row.hash || !data.devices) throw invalid()
        combine(base, counters(data.base, month))
        combine(floor, counters(data.floor, month))
        for (const [id, counts] of entries(data.devices)) combine(bucket(old, id), counters(counts, month))
      } else {
        source = data.lf
      }
    }
    if (source != null) {
      const decoded = await unpack(source)
      if (!Array.isArray(decoded) || typeof decoded[0] !== 'string' ||
          !Number.isInteger(decoded[1]) || !Array.isArray(decoded[2])) throw invalid()
      if (key) {
        const month = key.split('.').pop()
        if (decoded[2].some(song => Object.keys(song[3]).some(day => !day.startsWith(month + '-')))) throw invalid()
      }
      sources.push(decoded)
    }
  }
  for (const values of old.values()) combine(base, values, add)
  combine(base, floor)
  for (const values of streams.values()) combine(base, values, add)

  const result = new Map()
  for (const [key, row] of base) {
    const id = index.resolve(key.slice(10))
    if (!index.byId.has(id)) continue
    const mapped = key.slice(0, 10) + id
    const prev = result.get(mapped)
    result.set(mapped, {plays: row.plays + (prev?.plays || 0), ms: row.ms + (prev?.ms || 0), estimatedMs: 0})
  }
  addImports(result, index, sources, exact, near)
  const history = []
  for (const [key, stats] of result) {
    if (!stats.plays && !stats.ms) continue
    const day = key.slice(0, 10)
    history.push({trackId: key.slice(10), day, at: new Date(day + 'T00:00:00').getTime(), ...stats})
  }
  return history.sort((a, b) => b.at - a.at || b.plays - a.plays || b.ms - a.ms)
}

export async function readHistory(store, me, cache, {signal, onProgress, previous} = {}) {
  const files = await store.list('p', cache.dataFolders, signal)
  const encoded = btoa(String.fromCharCode(...utf8.encode(me))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
  const prefix = 'listens-v3-' + encoded + '.'
  const own = []
  const labels = new Map()
  await pool(files, 6, async file => {
    if (file.folder || file.size === 0) return
    const token = signature(file)
    let name = cache.labels?.get(token)
    if (name == null) name = (await store.vault.metadata(file)).name
    if (name === 'user-' + me + '.json') own.push({file, key: null})
    else if (name.startsWith(prefix) && name.endsWith('.json')) {
      const key = name.slice(prefix.length, -5)
      if (partKey.test(key) && !key.endsWith('.all')) own.push({file, key})
    } else name = ''
    labels.set(token, name)
  }, signal)

  // Reuse unchanged days as a single projection. Do not retain all native
  // event identifiers and import payloads in the mobile JS heap.
  own.sort((a, b) => a.file.modified - b.file.modified || a.file.id.localeCompare(b.file.id))
  const version = cache.index.library.version + '|' + own.map(e => signature(e.file)).join('|')
  if (cache.historyVersion === version) return cache.history
  if (previous?.version === version && previous.member === me && Array.isArray(previous.rows)) {
    Object.assign(cache, {labels, historyVersion: version, history:previous.rows})
    return previous.rows
  }
  let loaded = 0
  const parts = await pool(own, 4, async ({file, key}) => {
    const row = await store.json(file, signal)
    onProgress?.({phase: 'history', loaded: ++loaded, total: own.length})
    return {key, row}
  }, signal)
  checkAbort(signal)
  const index=cache.index
  const projected=parts.length && await background('history',{
    tracks:index.library.tracks,merges:index.library.checkpoint?.merges||[...index.merges],me,parts
  })
  const history = projected || await projectHistory(index, me, parts)
  checkAbort(signal)
  Object.assign(cache, {labels, historyVersion: version, history})
  return history
}
