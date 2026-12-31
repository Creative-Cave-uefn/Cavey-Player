// One private worker per page. Only the data needed by a job crosses this
// boundary. No session or Drive credentials are sent to the worker.
let worker, timer, serial=0, unsupported=false
const jobs=new Map()
function stop() {
  clearTimeout(timer)
  worker?.terminate()
  worker=null
  for (const resolve of jobs.values()) resolve(null)
  jobs.clear()
}
function idle() {
  if (!jobs.size) timer=setTimeout(stop,12000)
}
export function background(type,data,transfer=[]) {
  if (unsupported || typeof Worker==='undefined' || typeof window==='undefined') return null
  clearTimeout(timer)
  if (!worker) {
    try { worker=new Worker('./process.js') }
    catch { unsupported=true; return null }
    worker.onmessage=({data:{id,result}})=>{
      jobs.get(id)?.(result)
      jobs.delete(id)
      idle()
    }
    worker.onerror=()=>{unsupported=true;stop()}
  }
  return new Promise(resolve=>{
    const id=++serial
    jobs.set(id,resolve)
    try { worker.postMessage({id,type,data},transfer) }
    catch { jobs.delete(id); resolve(null); idle() }
  })
}
export function stopBackground(){stop()}
