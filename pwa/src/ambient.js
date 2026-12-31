// MobileAmbient, ported from lib/mobile/mobile_ambient.dart. Bake the four
// images once per cover. No canvas filters, readbacks or decoding per frame.
import {background} from './background.js'
const N = 96, edge = 15, side = N + 2 * edge
const {sin,cos,max,min} = Math
function surface(w,h=w) {
  if(typeof document==='undefined')return new OffscreenCanvas(w,h)
  const c=document.createElement('canvas')
  c.width=w;c.height=h
  return c
}

// Separable three-pass box blur, with clamped edges, including in Safari
// versions without CanvasRenderingContext2D.filter.
function blur(input,output,r,horizontal) {
  const stride=horizontal ? 4 : side*4
  const factor=1/(2*r+1)
  for(let row=0;row<side;row++){
    const start=horizontal ? row*side*4 : row*4
    for(let k=0;k<3;k++){
      let i=start+k,sum=input[i]*(r+1)
      for(let j=1;j<=r;j++)sum+=input[i+j*stride]
      for(let x=0;x<side;x++,i+=stride){
        output[i]=sum*factor
        sum+=input[i+min(r+1,side-1-x)*stride]-input[i-min(r,x)*stride]
      }
    }
  }
}

export function bake(image){
  const w=image.naturalWidth || image.width,h=image.naturalHeight || image.height
  const scratch=surface(side)
  const ctx=scratch.getContext('2d',{willReadFrequently:true})
  const buf=new Uint8ClampedArray(side*side*4)
  function part(x,y,extent,r){
    ctx.fillStyle='#16161d'
    ctx.fillRect(0,0,side,side)
    ctx.drawImage(image,x*w,y*h,extent*w,extent*h,0,0,side,side)
    const raw=ctx.getImageData(0,0,side,side).data
    for(let i=0;i<3;i++){blur(raw,buf,r,true);blur(buf,raw,r,false)}
    const layer=surface(N), out=layer.getContext('2d'), pixels=out.createImageData(N,N)
    for(let v=0,o=0;v<N;v++){
      for(let u=0;u<N;u++,o+=4){
        const i=((v+edge)*side+u+edge)*4
        const luma=.2126*raw[i]+.7152*raw[i+1]+.0722*raw[i+2]
        for(let k=0;k<3;k++)pixels.data[o+k]=((raw[i+k]-luma)*1.45+luma-128)*1.15+128
        const fade=max(0,1-((u+.5-N/2)**2+(v+.5-N/2)**2)/(N*N/4))
        pixels.data[o+3]=extent===1 ? 255 : 255*fade*fade
      }
    }
    out.putImageData(pixels,0,0)
    return layer
  }
  return [part(0,0,1,8),part(0,0,.55,6),part(.45,.45,.55,6),part(.45,0,.55,6)]
}

export function brand(){
  const c=surface(96),g=c.getContext('2d')
  g.fillStyle='#152831';g.fillRect(0,0,96,96)
  for(const [x,y,color] of [[6,46,'#007685'],[85,17,'#336ca0'],[48,87,'#a63312'],[86,58,'#b57621']]){
    const gradient=g.createRadialGradient(x,y,3,x,y,43)
    gradient.addColorStop(0,color);gradient.addColorStop(1,color+'00')
    g.fillStyle=gradient;g.fillRect(0,0,96,96)
  }
  return bake(c)
}

function layers(g,images,t,w,h,opacity=1){
  const m=max(w,h)
  function draw(i,rot,x,y,s,alpha){
    g.save()
    g.globalAlpha=alpha*opacity
    g.translate(w/2+x*w,h/2+y*h);g.rotate(rot)
    const d=m*s
    g.drawImage(images[i],-d/2,-d/2,d,d)
    g.restore()
  }
  const breathe=(speed,phase)=>1+.12*sin(t*speed+phase)
  draw(0,t*.16,sin(t*.33)*.1,cos(t*.27)*.1,2*breathe(.4,0),.9)
  draw(1,-t*.27+1.3,sin(t*.45+1)*.38,sin(t*.9+2)*.3,1.2*breathe(.55,1),.8)
  draw(2,t*.35+2.6,cos(t*.38+3)*.4,sin(t*.76)*.34,.95*breathe(.7,2),.75)
  draw(3,t*.22+4.1,sin(t*.31+4)*.3,cos(t*.62+1)*.36,.75*breathe(.5,3),.7)
}

export function createAmbient(reduced){
  const library=document.querySelector('#library'),now=document.querySelector('#now')
  const base=surface(1),full=surface(1)
  for(const c of [base,full]){c.className='living';c.setAttribute('aria-hidden','true')}
  document.body.prepend(base)
  now.querySelector('.nowLight').prepend(full)
  let playing=false,track='',collection='',active='',target,previous,fadeAt=0
  let canvas,clock=0,speed=0,timer=0,stamp=0,hidden=false,revision=0,transition=false
  const cache=new Map()
  let calm=false
  function size(){
    const w=innerWidth,h=innerHeight
    const scale=min(1,480/max(w,h))
    for(const c of [base,full]){
      c.width=max(1,Math.round((c===full && now.open?now.clientWidth:w)*scale))
      c.height=max(1,Math.round((c===full && now.open?now.clientHeight:h)*scale))
    }
  }
  function stop(){
    cancelAnimationFrame(timer);timer=0;stamp=0
  }
  function draw(time=performance.now()){
    timer=0
    if(document.hidden||hidden||library.hidden||!target){stamp=0;return}
    const dt=stamp?min(.1,(time-stamp)/1000):0
    // Draw the ambient texture on display frames up to 60 Hz. Gestures and
    // compositor animations still run at the full display refresh rate.
    if(stamp && dt < .015){timer=requestAnimationFrame(draw);return}
    if(calm||reduced.matches)speed=0
    else speed+=((playing?1:0)-speed)*min(1,dt*.8)
    if(!playing&&speed<.03)speed=0
    clock+=dt*speed
    const w=canvas.width,h=canvas.height,g=canvas.getContext('2d',{alpha:false})
    g.fillStyle='#101014';g.fillRect(0,0,w,h)
    const p=calm||reduced.matches?1:min(1,(time-fadeAt)/600)
    if(previous&&p<1)layers(g,previous,clock,w,h)
    else previous=null
    layers(g,target,clock,w,h,previous ? 1-(1-p)**2 : 1)
    if(!transition && !calm && !reduced.matches && (playing||speed>0||previous)){
      stamp=time
      timer=requestAnimationFrame(draw)
    }else stamp=0
  }
  function invalidate(){
    if(!target||document.hidden||hidden||library.hidden)return
    stop();draw()
  }
  function update(bounds){
    if(library.hidden||document.hidden||hidden){stop();return}
    const next=now.open?full:base
    const changed=canvas!==next
    if(changed){
      stop()
      canvas=next
      const w=now.open?(bounds?.width||now.clientWidth):innerWidth
      const h=now.open?(bounds?.height||now.clientHeight):innerHeight
      const scale=min(1,480/max(w,h))
      const width=max(1,Math.round(w*scale)),height=max(1,Math.round(h*scale))
      if(canvas.width!==width)canvas.width=width
      if(canvas.height!==height)canvas.height=height
    }
    const url=(!now.open && collection)||track||'brand'
    if(url===active){if(!timer)invalidate();return}
    if(changed && !cache.has(url))invalidate()
    active=url
    const id=++revision
    function apply(pack){
      if(id!==revision)return
      if(!cache.has(url)){
        cache.set(url,pack)
        if(cache.size>4)cache.delete(cache.keys().next().value)
      }
      previous=target;target=pack;fadeAt=performance.now()
      canvas.classList.add('painted')
      invalidate()
    }
    if(cache.has(url))return apply(cache.get(url))
    async function prepare(image){
      let pack
      if(typeof OffscreenCanvas!=='undefined' && typeof createImageBitmap==='function'){
        try {
          const bitmap=image?await createImageBitmap(image,{resizeWidth:252,resizeHeight:252}):null
          if(id!==revision){bitmap?.close();return}
          pack=await background('light',bitmap,bitmap?[bitmap]:[])
          if(!pack)bitmap?.close()
        } catch { /* Older WebKit uses the same filter on the page. */ }
      }
      if(id!==revision){pack?.forEach(b=>b.close());return}
      if(document.hidden||hidden){active='';return}
      try{apply(pack || (image?bake(image):brand()))}
      catch{active='';if(!target)apply(brand())}
    }
    if(url==='brand'){void prepare(null);return}
    const image=new Image()
    image.onload=()=>{
      if(id!==revision)return
      if(document.hidden||hidden){active='';return}
      void prepare(image)
    }
    image.onerror=()=>{if(id===revision){active='';if(!target)apply(brand())}}
    image.src=url
  }
  document.addEventListener('visibilitychange',update)
  window.addEventListener('pagehide',()=>{hidden=true;stop()})
  window.addEventListener('pageshow',()=>{hidden=false;update()})
  window.addEventListener('resize',()=>{size();invalidate()})
  reduced.addEventListener('change',invalidate)
  // The cover from an open collection takes priority on that page only.
  const banner=document.querySelector('#banner')
  banner.addEventListener('load',event=>{
    if(event.target.tagName==='IMG' && banner.contains(event.target) &&
        banner.querySelector('img')===event.target){
      collection=event.target.src
      update()
    }
  },true)
  return {
    show(bounds){update(bounds);if(target)canvas?.classList.add('painted')},
    calm(value){if(calm!==value){calm=value;invalidate()}},
    moving(value){
      if(transition===value)return
      transition=value
      if(value)stop()
      else update()
    },
    play(value){if(value!==playing){playing=value;update()}},
    track(url){track=url;update()},
    collection(url=''){collection=url;update()},
    clear(){
      stop();revision++
      cache.clear()
      target=previous=canvas=null
      active=track=collection='';clock=speed=0;playing=transition=false
      for(const c of [base,full]){c.classList.remove('painted');c.width=c.height=1}
    }
  }
}
