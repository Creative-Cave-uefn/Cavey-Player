import {createAmbient} from './ambient.js'

const $=q=>document.querySelector(q)
const reduced=matchMedia('(prefers-reduced-motion: reduce)')
const skip=()=>reduced.matches||document.hidden
const clamp=(v,l=0,h=1)=>Math.max(l,Math.min(v,h))
const ease='cubic-bezier(.18,.75,.19,1)'
const animate=(node,frames,duration,easing=ease)=>{
  if(!node||skip()||!node.animate)return
  return node.animate(frames,{duration,easing})
}

// Same response and damping convention as springOf() on Android. Evaluate
// the analytical solution so a dropped frame doesn't change the trajectory.
function spring(from,to,response,z,v,paint,done){
  if(skip()||(from===to&&!v)){paint(to);done?.();return ()=>{}}
  const w=2*Math.PI/response,x=from-to,b=v+z*w*x,f=w*Math.sqrt(1-z*z)
  let frame,start=performance.now()
  function step(now){
    const t=Math.max(0,(now-start)/1000)
    if(skip()||t>response*1.65){paint(to);done?.();return}
    const y=f>0?x*Math.cos(t*f)+b/f*Math.sin(t*f):x+b*t
    paint(to+Math.exp(-z*w*t)*y)
    frame=requestAnimationFrame(step)
  }
  paint(from)
  frame=requestAnimationFrame(step)
  return ()=>cancelAnimationFrame(frame)
}

let closing
export function showSheet(){
  const s=$('#sheet')
  closing?.cancel();closing=null
  s.style.transform=''
  s.scrollTop=0
  if(s.open){
    animate($('#options'),[{opacity:.25,transform:'translateY(12px)'},{opacity:1,transform:'none'}],210)
    return
  }
  s.showModal()
  animate(s,[{transform:'translateY(100%)'},{transform:'translateY(0)'}],320)
}
export function hideSheet(){
  const s=$('#sheet')
  if(!s.open||closing)return
  const finish=()=>{closing=null;s.style.transform='';s.close()}
  if(skip()||!s.animate)return finish()
  closing=s.animate([{transform:getComputedStyle(s).transform},{transform:'translateY(103%)'}],
    {duration:240,easing:'cubic-bezier(.38,0,.8,.44)'})
  closing.onfinish=finish
}

export function motion({player,redraw,refresh,cloud,resume}){
  const ambient=createAmbient(reduced)
  const now=$('#now'),dock=$('#dock'),bar=$('#bar'),hero=$('#hero')
  const light=$('.nowLight'),shade=$('.nowShade'),nav=$('nav>div'),library=$('#library'),sheet=$('#sheet')
  const controls=[...document.querySelectorAll('.nowBody>:not(#hero,.sr)')]
  const pill=document.createElement('span')
  pill.className='navPill'
  nav.prepend(pill)
  let reveal=0,stop,box,drag,swipe=0,lastActive,fromCover,swipeIn=0
  let ignoreClick=0,origin,navAnimation,screenAnimation,lastTab,lastPill
  const main=$('main'),layers=[light,hero,shade,bar,...controls]
  let pinned=false,returnFocus,frame=0
  // The hidden panel has a layout. Read it all before changing visibility.
  // offset* gives the unscaled bounds even while the paused cover shrinks.
  function measure(){
    const view=now.getBoundingClientRect(),m=$('.mini').getBoundingClientRect()
    const src=$('#expand .art').getBoundingClientRect()
    const w=hero.offsetWidth,h=hero.offsetHeight
    const a={width:w,height:h,left:hero.offsetLeft+view.left,top:hero.offsetTop+view.top-now.scrollTop}
    box={view,m,a,src,rest:now.classList.contains('resting')&&!now.classList.contains('fullCover') ? .8 : 1}
  }
  function geometry(p){
    const k=1-p
    const {view,m,a,src,rest}=box
    const x=(m.left-view.left)*k, y=(m.top-view.top)*k
    const sx=p+k*m.width/view.width, sy=p+k*m.height/view.height
    const backdrop='translate3d('+x+'px,'+y+'px,0) scale('+sx+','+sy+')'
    const edge=Math.min(src.width,src.height)
    const dx=(src.left+edge/2-a.left-a.width/2)*k/rest
    const dy=(src.top+src.height/2-a.top-a.height/2)*k/rest
    const scale=p+edge/Math.max(a.width,a.height,1)*k/rest
    const cover='translate3d('+dx+'px,'+dy+'px,0) scale('+scale+')'
    const travel=y=>({opacity:clamp((p-.32)/.68),transform:'translate3d(0,'+k*y+'px,0)'})
    return [{transform:backdrop,opacity:clamp(p*3)},{transform:cover},{opacity:p},
      {opacity:1-clamp(p*3)},travel(m.top-view.top),travel(src.top+src.height/2+edge/2-a.top-a.height)]
  }
  function paint(value){
    const styles=geometry(reveal=clamp(value))
    layers.forEach((node,i)=>Object.assign(node.style,styles[i]))
  }
  // Interpolate six compositor layers. The middle keyframe keeps the dock
  // legible until its replacement arrives, even when reversing mid-gesture.
  function glide(to,v,done){
    const from=reveal
    if(skip()||!now.animate||from===to){reveal=to;done();return null}
    const duration=clamp((to?410:365)*Math.sqrt(Math.abs(to-from))-Math.max(0,v*(to-from))*16,140,410)
    const start=geometry(from),end=geometry(to)
    const mid=(.33-from)/(to-from),between=mid>0&&mid<1?geometry(.33):null
    const ease=v*(to-from)>1.2?'cubic-bezier(.16,.76,.22,1)':'cubic-bezier(.24,.69,.22,1)'
    const animations=layers.map((node,i)=>{
      const keys=[start[i],end[i]]
      if(between && i!==1 && i!==2)keys.splice(1,0,{...between[i],offset:mid})
      return node.animate(keys,{duration,easing:ease,fill:'both'})
    })
    const first=animations[0]
    function cancel(){
      first.onfinish=null
      for(const animation of animations) animation.cancel()
    }
    first.onfinish=()=>{cancel();reveal=to;done()}
    return ()=>{
      const p=first.effect.getComputedTiming().progress??0
      cancel();paint(from+(to-from)*p)
    }
  }
  function unlock(){
    for(const node of layers)node.style.opacity=node.style.transform=''
    now.classList.remove('moving')
  }
  function reset(){
    cancelAnimationFrame(frame);frame=0
    stop?.();stop=null;reveal=0;box=null;swipe=0
    now.open=false
    unlock()
    for (const root of [main,bar]) root.removeAttribute('aria-hidden')
    if(returnFocus?.isConnected && !sheet.open) returnFocus.focus({preventScroll:true})
    returnFocus=null
    ambient.moving(false)
    resume()
  }
  function mount(){
    if(now.open)return
    measure()
    const active=document.activeElement
    returnFocus=active!==document.body && active?.matches(':focus-visible') ? active : null
    if(!returnFocus && (bar.contains(active)||main.contains(active)))active.blur()
    now.open=true
    now.classList.add('moving')
    ambient.moving(true)
    redraw()
    ambient.show(box.view)
  }
  function opened(){
    unlock()
    bar.style.opacity='0'
    // Applying inert to thousands of library rows forces a deep style pass.
    // Shield pointer input in CSS and contain keyboard focus here instead.
    if(returnFocus && !sheet.open)$('#collapse').focus({preventScroll:true})
    for (const root of [main,bar]) root.setAttribute('aria-hidden','true')
    ambient.moving(false)
  }
  function settle(open,velocity=0){
    stop?.();stop=null
    if(open)mount()
    if(!now.open)return
    if(!open&&reveal===1)measure()
    now.classList.add('moving')
    ambient.moving(true)
    stop=glide(open?1:0,velocity,()=>{
      stop=null
      if(open)opened()
      else reset()
    })
  }
  function open(){if(!now.open||stop)settle(true)}
  function close(){settle(false)}
  window.addEventListener('keydown',e=>{
    if(!now.open||sheet.open)return
    if(e.key==='Escape'){e.preventDefault();close()}
    if(e.key!=='Tab')return
    const first=$('#collapse'),last=$('#queue')
    if(!now.contains(e.target) || e.target===(e.shiftKey?first:last)){
      e.preventDefault()
      ;(e.shiftKey?last:first).focus({preventScroll:true})
    }
  })
  now.addEventListener('cancel',e=>{e.preventDefault();close()})
  sheet.addEventListener('cancel',e=>{e.preventDefault();hideSheet()})
  window.addEventListener('resize',()=>{
    if(now.open&&reveal===1)measure()
    updatePill(false)
  })
  function updatePill(animatePill=true){
    const selected=nav.querySelector('button[aria-pressed=true]:not([hidden])')
    if(!selected||bar.classList.contains('compact')||bar.hidden){pill.style.opacity=0;return}
    const x=selected.offsetLeft,w=selected.offsetWidth
    if(!w)return
    const old=lastPill
    lastPill={x,w}
    pill.style.width=w+'px';pill.style.transform='translateX('+x+'px)';pill.style.opacity=1
    if(!old||!animatePill||old.x===x)return
    navAnimation?.cancel()
    const dx=old.x-x
    navAnimation=animate(pill,[
      {transform:'translateX('+old.x+'px)'},
      {transform:'translateX('+(x+dx*.32)+'px) scaleX('+(1+Math.min(22,Math.abs(dx)*.25)/w)+')',offset:.35},
      {transform:'translateX('+(x-dx*.023)+'px)',offset:.75},
      {transform:'translateX('+x+'px)'}
    ],390,'cubic-bezier(.27,.58,.3,1)')
  }
  function compact(on){
    if(bar.classList.contains('compact')===on)return
    const parts=[dock,nav,$('#findTab')]
    const before=skip()?[]:parts.map(el=>el.getBoundingClientRect())
    bar.classList.toggle('compact',on)
    if(!on)updatePill(false)
    if(!before.length)return
    // Commit the new dimensions once, then interpolate on the compositor.
    for(const part of parts)part.getAnimations().forEach(a=>a.cancel())
    const after=parts.map(el=>el.getBoundingClientRect())
    after.forEach((rect,i)=>{
      const prev=before[i]
      if(!rect.width||!prev.width||!rect.height)return
      const dx=prev.left-rect.left,dy=prev.top-rect.top
      // Avoid stretching the selected glyph to the width of all four tabs.
      const sx=clamp(prev.width/rect.width,.92,1.08)
      animate(parts[i],[
        {opacity:.55,transform:'translate3d('+dx+'px,'+dy+'px,0) scale('+sx+','+prev.height/rect.height+')'},
        {opacity:1,transform:'translate3d(0,0,0) scale(1,1)'}
      ],315)
    })
  }
  const compactWidth=matchMedia('(max-width:599px) and (min-height:501px)')
  let lastY=0
  window.addEventListener('scroll',()=>{
    const y=window.scrollY
    if(!pinned&&!now.open&&!sheet.open&&!drag&&compactWidth.matches&&!bar.hidden&&!dock.hidden){
      if(y>60&&y-lastY>2&&document.activeElement?.tagName!=='INPUT')compact(true)
      else if(y<=4)compact(false)
    }
    lastY=y
  },{passive:true})
  compactWidth.addEventListener('change',()=>compact(false))
  document.addEventListener('click',e=>{
    if(performance.now()<ignoreClick&&e.detail){
      e.preventDefault();e.stopImmediatePropagation();return
    }
    if(bar.classList.contains('compact')&&nav.contains(e.target)){
      compact(false);e.preventDefault();e.stopImmediatePropagation();return
    }
    const tile=e.target.closest('.tile,.album,.link')
    const source=tile?.querySelector('.art,.badge,.mosaic')||tile
    origin=source?.getBoundingClientRect()
  },true)
  function source(){const r=origin;origin=null;return r}
  function zoom(rect){
    const r=library.getBoundingClientRect()
    const x=rect.left+rect.width/2-r.left,y=rect.top+rect.height/2-r.top
    return [
      {opacity:.24,transform:'translateZ(0) scale(.91)',transformOrigin:x+'px '+y+'px'},
      {opacity:1,transform:'translateZ(0) scale(1)',transformOrigin:x+'px '+y+'px'}
    ]
  }
  function returnTo(rect,finish){
    if(!rect||skip()||!library.animate)return finish()
    screenAnimation?.cancel()
    screenAnimation=animate(library,zoom(rect).reverse(),380,'cubic-bezier(.36,.03,.35,1)')
    screenAnimation.onfinish=finish
  }
  function page(tab,route,rect){
    const tabs=['home','media','wave','company','find']
    const dir=tabs.indexOf(tab)<tabs.indexOf(lastTab)?-1:1
    const moved=lastTab!==tab
    lastTab=tab
    if(route||moved)compact(false)
    updatePill()
    ambient.show()
    if(!route||skip())return
    screenAnimation?.cancel()
    if(rect&&route==='push'){
      screenAnimation=animate(library,zoom(rect),520,'cubic-bezier(.19,.8,.15,1)')
    }else if(rect&&route==='pop'){
      screenAnimation=animate(library,[{opacity:.35},{opacity:1}],160)
    }else{
      const dx=route==='tab'?18*dir:route==='pop'?-36:42
      screenAnimation=animate(library,[
        {transform:'translate3d('+dx+'px,0,0)',opacity:0},
        {transform:'translate3d(0,0,0)',opacity:1}
      ],route==='tab'?300:400)
    }
  }
  function beforeTrack(dir){
    if(!now.open||skip()||!hero.firstElementChild||reveal!==1||stop)return
    const old=hero.cloneNode(true)
    old.removeAttribute('id')
    old.removeAttribute('tabindex')
    old.removeAttribute('role')
    old.setAttribute('aria-hidden','true')
    old.className='art flying'
    old.style.cssText+=';left:'+hero.offsetLeft+'px;top:'+hero.offsetTop+'px;width:'+hero.offsetWidth+'px;height:'+hero.offsetHeight+'px'
    old.style.transform=''
    now.append(old)
    const shift=swipeIn||dir||1
    const animation=animate(old,[
      {opacity:1,transform:'translateX('+swipe+'px)'},
      {opacity:0,transform:'translateX('+(-shift*110)+'%) scale(.94)'}
    ],305)
    if(animation)animation.onfinish=animation.oncancel=()=>old.remove()
    else old.remove()
    fromCover=shift
  }
  function afterTrack(url){ambient.track(url)}
  function change(track,active){
    if(!track){compact(false);return}
    ambient.play(active)
    if(lastActive!==active){
      lastActive=active
      now.classList.toggle('resting',!active)
      for(const id of ['#miniToggle svg','#toggle svg'])animate($(id),[
        {transform:'scale(.65)',opacity:.5},{transform:'scale(1.09)',opacity:1},{transform:'scale(1)'}
      ],235)
    }
    if(fromCover){
      const offset=fromCover*60
      hero.style.transform=''
      animate(hero,[{transform:'translateX('+offset+'%)',opacity:0},{transform:'translateX(0)',opacity:1}],380)
      animate($('#nowText .details'),[{transform:'translateX('+offset*.35+'px)',opacity:0},{transform:'none',opacity:1}],300)
      fromCover=0
    }
    swipeIn=swipe=0
  }
  function setSwipe(x){
    swipe=x
    hero.style.transform='translateX('+x+'px) rotate('+clamp(x/(box?.view.width||innerWidth),-1,1)*5+'deg)'
  }
  function releaseSwipe(d,velocity){
    const dir=(Math.abs(d)>now.clientWidth*.28||Math.abs(velocity)>500)?(d<0?1:-1):0
    if(dir && (dir>0?player.upcoming>=0:player.index>0||player.repeat==='all')){
      swipeIn=dir
      const prev=player.track
      dir>0?player.next():player.previous()
      if(player.track!==prev)return
    }
    swipeIn=0
    spring(swipe,0,.3,1,velocity,setSwipe,()=>{hero.style.transform=''})
  }
  function down(e){
    if(!e.isPrimary||e.button!==0||drag)return
    // A real second tap must not be eaten by the previous drag's click guard.
    ignoreClick=0
    let kind
    if(sheet.open){
      if(e.target.closest('#sheet .top')&&!e.target.closest('button'))kind='sheet'
    }else if(now.open){
      if(!e.target.closest('button:not(#collapse),input,.slider')&&now.scrollTop<=0)kind='now'
    }else if(e.target.closest('#expand'))kind='dock'
    if(!kind)return
    drag={kind,id:e.pointerId,x:e.clientX,y:e.clientY,lastX:e.clientX,lastY:e.clientY,time:e.timeStamp,vx:0,vy:0}
  }
  function move(e){
    const d=drag
    if(!d||d.id!==e.pointerId)return
    const x=e.clientX-d.x,y=e.clientY-d.y
    if(!d.axis){
      if(Math.max(Math.abs(x),Math.abs(y))<6)return
      d.axis=Math.abs(x)>Math.abs(y)?'x':'y'
      if(d.axis==='x'&&d.kind!=='now'||d.kind==='dock'&&y>0){drag=null;return}
      if(d.kind!=='sheet'){
        stop?.();stop=null
        mount()
        if(d.axis==='x' && now.classList.contains('moving')){
          reveal=1
          opened()
        }
        d.start=reveal
        if(d.axis==='y'){
          if(reveal===1)measure()
          now.classList.add('moving')
          ambient.moving(true)
        }
        for(const a of hero.getAnimations())if(a.effect?.getKeyframes().some(k=>k.transform))a.cancel()
      }
    }
    const dt=Math.max(5,e.timeStamp-d.time)
    d.vx=(e.clientX-d.lastX)*1000/dt
    d.vy=(e.clientY-d.lastY)*1000/dt
    d.time=e.timeStamp;d.lastX=e.clientX;d.lastY=e.clientY
    if(!frame)frame=requestAnimationFrame(()=>{frame=0;if(drag===d)flush(d)})
  }
  function flush(d){
    const x=d.lastX-d.x,y=d.lastY-d.y
    if(d.axis==='x')setSwipe(x)
    else if(d.kind==='sheet')sheet.style.transform='translateY('+Math.max(0,y)+'px)'
    else paint(d.start-y/box.view.height)
  }
  function up(e){
    const d=drag
    if(!d||e.pointerId!==d.id)return
    drag=null
    if(!d.axis)return
    if(frame){cancelAnimationFrame(frame);frame=0;flush(d)}
    const abort=e.type==='pointercancel'
    ignoreClick=performance.now()+240
    if(e.timeStamp-d.time>90||abort)d.vx=d.vy=0
    if(d.kind==='sheet'){
      if(!abort&&d.lastY-d.y+.2*d.vy>sheet.clientHeight*.25)hideSheet()
      else{
        const transform=sheet.style.transform
        sheet.style.transform=''
        animate(sheet,[{transform},{transform:'translateY(0)'}],260)
      }
    }else if(d.axis==='x'){
      now.classList.remove('moving')
      releaseSwipe(abort?0:d.lastX-d.x,d.vx)
    }else{
      const v=-clamp(d.vy/box.view.height,-4,4)
      settle(abort?d.kind==='now':reveal+v*.2>(d.kind==='dock' ? .3 : .7),v)
    }
  }
  document.addEventListener('pointerdown',down)
  document.addEventListener('pointermove',move,{passive:true})
  document.addEventListener('pointerup',up)
  document.addEventListener('pointercancel',up)
  document.addEventListener('visibilitychange',()=>{
    if(document.hidden&&drag){
      cancelAnimationFrame(frame);frame=0
      const k=drag.kind
      drag=null
      if(k==='sheet')sheet.style.transform=''
      else if(k==='dock')reset()
      else if(now.open){settle(true)}
    }
  })
  const seek=$('#seek')
  seek.addEventListener('pointerdown',e=>{
    if(!e.isPrimary || seek.disabled)return
    seek.classList.add('scrub')
  })
  const relax=()=>seek.classList.remove('scrub')
  for(const name of ['pointerup','pointercancel','lostpointercapture'])document.addEventListener(name,relax)
  window.addEventListener('blur',relax)
  pullToRefresh(library,refresh,cloud)
  return {open,close,page,source,returnTo,beforeTrack,afterTrack,change,ambient,tabs:()=>updatePill(false),
    pin(value){pinned=value;if(value)compact(false)},
    launch(){launch(player.playing)},
    leave(){screenAnimation?.cancel();reset();ambient.clear();compact(false);lastActive=lastTab=lastPill=null}}
}

const symbol=[[372,162,616,394,512,474,372,352],[372,676,674,446,772,532,372,858]]
function mark(parent){
  const svg=document.createElementNS('http://www.w3.org/2000/svg','svg')
  svg.setAttribute('viewBox','0 0 1024 1024')
  svg.setAttribute('aria-hidden','true')
  for(const coords of symbol){
    const piece=document.createElementNS(svg.namespaceURI,'polygon')
    piece.setAttribute('points',coords.join(' '))
    svg.append(piece)
  }
  parent.append(svg)
  return svg
}
function launch(playing){
  if(skip())return
  const button=$('#miniToggle')
  if(!button.getClientRects().length){
    animate($('#login').hidden?$('#library'):$('.brand'),[
      {transform:'translateY(12px)',opacity:0},{transform:'none',opacity:1}
    ],340)
    return
  }
  const target=button.getBoundingClientRect()
  const host=document.createElement('div')
  host.className='launch';host.setAttribute('aria-hidden','true')
  const svg=mark(host)
  document.body.append(host)
  const tx=target.left+target.width/2-innerWidth/2,ty=target.top+target.height/2-innerHeight/2
  const shape=playing ? [[7,5,11,5,11,19,7,19],[14,5,18,5,18,19,14,19]] :
    [[8,6,18.5,12,8,12,8,12],[8,12,18.5,12,8,18,8,18]]
  const start=performance.now()
  function draw(time){
    const t=clamp((time-start)/650)
    if(skip()||t>=1){host.remove();return}
    const p=t*t*(3-2*t)
    host.style.background='rgba(0,0,0,'+clamp((.88-p)/.54)+')'
    svg.style.transform='translate3d('+tx*p+'px,'+ty*p+'px,0)'
    svg.style.opacity=clamp((1-t)*7)
    symbol.forEach((s,i)=>svg.children[i].setAttribute('points',s.map((v,k)=>
      v+(512+(shape[i][k]-12)*6.4-v)*p).join(' ')))
    requestAnimationFrame(draw)
  }
  draw(start)
}

function pullToRefresh(library,refresh,cloud){
  const badge=document.createElement('div')
  badge.className='pull'
  badge.hidden=true
  mark(badge)
  document.body.append(badge)
  let touch,y=0,busy=false
  function paint(value){
    y=value
    badge.hidden=value<=0
    badge.style.setProperty('--fraction',String(clamp(y/75)))
    badge.style.transform='translateY('+y+'px)'
    library.style.translate=value>0?'0 '+value+'px':''
  }
  library.addEventListener('touchstart',e=>{
    if(busy||!cloud()||window.scrollY>0||e.touches.length!==1||e.target.closest('input,.rail'))return
    touch=e.touches[0]
  },{passive:true})
  library.addEventListener('touchmove',e=>{
    if(!touch||busy||e.touches.length!==1)return
    const dy=e.touches[0].clientY-touch.clientY,dx=e.touches[0].clientX-touch.clientX
    if(!y&&(dy<0||Math.abs(dx)>Math.abs(dy)||window.scrollY>0)){touch=null;return}
    if(!e.cancelable)return
    e.preventDefault()
    paint(140*Math.max(dy,0)/(Math.max(dy,0)+120))
  },{passive:false})
  async function end(e){
    touch=null
    if(busy||!y)return
    busy=true
    if(e.type==='touchend'&&y>=75&&cloud()){
      paint(75);badge.classList.add('loading')
      try{await refresh()}finally{badge.classList.remove('loading')}
    }
    spring(y,0,.36,1,0,paint,()=>{busy=false})
  }
  library.addEventListener('touchend',end)
  library.addEventListener('touchcancel',end)
}
