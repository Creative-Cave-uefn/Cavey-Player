import {chromium,webkit} from 'playwright'
import {once} from 'node:events'
import {mkdir} from 'node:fs/promises'
import assert from 'node:assert/strict'
import {preview} from '../preview.mjs'
import {silent} from './silent.mjs'

const engine=process.argv[2]||'edge'
const folder='test-results/'+engine
await mkdir(folder,{recursive:true})
const server=preview({port:0})
await once(server,'listening')
const b=engine==='webkit'?await webkit.launch():await chromium.launch({channel:'msedge'})
const p=await b.newPage({viewport:{width:390,height:844},hasTouch:true,isMobile:true,locale:'ru-RU'})
const errors=[]
p.on('pageerror',err=>errors.push(err.message))
p.setDefaultTimeout(7500)
const snap=name=>p.screenshot({path:folder+'/motion-'+name+'.png'})
const point=async selector=>{
  const r=await p.locator(selector).boundingBox()
  return {x:r.x+r.width*.5,y:r.y+r.height*.5}
}
const drag=async(selector,dx,dy,shot)=>{
  const {x,y}=await point(selector)
  await p.mouse.move(x,y)
  await p.mouse.down()
  await p.mouse.move(x+dx*.5,y+dy*.5,{steps:6})
  if(shot)await snap(shot)
  await p.mouse.move(x+dx,y+dy,{steps:6})
  await p.mouse.up()
}
const opened=()=>p.waitForSelector('#now[open]:not(.moving)')
const closed=()=>p.waitForSelector('#now',{state:'hidden'})
const canvas=()=>p.evaluate(()=>document.querySelector('#now .living').toDataURL())
try{
  await p.goto('http://127.0.0.1:'+server.address().port)
  await p.tap('#local')
  await p.waitForSelector('#addFiles')
  await p.setInputFiles('#files',Array.from({length:15},(_,i)=>({
    name:'Cavey — Track '+String(i+1).padStart(2,'0')+'.wav',
    buffer:silent(i<3?30:1),mimeType:'audio/wav'
  })))
  await p.waitForSelector('#songs .row:nth-child(15)')
  await p.locator('#songs .row>button:first-child').first().tap()
  await p.waitForSelector('#dock')
  await p.waitForFunction(()=>!document.querySelector('.mini').getAnimations().length)
  await drag('#expand',0,-385,'opening')
  await opened()
  assert.ok(await p.evaluate(()=>document.querySelector('main').style.transform==='' &&
    document.querySelector('#now').style.clipPath==='' &&
    !document.querySelector('main').getAnimations().length))
  await snap('open')
  if(engine==='edge'){
    const first=await canvas()
    await p.waitForFunction(old=>document.querySelector('#now .living').toDataURL()!==old,first)
    await p.evaluate(()=>{Object.defineProperty(document,'hidden',{value:true,configurable:true})
      document.dispatchEvent(new Event('visibilitychange'))})
    const hidden=await canvas()
    await p.waitForTimeout(320)
    assert.equal(await canvas(),hidden)
    await p.evaluate(()=>{delete document.hidden;document.dispatchEvent(new Event('visibilitychange'))})
    await p.waitForFunction(old=>document.querySelector('#now .living').toDataURL()!==old,hidden)
    await drag('#seek',80,0)
    await p.waitForFunction(()=>document.querySelector('audio').currentTime>10)
  }
  await drag('#hero',-142,0,'swipe')
  await p.waitForFunction(()=>document.querySelector('#nowText h2').textContent.endsWith('02'))
  await p.waitForTimeout(450)
  await drag('#hero',145,0)
  await p.waitForFunction(()=>document.querySelector('#nowText h2').textContent.endsWith('01'))
  await p.waitForTimeout(500)
  if(engine==='edge'){
    await p.tap('#hero')
    await p.waitForFunction(()=>document.querySelector('#audio').paused)
    await p.tap('#hero')
    await p.waitForFunction(()=>!document.querySelector('#audio').paused)
  }
  await drag('#hero',0,380,'closing')
  await closed()
  await p.evaluate(()=>scrollTo(0,200))
  await p.waitForSelector('#bar.compact')
  await p.waitForTimeout(450)
  await snap('compact')
  await p.locator('nav>div button:visible').first().tap()
  await p.waitForSelector('#bar:not(.compact)')
  await p.waitForTimeout(450)
  await p.tap('#expand')
  await opened()
  await p.tap('#queue')
  await p.waitForSelector('#sheet[open]')
  await p.waitForTimeout(400)
  await drag('#sheet .top',0,235)
  await p.waitForSelector('#sheet',{state:'hidden'})
  await p.emulateMedia({reducedMotion:'reduce'})
  await p.tap('#collapse')
  await closed()
  await p.tap('#expand')
  await opened()
  const frozen=await canvas()
  await p.waitForTimeout(300)
  assert.equal(await canvas(),frozen)
  await p.tap('#collapse')
  await closed()
  assert.deepEqual(errors,[])
  console.log(engine,'Player drag, swipes, sheet, dock and reduced motion passed')
}catch(e){
  console.log('Motion failed',errors,await p.evaluate(()=>[document.querySelector('#now').open,document.querySelector('#now').className,document.querySelector('#bar').className,document.querySelector('#nowText h2').textContent]))
  await snap('failure')
  throw e
}finally{await b.close();server.close()}
