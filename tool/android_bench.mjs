// Нагрузочный автотест Cavey на телефоне: сам переключает треки и листает экран, а заодно меряет
// процессор (процесс, потоки, SurfaceFlinger, audioserver), профиль главного изолята Dart и трафик,
// который всё ещё идёт через сокеты Dart.
//
// Запуск (приложение собрано в profile и запущено через `flutter run --profile`):
//   node tool/android_bench.mjs <ws://127.0.0.1:PORT/TOKEN=/ws> [секунд=60] [--no-touch] [--idle]
// --no-touch — без свайпов; --idle — ничего не трогать (замер фона);
// --minimized — свернуть приложение (кнопка «Домой»), мерить с играющей музыкой и вернуть обратно.
// Переменные: ADB (путь к adb), DEVICE (serial), PKG (по умолчанию app.cavey.cave_player.dev)
import { execFileSync } from 'node:child_process';
import path from 'node:path';

const args = process.argv.slice(2);
const wsUrl = args.find((a) => a.startsWith('ws://'));
const secs = Number(args.find((a) => /^\d+$/.test(a)) ?? 60);
const minimized = args.includes('--minimized');
const idle = minimized || args.includes('--idle');
const touch = !idle && !args.includes('--no-touch');
if (!wsUrl) {
  console.error('usage: node tool/android_bench.mjs ws://127.0.0.1:PORT/TOKEN=/ws [seconds] [--no-touch] [--idle]');
  process.exit(2);
}
const ADB = process.env.ADB || path.join(process.env.LOCALAPPDATA || '', 'Android/Sdk/platform-tools/adb.exe');
const PKG = process.env.PKG || 'app.cavey.cave_player.dev';
const DEV = process.env.DEVICE ? ['-s', process.env.DEVICE] : [];
const sh = (cmd) => execFileSync(ADB, [...DEV, 'shell', cmd], { encoding: 'utf8', maxBuffer: 64 << 20 }).trim();
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// ---------- процессор из /proc ----------
const pid = sh(`pidof ${PKG}`);
if (!pid) throw new Error(`${PKG} не запущен`);
const sysPids = { surfaceflinger: sh('pidof surfaceflinger'), audioserver: sh('pidof audioserver') };
const HZ = 100;
const procJiffies = (p) => {
  const f = sh(`cat /proc/${p}/stat`).replace(/^.*\) /, '').split(' ');
  return Number(f[11]) + Number(f[12]);
};
const threadJiffies = () => {
  const out = sh(`for t in /proc/${pid}/task/*; do echo $(cat $t/stat 2>/dev/null | sed 's/.*) //' | awk '{print $12+$13}') $(cat $t/comm 2>/dev/null); done`);
  const m = new Map();
  for (const l of out.split('\n')) {
    const i = l.indexOf(' ');
    if (i < 0) continue;
    const n = Number(l.slice(0, i));
    if (!Number.isFinite(n)) continue;
    const name = l.slice(i + 1).trim();
    m.set(name, (m.get(name) || 0) + n);
  }
  return m;
};

// ---------- Dart VM service ----------
const ws = new WebSocket(wsUrl);
let id = 0;
const pending = new Map();
const call = (method, params = {}) =>
  new Promise((res, rej) => {
    const i = String(++id);
    pending.set(i, { res, rej });
    ws.send(JSON.stringify({ jsonrpc: '2.0', id: i, method, params }));
  });
ws.onmessage = (m) => {
  const d = JSON.parse(m.data);
  const p = pending.get(d.id);
  if (!p) return;
  pending.delete(d.id);
  d.error ? p.rej(d.error) : p.res(d.result);
};
await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });

const vm = await call('getVM');
const iso = (vm.isolates.find((i) => i.name === 'main') || vm.isolates[0]).id;
await call('setFlag', { name: 'profiler', value: 'true' });
await call('setFlag', { name: 'profile_period', value: '1000' }).catch(() => {});
await call('ext.dart.io.socketProfilingEnabled', { isolateId: iso, enabled: 'true' }).catch(() => {});
await call('ext.dart.io.httpEnableTimelineLogging', { isolateId: iso, enabled: 'true' }).catch(() => {});
await call('ext.dart.io.clearSocketProfile', { isolateId: iso }).catch(() => {});
await call('ext.dart.io.clearHttpProfile', { isolateId: iso }).catch(() => {});
await call('clearCpuSamples', { isolateId: iso }).catch(() => {});

// ---------- сценарий ----------
const [w, h] = (sh('wm size').match(/(\d+)x(\d+)/) || [0, 1080, 2400]).slice(1).map(Number);
const logStart = sh('date +%Y-%m-%dT%H:%M:%S');
const key = (k) => sh(`input keyevent ${k}`);
const swipe = (up) => {
  const x = Math.round(w / 2);
  const [a, b] = up ? [0.72, 0.32] : [0.32, 0.72];
  sh(`input swipe ${x} ${Math.round(h * a)} ${x} ${Math.round(h * b)} 260`);
};

if (minimized) {
  key('KEYCODE_HOME');
  await sleep(5000); // дать приложению уйти в фон
}
console.log(`Cavey bench: ${secs} с, ${minimized ? 'приложение свёрнуто' : idle ? 'без действий (фон)' : touch ? 'треки + листание' : 'только треки'}`);
const t0 = (await call('getVMTimelineMicros')).timestamp;
const p0 = procJiffies(pid);
const s0 = Object.fromEntries(Object.entries(sysPids).map(([k, p]) => [k, procJiffies(p)]));
const th0 = threadJiffies();
const start = Date.now();

if (!idle) key('KEYCODE_MEDIA_PLAY');
let step = 0;
while (Date.now() - start < secs * 1000) {
  if (!idle) {
    // каждые 6 с — следующий трек (иногда назад), между ними — листание
    if (step % 6 === 0) key(step % 24 === 18 ? 'KEYCODE_MEDIA_PREVIOUS' : 'KEYCODE_MEDIA_NEXT');
    else if (touch && step % 2 === 1) swipe(step % 4 === 1);
  }
  step++;
  await sleep(Math.max(0, start + step * 1000 - Date.now()));
}

const el = (Date.now() - start) / 1000;
if (minimized) sh(`monkey -p ${PKG} -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1`);
const t1 = (await call('getVMTimelineMicros')).timestamp;
const p1 = procJiffies(pid);
const s1 = Object.fromEntries(Object.entries(sysPids).map(([k, p]) => [k, procJiffies(p)]));
const th1 = threadJiffies();
const pct = (j) => ((j / HZ / el) * 100).toFixed(1) + '%';

// ---------- отчёт ----------
console.log('\n== процессор (100% = одно ядро)');
console.log(`приложение      ${pct(p1 - p0)}`);
for (const k of Object.keys(sysPids)) console.log(`${k.padEnd(15)} ${pct(s1[k] - s0[k])}`);
const th = [...th1.entries()].map(([k, v]) => [k, v - (th0.get(k) || 0)]).sort((a, b) => b[1] - a[1]).slice(0, 10);
console.log('потоки: ' + th.map(([k, v]) => `${k}=${pct(v)}`).join('  '));

const s = await call('getCpuSamples', { isolateId: iso, timeOriginMicros: t0, timeExtentMicros: t1 - t0 });
const name = (i) => {
  const f = s.functions[i].function;
  return (f.owner && f.owner.name ? f.owner.name + '.' : '') + (f.name || '?');
};
const url = (i) => (s.functions[i].resolvedUrl || '').replace(/^.*\/(lib|src)\//, '');
const self = new Map();
const app = new Map();
for (const smp of s.samples) {
  if (!smp.stack || !smp.stack.length) continue;
  const top = name(smp.stack[0]);
  self.set(top, (self.get(top) || 0) + 1);
  const seen = new Set();
  for (const i of smp.stack) {
    const raw = s.functions[i].resolvedUrl || '';
    if (raw.startsWith('dart:') || raw.includes('/flutter/') || raw.includes('pub.dev') || !/^(core|mobile|ui)\//.test(url(i))) continue;
    const n = `${name(i)}  [${url(i)}]`;
    if (seen.has(n)) continue;
    seen.add(n);
    app.set(n, (app.get(n) || 0) + 1);
  }
}
const busy = (s.sampleCount * s.samplePeriod) / 1e6;
console.log(`\n== главный изолят Dart: занят ~${((busy / el) * 100).toFixed(0)}% времени (${s.sampleCount} сэмплов)`);
const top = (m, n) => [...m.entries()].sort((a, b) => b[1] - a[1]).slice(0, n)
  .map(([k, v]) => `${((v * 100) / s.sampleCount).toFixed(1).padStart(5)}%  ${k}`).join('\n');
console.log('-- сами по себе\n' + top(self, 10));
console.log('-- код приложения (включая вызванное)\n' + top(app, 12));

const sp = await call('ext.dart.io.getSocketProfile', { isolateId: iso }).catch(() => ({ sockets: [] }));
const agg = new Map();
for (const x of sp.sockets || []) {
  const k = `${x.address}:${x.port}`;
  const a = agg.get(k) || { n: 0, r: 0, w: 0 };
  a.n++; a.r += x.readBytes || 0; a.w += x.writeBytes || 0;
  agg.set(k, a);
}
console.log('\n== трафик через сокеты Dart (новые соединения)');
if (!agg.size) console.log('нет');
for (const [k, v] of [...agg.entries()].sort((a, b) => b[1].r + b[1].w - a[1].r - a[1].w).slice(0, 8)) {
  console.log(`${k}  соединений ${v.n}, принято ${(v.r / 1024) | 0} КБ, отдано ${(v.w / 1024) | 0} КБ`);
}
const hp = await call('ext.dart.io.getHttpProfile', { isolateId: iso }).catch(() => ({ requests: [] }));
const hosts = new Map();
for (const r of hp.requests || []) {
  const u = new URL(r.uri);
  hosts.set(`${r.method} ${u.host}`, (hosts.get(`${r.method} ${u.host}`) || 0) + 1);
}
if (hosts.size) console.log('HTTP через dart:io: ' + [...hosts.entries()].map(([k, v]) => `${k} ×${v}`).join(', '));

const log = sh(`run-as ${PKG} tail -300 files/cave_player/logs/cave-player.log`).split('\n')
  .filter((l) => l.slice(0, 19) >= logStart);
const opened = log.filter((l) => l.includes('Включаю')).length;
const heard = log.filter((l) => /звук через \d+/.test(l)).map((l) => Number(l.match(/звук через (\d+)/)[1]));
const problems = log.filter((l) => /WARN|ERROR|звука нет|оборвался/.test(l) && !/Better Lyrics/.test(l));
console.log(`\n== журнал: треков открыто ${opened}, со звуком ${heard.length}` +
  (heard.length ? `, старт звука медиана ${heard.sort((a, b) => a - b)[heard.length >> 1]} мс` : ''));
for (const l of problems.slice(-8)) console.log('  ' + l.slice(11, 170));
ws.close();
