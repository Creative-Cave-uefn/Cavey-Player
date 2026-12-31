// Same four destinations, tile order and collection hierarchy as
// mobile_home.dart and mobile_hub.dart. All items point into the live catalog.
import {$,el,icon,button,shuffle,sheet,closeSheet,count} from './ui.js'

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
  const artists = groups(tracks, t => t.artist || 'Без исполнителя').sort((a,b) => a[0].artist.localeCompare(b[0].artist,'ru'))
  const albums = groups(tracks,t => t.albumKey || (t.album ? t.artist + '/' + t.album : t.id))
  const recent = [...albums].sort((a,b) => (b[0].addedAt||0)-(a[0].addedAt||0))
  return {artists,albums,recent}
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
  if (p.coverId && ctx.client?.user) {
    const node = badge('queue')
    ctx.client.playlistArt(p.id,false).then(blob => {
      if (blob && node.isConnected) ctx.place(node,blob)
    }).catch(() => {})
    return node
  }
  const tracks = p.trackIds.map(id=>ctx.byId.get(id)).filter(Boolean)
  const icons = Array.from(new Map(tracks.map(t=>[t.coverVersion || t.albumKey || t.id,t])).values())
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
    const b = button('',null,()=>ctx.open(name,album),'album')
    b.append(ctx.art(lead),el('b','',name),el('small','',lead.albumArtist || lead.artist))
    rail.append(b)
  }
  $('#hub').append(head,rail)
}
function home(ctx) {
  const {lib,go,open,liked,albums,recent,queue,history} = ctx
  const hub = $('#hub')
  const tiles = el('div','tiles')
  tiles.append(tile('Любимое',badge('heart'),()=>open('Любимое',liked,null,'liked')),
    tile('Моя волна',badge('wave'),()=>go('wave')))
  for (const p of lib.playlists.slice(0,6)) {
    tiles.append(tile(p.name,playlistImage(p,ctx),()=>open(p.name,[],p)))
  }
  if (lib.playlists.length < 6 && ctx.client) {
    for (const album of recent.slice(0,6-lib.playlists.length)) {
      tiles.append(tile(collectionName(album),ctx.art(album[0]),()=>open(collectionName(album),album)))
    }
  }
  const recentIds = new Set([queue.track?.id,...history.map(e=>e.trackId)])
  const albumByTrack = new Map()
  for (const album of albums) for (const t of album) albumByTrack.set(t.id,album)
  const continued = [...new Set([...recentIds].map(id=>albumByTrack.get(id)).filter(Boolean))]
  shelf(ctx,'Недавно слушали',continued)
  const title = el('h2','shelfTitle','Быстрый доступ')
  if (ctx.client) {
    const more = button('','right',()=>go('lists'),'icon')
    more.setAttribute('aria-label','Все плейлисты')
    title.append(more)
  }
  hub.append(title,tiles)
  shelf(ctx,'Недавно добавленное',recent,()=>go('albums'))

}
function media(ctx) {
  const {lib,go,open,artists,albums,liked,recent,available} = ctx
  const offline = lib.tracks.filter(available)
  const uploaded = lib.tracks.filter(t => t.uploader && t.uploader === ctx.client?.user?.identity)
  const root = $('#hub')
  if (ctx.client) root.append(link('Плейлисты','queue',()=>go('lists'),lib.playlists.length))
  root.append(
    link('Исполнители','mic',()=>go('artists'),artists.length),
    link('Альбомы','disc',()=>go('albums'),albums.length),
    link('Песни','music',()=>open('Песни',lib.tracks),lib.tracks.length),
    link('Любимое','heart',()=>open('Любимое',liked,null,'liked'),liked.length),
    link('Скачано на телефон','download',()=>open('Скачано на телефон',offline,null,'offline'),offline.length || '')
  )
  if (ctx.client) root.append(link('Мои загрузки','upload',()=>open('Мои загрузки',uploaded),uploaded.length))
  shelf(ctx,'Недавно добавленное',recent,()=>go('albums'))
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
          const btn = button('',null,()=>open(name,g),'album')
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
