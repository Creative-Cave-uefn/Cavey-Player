import {background} from './background.js'
import {seal,unseal,dropCloud} from './store.js'

// Separate budgets for grid previews and artwork used by Now Playing.
// Never evict explicit offline downloads. Both stores use the library vault.
const thumbs=new Set(),recent=new Set()
const keyOf=(id,full)=> (full?'playing-':'thumb-')+id
const bucket=full=>full?recent:thumbs
export function indexPreviews(keys=[]) {
  recent.clear()
  thumbs.clear()
  for (const key of keys) {
    if (key.startsWith('thumb-')) thumbs.add(key)
    else if (key.startsWith('playing-')) recent.add(key)
  }
}
export function hasPreview(id,full=false) {
  return bucket(full).has(keyOf(id,full))
}
export async function savedArt(id,signal,full=false) {
  const keys=bucket(full),key=keyOf(id,full)
  const blob=await unseal(key).catch(()=>null)
  if (signal?.aborted || !keys.delete(key)) return
  if (blob) { keys.add(key); return blob }
}
export function rememberArt(id,blob,full=false) {
  if (!blob?.size || blob.size>(full?1572864:131072)) return
  const keys=bucket(full),key=keyOf(id,full)
  const cached=keys.delete(key)
  keys.add(key)
  if (!cached) void seal(key,blob).catch(()=>keys.delete(key))
  const limit=full?5:256
  while (keys.size>limit) {
    const oldest=keys.values().next().value
    keys.delete(oldest)
    void dropCloud(oldest).catch(()=>{})
  }
}
export function previewCount(){return thumbs.size+recent.size}
export async function clearPreviews() {
  const keys=[...thumbs,...recent]
  indexPreviews()
  await Promise.all(keys.map(dropCloud))
}

// The worker and the WebKit fallback use the same crop and JPEG quality.
export async function shrink(blob,signal) {
  let img,canvas
  try {
    img=await createImageBitmap(blob,{resizeWidth:360,resizeQuality:'high'})
    if (signal?.aborted) return
    const side=Math.min(img.width,img.height),size=Math.min(360,side)
    canvas=typeof document==='undefined'?new OffscreenCanvas(size,size):document.createElement('canvas')
    canvas.width=canvas.height=size
    canvas.getContext('2d').drawImage(img,(img.width-side)/2,(img.height-side)/2,side,side,0,0,size,size)
    if (canvas.convertToBlob) return await canvas.convertToBlob({type:'image/jpeg',quality:.91})
    return await new Promise(resolve=>canvas.toBlob(resolve,'image/jpeg',.91))
  } catch { return null }
  finally { img?.close(); if(canvas)canvas.width=canvas.height=1 }
}
export async function thumbnail(blob,signal) {
  if (blob.size<=48000) return blob
  if (typeof OffscreenCanvas!=='undefined' && typeof createImageBitmap==='function') {
    const result=await background('preview',blob)
    if (result || signal.aborted) return result
  }
  return (await shrink(blob,signal)) || blob
}
