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
  removeAttribute() {this.src='';this.currentTime=0;this.ended=false}
  hasAttribute(){return !!this.src}
  load(){}
  play() {
    this.paused=this.ended=false
    this.starts.push(this.src)
    this.dispatchEvent(new Event('play'))
    this.dispatchEvent(new Event('playing'))
    return Promise.resolve()
  }
  pause() {if(!this.paused){this.paused=true;this.dispatchEvent(new Event('pause'))}}
  finish() {
    this.currentTime=12
    this.ended=true
    this.pause()
    this.dispatchEvent(new Event('ended'))
  }
}
function setup(options={}) {
  const page = new EventTarget()
  const audio=new Media()
  const actions={},revoked=[],saved=[],errors=[]
  const env = {audioSession:{},mediaSession:{setActionHandler:(a,fn)=>actions[a]=fn}}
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
  assert.deepEqual(revoked,['blob:one'])
  await tick()
  audio.finish()
  audio.finish()
  assert.equal(player.index,2)
  assert.equal(player.want,false)
  assert.equal(audio.starts.length,3)
  assert.deepEqual(errors,[])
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
