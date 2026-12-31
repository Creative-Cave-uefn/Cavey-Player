import assert from 'node:assert/strict'
import { test } from 'node:test'
import { gzipSync } from 'node:zlib'
import { CaveyGateway, GatewayError } from '../src/gateway.js'
import {server,me,code,key,chunkSize,toJson,pair,digest,seal,metadata,fixture,catalog,dummy,png} from '../e2e/fixture.mjs'

test('Argon2id matches the native v1 protocol and only sends a proof', async () => {
  const {client, posts, sessions} = fixture()
  const user = await client.login({username:' FIXTURE ', password:'offline!fixture.123', key:key.toUpperCase()})
  assert.equal(user.identity, me)
  // Generated from this synthetic login with Node crypto.argon2Sync.
  assert.deepEqual(posts, [{a:'login', username:'fixture', proof:'2d0bb018e1c265f5daa5af76eba26d673be940d4e8a8c2a8d8973d2b92a31ec0'}])
  assert.deepEqual(sessions[0], {server, key, refreshToken:'refresh1', user})
  await client.logout()
  assert.equal(client.user, null)
  assert.equal(sessions.at(-1), null)
  assert.deepEqual(posts.at(-1), {a:'logout', refreshToken:'refresh1'})
})

test('Accept a native pairing only for the pinned deployment, restore with one refresh and rotate the saved session', async () => {
  const {client, posts, sessions} = fixture()
  assert.throws(() => new CaveyGateway({server:'https://script.google.com.evil.invalid/macros/s/x/exec'}), GatewayError)
  await assert.rejects(client.pair(pair('https://invalid.invalid/')), {code:'invalid_pairing'})
  await assert.rejects(client.pair(pair(server.replace('fixture-', 'other-'))), {code:'server_mismatch'})
  await assert.rejects(client.restore({server:'https://invalid.invalid/', refreshToken:'bad', key}), {code:'invalid_server'})
  await assert.rejects(client.login({username:'x',password:'x',key:'x'}), {code:'invalid_key'})
  assert.equal(posts.length,0)
  await client.pair(pair())
  assert.deepEqual(posts, [{a:'pair', code}])
  await client.restore(sessions[0])
  assert.deepEqual(posts[1], {a:'refresh', refreshToken:'refresh1'})
  await Promise.all([client.refresh(),client.refresh(),client.refresh()])
  assert.equal(posts.length, 3)
  assert.equal(sessions.at(-1).refreshToken,'refresh3')
})

test('Catalogue uses encrypted name tags, picks the largest base and replays journal edits once in creation order', async () => {
  const f = fixture()
  catalog(f)
  await f.client.pair(pair())
  const first = await f.client.library()
  assert.equal(first.tracks.length,3)
  assert.deepEqual(first.likes,['a2','a1'])
  assert.deepEqual(first.playlists[0].trackIds,['extra','a1','a2'])
  const track = first.tracks.find(t => t.id === 'a1')
  assert.equal(track.title,'Линии дождя')
  assert.equal(track.disc,2)
  assert.equal(track.durationMs,198000)
  assert.deepEqual(first.tracks.find(t => t.id === 'a2').artists, ['Tyler, The Creator', 'Призма'])
  assert.deepEqual(f.media.map(r=>r.id).sort(),['base','first','second'])
  assert.equal(f.queries.some(q=>q.includes('library.json')),false)
  assert.equal((await f.client.library({force:true})).version,first.version)
  assert.equal(f.media.length,3)
  f.put('third', 'j-3.json', {ops:[{op:'like', id:'a2', on:false, email:me}]},'journal')
  const after = await f.client.library({force:true})
  assert.notEqual(after.version,first.version)
  assert.deepEqual(after.likes,['a1'])
  assert.equal(f.media.length,4)
  f.incomplete = true
  await assert.rejects(f.client.library({force:true}),{code:'incomplete_catalog'})
})

test('Sealed projection survives restart with embedded art, aliases and versioned history',async()=>{
  const f=fixture()
  catalog(f)
  f.put('old','user-'+me+'.json',{email:me,plays:{'2026-01-02':{copy:2}}},'stats')
  await f.client.pair(pair())
  const saved=JSON.parse(JSON.stringify(await f.client.library()))
  const rows=await f.client.history()
  const previous={member:me,version:f.client.historyVersion,rows}
  const fresh=new CaveyGateway({server,fetch:f.fetch})
  await fresh.restore(f.sessions[0])
  f.media.length=0
  assert.equal(await fresh.library({previous:saved}),saved)
  assert.equal(await fresh.history({previous}),rows)
  assert.equal(f.media.length,0)
  const image=await fresh.cover('a1')
  assert.deepEqual(Buffer.from(await image.arrayBuffer()),png)
  f.put('old','user-'+me+'.json',{email:me,plays:{'2026-01-02':{copy:3}}},'stats')
  assert.equal((await fresh.history({previous}))[0].plays,3)
  f.put('edit','j-3.json',{ops:[{op:'hideTrack',id:'a2',on:true}]},'journal')
  const update=await fresh.library({force:true,previous:saved})
  assert.ok(!update.tracks.some(t=>t.id==='a2'))
  assert.notEqual(update.version,saved.version)
  await assert.rejects(fresh.audio('a2'),{code:'unknown_track'})
})

test('A checkpoint cannot be reused for a different account, store, schema or changed root',async()=>{
  const f=fixture()
  catalog(f)
  await f.client.pair(pair())
  const saved=await f.client.library()
  for (const change of [{me:'other'},{store:'elsewhere'},{v:0},{}]) {
    const fresh=new CaveyGateway({server,fetch:f.fetch})
    await fresh.restore(f.sessions[0])
    const previous=structuredClone(saved)
    if (!Object.keys(change).length) f.put('base','library.json',{tracks:{new:{t:'New track',a:'Fixture'}}})
    Object.assign(previous.checkpoint,change)
    f.media.length=0
    const next=await fresh.library({previous})
    assert.notEqual(next,previous)
    assert.ok(f.media.some(e=>e.id==='base'))
  }
})

test('Authenticated multi-record reads and only needed records for embedded or custom artwork', async () => {
  const f = fixture()
  catalog(f)
  await f.client.pair(pair())
  const lib = await f.client.library()
  f.expired = 'Bearer reader1'
  const progress = []
  const audio = await f.client.audio(lib.tracks.find(t => t.id === 'a1'),{onProgress: e=>progress.push(e.loaded)})
  assert.equal(audio.type,'audio/mpeg')
  assert.deepEqual(Buffer.from(await audio.arrayBuffer()),dummy)
  assert.equal(f.posts.length,2)
  assert.deepEqual(progress,[chunkSize,2*chunkSize,dummy.length])
  const covers = await Promise.all(['a1','a2','extra'].map(id=>f.client.cover(id)))
  for(const image of covers) {
    assert.equal(image.type,'image/png')
    assert.deepEqual(Buffer.from(await image.arrayBuffer()),png)
  }
  assert.deepEqual(f.media.filter(r=>r.id==='a1'&&r.range).map(r=>r.range),['bytes=0-262195'])
  assert.deepEqual(f.media.filter(r=>r.id==='a2').map(r=>r.range),['bytes=0-35',`bytes=262196-${f.files.get('g_a2').bytes.length-1}`])
  await assert.rejects(f.client.audio('hidden'), {code:'unknown_track'})
  await assert.rejects(f.client.audio('custom'), {code:'unknown_track'})
  f.files.get('g_a1').bytes[2*chunkSize] ^= 1
  await assert.rejects(f.client.audio('a1'), {code:'corrupt_file'})
  const ctrl = new AbortController()
  ctrl.abort()
  await assert.rejects(f.client.audio('a2',{signal:ctrl.signal}),{name:'AbortError'})
})

test('An invalid library key cannot read a snapshot, an invalid refresh clears the session', async () => {
  const f = fixture()
  catalog(f)
  await f.client.pair(pair(server,'1'.repeat(64)))
  await assert.rejects(f.client.library(), {code:'library_not_found'})
  assert.equal(f.media.length,0)
  f.refused='invalid_session'
  await assert.rejects(f.client.refresh(),{code:'invalid_session',status:401})
  assert.equal(f.client.user,null)
  assert.equal(f.sessions.at(-1),null)
})

test('Member-only daily history merges device counters, old snapshots and overlapping imports', async () => {
  const f = fixture()
  catalog(f)
  const day = '2026-10-19'
  const writer='a'.repeat(24), device='b'.repeat(24)
  const exact='0'.repeat(24), nearby='1'.repeat(24), other='2'.repeat(24)
  let serial = 0
  function history(k,data,member=me) {
    const id = 'log'+(++serial)
    const prefix = 'listens-v3-' + Buffer.from(member).toString('base64url')
    f.put(id,`${prefix}.${k}.json`,{v:3,member,key:k,data,hash:digest(data)},'stats')
    return id
  }
  const counts = {p:{[day]:{a1:1}}, t:{[day]:{a1:130000}}}
  const archived = {base:{},floor:counts,devices:{legacy:counts}}
  history(`l.${digest(archived)}.2026-10`,archived)
  const native = {p:{[day]:{a1:2}},t:{[day]:{a1:215000}},keys:[exact,other],
    near:{[other]:nearby+'f'.repeat(120)}}
  history(`c.${writer}.2026-10`,native)
  history(`c.${writer}.2026-10`,native)
  history(`c.${device}.2026-10`,counts)
  const foreign=history(`c.${device}.2026-10`,counts,'other@example.invalid')
  const source=['id',42,[['Призма','Линии дождя','Свет',{[day]:[3,0,0,{[exact]:-1,[nearby]:-1,['3'.repeat(24)]:-1}]}]]]
  history(`i.${writer}.2026-10`,{lf:source})
  f.put('legacy','user-'+me+'.json',{email:me,plays:counts.p,lt:counts.t,dv:{legacy:counts},
    lf:'gz:'+gzipSync(toJson(source)).toString('base64')},'stats')
  await f.client.pair(pair())
  await f.client.library()
  const result = await f.client.history()
  assert.deepEqual(result,[{trackId:'a1',day,at:new Date(day+'T00:00:00').getTime(),
    plays:5,ms:130000+215000+130000+198000,estimatedMs:198000}])
  assert.equal(f.media.some(file=>file.id===foreign),false)
  const before = f.media.length
  assert.deepEqual(await f.client.history(),result)
  assert.equal(f.media.length,before)
})

// Keep the same immutable interoperability examples as test/vps_drive_test.dart
// and test/vps_e2ee_test.dart, independent of the test container writer above.
test('Web Crypto reads the existing Go, Python and Dart interoperability fixtures', async () => {
  const {makeVault} = await import('../src/gateway-crypto.js')
  const go = await makeVault('07'.repeat(32))
  assert.equal(await go.nameTag('library.json'), '6e113fec639897c1f5b5462b5a7c5122')
  const meta = 'AZv5vGBAFOqTLthKVxZj3AKMPchUFl9R/3fnyWYocQ5nfWP4Doff8qY0WR5HuB1Uvzb2/w=='
  assert.equal((await go.metadata({id:'abcdefgh1', meta})).name,'library.json')
  await assert.rejects(go.metadata({id:'unrelated', meta}), {code:'invalid_metadata'})
  const read = async (vault, id, buf) => {
    const blob = await vault.read({id, size:buf.length}, (_, consume) => consume(new Response(buf)))
    return blob.text()
  }
  const bytes = Buffer.from('Q0FWRVkwMiEABAAAAAAAAAAAABKwbX0pu75OS+0r3JVKLukAFx7Oaflf2k1CU3ivrWLaOlYh5XRvSW7xn7LpmH/ONS+SRQ==','base64')
  assert.equal(await read(go,'abcdefgh1',bytes),'hello from go seal')
  const second = await makeVault('000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f')
  const vector = Buffer.from('434156455930322100040000000000000000000f000102030405060708090a0b0c0d0e0fdeab09f7c392b66f39edcc63d7831b060bef850b4d176472af3cbaed4b0fa8','hex')
  assert.equal(await read(second,'fixture',vector),'Cavey lossless!')
  await assert.rejects(read(second,'other',vector),{code:'corrupt_file'})
  await assert.rejects(read(second,'fixture',vector.subarray(0,-1)),{code:'corrupt_file'})
})

test('Local logout wins over a delayed refresh. An offline POST is never repeated', async () => {
  const f = fixture()
  await f.client.pair(pair())
  const refreshing = f.client.refresh()
  await f.client.logout()
  await assert.rejects(refreshing,{name:'AbortError'})
  assert.equal(f.sessions.at(-1),null)
  assert.equal(f.client.user,null)
  let calls = 0
  const offline = new CaveyGateway({server,fetch:async () => {
    calls++
    throw new TypeError('offline')
  }})
  await assert.rejects(offline.pair(pair()),{code:'network'})
  assert.equal(calls,1)
})

test('A malformed counter or mismatched member is never included in the chart', async () => {
  const f = fixture()
  catalog(f)
  const k = 'c.'+'d'.repeat(24)+'.2026-10'
  const own = 'listens-v3-' + Buffer.from(me).toString('base64url') + '.' + k + '.json'
  const counts = {p:{'2026-10-19':{a1:8}}}
  f.put('bad',own,{member:'other',key:k,v:3,hash:digest(counts),data:counts},'stats')
  await f.client.pair(pair())
  await f.client.library()
  await assert.rejects(f.client.history(),{code:'invalid_history'})
  f.put('bad',own,{member:me,key:k,v:3,hash:'invalid',data:counts},'stats')
  await assert.rejects(f.client.history(),{code:'invalid_history'})
})

test('The projection includes own, public and older ownerless playlists, never another private playlist', async () => {
  const f = fixture()
  catalog(f)
  const list = (id, by) => ({op:'createPlaylist', playlist:{id, name:id, by, items:['a1']}})
  f.put('more','j-4.json',{ops:[
    list('mine',me), list('private','other@example.invalid'), list('shared','other@example.invalid'),
    {op:'setMeta',meta:{'pl:shared':{pub:'1'}}}
  ]},'journal')
  await f.client.pair(pair())
  assert.deepEqual((await f.client.library()).playlists.map(p=>p.id),['mix','mine','shared'])
  f.put('update','j-5.json',{ops:[{op:'setMeta',meta:{'pl:shared':{pub:''}}}]},'journal')
  assert.deepEqual((await f.client.library({force:true})).playlists.map(p=>p.id),['mix','mine'])
})

test('Starting sync, a cover and playback together reads one snapshot without sharing consumer cancellation', async () => {
  const f = fixture()
  catalog(f)
  await f.client.pair(pair())
  const ctrl = new AbortController()
  const cover = f.client.cover('a1', {signal:ctrl.signal})
  const sync = f.client.library({force:true})
  const playback = f.client.audio('a2')
  ctrl.abort()
  await assert.rejects(cover, {name:'AbortError'})
  assert.equal((await sync).tracks.length,3)
  assert.equal((await playback).size,dummy.length)
  assert.equal(f.media.filter(req => req.id === 'base').length,1)
  assert.equal(f.media.filter(req => req.id === 'first').length,1)
  assert.equal(f.media.some(req => req.id === 'a1'),false)
})

test('Banner and likes append to the encrypted journal and preserve the square and unrelated lists', async () => {
  const f = fixture()
  f.put('base','library.json',{v:1,tracks:{track:{t:'Track',a:'Name'}},playlists:[
    {id:'p',name:'Mix',by:me,items:['track']},{id:'shared',name:'Public',by:'other',items:['track']}
  ],edits:{'pl:p':{cv:'square'},'pl:shared':{pub:'1'}}})
  f.put('square','square.png',png)
  await f.client.pair(pair())
  const lib=await f.client.library()
  const asset = new Blob([png,Buffer.alloc(300000,3)],{type:'image/png'})
  assert.equal(lib.playlists[0].coverId,'square')
  await assert.rejects(f.client.setBanner('shared',asset),{code:'owner'})
  assert.equal(f.posts.length,1)
  const id = await f.client.setBanner('p',asset)
  await f.client.like('track',true)
  const next=await f.client.library({force:true})
  assert.equal(next.playlists[0].bannerId,id)
  assert.deepEqual(next.likes,['track'])
  assert.deepEqual(await (await f.client.playlistArt('p',true)).arrayBuffer(),await asset.arrayBuffer())
  assert.equal((await f.client.playlistArt('p',false)).size,png.length)
  await f.client.setBanner('p',null)
  const cleared=await f.client.library({force:true})
  assert.equal(cleared.playlists[0].bannerId,'')
  assert.equal(cleared.playlists[0].coverId,'square')
  assert.equal((await f.client.playlistArt('shared',true)),null)
})
