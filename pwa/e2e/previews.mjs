// Isolate warm-start artwork from Drive latency. The transport is synthetic.
import {chromium} from 'playwright'
import {once} from 'node:events'
import {readFile} from 'node:fs/promises'
import {setTimeout as delay} from 'node:timers/promises'
import assert from 'node:assert/strict'
import {fixture,server,me,pair} from './fixture.mjs'
import {mockTransport} from './transport.mjs'
import {silent} from './silent.mjs'
import {preview} from '../preview.mjs'
import {pathToFileURL} from 'node:url'

export async function measure(start=preview,check=true) {
  const f=fixture()
  const file=await readFile(process.env.CAVEY_TEST_ART || 'public/icon.png')
  const song={t:'Тестовая запись',a:'Cavey',al:'Альбом',m:'audio/wav',by:me,sz:720044,c:'art'}
  f.put('base','library.json',{v:1,tracks:{one:song,two:{...song,t:'Вторая запись'}},
    playlists:[{id:'p',name:'Дорога',items:['one','two'],by:me}]})
  f.put('art','art.png',file)
  for(const id of ['one','two'])f.put(id,id+'.wav',silent(45))
  const app=start({port:0})
  await once(app,'listening')
  const browser=await chromium.launch({channel:'msedge',args:['--mute-audio']})
  try{
    const p=await browser.newPage({isMobile:true,hasTouch:true,viewport:{width:390,height:844}})
    const errors=[]
    p.on('pageerror',err=>errors.push(err.message))
    let slow=false
    await mockTransport(p,async(url,options)=>{
      if(slow && (url===server || url.endsWith('?alt=media'))) await delay(1100)
      return f.fetch(url,options)
    })
    await p.goto('http://127.0.0.1:'+app.address().port)
    await p.fill('#pair',pair())
    await p.tap('#enter')
    await p.waitForFunction(()=>navigator.serviceWorker.controller && document.querySelector('.tile .art img')?.naturalWidth)
    await p.tap('button.tile:nth-child(3)')
    await p.waitForFunction(()=>document.querySelectorAll('#songs img').length===2)
    await p.tap('#playList')
    await p.waitForFunction(()=>document.querySelector('#audio').currentTime>.08&&document.querySelector('#hero img')?.naturalWidth)
    await p.tap('#miniToggle')
    await p.waitForTimeout(500)
    assert.equal(f.media.filter(x=>x.id==='art').length,1)
    const before=f.media.length
    await p.addInitScript(()=>{
      const q=s=>document.querySelector(s)
      const trace=window.trace={}
      function test(t){
        if(!trace.title&&q('#expand b')?.textContent)trace.title=Math.round(t)
        if(!trace.mini&&q('#expand .art img')?.naturalWidth)trace.mini=Math.round(t)
        if(!trace.hero&&q('#hero img')?.naturalWidth)trace.hero=Math.round(t)
        if(!trace.tiles&&q('.tile .art img')?.naturalWidth)trace.tiles=Math.round(t)
        if(!trace.hero||!trace.tiles||!trace.mini)requestAnimationFrame(test)
      }
      requestAnimationFrame(test)
    })
    slow=true
    await p.reload()
    await p.waitForFunction(()=>window.trace.hero&&window.trace.tiles&&window.trace.mini)
    const stats=await p.evaluate(()=>window.trace)
    await delay(200)
    const line={...stats,fromTitle:stats.hero-stats.title,mediaReads:f.media.length-before}
    if(check) {
      assert.equal(line.mediaReads,0)
      await p.context().setOffline(true)
      await p.reload()
      await p.waitForFunction(()=>window.trace.hero&&window.trace.tiles&&window.trace.mini)
      assert.equal(await p.evaluate(()=>document.querySelector('#audio').paused),true)
    }
    assert.deepEqual(errors,[])
    return line
  }finally{await browser.close();app.close()}
}
if(process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href) console.log(JSON.stringify(await measure()))
