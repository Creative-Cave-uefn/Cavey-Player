// An isolated mock for both hosts. Never authenticate against a live deployment.
import {webkit,chromium} from 'playwright'
import {once} from 'node:events'
import {setTimeout as delay} from 'node:timers/promises'
import {mkdir,readFile} from 'node:fs/promises'
import assert from 'node:assert/strict'
import {fixture,key,server,me,pair} from './fixture.mjs'
import {silent} from './silent.mjs'
import {preview} from '../preview.mjs'

const engine=process.argv[2]||'webkit'
const folder='./test-results/' + engine
await mkdir(folder,{recursive:true})
const f=fixture()
const image = await readFile(process.env.CAVEY_TEST_ART || 'public/icon.png')
const playlists = Array.from({length:6},(_,i)=>({
  id:'list'+i,name:['Для дороги','Музыка для работы и длинных прогулок','Тихо','Вечер','За городом','Ритм'][i],
  items:['one','two'],by:me
}))
const song = {t:'Тестовая запись',a:'Cavey',al:'Альбом',m:'audio/wav',sz:64044,by:me}
f.put('base','library.json',{v:1,tracks:{one:song,two:{...song,t:'Вторая запись',al:'Другой альбом'}},
  playlists,likes:{one:[me]},edits:{one:{cv:'picture',d:4000},two:{cv:'picture2',d:4000},['u:'+me]:{'tg:x':'вечер','tt:one':'x:1000'}}})
f.put('picture','image.png',image)
f.put('picture2','second.png',await readFile('public/icon.png'))
f.put('one','one.wav',silent(4))
f.put('two','two.wav',silent(4))
const app=preview({port:0})
await once(app,'listening')
const origin='http://127.0.0.1:'+app.address().port
const browser=await (engine==='webkit'?webkit.launch():chromium.launch({channel:'msedge'}))
const context=await browser.newContext({hasTouch:true,isMobile:true,viewport:{width:390,height:844},locale:'ru-RU'})
const page=await context.newPage()
const errors=[]
page.setDefaultTimeout(10500)
page.on('pageerror',e=>errors.push(e.message))
const snap=name=>page.screenshot({path:folder + '/' + name + '.png',fullPage:true})
// Install a test transport before the application starts. WebKit service
// workers can bypass protocol-level Playwright routing. Never use a real
// deployment URL in this suite, even for fabricated credentials.
await page.exposeFunction('fixtureFetch',async (url,options)=>{
  const response = await f.fetch(url,options)
  return {status:response.status,headers:Object.fromEntries(response.headers),
    body:Buffer.from(await response.arrayBuffer()).toString('base64')}
})
await page.addInitScript(({server})=>{
  const real=window.fetch
  window.fetch=async (url,init={})=>{
    url=String(url)
    if (url.startsWith(location.origin + '/') || url.startsWith('blob:')) return real(url,init)
    if (url !== server && !url.startsWith('https://www.googleapis.com/')) throw new Error('Unexpected origin')
    if (!navigator.onLine || init.signal?.aborted) throw new DOMException('Offline','AbortError')
    const {signal,...options}=init
    const {status,headers,body}=await window.fixtureFetch(url,options)
    return new Response(Uint8Array.from(atob(body),c=>c.charCodeAt(0)),{status,headers})
  }
},{server})
try {
  await page.goto(origin)
  await page.waitForSelector('#login')
  assert.ok(await page.isVisible('#pairFields'), 'Public build should start on device pairing')
  await page.tap('#byPassword')
  assert.ok(await page.isVisible('#gateway'),'Run node build.mjs without CAVEY_GATEWAY_URL before this test')
  await page.fill('#gateway',server)
  await page.fill('#username','fixture')
  await page.fill('#password','offline!fixture.123')
  await page.fill('#key',key)
  await page.tap('#enter')
  await page.waitForSelector('.tiles button:nth-child(8)')
  assert.equal(f.posts[0].proof,'2d0bb018e1c265f5daa5af76eba26d673be940d4e8a8c2a8d8973d2b92a31ec0')
  await page.waitForFunction(()=>navigator.serviceWorker.controller!==null)
  for(const [width,height] of [[320,568],[390,844],[768,1024],[932,430]]) {
    await page.setViewportSize({width,height})
    const metrics=await page.evaluate(()=>{
      const tiles=[...document.querySelectorAll('.tile')].map(t=>t.getBoundingClientRect())
      const nav=[...document.querySelectorAll('nav button')].map(t=>t.getBoundingClientRect())
      return {overflow:document.documentElement.scrollWidth>innerWidth,
        columns:tiles.filter(t=>t.top===tiles[0].top).length,nav:nav.every(t=>t.width>=44&&t.height>=44)}
    })
    assert.deepEqual(metrics,{overflow:false,columns:width>=840?4:width>=600?3:2,nav:true})
    await snap('cloud-'+width)
  }
  await page.setViewportSize({width:390,height:844})
  // Album routes use the release header, even when opened from a shelf.
  await page.locator('#hub .rail .album').first().tap()
  await page.waitForSelector('.albumPage #banner img')
  await page.waitForFunction(()=>!document.querySelector('#library').getAnimations().length)
  assert.ok(!await page.isVisible('#songFilter') && !await page.isVisible('#search'))
  assert.ok(await page.isVisible('#albumArtist') && await page.isVisible('#playList'))
  const albumBox=await page.locator('#banner').boundingBox()
  assert.equal(albumBox.width,232)
  assert.equal(albumBox.height,232)
  assert.equal(albumBox.x+albumBox.width/2,195)
  await snap('album-square')
  await page.tap('#listMore')
  await page.getByRole('button',{name:'Обложки альбомов'}).tap()
  await page.getByRole('button',{name:'На всю шапку'}).tap()
  await page.waitForSelector('#sheet',{state:'hidden'})
  await page.waitForSelector('#playlistHead.wide')
  const wideAlbum=await page.locator('#banner').boundingBox()
  assert.equal(wideAlbum.width,390)
  assert.equal(wideAlbum.y,0)
  await snap('album-full')
  await page.tap('#back')
  await page.waitForSelector('.tiles')
  await page.tap('#mediaTab')
  await page.waitForSelector('.collection.release')
  await page.locator('.collection.release').first().tap()
  await page.waitForSelector('.albumPage #playlistHead.wide')
  assert.equal(await page.isVisible('#searchBox'),false)
  await page.tap('#back')
  await page.waitForSelector('.collection.artist')
  await page.locator('.collection.artist').first().tap()
  await page.waitForSelector('#searchBox')
  assert.equal(await page.isVisible('#playlistHead'),false)
  await page.tap('#back')
  await page.waitForSelector('.collections .collection.playlist')
  await page.waitForFunction(()=>!document.querySelector('#library').getAnimations().length)
  // Tapping the artist can scroll a short viewport. Back restores this
  // position, whereas the density assertions measure from the page top.
  await page.evaluate(()=>window.scrollTo(0,0))
  await page.waitForFunction(()=>getComputedStyle(document.querySelector('nav>div')).borderRadius==='21px')
  assert.deepEqual(await page.evaluate(()=>['.navPill','#findTab'].map(s=>getComputedStyle(document.querySelector(s)).borderRadius)),['17px','21px'])
  const density=await page.evaluate(()=>{
    const box=sel=>document.querySelector(sel).getBoundingClientRect()
    const a=box('.collection:first-child .badge'),b=box('.collection:nth-child(2) .badge')
    return {start:a.y,art:a.width,step:b.y-a.y,chip:box('.mediaFilters button').height}
  })
  assert.ok(density.start>=132 && density.start<=138)
  assert.ok(Math.abs(density.art-59)<.1)
  assert.ok(Math.abs(density.step-74)<.1)
  assert.ok(density.chip>=44)
  assert.equal(await page.locator('#hub .rail .album').count(),0)
  assert.equal(await page.locator('.collection.pinned').count(),2)
  await page.locator('.mediaFilters button').filter({hasText:'Плейлисты'}).tap()
  assert.equal(await page.locator('.collection.playlist').count(),6)
  await page.locator('.mediaFilters button').filter({hasText:'Общие'}).tap()
  assert.equal(await page.locator('.collection').count(),0)
  await page.locator('.mediaFilters button').filter({hasText:'Плейлисты'}).tap()
  await page.tap('.mediaTools .icon')
  await page.waitForSelector('.collections.grid')
  await page.tap('.mediaTools button:first-child')
  await page.locator('#options button').filter({hasText:'По названию'}).tap()
  await page.waitForSelector('#sheet',{state:'hidden'})
  assert.ok(await page.locator('.mediaTools').textContent().then(t=>t.includes('По названию')))
  await page.tap('.mediaTools .icon')
  await page.tap('#companyTab')
  await page.waitForSelector('#hub .link')
  await page.tap('#homeTab')
  await page.tap('button.tile:nth-child(3)')
  await page.waitForSelector('#editBanner')
  await page.waitForSelector('#banner .art img')
  await page.evaluate(()=>document.fonts.ready)
  await page.waitForFunction(()=>!document.querySelector('#library').getAnimations().length)
  const square=await page.locator('#banner').boundingBox()
  assert.equal(square.width,224)
  assert.equal(square.height,224)
  await page.tap('#back')
  await page.waitForSelector('button.tile:nth-child(3)')
  await page.tap('button.tile:nth-child(3)')
  await page.waitForSelector('#banner .art img')
  await page.waitForFunction(()=>!document.querySelector('#library').getAnimations().length)
  const regular = await page.locator('#playList').boundingBox()
  await snap('square')
  await page.tap('#editBanner')
  await Promise.all([
    page.waitForEvent('filechooser').then(c=>c.setFiles({name:'cover.png',mimeType:'image/png',buffer:image})),
    page.locator('#options button').first().tap()
  ])
  await page.waitForSelector('.bannerPreview')
  await page.locator('#options button').last().tap()
  await page.waitForSelector('#sheet',{state:'hidden'})
  await page.waitForSelector('#banner img')
  await page.waitForSelector('#message',{state:'hidden'})
  await page.waitForSelector('#playlistHead.wide')
  const wide=await page.locator('#banner').boundingBox()
  assert.equal(wide.x,0)
  assert.equal(wide.width,390)
  assert.equal(wide.y,0)
  const controls = await page.locator('#playList').boundingBox()
  assert.equal(regular.width,controls.width)
  assert.equal(regular.x,controls.x)
  assert.ok(controls.y>=wide.height)
  await snap('banner')
  const before = await page.locator('#sortList').boundingBox()
  await page.fill('#search','#вечер')
  assert.equal(await page.locator('#songs .row').count(),1)
  assert.deepEqual(await page.locator('#sortList').boundingBox(),before)
  await page.tap('#clearSearch')
  assert.equal(await page.locator('#songs .row').count(),2)
  await page.locator('#search').blur()
  if(engine==='edge'){
    // Exercise the real decoder and media session with a hidden document.
    // This simulates visibility only. The OS is not actually locking a phone.
    await page.tap('#playList')
    await page.waitForFunction(()=>document.querySelector('#audio').currentTime>.08 &&
      document.querySelector('#ready').textContent.startsWith('Далее') &&
      navigator.mediaSession.metadata?.artwork[0]?.src.startsWith('blob:'))
    await page.tap('#expand')
    await page.waitForSelector('#now[open]:not(.moving)')
    await page.waitForFunction(()=>document.querySelector('#hero img')?.naturalWidth>0)
    await snap('full-cover')
    const first=await page.evaluate(()=>{
      Object.defineProperty(document,'hidden',{value:true,configurable:true})
      document.dispatchEvent(new Event('visibilitychange'))
      return navigator.mediaSession.metadata.artwork[0].src
    })
    await context.setOffline(true)
    await page.waitForFunction(first=>{
      const session=navigator.mediaSession, a=document.querySelector('#audio')
      return session.metadata?.title==='Вторая запись' && a.src.startsWith('blob:') &&
        !a.paused && a.currentTime>.25 && session.playbackState==='playing' &&
        session.metadata.artwork[0].src.startsWith('blob:') && session.metadata.artwork[0].src!==first
    },first)
    await page.evaluate(()=>{
      delete document.hidden
      document.dispatchEvent(new Event('visibilitychange'))
    })
    await page.waitForFunction(()=>document.querySelector('#expand b').textContent==='Вторая запись' &&
      document.querySelector('#expand .art img')?.src===navigator.mediaSession.metadata.artwork[0].src)
    await page.tap('#collapse')
    await page.waitForSelector('#now',{state:'hidden'})
    await page.tap('#miniToggle')
    await context.setOffline(false)
    assert.equal(f.media.filter(x=>x.id==='two').length,1)
    console.log('Encrypted queue switched audio and lock-screen artwork while hidden without a new fetch')
  }
  await page.locator('#songs .row .icon').first().tap()
  await page.locator('#options button').filter({hasText:'Скачать для офлайна'}).tap()
  await page.waitForSelector('#songs small [data-icon=saved]')
  const postCount=f.posts.length
  await page.reload()
  await page.waitForSelector('.tiles')
  // Cached pages draw before the authentication round trip completes.
  for(let i=0;i<100&&!f.posts.slice(postCount).some(p=>p.a==='refresh');i++) await delay(50)
  assert.ok(f.posts.slice(postCount).some(p=>p.a==='refresh'))
  if(engine==='edge') assert.deepEqual(await page.locator('#hub .shelfTitle').allTextContents(),
    ['Быстрый доступ','Недавно слушали','Недавно добавленное'])
  await page.tap('button.tile:nth-child(3)')
  await page.waitForSelector('#banner img')
  await context.setOffline(true)
  await page.reload({waitUntil:'domcontentloaded'})
  await page.waitForSelector('.tiles')
  await page.tap('#mediaTab')
  await page.locator('.mediaFilters button').filter({hasText:'Скачано'}).tap()
  await page.waitForSelector('#songs .row')
  assert.equal(await page.locator('#songs .row').count(),1)
  if(engine==='edge'){
    await page.tap('#songs .row > button:first-child')
    await page.waitForFunction(()=>document.querySelector('audio').currentTime>.08)
    await page.tap('#miniToggle')
  }
  await context.setOffline(false)
  await page.tap('#homeTab')
  await page.waitForSelector('#profile')
  await page.tap('#profile')
  await page.locator('#options button').filter({hasText:'Выйти из Cavey'}).tap()
  await page.locator('#options button').filter({hasText:'Выйти'}).tap()
  await page.waitForSelector('#login')
  await page.waitForSelector('#pairFields')
  await page.fill('#pair',pair())
  await page.tap('#enter')
  await page.waitForSelector('.tiles')
  assert.ok(f.posts.some(p=>p.a==='pair'))
  assert.deepEqual(errors,[])
  console.log(engine,'Cloud sign-in, encrypted files, grid, banner, refresh, downloads, offline and sign-out passed')
} catch(error) {
  console.log('Issues:',errors.slice(-3),await page.evaluate(()=>[document.querySelector('#sync')?.innerText,
    document.querySelector('#loginError')?.innerText,document.querySelector('#message')?.innerText,
    document.body.innerText.slice(-160)]).catch(()=>null))
  await snap('cloud-error').catch(()=>{})
  throw error
} finally { await browser.close();app.close() }
