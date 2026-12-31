// One element for the entire session, including lock-screen track changes.
// In particular, never route it through a Web Audio graph on iOS.
export class Player {
  constructor({audio, getBlob, bridge, onChange, onError, onSave, env = navigator,
    page = document, urls = URL, makeMetadata = data => new MediaMetadata(data)}) {
    Object.assign(this, {audio, getBlob, bridge, onChange, onError, onSave,
      env, page, urls, makeMetadata})
    this.queue = []
    this.index = -1
    this.repeat = 'off'
    this.want = false
    this.lastSave = -1
    this.active = this.staged = null
    this.cover = null
    this.generation = 0
    const listen = (event, fn) => audio.addEventListener(event, fn)
    listen('playing', () => {
      if (!this.want) return audio.pause()
      this.notify()
      this.prepare()
    })
    listen('pause', () => {
      if (audio.ended || !audio.paused || !this.active) return
      if (this.active.started && !this.active.loading) this.want = false
      this.notify()
      this.save()
    })
    listen('play', () => {
      if (audio.paused || !this.active) return
      this.active.started = this.want = true
      this.notify()
    })
    listen('loadedmetadata', () => {
      if (this.active?.offset > 0) {
        this.seek(this.active.offset)
        this.active.offset = 0
      }
      this.position()
      this.notify()
    })
    listen('durationchange', () => this.position())
    listen('seeked', () => { this.position(); this.save() })
    listen('timeupdate', () => {
      const t = Math.floor(audio.currentTime / 10)
      if (t !== this.lastSave && this.active?.ready) {
        this.lastSave = t
        this.save()
        this.position()
      }
      if (!page.hidden) this.onChange('time')
    })
    listen('ended', () => this.finish())
    listen('error', () => {
      const job = this.active
      if (!job || !audio.error) return
      if (job.route) return this.fallback(job)
      if (job.ready) this.fail(job, new Error('Этот формат не воспроизводится в Safari.'))
    })
    page.addEventListener('visibilitychange', () => {
      if (page.hidden) this.save()
      else this.foreground()
    })
    page.defaultView?.addEventListener('pagehide', () => this.save())
    page.defaultView?.addEventListener('pageshow', () => this.foreground())
    page.defaultView?.addEventListener('online', () => this.prepare())
    const actions = {
      play: () => this.resume(), pause: () => this.pause(),
      stop: () => { this.pause(); this.seek(0) },
      nexttrack: () => this.next(), previoustrack: () => this.previous(),
      seekto: ({seekTime}) => this.seek(seekTime),
      seekbackward: ({seekOffset}) => this.seek(audio.currentTime - (seekOffset ?? 10)),
      seekforward: ({seekOffset}) => this.seek(audio.currentTime + (seekOffset ?? 10))
    }
    for (const [action, fn] of Object.entries(actions)) {
      try { env.mediaSession?.setActionHandler(action, fn) } catch { /* optional on iOS */ }
    }
  }
  get track() { return this.queue[this.index] }
  get playing() { return !this.audio.paused && !this.audio.ended }
  get loading() { return !!this.active?.loading }
  get duration() {
    return Number.isFinite(this.audio.duration) && this.active?.ready
      ? this.audio.duration : (this.track?.durationMs || 0) / 1000
  }
  get time() { return this.active?.offset || this.audio.currentTime || 0 }
  get upcoming() {
    return this.index + 1 < this.queue.length ? this.index + 1 : this.repeat === 'all' ? 0 : -1
  }
  setQueue(queue, index = 0, {play = true, offset = 0, repeat = this.repeat} = {}) {
    if (!queue[index]) return
    this.queue = queue.slice()
    this.repeat = repeat
    this.select(index, play, offset)
  }
  select(index, play = true, offset = 0) {
    if (!this.queue[index]) return
    const track = this.queue[index]
    const job = this.staged?.track === track ? this.staged : this.job(track)
    if (job !== this.staged) this.release(this.staged)
    this.staged = null
    const old = this.active
    this.active = job
    this.generation++
    this.index = index
    this.want = play
    this.lastSave = -1
    this.cover = null
    this.audio.pause()
    this.audio.removeAttribute('src')
    job.offset = offset
    this.release(old)
    if (play) this.configure()
    // A prepared source is consumed in the ended callback, before any await.
    if (job.url) this.start(job, job.url)
    else {
      job.route = play ? this.bridge?.register(job.promise) : null
      if (job.route) this.start(job, job.route.url)
      job.promise.then(() => {
        if (job !== this.active) return
        if (!job.route) this.start(job, job.url)
        else { this.notify(); if (this.playing) this.prepare() }
      }, err => this.fail(job, err))
    }
    this.metadata()
    this.notify()
    this.save()
  }
  job(track) {
    const controller = new AbortController()
    const job = {track, controller, loading:true, started:false, ready:false}
    job.promise = Promise.resolve().then(() => this.getBlob(track, controller.signal)).then(blob => {
      if (controller.signal.aborted) throw new DOMException('Отменено', 'AbortError')
      if (!blob?.size) throw new Error('Аудиофайл пуст.')
      job.url = this.urls.createObjectURL(blob)
      job.ready = true
      job.loading = false
      return blob
    })
    return job
  }
  start(job, url) {
    this.audio.src = url
    if (this.want) this.play(job)
    else this.audio.load()
  }
  fallback(job) {
    if (job !== this.active || !job.route) return
    job.route.remove()
    job.route = null
    if (job.url) this.start(job, job.url)
  }
  configure() {
    try {
      if (this.env.audioSession) this.env.audioSession.type = 'playback'
    } catch { /* WebKit versions differ */ }
  }
  play(job) {
    const src = this.audio.src
    this.audio.play().catch(err => {
      if (job !== this.active || src !== this.audio.src || !this.want || err.name === 'AbortError') return
      if (job.route && err.name !== 'NotAllowedError') return this.fallback(job)
      this.want = false
      this.notify()
      this.onError(err.name === 'NotAllowedError'
        ? 'Нажмите ▶, чтобы разрешить воспроизведение.' : 'Не удалось воспроизвести трек.')
    })
  }
  fail(job, err) {
    if (job !== this.active || job.failed) return
    job.failed = true
    job.loading = this.want = false
    this.audio.pause()
    this.notify()
    if (err?.name !== 'AbortError') this.onError(err?.message || 'Не удалось открыть трек.')
  }
  prepare() {
    const next = this.queue[this.upcoming]
    if (this.repeat === 'one' || next === this.track || !next || !this.active?.ready) {
      this.release(this.staged)
      this.staged = null
      return
    }
    if (next === this.staged?.track) return
    this.release(this.staged)
    const job = this.staged = this.job(next)
    job.promise.then(() => {
      if (this.staged === job) this.notify()
    }, () => {
      if (this.staged === job) { this.staged = null; this.notify() }
    })
  }
  finish() {
    if (!this.audio.ended || !this.want || !this.active || this.active.finished) return
    this.active.finished = true
    if (this.repeat === 'one' || this.upcoming === this.index) {
      this.audio.currentTime = 0
      this.active.finished = false
      this.play(this.active)
    } else if (this.upcoming >= 0) this.select(this.upcoming)
    else { this.want = false; this.notify(); this.save() }
  }
  foreground() {
    if (!this.active) return
    if (this.audio.ended) this.finish()
    if (this.playing) this.prepare()
    this.position()
    this.notify()
  }
  toggleRepeat() {
    this.repeat = {off:'all', all:'one', one:'off'}[this.repeat]
    this.prepare()
    this.save()
    this.notify()
  }
  toggle() { (this.playing || this.want) ? this.pause() : this.resume() }
  resume() {
    const job = this.active
    if (!job || this.playing) return
    this.configure()
    if (job.failed) return this.select(this.index)
    this.want = true
    job.finished = false
    if (this.audio.ended) this.audio.currentTime = 0
    if (this.audio.hasAttribute('src')) this.play(job)
    else if (this.bridge) {
      job.route = this.bridge.register(job.promise)
      if (job.route) this.start(job, job.route.url)
    }
    this.notify()
  }
  pause() {
    this.want = false
    this.audio.pause()
    this.save()
    this.notify()
  }
  seek(seconds) {
    if (!Number.isFinite(seconds) || !this.active) return
    const pos = Math.min(this.duration || Infinity, Math.max(0, seconds))
    if (this.audio.readyState) this.audio.currentTime = pos
    else this.active.offset = pos
  }
  previous() {
    if (this.time > 4 || this.index === 0) this.seek(0)
    else this.select(this.index - 1)
  }
  next() { if (this.upcoming >= 0) this.select(this.upcoming) }
  metadata(art) {
    if (art) this.cover = art
    const t = this.track
    if (!this.env.mediaSession || !t) return
    try {
      this.env.mediaSession.metadata = this.makeMetadata({
        title:t.title, artist:t.artist, album:t.album || '',
        artwork: this.cover ? [{src:this.cover}] : [{src:'./icon.png', sizes:'256x256', type:'image/png'}]
      })
    } catch { /* no metadata support */ }
  }
  position() {
    const duration = this.duration
    if (!(duration > 0)) return
    try {
      this.env.mediaSession?.setPositionState?.({
        duration, position:Math.min(duration, this.time), playbackRate:this.audio.playbackRate || 1
      })
    } catch { /* not available in all WebKit versions */ }
  }
  notify() {
    if (this.env.mediaSession) {
      try { this.env.mediaSession.playbackState = this.playing ? 'playing' : this.active ? 'paused' : 'none' } catch {}
    }
    this.onChange('state')
  }
  save() {
    if (this.active) this.onSave({
      ids:this.queue.map(t => t.id), index:this.index, repeat:this.repeat,
      offset:this.audio.ended ? 0 : this.time
    })
  }
  release(job) {
    if (!job) return
    job.controller.abort()
    job.route?.remove()
    if (job.url) this.urls.revokeObjectURL(job.url)
  }
  clear() {
    this.want = false
    this.audio.pause()
    this.audio.removeAttribute('src')
    this.audio.load()
    this.release(this.active)
    this.release(this.staged)
    this.generation++
    this.active = this.staged = this.cover = null
    this.queue = []
    this.index = -1
    if (this.env.mediaSession) this.env.mediaSession.metadata = null
    this.notify()
  }
}
