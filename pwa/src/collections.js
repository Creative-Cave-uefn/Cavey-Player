// Keep references to existing track groups. Images and DOM nodes are created
// only for the slice that is about to be displayed.
const collator = new Intl.Collator('ru',{numeric:true,sensitivity:'base'})
export const byTitle = (a,b) => collator.compare(a,b)
export const sorts = {recent:'Недавние',added:'Недавно добавленные',title:'По названию'}
export function collectionRows({lib,artists,albums,mediaView,history,visits}) {
  const {filter,sort} = mediaView
  const played = new Map(),opened = new Map()
  for (const e of visits) {
    const map=e.type==='track'?played:opened
    const key=e.type==='track'?e.id:e.type+':'+e.id
    if (!map.has(key)) map.set(key,e.at)
  }
  for (const e of history) if ((played.get(e.trackId)||0)<e.at) played.set(e.trackId,e.at)
  const rows=[]
  function group(type,name,tracks,id) {
    let added=0,last=opened.get(type+':'+id)||0
    for (const t of tracks) {
      added=Math.max(added,t.addedAt||0)
      last=Math.max(last,played.get(t.id)||0)
    }
    rows.push({type,name,id,tracks,added,last})
  }
  if (!filter || filter==='playlist') for (const p of lib.playlists) {
    if (mediaView.mine!=null && p.mine!==mediaView.mine) continue
    rows.push({type:'playlist',name:p.name,id:p.id,playlist:p,added:p.createdAt,
      last:opened.get('playlist:'+p.id)||0})
  }
  if (!filter || filter==='album') for (const a of albums) {
    const t=a[0]
    // An untagged local single has no release to open. It is still in Songs.
    if (t.album || !t.local) group('album',t.album||t.title,a,t.albumKey || t.id)
  }
  if (!filter || filter==='artist') for (const a of artists) {
    group('artist',a[0].artist,a,a[0].artist)
  }
  rows.sort((a,b)=>{
    if (sort==='title') return byTitle(a.name,b.name)
    if (sort!=='added' && a.last!==b.last) return b.last-a.last
    return b.added-a.added || Number(a.type==='artist')-Number(b.type==='artist') || byTitle(a.name,b.name)
  })
  return rows
}
