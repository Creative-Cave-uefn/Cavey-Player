// No sockets, disk credentials, real accounts, audio or artwork. The fixture
// implements only the public Apps Script response and Drive read operations.
// Produce test containers independently with Node's native crypto provider.
import assert from 'node:assert/strict'
import { createCipheriv, createHash, createHmac, hkdfSync, randomBytes } from 'node:crypto'
import { CaveyGateway } from '../src/gateway.js'

const server = 'https://script.google.com/macros/s/fixture-deployment/exec'
const me = 'fixture@example.invalid'
const code = 'a'.repeat(64)
const root = randomBytes(32)
const key = root.toString('hex')
const store = 'test_store'
const chunkSize = 262144
const toJson = data => Buffer.from(JSON.stringify(data))
const pair = (s = server, k = key) => 'caveypair:' + toJson({s, c: code, k}).toString('base64url')
const digest = data => createHash('sha256').update(toJson(data)).digest('hex').slice(0, 24)
const derive = (info, salt = Buffer.alloc(32)) => hkdfSync('sha256', root, salt, info, 32)
const tag = name => createHmac('sha256', derive('cavey/v2/name-tag')).update(name).digest('hex').slice(0, 32)
const response = (o, status = 200) => new Response(toJson(o), {status, headers: {'Content-Type': 'application/json'}})

function seal(key, iv, aad, input) {
  const cipher = createCipheriv('aes-256-gcm', key, iv)
  cipher.setAAD(aad)
  return Buffer.concat([cipher.update(input), cipher.final(), cipher.getAuthTag()])
}

function metadata(id, name) {
  const iv = randomBytes(12)
  const data = seal(derive('cavey/v2/meta'), iv, Buffer.from('cavey/meta/v1/' + id), toJson({name}))
  return Buffer.concat([Buffer.from([1]), iv, data]).toString('base64')
}

function object(id, data) {
  const source = Buffer.isBuffer(data) ? data : toJson(data)
  const header = Buffer.concat([Buffer.from('CAVEY02!'), Buffer.alloc(12), randomBytes(16)])
  header.writeUInt32BE(chunkSize, 8)
  header.writeBigUInt64BE(BigInt(source.length), 12)
  const key = derive('cavey/v2/object/' + id, header.subarray(20))
  const chunks = [header]
  for (let offset = 0; offset < source.length; offset += chunkSize) {
    const iv = Buffer.alloc(12)
    iv.writeUInt32BE(offset / chunkSize, 8)
    const aad = Buffer.concat([header, Buffer.from(id), iv.subarray(8)])
    chunks.push(seal(key, iv, aad, source.subarray(offset, offset + chunkSize)))
  }
  return Buffer.concat(chunks)
}

function fixture() {
  const files = new Map(), posts = [], media = [], queries = [], sessions = []
  const api = {files, posts, media, queries, sessions}
  let clock = Date.UTC(2026, 9, 1)
  function put(id, name, data, parent = 'hub', options = {}) {
    const bytes = data == null ? Buffer.alloc(0) : object(id, data)
    const t = new Date(++clock).toISOString()
    const file = {
      id: 'g_' + id, description: metadata(id, name), size: String(bytes.length),
      createdTime: t, modifiedTime: t,
      properties: {c: id, g: tag(name), p: parent, f: data == null ? '1' : '', s: ''},
      ...options
    }
    files.set(file.id, {file, bytes})
    return file
  }
  async function fetch(url, opts) {
    const uri = new URL(url)
    assert.equal(opts.credentials, 'omit')
    assert.equal(opts.cache, 'no-store')
    assert.equal(opts.referrerPolicy, 'no-referrer')
    if (url === server) {
      assert.equal(opts.method, 'POST')
      assert.match(opts.headers['Content-Type'], /^text\/plain/)
      assert.equal(opts.body.includes(key), false)
      const row = JSON.parse(opts.body)
      posts.push(row)
      assert.ok(['login', 'pair', 'refresh', 'logout', 'create'].includes(row.a))
      const n = posts.length
      if (row.a === 'create') {
        assert.match(row.t,/^access[0-9]+$/)
        const file = put(row.id,'sealed',null,row.parent)
        const record = files.get(file.id)
        record.bytes = Buffer.from(row.content || '','base64')
        file.size = String(record.bytes.length)
        file.description = row.meta
        file.properties.g = row.nameTag
        file.properties.f = row.folder ? '1' : ''
        return response({ok:true,file})
      }
      if (row.a === 'logout') return response({ok: true})
      if (api.refused) return response({ok: false, status: 401, error: api.refused})
      if (row.a === 'refresh') await new Promise(resolve => setTimeout(resolve, 5))
      return response({ok: true, expiresIn: 900, accessToken: 'access' + n, refreshToken: 'refresh' + n,
        people:{fixture_id:{name:'Тест',email:me}}, user: {id: 'fixture_id', username: 'fixture', email: me, name: 'Фикстура', role: 'member'},
        drive: {token: 'reader' + n, expiresIn: 3000, store}})
    }
    assert.equal(uri.origin, 'https://www.googleapis.com')
    assert.equal(opts.method, 'GET')
    assert.match(opts.headers.Authorization, /^Bearer reader\d+$/)
    assert.equal(uri.searchParams.has('access_token'), false)
    if (api.expired === opts.headers.Authorization) return response({}, 401)
    const params = uri.searchParams
    if (uri.pathname === '/drive/v3/files') {
      const q = params.get('q')
      queries.push(q)
      assert.ok(q.startsWith(`'${store}' in parents and trashed = false and (`))
      const filters = [...q.matchAll(/properties has \{ key='([pcg])' and value='([\w-]+)' \}/g)]
      assert.ok(filters.length)
      const matched = [...files.values()].map(item => item.file)
        .filter(f => filters.some(([, field, value]) => f.properties[field] === value))
      const start = Number(params.get('pageToken') || 0)
      const next = start + 2
      return response({files: matched.slice(start, next), nextPageToken: next < matched.length ? String(next) : undefined,
        incompleteSearch: !!api.incomplete})
    }
    const gid = uri.pathname.split('/').pop()
    const data = files.get(gid)
    if (!data) return response({}, 404)
    if (params.get('alt') !== 'media') return response(data.file)
    const range = opts.headers.Range
    media.push({id: data.file.properties.c, range})
    if (range) {
      const [, left, right] = /^bytes=(\d+)-(\d+)$/.exec(range)
      return new Response(data.bytes.subarray(Number(left), Number(right) + 1), {status: 206,
        headers: {'Content-Range': `bytes ${left}-${right}/${data.bytes.length}`}})
    }
    const bytes = data.bytes
    return new Response(new ReadableStream({
      start(controller) {
        for (let i = 0; i < bytes.length; i += 9973) controller.enqueue(new Uint8Array(bytes.subarray(i, i + 9973)))
        controller.close()
      }
    }))
  }
  const client = new CaveyGateway({server, fetch, onSession: value => sessions.push(value)})
  return Object.assign(api, {put, client, fetch})
}

const song = {t: 'Исходное название', a: 'Призма', al: 'Свет', n: 1, sz: 601000, m: 'm1'}
const png = Buffer.from([137,80,78,71,13,10,26,10,1,2,3,4])
const dummy = Buffer.alloc(chunkSize * 2 + 117, 42)
dummy.write('ID3')
png.copy(dummy, 80)
png.copy(dummy, chunkSize * 2 - 7)

function catalog(f) {
  const {put} = f
  put('base', 'library.json', {
    v: 1,
    tracks: {a1: {...song, p: [80, png.length, 'image/png']}, a2: {...song, n: 2, t: 'Два', p: [chunkSize * 2 - 7, png.length, 'image/png']},
      copy: song, hidden: song, deleted: song, extra: {...song, t: 'Три', al: 'Зима', c: 'original'}},
    hidden: ['hidden'], likes: {copy: [me], a2: ['other']},
    absorbed: ['prior'], playlists: [{id: 'mix', name: 'Избранное', items: ['copy','a2']}],
    edits: {a1: {d: '198000'}, extra: {cv: 'custom'}}
  })
  put('empty', 'library.json', {v: 1, tracks: {}}, 'old')
  put('journal', 'cave-journal')
  put('stats', 'cave-data')
  put('prior', 'j-0.json', {ops:[{op: 'removeTracks', ids: ['a1']}]}, 'journal')
  put('first', 'j-1.json', {ops:[
    {op:'editTrack', id:'a1', fields:{t:'Линии дождя', dn:'2'}},
    {op:'mergeTracks', drop:['copy'], keep:'a1'},
    {op:'deleteTracks', ids:{deleted:me}},
    {op:'addToPlaylist', id:'mix', items:['extra','a1']},
    {op:'like', id:'a2', on:true, email:me, ts:1000, oid:'liked'}
  ]}, 'journal')
  put('second', 'j-2.json', {ops:[
    {op:'setMeta', meta:{a2:{a:'Tyler, The Creator, Призма'}}},
    {op:'upsertTracks', tracks:{deleted: song}},
    {op:'movePlaylistItem', id:'mix', track:'extra', after:null},
    {op:'like', id:'a2', on:false, email:me, oid:'liked'}
  ]}, 'journal')
  put('a1', 'dummy.mp3', dummy)
  put('a2', 'dummy.mp3', dummy)
  put('custom', 'fixture.png', png)
}

export {server,me,code,key,chunkSize,toJson,pair,digest,seal,metadata,fixture,catalog,dummy,png}
