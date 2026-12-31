import {projectSnapshot} from './gateway-library.js'
import {brand,bake} from './ambient.js'
import {shrink} from './previews.js'
import {projectHistory} from './gateway-history.js'

self.onmessage=async({data:{id,type,data}})=>{
  try {
    if(type==='catalog') {
      const {base,journal,me,version,snapshot,store}=data
      const {library}=projectSnapshot(base,journal,me,version,snapshot,store)
      self.postMessage({id,result:library})
    } else if(type==='history') {
      const {tracks,merges,me,parts}=data
      const byId=new Map(tracks.map(t=>[t.id,t]))
      const aliases=new Map(merges)
      function resolve(key){
        for(let i=0;i<10 && aliases.has(key);i++) key=aliases.get(key)
        return key
      }
      const result=await projectHistory({byId,resolve},me,parts)
      self.postMessage({id,result})
    } else if(type==='preview') {
      self.postMessage({id,result:await shrink(data)})
    } else {
      const textures=data?bake(data):brand()
      const result=textures.map(c=>c.transferToImageBitmap())
      self.postMessage({id,result},result)
    }
  } catch {
    // Let the client handle unsupported engines and report errors as usual.
    self.postMessage({id,result:null})
  } finally {
    if (type==='light') data?.close()
  }
}
