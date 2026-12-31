import Share from 'lucide/dist/esm/icons/share.mjs'
import Moon from 'lucide/dist/esm/icons/moon.mjs'
import Pin from 'lucide/dist/esm/icons/pin.mjs'
import Square from 'lucide/dist/esm/icons/square.mjs'
import Expand from 'lucide/dist/esm/icons/expand.mjs'
import Settings from 'lucide/dist/esm/icons/settings.mjs'
import {showSheet,hideSheet} from './motion.js'
import Pencil from 'lucide/dist/esm/icons/pencil.mjs'
import createElement from 'lucide/dist/esm/createElement.mjs'
import QrCode from 'lucide/dist/esm/icons/qr-code.mjs'
import Eye from 'lucide/dist/esm/icons/eye.mjs'
import EyeOff from 'lucide/dist/esm/icons/eye-off.mjs'
import Camera from 'lucide/dist/esm/icons/camera.mjs'
import CircleHelp from 'lucide/dist/esm/icons/circle-question-mark.mjs'
import ArrowRight from 'lucide/dist/esm/icons/arrow-right.mjs'
import FolderOpen from 'lucide/dist/esm/icons/folder-open.mjs'
import RefreshCw from 'lucide/dist/esm/icons/refresh-cw.mjs'
import UserRound from 'lucide/dist/esm/icons/user-round.mjs'
import Shuffle from 'lucide/dist/esm/icons/shuffle.mjs'
import Search from 'lucide/dist/esm/icons/search.mjs'
import Music2 from 'lucide/dist/esm/icons/eighth-note.mjs'
import Plus from 'lucide/dist/esm/icons/plus.mjs'
import Play from 'lucide/dist/esm/icons/play.mjs'
import Pause from 'lucide/dist/esm/icons/pause.mjs'
import ChevronDown from 'lucide/dist/esm/icons/chevron-down.mjs'
import ListMusic from 'lucide/dist/esm/icons/list-music.mjs'
import Download from 'lucide/dist/esm/icons/download.mjs'
import CircleCheck from 'lucide/dist/esm/icons/circle-check.mjs'
import Repeat from 'lucide/dist/esm/icons/repeat.mjs'
import Repeat1 from 'lucide/dist/esm/icons/repeat-1.mjs'
import X from 'lucide/dist/esm/icons/x.mjs'
import Ellipsis from 'lucide/dist/esm/icons/ellipsis.mjs'
import Heart from 'lucide/dist/esm/icons/heart.mjs'
import LogOut from 'lucide/dist/esm/icons/log-out.mjs'
import History from 'lucide/dist/esm/icons/rotate-ccw-clock.mjs'
import Trash2 from 'lucide/dist/esm/icons/trash.mjs'
import ListEnd from 'lucide/dist/esm/icons/list-end.mjs'
import ArrowDownToLine from 'lucide/dist/esm/icons/arrow-down-to-line.mjs'
import WifiOff from 'lucide/dist/esm/icons/wifi-off.mjs'
import HardDrive from 'lucide/dist/esm/icons/hard-drive.mjs'
import Disc3 from 'lucide/dist/esm/icons/disc-3.mjs'
import House from 'lucide/dist/esm/icons/house.mjs'
import Library from 'lucide/dist/esm/icons/library.mjs'
import Users from 'lucide/dist/esm/icons/users.mjs'
import Waves from 'lucide/dist/esm/icons/waves-horizontal.mjs'
import Sparkles from 'lucide/dist/esm/icons/sparkles.mjs'
import AudioLines from 'lucide/dist/esm/icons/audio-lines.mjs'
import MicVocal from 'lucide/dist/esm/icons/mic-vocal.mjs'
import ChevronRight from 'lucide/dist/esm/icons/chevron-right.mjs'
import ChevronLeft from 'lucide/dist/esm/icons/chevron-left.mjs'
import Settings2 from 'lucide/dist/esm/icons/settings-2.mjs'
import SkipForward from 'lucide/dist/esm/icons/skip-forward.mjs'
import SkipBack from 'lucide/dist/esm/icons/skip-back.mjs'
import Sort from 'lucide/dist/esm/icons/arrow-up-down.mjs'
import Grid from 'lucide/dist/esm/icons/layout-grid.mjs'
import List from 'lucide/dist/esm/icons/list.mjs'
import Images from 'lucide/dist/esm/icons/images.mjs'
import MessageSquare from 'lucide/dist/esm/icons/message-square.mjs'
import Smartphone from 'lucide/dist/esm/icons/smartphone.mjs'
import Check from 'lucide/dist/esm/icons/check.mjs'
import Upload from 'lucide/dist/esm/icons/upload.mjs'
import ImagePlus from 'lucide/dist/esm/icons/image-plus.mjs'

const icons = {share:Share,edit:Pencil,qr:QrCode, eye:Eye, hidden:EyeOff, camera:Camera, help:CircleHelp,
  arrow:ArrowRight, folder:FolderOpen, refresh:RefreshCw, user:UserRound, shuffle:Shuffle,
  search:Search, music:Music2, plus:Plus, play:Play, pause:Pause, next:SkipForward,
  prev:SkipBack, sort:Sort, grid:Grid, list:List, down:ChevronDown, queue:ListMusic, download:Download, saved:CircleCheck,
  repeat:Repeat, one:Repeat1, close:X, more:Ellipsis, heart:Heart, logout:LogOut,
  history:History, trash:Trash2, later:ListEnd, save:ArrowDownToLine, offline:WifiOff,
  disk:HardDrive, disc:Disc3,home:House,library:Library,people:Users,wave:Waves,sparks:Sparkles,
  radio:AudioLines,mic:MicVocal,right:ChevronRight,back:ChevronLeft,tune:Settings2,photos:Images,
  moon:Moon,pin:Pin,square:Square,expand:Expand,settings:Settings,
  chat:MessageSquare,phone:Smartphone,check:Check,upload:Upload,banner:ImagePlus}
export const $ = sel => document.querySelector(sel)
export const el = (name, cls = '', text) => {
  const node = document.createElement(name)
  if (cls) node.className = cls
  if (text !== undefined) node.textContent = text
  return node
}
export function icon(name) {
  const node = createElement(icons[name])
  node.dataset.icon = name
  node.setAttribute('aria-hidden', 'true')
  return node
}
export function glyph(target, name, label) {
  if (target.firstElementChild?.dataset.icon !== name) target.replaceChildren(icon(name))
  target.setAttribute('aria-label', label)
}
export function button(text, symbol, fn, cls) {
  const node = el('button',cls)
  if (symbol) node.append(icon(symbol))
  if (text) node.append(text)
  node.type = 'button'
  node.onclick = fn
  return node
}
export function time(seconds) {
  const n = Math.max(0, Math.floor(seconds || 0))
  return Math.floor(n / 60) + ':' + String(n % 60).padStart(2, '0')
}
export function count(n) {
  return n + ' ' + (n % 100 > 10 && n % 100 < 15 ? 'треков' :
    n % 10 === 1 ? 'трек' : n % 10 >= 2 && n % 10 <= 4 ? 'трека' : 'треков')
}
export function shuffle(input) {
  const list = [...input]
  for (let i = list.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1))
    ;[list[i],list[j]] = [list[j],list[i]]
  }
  return list
}
export function blankArt(node, track) {
  const seed = track.album || track.artist || track.title
  let hash = 0
  for (const char of seed) hash = ((hash * 31 + char.charCodeAt(0)) | 0)
  const hue = Math.abs(hash) % 360
  node.style.background = 'linear-gradient(145deg,hsl(' + hue + ' 34% 39%),hsl(' +
    ((hue + 36) % 360) + ' 26% 13%))'
  node.replaceChildren(icon('music'))
  return 'hsl(' + hue + ' 33% 24%)'
}
export function drawArt(node, url) {
  const img = new Image()
  // List art is already gated by our viewport observer. A second native
  // lazy-loading pass can delay it until the next scroll in WebKit.
  img.loading = 'eager'
  if (node.id==='hero'||node.closest('#expand,#banner')) img.fetchPriority='high'
  img.decoding = 'async'
  img.alt = ''
  img.src = url
  img.onerror = () => img.remove()
  node.append(img)
  return img
}
export function initUI() {
  for (const node of document.querySelectorAll('i[data-i]')) node.replaceWith(icon(node.dataset.i))
}
let messageTimer
export function notify(text) {
  const output = $('#message')
  if (!output) return
  const host = $('#sheet').open ? $('#sheet') : $('#now').open ? $('#now') : document.body
  host.append(output)
  output.textContent = text
  output.hidden = false
  clearTimeout(messageTimer)
  messageTimer = setTimeout(() => {output.hidden = true}, 4200)
}
export function sheet(title, ...nodes) {
  $('#sheetTitle').textContent = title
  $('#options').replaceChildren(...nodes)
  showSheet()
}
export function closeSheet() { hideSheet() }
