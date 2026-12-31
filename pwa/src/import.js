import {parseBlob} from 'music-metadata'
import {putFile, write, dropFile} from './store.js'

export async function addFile(file, tracks) {
  if (!file.size || !(file.type.startsWith('audio/') || /\.(mp3|m4a|flac|wav|aac|aiff|opus|ogg)$/i.test(file.name))) {
    throw new Error('Выберите аудиофайл.')
  }
  const sample = await file.slice(0,65536).arrayBuffer()
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256',sample))
  const id = 'local-' + file.size + '-' + Array.from(digest, n => n.toString(16).padStart(2,'0')).join('') + '-' + file.name
  if (tracks.some(t => t.id === id)) return
  const {common, format} = await parseBlob(file, {duration:false,skipPostHeaders:true})
    .catch(() => ({common:{},format:{}}))
  const label = file.name.replace(/\.[^.]+$/,'')
  const [artist, ...rest] = label.split(/ [—–-] /)
  const picture = common.picture?.find(p => /^image\/(?:png|jpeg|webp)$/.test(p.format))
  const track = {id, title:common.title || rest.join(' — ') || label,
    artist:common.artist || (rest.length ? artist : 'На устройстве'),
    album:common.album || '', durationMs:Math.round((format.duration || 0) * 1000),
    hasCover:!!picture, size:file.size, local:true}
  await putFile(id,file.slice(0,file.size,file.type))
  try {
    if (picture) await putFile('cover-' + id,new Blob([picture.data],{type:picture.format}))
    await write('tracks',[...tracks,track])
  } catch (e) {
    await dropFile(id)
    await dropFile('cover-' + id)
    throw e
  }
  tracks.push(track)
}
