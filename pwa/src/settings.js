import {$,el,button,sheet,icon,notify,count} from './ui.js'
import {write,seal} from './store.js'
import {clearPreviews,previewCount} from './previews.js'

const labels={home:'Главная',media:'Медиатека',wave:'Волна',company:'Компания'}
const tabs=Object.keys(labels)
const failed=()=>notify('Не удалось сохранить настройку на устройстве.')

function group(title,...rows){
  const block=el('section','prefGroup')
  const box=el('div','prefRows')
  box.append(...rows)
  block.append(el('h3','',title),box)
  return block
}
function row(name,symbol,run,hint='',choice){
  const item=button('',symbol,run,'prefRow')
  const text=el('span','prefText')
  text.append(el('span','',name))
  if(hint)text.append(el('small','',hint))
  item.append(text)
  if(choice===undefined)item.append(icon('right'))
  else{
    item.setAttribute('aria-pressed',String(choice))
    if(choice)item.append(icon('check'))
  }
  return item
}
function toggle(name,symbol,active,run,hint){
  const item=row(name,symbol,()=>{active=!active;item.setAttribute('aria-checked',String(active));run(active)},hint,false)
  item.removeAttribute('aria-pressed')
  item.setAttribute('role','switch')
  item.setAttribute('aria-checked',String(active))
  item.append(el('span','prefSwitch'))
  return item
}
function page(title,back,...content){
  const panel=el('div','preferences')
  panel.append(...content)
  $('#settingsBack').onclick=back
  sheet(title,panel)
}
// No extra artwork requests, live canvas or second player for the preview.
function preview(wide,calm){
  const mock=el('div','lookSample'+(wide?' wide':'')+(calm?' still':''))
  mock.setAttribute('aria-hidden','true')
  const art=el('div','sampleArt')
  const current=$('#hero img:last-child')
  if(current?.complete&&current.naturalWidth)art.append(current.cloneNode())
  const keys=el('div','sampleKeys')
  keys.append(icon('prev'),icon('pause'),icon('next'))
  mock.append(art,el('b','',$('#nowText h2').textContent||'Название трека'),
    el('small','',$('#nowText p').textContent||'Исполнитель'),el('div','sampleProgress'),keys)
  return mock
}

export function settings({player,effects,cloud,account,downloads,showDownloads,changeTabs,changeCover}) {
  let prefs,wide,autoLiked,until=0,timer
  const save=()=>void write('playerLook',prefs).catch(failed)
  function apply(name,value) {
    prefs[name]=value
    if(name==='calm')effects.ambient.calm(value)
    if(name==='pinned')effects.pin(value)
    save()
  }
  function cover(full,persist=true){
    wide=full
    $('#now').classList.toggle('fullCover',full)
    changeCover(full)
    if(persist)void write('albumStyle',full?'full':'square').catch(failed)
  }
  function showPlayer(back=root){
    const sample=preview(wide,prefs.calm)
    const groupChoice=(name,symbol,hint,value,onChange)=>row(name,symbol,event=>{
      const choice=event.currentTarget
      onChange()
      // Keep the focus and scroll position stable while the preview changes.
      sample.classList.toggle('wide',wide)
      sample.classList.toggle('still',prefs.calm)
      const active=choice.parentNode.querySelector('[aria-pressed=true]')
      if(active===choice)return
      active?.setAttribute('aria-pressed','false')
      active?.querySelector('[data-icon=check]')?.remove()
      choice.setAttribute('aria-pressed','true')
      choice.append(icon('check'))
    },hint,value)
    page('Плеер',back,sample,
      group('Обложка',
        groupChoice('Квадрат','square','Под ручкой плеера',!wide,()=>cover(false)),
        groupChoice('Во всю ширину','expand','От верхнего края с переходом в фон',wide,()=>cover(true))),
      group('Фон',
        groupChoice('Живой','wave','Цвета обложки медленно движутся',!prefs.calm,()=>apply('calm',false)),
        groupChoice('Спокойный','photos','Неподвижный фон экономит заряд',prefs.calm,()=>apply('calm',true))),
      group('Нижняя панель',
        toggle('Закрепить мини-плеер','pin',prefs.pinned,value=>apply('pinned',value),'Оставлять панель раскрытой при прокрутке')))
  }
  function tabPage(){
    const options=tabs.filter(t=>t!=='home' && (cloud()||t!=='company')).map(t=>
      toggle(labels[t],t==='media'?'library':t==='company'?'people':t,!prefs.hidden.includes(t),enabled=>{
        prefs.hidden=enabled?prefs.hidden.filter(id=>id!==t):[...prefs.hidden,t]
        save()
        changeTabs()
      }))
    page('Панель вкладок',root,group('Показывать на панели',...options),
      el('p','','Главная и поиск всегда доступны.'))
  }
  const timeLeft=()=>until?Math.max(1,Math.ceil((until-Date.now())/60000))+' мин':'Выкл.'
  function expired(){
    if(!until || Date.now()<until)return
    cancelTimer()
    if(player.want||player.playing)player.pause()
    if($('#sheet').open && $('#sheetTitle').textContent==='Таймер сна')sleep()
  }
  function cancelTimer(){clearTimeout(timer);until=0}
  $('#audio').addEventListener('timeupdate',expired)
  document.addEventListener('visibilitychange',expired)
  function sleep(){
    const choose=minutes=>{
      cancelTimer()
      if(minutes){
        until=Date.now()+minutes*60000
        timer=setTimeout(expired,minutes*60000)
      }
      root()
    }
    page('Таймер сна',root,group('Остановить воспроизведение',
      row('Выкл.','close',()=>choose(0),'',!until),
      ...[15,30,45,60,90].map(minutes=>row('Через '+minutes+' мин','moon',()=>choose(minutes),'',Boolean(until&&timeLeft()===minutes+' мин')))),
      el('p','','Если iOS приостановит приложение, таймер сработает при возобновлении.'))
  }
  function storage(){
    const total=previewCount()
    const rows=[row('Загрузки','download',showDownloads,count(downloads()))]
    const clean=row('Очистить кэш обложек','trash',async()=>{
      clean.disabled=true
      try {
        await clearPreviews()
        if(clean.isConnected) storage()
        notify('Кэш обложек очищен')
      }catch{clean.disabled=false;notify('Не удалось очистить кэш.')}
    },'Изображений на устройстве · '+total)
    clean.disabled=!total
    page('Хранилище и кэш',root,group('На устройстве',...rows,clean),
      el('p','','Очистка кэша сохраняет скачанные треки, их обложки и очередь.'))
  }
  function version(){
    const status=el('p','','После обновления закройте все окна Cavey и откройте приложение снова.')
    const update=row('Проверить обновления','refresh',async()=>{
      update.disabled=true
      try{
        const worker=await navigator.serviceWorker?.getRegistration()
        if(!worker)throw new Error()
        await worker.update()
        status.textContent=worker.waiting||worker.installing?'Есть обновление. Закройте все окна Cavey и откройте снова.':'Установлена последняя версия.'
      }catch{status.textContent='Не удалось проверить обновления. Проверьте подключение к интернету.'}
      finally{update.disabled=false}
    })
    page('Обновления и версия',root,group('Cavey 853',update),status)
  }
  function root(){
    const extra=[]
    if(cloud()){
      extra.push(group('Данные и память',
        row('Хранилище и кэш','disk',storage,count(downloads())+' офлайн'),
        toggle('Автозагрузка любимого','heart',autoLiked,value=>{
          autoLiked=value
          void seal('autoLiked',value).catch(failed)
        },'Скачивать новые треки, отмеченные здесь сердцем')))
    }
    page('Настройки',account,
      group('Персонализация',
        row('Плеер','photos',()=>showPlayer(),wide?'Обложка во всю ширину':'Квадратная обложка'),
        row('Панель вкладок','grid',tabPage)),
      group('Воспроизведение',row('Таймер сна','moon',sleep,timeLeft())),
      ...extra,
      group('Приложение',row(cloud()?'Аккаунт':'На устройстве','user',account),row('Обновления и версия','refresh',version,'Cavey 853')))
  }
  return {
    load(style,look,liked){
      prefs={calm:!!look?.calm,pinned:!!look?.pinned,hidden:Array.isArray(look?.hidden)?look.hidden:[]}
      autoLiked=!!liked
      cover(style==='full',false)
      effects.ambient.calm(prefs.calm)
      effects.pin(prefs.pinned)
    },
    hidden:id=>id!=='home'&&id!=='find'&&prefs.hidden.includes(id),
    auto:()=>cloud()&&autoLiked,
    root,cover,showPlayer,cancelTimer
  }
}
