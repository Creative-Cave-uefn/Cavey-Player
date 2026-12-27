// Стенд для тестов: настоящий Code.gs поверх имитации Apps Script и Google Диска.
// node mock.mjs PORT — печатает «ready». Поиск по Диску нарочно отстаёт на LAG мс, как у Google.
import http from 'node:http';
import vm from 'node:vm';
import fs from 'node:fs';
import crypto from 'node:crypto';

const port = Number(process.argv[2]), LAG = Number(process.env.LAG ?? 700);
const base = `http://127.0.0.1:${port}`;
const files = new Map(), sessions = new Map(), props = new Map(), cache = new Map(), results = new Map();
let limit = 10e9, dropCreate = 0, dropChunk = 0;
let last = 0;
const now = () => (last = Math.max(Date.now(), last + 1)); // время изменения всегда растёт
const iso = (ms) => new Date(ms).toISOString();
const rid = () => crypto.randomBytes(20).toString('base64url');
const used = () => [...files.values()].reduce((n, f) => n + f.data.length, 0);

function view(f) {
  return { id: f.id, name: f.name, description: f.description, mimeType: f.mimeType, properties: { ...f.properties }, parents: f.parents, trashed: f.trashed,
    size: String(f.data.length), createdTime: iso(f.created), modifiedTime: iso(f.modified), ownedByMe: true,
    sha256Checksum: crypto.createHash('sha256').update(f.data).digest('hex') };
}
function save(id, meta, data) {
  let f = files.get(id);
  if (!f) { f = { id, data: Buffer.alloc(0), created: Date.parse(meta.createdTime) || now(), properties: {}, trashed: false, hist: [], born: Date.now() }; files.set(id, f); }
  else f.hist.push([Date.now(), view(f)]);
  const { properties, createdTime, modifiedTime, ...rest } = meta;
  Object.assign(f, rest); Object.assign(f.properties, properties);
  for (const [k, v] of Object.entries(f.properties)) if (Buffer.byteLength(k + v) > 124) throw new Error('property too long');
  if (data) { if (used() - f.data.length + data.length > limit) throw new Error('storageQuotaExceeded'); f.data = data; }
  f.modified = modifiedTime ? Date.parse(modifiedTime) : now();
  f.at = Date.now();
  return view(f);
}
function indexed(f) { // что видит поиск: состояние LAG мс назад
  const then = Date.now() - LAG;
  if (f.at <= then) return view(f);
  if (f.born > then) return null;
  return f.hist.find(([t]) => t > then)[1]; // каким файл был до первой ещё не видимой правки
}
function list(q, size, token) {
  const parents = [...q.matchAll(/'([^']+)' in parents/g)].map((m) => m[1]);
  const after = q.match(/modifiedTime > '([^']+)'/)?.[1];
  const since = q.match(/modifiedTime >= '([^']+)'/)?.[1], until = q.match(/modifiedTime < '([^']+)'/)?.[1];
  const all = [...files.values()].map(indexed).filter((f) => f && !f.trashed && f.parents?.some((p) => parents.includes(p)) && (!after || f.modifiedTime > after) && (!since || f.modifiedTime >= since) && (!until || f.modifiedTime < until));
  const from = Number(token || 0);
  return { files: all.slice(from, from + size), nextPageToken: from + size < all.length ? String(from + size) : undefined };
}
const response = (code, body, headers = {}) => ({ getResponseCode: () => code, getContentText: () => (typeof body === 'string' ? body : JSON.stringify(body)), getHeaders: () => headers });
function fetchMock(url, o = {}) {
  const u = new URL(url);
  if (u.pathname.endsWith(':generateAccessToken')) return o.headers.Authorization === 'Bearer owner-token' && u.pathname.includes('sa%40test')
    ? response(200, { accessToken: 'read-token', expireTime: iso(Date.now() + 3600e3) }) : response(403, {});
  if (u.pathname === '/tokeninfo') {
    const [email, aud] = (u.searchParams.get('id_token') || '').split('|');
    return aud ? response(200, { email, aud, email_verified: 'true', exp: Date.now() / 1000 + 600, iss: 'https://accounts.google.com' }) : response(400, {});
  }
  if (u.pathname.startsWith('/upload/drive/v3/files')) {
    const id = u.pathname.split('/')[5], sid = rid(), size = Number(o.headers['X-Upload-Content-Length']);
    if (used() + size > limit) return response(403, 'storageQuotaExceeded');
    sessions.set(sid, { id: id || rid(), meta: JSON.parse(o.payload), size, got: Buffer.alloc(0) });
    return response(200, '', { Location: `${base}/session/${sid}` });
  }
  throw new Error('unexpected fetch ' + url);
}
const bytes = (b) => [...b].map((x) => (x > 127 ? x - 256 : x));
const blob = (d) => ({ getBytes: () => d, getDataAsString: () => Buffer.from(d).toString() });
const ctx = vm.createContext({
  console: { log() {}, error: (...a) => process.stderr.write(a.join(' ') + '\n') },
  PropertiesService: { getScriptProperties: () => ({ getProperty: (k) => props.get(k) ?? null, setProperty: (k, v) => {
    if (Buffer.byteLength(v) > 9216) throw new Error('property value too large'); props.set(k, v); },
    deleteProperty: (k) => props.delete(k), getProperties: () => Object.fromEntries(props), setProperties: (o) => Object.entries(o).forEach(([k, v]) => props.set(k, v)) }) },
  CacheService: { getScriptCache: () => ({ get: (k) => { const c = cache.get(k); return c && c[1] > Date.now() ? c[0] : null; }, put: (k, v, s) => {
    if (k.length > 250 || v.length > 100000) throw new Error('cache limit'); cache.set(k, [v, Date.now() + s * 1000]); } }) },
  LockService: { getScriptLock: () => ({ tryLock: () => true, releaseLock() {} }) },
  ContentService: { MimeType: { JSON: 1 }, createTextOutput: (t) => ({ setMimeType: () => t }) },
  ScriptApp: { getOAuthToken: () => 'owner-token', getService: () => ({ getUrl: () => base + '/gateway' }) },
  UrlFetchApp: { fetch: fetchMock, fetchAll: (l) => l.map((r) => fetchMock(r.url, r)) },
  Utilities: {
    getUuid: () => crypto.randomUUID(), Charset: { UTF_8: 1 }, DigestAlgorithm: { SHA_256: 1 },
    computeDigest: (_, s) => bytes(crypto.createHash('sha256').update(s).digest()),
    computeHmacSha256Signature: (s, k) => bytes(crypto.createHmac('sha256', k).update(s).digest()),
    base64EncodeWebSafe: (d) => Buffer.from(d).toString('base64').replaceAll('+', '-').replaceAll('/', '_'),
    base64DecodeWebSafe: (s) => { if (s.length % 4) throw new Error('padding'); return Buffer.from(s, 'base64url'); },
    base64Decode: (s) => Buffer.from(s, 'base64'), newBlob: (d) => blob(d),
  },
  Drive: {
    About: { get: () => ({ storageQuota: { limit: String(limit), usage: String(used()) } }) },
    Files: {
      get: (id) => { if (!files.has(id)) throw new Error('File not found: ' + id); return view(files.get(id)); },
      create: (m, b) => save(rid(), m, b && Buffer.from(b.getBytes())),
      update: (m, id, b) => { if (!files.has(id)) throw new Error('File not found'); return save(id, m, b && Buffer.from(b.getBytes())); },
      list: (o) => list(o.q, o.pageSize, o.pageToken),
    },
    Permissions: { create() {} },
  },
});
vm.runInContext(fs.readFileSync(new URL('./Code.gs', import.meta.url), 'utf8'), ctx);
props.set('READER_EMAIL', 'sa@test');
props.set('MODERATORS', 'mod');
props.set('CLIENT_IDS', 'desktop,android');
vm.runInContext('setup()', ctx);

http.createServer((req, res) => {
  const parts = [];
  req.on('data', (d) => parts.push(d));
  req.on('end', () => {
    const body = Buffer.concat(parts), u = new URL(req.url, base);
    const send = (code, b = '', h = {}) => { res.writeHead(code, h); res.end(Buffer.isBuffer(b) || typeof b === 'string' ? b : JSON.stringify(b)); };
    try {
      if (u.pathname === '/gateway') {
        ctx.__e = { postData: { contents: body.toString() } };
        const action = JSON.parse(body).a, out = vm.runInContext('doPost(__e)', ctx), k = rid();
        if (action === 'create' && dropCreate > 0) { dropCreate--; return req.socket.destroy(); }
        results.set(k, out);
        return send(302, '', { location: `${base}/result/${k}` });
      }
      if (u.pathname.startsWith('/result/')) return send(200, results.get(u.pathname.slice(8)));
      if (u.pathname === '/test') { // управление из тестов
        const c = JSON.parse(body);
        if (c.limitFree !== undefined) { limit = used() + c.limitFree; cache.delete('free'); }
        if (c.dropCreate) dropCreate = c.dropCreate;
        if (c.dropChunk) dropChunk = c.dropChunk;
        if (c.run) { ctx.__a = c.args || []; return send(200, { result: vm.runInContext(c.run, ctx) ?? null }); }
        if (c.prop) props.set(c.prop, c.value);
        return send(200, { files: files.size });
      }
      if (u.pathname.startsWith('/session/')) {
        const s = sessions.get(u.pathname.slice(9)), m = req.headers['content-range'].match(/^bytes (?:\*|(\d+)-(\d+))\/(\d+)$/);
        if (!s) return send(404);
        if (Number(m[3]) !== s.size) return send(400);
        if (m[1] !== undefined && !s.done) {
          if (Number(m[1]) !== s.got.length) return send(400, 'offset');
          s.got = Buffer.concat([s.got, body]);
          if (s.got.length < s.size && s.got.length % 262144) return send(400, 'chunk size');
          if (s.got.length === s.size) s.done = save(s.id, s.meta, s.got);
          if (dropChunk > 0) { dropChunk--; return req.socket.destroy(); }
        }
        return s.done ? send(200, s.done) : send(308, '', s.got.length ? { range: `bytes=0-${s.got.length - 1}` } : {});
      }
      if (req.headers.authorization !== 'Bearer read-token') return send(401);
      if (u.pathname === '/drive/v3/files') return send(200, list(u.searchParams.get('q'), Number(u.searchParams.get('pageSize')), u.searchParams.get('pageToken')));
      const f = files.get(u.pathname.split('/').pop());
      if (!f || f.trashed) return send(404);
      if (u.searchParams.get('alt') !== 'media') return send(200, view(f));
      const r = (req.headers.range || '').match(/^bytes=(\d+)-(\d*)$/);
      if (!r) return send(200, f.data);
      if (Number(r[1]) >= f.data.length) return send(416);
      const end = Math.min(r[2] ? Number(r[2]) + 1 : f.data.length, f.data.length);
      send(206, f.data.subarray(Number(r[1]), end), { 'content-range': `bytes ${r[1]}-${end - 1}/${f.data.length}` });
    } catch (e) { process.stderr.write(String(e.stack) + '\n'); send(500, 'mock'); }
  });
}).listen(port, '127.0.0.1', () => console.log('ready'));
