import test from 'node:test'
import assert from 'node:assert/strict'
import {Player} from '../src/player.js'
import {mediaResponse} from '../src/ranges.js'
import {setImmediate as tick} from 'node:timers/promises'

const tracks = ['one','two','three'].map(id=>({id,title:id,artist:'Cavey',durationMs:12000}))
class Media extends EventTarget {
  paused=true
  currentTime=0
  readyState=1
  duration=12
  ended=false
  starts=[]
  pauses=0
  empties=0
  // A new HTMLMediaElement resource resets the old playback position even
  // when src is replaced directly, with no removeAttribute()/load() pair.
  set src(value) {this.resource=value;this.currentTime=0;this.ended=false;this.paused=true}
  get src(){return this.resource}
  removeAttribute() {this.empties++;this.src=''}
  hasAttribute(){return !!this.src}
  load(){}
  play() {
    this.paused=this.ended=false
    this.starts.push(this.src)
    this.dispatchEvent(new Event('play'))
    this.dispatchEvent(new Event('playing'))
    return Promise.resolve()
  }
  pause() {this.pauses++;if(!this.paused){this.paused=true;this.dispatchEvent(new Event('pause'))}}
  finish() {
    this.currentTime=12
    this.ended=true
    this.pause()
    this.dispatchEvent(new Event('ended'))
  }
}
function setup({platform,...options}={}) {
  const page = new EventTarget()
  const audio=new Media()
  const actions={},revoked=[],saved=[],errors=[]
  const env = {...platform,audioSession:{},mediaSession:{setActionHandler:(a,fn)=>actions[a]=fn}}
  const player=new Player({audio,page,env,makeMetadata:data=>data,
    getBlob:async t=>({id:t.id,size:120}),onChange:()=>{},onError:e=>errors.push(e),onSave:s=>saved.push(s),
    urls:{createObjectURL:t=>'blob:'+t.id,revokeObjectURL:url=>revoked.push(url)},...options})
  return {player,page,audio,actions,env,revoked,saved,errors}
}
test('A hidden page advances a staged track synchronously on the same element, then releases the old source',async()=>{
  const {player,page,audio,env,revoked,errors}=setup()
  player.setQueue(tracks)
  await tick()
  assert.equal(env.audioSession.type,'playback')
  assert.deepEqual(audio.starts,['blob:one'])
  assert.equal(player.staged.track.id,'two')
  page.hidden=true
  page.dispatchEvent(new Event('visibilitychange'))
  assert.ok(!audio.paused)
  audio.finish()
  assert.equal(audio.src,'blob:two')
  assert.deepEqual(audio.starts,['blob:one','blob:two'])
  assert.equal(env.mediaSession.metadata.title,'two')
  assert.equal(audio.empties,0)
  assert.equal(audio.pauses,1) // the simulated natural end only
  assert.deepEqual(revoked,['blob:one'])
  await tick()
  audio.finish()
  audio.finish()
  assert.equal(player.index,2)
  assert.equal(player.want,false)
  assert.equal(audio.starts.length,3)
  assert.deepEqual(errors,[])
})
test('A hidden switch uses the prefetched cover immediately and ignores late covers of previous tracks',async()=>{
  const pictures={}, loaded=[]
  const {player,page,audio,actions,env}=setup({
    getArtwork:t=>new Promise(r=>{pictures[t.id]=r}),
    getBlob:async t=>{loaded.push(t.id);return {id:t.id,size:120}}
  })
  player.setQueue(tracks.map(t=>({...t,hasCover:true})))
  await tick()
  pictures.two({src:'blob:art-two',type:'image/png'})
  await tick()
  assert.equal(env.mediaSession.metadata.title,'one')
  page.hidden=true
  actions.nexttrack()
  assert.deepEqual(loaded,['one','two'])
  assert.equal(audio.src,'blob:two')
  assert.equal(audio.pauses,0)
  assert.equal(audio.empties,0)
  assert.equal(env.mediaSession.playbackState,'playing')
  assert.deepEqual(env.mediaSession.metadata.artwork,[{src:'blob:art-two',type:'image/png'}])
  pictures.one({src:'blob:stale'})
  await tick()
  assert.equal(env.mediaSession.metadata.artwork[0].src,'blob:art-two')
  actions.nexttrack()
  assert.equal(env.mediaSession.metadata.title,'three')
  pictures.three({src:'blob:art-three'})
  await tick()
  assert.equal(env.mediaSession.metadata.artwork[0].src,'blob:art-three')
  player.clear()
})
test('Media Session accepts a preview immediately, upgrades it once and ignores stale artwork',async()=>{
  const jobs={}
  const {player,env,actions}=setup({
    getArtwork:(track,preview)=>new Promise(resolve=>{jobs[track.id]={preview,resolve}})
  })
  player.setQueue(tracks.map(track=>({...track,hasCover:true})))
  await tick()
  const src=()=>env.mediaSession.metadata.artwork[0].src
  jobs.one.preview({src:'blob:thumb-one'})
  assert.equal(src(),'blob:thumb-one')
  jobs.two.preview({src:'blob:thumb-two'})
  assert.equal(src(),'blob:thumb-one')
  actions.nexttrack()
  assert.equal(src(),'blob:thumb-two')
  jobs.one.preview({src:'blob:late-one'})
  jobs.one.resolve({src:'blob:full-one'})
  await tick()
  assert.equal(src(),'blob:thumb-two')
  jobs.two.resolve({src:'blob:full-two'})
  await tick()
  jobs.two.preview({src:'blob:late-two'})
  assert.equal(src(),'blob:full-two')
  player.clear()
})
test('A pending download keeps its request when advanced, and a failed cover is retried in the background',async t=>{
  t.mock.timers.enable({apis:['setTimeout']})
  const reads=[]
  let downloaded,attempts=0,route=0
  const {player,page,audio,env}=setup({
    bridge:{register(){return {url:'_audio/'+(++route),remove(){}}}},
    getBlob:track=>{
      reads.push(track.id)
      return track.id==='two' ? new Promise(r=>{downloaded=r}) : {id:track.id,size:50}
    },
    getArtwork:async track=>{
      if(track.id==='two' && !attempts++) throw new Error('Temporary outage')
      return {src:'blob:art-'+track.id}
    }
  })
  player.setQueue(tracks.slice(0,2).map(t=>({...t,hasCover:true})))
  await tick()
  page.hidden=true
  audio.finish()
  assert.equal(audio.src,'_audio/2')
  assert.equal(player.loading,true)
  await tick()
  assert.equal(env.mediaSession.metadata.artwork[0].src,'blob:art-two')
  t.mock.timers.tick(5000)
  assert.equal(audio.starts.length,2)
  downloaded({id:'two',size:50})
  await tick()
  assert.equal(player.loading,false)
  t.mock.timers.tick(1700) // Simulate the worker being suspended after download.
  assert.deepEqual(audio.starts,['_audio/1','_audio/2','blob:two'])
  assert.deepEqual(reads,['one','two'])
  player.clear()
})
test('An iOS handoff tolerates a missing ended event, duplicate end events and manual seeks',async t=>{
  t.mock.timers.enable({apis:['setTimeout']})
  const {player,page,audio,actions}=setup()
  player.ios=true
  player.setQueue(tracks)
  await tick()
  page.hidden=true
  audio.currentTime=11
  page.dispatchEvent(new Event('visibilitychange'))
  actions.seekto({seekTime:1})
  t.mock.timers.tick(1000)
  assert.equal(player.index,0)
  audio.currentTime=11.2
  audio.dispatchEvent(new Event('timeupdate'))
  t.mock.timers.tick(810) // timer ran, but audio stalled
  assert.equal(player.index,0)
  audio.currentTime=11.98
  audio.dispatchEvent(new Event('timeupdate'))
  t.mock.timers.tick(25)
  assert.equal(audio.src,'blob:two')
  audio.dispatchEvent(new Event('ended'))
  await tick()
  assert.equal(player.index,1)
  assert.equal(audio.pauses,0)
  player.clear()
})
test('No early switch while visible, paused, repeating or waiting for the next download',async t=>{
  t.mock.timers.enable({apis:['setTimeout']})
  let resolve
  const {player,page,audio,actions}=setup({getBlob:t=>t.id==='two' ?
    new Promise(r=>{resolve=r}) : {id:t.id,size:50}})
  player.ios=true
  player.setQueue(tracks)
  await tick()
  const tail=()=>{audio.currentTime=11.99;audio.dispatchEvent(new Event('timeupdate'));t.mock.timers.tick(50)}
  page.hidden=true
  tail()
  page.hidden=false
  resolve({id:'two',size:50})
  await tick()
  tail()
  assert.equal(player.index,0)
  player.toggleRepeat()
  player.toggleRepeat()
  page.hidden=true
  tail()
  assert.equal(player.index,0)
  player.toggleRepeat()
  await tick()
  resolve({id:'two',size:50})
  await tick()
  actions.pause()
  t.mock.timers.tick(3000)
  assert.equal(player.index,0)
  assert.ok(audio.paused)
  player.clear()
})
test('Background stall retries exactly once from memory, without requesting extra Drive files',async t=>{
  t.mock.timers.enable({apis:['setTimeout']})
  const fetched=[]
  const {player,page,audio,actions}=setup({getBlob:async t=>{fetched.push(t.id);return {size:1,id:t.id}}})
  player.setQueue(tracks)
  await tick()
  page.hidden=true
  actions.nexttrack()
  await tick()
  t.mock.timers.tick(1601)
  t.mock.timers.tick(6000)
  assert.deepEqual(audio.starts,['blob:one','blob:two','blob:two'])
  assert.deepEqual(fetched,['one','two','three'])
  actions.nexttrack()
  actions.pause()
  t.mock.timers.tick(3000)
  assert.equal(audio.starts.length,4)
  assert.ok(audio.paused)
  player.clear()
})
test('The watchdog leaves an advancing track alone while the phone remains locked',async t=>{
  t.mock.timers.enable({apis:['setTimeout']})
  const {player,page,audio}=setup()
  player.setQueue(tracks)
  await tick()
  page.hidden=true
  audio.finish()
  audio.currentTime=1.5
  t.mock.timers.tick(1610)
  assert.deepEqual(audio.starts,['blob:one','blob:two'])
  assert.equal(audio.currentTime,1.5)
  player.clear()
})
test('iPhone and iPad request track arrows, retain scrubbing and skip back even mid-song',async()=>{
  for(const platform of [{userAgent:'Mozilla/5.0 (iPhone)'},{platform:'MacIntel',maxTouchPoints:5},{standalone:true}]){
    const {player,audio,actions,env,page}=setup({platform})
    // Simulate a system that drops every handler registered before playback.
    const bind=env.mediaSession.setActionHandler
    env.mediaSession.setActionHandler=(name,fn)=>{if(!audio.paused)bind(name,fn)}
    player.setQueue(tracks)
    await tick()
    assert.equal(actions.seekforward,null)
    assert.equal(actions.seekbackward,null)
    delete actions.previoustrack
    actions.nexttrack()
    assert.equal(player.index,1)
    assert.equal(typeof actions.previoustrack,'function')
    delete actions.previoustrack
    page.hidden=true
    page.dispatchEvent(new Event('visibilitychange'))
    actions.seekto({seekTime:9})
    assert.equal(audio.currentTime,9)
    actions.previoustrack()
    assert.equal(player.index,0)
    player.toggleRepeat()
    actions.previoustrack()
    assert.equal(player.index,2)
    player.clear()
  }
})
test('Media Session, user pause, seeking and foreground recovery',async()=>{
  const {player,page,audio,actions,env,saved}=setup()
  player.setQueue(tracks)
  await tick()
  actions.seekto({seekTime:10})
  actions.seekforward({seekOffset:10})
  assert.equal(audio.currentTime,12)
  actions.seekbackward({seekOffset:5})
  actions.pause()
  page.dispatchEvent(new Event('visibilitychange'))
  assert.equal(audio.paused,true)
  assert.equal(saved.at(-1).offset,7)
  assert.equal(env.mediaSession.playbackState,'paused')
  actions.play()
  audio.ended=true
  audio.paused=true
  page.dispatchEvent(new Event('visibilitychange'))
  assert.equal(audio.src,'blob:two')
  actions.previoustrack()
  await tick()
  assert.equal(audio.src,'blob:one')
  actions.nexttrack()
  assert.equal(audio.src,'blob:two')
  player.clear()
  assert.equal(env.mediaSession.metadata,null)
  assert.equal(player.track,undefined)
})
test('iOS remote skips use primed range URLs on the action stack and reuse the previous file',async t=>{
  t.mock.timers.enable({apis:['setTimeout']})
  const reads=[],primed=[],removed=[]
  let serial=0
  const {player,audio,actions,page}=setup({platform:{standalone:true},
    getBlob:track=>{reads.push(track.id);return {id:track.id,size:300}},
    bridge:{register(){const url='range/'+(++serial);return {url,
      prime:b=>primed.push([url,b.id]),remove:()=>removed.push(url)}}}})
  player.setQueue(tracks)
  await tick()
  assert.deepEqual(primed,[['range/2','two']])
  page.hidden=true
  actions.nexttrack()
  assert.equal(audio.src,'range/2')
  assert.equal(audio.paused,false)
  actions.previoustrack()
  assert.equal(audio.src,'range/3')
  assert.deepEqual(primed.at(-1),['range/3','one'])
  assert.equal(audio.pauses,0)
  assert.equal(audio.empties,0)
  await tick()
  assert.deepEqual(reads.filter(id=>id!=='three'),['one','two'])
  actions.nexttrack()
  assert.equal(audio.src,'range/4')
  assert.equal(player.index,1)
  assert.deepEqual(reads.filter(id=>id!=='three'),['one','two'])
  player.clear()
  assert.equal(player.previousFile,null)
  assert.equal(removed.length,serial)
})
test('iOS retries a moving clock with inactive output or a stalled decoder, preserving position',async t=>{
  t.mock.timers.enable({apis:['setTimeout']})
  for(const reason of ['inactive','no-bytes','no-track','interrupted','mute','pause','healthy']){
    const {player,audio,actions,env}=setup({platform:{userAgent:'iPhone'},
      bridge:{register:()=>({url:'range/'+reason,remove(){}})}})
    player.setQueue(tracks)
    await tick()
    audio.webkitAudioDecodedByteCount=100
    actions.nexttrack()
    env.audioSession.state=reason==='inactive'||reason==='pause'?'inactive':reason==='interrupted'?'interrupted':'active'
    audio.currentTime=1.42
    audio.webkitAudioDecodedByteCount=reason==='no-bytes'?0:88
    audio.audioTracks=[{enabled:reason!=='no-track'}]
    if(reason==='pause')actions.pause()
    if(reason==='mute')audio.muted=true
    t.mock.timers.tick(1800)
    if (['inactive','no-bytes','no-track'].includes(reason)){
      assert.equal(audio.src,'blob:two',reason)
      audio.dispatchEvent(new Event('loadedmetadata'))
      assert.equal(audio.currentTime,1.42)
      t.mock.timers.tick(6000)
      assert.equal(audio.starts.length,3)
    }else assert.equal(audio.starts.length,2,reason)
    player.clear()
  }
})
test('Cancelled fetch cannot replace a later selection or restart after user pause',async()=>{
  const pending={}
  const {player,audio,errors}=setup({getBlob:t=>new Promise(r=>{pending[t.id]=r})})
  player.setQueue(tracks)
  await tick()
  player.next()
  player.pause()
  await tick()
  pending.two({size:1,id:'two'})
  pending.one({size:1,id:'one'})
  await tick()
  assert.equal(audio.src,'blob:two')
  assert.equal(audio.paused,true)
  assert.deepEqual(errors,[])
})
test('Repeat modes and cached queue restoration do not trigger surprise autoplay',async()=>{
  const {player,audio}=setup()
  player.setQueue(tracks,2,{play:false,offset:5,repeat:'all'})
  await tick()
  audio.dispatchEvent(new Event('loadedmetadata'))
  assert.equal(audio.currentTime,5)
  assert.equal(audio.paused,true)
  player.resume()
  await tick()
  audio.finish()
  assert.equal(player.index,0)
  player.toggleRepeat()
  audio.finish()
  assert.equal(player.index,0)
  assert.equal(player.staged,null)
  assert.equal(audio.currentTime,0)
})
test('Safari probe, seek, suffix, HEAD, full and invalid ranges',async()=>{
  const file=new Blob(['0123456789'],{type:'audio/mp4'})
  const probe=mediaResponse(file,'bytes=0-1')
  assert.equal(probe.status,206)
  assert.equal(probe.headers.get('content-range'),'bytes 0-1/10')
  assert.equal(await probe.text(),'01')
  assert.equal(await mediaResponse(file,'bytes=4-').text(),'456789')
  assert.equal(await mediaResponse(file,'bytes=-3').text(),'789')
  assert.equal(await mediaResponse(file,'bytes=0-90',true).text(),'')
  assert.equal(await mediaResponse(file,null).text(),'0123456789')
  for (const range of ['bytes=-','bytes=10-','bytes=9-3','bytes=1-2,4-5']) {
    assert.equal(mediaResponse(file,range).status,416)
  }
})
