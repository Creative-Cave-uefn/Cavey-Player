import {CaveyGateway} from './gateway.js'
import {catalogGroups,greeting,renderPage,playlistImage} from './mobile.js'
import {settings} from './settings.js'
import {Player} from './player.js'
import {motion} from './motion.js'
import {indexPreviews,hasPreview,savedArt,rememberArt,thumbnail} from './previews.js'
import {stopBackground} from './background.js'
import {mediaBridge} from './bridge.js'
import {openDB, read, write, getFile, dropFile, seal, unseal, cloudKeys, dropCloud,
  clearCloud, audioKey, imageKey} from './store.js'
import {$,el,icon,glyph,button,time,count,shuffle,blankArt,drawArt,initUI,
  notify,sheet,closeSheet} from './ui.js'

initUI()
const server = __GATEWAY__
const localLibrary = () => ({tracks:[],playlists:[],likes:[]})
let library = localLibrary(), visible = [], downloaded = new Set(), byId = new Map()
let account, mode, gateway, filter = 'all', pageSize = 60, pair = false, syncing = false
let view = 0, lastQueue, currentArt, lastTrack, scrubbing = false, painting = false
let importing = false, signingOut = false
let page = 'home', originTab = 'home', stack = [], selection, albums, waveMode = 'Всё сразу'
let historyRows = [], historySaved, historyPending, connecting, hubRequest = new AbortController()
let mediaView = {}, visits = [], wideAlbums = false
const artUrls = new Set()
const saves = new Set()
const observers = new Map()
const nearScreen = new Set()
const covers = new Map()
const loaders = new Map(), pendingArt = new Map()
let networkLoads = 0, cachedLoads = 0
const sw = navigator.serviceWorker
if (sw) sw.register('./sw.js',{scope:'./',updateViaCache:'none'}).catch(() =>
  notify('Не удалось подготовить приложение для офлайна.'))
const player = new Player({
  audio:$('#audio'),getBlob:audioBlob,bridge:mediaBridge(sw),onChange:drawPlayer,onError:notify,
  getArtwork:async (t,onPreview) => {
    const id=artKey(t)
    void quickArt(t,url=>onPreview({src:url,type:covers.get('small:'+id)?.type || ''}))
    const src = await cover(t)
    if (!src) return
    const entry=covers.get(id)
    if (!t.local && !available(t) && entry?.url===src) rememberArt(id,entry.blob,true)
    return {src,type:entry?.type || ''}
  },
  onSave:data => {
    if (!mode) return
    const action = mode === 'local' ? write('queue',data) : seal('queue',data)
    action.catch(() => {})
  }
})
const effects=motion({player,redraw:position,refresh:sync,cloud:()=>mode==='cloud',resume:pump})
const preferences=settings({
  player,effects,cloud:()=>mode==='cloud',account:()=>$('#profile').click(),
  downloads:()=>downloaded.size,showDownloads:()=>{closeSheet(); openList('Скачано на телефон',[],null,'offline')},
  changeTabs(){
    if (preferences.hidden(originTab)) go('home',true)
    else {syncTabs(); effects.tabs()}
  },
  changeCover(full){
    wideAlbums=full
    if (selection?.kind==='album') {
      $('#playlistHead').classList.toggle('wide',full && !!$('#banner img'))
      window.scrollTo(0,0)
    }
  }
})
let route,routeRect,oldIndex=-1
function visit(type,id) {
  if (!id || !mode) return
  visits = [{type,id,at:Date.now()},...visits.filter(v=>v.type!==type||v.id!==id).slice(0,79)]
  void (mode==='local'?write('visits',visits):seal('visits',visits)).catch(()=>{})
}
$('#audio').addEventListener('playing',()=>{
  if (player.active?.started && player.playing && !player.active.visited) {
    player.active.visited=true
    visit('track',player.track.id)
  }
})
function setView(changes) {
  Object.assign(mediaView,changes,{loaded:0,items:null})
  const {grid,sort,filter,mine}=mediaView
  void write('mediaView:'+mode,{grid,sort,filter,mine}).catch(()=>{})
  window.scrollTo(0,0)
  render()
}

function errorText(error) {
  if (error?.name === 'QuotaExceededError') return 'Недостаточно памяти. Удалите часть загрузок.'
  if (error?.name === 'OperationError') return 'Не удалось расшифровать данные на этом устройстве.'
  if (error?.name === 'AbortError') return 'Загрузка отменена.'
  return error?.message || 'Произошла ошибка.'
}
function status(text = '') {
  $('#sync').hidden = !text
  $('#sync').textContent = text
}
function showLogin(text = '') {
  mode = null
  $('#bar').hidden = true
  $('#splash').hidden = $('#library').hidden = true
  $('#login').hidden = false
  $('#loginError').textContent = text
  $('#loginError').hidden = !text
  read('tracks').then(tracks => {
    $('#local span').textContent = tracks?.length ? 'На устройстве · ' + count(tracks.length) : 'Музыка на устройстве'
  }).catch(() => {})
}
function loginType(isPair) {
  pair = isPair
  $('#byPassword').hidden = !pair
  $('#byPair').hidden = $('#pairInfo').hidden = pair
  $('#enter').textContent = pair ? 'Войти по коду' : 'Войти по паролю'
  $('#passwordFields').hidden = pair
  $('#pairFields').hidden = !pair
  $('#gatewayField').hidden = !!server
  for (const field of document.querySelectorAll('#passwordFields input')) {
    field.disabled = pair || (field.id === 'gateway' && !!server)
  }
  $('#pair').disabled = !pair
  $('#loginError').hidden = true
}
function client() {
  const turn = view
  return new CaveyGateway({server, onSession:async session => {
    if (view !== turn) return
    if (session) {
      account = session.user
      await seal('session',session)
    } else {
      await clearCloud()
      if (mode === 'cloud' && gateway && !signingOut) {
        leave()
        showLogin('Срок входа истёк. Подключите устройство ещё раз.')
      }
    }
  }})
}
$('#byPair').onclick = () => loginType(true)
$('#byPassword').onclick = () => loginType(false)
$('#eye').onclick = () => {
  const input = $('#password')
  const show = input.type === 'password'
  input.type = show ? 'text' : 'password'
  glyph($('#eye'),show ? 'hidden' : 'eye',show ? 'Скрыть пароль' : 'Показать пароль')
}
$('#keyInfo').onclick = () => sheet('Ключ библиотеки',
  el('p','', 'Скопируйте 64 символа из файла library.key. Ключ нужен для расшифровки музыки на этом устройстве. Сервер его не получает.'),
  button('Использовать QR-код','qr',() => { closeSheet(); loginType(true) }))
$('#scan').onclick = () => $('#photo').click()
$('#photo').onchange = async e => {
  const file = e.target.files[0]
  e.target.value = ''
  if (!file) return
  $('#scan').disabled = true
  try {
    $('#pair').value = await (await import('./qr.js')).readCode(file)
    notify('Код прочитан. Нажмите «Войти по коду».')
  } catch { notify('Не удалось распознать код. Снимите его крупнее или вставьте вручную.') }
  finally { $('#scan').disabled = false }
}
$('#credentials').onsubmit = async e => {
  e.preventDefault()
  const submit = $('#enter')
  if (submit.disabled) return
  for (const node of [submit,$('#byPair'),$('#byPassword'),$('#local')]) node.disabled = true
  submit.textContent = 'Подключаемся…'
  $('#loginError').hidden = true
  const instance = client()
  try {
    if (pair) await instance.pair($('#pair').value)
    else await instance.login({
      username:$('#username').value, password:$('#password').value,
      key:$('#key').value.trim(),server:server || $('#gateway').value.trim()
    })
    gateway = instance
    $('#credentials').reset()
    $('#password').type = 'password'
    glyph($('#eye'),'eye','Показать пароль')
    await enter('cloud')
  } catch (error) {
    $('#loginError').textContent = errorText(error)
    $('#loginError').hidden = false
  } finally {
    for (const node of [submit,$('#byPair'),$('#byPassword'),$('#local')]) node.disabled = false
    submit.textContent = pair ? 'Войти по коду' : 'Войти по паролю'
  }
}
$('#local').onclick = () => {
  $('#credentials').reset()
  enter('local').catch(error => showLogin(errorText(error)))
}
async function enter(type) {
  mode = type
  await write('mode',type)
  const local = type === 'local'
  filter = 'all'
  $('#search').value = ''
  $('#offline').hidden = navigator.onLine || local
  $('#splash').hidden = $('#login').hidden = true
  $('#library').hidden = $('#bar').hidden = false
  page = originTab = 'home'
  stack = []
  selection = null
  const [wave,media,rows,keys,data,queue,seen,albumStyle,look,auto] = await Promise.all([
    read('wave'),read('mediaView:'+mode),local ? null : unseal('history').catch(()=>null),
    local ? read('likes') : cloudKeys(),local ? read('tracks') : unseal('library'),
    local ? read('queue') : unseal('queue'),local ? read('visits') : unseal('visits').catch(()=>null),
    read('albumStyle'),read('playerLook'),local ? false : unseal('autoLiked').catch(()=>false)
  ])
  waveMode = wave || 'Всё сразу'
  preferences.load(albumStyle,look,auto)
  mediaView = {sort:media?.sort || 'recent', grid:!!media?.grid,filter:media?.filter,mine:media?.mine}
  visits = seen || []
  historySaved = rows?.rows ? rows : null
  historyRows = historySaved?.rows || rows || []
  $('#profile').replaceChildren(local ? icon('user') : (account.name || account.username).slice(0,1).toUpperCase())
  glyph($('#refresh'),'download','Добавить музыку')
  if (local) {
    library = {...localLibrary(), tracks:data || [], likes:keys || []}
  } else {
    downloaded = new Set(keys.filter(key => key.startsWith('audio-')))
    indexPreviews(keys)
    library = data || localLibrary()
  }
  lastQueue = queue
  status()
  if (!local) void sync()
  showLibrary()
  effects.launch()
}
function leave() {
  view++
  mode = null
  void write('mode',null)
  gateway = account = lastQueue = null
  syncing = false
  $('#refresh').disabled = false
  preferences.cancelTimer()
  player.clear()
  $('#sheet').close()
  effects.leave()
  stopBackground()
  $('#options').replaceChildren()
  resetHub()
  historyRows = []
  historySaved = historyPending = connecting = null
  indexPreviews()
  visits = []
  $('#songs').replaceChildren()
  releaseCovers()
  visible = []
  downloaded.clear()
  byId.clear()
  library = localLibrary()
  window.scrollTo(0,0)
}
async function sync() {
  if (syncing || mode !== 'cloud') return
  if (!navigator.onLine) { status('Без сети доступны сохранённые треки.'); return }
  syncing = true
  const turn = view
  const cold = !library.tracks.length
  if (cold) status('Подключаемся к библиотеке…')
  try {
    if (!gateway.user) {
      const instance = gateway
      connecting = unseal('session').then(session=>instance.restore(session))
      await connecting
    }
    if (turn !== view) return
    const data = await gateway.library({force:true,previous:library,onProgress:({phase,loaded,total}) => {
      if (turn !== view || !cold) return
      status(phase === 'journal' ? 'Обновляем библиотеку · ' + loaded + ' из ' + total : 'Загружаем медиатеку…')
    }})
    if (turn !== view) return
    status()
    if (library === data) {
      if (page==='company') render()
      void loadHistory()
      return
    }
    library = data
    showLibrary()
    await seal('library',library)
    if (turn === view) void loadHistory()
    if (turn !== view) return
    const stored = (await cloudKeys()).filter(key=>/^(audio|cover|banner)-/.test(key))
    if (!stored.length) return
    const valid = new Set()
    for (const t of data.tracks) if (available(t)) {
      valid.add(audioKey(t))
      valid.add(imageKey(t))
    }
    for (const p of data.playlists) if (p.bannerId) valid.add('banner-' + p.bannerId)
    for (const key of stored) {
      if (turn !== view) return
      if (!valid.has(key)) {
        await dropCloud(key)
        downloaded.delete(key)
      }
    }
  } catch (e) {
    if (turn !== view) return
    if (e.code === 'invalid_session' || e.code === 'server_mismatch' || (e.code === 'library_not_found' && !library.version)) {
      leave()
      await clearCloud()
      showLogin(errorText(e))
    } else status(errorText(e))
  } finally {
    if (turn === view) {
      connecting = null
      syncing = false
      $('#refresh').disabled = false
      $('#empty').hidden = !!visible.length || page !== 'songs' && page !== 'find' && !!library.tracks.length
    }
  }
}
function showLibrary() {
  mediaView.items=null
  if (mode==='local') library.tracks.forEach((t,i)=>{t.addedAt=i+1})
  byId = new Map(library.tracks.map(t => [t.id,t]))
  albums = catalogGroups(library.tracks)
  if (lastQueue && !player.track && byId.has(lastQueue.ids[lastQueue.index])) {
    const {ids,index,offset,repeat} = lastQueue
    const queue = ids.map(id => byId.get(id)).filter(Boolean)
    const current = byId.get(ids[index])
    // Do not fetch a cloud audio file merely by opening the application.
    if (available(current)) {
      player.setQueue(queue,ids.slice(0,index).filter(id => byId.has(id)).length,{play:false,offset,repeat})
    } else {
      restorePending(queue,current,offset,repeat)
    }
    lastQueue = null
  }
  render()
}
function restorePending(queue,current,offset,repeat) {
  player.queue = queue
  player.index = queue.indexOf(current)
  player.repeat = repeat
  player.savedOffset = offset
  drawPlayer('state')
}
function playPause() {
  if (player.track && !player.active) player.select(player.index,true,player.savedOffset || 0)
  else player.toggle()
}
function available(track) { return track.local || downloaded.has(audioKey(track)) }
async function audioBlob(t,signal) {
  if (t.local) return getFile(t.id)
  if (available(t)) {
    const file = await unseal(audioKey(t))
    if (file) return file
  }
  if (!navigator.onLine) throw new Error('Для этого трека нужен интернет.')
  if (connecting) await connecting
  signal?.throwIfAborted()
  if (!gateway?.user) throw new Error('Дождитесь подключения к библиотеке.')
  return gateway.audio(t,{signal,priority:'high'})
}
function search(reset = true) {
  const playlist = library.playlists.find(p => 'list-' + p.id === filter)
  const query = $('#songFilter').hidden ? '' : $('#search').value.trim().toLowerCase()
  const filters = playlist ? selection?.tags || [] : []
  const ids = filter === 'liked' ? library.likes : playlist?.trackIds
  const list = ids ? ids.map(id => byId.get(id)).filter(Boolean) : selection?.ids ? selection.ids.map(id=>byId.get(id)).filter(Boolean) : library.tracks
  const terms = query.split(/\s+/).filter(Boolean)
  const tags = terms.filter(word=>/^-?#/.test(word)).map(word=>({
    exclude:word.startsWith('-'), names:word.replace(/^-?#/,'').split('|').map(part=>part.replace(/^#/,''))}))
  const words = terms.filter(word=>!/^(-?)#/.test(word))
  visible = list.filter(t => {
    if (filter==='offline' && !available(t)) return false
    if (!filters.every(tag=>t.tags?.includes(tag))) return false
    if (!tags.every(tag=>tag.exclude !== (t.tags||[]).some(name=>tag.names.includes(name.toLowerCase())))) return false
    if (!words.length) return true
    const text = [t.title,t.artist,t.album].join(' ').toLowerCase().replaceAll('ё','е')
    return words.every(word=>text.includes(word.replaceAll('ё','е')))
  })
  $('#clearSearch').hidden = !$('#search').value
  if (filter.startsWith('list-') && listSort !== 'default') {
    visible.sort((a,b) => listSort === 'duration' ? (b.durationMs || 0)-(a.durationMs || 0)
      : String(a[listSort] || '').localeCompare(String(b[listSort] || ''),'ru'))
  }
  if (reset) pageSize = 60
  $('#count').textContent = count(visible.length) + (mode === 'local' ? ' на устройстве' : '')
  $('#listCount').hidden = !filters.length
  $('#listCount').textContent = [...filters.map(tag=>'#'+tag),count(visible.length)].join(' · ')
  $('#mix').disabled = $('#playList').disabled = !visible.length
  $('#empty').hidden = !!visible.length || syncing
  const localEmpty = mode === 'local' && !library.tracks.length
  $('#empty h2').textContent = localEmpty ? 'Музыка с устройства' : query ? 'Ничего не найдено' :
    filter === 'offline' ? 'Загрузок пока нет' : 'Здесь пока пусто'
  $('#empty p').textContent = localEmpty ? 'Выберите музыку в «Файлах». Она останется на этом устройстве.' :
    query ? 'Попробуйте другое название или имя.' : filter === 'offline' ? 'Нажмите «Скачать» в меню трека.' : ''
  $('#addFiles').hidden = !localEmpty
  resetRows($('#songs'))
  more(0)
}
function more(start) {
  const selection = visible
  for (let i=start;i<Math.min(visible.length,pageSize);i++) {
    $('#songs').append(row(visible[i], () => {
      const t = selection[i]
      if (player.track?.id === t.id) return showPlayer()
      const queue = navigator.onLine ? selection : selection.filter(available)
      if (!queue.includes(t)) return notify('Для этого трека нужен интернет.')
      player.setQueue(queue,queue.indexOf(t))
    }))
  }
  $('#more').hidden = pageSize >= visible.length
}
$('#playList').onclick = () => playTracks(visible)
$('#search').oninput = () => search()
$('#clearSearch').onclick = () => {
  $('#search').value=''
  search()
  $('#search').focus()
}
$('#more').onclick = () => { const start=pageSize; pageSize+=60; more(start) }
$('#mix').onclick = () => {
  const queue = shuffle(navigator.onLine ? visible : visible.filter(available))
  if (!queue.length) return notify('Сначала скачайте музыку для офлайна.')
  player.setQueue(queue)
}

function makeArt(t) {
  const art = el('span','art')
  blankArt(art,t)
  if (t.hasCover) {observers.set(art,t);observer.observe(art)}
  return art
}
function row(t,play,options = true,note = '') {
  const box = el('div','row')
  box.dataset.id = t.id
  box.classList.toggle('chosen',t.id === player.track?.id)
  const art = makeArt(t)
  const details = el('span','details')
  const by = el('small','',note || t.artist)
  if (!t.local && available(t)) by.prepend(icon('saved'))
  details.append(el('b','',t.title),by)
  const pick = button('',null,play)
  pick.append(art,details)
  if (t.durationMs) pick.append(el('span','duration',time(t.durationMs/1000)))
  box.append(pick)
  if (options) {
    const more = button('','more',() => trackMenu(t),'icon')
    more.setAttribute('aria-label','Ещё · ' + t.title)
    box.append(more)
  }
  return box
}
const observer = new IntersectionObserver(entries => {
  for (const {target,isIntersecting,boundingClientRect:bounds} of entries) {
    if (!observers.has(target)) continue
    if (isIntersecting) {
      nearScreen.add(target)
      queueArt(target,observers.get(target),bounds.bottom>=0 && bounds.top<=innerHeight && bounds.left<=innerWidth && bounds.right>=0)
    } else {
      nearScreen.delete(target)
      target.querySelector('img')?.remove()
      loaders.delete(target)
    }
  }
  pump()
},{rootMargin:'280px 80px'})
function resetRows(container) {
  for (const node of container.querySelectorAll('.art')) {
    observer.unobserve(node)
    observers.delete(node)
    nearScreen.delete(node)
    loaders.delete(node)
  }
  container.replaceChildren()
}
function releaseCovers() {
  observer.disconnect()
  observers.clear()
  nearScreen.clear()
  loaders.clear()
  pendingArt.clear()
  for (const entry of covers.values()) {
    entry.controller.abort()
    if (entry.url) URL.revokeObjectURL(entry.url)
  }
  covers.clear()
}
async function artBlob(t,signal,priority='high') {
  if (t.local) return getFile('cover-' + t.id)
  if (!t.playlist && available(t)) {
    const saved = await unseal(imageKey(t))
    if (saved) return saved
  }
  const id=artKey(t)
  if (hasPreview(id,true)) {
    const saved=await savedArt(id,signal,true)
    if (saved) return saved
  }
  if (connecting) await connecting
  signal?.throwIfAborted()
  if (!gateway?.user || !navigator.onLine) return null
  return t.playlist ? gateway.playlistArt(t.playlist,false,{signal,priority}) : gateway.cover(t,{signal,priority})
}
function artKey(t) { return !t.local && t.coverVersion ? 'album-art:' + t.coverVersion : imageKey(t) }
// A memory hit can paint in the same event as the title. Disk thumbnails
// can race the original without starting another network request.
function quickArt(t,show) {
  const id=artKey(t), small=covers.get('small:'+id)
  if (covers.get(id)?.url) return
  if (small?.url) return show(small.url)
  if (small || hasPreview(id)) return cover(t,true).then(url=>{
    if (url && !covers.get(id)?.url) show(url)
  })
}
async function previewBlob(t,signal) {
  const id=artKey(t)
  if (!t.local && hasPreview(id)) {
    const cached=await savedArt(id,signal)
    if (signal.aborted || cached) return cached
  }
  const full=await cover(t,false,'low')
  if (!full || signal.aborted) return
  const blob=covers.get(id)?.blob
  if (!blob) return
  const preview=await thumbnail(blob,signal)
  if (!t.local && !signal.aborted) rememberArt(id,preview)
  return preview
}
function cover(t,small=false,priority='high') {
  const key = (small?'small:':'')+artKey(t)
  if (covers.has(key)) {
    const hit=covers.get(key)
    covers.delete(key)
    covers.set(key,hit)
    return hit.promise
  }
  const entry = {controller:new AbortController()}
  covers.set(key,entry)
  entry.promise = (small ? previewBlob : artBlob)(t,entry.controller.signal,priority).then(blob => {
    if (blob && !entry.controller.signal.aborted) {
      entry.type = blob.type
      if (!small) entry.blob = blob
      entry.url = URL.createObjectURL(blob)
      return entry.url
    }
  }).catch(() => null).finally(() => {
    if (!entry.url && covers.get(key) === entry) covers.delete(key)
    const limit=small?72:10
    let size=0
    for (const [id,item] of covers) if(item.url && id.startsWith('small:')===small) size++
    if (size > limit) {
      for (const [id,item] of covers) {
        const base=small?id.slice(6):id
        if (id.startsWith('small:')!==small || !item.url || id === key || base === currentArt ||
            (player.track && base === artKey(player.track)) ||
            (player.staged && base === artKey(player.staged.track))) continue
        URL.revokeObjectURL(item.url)
        covers.delete(id)
        break
      }
    }
  })
  return entry.promise
}
function putPreview(node,url) {
  if (url && node.isConnected && nearScreen.has(node) && !node.querySelector('img')) drawArt(node,url)
}
function queueArt(node,t,visible=true) {
  const id=artKey(t),url=covers.get('small:'+id)?.url
  if (url) return putPreview(node,url)
  loaders.set(node,{id,t,visible})
}
// A mosaic or an album with repeated artwork occupies one slot. Slow
// requests never block the encrypted disk cache, including on a long fling.
function pump() {
  if (document.hidden || !loaders.size) return
  const playerOpen=$('#now').open
  for (const priority of [true,false]) for (const [node,{id,t,visible}] of loaders) {
    if (priority!==visible) continue
    if (!nearScreen.has(node) || !node.isConnected) {loaders.delete(node);continue}
    if (playerOpen && !node.closest('#sheet')) continue
    const url=covers.get('small:'+id)?.url
    if (url) { loaders.delete(node);putPreview(node,url);continue }
    const group=pendingArt.get(id)
    if (group) { loaders.delete(node);group.add(node);continue }
    const fast=t.local || available(t) || hasPreview(id) || hasPreview(id,true) || !!covers.get(id)?.url
    if (fast ? cachedLoads>=10 : networkLoads>=(visible?6:3)) continue
    if (fast) cachedLoads++
    else networkLoads++
    const targets=new Set([node])
    pendingArt.set(id,targets)
    loaders.delete(node)
    cover(t,true).then(url=>{
      for (const target of targets) putPreview(target,url)
    }).finally(()=>{
      if (pendingArt.get(id)===targets) pendingArt.delete(id)
      if (fast) cachedLoads--
      else networkLoads--
      pump()
    })
  }
}
document.addEventListener('visibilitychange',pump)
function trackMenu(track) {
  const opts = [button('Слушать','play',() => {
    closeSheet()
    player.setQueue([track])
  }),button('Добавить в очередь','later',() => {
    closeSheet()
    if (!player.track) player.setQueue([track],0,{play:false})
    else {
      player.queue.push(track)
      player.prepare()
      player.save()
      player.notify()
    }
    notify('В очереди · ' + track.title)
  })]
  if (track.local) {
    opts.push(button('Удалить с устройства','trash',() => {
      sheet('Удалить трек?',el('p','', 'Копия «' + track.title + '» исчезнет из Cavey. Исходный файл останется на устройстве.'),
        button('Удалить','trash',async () => {
          closeSheet()
          if (player.queue.includes(track)) {
            const remaining = player.queue.filter(t => t.id !== track.id)
            const pos = player.queue.slice(0,player.index).filter(t => t.id !== track.id).length
            const playing = player.playing
            const offset = player.track.id === track.id ? 0 : player.time
            if (remaining.length) player.setQueue(remaining,Math.min(pos,remaining.length-1),{play:playing,offset})
            else {player.clear(); await write('queue',null)}
          }
          library.tracks = library.tracks.filter(t => t.id !== track.id)
          await write('tracks',library.tracks)
          library.likes = library.likes.filter(id=>id!==track.id)
          await write('likes',library.likes)
          await dropFile(track.id)
          await dropFile('cover-' + track.id)
          showLibrary()
        },'danger'))
    },'danger'))
  } else opts.push(button(available(track) ? 'Удалить загрузку' : 'Скачать для офлайна',
    available(track) ? 'trash' : 'download',() => { closeSheet(); void download(track) }))
  opts.splice(1,0,button(library.likes.includes(track.id)?'Убрать из любимого':'В любимое','heart',()=>{closeSheet();void likeTrack(track)}))
  if ($('#now').open) opts.splice(2,0,button('Настроить плеер','tune',()=>preferences.showPlayer(()=>trackMenu(track))))
  sheet(track.title,el('p','',[track.artist,track.album,track.year].filter(Boolean).join(' · ')),...opts)
}
async function download(t) {
  const key = audioKey(t), turn = view
  if (saves.has(key)) return
  saves.add(key)
  drawPlayer('state')
  try {
    if (downloaded.has(key)) {
      await dropCloud(key)
      await dropCloud(imageKey(t))
      downloaded.delete(key)
      notify('Загрузка удалена')
    } else {
      if (!navigator.onLine && t.id !== player.track?.id) throw new Error('Для загрузки нужен интернет.')
      notify('Скачиваем «' + t.title + '»…')
      const pending = [player.active,player.staged].find(job => job?.track.id === t.id && !job.failed)
      const blob = pending ? await pending.promise : await gateway.audio(t)
      if (turn !== view) return
      await seal(key,blob)
      if (turn !== view) return
      downloaded.add(key)
      if (t.hasCover) {
        const image = covers.get(artKey(t))?.blob || await artBlob(t).catch(() => null)
        if (image && turn === view) await seal(imageKey(t),image).catch(() => {})
      }
      if (turn === view) notify('Сохранено на устройстве')
    }
    if (turn === view) render(false)
  } catch (e) { if (turn === view) notify(errorText(e)) }
  finally { saves.delete(key); drawPlayer('state') }
}
$('#save').onclick = () => download(player.track)
$('#addFiles').onclick = () => $('#files').click()
$('#refresh').onclick = () => {
  if (mode === 'local') return $('#files').click()
  sheet('Музыка',button('Скачано на телефон','download',() => {
    closeSheet();openList('Скачано на телефон',[],null,'offline')
  }),button('Обновить библиотеку','refresh',() => {closeSheet();void sync()}))
}
$('#files').onchange = async e => {
  const files = Array.from(e.target.files)
  e.target.value = ''
  if (!files.length || importing || mode !== 'local') return
  importing = true
  const turn = view
  $('#refresh').disabled = $('#addFiles').disabled = true
  try {
    const {addFile} = await import('./import.js')
    let index = 0
    for (const file of files) {
      if (turn !== view) break
      status('Добавляем музыку · ' + (++index) + ' из ' + files.length)
      await addFile(file,library.tracks)
    }
  } catch (e) {notify(errorText(e))}
  finally {
    importing = false
    $('#refresh').disabled = $('#addFiles').disabled = false
    if (turn === view) {
      status()
      $('#search').value = ''
      showLibrary()
      openList('Песни',library.tracks)
    }
  }
}
async function historyView() {
  const text = el('p','','Загружаем историю…')
  sheet('История',text)
  try {
    if (!historyRows.length && navigator.onLine && gateway?.user) await loadHistory()
    const events = historyRows
    if (!text.isConnected) return
    if (!events?.length) {text.textContent = 'Нет сохранённой истории.'; return}
    let day = ''
    const list = events.filter(event => byId.has(event.trackId)).sort((a,b) => b.at - a.at)
    const container = $('#options')
    container.replaceChildren()
    let shown = 0
    const more = button('Показать ещё',null,() => render(),'textAction')
    function render() {
      more.remove()
      for (const item of list.slice(shown,shown+50)) {
        const t = byId.get(item.trackId)
        if (day !== item.day) {
          day = item.day
          container.append(el('p','',day.split('-').reverse().join('.')))
        }
        container.append(row(t,() => {closeSheet(); player.setQueue([t])},false,
          t.artist + (item.plays ? ' · ×' + item.plays : '')))
      }
      shown += 50
      if (shown < list.length) container.append(more)
    }
    render()
  } catch (e) { text.textContent = errorText(e) }
}
function albumStyleOption(){
  const choose = (label,wide) => {
    const option = button(label,wideAlbums===wide?'check':wide?'photos':'disc',()=>{
      preferences.cover(wide)
      closeSheet()
    })
    option.setAttribute('aria-pressed',String(wideAlbums===wide))
    return option
  }
  return button('Обложки альбомов','photos',()=>sheet('Обложки альбомов',
    choose('Квадрат по центру',false),choose('На всю шапку',true)))
}
$('#profile').onclick = () => {
  if (mode === 'local') {
    sheet('На устройстве',el('p','','Cavey 853 · Файлы останутся на этом устройстве после выхода.'),
      button('Настройки','settings',preferences.root),
      button('Добавить файлы','plus',() => { closeSheet(); $('#files').click() }),
      button('Вернуться ко входу','logout',() => {leave(); showLogin()}))
  } else {
    sheet(account.name || account.username,
      el('p','',account.username + ' · ' + count(library.tracks.length) + ' · Cavey 853'),
      button('Настройки','settings',preferences.root),
      button('История прослушиваний','history',historyView),
      button('Загрузки','download',() => {closeSheet(); openList('Скачано на телефон',[],null,'offline')}),
      button('Выйти из Cavey','logout',() => {
        sheet('Выйти из Cavey?',el('p','','Загрузки этой библиотеки будут удалены с устройства. Оригиналы останутся на Диске.'),
          button('Выйти','logout',async () => {
            signingOut = true
            try { await gateway.logout() } catch {await clearCloud()}
            finally {signingOut = false; leave(); showLogin()}
          },'danger'))
      },'danger'))
  }
}
$('#close').onclick = closeSheet
$('#sheet').onclose = () => {if (!$('#sheet').open) resetRows($('#options'))}
$('#sheet').onclick = e => {
  if (e.target === $('#sheet') && e.clientY < e.target.getBoundingClientRect().top) closeSheet()
}

function showArtwork(track) {
  const valid=()=>player.track===track && lastTrack===track
  const nodes=[$('#hero'),$('#expand .art')]
  let best
  function display(url) {
    if (!url || !valid() || best===url) return
    best=url
    for (const node of nodes) {
      const image=drawArt(node,url)
      // Keep the preview in place until the original has decoded.
      image.onload=()=>{
        if (!valid() || url!==best) return
        for (const other of node.querySelectorAll('img')) if(other!==image) other.remove()
      }
    }
  }
  const id=artKey(track),hit=covers.get(id)?.url
  if (hit) display(hit)
  else void quickArt(track,display)
  void cover(track).then(url=>{
    if (!valid()) return
    display(url)
    effects.afterTrack(url || best || '')
  })
}
function position() {
  if (scrubbing || !player.track) return
  const t = player.active ? player.time : player.savedOffset || 0
  const d = player.duration || 0
  const progress = d ? Math.min(1,t/d) : 0
  $('.progress').style.transform='scaleX('+progress+')'
  if (!$('#now').open) return
  const seek=$('#seek'),at=$('#time'),left=$('#length')
  if (Number(seek.max)!==(d||1)) seek.max = d || 1
  const disabled=!d || !player.active
  if (seek.disabled!==disabled) seek.disabled=disabled
  seek.value = t
  $('.railTrack span').style.transform='translate3d('+((progress-1)*100)+'%,0,0)'
  const current=time(t),remaining='−' + time(d-t)
  if (at.textContent!==current) at.textContent=current
  if (left.textContent!==remaining) left.textContent=remaining
}
function drawPlayer(kind) {
  if (kind === 'time') return position()
  if (document.hidden) {
    // Metadata still belongs to the playing track when iOS hides the page.
    if (!painting) {
      painting = true
      document.addEventListener('visibilitychange',() => {
        painting = false
        drawPlayer('state')
      },{once:true})
    }
    return
  }
  const t = player.track
  const first=$('#dock').hidden && !!t
  $('#dock').hidden = !t
  if(first&&!matchMedia('(prefers-reduced-motion: reduce)').matches)
    $('.mini').animate([{opacity:0,transform:'translateY(12px) scale(.93)'},{opacity:1,transform:'none'}],{duration:270,easing:'ease-out'})
  if (lastTrack !== t) {
    if(lastTrack && t)effects.beforeTrack(player.index<oldIndex?-1:1)
    oldIndex=player.index
    lastTrack = t
    scrubbing=false
    const reuseArt=t?.hasCover && currentArt===artKey(t) && $('#hero img') && $('#expand .art img')
    currentArt = t && artKey(t)
    for (const node of document.querySelectorAll('#songs .row')) node.classList.toggle('chosen',node.dataset.id === t?.id)
    for (const node of document.querySelectorAll('#expand b,#nowText h2')) node.textContent = t?.title || ''
    for (const node of document.querySelectorAll('#expand small,#nowText p')) node.textContent = t?.artist || ''
    if (!reuseArt) for (const node of [$('#hero'),$('#expand .art')]) {
      if (t) $('#now').style.setProperty('--tone',blankArt(node,t))
      else node.replaceChildren()
    }
    if (!t?.hasCover) effects.afterTrack('')
    else if (!reuseArt) showArtwork(t)
  }
  if (!t) { effects.change(null,false);return }
  position()
  const active = player.playing || player.want
  for (const node of [$('#toggle'),$('#miniToggle')]) glyph(node,active ? 'pause':'play',active ? 'Пауза':'Слушать')
  effects.change(t,active)
  $('#next').disabled = $('#miniNext').disabled = player.upcoming < 0
  $('#shuffle').disabled = player.queue.length - player.index < 3
  $('#save').style.visibility = t.local ? 'hidden':'visible'
  const liked = library.likes.includes(t.id)
  $('#like').setAttribute('aria-pressed',String(liked))
  $('#like').setAttribute('aria-label',liked?'Убрать из любимого':'В любимое')
  $('#save').disabled = saves.has(audioKey(t))
  $('#save').setAttribute('aria-pressed',String(available(t)))
  glyph($('#save'),available(t) ? 'saved':'download',available(t) ? 'Удалить загрузку':'Скачать для офлайна')
  $('#repeat').setAttribute('aria-pressed',String(player.repeat !== 'off'))
  glyph($('#repeat'),player.repeat === 'one' ? 'one':'repeat',
    {one:'Повтор трека',all:'Повтор очереди',off:'Повтор выключен'}[player.repeat])
  $('#ready').textContent = player.loading ? 'Загрузка трека…' :
    player.repeat === 'one' ? 'Повтор трека' : player.upcoming < 0 ? 'Последний трек в очереди' :
    player.staged?.ready ? 'Далее · ' + player.staged.track.title : player.staged ? 'Готовим следующий трек…' :
    'В очереди · ' + count(player.queue.length)
}
function showPlayer() {
  effects.open()
}
$('#collapse').onclick = effects.close
$('#expand').onclick = showPlayer
$('#toggle').onclick = $('#miniToggle').onclick = playPause
$('#hero').onclick = playPause
$('#hero').onkeydown = event => {
  if(event.key==='Enter'||event.key===' '){event.preventDefault();playPause()}
}
$('#prev').onclick = () => player.previous()
$('#miniNext').onclick = $('#next').onclick = () => player.next()
$('#repeat').onclick = () => player.toggleRepeat()
$('#shuffle').onclick = () => {
  const pos = player.index + 1
  player.queue = [...player.queue.slice(0,pos),...shuffle(player.queue.slice(pos))]
  player.prepare()
  player.save()
  player.notify()
  notify('Очередь перемешана')
}
const seek=$('#seek')
seek.oninput = () => {
  scrubbing = true
  const t=Number(seek.value)
  $('.railTrack span').style.transform='translate3d('+((t/seek.max-1)*100)+'%,0,0)'
  $('#time').textContent = time(t)
  $('#length').textContent = '−'+time(seek.max-t)
}
seek.onchange = () => {scrubbing = false; player.seek(Number(seek.value))}
seek.onpointercancel = () => {scrubbing = false;position()}
$('#queue').onclick = () => {
  sheet('Очередь')
  const container = $('#options')
  const tracks = player.queue
  let start = Math.max(0,player.index-5)
  let end = start
  const before = button('Предыдущие треки',null,() => {
    before.remove()
    const first = Math.max(0,start-50)
    for (let i=start-1;i>=first;i--) container.prepend(item(i))
    start = first
    if (start) container.prepend(before)
  })
  const after = button('Показать ещё',null,append)
  function item(i) {
    return row(tracks[i],() => {closeSheet(); player.select(i)},false)
  }
  function append() {
    after.remove()
    const to = Math.min(end+50,tracks.length)
    for (;end<to;end++) container.append(item(end))
    if (end < tracks.length) container.append(after)
  }
  if (start) container.append(before)
  append()
  container.querySelector('.chosen')?.scrollIntoView({block:'center'})
}
window.addEventListener('offline',() => {
  if (mode === 'cloud') $('#offline').hidden = false
})
window.addEventListener('online',() => {
  $('#offline').hidden = true
  if (mode === 'cloud') {
    void sync()
    if (player.track?.hasCover && !covers.get(artKey(player.track))?.url) showArtwork(player.track)
    for (const node of nearScreen) if (!node.querySelector('img')) queueArt(node,observers.get(node))
    pump()
  }
})
async function init() {
  // The public build gets the Apps Script address from the desktop pairing code.
  loginType(!server)
  if (navigator.standalone === false && !matchMedia('(display-mode: standalone)').matches) {
    $('#welcome').textContent = 'Для установки нажмите «Поделиться» → «На экран Домой». Войдите через значок Cavey.'
  }
  if (!window.isSecureContext || !crypto.subtle) throw new Error('Для входа нужен защищённый адрес HTTPS.')
  await openDB()
  const stored = await unseal('session')
  if (stored) {
    account = stored.user
    gateway = client()
    await enter('cloud')
  } else if (await read('mode') === 'local') await enter('local')
  else showLogin()
}
init().catch(e => showLogin(errorText(e)))

function resetHub() {
  hubRequest.abort()
  hubRequest = new AbortController()
  for (const url of artUrls) URL.revokeObjectURL(url)
  artUrls.clear()
  resetRows($('#hub'))
  resetRows($('#banner'))
  $('#playlistHead').hidden = true
  $('#playlistHead').classList.remove('wide')
  $('#albumArtist').hidden = true
}
function place(node,blob) {
  const url = URL.createObjectURL(blob)
  artUrls.add(url)
  drawArt(node,url)
}
function navigate(id,root = false) {
  if (id==='media' && root) {mediaView.loaded=0;mediaView.items=null}
  route=root?'tab':'push'
  routeRect=effects.source()
  effects.ambient.collection()
  if (root) { stack=[]; originTab=id }
  else stack.push({page,selection,filter,scroll:window.scrollY,query:$('#search').value,rect:routeRect})
  selection = null
  filter = 'all'
  page = id
  $('#search').value = ''
  window.scrollTo(0,0)
}
function go(id,root=false) {
  navigate(id,root)
  render()
  if (id === 'find') $('#search').focus()
}
function openList(name,tracks,p=null,kind='all') {
  if (p) visit('playlist',p.id)
  listSort = 'default'
  navigate('songs')
  selection = {name,kind,ids:p || kind==='offline' || kind==='liked' ? null : tracks.map(t=>t.id)}
  filter = p ? 'list-' + p.id : kind==='album' ? 'all' : kind
  render()
}
function back() {
  if (!stack.length) return go(originTab,true)
  const previous = stack.at(-1)
  effects.returnTo(previous.rect,()=>{
    if (previous!==stack.at(-1)) return
    stack.pop()
    route='pop'
    routeRect=previous.rect
    effects.ambient.collection()
    ;({page,selection,filter} = previous)
    $('#search').value = previous.query
    render()
    window.scrollTo(0,previous.scroll)
  })
}
function playTracks(tracks) {
  const list = navigator.onLine ? tracks : tracks.filter(available)
  if (!list.length) return notify(navigator.onLine?'В подборке пока нет треков.':'Сначала скачайте музыку для офлайна.')
  player.setQueue(list)
}
function startWave() {
  const songs = library.tracks
  const metrics = new Map()
  for (const e of historyRows) metrics.set(e.trackId,(metrics.get(e.trackId)||0)+e.plays)
  const favorites = library.likes.map(id=>byId.get(id)).filter(Boolean)
  const artists = new Set(favorites.map(t=>t.artist))
  let list
  if (waveMode === 'Любимое') list = shuffle(favorites)
  else if (waveMode === 'Незнакомое') list = shuffle(songs.filter(t=>!metrics.has(t.id)))
  else if (waveMode === 'Популярное') list = shuffle(songs).sort((a,b)=>(metrics.get(b.id)||0)-(metrics.get(a.id)||0))
  else {
    const pool = shuffle(songs)
    const close = pool.filter(t=>artists.has(t.artist))
    const rest = pool.filter(t=>!artists.has(t.artist))
    list = []
    while (close.length && rest.length) list.push(close.pop(),rest.pop())
    list = list.concat(close,rest)
  }
  playTracks(list)
}
function syncTabs(){
  for (const name of ['home','media','wave','company','find']) {
    const tab = $('#' + name + 'Tab')
    tab.hidden = name === 'company' && mode==='local' || preferences.hidden(name)
    tab.setAttribute('aria-pressed',String(originTab===name))
  }
}
function render(reset=true) {
  if (!mode) return
  resetHub()
  const t = {home:greeting(),media:'Медиатека',wave:'Моя волна',company:'Компания',lists:'Плейлисты',
    artists:'Исполнители',albums:'Альбомы',songs:selection?.name,find:'Поиск'}
  const isList = page==='songs' || page==='find'
  const empty = !library.tracks.length
  $('#library').dataset.page = page
  $('#heading').textContent = t[page]
  $('#library .top').hidden = page === 'wave'
  $('#back').hidden = !stack.length
  $('#library .actions').hidden = isList || !!stack.length
  $('#hub').hidden = isList
  $('#catalog').hidden = !isList && !empty
  const album = isList && selection?.kind==='album'
  $('.titleRow').hidden = !isList
  const playlist = library.playlists.find(p => 'list-' + p.id === filter)
  $('#songFilter').hidden = $('#searchBox').hidden = !isList || album || !!playlist || filter==='liked'
  $('#library').classList.toggle('playlist',!!playlist || album)
  $('#library').classList.toggle('albumPage',album)
  $('#playList').hidden = !playlist && !album
  $('#playlistTools').hidden = !playlist && !album
  $('#shareList').hidden = !playlist
  $('#mix').hidden = !!playlist || album
  $('#editBanner').hidden = !playlist?.mine
  if (album) {
    showAlbum(selection)
    $('#listMore').onclick = () => sheet(selection.name,
      button('Перемешать','shuffle',()=>{closeSheet();playTracks(shuffle(visible))}),
      albumStyleOption())
  } else if (playlist) {
    $('#editBanner').onclick = () => bannerMenu(playlist)
    $('#shareList').onclick = () => shareList(playlist)
    $('#listMore').onclick = () => listMenu(playlist)
    $('#heading').textContent = playlist.name
    void showBanner(playlist)
  }
  syncTabs()
  if (!isList) {
    resetRows($('#songs'))
    if (!empty || page==='company' || page==='media') renderPage(page,{
      ...albums,lib:library,liked:library.likes.map(id=>byId.get(id)).filter(Boolean),
      history:historyRows,client:gateway,queue:player,byId,signal:hubRequest.signal,
      mediaView,setView,visits,visit,identity:account?.identity,userName:account?.name || account?.username,
      available,art:makeArt,place,open:openList,go,showPlayer,play:playTracks,startWave,waveMode,
      setWave:title=>{waveMode=title;void write('wave',title);render()}
    })
  }
  if (isList || empty) search(reset)
  effects.page(originTab,route,routeRect)
  route=routeRect=null
}
for (const name of ['home','media','wave','company','find']) {
  $('#' + name + 'Tab').onclick = () => go(name,true)
}
$('#back').onclick = back
$('#songMenu').onclick = () => trackMenu(player.track)
$('#like').onclick = () => likeTrack(player.track)
$('#device span').textContent = /iPhone/.test(navigator.userAgent) ? 'iPhone' : 'На устройстве'
$('#device').onclick = () => {
  const audio = $('#audio')
  const options = [el('p','', $('#ready').textContent)]
  if (typeof audio.webkitShowPlaybackTargetPicker === 'function') {
    options.push(button('AirPlay','phone',()=>{closeSheet();audio.webkitShowPlaybackTargetPicker()}))
  }
  options.push(button('Открыть очередь','queue',()=>{closeSheet();$('#queue').click()}))
  sheet('Воспроизведение',...options)
}
function loadHistory() {
  if (historyPending) return historyPending
  const turn = view
  historyPending = refreshHistory(turn).finally(()=>{if(turn===view)historyPending=null})
  return historyPending
}
async function refreshHistory(turn) {
  try {
    const rows = await gateway.history({previous:historySaved})
    if (turn!==view || rows===historyRows) return
    historySaved = {rows,version:gateway.historyVersion,member:gateway.user.identity}
    const changed = rows.length || historyRows.length
    historyRows = rows
    await seal('history',historySaved)
    if (changed && turn===view && page==='home' && window.scrollY < 10) render()
  } catch { /* History is optional, the catalog is already available. */ }
}
async function likeTrack(track) {
  const turn = view
  const liked = !library.likes.includes(track.id)
  $('#like').disabled = true
  try {
    if (mode === 'cloud') {
      if (!gateway?.user || !navigator.onLine) return notify('Для изменения любимого подключитесь к сети.')
      await gateway.like(track.id,liked)
    }
    if (turn!==view) return
    delete library.checkpoint
    library.likes = library.likes.filter(id=>id!==track.id)
    if (liked) library.likes.unshift(track.id)
    track.liked = liked
    drawPlayer('state')
    render(false)
    if (mode==='local') await write('likes',library.likes)
    else {
      await seal('library',library)
      if (turn===view && liked && preferences.auto() && !available(track)) void download(track)
    }
  } catch (e) {notify(errorText(e))}
  finally {$('#like').disabled=false}
}
let bannerTarget, listSort = 'default'
function bannerMenu(p) {
  const opts = [button(p.bannerId?'Заменить широкую обложку':'Загрузить широкую обложку','banner',()=>{
    bannerTarget=p; closeSheet(); $('#bannerInput').click()
  })]
  if (p.bannerId) opts.push(button('Убрать широкую обложку','trash',()=>{
    closeSheet();void updateBanner(p,null)
  },'danger'))
  sheet('Обложка плейлиста',el('p','','Широкая обложка заполнит шапку. В списках сохранится квадратная миниатюра.'),...opts)
}
async function shareList(p) {
  const url = 'https://caveyplayer.pp.ua/open/?pl=' + encodeURIComponent(p.id)
  try {
    if (navigator.share) await navigator.share({title:p.name,url})
    else { await navigator.clipboard.writeText(url); notify('Ссылка скопирована') }
  } catch (e) { if (e.name!=='AbortError') notify('Не удалось поделиться плейлистом.') }
}
function listMenu(p) {
  const items = [button('Перемешать','shuffle',()=>{closeSheet();playTracks(shuffle(visible))}),
    button('Сортировка и фильтры','tune',()=>listSorting(p)),
    button('Поделиться','share',()=>{closeSheet();void shareList(p)})]
  if (p.mine) items.push(button('Обложка плейлиста','banner',()=>bannerMenu(p)))
  sheet(p.name,...items)
}
function listSorting(playlist) {
  const modes = {default:'Как в плейлисте',title:'По названию',artist:'По исполнителю',duration:'По длительности'}
  const selected = selection.tags || []
  const tags = [...new Set((playlist?.trackIds || []).flatMap(id=>byId.get(id)?.tags || []))]
  const items = Object.entries(modes).map(([id,name])=>
    button(name,listSort === id ? 'check':null,()=>{listSort=id;closeSheet();search()}))
  const apply = values => { selection.tags=values; closeSheet(); search() }
  if (selected.length) items.push(button('Сбросить теги','close',()=>apply([])))
  if (tags.length) items.push(el('p','','Мои теги'),...tags.map(tag=>button('#'+tag,
    selected.includes(tag)?'check':null,()=>apply(selected.includes(tag)?
      selected.filter(item=>item!==tag):[...selected,tag]))))
  sheet('Сортировка и фильтры',...items)
}
function describeRelease(name, tracks) {
  $('#playlistHead').hidden = false
  const minutes = Math.floor(tracks.reduce((d,t)=>d+(t.durationMs||0),0)/60000)
  const year = tracks.find(t=>t.year)?.year
  const length = minutes >= 60 ? Math.floor(minutes/60)+' ч '+minutes%60+' мин' :
    minutes>0 ? minutes+' мин' : ''
  $('#playlistText h2').textContent = name
  $('#playlistText p').textContent = [year,count(tracks.length),length].filter(Boolean).join(' · ')
}
function showAlbum({name,ids}){
  const tracks = ids.map(id=>byId.get(id)).filter(Boolean)
  describeRelease(name,tracks)
  const first = tracks[0], artist = $('#albumArtist')
  artist.textContent = first?.albumArtist || first?.artist || ''
  artist.hidden = !artist.textContent
  const source = tracks.find(t=>t.hasCover)
  const header = $('#playlistHead'), signal = hubRequest.signal
  header.classList.toggle('wide',wideAlbums && !!source)
  const art = el('span','art')
  blankArt(art,source || first || {title:name})
  $('#banner').append(art)
  if (!source) return
  // Use the full cover for both layouts. The list thumbnail may be a crop.
  let preview
  void quickArt(source,url=>{
    if (signal.aborted) return
    preview=url
    drawArt(art,url)
    if (wideAlbums) header.classList.add('wide')
  })
  cover(source).then(url=>{
    if (signal.aborted) return
    if (!url) {
      if(!preview) header.classList.remove('wide')
      return
    }
    if (wideAlbums) header.classList.add('wide')
    effects.ambient.collection(url)
    if (url!==preview) {
      const image = drawArt(art,url)
      image.onload=()=>{
        if (signal.aborted) return
        art.querySelectorAll('img').forEach(node=>{if(node!==image)node.remove()})
      }
      image.onerror=()=>{image.remove();if(!preview) header.classList.remove('wide')}
    }
  })
}
async function showBanner(p) {
  const container = $('#banner')
  const header = $('#playlistHead')
  const signal = hubRequest.signal
  describeRelease(p.name,p.trackIds.map(id=>byId.get(id)).filter(Boolean))
  function square() {
    header.classList.remove('wide')
    container.replaceChildren(playlistImage(p,{client:gateway,byId,art:makeArt,place}))
  }
  if (!p.bannerId) return square()
  header.classList.add('wide')
  try {
    const cacheId = 'banner-' + p.bannerId
    const cached = await unseal(cacheId)
    const blob = cached || await gateway.playlistArt(p.id,true,{signal})
    if (signal.aborted) return
    if (!blob) return square()
    place(container,blob)
    if (!cached) void seal(cacheId,blob).catch(()=>{})
  } catch { if (!signal.aborted) square() }
}
async function updateBanner(p,blob) {
  if (!gateway?.user || !navigator.onLine) return notify('Для изменения обложки подключитесь к сети.')
  const turn = view
  const before = p.bannerId
  $('#editBanner').disabled=true
  try {
    notify('Сохраняем обложку…')
    const id = await gateway.setBanner(p.id,blob)
    if (turn!==view) return
    const target = library.playlists.find(list=>list.id===p.id)
    if (target) target.bannerId=id
    delete library.checkpoint
    if (id) await seal('banner-'+id,blob)
    if (before) await dropCloud('banner-'+before)
    await seal('library',library)
    render(false)
    notify('Обложка сохранена')
  } catch (e) {notify(errorText(e))}
  finally {$('#editBanner').disabled=false}
}
$('#bannerInput').onchange = async e => {
  const file = e.target.files[0]
  e.target.value=''
  const p = bannerTarget
  if (!file || !p) return
  const image = new Image()
  image.src = URL.createObjectURL(file)
  try {
    await image.decode()
    const canvas=el('canvas')
    const width=Math.min(image.naturalWidth,image.naturalHeight*3)
    const height=width/3
    canvas.width=Math.min(1920,width)
    canvas.height=Math.round(canvas.width/3)
    const ctx=canvas.getContext('2d',{alpha:false})
    ctx.drawImage(image,(image.naturalWidth-width)/2,(image.naturalHeight-height)/2,
      width,height,0,0,canvas.width,canvas.height)
    const blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/jpeg',.91))
    if (!blob) throw new Error('image')
    const preview=el('img','bannerPreview')
    preview.src=URL.createObjectURL(blob)
    preview.alt='Предпросмотр'
    $('#sheet').addEventListener('close',()=>URL.revokeObjectURL(preview.src),{once:true})
    sheet('Широкая обложка',preview,button('Сохранить','check',()=>{
      closeSheet()
      void updateBanner(p,blob)
    }))
  } catch {notify('Не удалось открыть изображение. Выберите другой файл.')}
  finally {URL.revokeObjectURL(image.src)}
}
