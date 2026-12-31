// Inspect decoded PCM, not the Media Session timer. No microphones, actual
// library, real media or Web Audio rerouting are involved in this check.
import assert from 'node:assert/strict'
import {once} from 'node:events'
import {chromium} from 'playwright'
import {preview} from '../preview.mjs'
import {fixture,server,me,pair} from './fixture.mjs'
import {silent} from './silent.mjs'

const f=fixture(),tracks={}
for(const [id,hz] of [['one',437],['two',983]]){
  const file=silent(75)
  for(let i=44;i<file.length;i+=2)
    file.writeInt16LE(Math.round(4000*Math.sin(Math.PI*hz*(i-44)/8000)),i)
  tracks[id]={t:id,al:'Sample',a:'Fixture',m:'audio/wav',sz:file.length,by:me}
  f.put(id,id+'.wav',file)
}
f.put('base','library.json',{v:1,tracks})
const app=preview({port:0})
await once(app,'listening')
const host='http://127.0.0.1:'+app.address().port
const b=await chromium.launch({channel:'msedge',args:['--mute-audio']})
try{
  const c=await b.newContext({hasTouch:true,isMobile:true,viewport:{width:390,height:844}})
  const page=await c.newPage()
  const errors=[]
  page.setDefaultTimeout(30000)
  page.on('pageerror',e=>errors.push(e.message))
  await page.exposeFunction('fixtureFetch',async(url,options)=>{
    if(url!==server&&!url.startsWith('https://www.googleapis.com/'))throw Error('wrong host')
    const r=await f.fetch(url,options)
    return [r.status,Buffer.from(await r.arrayBuffer()).toString('base64')]
  })
  await page.addInitScript(()=>{
    const real=window.fetch
    window.fetch=async (url,{signal,...init}={})=>{
      if(String(url).startsWith(location.origin+'/')||String(url).startsWith('blob:'))return real(url,{signal,...init})
      if(!navigator.onLine)throw Error('offline')
      const [status,data]=await window.fixtureFetch(String(url),init)
      return new Response(Uint8Array.from(atob(data),c=>c.charCodeAt(0)),{status})
    }
    Object.defineProperty(navigator,'standalone',{value:true})
    const ms=navigator.mediaSession,set=ms.setActionHandler.bind(ms)
    window.remote={}
    ms.setActionHandler=(name,fn)=>{window.remote[name]=fn;set(name,fn)}
  })
  await page.goto(host)
  await page.waitForFunction(()=>navigator.serviceWorker.controller)
  await page.fill('#pair',pair())
  await page.tap('#enter')
  await page.waitForSelector('#homeTab')
  await page.tap('#findTab')
  await page.waitForSelector('#songs .row:nth-child(2)')
  await page.locator('#search').blur()
  await page.locator('#songs .row>button:first-child').first().tap()
  await page.waitForFunction(()=>document.querySelector('#ready').textContent.startsWith('Далее'))
  const check=async (title,hz)=>{
    await page.waitForFunction(t=>{
      const el=document.querySelector('#audio')
      return navigator.mediaSession.metadata?.title===t && !el.paused &&
        !el.error && el.readyState>=2 && el.currentTime>.25
    },title)
    const result=await page.evaluate(async()=>{
      const el=document.querySelector('#audio')
      const stream=el.captureStream()
      const [track]=stream.getAudioTracks()
      const reader=new MediaStreamTrackProcessor({track}).readable.getReader()
      const timeout=setTimeout(()=>reader.cancel(),5000)
      let n=0,energy=0,rate=0,last=0,cycles=0
      try{
        while(n<rate*.25 || !rate){
          const {done,value}=await reader.read()
          if(done)throw Error('No audio frames')
          rate=value.sampleRate
          const data=new Float32Array(value.numberOfFrames)
          value.copyTo(data,{planeIndex:0,format:'f32-planar'})
          value.close()
          for (const x of data) {
            if(last<=0&&x>0)cycles++
            last=x
            energy+=x*x;n++
          }
        }
        return {hz:Math.round(cycles*rate/n),rms:Math.sqrt(energy/n),range:el.currentSrc.includes('/_audio/')}
      }finally{clearTimeout(timeout);await reader.cancel();track.stop()}
    })
    console.log(title,result)
    assert.ok(result.range)
    assert.ok(result.rms>.04 && Math.abs(result.hz-hz)<15,'Unexpected audio samples')
  }
  await check('one',437)
  await page.evaluate(()=>{
    Object.defineProperty(document,'hidden',{value:true,configurable:true})
    document.dispatchEvent(new Event('visibilitychange'))
  })
  await c.setOffline(true)
  await page.evaluate(()=>window.remote.nexttrack())
  await check('two',983)
  await page.evaluate(()=>window.remote.previoustrack())
  await check('one',437)
  await page.evaluate(()=>{window.remote.nexttrack();window.remote.previoustrack();window.remote.nexttrack()})
  await check('two',983)
  await page.evaluate(()=>window.remote.pause())
  await page.waitForTimeout(1850)
  assert.ok(await page.evaluate(()=>document.querySelector('#audio').paused))
  for (const id of ['one','two'])assert.equal(f.media.filter(x=>x.id===id).length,1)
  assert.deepEqual(errors,[])
  console.log('Both signals verified after hidden skips and rapid commands, one read per file')
}finally{await b.close();app.close()}
