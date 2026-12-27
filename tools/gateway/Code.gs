/**
 * Cavey — шлюз хранилища на Google Диске (Apps Script Web App). Заменяет сервер на VPS.
 *
 * Что делает: аккаунты Cavey (Google, логин+пароль, QR, приглашения) и ВСЕ изменения файлов — от имени владельца.
 * Чего не делает: не отдаёт музыку. Читает приложение прямо с Google, коротким токеном сервисного аккаунта,
 * которому открыта на просмотр одна папка — хранилище. Большие файлы приложение передаёт прямо в Google
 * по одноразовому адресу загрузки. Ключа библиотеки здесь нет: имена, теги и содержимое — шифротекст.
 *
 * Хранилище — одна плоская папка. Каждый объект Cavey (файл или папка) — файл на Диске:
 *   name        = ID Cavey (к нему привязано шифрование, поэтому он не меняется никогда)
 *   description = зашифрованные метаданные (имя, тип, md5, свойства)
 *   properties  = c: ID Cavey, p: ID родителя, g: тег имени (HMAC), o: ID загрузившего,
 *                 f: '1' у папок, s: 't' — в корзине, 'd' — удалён
 * Удаление — пометка, а не корзина Диска: иначе другие устройства о нём не узнали бы. Чистит [cleanup].
 *
 * Свойства скрипта: READER_EMAIL (почта сервисного аккаунта), MODERATORS (логины модераторов через запятую), CLIENT_IDS (OAuth Client ID Cavey через запятую).
 * STORE_ID, SECRET и IMPORT_KEY создаёт setup(). Настройка — README.md.
 */

var API = 1;
var ACCESS_SEC = 3600;
var REFRESH_SEC = 90 * 86400;
var REFRESH_GRACE_SEC = 900; // прежний refresh живёт ещё 15 минут: ответ мог потеряться по дороге
var PAIRING_SEC = 600;
var LEASE_SEC = 60;
var MAX_FILE = 500 * 1024 * 1024;
var MAX_INLINE = 2 * 1024 * 1024;
var MIN_FREE = 200 * 1024 * 1024;
var KEEP_DELETED_DAYS = 30;
var FIELDS = 'id,name,description,properties,size,createdTime,modifiedTime,parents,sha256Checksum';
var ID_RE = /^[A-Za-z0-9_-]{8,100}$/;
var TAG_RE = /^[0-9a-f]{32,64}$/;
var HEX64 = /^[0-9a-f]{64}$/;
var EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
var LOGIN_RE = /^[a-z0-9_.-]{3,48}$/;

function P_() { return PropertiesService.getScriptProperties(); }
function get_(k) { var v = P_().getProperty(k); return v ? JSON.parse(v) : null; }
function put_(k, o) { P_().setProperty(k, JSON.stringify(o)); }
function now_() { return Math.floor(Date.now() / 1000); }
function err_(status, code) { var e = new Error(code); e.status = status; e.code = code; return e; }
function need_(ok, status, code) { if (!ok) throw err_(status, code); }

function hex_(bytes) { return bytes.map(function (b) { return ('0' + (b & 255).toString(16)).slice(-2); }).join(''); }
function sha_(s) { return hex_(Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, s, Utilities.Charset.UTF_8)); }
function hmac_(s) {
  var key = P_().getProperty('SECRET');
  need_(key, 503, 'not_configured'); // без секрета подпись была бы известна всем
  return hex_(Utilities.computeHmacSha256Signature(s, key, Utilities.Charset.UTF_8));
}
/** 256 бит случайности: четыре UUIDv4 (по 122 бита) через SHA-256 */
function random_() { return sha_(Utilities.getUuid() + Utilities.getUuid() + Utilities.getUuid() + Utilities.getUuid()); }
function b64u_(s) { return Utilities.base64EncodeWebSafe(s, Utilities.Charset.UTF_8).replace(/=+$/, ''); }
function same_(a, b) {
  a = String(a); b = String(b);
  var d = a.length ^ b.length;
  for (var i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i % (b.length || 1));
  return d === 0;
}

function locked_(f) {
  var l = LockService.getScriptLock();
  need_(l.tryLock(20000), 503, 'busy');
  try { return f(); } finally { l.releaseLock(); }
}

function limit_(key, max, sec) {
  var c = CacheService.getScriptCache(), k = 'rl_' + sha_(key);
  var n = parseInt(c.get(k) || '0', 10);
  need_(n < max, 429, 'rate_limited');
  c.put(k, String(n + 1), sec);
}

// ───────────── вход ─────────────

function doPost(e) {
  var out;
  try {
    var r = JSON.parse(e.postData.contents);
    var open = OPEN_[r.a], closed = AUTHED_[r.a];
    if (open) out = open(r);
    else if (closed) out = closed(r, authorize_(r.t));
    else throw err_(400, 'unknown_action');
    out = out || {};
    out.ok = true;
  } catch (x) {
    if (!x.code || !x.status) console.error(x && x.stack ? x.stack : String(x));
    // Подробности внутренней ошибки остаются в журнале скрипта: наружу только код
    out = { ok: false, status: x.status || 500, error: x.status ? x.code : 'internal' };
  }
  return ContentService.createTextOutput(JSON.stringify(out)).setMimeType(ContentService.MimeType.JSON);
}

function users_() {
  var all = P_().getProperties(), out = [];
  Object.keys(all).forEach(function (k) {
    if (k.indexOf('U_') === 0) { var u = JSON.parse(all[k]); u.id = k.slice(2); out.push(u); }
  });
  return out;
}
function saveUser_(u) {
  put_('U_' + u.id, { username: u.username, email: u.email || '', name: u.name || '', role: u.role, disabled: !!u.disabled, pw: u.pw || '' });
}
function public_(u) { return { id: u.id, username: u.username, email: u.email || '', name: u.name || '', role: u.role, password: !!u.pw }; }
function admin_(u) { return u.role === 'owner' || u.role === 'admin'; }

function authorize_(t) {
  var parts = String(t || '').split('.');
  need_(parts.length === 2 && same_(hmac_('access:' + parts[0]), parts[1]), 401, 'invalid_session');
  var b = JSON.parse(Utilities.newBlob(Utilities.base64DecodeWebSafe(parts[0] + '==='.slice((parts[0].length + 3) % 4))).getDataAsString());
  need_(b.x > now_(), 401, 'invalid_session');
  var u = get_('U_' + b.u);
  need_(u && !u.disabled, 401, 'invalid_session');
  u.id = b.u;
  return u;
}

/** Выдаёт вход: свои токены, токен чтения Диска и список участников (кто загрузил) */
function issue_(u) {
  var refresh = random_();
  put_('S_' + sha_(refresh), { u: u.id, x: now_() + REFRESH_SEC });
  var body = b64u_(JSON.stringify({ u: u.id, x: now_() + ACCESS_SEC }));
  var people = {};
  users_().forEach(function (p) { people[p.id] = { email: p.email, name: p.name || p.username }; });
  return {
    accessToken: body + '.' + hmac_('access:' + body), refreshToken: refresh, expiresIn: ACCESS_SEC,
    user: public_(u), people: people, drive: readToken_()
  };
}

/** Токен чтения: сервисный аккаунт видит только папку хранилища, и только на просмотр */
function readToken_() {
  var c = CacheService.getScriptCache(), hit = c.get('sa_token');
  if (hit) {
    var h = JSON.parse(hit);
    if (h.x - now_() > 900) return { token: h.t, expiresIn: h.x - now_(), store: P_().getProperty('STORE_ID') };
  }
  var reader = P_().getProperty('READER_EMAIL');
  need_(reader, 503, 'not_configured');
  // Постоянного ключа нет: владелец от своего имени просит у Google доступ сервисного аккаунта на час
  var n = now_();
  var res = UrlFetchApp.fetch('https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/' + encodeURIComponent(reader) + ':generateAccessToken', {
    method: 'post', contentType: 'application/json', muteHttpExceptions: true,
    headers: { Authorization: 'Bearer ' + ScriptApp.getOAuthToken() },
    payload: JSON.stringify({ scope: ['https://www.googleapis.com/auth/drive.readonly'], lifetime: '3600s' })
  });
  if (res.getResponseCode() !== 200) {
    console.error('Токен чтения: ' + res.getResponseCode() + ' ' + res.getContentText().slice(0, 500));
    throw err_(503, 'read_token_failed');
  }
  var j = JSON.parse(res.getContentText());
  j = { access_token: j.accessToken, expires_in: Math.floor(new Date(j.expireTime).getTime() / 1000) - n };
  c.put('sa_token', JSON.stringify({ t: j.access_token, x: n + j.expires_in }), 3000);
  return { token: j.access_token, expiresIn: j.expires_in, store: P_().getProperty('STORE_ID') };
}

function googleEmail_(idToken) {
  need_(idToken && String(idToken).length < 8192, 401, 'invalid_google_token');
  var res = UrlFetchApp.fetch('https://oauth2.googleapis.com/tokeninfo?id_token=' + encodeURIComponent(idToken), { muteHttpExceptions: true });
  need_(res.getResponseCode() === 200, 401, 'invalid_google_token');
  var i = JSON.parse(res.getContentText());
  var ids = String(P_().getProperty('CLIENT_IDS') || '').split(',').map(function (s) { return s.trim(); }).filter(String);
  need_(ids.length, 503, 'google_disabled');
  need_(ids.indexOf(i.aud) >= 0 && String(i.email_verified) === 'true' && Number(i.exp) > now_() &&
    /^(https:\/\/)?accounts\.google\.com$/.test(i.iss), 401, 'invalid_google_token');
  return String(i.email).toLowerCase();
}

/** Списывает одно использование приглашения. Вызывать под блокировкой */
function consume_(token, email) {
  need_(HEX64.test(String(token)), 403, 'invalid_invite');
  var k = 'I_' + sha_(token), i = get_(k);
  need_(i && i.uses > 0 && i.x > now_() && (!i.email || i.email === email), 403, 'invalid_invite');
  i.uses--;
  if (i.uses > 0) put_(k, i); else P_().deleteProperty(k);
  return i.role;
}

function pwHash_(id, proof) { return hmac_('pw:' + id + ':' + proof); }

var OPEN_ = {
  ping: function () { return { service: 'cavey-gateway', api: API }; },

  // proof — Argon2id от пароля, посчитанный на устройстве: сам пароль сюда не приходит
  login: function (r) {
    var name = String(r.username || '').trim().toLowerCase();
    limit_('login:' + name, 10, 60);
    var u = users_().filter(function (x) { return x.username === name; })[0];
    var ok = HEX64.test(String(r.proof)) && same_(pwHash_(u ? u.id : 'none', r.proof), (u && u.pw) || 'none');
    need_(ok && u && !u.disabled, 401, 'invalid_credentials');
    return issue_(u);
  },

  google: function (r) {
    var email = googleEmail_(r.idToken);
    return locked_(function () {
      var all = users_(), u = all.filter(function (x) { return x.email === email; })[0];
      if (!u) {
        need_(r.invite, 403, 'account_not_found');
        var role = consume_(r.invite, email);
        var base = email.split('@')[0].replace(/[^a-z0-9_.-]/g, '').slice(0, 40);
        while (base.length < 3) base += '_';
        var name = base;
        for (var i = 2; all.some(function (x) { return x.username === name; }); i++) name = base + i;
        u = { id: random_().slice(0, 32), username: name, email: email, name: '', role: role };
        saveUser_(u);
      }
      need_(!u.disabled, 401, 'invalid_credentials');
      return issue_(u);
    });
  },

  register: function (r) {
    limit_('register', 30, 60);
    var name = String(r.username || '').trim().toLowerCase();
    need_(LOGIN_RE.test(name), 400, 'invalid_username');
    need_(HEX64.test(String(r.proof)), 400, 'weak_password');
    return locked_(function () {
      need_(!users_().some(function (x) { return x.username === name; }), 409, 'username_taken');
      var u = { id: random_().slice(0, 32), username: name, name: String(r.name || '').trim().slice(0, 80), role: consume_(r.invite, '') };
      u.pw = pwHash_(u.id, r.proof);
      saveUser_(u);
      return issue_(u);
    });
  },

  pair: function (r) {
    need_(HEX64.test(String(r.code)), 401, 'invalid_pairing');
    return locked_(function () {
      var k = 'P_' + sha_(r.code), p = get_(k);
      P_().deleteProperty(k);
      need_(p && p.x > now_(), 401, 'invalid_pairing');
      var u = get_('U_' + p.u);
      need_(u && !u.disabled, 401, 'invalid_pairing');
      u.id = p.u;
      return issue_(u);
    });
  },

  refresh: function (r) {
    return locked_(function () {
      var k = 'S_' + sha_(String(r.refreshToken || '')), s = get_(k);
      need_(s && s.x > now_(), 401, 'invalid_session');
      var u = get_('U_' + s.u);
      need_(u && !u.disabled, 401, 'invalid_session');
      u.id = s.u;
      s.x = Math.min(s.x, now_() + REFRESH_GRACE_SEC);
      put_(k, s);
      sweep_();
      return issue_(u);
    });
  },

  logout: function (r) { P_().deleteProperty('S_' + sha_(String(r.refreshToken || ''))); },

  // ── перенос с VPS: действует, только пока есть свойство IMPORT_KEY ──
  importBegin: function (r) {
    importAuth_(r);
    need_(Array.isArray(r.items) && r.items.length <= 40, 400, 'invalid_import');
    var ids = {}, big = r.items.filter(function (i) { return i.size > 0; });
    function body_(i) {
      need_(ID_RE.test(i.id) && TAG_RE.test(i.nameTag) && i.meta, 400, 'invalid_import');
      var body = meta_(i.id, i.parent, i.nameTag, i.meta, i.owner || '', i.folder, i.trashed ? 't' : '');
      body.modifiedTime = i.modified;
      if (i.gid) { // на VPS файл изменился после копирования: заменяем ту же копию
        load_({ gid: i.gid, id: i.id });
        delete body.parents;
      } else {
        body.createdTime = i.created;
      }
      return body;
    }
    // Папки и пустые файлы создаём сразу: передавать в них нечего
    r.items.forEach(function (i) {
      if (!(i.size > 0)) ids[i.id] = i.gid ? Drive.Files.update(body_(i), i.gid, null, { fields: 'id' }).id
        : once_(i.id, function () { return Drive.Files.create(body_(i), null, { fields: 'id' }).id; });
    });
    var res = big.length ? UrlFetchApp.fetchAll(big.map(function (i) { return sessionRequest_(i.gid || null, body_(i), i.size); })) : [], uris = {};
    res.forEach(function (x, n) { uris[big[n].id] = x.getResponseCode() === 200 ? location_(x) : ''; });
    return { uris: uris, ids: ids };
  },
  importUsers: function (r) {
    importAuth_(r);
    var all = {}, mods = String(P_().getProperty('MODERATORS') || '').split(',').map(function (m) { return m.trim().toLowerCase(); });
    r.users.forEach(function (u) {
      if (u.role !== 'owner') u.role = mods.indexOf(u.username) >= 0 ? 'admin' : 'member';
      all['U_' + u.id] = JSON.stringify({ username: u.username, email: u.email || '', name: u.name || '', role: u.role, disabled: !!u.disabled, pw: '' });
    });
    // Хэши refresh-токенов: люди остаются в своих аккаунтах и не входят заново
    r.sessions.forEach(function (s) { all['S_' + s.hash] = JSON.stringify({ u: s.user, x: s.until }); });
    P_().setProperties(all);
    return { users: r.users.length, sessions: r.sessions.length };
  },
  importToken: function (r) { importAuth_(r); return readToken_(); }
};

function importAuth_(r) {
  var k = P_().getProperty('IMPORT_KEY');
  need_(k && same_(k, r.key), 403, 'forbidden');
}

// ───────────── хранилище ─────────────

function meta_(id, parent, tag, meta, owner, folder, state) {
  return {
    name: id, description: meta, mimeType: 'application/octet-stream', parents: [P_().getProperty('STORE_ID')],
    properties: { c: id, p: parent || '', g: tag, o: owner || '', f: folder ? '1' : '', s: state || '' }
  };
}

function sessionRequest_(gid, body, size) {
  return {
    url: 'https://www.googleapis.com/upload/drive/v3/files' + (gid ? '/' + gid : '') + '?uploadType=resumable&fields=' + encodeURIComponent(FIELDS),
    method: gid ? 'patch' : 'post',
    contentType: 'application/json; charset=UTF-8',
    headers: {
      Authorization: 'Bearer ' + ScriptApp.getOAuthToken(),
      'X-Upload-Content-Type': 'application/octet-stream', 'X-Upload-Content-Length': String(size)
    },
    payload: JSON.stringify(body), muteHttpExceptions: true
  };
}
function location_(res) { var h = res.getHeaders(); return h['Location'] || h['location'] || ''; }

function openSession_(gid, body, size) {
  var q = sessionRequest_(gid, body, size);
  var res = UrlFetchApp.fetch(q.url, q);
  if (res.getResponseCode() !== 200) {
    need_(!/storageQuotaExceeded/.test(res.getContentText()), 507, 'storage_quota_exceeded');
    throw err_(502, 'drive_rejected_' + res.getResponseCode());
  }
  var uri = location_(res);
  need_(uri, 502, 'no_upload_address');
  return uri;
}

/** Файл хранилища по ID Диска. Чужой файл владельца сюда подсунуть нельзя: проверяем папку */
function load_(r) {
  need_(ID_RE.test(String(r.gid)) && ID_RE.test(String(r.id)), 400, 'invalid_file');
  var f;
  try { f = Drive.Files.get(r.gid, { fields: FIELDS }); } catch (x) {
    if (/not found|notFound|404/i.test(String(x))) throw err_(404, 'not_found');
    throw x;
  }
  var p = f.properties || {};
  need_((f.parents || []).indexOf(P_().getProperty('STORE_ID')) >= 0 && p.c === r.id && p.s !== 'd', 404, 'not_found');
  return f;
}

function validMeta_(m) { return typeof m === 'string' && m.length > 0 && m.length <= 8192 && /^[A-Za-z0-9+\/]+=*$/.test(m); }
function millis_(f) { return new Date(f.modifiedTime).getTime(); }

/** expect — какую версию человек правил. Не та — отказ, чтобы не затереть чужую правку */
function check_(r, f) { need_(!r.expect || Number(r.expect) === millis_(f), 409, 'changed'); }

function room_(size) {
  var c = CacheService.getScriptCache(), free = c.get('free');
  if (free === null) {
    var q = Drive.About.get({ fields: 'storageQuota' }).storageQuota || {};
    free = q.limit ? String(Number(q.limit) - Number(q.usage || 0)) : 'inf';
    c.put('free', free, 300);
  }
  need_(free === 'inf' || Number(free) - size > MIN_FREE, 507, 'storage_quota_exceeded');
}

function content_(b64) {
  var bytes = Utilities.base64Decode(b64);
  need_(bytes.length <= MAX_INLINE, 413, 'use_uploads');
  return Utilities.newBlob(bytes, 'application/octet-stream');
}

function spec_(s, u) {
  need_(ID_RE.test(String(s.id)) && (!s.parent || ID_RE.test(s.parent)) && TAG_RE.test(String(s.nameTag)) && validMeta_(s.meta), 400, 'invalid_file');
  return meta_(s.id, s.parent, s.nameTag, s.meta, u.id, s.folder, '');
}

/** Повтор создания с тем же ID (ответ потерялся) не должен давать второй файл */
function once_(id, f) {
  var c = CacheService.getScriptCache(), k = 'new_' + id, hit = c.get(k);
  if (hit) return JSON.parse(hit);
  var out = f();
  c.put(k, JSON.stringify(out), 3600);
  return out;
}

var AUTHED_ = {
  me: function (r, u) { return { user: public_(u) }; },
  about: function () {
    var q = Drive.About.get({ fields: 'storageQuota' }).storageQuota || {};
    return { usedBytes: Number(q.usage || 0), limitBytes: q.limit ? Number(q.limit) : null };
  },

  create: function (r, u) {
    var body = spec_(r, u);
    limit_('new:' + u.id, 3000, 3600);
    return once_(r.id, function () {
      var blob = r.content ? content_(r.content) : null;
      if (blob) room_(blob.getBytes().length);
      return { file: blob ? Drive.Files.create(body, blob, { fields: FIELDS }) : Drive.Files.create(body, null, { fields: FIELDS }) };
    });
  },

  write: function (r, u) {
    need_(!r.meta || validMeta_(r.meta), 400, 'invalid_meta');
    var blob = r.content ? content_(r.content) : Utilities.newBlob([], 'application/octet-stream');
    function save() {
      check_(r, load_(r));
      return { file: Drive.Files.update(r.meta ? { description: r.meta } : {}, r.gid, blob, { fields: FIELDS }) };
    }
    return r.expect ? locked_(save) : save();
  },

  /** Адрес загрузки: новый файл (create) или замена содержимого (gid + id) */
  begin: function (r, u) {
    need_(r.size > 0 && r.size <= MAX_FILE, 400, 'invalid_upload');
    room_(r.size);
    limit_('new:' + u.id, 3000, 3600);
    if (r.create) {
      var body = spec_(r.create, u);
      return once_(r.create.id, function () { return { uri: openSession_(null, body, r.size) }; });
    }
    need_(!r.meta || validMeta_(r.meta), 400, 'invalid_meta');
    var change = r.meta ? { description: r.meta } : {};
    if (!r.expect) { load_(r); return { uri: openSession_(r.gid, change, r.size) }; }
    // Между выдачей адреса и концом передачи проходит время: пока один сохраняет, другому — «changed»
    return locked_(function () {
      var f = load_(r), c = CacheService.getScriptCache(), k = 'lease_' + r.gid;
      check_(r, f);
      var l = JSON.parse(c.get(k) || 'null');
      need_(!l || l.u === u.id || l.m !== millis_(f), 409, 'changed');
      var uri = openSession_(r.gid, change, r.size);
      c.put(k, JSON.stringify({ u: u.id, m: millis_(f) }), LEASE_SEC);
      return { uri: uri };
    });
  },

  patch: function (r, u) {
    var f = load_(r), p = {}, body = { modifiedTime: new Date().toISOString() };
    if (r.trashed !== undefined && r.trashed !== null) {
      need_(admin_(u) || f.properties.o === u.id, 403, 'forbidden');
      p.s = r.trashed ? 't' : '';
    }
    if (r.nameTag) { need_(TAG_RE.test(r.nameTag), 400, 'invalid_patch'); p.g = r.nameTag; }
    if (r.parent !== undefined && r.parent !== null) {
      need_((r.parent === '' || ID_RE.test(r.parent)) && r.parent !== r.id, 400, 'invalid_patch');
      p.p = r.parent;
    }
    if (r.meta) { need_(validMeta_(r.meta), 400, 'invalid_patch'); body.description = r.meta; }
    if (Object.keys(p).length) body.properties = p;
    return { file: Drive.Files.update(body, r.gid, null, { fields: FIELDS }) };
  },

  remove: function (r, u) {
    var f = load_(r);
    need_(admin_(u) || f.properties.o === u.id, 403, 'forbidden');
    return { file: Drive.Files.update({ modifiedTime: new Date().toISOString(), properties: { s: 'd' } }, r.gid, null, { fields: FIELDS }) };
  },

  /** Свой вход Cavey, без Google: задать пароль или сменить его (тогда нужен прежний, а остальные устройства выходят) */
  password: function (r, u) {
    limit_('password:' + u.id, 10, 600);
    need_(HEX64.test(String(r.proof)), 400, 'weak_password');
    return locked_(function () {
      var x = get_('U_' + u.id);
      need_(x && !x.disabled, 401, 'invalid_session');
      x.id = u.id;
      if (x.pw) {
        need_(HEX64.test(String(r.old)) && same_(pwHash_(x.id, r.old), x.pw), 403, 'wrong_password');
        dropSignIns_(x.id);
      }
      x.pw = pwHash_(x.id, r.proof);
      saveUser_(x);
      return issue_(x);
    });
  },

  pairing: function (r, u) {
    var code = random_();
    put_('P_' + sha_(code), { u: u.id, x: now_() + PAIRING_SEC });
    return { code: code, expiresIn: PAIRING_SEC };
  },

  inviteCreate: function (r, u) {
    need_(admin_(u), 403, 'forbidden');
    var uses = Number(r.uses || 20), days = Number(r.days || 14), email = String(r.email || '').trim().toLowerCase();
    need_(uses >= 1 && uses <= 200 && days >= 1 && days <= 90 && (!email || EMAIL_RE.test(email)), 400, 'invalid_invite');
    var token = random_(), i = { id: random_().slice(0, 12), role: 'member', email: email, uses: uses, x: now_() + days * 86400 };
    put_('I_' + sha_(token), i);
    return { id: i.id, token: token, usesLeft: uses, expires: i.x };
  },
  invites: function (r, u) {
    need_(admin_(u), 403, 'forbidden');
    var all = P_().getProperties();
    return {
      invites: Object.keys(all).filter(function (k) { return k.indexOf('I_') === 0; })
        .map(function (k) { return JSON.parse(all[k]); })
        .filter(function (i) { return i.x > now_(); })
        .map(function (i) { return { id: i.id, usesLeft: i.uses, expires: i.x, email: i.email }; })
    };
  },
  inviteRevoke: function (r, u) {
    need_(admin_(u), 403, 'forbidden');
    var all = P_().getProperties();
    Object.keys(all).forEach(function (k) { if (k.indexOf('I_') === 0 && JSON.parse(all[k]).id === r.id) P_().deleteProperty(k); });
  },

  members: function (r, u) {
    need_(admin_(u), 403, 'forbidden');
    return { members: users_().map(function (x) { var p = public_(x); p.disabled = !!x.disabled; return p; }) };
  },
  memberSet: function (r, u) {
    return locked_(function () {
      var x = target_(r, u);
      if (r.role !== undefined) {
        need_(u.role === 'owner' && (r.role === 'admin' || r.role === 'member'), 403, 'forbidden');
        x.role = r.role;
      }
      if (r.disabled !== undefined) x.disabled = !!r.disabled;
      saveUser_(x);
      if (x.disabled) dropSignIns_(x.id);
    });
  },
  memberRemove: function (r, u) {
    return locked_(function () {
      var x = target_(r, u);
      P_().deleteProperty('U_' + x.id);
      dropSignIns_(x.id);
    });
  },

  /** Снос библиотеки: новая пустая папка вместо старой, старая — в корзину Диска. Вернуть: wipeUndo */
  wipe: function (r, u) {
    need_(admin_(u), 403, 'forbidden');
    need_(r.confirm === 'УДАЛИТЬ' && r.store === P_().getProperty('STORE_ID'), 400, 'invalid_wipe');
    need_(!P_().getProperty('IMPORT_KEY'), 409, 'import_running');
    return locked_(function () {
      var old = P_().getProperty('STORE_ID');
      need_(r.store === old, 409, 'changed');
      var store = newStore_();
      put_('WIPED', { store: old, by: u.id, at: now_() });
      P_().setProperty('STORE_ID', store);
      Drive.Files.update({ trashed: true }, old);
      return { store: store };
    });
  }
};

/**
 * Просроченные входы, коды и приглашения. Каждое обновление входа (раз в час с устройства) оставляет запись, а места
 * в свойствах скрипта всего 500 КБ: не дожидаясь суточной уборки, убираем их здесь же, не чаще раза в полчаса
 */
function sweep_() {
  var c = CacheService.getScriptCache();
  if (c.get('swept')) return;
  c.put('swept', '1', 1800);
  var all = P_().getProperties();
  Object.keys(all).forEach(function (k) { if (/^[SPI]_/.test(k) && JSON.parse(all[k]).x < now_()) P_().deleteProperty(k); });
}

/** Кого можно менять: не владельца, не себя, а модератора — только владельцу */
function target_(r, u) {
  need_(admin_(u), 403, 'forbidden');
  var x = get_('U_' + String(r.id));
  need_(x, 404, 'not_found');
  x.id = String(r.id);
  need_(x.role !== 'owner' && x.id !== u.id && (u.role === 'owner' || x.role !== 'admin'), 403, 'forbidden');
  return x;
}
function dropSignIns_(id) {
  var all = P_().getProperties();
  Object.keys(all).forEach(function (k) { if (/^[SP]_/.test(k) && JSON.parse(all[k]).u === id) P_().deleteProperty(k); });
}

// ───────────── страница приглашения ─────────────

/** Ключ библиотеки стоит после «#»: в запрос он не попадает, его видит только браузер */
function doGet() {
  return HtmlService.createHtmlOutput(
    '<meta name="viewport" content="width=device-width,initial-scale=1"><style>body{font:16px/1.5 system-ui,sans-serif;background:#141414;color:#eee;max-width:560px;margin:0 auto;padding:40px 20px}' +
    'a{color:#f5c518}button,a.b{display:inline-block;background:#f5c518;color:#111;border:0;border-radius:10px;padding:12px 18px;font:600 16px system-ui;text-decoration:none;margin:6px 8px 0 0}</style>' +
    '<h1>Вас пригласили в Cavey</h1><ol><li>Установите Cavey: <a target="_top" href="https://github.com/Creative-Cave-uefn/Cavey-Player-Releases/releases/latest">Windows и Android</a>.</li>' +
    '<li>Откройте Cavey → «Приглашение» и вставьте ссылку на эту страницу целиком.</li><li>Войдите через Google или придумайте логин и пароль.</li></ol>' +
    '<a class="b" id="o" target="_top">Открыть в Cavey</a><p id="s"></p><p>Не пересылайте ссылку посторонним: по ней можно войти в библиотеку.</p>' +
    '<script>google.script.url.getLocation(function(l){var i=l.parameter.i||"",h=l.hash||"";' +
    'if(!/^[0-9a-f]{64}$/.test(i)||!/^k=[0-9a-f]{64}$/.test(h)){document.getElementById("s").textContent="В ссылке нет ключа библиотеки — попросите прислать её целиком.";document.getElementById("o").remove();return;}' +
    'document.getElementById("o").href="caveyplayer://invite?u="+encodeURIComponent(' + JSON.stringify(ScriptApp.getService().getUrl()) + '+"?i="+i+"#"+h);});</script>'
  ).setTitle('Приглашение в Cavey');
}

// ───────────── запускает владелец из редактора ─────────────

/** Один раз: создаёт папку хранилища и секреты, открывает папку сервисному аккаунту, включает уборку */
function setup() {
  if (!P_().getProperty('READER_EMAIL')) throw new Error('Сначала добавьте свойство READER_EMAIL (почта сервисного аккаунта)');
  if (!P_().getProperty('CLIENT_IDS')) throw new Error('Сначала добавьте свойство CLIENT_IDS');
  if (!P_().getProperty('SECRET')) P_().setProperty('SECRET', random_() + random_());
  if (!P_().getProperty('STORE_ID')) P_().setProperty('STORE_ID', newStore_());
  else share_(P_().getProperty('STORE_ID'));
  var q = Drive.About.get({ fields: 'storageQuota' }).storageQuota;
  readToken_();
  console.log('Готово. Свободно на Диске: ' + (q.limit ? Math.round((q.limit - q.usage) / 1e9) + ' ГБ' : 'без лимита'));
}

function newStore_() {
  var f = Drive.Files.create({ name: 'Cavey Storage (не менять вручную)', mimeType: 'application/vnd.google-apps.folder' }, null, { fields: 'id' });
  share_(f.id);
  return f.id;
}
function share_(id) {
  Drive.Permissions.create({ type: 'user', role: 'reader', emailAddress: P_().getProperty('READER_EMAIL') }, id, { sendNotificationEmail: false });
}

/** Возвращает библиотеку, снесённую из приложения. Работает, пока старая папка в корзине Диска (30 дней) */
function wipeUndo() {
  var w = get_('WIPED');
  if (!w) throw new Error('Снесённой библиотеки нет');
  Drive.Files.update({ trashed: false }, w.store);
  var empty = P_().getProperty('STORE_ID');
  P_().setProperty('STORE_ID', w.store);
  P_().deleteProperty('WIPED');
  Drive.Files.update({ trashed: true }, empty);
  console.log('Библиотека возвращена. Приложения подхватят её в течение часа');
}

/** Перед переносом: разрешает импорт и печатает ключ */
function importStart() {
  P_().setProperty('IMPORT_KEY', random_());
  console.log('IMPORT_KEY: ' + P_().getProperty('IMPORT_KEY'));
}
/** После переноса: закрывает импорт */
function importStop() { P_().deleteProperty('IMPORT_KEY'); console.log('Импорт закрыт'); }

/** Раз в сутки (триггер по времени): просроченные входы и файлы, удалённые больше 30 дней назад */
function cleanup() {
  var all = P_().getProperties();
  Object.keys(all).forEach(function (k) { if (/^[SPI]_/.test(k) && JSON.parse(all[k]).x < now_()) P_().deleteProperty(k); });
  var before = new Date(Date.now() - KEEP_DELETED_DAYS * 86400000).toISOString();
  var list = Drive.Files.list({
    q: "'" + P_().getProperty('STORE_ID') + "' in parents and trashed = false and properties has { key='s' and value='d' } and modifiedTime < '" + before + "'",
    pageSize: 200, fields: 'files(id)'
  }).files || [];
  list.forEach(function (f) { Drive.Files.update({ trashed: true }, f.id); }); // ещё 30 дней в корзине Диска
}

// ───────────── старая незашифрованная библиотека ─────────────

/**
 * Сверяет старую папку (свойство OLD_ROOT_ID) с хранилищем: ID файлов при переносе сохранились, поэтому
 * каждый старый файл обязан найтись по своему ID. Ничего не меняет. Итог — в журнале и в свойстве OLD_CHECK.
 */
function oldLibraryCheck() {
  var root = P_().getProperty('OLD_ROOT_ID'), have = {}, page, missing = [], total = 0, bytes = 0, foreign = 0;
  if (!root || root === P_().getProperty('STORE_ID')) throw new Error('Задайте OLD_ROOT_ID — ID старой папки Cave Player');
  do {
    var r = Drive.Files.list({ q: "'" + P_().getProperty('STORE_ID') + "' in parents and trashed = false", pageSize: 1000, pageToken: page, fields: 'nextPageToken,files(name)' });
    r.files.forEach(function (f) { have[f.name] = 1; });
    page = r.nextPageToken;
  } while (page);
  var queue = [root], seen = {};
  while (queue.length) {
    var ids = queue.splice(0, 20).filter(function (i) { return !seen[i]; });
    if (!ids.length) continue;
    ids.forEach(function (i) { seen[i] = 1; });
    page = null;
    do {
      var l = Drive.Files.list({
        q: '(' + ids.map(function (i) { return "'" + i + "' in parents"; }).join(' or ') + ') and trashed = false',
        pageSize: 1000, pageToken: page, fields: 'nextPageToken,files(id,name,mimeType,size,ownedByMe)'
      });
      l.files.forEach(function (f) {
        if (f.mimeType === 'application/vnd.google-apps.folder') { queue.push(f.id); return; }
        total++; bytes += Number(f.size || 0);
        if (!f.ownedByMe) foreign++;
        if (!have[f.id]) missing.push(f.id + '  ' + f.name);
      });
      page = l.nextPageToken;
    } while (page);
  }
  P_().setProperty('OLD_CHECK', JSON.stringify({ root: root, missing: missing.length, x: now_() + 3600 }));
  console.log('В старой папке файлов: ' + total + ' (' + Math.round(bytes / 1e9) + ' ГБ), чужих: ' + foreign + ', нет в новом хранилище: ' + missing.length);
  missing.slice(0, 300).forEach(function (m) { console.log(m); });
}

/** Убирает старую папку в корзину Диска: 30 дней её можно вернуть. Только сразу после чистой сверки */
function oldLibraryTrash() {
  var c = JSON.parse(P_().getProperty('OLD_CHECK') || '{}');
  if (c.root !== P_().getProperty('OLD_ROOT_ID') || !(c.x > now_())) throw new Error('Сначала запустите oldLibraryCheck');
  if (c.missing && P_().getProperty('OLD_ALLOW_MISSING') !== String(c.missing)) {
    throw new Error('Не перенесено файлов: ' + c.missing + '. Перенесите их или впишите это число в свойство OLD_ALLOW_MISSING');
  }
  Drive.Files.update({ trashed: true }, c.root);
  console.log('Старая библиотека в корзине. Место освободится, когда вы очистите корзину');
}
