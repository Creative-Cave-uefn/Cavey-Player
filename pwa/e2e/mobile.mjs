import assert from 'node:assert/strict'
import {once} from 'node:events'
import {webkit,chromium} from 'playwright'
import {preview} from '../preview.mjs'
import {mkdir} from 'node:fs/promises'
import {silent} from './silent.mjs'

const engine = process.argv[2] || 'webkit'
const folder = './test-results/' + engine
await mkdir(folder,{recursive:true})
const server = preview({port:0})
await once(server,'listening')
const origin = 'http://127.0.0.1:' + server.address().port
const browser = await (engine === 'webkit' ? webkit.launch() :
  chromium.launch(engine === 'edge' ? {channel:'msedge'} : {}))
const context = await browser.newContext({isMobile:true,hasTouch:true,viewport:{width:390,height:844},locale:'ru-RU'})
const page = await context.newPage()
if(engine==='edge') await page.addInitScript(()=>{
  // Keep the real element and decoder, but drop early commands like an iOS
  // session that only attaches after the playing event.
  Object.defineProperty(navigator,'standalone',{value:true})
  const session=navigator.mediaSession, bind=session.setActionHandler.bind(session)
  let live=false
  window.commands={}
  document.addEventListener('playing',()=>{live=true;window.commands={}},true)
  session.setActionHandler=(name,action)=>{
    if (!live) return
    window.commands[name]=action
    bind(name,action)
  }
})
const errors=[]
page.on('pageerror',e=>{errors.push(e.message); console.log('JS error',e.message.slice(0,200))})
page.on('console',m=>{ if (m.type()==='error') console.log('console',m.text().replace(/https:\/\/\S+/g,'[url]').slice(0,160)) })
page.setDefaultTimeout(9500)
const snap = async name => {
  await page.waitForFunction(()=>!document.querySelector('#now.moving'))
  await page.evaluate(()=>Promise.all(document.getAnimations()
    .filter(a=>a.effect.getTiming().iterations!==Infinity)
    .map(a=>a.finished.catch(()=>{}))))
  await page.screenshot({path:folder + '/' + name + '.png',fullPage:true})
}
const state = () => page.evaluate(() => {
  const a = document.querySelector('audio')
  return {time:a.currentTime,duration:a.duration,paused:a.paused,error:a.error?.message,ready:a.readyState,
    worker:!!navigator.serviceWorker?.controller,source:a.src.split('/').slice(0,4).join('/'),
    message:document.querySelector('#message')?.textContent,text:document.body.innerText.slice(-195)}
})
try {
  await page.goto(origin)
  console.log(engine, await page.evaluate(()=>({sw:!!navigator.serviceWorker,media:!!navigator.mediaSession,
    wav:document.querySelector('audio').canPlayType('audio/wav'),secure:isSecureContext})))
  await page.waitForSelector('#login')
  await page.evaluate(()=>document.fonts.ready)
  if (await page.isVisible('#pairFields')) await page.tap('#byPassword')
  await snap('login')
  await page.tap('#byPair')
  await page.waitForSelector('#pairFields')
  await snap('pair')
  await page.tap('#local')
  await page.waitForSelector('#addFiles')
  await snap('local')
  const hasSW = await page.evaluate(()=>!!navigator.serviceWorker)
  if (hasSW) await page.waitForFunction(()=>!!navigator.serviceWorker.controller)
  await page.setInputFiles('#files', ['01','02','03'].map(id=>({
    name:'Cavey — Тест ' + id + '.wav',mimeType:'audio/wav',buffer:silent(4)
  })))
  await page.waitForSelector('#songs .row:nth-child(3)')
  await page.tap('#homeTab')
  await snap('home')
  await page.tap('#waveTab')
  await snap('wave')
  await page.tap('#mediaTab')
  await snap('media')
  await page.locator('#hub .link').filter({hasText:'Песни'}).tap()
  if (engine === 'webkit' && process.platform === 'win32') {
    // MiniBrowser/Win does not ship a media decoder. Check byte fidelity
    // and persistent offline navigation independently from actual playback.
    if (hasSW) await context.setOffline(true)
    await page.reload({waitUntil:'domcontentloaded'})
    await page.waitForSelector('#homeTab')
    await page.tap('#findTab')
    assert.equal(await page.locator('#songs .row').count(),3)
    assert.deepEqual(errors,[])
    console.log('Windows WebKit UI + offline restore passed. Skipped media decoding.')
  } else {
  await page.tap('#songs .row:first-child > button:first-child')
  await page.waitForFunction(()=>document.querySelector('audio').currentTime > .1)
  console.log('started',await state())
  await page.tap('#expand')
  await page.waitForSelector('#now[open]')
  await snap('playing')
  await page.waitForFunction(()=>document.querySelector('#nowText h2').textContent.endsWith('02') && document.querySelector('audio').currentTime > .12)
  await page.tap('#toggle')
  await page.waitForFunction(()=>document.querySelector('audio').paused)
  await page.tap('#queue')
  await snap('queue')
  await page.tap('#close')
  await page.tap('#collapse')
  await page.waitForSelector('#now',{state:'hidden'})
  await snap('collection')
  console.log('advanced',await state())
  await page.fill('#search','03')
  assert.equal(await page.locator('#songs .row').count(),1)
  if (hasSW) await context.setOffline(true)
  await page.reload({waitUntil:'domcontentloaded'})
  await page.waitForSelector('#dock')
  await page.tap('#findTab')
  assert.match(await page.textContent('#expand b'), /02$/)
  assert.equal(await page.locator('#songs .row').count(),3)
  assert.equal((await state()).paused,true)
  await page.tap('#miniToggle')
  await page.waitForFunction(()=>!document.querySelector('audio').paused && document.querySelector('audio').currentTime > .2)
  await page.tap('#miniNext')
  await page.waitForFunction(()=>document.querySelector('#expand b').textContent.endsWith('03') && document.querySelector('audio').currentTime > .1)
  await page.tap('#miniToggle')
  if(engine==='edge'){
    await page.evaluate(()=>window.commands.previoustrack())
    await page.waitForFunction(()=>navigator.mediaSession.metadata.title.endsWith('02') && document.querySelector('audio').currentTime>.08)
    assert.ok(await page.evaluate(()=>window.commands.seekforward===null && window.commands.seekbackward===null))
    await page.evaluate(()=>window.commands.seekto({seekTime:1.5}))
    await page.waitForFunction(()=>document.querySelector('audio').currentTime>=1.5)
    await page.evaluate(()=>window.commands.nexttrack())
    await page.waitForFunction(()=>navigator.mediaSession.metadata.title.endsWith('03') && document.querySelector('audio').currentTime>.08)
    await page.tap('#miniToggle')
    console.log('Rebound track commands, seek slider and real decoder passed')
  }
  console.log(hasSW ? 'offline replay passed':'persisted replay passed (no SW in this engine)')
  assert.deepEqual(errors,[])
  }
} catch (error) {
  console.log('state',await state().catch(()=>null))
  await snap('failed').catch(()=>{})
  throw error
} finally {
  await browser.close()
  server.close()
}
