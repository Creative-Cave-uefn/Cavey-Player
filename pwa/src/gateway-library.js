// Read-only replay of LibraryData and LibraryJournal. Never write a snapshot,
// compact a journal, or create missing folders when opening someone’s library.
import { GatewayError, checkAbort, hex, utf8 } from './gateway-crypto.js'
import { pool, safeId, signature } from './gateway-drive.js'
import {background} from './background.js'

const items = value => Array.isArray(value) ? value : []
const text = value => typeof value === 'string' ? value : ''
const integer = n => Number.isSafeInteger(Number(n)) && Number(n) > 0 ? Number(n) : null
const entries = obj => Object.entries(obj ?? {})
const compare = (a, b) => a < b ? -1 : a > b ? 1 : 0
const byCreated = (a, b) => a.created - b.created || compare(a.id, b.id)

const tyler = /\btyler\s*,?\s*the\s+creator\b/ig
const king = /\bking\s+gizzard\s*(?:&|,|and)\s*the\s+lizard\s+wizard\b/ig
const canonical = name => name.trim()
  .replace(tyler, 'Tyler, The Creator').replace(king, 'King Gizzard & the Lizard Wizard')

function performers(artist, title, manual) {
  const names = new Map()
  function add(raw, edited) {
    const input = raw.replace(tyler, '\x02T\x02').replace(king, '\x02K\x02')
    const separator = edited
      ? /\s*(?:,|;|\s\/\s|\s(?:feat\.?|ft\.?|featuring|при\s+уч\.?|x|×|vs\.?)\s)\s*/i
      : /\s*(?:,|;|\s\/\s|\s&\s|\s(?:feat\.?|ft\.?|featuring|при\s+уч\.?|x|×|vs\.?)\s)\s*/i
    for (const part of input.split(separator)) {
      const name = part.replaceAll('\x02T\x02', 'Tyler, The Creator')
        .replaceAll('\x02K\x02', 'King Gizzard & the Lizard Wizard').trim()
      if (name && !names.has(name.toLowerCase())) names.set(name.toLowerCase(), name)
    }
  }
  add(artist, manual)
  for (const match of title.matchAll(/[([]\s*(?:feat\.?|ft\.?|featuring|при\s+уч\.?)\s+([^)\]]+)[)\]]/gi)) add(match[1], false)
  return [...names.values()]
}

function replay(base, journal, me) {
  const records = new Map(entries(base.tracks))
  const merges = new Map(entries(base.merged))
  const hidden = new Set(items(base.hidden))
  const deleted = new Set(Object.keys(base.deleted ?? {}))
  const edits = new Map(entries(base.edits))
  const liked = new Map()
  const playlists = new Map()
  const seen = new Set(Object.keys(base.appliedOps ?? {}))
  const absorbed = new Set(items(base.absorbed))

  function resolve(id) {
    for (let i = 0; i < 10 && merges.has(id); i++) id = merges.get(id)
    return id
  }
  function addPlaylist(p) {
    if (p?.id && !playlists.has(p.id)) playlists.set(p.id, {...p, items: [...items(p.items)]})
  }
  function edit(id, fields) {
    edits.set(id, {...edits.get(id), ...fields})
  }
  for (const p of items(base.playlists)) addPlaylist(p)
  for (const [id, who] of entries(base.likes)) {
    if (items(who).includes(me)) liked.set(resolve(id), Number(base.lt?.[id + '|' + me]) || 0)
  }

  for (const file of journal) {
    if (absorbed.has(file.id)) continue
    for (const op of file.ops) {
      if (!op || (op.oid && seen.has(op.oid))) continue
      if (op.oid) seen.add(op.oid)
      const id = op.id
      const playlist = playlists.get(id)
      switch (op.op) {
        case 'removeSource':
          for (const [k, t] of records) if (t.s === id) records.delete(k)
          break
        case 'upsertTracks':
          for (const [k, t] of entries(op.tracks)) if (!deleted.has(k)) records.set(k, t)
          break
        case 'removeTracks':
          for (const k of items(op.ids)) records.delete(k)
          break
        case 'createPlaylist':
          addPlaylist(op.playlist)
          break
        case 'renamePlaylist':
          if (playlist) playlist.name = op.name
          break
        case 'deletePlaylist':
          playlists.delete(id)
          break
        case 'addToPlaylist':
          if (playlist) playlist.items = [...new Set([...playlist.items, ...items(op.items).map(resolve)])]
          break
        case 'removeFromPlaylist':
          if (playlist) playlist.items = playlist.items.filter(x => x !== op.track && x !== resolve(op.track))
          break
        case 'movePlaylistItem': {
          const track = resolve(op.track)
          const old = playlist?.items.indexOf(track) ?? -1
          if (old < 0) break
          playlist.items.splice(old, 1)
          playlist.items.splice(op.after == null ? 0 : playlist.items.indexOf(op.after) + 1, 0, track)
          break
        }
        case 'mergeTracks': {
          const keep = resolve(op.keep)
          for (const copy of items(op.drop)) {
            if (copy === keep || resolve(copy) === keep) continue
            merges.set(copy, keep)
            hidden.add(copy)
            if (liked.has(copy)) {
              liked.set(keep, Math.max(liked.get(keep) || 0, liked.get(copy)))
              liked.delete(copy)
            }
            if (edits.has(copy) && !edits.has(keep)) edits.set(keep, edits.get(copy))
            for (const list of playlists.values()) {
              const i = list.items.indexOf(copy)
              if (i < 0) continue
              if (list.items.includes(keep)) list.items.splice(i, 1)
              else list.items[i] = keep
            }
          }
          break
        }
        case 'unmergeTrack':
          merges.delete(id)
          hidden.delete(id)
          break
        case 'deleteTracks':
          for (const k of Object.keys(op.ids ?? {})) {
            records.delete(k)
            deleted.add(k)
            hidden.delete(k)
            liked.delete(k)
            edits.delete(k)
            for (const list of playlists.values()) list.items = list.items.filter(item => item !== k)
          }
          break
        case 'purged':
          for (const k of items(op.ids)) deleted.delete(k)
          break
        case 'hideTrack':
          if (op.on) hidden.add(id)
          else hidden.delete(id)
          break
        case 'editTrack':
          edit(id, op.fields)
          break
        case 'setMeta':
          for (const [k, fields] of entries(op.meta)) edit(k, fields)
          break
        case 'like':
          if (op.email === me) {
            if (op.on) liked.set(resolve(id), Number(op.ts) || 0)
            else liked.delete(resolve(id))
          }
          break
      }
    }
  }
  return {records, edits, liked, playlists, hidden, deleted, resolve, merges}
}

function ownArt(id, record, custom, version) {
  if (safeId(custom)) return {id: custom, version: custom}
  if (safeId(record.c)) return {id: record.c, version: record.c}
  const [offset, length] = items(record.p)
  if (Number.isSafeInteger(offset) && offset >= 0 && integer(length)) {
    return {id, offset, length, version: [id, version, offset, length].join(':')}
  }
}

export function projectLibrary(base, journal, me, version) {
  if (!base?.tracks || typeof base.tracks !== 'object' || Array.isArray(base.tracks)) {
    throw new GatewayError('invalid_library', 'В файле библиотеки нет списка треков.', 422)
  }
  const state = replay(base, journal, me)
  const {edits, liked, hidden, deleted, resolve} = state
  const tags = edits.get('u:' + me) || {}
  const tracks = [], artwork = new Map(), albumArt = new Map()
  for (const [id, raw] of state.records) {
    if (!safeId(id) || !raw || hidden.has(id) || deleted.has(id) || resolve(id) !== id) continue
    const edit = edits.get(id) ?? {}
    const title = text(edit.t) || text(raw.t) || 'Без названия'
    const artist = canonical(text(edit.a ?? raw.a)) || 'Неизвестный исполнитель'
    const albumArtist = canonical(text(edit.aa ?? raw.aa)) || artist
    const taggedAlbum = text(edit.al ?? raw.al)
    const album = taggedAlbum || text(raw.path).split('/').pop() || 'Без альбома'
    const albumKey = text(edit.release) || albumArtist.toLowerCase() + '\x01' + album.toLowerCase()
    const albumCover = edits.get('album:' + albumKey)?.cv
    const mediaVersion = text(raw.md5) || [text(raw.m), raw.sz ?? 0].join(':')
    const art = ownArt(id, raw, edit.cv || albumCover, mediaVersion)
    if (art) {
      artwork.set(id, art)
      if (taggedAlbum && !edit.cv && !albumArt.has(albumKey)) albumArt.set(albumKey, art)
    }
    const added = text(raw.ua) || text(raw.ca)
    tracks.push({
      id, title, artist, album, albumArtist, albumKey, uploader:text(raw.by),
      tags:text(tags['tt:'+id]).split(',').map(item=>text(tags['tg:'+item.split(':')[0]])).filter(Boolean),
      artists: performers(artist, title, Object.hasOwn(edit, 'a')),
      year: String(edit.y ?? raw.y ?? ''), no: integer(edit.n ?? raw.n), disc: integer(edit.dn ?? raw.dn),
      durationMs: integer(edit.d), size: integer(raw.sz) || 0, liked: liked.has(id),
      likedAt: liked.get(id) || 0, added, addedAt: Date.parse(added) || 0, version: mediaVersion
    })
  }
  for (const track of tracks) {
    const art = artwork.get(track.id) ?? albumArt.get(track.albumKey)
    if (art) artwork.set(track.id, art)
    track.hasCover = !!art
    track.coverVersion = art?.version ?? ''
  }
  tracks.sort((a, b) => compare(a.albumArtist.toLowerCase(), b.albumArtist.toLowerCase()) ||
    compare(a.album.toLowerCase(), b.album.toLowerCase()) || (a.disc ?? 1) - (b.disc ?? 1) ||
    (a.no ?? 9999) - (b.no ?? 9999) || compare(a.title.toLowerCase(), b.title.toLowerCase()) || compare(a.id, b.id))
  const byId = new Map(tracks.map(track => [track.id, track]))
  const likes = [...liked.keys()].filter(id => byId.has(id)).sort((a, b) => liked.get(b) - liked.get(a))
  // Match LibraryController.visiblePlaylists. The shared encrypted snapshot
  // can contain private lists; only include our own, public or legacy lists.
  const playlists = [...state.playlists.values()]
    .filter(p => !p.by || p.by === me || String(edits.get('pl:' + p.id)?.pub) === '1')
    .map(p => ({
      id: p.id, name: text(p.name) || 'Плейлист', createdAt: integer(p.at) || 0,
      mine: !p.by || p.by === me, owner:text(p.by),
      bannerId:text(edits.get('pl:' + p.id)?.bn), coverId:text(edits.get('pl:' + p.id)?.cv),
      description:text(edits.get('pl:' + p.id)?.description),
      trackIds: [...new Set(p.items.map(resolve).filter(id => byId.has(id)))]
    }))
  return {library: {tracks, playlists, likes, version}, byId, artwork, resolve, merges:state.merges}
}

async function revision(root, journal) {
  const descriptors = [root, ...journal].map(signature).join('|')
  return hex(new Uint8Array(await crypto.subtle.digest('SHA-256', utf8.encode(descriptors))))
}

// Stored inside the sealed projection, never in the public service-worker
// cache. Include absorbed journals in this check so we can validate a snapshot
// without downloading the base to find its list of absorbed operations.
export function projectSnapshot(base,journal,me,version,snapshot,store) {
  const index=projectLibrary(base,journal,me,version)
  remember(index,snapshot,store,me)
  return index
}
function remember(index, snapshot, store, me) {
  const embedded = []
  for (const [id, source] of index.artwork) {
    if (source.offset != null) embedded.push([id,source.id,source.offset,source.length])
  }
  index.library.checkpoint = {v:1, store:store.id, me, snapshot, embedded, merges:[...index.merges]}
}
function restore(library, snapshot, store, me) {
  const saved = library?.checkpoint
  if (saved?.v !== 1 || saved.me !== me || saved.store !== store.id ||
      saved.snapshot !== snapshot || !library.version) return
  const byId = new Map(), artwork = new Map(), merges = new Map(saved.merges)
  for (const t of library.tracks) {
    byId.set(t.id,t)
    if (t.hasCover && safeId(t.coverVersion)) artwork.set(t.id,{id:t.coverVersion,version:t.coverVersion})
  }
  for (const [id,source,offset,length] of saved.embedded) {
    if (!byId.has(id) || !safeId(source)) return
    artwork.set(id,{id:source,offset,length,version:byId.get(id).coverVersion})
  }
  function resolve(id) {
    for (let i=0; i<10 && merges.has(id); i++) id=merges.get(id)
    return id
  }
  return {library,byId,artwork,resolve,merges}
}

export async function loadLibrary(store, me, cache, options) {
  const {signal, onProgress} = options
  const progress = (phase, loaded = 0, total = 0) => onProgress?.({phase, loaded, total})
  progress('catalog')
  const named = await store.named(['library.json', 'cave-journal', 'cave-data', 'cave-covers'], signal)
  const roots = named.filter(f => !f.folder && f.name === 'library.json')
    .sort((a, b) => b.size - a.size || b.modified - a.modified)
  if (!roots.length) {
    throw new GatewayError('library_not_found',
      'Библиотека не найдена. Проверьте ключ и убедитесь, что на ПК уже создана библиотека Cavey.', 404)
  }
  const folders = named.filter(f => f.folder && f.parent === roots[0].parent).sort(byCreated)
  const journals = folders.filter(f => f.name === 'cave-journal')
  const dataFolders = folders.filter(f => f.name === 'cave-data').map(f => f.id)
  cache.hub = roots[0].parent
  cache.journalId = journals[0]?.id
  cache.coverFolder = folders.find(f => f.name === 'cave-covers')?.id
  progress('catalog', 1, 1)
  // Order matters during compaction. Read the journal first, then a consistent
  // base revision. Already absorbed records do not need to be downloaded.
  for (let attempt = 0; attempt < 3; attempt++) {
    checkAbort(signal)
    const rows = await store.list('p', journals.map(f => f.id), signal)
    const root = await store.version(roots[0], signal)
    const all = rows.filter(f => !f.folder).sort(byCreated)
    const snapshot = await revision(root, all)
    const saved = cache.index?.library ?? options.previous
    if (saved?.checkpoint?.snapshot === snapshot) {
      const restored = cache.index || restore(saved, snapshot, store, me)
      if (restored) {
        cache.dataFolders = dataFolders
        return restored
      }
    }
    const baseVersion = signature(root)
    const changed = cache.baseVersion !== baseVersion
    progress('library', 0, 1)
    const base = changed ? await store.json(root, signal) : cache.base
    if (changed && signature(await store.version(root, signal)) !== baseVersion) continue
    progress('library', 1, 1)
    const absorbed = new Set(items(base?.absorbed))
    const files = all.filter(f => !absorbed.has(f.id))
    const version = await revision(root, files)
    if (cache.index?.library.version === version) {
      cache.dataFolders = dataFolders
      remember(cache.index, snapshot, store, me)
      return cache.index
    }
    let count = 0
    const next = new Map()
    const journal = await pool(files, 5, async file => {
      const token = signature(file)
      const doc = cache.journal?.get(token) ?? await store.json(file, signal)
      if (!Array.isArray(doc?.ops)) throw new GatewayError('invalid_journal', 'Повреждена запись журнала библиотеки.', 422)
      next.set(token, doc)
      progress('journal', ++count, files.length)
      return {id: file.id, ops: doc.ops}
    }, signal).catch(error => {
      if (error.code === 'file_not_found') return null
      throw error
    })
    if (!journal) continue
    checkAbort(signal)
    const projection = root.size > 64000 && await background('catalog',
      {base,journal,me,version,snapshot,store:{id:store.id}})
    checkAbort(signal)
    const index = (projection && restore(projection,snapshot,store,me)) ||
      projectSnapshot(base,journal,me,version,snapshot,store)
    Object.assign(cache, {baseVersion, base, journal: next, dataFolders})
    store.media.clear()
    return index
  }
  throw new GatewayError('library_changed', 'Библиотека меняется на другом устройстве. Повторите обновление.', 409)
}
