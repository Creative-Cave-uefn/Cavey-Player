// Same four destinations, tile order and collection hierarchy as
// mobile_home.dart and mobile_hub.dart. All items point into the live catalog.
import {$,el,icon,button,shuffle,sheet,closeSheet,count} from './ui.js'
import {collectionRows,sorts,byTitle} from './collections.js'

export function greeting(hour = new Date().getHours()) {
  return hour < 5 ? 'Доброй ночи' : hour < 12 ? 'Доброе утро' : hour < 18 ? 'Добрый день' : 'Добрый вечер'
}
function groups(list,get) {
  const values = new Map()
  for (const t of list) {
    const key = get(t)
    if (!values.has(key)) values.set(key,[])
    values.get(key).push(t)
  }
  return [...values.values()]
}
export function catalogGroups(tracks) {
  const artists = groups(tracks, t => t.artist || 'Без исполнителя').sort((a,b) => byTitle(a[0].artist,b[0].artist))
  const albums = groups(tracks,t => t.albumKey || (t.album ? t.artist + '/' + t.album : t.id))
  const recent = [...albums].sort((a,b) => (b[0].addedAt||0)-(a[0].addedAt||0))
  const albumByTrack = new Map()
  for (const album of albums) for (const t of album) albumByTrack.set(t.id,album)
  return {artists,albums,recent,albumByTrack}
}
function collectionName(list) {return list[0].album || list[0].title}
function link(label,media,action,suffix='') {
  const btn = button('',null,action,'link')
  btn.append(typeof media === 'string' ? icon(media) : media,el('span','',label),el('small','',suffix),icon('right'))
  return btn
}
function tile(title,media,action) {
  const btn = button('',null,action,'tile')
  btn.append(media,el('span','',title))
  return btn
}
function badge(symbol) {
  const box = el('span','badge ' + symbol)
  box.append(icon(symbol))
  return box
}
export function playlistImage(p,ctx) {
  if (p.coverId && ctx.client)
    return ctx.art({playlist:p.id,hasCover:true,id:p.id,coverVersion:p.coverId,title:p.name})
  const icons = [], seen = new Set()
  for (const id of p.trackIds) {
    const track=ctx.byId.get(id)
    if (!track) continue
    const key=track.coverVersion || track.albumKey || track.id
    if (seen.has(key)) continue
    seen.add(key)
    icons.push(track)
    if (icons.length===4) break
  }
  if (!icons.length) return badge('queue')
  if (icons.length < 4) return ctx.art(icons[0])
  const grid = el('span','mosaic')
  grid.append(...icons.slice(0,4).map(ctx.art))
  return grid
}
function shelf(ctx,title,items,more) {
  if (!items.length) return
  const head = el('h2','shelfTitle',title)
  if (more) {
    const btn = button('','right',more,'icon')
    btn.setAttribute('aria-label','Открыть все')
    head.append(btn)
  }
  const rail = el('div','rail')
  for (const album of items.slice(0,12)) {
    const lead = album[0],name = collectionName(album)
    const b = button('',null,()=>ctx.open(name,album,null,'album'),'album')
    b.append(ctx.art(lead),el('b','',name),el('small','',lead.albumArtist || lead.artist))
    rail.append(b)
  }
  $('#hub').append(head,rail)
}
function home(ctx) {
  const {lib,go,open,liked,albumByTrack,recent,queue,history} = ctx
  const hub = $('#hub')
  const tiles = el('div','tiles')
  tiles.append(tile('Любимое',badge('heart'),()=>open('Любимое',liked,null,'liked')),
    tile('Моя волна',badge('wave'),()=>go('wave')))
  for (const p of lib.playlists.slice(0,6)) {
    tiles.append(tile(p.name,playlistImage(p,ctx),()=>open(p.name,[],p)))
  }
  if (lib.playlists.length < 6 && ctx.client) {
    for (const album of recent.slice(0,6-lib.playlists.length)) {
      tiles.append(tile(collectionName(album),ctx.art(album[0]),()=>open(collectionName(album),album,null,'album')))
    }
  }
  const continued=[], seen=new Set()
  function include(id) {
    const a=albumByTrack.get(id)
    if (a && !seen.has(a)) {seen.add(a);continued.push(a)}
  }
  include(queue.track?.id)
  for (const e of ctx.visits) if (e.type==='track' && continued.length<12) include(e.id)
  for (const e of history) {
    if (continued.length>=12) break
    include(e.trackId)
  }
  const title = el('h2','shelfTitle','Быстрый доступ')
  if (ctx.client) {
    const more = button('','right',()=>go('lists'),'icon')
    more.setAttribute('aria-label','Все плейлисты')
    title.append(more)
  }
  hub.append(title,tiles)
  shelf(ctx,'Недавно слушали',continued)
  shelf(ctx,'Недавно добавленное',recent,()=>go('albums'))

}
function media(ctx) {
  const {lib,open,liked,mediaView:view,setView}=ctx
  const hub=$('#hub'),filters=el('div','rail mediaFilters'),tools=el('div','mediaTools')
  const list=el('div','collections'+(view.grid?' grid':''))
  for (const [type,label] of [['playlist','Плейлисты'],['album','Альбомы'],['artist','Исполнители']]) {
    if (type==='playlist' && !ctx.client) continue
    const active=view.filter===type
    const chip=button(label,null,()=>setView({filter:active?null:type,mine:null,left:0}))
    chip.setAttribute('aria-pressed',String(active))
    filters.append(chip)
    if (type==='playlist' && active) for (const mine of [true,false]) {
      const owner=button(mine?'Мои':'Общие',null,()=>setView({mine:view.mine===mine?null:mine}))
      owner.setAttribute('aria-pressed',String(view.mine===mine))
      filters.append(owner)
    }
  }
  filters.append(button('Скачано','download',()=>open('Скачано на телефон',[],null,'offline')))
  if (ctx.client) filters.append(button('Мои загрузки','upload',()=>
    open('Мои загрузки',lib.tracks.filter(t=>t.uploader && t.uploader===ctx.identity))))
  const sort=button(sorts[view.sort] || sorts.recent,'sort',()=>{
    sheet('Сортировка',...Object.entries(sorts).map(([id,title])=>
      button(title,id===view.sort?'check':null,()=>{closeSheet();setView({sort:id})})))
  })
  sort.setAttribute('aria-label','Сортировка · '+sort.textContent)
  const toggle=button('',view.grid?'list':'grid',()=>setView({grid:!view.grid}),'icon')
  toggle.setAttribute('aria-label',view.grid?'Показать списком':'Показать сеткой')
  tools.append(sort,toggle)
  hub.append(filters,tools,list)
  filters.scrollLeft=view.left||0
  filters.addEventListener('scroll',()=>{view.left=filters.scrollLeft},{passive:true})
  function add(title,subtitle,art,action,type,id=title) {
    const item=button('',null,action,'link collection '+(type==='album'?'release':type))
    item.dataset.key=type+':'+id
    const labels=el('span','details')
    labels.append(el('b','',title),el('small','',subtitle))
    item.append(art,labels)
    list.append(item)
  }
  if (!view.filter) {
    add('Любимое','Плейлист · '+count(liked.length),badge('heart'),()=>open('Любимое',liked,null,'liked'),'pinned')
    add('Песни','Все треки · '+lib.tracks.length,badge('music'),()=>open('Песни',lib.tracks),'pinned')
  }
  // Keep the order and depth stable while returning from a detail screen.
  const items=view.items ??= collectionRows(ctx)
  if (!items.length && view.filter) hub.append(el('p','hint','В этой категории пока ничего нет.'))
  const more=button('Показать ещё',null,()=>append(),'textAction')
  hub.append(more)
  let end=0
  const observe=new IntersectionObserver(entries=>{
    if (entries.some(e=>e.isIntersecting) && !ctx.signal.aborted) append()
  },{rootMargin:'500px 0px'})
  ctx.signal.addEventListener('abort',()=>observe.disconnect(),{once:true})
  function append(amount=32) {
    observe.unobserve(more)
    const to=Math.min(end+amount,items.length)
    for (;end<to;end++) {
      const {name,type,tracks,playlist:p,id}=items[end]
      const lead=tracks?.[0]
      const author=p && (p.mine?ctx.userName:ctx.client?.people?.find(person=>person.identity===p.owner)?.name)
      const subtitle=p ? ['Плейлист',author,count(p.trackIds.length)].filter(Boolean).join(' · ')
        : type==='artist'?'Исполнитель · '+count(tracks.length):(view.grid?'':'Альбом · ')+(lead.albumArtist||lead.artist)
      add(name,subtitle,p?playlistImage(p,ctx):ctx.art(lead),()=>{
        if (!p) ctx.visit(type,id)
        open(name,tracks||[],p,type==='album'?'album':'all')
      },type,id)
    }
    view.loaded=end
    more.hidden=end>=items.length
    if (!more.hidden) observe.observe(more)
  }
  append(Math.max(32,view.loaded||0))
}
function waveTab(ctx) {
  const root = $('#hub')
  const player = ctx.queue
  const mix = button('','play',()=>ctx.startWave(),'wavePlay')
  const line = el('div','waveLine')
  line.append(icon('wave'))
  mix.append(line)
  const header = el('div','waveHeader')
  const tune = button('','tune',() => {
    sheet('Настроить волну',...['Всё сразу','Любимое','Незнакомое','Популярное'].map(title =>
      button(title,title===ctx.waveMode?'check':'wave',() => {ctx.setWave(title);closeSheet()})))
  },'icon')
  tune.setAttribute('aria-label','Настроить волну')
  header.append(el('h2','','Моя волна'),tune)
  const hints = {'Всё сразу':'Треки из библиотеки с учётом ваших любимых исполнителей.',
    'Любимое':'Песни из любимого в новом порядке.','Незнакомое':'Треки, которых ещё нет в вашей истории.',
    'Популярное':'Ваши самые прослушиваемые песни.'}
  root.append(header,mix,el('h2','waveTitle',ctx.waveMode),el('p','waveHint',hints[ctx.waveMode]))
  if (player.track) root.append(link(player.track.title,ctx.art(player.track),ctx.showPlayer))
  if (ctx.artists.length) {
    root.append(el('h2','waveTitle','По исполнителю'))
    const rail = el('div','rail performers')
    for (const artist of [...ctx.artists].sort((a,b)=>b.length-a.length).slice(0,24)) {
      const btn = button('',null,()=>ctx.play(shuffle(artist)),'album')
      btn.append(ctx.art(artist[0]),el('small','',artist[0].artist))
      rail.append(btn)
    }
    root.append(rail)
  }
}
function company(ctx) {
  const hub = $('#hub')
  const people = ctx.client?.people || []
  hub.append(el('p','hint','Что слушают друзья и что нового в библиотеке'))
  const listeners = el('div')
  hub.append(listeners)
  if (people.length) hub.append(el('h2','shelfTitle','Участники'))
  for (const p of people) {
    const uploads = ctx.lib.tracks.filter(t=>t.uploader === p.identity)
    const avatar = el('span','avatar',p.name[0]?.toUpperCase() || '•')
    hub.append(link(p.name,avatar,()=>ctx.open(p.name,uploads),count(uploads.length)))
  }
  if (!navigator.onLine || !ctx.client?.user) {
    listeners.append(el('p','hint','Для просмотра статусов подключитесь к библиотеке.'))
    return
  }
  listeners.append(el('p','hint','Обновляем статусы…'))
  ctx.client.presence({signal:ctx.signal}).then(rows=>{
    if (!listeners.isConnected) return
    listeners.replaceChildren(el('h2','shelfTitle','Сейчас слушают'))
    for (const p of rows) {
      const track = ctx.byId.get(p.id)
      if (track) listeners.append(link(track.title,ctx.art(track),()=>ctx.play([track]),p.name))
    }
    if (!rows.length) listeners.append(el('p','hint','Пока никто не слушает музыку.'))
  }).catch(()=>{listeners.textContent = 'Не удалось обновить статусы.'})
}
export function renderPage(page,ctx) {
  const hub = $('#hub')
  const {lib,open,artists,albums} = ctx
  if (page === 'home') home(ctx)
  if (page === 'media') media(ctx)
  if (page === 'wave') waveTab(ctx)
  if (page === 'company') company(ctx)
  if (page === 'lists') {
    for (const p of lib.playlists) hub.append(link(p.name,playlistImage(p,ctx),()=>open(p.name,[],p),p.trackIds.length))
    if (!lib.playlists.length) hub.append(el('p','hint','В библиотеке пока нет плейлистов.'))
  }
  if (page === 'albums' || page === 'artists') {
    const groups = page==='albums'?albums:artists
    const list = el('div',page==='artists'?'artists':'albums')
    let end = 0
    const more = button('Показать ещё',null,append,'textAction')
    function append() {
      const to = Math.min(end+60,groups.length)
      for (;end<to;end++) {
        const g = groups[end]
        const name = page==='albums'?collectionName(g):g[0].artist
        const media = ctx.art(g[0])
        if (page==='albums') {
          const btn = button('',null,()=>open(name,g,null,'album'),'album')
          btn.append(media,el('b','',name),el('small','',g[0].artist))
          list.append(btn)
        } else list.append(link(name,media,()=>open(name,g),g.length))
      }
      more.hidden = end>=groups.length
    }
    append()
    hub.append(list,more)
  }
}
