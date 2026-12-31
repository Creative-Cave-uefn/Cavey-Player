// Cavey client. Native equivalents: lib/core/cloud/gdrive_session.dart,
// lib/core/cloud/vps_accounts.dart and tools/gateway/Code.gs.
import { argon2id } from 'hash-wasm'
import { GatewayError, checkAbort, decode64, makeVault, utf8, validKey } from './gateway-crypto.js'
import { DriveStore, readMedia, safeId } from './gateway-drive.js'
import { loadLibrary } from './gateway-library.js'
import { readHistory } from './gateway-history.js'

export { GatewayError }

const messages = new Map([
  ['invalid_credentials', 'Неверный логин или пароль Cavey.'],
  ['invalid_username', 'Проверьте логин Cavey.'],
  ['invalid_session', 'Войдите в Cavey заново.'],
  ['invalid_pairing', 'Код привязки просрочен или уже использован. Создайте новый на ПК.'],
  ['rate_limited', 'Слишком много запросов. Повторите через минуту.'],
  ['read_token_failed', 'Шлюз не смог получить доступ к Google Диску.'],
  ['busy', 'Шлюз Cavey занят. Попробуйте через минуту.']
])

function reject(code, status = 400) {
  throw new GatewayError(code, messages.get(code) ?? 'Шлюз Cavey временно недоступен.', status)
}

function validateServer(server) {
  const clean = String(server ?? '').trim().replace(/\/$/, '')
  if (!/^https:\/\/script\.google\.com\/macros\/s\/[\w-]+\/exec$/.test(clean)) {
    throw new GatewayError('invalid_server', 'Нужен адрес шлюза Cavey в Google Apps Script с окончанием /exec.')
  }
  return clean
}

function pairing(text) {
  try {
    text = String(text).trim()
    if (!/^caveypair:[\w-]+={0,2}$/.test(text) || text.length > 4096) reject('invalid_pairing')
    const data = JSON.parse(new TextDecoder().decode(decode64(text.slice('caveypair:'.length))))
    if (typeof data.c !== 'string' || !/^[a-f0-9]{64}$/.test(data.c)) reject('invalid_pairing')
    return {server: validateServer(data.s), code: data.c, key: validKey(data.k)}
  } catch {
    reject('invalid_pairing')
  }
}

function identity(data) {
  if (!safeId(data?.id) || typeof data?.username !== 'string' || !data.username) reject('invalid_response', 502)
  const {id, username, email = '', role = 'member', name = ''} = data
  return Object.freeze({id, username, name, email, role, identity: email || username})
}

const abort = () => new DOMException('Запрос отменён', 'AbortError')

async function wait(ms, signal) {
  checkAbort(signal)
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      signal?.removeEventListener('abort', stop)
      resolve()
    }, ms)
    function stop() {
      clearTimeout(timer)
      reject(abort())
    }
    signal?.addEventListener('abort', stop, {once: true})
  })
}

async function request(fetchFn, url, init, signals, timeout, consume) {
  const controller = new AbortController()
  const cancel = () => controller.abort()
  const active = signals.filter(Boolean)
  active.forEach(checkAbort)
  for (const signal of active) signal.addEventListener('abort', cancel, {once: true})
  const timer = setTimeout(cancel, timeout)
  try {
    const response = await fetchFn(url, {
      mode: 'cors', redirect: 'follow', credentials: 'omit',
      cache: 'no-store', referrerPolicy: 'no-referrer', ...init, signal: controller.signal
    })
    const data = await consume(response)
    checkAbort(controller.signal)
    return data
  } catch (error) {
    active.forEach(checkAbort)
    if (controller.signal.aborted) throw new GatewayError('timeout', 'Сервер не ответил вовремя.', 408)
    if (error instanceof GatewayError || error?.name === 'AbortError') throw error
    if (error instanceof SyntaxError) reject('invalid_response', 502)
    throw new GatewayError('network', 'Не удалось подключиться к Cavey. Проверьте соединение.', 503)
  } finally {
    clearTimeout(timer)
    for (const signal of active) signal.removeEventListener('abort', cancel)
  }
}

/**
 * Trusted deployment supplied by the app. A pairing string or stored session
 * can supply a deployment when none is configured, never replace a pinned one.
 * onSession receives {server, refreshToken, key, user} for sealed local storage,
 * or null on logout. The password, its proof and Drive credentials never persist.
 */
export class CaveyGateway {
  #pinned
  #fetch
  #remember
  #state = null
  #generation = 0
  #saves = Promise.resolve()

  constructor({server, onSession, fetch = globalThis.fetch} = {}) {
    this.#pinned = server ? validateServer(server) : null
    this.#fetch = fetch.bind(globalThis)
    this.#remember = onSession
  }

  get user() { return this.#state?.session.user ?? null }
  get server() { return this.#state?.session.server ?? this.#pinned }

  #server(url) {
    const server = validateServer(url ?? this.#pinned)
    if (this.#pinned && server !== this.#pinned) {
      throw new GatewayError('server_mismatch', 'Код или сохранённый вход относится к другой библиотеке Cavey.')
    }
    return server
  }

  #post(server, body) {
    // POST exactly once. Apps Script returns a redirect to a one-use JSON
    // response. text/plain avoids a CORS preflight on the script endpoint.
    return request(this.#fetch, server, {
      method: 'POST', headers: {'Content-Type': 'text/plain;charset=UTF-8'},
      body: JSON.stringify(body)
    }, [], 90000, async response => {
      const row = await response.json()
      if (!response.ok || row?.ok !== true) {
        const status = Number(row?.status) || response.status || 503
        const code = messages.has(row?.error) ? row.error : status === 429 ? 'rate_limited' : 'gateway'
        reject(code, status)
      }
      return row
    })
  }

  async #save(session) {
    if (!this.#remember) return
    const next = this.#saves.then(() => this.#remember(session))
    this.#saves = next.catch(() => {})
    try {
      await next
    } catch {
      throw new GatewayError('session_storage', 'Не удалось обновить сохранённый вход на этом устройстве.', 500)
    }
  }

  async #accept(server, key, vault, data, existing) {
    const user = identity(data.user)
    if (existing && existing.session.user.id !== user.id) reject('invalid_session', 401)
    const drive = data.drive
    if (typeof data.refreshToken !== 'string' || !data.refreshToken ||
        typeof drive?.token !== 'string' || !drive.token || !safeId(drive.store) ||
        !(Number(drive.expiresIn) > 0)) reject('invalid_response', 502)
    const session = Object.freeze({server, key, user, refreshToken: data.refreshToken})
    const update = {
      session, token: drive.token, access: data.accessToken,
      accessUntil:Date.now()+Math.max(1,Number(data.expiresIn || 900)-60)*1000,
      people: Object.values(data.people || {}).map(p => ({
        name:String(p.name || p.username || p.email || ''),identity:String(p.email || p.username || '')
      })).filter(p => p.identity),

      until: Date.now() + Math.max(1, Number(drive.expiresIn) - 120) * 1000
    }
    let state = existing
    if (!state || state.store.id !== drive.store || state.session.user.identity !== user.identity) {
      this.#state?.controller.abort()
      state = {vault, controller: new AbortController(), cache: {}}
      state.store = new DriveStore(drive.store, vault, (...args) => this.#drive(state, ...args))
    }
    Object.assign(state, update)
    this.#state = state
    await this.#save(session)
    checkAbort(state.controller.signal)
    return user
  }

  async #signIn(server, rawKey, body, expectedId) {
    const generation = ++this.#generation
    const key = validKey(rawKey)
    const vault = await makeVault(key)
    const payload = await body()
    if (generation !== this.#generation) throw abort()
    const result = await this.#post(server, payload)
    if (generation !== this.#generation) throw abort()
    if (expectedId && result.user?.id !== expectedId) reject('invalid_session', 401)
    return this.#accept(server, key, vault, result)
  }

  async login({username, password, key, server}) {
    const name = String(username ?? '').trim().toLowerCase()
    if (!name || typeof password !== 'string' || !password) reject('invalid_credentials', 401)
    return this.#signIn(this.#server(server), key, async () => {
      let proof
      const input = utf8.encode(password)
      try {
        proof = await argon2id({
          password: input, salt: utf8.encode('cavey/gateway/v1/' + name),
          memorySize: 19456, iterations: 2, parallelism: 1, hashLength: 32, outputType: 'hex'
        })
      } catch {
        throw new GatewayError('password_proof', 'Safari не смог подготовить защищённый вход. Используйте код привязки.', 500)
      } finally {
        input.fill(0)
      }
      return {a: 'login', username: name, proof}
    })
  }

  async pair(text) {
    const {server, key, code} = pairing(text)
    return this.#signIn(this.#server(server), key, () => ({a: 'pair', code}))
  }

  async restore(session) {
    if (!session?.refreshToken || typeof session.refreshToken !== 'string') reject('invalid_session', 401)
    return this.#signIn(this.#server(session.server), session.key,
      () => ({a: 'refresh', refreshToken: session.refreshToken}), session.user?.id)
  }

  #active() {
    if (!this.#state) reject('invalid_session', 401)
    return this.#state
  }

  async refresh() {
    const state = this.#active()
    if (!state.refreshing) {
      const {server, refreshToken, key} = state.session
      state.refreshing = this.#post(server, {a: 'refresh', refreshToken}).then(data => {
        checkAbort(state.controller.signal)
        return this.#accept(server, key, state.vault, data, state)
      }).catch(async error => {
        if (error.code === 'invalid_session' && this.#state === state) {
          this.#state = null
          state.controller.abort()
          await this.#save(null)
        }
        throw error
      }).finally(() => { state.refreshing = null })
    }
    return state.refreshing
  }

  async logout() {
    ++this.#generation
    const state = this.#state
    this.#state = null
    state?.controller.abort()
    const local = this.#save(null)
    if (state) {
      const {server, refreshToken} = state.session
      // An offline sign-out must still clear protected storage immediately.
      void this.#post(server, {a: 'logout', refreshToken}).catch(() => {})
    }
    await local
  }

  async #drive(state, url, range, consume, signal, priority='auto') {
    const lifetime = state.controller.signal
    let renewed = false
    for (let attempt = 0; ; attempt++) {
      checkAbort(signal)
      checkAbort(lifetime)
      if (Date.now() >= state.until) await this.refresh()
      checkAbort(lifetime)
      const token = state.token
      const headers = {Authorization: 'Bearer ' + token}
      if (range) headers.Range = `bytes=${range[0]}-${range[1] - 1}`
      try {
        return await request(this.#fetch, url, {method: 'GET', headers, priority},
          [signal, lifetime], url.endsWith('?alt=media') ? 240000 : 60000,
          async response => {
            if (response.ok) return consume(response)
            const status = response.status
            const limited = status === 429 || (status === 403 && /rateLimitExceeded/i.test(await response.text()))
            if (limited) reject('rate_limited', 429)
            if (status === 404) throw new GatewayError('file_not_found', 'Файл не найден на Google Диске.', 404)
            throw new GatewayError('drive', 'Google Диск временно не может отдать файл.', status)
          })
      } catch (error) {
        if (error.status === 401 && !renewed) {
          if (state.token === token) await this.refresh()
          renewed = true
          continue
        }
        if (attempt < 2 && (error.status === 429 || error.status >= 500)) {
          await wait(450 * (2 ** attempt), signal ?? lifetime)
          continue
        }
        throw error
      }
    }
  }

  async library(options = {}) {
    checkAbort(options.signal)
    const state = this.#active()
    const cache = state.cache
    if (!options.force && cache.index && Date.now() - cache.loadedAt < 4000) return cache.index.library
    // Opening the cached player can request several covers and audio before
    // the first sync completes. Share one catalogue fetch. Cancelling a cover
    // must not cancel the user's sync or another track's pending playback.
    if (!state.loading) {
      const job = {controller: new AbortController(), consumers: new Set()}
      state.loading = job
      const signal = job.controller.signal
      const onProgress = value => {
        for (const consumer of job.consumers) consumer.onProgress?.(value)
      }
      job.promise = Promise.resolve().then(async () => {
        checkAbort(signal)
        checkAbort(state.controller.signal)
        const index = await loadLibrary(state.store, state.session.user.identity, cache,
          {signal, onProgress, previous:options.previous})
        checkAbort(signal)
        checkAbort(state.controller.signal)
        cache.index = index
        cache.loadedAt = Date.now()
        return index.library
      }).finally(() => {
        if (state.loading === job) state.loading = null
      })
    }
    const job = state.loading
    return new Promise((resolve, reject) => {
      const consumer = {onProgress: options.onProgress}
      job.consumers.add(consumer)
      function leave() {
        job.consumers.delete(consumer)
        options.signal?.removeEventListener('abort', stop)
      }
      function stop() {
        leave()
        if (!job.consumers.size && state.loading === job) {
          state.loading = null
          job.controller.abort()
        }
        reject(abort())
      }
      options.signal?.addEventListener('abort', stop, {once:true})
      job.promise.then(value => { leave(); resolve(value) }, error => { leave(); reject(error) })
    })
  }

  async #media(input, image, options) {
    const state = this.#active()
    const id = typeof input === 'string' ? input : input?.id
    if (!state.cache.index) await this.library({signal: options.signal})
    checkAbort(state.controller.signal)
    const index = state.cache.index
    if (!index.byId.has(id)) throw new GatewayError('unknown_track', 'Трека нет в текущей библиотеке.', 404)
    const source = image ? index.artwork.get(id) : {id}
    const result = await readMedia(state.store, source, image, options)
    checkAbort(state.controller.signal)
    return result
  }

  audio(input, options = {}) { return this.#media(input, false, options) }
  cover(input, options = {}) { return this.#media(input, true, options) }

  get people() { return this.#state?.people || [] }
  get historyVersion() { return this.#state?.cache.historyVersion }

  async presence({signal}={}) {
    const state = this.#active()
    const files = await state.store.list('p',state.cache.dataFolders,signal)
    const result = []
    const visited = new Set()
    for (const f of files.sort((a,b) => b.modified-a.modified)) {
      if (f.folder || f.size === 0 || Date.now()-f.modified > 300000) continue
      const {name} = await state.vault.metadata(f)
      if (!name.startsWith('presence-')) continue
      const data = await state.store.json(f,signal)
      if (name !== 'presence-' + data.email + '.json' || visited.has(data.email)) continue
      visited.add(data.email)
      const now = data.now
      if (!now?.p || !state.cache.index?.byId.has(now.id)) continue
      result.push({name:data.name || data.email,identity:data.email,id:now.id,device:now.d || ''})
    }
    return result
  }

  async playlistArt(id, banner, options = {}) {
    const state = this.#active()
    if (!state.cache.index) await this.library({signal:options.signal})
    const playlist = state.cache.index?.library.playlists.find(p => p.id === id)
    const image = banner ? playlist?.bannerId : playlist?.coverId
    if (!safeId(image)) return null
    return readMedia(state.store,{id:image},true,options)
  }

  async #create(state,parent,name,mime,bytes) {
    if (this.#active() !== state) throw abort()
    if (state.accessUntil < Date.now()) await this.refresh()
    checkAbort(state.controller.signal)
    const id = crypto.randomUUID().replaceAll('-','')
    const body = await state.vault.create(id,parent,name,mime,bytes)
    checkAbort(state.controller.signal)
    const result = await this.#post(state.session.server,{a:'create',t:state.access,...body})
    if (result.file?.properties?.c !== id) reject('invalid_response',502)
    checkAbort(state.controller.signal)
    return id
  }
  async #folder(state,field,name) {
    const c = state.cache
    if (c[field]) return c[field]
    if (c.hub == null) reject('invalid_response',502)
    c[field] = await this.#create(state,c.hub,name,'application/vnd.google-apps.folder')
    return c[field]
  }
  async #append(state,op) {
    const folder = await this.#folder(state,'journalId','cave-journal')
    const ts = Date.now()
    const bytes = utf8.encode(JSON.stringify({ops:[{...op,ts,oid:crypto.randomUUID()}]}))
    await this.#create(state,folder,'j-' + ts + '.json','application/json',bytes)
    state.cache.loadedAt = 0
  }
  async like(id,on) {
    const state = this.#active()
    if (!state.cache.index?.byId.has(id)) throw new GatewayError('unknown_track','Трек не найден.')
    await this.#append(state,{op:'like',email:state.session.user.identity,id,on:!!on})
  }
  async setBanner(id,blob) {
    const state = this.#active()
    const playlist = state.cache.index?.library.playlists.find(p => p.id === id)
    if (!playlist?.mine) throw new GatewayError('owner','Менять обложку может владелец плейлиста.')
    let bn = ''
    if (blob) {
      const ext = {'image/png':'png','image/jpeg':'jpg','image/webp':'webp'}[blob.type]
      if (!ext || !blob.size || blob.size > 2000000) throw new GatewayError('invalid_image','Проверьте размер и формат обложки.')
      const parent = await this.#folder(state,'coverFolder','cave-covers')
      bn = await this.#create(state,parent,'banner-' + crypto.randomUUID() + '.' + ext,blob.type,
        new Uint8Array(await blob.arrayBuffer()))
    }
    await this.#append(state,{op:'setMeta',meta:{['pl:' + id]:{bn}}})
    return bn
  }

  async history(options = {}) {
    const state = this.#active()
    if (!state.cache.index) await this.library({signal: options.signal})
    checkAbort(state.controller.signal)
    const result = await readHistory(state.store, state.session.user.identity, state.cache, options)
    checkAbort(state.controller.signal)
    return result
  }
}
