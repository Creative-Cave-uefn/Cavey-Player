// One element for the entire session, including lock-screen track changes.
// In particular, never route it through a Web Audio graph on iOS.
export class Player {
  constructor({audio, getBlob, getArtwork, bridge, onChange, onError, onSave, env = navigator,
    page = document, urls = URL, makeMetadata = data => new MediaMetadata(data)}) {
    Object.assign(this, {audio, getBlob, getArtwork, bridge, onChange, onError, onSave,
      env, page, urls, makeMetadata})
    this.ios = /iPad|iPhone|iPod/.test(env.userAgent) || env.standalone === true ||
      (env.platform === 'MacIntel' && env.maxTouchPoints > 1)
    this.queue = []
    this.index = -1
    this.repeat = 'off'
    this.want = false
    this.lastSave = -1
    this.active = this.staged = this.previousFile = null
    this.generation = 0
    const listen = (event, fn) => audio.addEventListener(event, fn)
    listen('playing', () => {
      if (!this.want) return audio.pause()
      if (!this.active || audio.paused) return
      this.active.started = true
      this.active.switching = false
      if (this.active.background) this.checkTrack()
      this.position()
      this.metadata()
      this.notify()
      // iOS can discard handlers registered before Now Playing owns the
      // audio element or when the source changes, including on resume.
      if (this.ios) this.bindActions()
      this.prepare()
    })
    listen('pause', () => {
      if (!audio.paused || !this.active) return
      // Safari can send its final pause before it dispatches ended. Use that
      // same task to advance, without reporting a user pause to the lock screen.
      if (audio.ended) return this.finish()
      if (this.active.started && !this.active.switching) this.want = false
      if (!this.want) this.cancelTimers()
      this.notify()
      this.save()
    })
    listen('play', () => {
      if (audio.paused || !this.active) return
      this.want = true
      this.notify()
    })
    listen('loadedmetadata', () => {
      if (this.active?.background) this.checkTrack()
      if (this.active?.offset > 0) {
        this.seek(this.active.offset)
        this.active.offset = 0
      }
      this.position()
      this.notify()
    })
    listen('durationchange', () => this.position())
    listen('seeking', () => this.cancelTimers())
    listen('seeked', () => { this.position(); this.save(); this.planHandoff() })
    listen('timeupdate', () => {
      if (audio.ended) return this.finish()
      if (this.page.hidden) this.planHandoff()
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
      if (this.ios && this.active?.started) this.bindActions()
      if (page.hidden) {
        this.planHandoff()
        if (this.want) this.prepare()
        this.save()
      } else this.foreground()
    })
    page.defaultView?.addEventListener('pagehide', () => this.save())
    page.defaultView?.addEventListener('pageshow', () => this.foreground())
    page.defaultView?.addEventListener('online', () => this.prepare())
    this.actions = {
      play: () => this.resume(), pause: () => this.pause(),
      stop: () => { this.pause(); this.seek(0) },
      nexttrack: () => this.next(true), previoustrack: () => this.previous(true),
      seekto: ({seekTime}) => this.seek(seekTime),
      // iOS has one pair of transport buttons. Request track changes only,
      // while retaining absolute seek for the system progress slider.
      seekbackward: this.ios ? null : ({seekOffset}) => this.seek(audio.currentTime - (seekOffset ?? 10)),
      seekforward: this.ios ? null : ({seekOffset}) => this.seek(audio.currentTime + (seekOffset ?? 10))
    }
    if (!this.ios) this.bindActions()
  }
  bindActions() {
    for (const [action, fn] of Object.entries(this.actions)) {
      try { this.env.mediaSession?.setActionHandler(action, fn) } catch { /* optional on iOS */ }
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
    this.previousFile = null
    this.queue = queue.slice()
    this.repeat = repeat
    this.select(index, play, offset)
  }
  select(index, play = true, offset = 0, remote = false) {
    if (!this.queue[index]) return
    this.cancelTimers()
    const track = this.queue[index]
    const prepared = this.staged?.track === track
    const job = prepared ? this.staged : this.job(track)
    if (job !== this.staged) this.release(this.staged)
    this.staged = null
    const old = this.active
    // Keep at most one adjacent compressed file. No download is needed for
    // Next → Previous, even if the device has gone offline in the meantime.
    const adjacent = Math.abs(index-this.index)===1 || this.repeat==='all' &&
      Math.abs(index-this.index)===this.queue.length-1
    this.previousFile = this.ios && adjacent && this.queue[this.index]===old?.track &&
      old?.blob?.size<=32*1024*1024 ? {track:old.track,blob:old.blob} : null
    this.active = job
    this.generation++
    this.index = index
    this.want = play
    this.lastSave = -1
    job.offset = offset
    job.switching = !!old && play
    job.background = !!old && play && (this.page.hidden || this.ios && remote)
    // Only trust the optional byte counter if it worked for this element.
    job.expectDecoded = this.ios && this.audio.webkitAudioDecodedByteCount > 0
    if (play) this.configure()
    // Keep an audible media session across track changes. No intermediate
    // pause, empty src, UI work or await before the new play() on iOS.
    if (job.url) {
      // On iOS keep the same range-capable HTTPS transport as the first
      // play, even for an already decrypted file. Retain the blob as fallback.
      if (play) this.prime(job)
      this.start(job,job.route?.url || job.url)
    }
    else {
      job.route = play ? this.bridge?.register(job.promise) : null
      if (job.route) this.start(job, job.route.url)
      else if (old) {
        this.audio.pause()
        this.audio.removeAttribute('src')
        this.audio.load()
      }
      job.promise.then(() => {
        if (job !== this.active) return
        if (!job.route) this.start(job, job.url)
        else {
          if (job.background) this.watchStart(job)
          this.notify()
          if (this.playing) this.prepare()
        }
      }, err => this.fail(job, err))
    }
    this.release(old)
    if (prepared) this.loadArt(job)
    this.metadata()
    this.notify()
    this.save()
  }
  async loadArt(job) {
    // Keep this independent of painting and of audio readiness. If prefetch
    // failed, selecting the prepared track gives its artwork a second chance.
    if (!job.track.hasCover || !this.getArtwork || job.art || job.artPending) return
    job.artPending = true
    try {
      const art = await this.getArtwork(job.track, preview => {
        if (job.art || job.controller.signal.aborted) return
        job.preview = preview
        if (this.active === job) this.metadata()
      })
      if (!art || job.controller.signal.aborted) return
      job.art = art
      if (this.active === job) this.metadata()
    } catch { /* Missing artwork must not interrupt playback. */ }
    finally { job.artPending = false }
  }
  job(track) {
    const controller = new AbortController()
    const job = {track, controller, loading:true, started:false, ready:false}
    void this.loadArt(job)
    const accept = blob => {
      if (controller.signal.aborted) throw new DOMException('Отменено', 'AbortError')
      if (!blob?.size) throw new Error('Аудиофайл пуст.')
      job.blob = blob
      job.url = this.urls.createObjectURL(blob)
      job.ready = true
      job.loading = false
      return blob
    }
    if (track===this.previousFile?.track) {
      job.promise = Promise.resolve(accept(this.previousFile.blob))
      this.previousFile=null
    } else job.promise = Promise.resolve().then(() => this.getBlob(track, controller.signal)).then(accept)
    return job
  }
  prime(job) {
    if (!this.ios || !job.ready || job.route) return
    job.route = this.bridge?.register(job.promise)
    try { job.route?.prime?.(job.blob) } catch { /* The worker can also request it on demand. */ }
  }
  checkTrack() {
    // Some WebKit releases expose the tracks but don't select the new
    // audio stream after a source swap. Never override system volume/mute.
    const tracks = this.audio.audioTracks
    if (this.ios && tracks?.length===1 && tracks[0].enabled===false) {
      try { tracks[0].enabled=true } catch { /* optional API */ }
    }
  }
  start(job, url) {
    this.audio.src = url
    if (this.want) {
      // Reset the previous demuxer inside the actual Media Session action,
      // before play(). Never pause, clear src or wait for an async event here.
      if (this.ios && job.background) this.audio.load()
      this.play(job)
      if (job.background && job.ready) this.watchStart(job)
    }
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
      if (this.env.audioSession && this.env.audioSession.type !== 'playback') this.env.audioSession.type = 'playback'
    } catch { /* WebKit versions differ */ }
  }
  play(job) {
    const src = this.audio.src
    this.audio.play().catch(err => {
      if (job !== this.active || src !== this.audio.src || !this.want) return
      if (err.name === 'AbortError') {
        if (job.background && job.ready) this.watchStart(job)
        return
      }
      if (job.route && err.name !== 'NotAllowedError') return this.fallback(job)
      this.cancelTimers()
      this.want = false
      this.notify()
      this.onError(err.name === 'NotAllowedError'
        ? 'Нажмите ▶, чтобы разрешить воспроизведение.' : 'Не удалось воспроизвести трек.')
    })
  }
  fail(job, err) {
    if (job !== this.active || job.failed) return
    this.cancelTimers()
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
      if (this.staged === job) { this.prime(job); this.planHandoff(); this.notify() }
    }, () => {
      if (this.staged === job) { this.staged = null; this.notify() }
    })
  }
  cancelTimers() {
    clearTimeout(this.handoff)
    clearTimeout(this.startCheck)
    this.handoff = this.startCheck = null
  }
  // On a locked iPhone the page can be suspended between the last media
  // sample and 'ended'. Only arm once, very near the end of a prepared pair.
  // The actual media clock must agree when the timer runs (seek/stall/throttle).
  planHandoff() {
    const a = this.audio, job = this.active, next = this.staged
    if (!this.ios || !this.page.hidden || this.handoff != null || !this.want ||
        !job?.ready || !job.started || !next?.ready || !this.playing || a.seeking ||
        this.repeat === 'one' || next.track !== this.queue[this.upcoming]) return
    const remaining = a.duration - a.currentTime
    if (!(remaining > 0 && remaining < 2)) return
    this.handoff = setTimeout(() => {
      this.handoff = null
      if (job !== this.active || !this.page.hidden || !this.want || a.seeking ||
          next !== this.staged || this.repeat === 'one' || next.track !== this.queue[this.upcoming]) return
      if (a.ended) return this.finish()
      const left = a.duration - a.currentTime
      if (this.playing && left >= 0 && left <= .025) this.select(this.upcoming)
    }, Math.max(0, remaining * 1000 / (a.playbackRate || 1) - 16))
  }
  // Neither play() nor a moving clock guarantees an active audio route.
  // Retry once from memory, never over a pause or a system interruption.
  watchStart(job) {
    if (!job.background || job.retried || this.startCheck != null || !this.want) return
    const a = this.audio, before = a.currentTime
    this.startCheck = setTimeout(() => {
      this.startCheck = null
      if (job !== this.active || !this.want || job.failed || a.seeking || a.ended) return
      job.background = false
      const state = this.env.audioSession?.state
      if (state==='interrupted' || a.muted || a.volume===0) return
      const moving = !a.paused && a.currentTime > .05 && a.currentTime !== before
      const tracks = a.audioTracks
      const silent = this.ios && (state==='inactive' ||
        tracks?.length===1 && tracks[0].enabled===false ||
        job.expectDecoded && a.webkitAudioDecodedByteCount===0)
      if (moving && !silent) return
      job.retried = job.switching = true
      if (moving) job.offset = a.currentTime
      job.route?.remove()
      job.route = null
      this.configure()
      this.start(job, job.url)
      this.metadata()
    }, 1600)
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
    clearTimeout(this.handoff)
    this.handoff = null
    if (this.audio.ended) this.finish()
    else if (this.active.background && this.want && this.active.ready) this.watchStart(this.active)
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
    this.cancelTimers()
    this.want = false
    this.audio.pause()
    this.save()
    this.notify()
  }
  seek(seconds) {
    if (!Number.isFinite(seconds) || !this.active) return
    this.cancelTimers()
    const pos = Math.min(this.duration || Infinity, Math.max(0, seconds))
    if (this.audio.readyState) this.audio.currentTime = pos
    else this.active.offset = pos
  }
  previous(remote=false) {
    if (this.index > 0) this.select(this.index - 1,true,0,remote)
    else if (this.repeat === 'all' && this.queue.length > 1) this.select(this.queue.length - 1,true,0,remote)
    else this.seek(0)
  }
  next(remote=false) { if (this.upcoming >= 0) this.select(this.upcoming,true,0,remote) }
  metadata() {
    const t = this.track
    if (!this.env.mediaSession || !t) return
    try {
      this.env.mediaSession.metadata = this.makeMetadata({
        title:t.title, artist:t.artist, album:t.album || '',
        artwork: [this.active?.art ?? this.active?.preview ?? {src:'./icon.png', sizes:'256x256', type:'image/png'}]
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
      const keepSession = this.want && this.active?.switching
      try { this.env.mediaSession.playbackState = this.playing || keepSession ? 'playing' : this.active ? 'paused' : 'none' } catch {}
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
    this.cancelTimers()
    this.want = false
    this.audio.pause()
    this.audio.removeAttribute('src')
    this.audio.load()
    this.release(this.active)
    this.release(this.staged)
    this.generation++
    this.active = this.staged = this.previousFile = null
    this.queue = []
    this.index = -1
    if (this.env.mediaSession) this.env.mediaSession.metadata = null
    this.notify()
  }
}
