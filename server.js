'use strict';
// ===== หลังบ้านเว็บแชท (Node.js 18 ขึ้นไป ไม่ต้องติดตั้งแพ็กเกจเพิ่ม) =====
const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

// ---------- อ่านค่าจากไฟล์ .env (ถ้ามี) ----------
for (const fn of ['.env', 'env.txt']) {
  try {
    for (const line of fs.readFileSync(path.join(__dirname, fn), 'utf8').split(/\r?\n/)) {
      const m = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*$/);
      if (m && !(m[1] in process.env)) process.env[m[1]] = m[2].replace(/^["']|["']$/g, '');
    }
  } catch (e) { /* ไม่มีไฟล์ก็ข้าม */ }
}

const C = {
  base: (process.env.AI_BASE_URL || '').replace(/\/+$/, ''),
  key: process.env.AI_API_KEY || '',
  model: process.env.AI_MODEL || '',
  port: Number(process.env.PORT) || 3000,
  limit: Number(process.env.DAILY_LIMIT) || 30,
  mock: process.env.MOCK_TOOLS !== 'false', // true = เครื่องมือจำลอง
  rounds: 15,
  gameTimeout: 60000,
};

// ---------- เก็บข้อมูล ----------
const DATA = path.join(__dirname, 'data');
fs.mkdirSync(path.join(DATA, 'users'), { recursive: true });
const USERS_FILE = path.join(DATA, 'users.json');
let users = {}; // token -> user
try { users = JSON.parse(fs.readFileSync(USERS_FILE, 'utf8')); } catch (e) { users = {}; }
const saveUsers = () => fs.writeFileSync(USERS_FILE, JSON.stringify(users));

const today = () => new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 10); // เวลาไทย
const userDir = (u) => { const d = path.join(DATA, 'users', u.id); fs.mkdirSync(path.join(d, 'files'), { recursive: true }); return d; };
const byCode = (code) => Object.values(users).find((u) => u.code === String(code || '').toUpperCase());

function newCode() {
  const A = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  for (;;) {
    let c = '';
    for (let i = 0; i < 6; i++) c += A[crypto.randomInt(A.length)];
    if (!byCode(c)) return c;
  }
}

// ---------- สถานะของผู้ใช้แต่ละคน (คิวคำสั่งแยกตามรหัส) ----------
const RT = {};
const online = (u) => Date.now() - rt(u).lastSeen < 15000;
const rt = (u) => (RT[u.id] ||= { queue: [], cmds: {}, clients: new Set(), buf: [], lastSeen: 0, busy: false });

function log(u, kind, text) {
  const r = rt(u);
  const ev = { t: Date.now(), kind, text: String(text).slice(0, 4000) };
  r.buf.push(ev);
  if (r.buf.length > 300) r.buf.shift();
  for (const res of r.clients) res.write('data: ' + JSON.stringify(ev) + '\n\n');
}

// ---------- ไฟล์ผลสแกน ----------
function safeName(n) {
  let s = String(n || '').replace(/[^\w\-.\u0E00-\u0E7F]/g, '_').replace(/^\.+/, '').slice(0, 60);
  if (!s) s = 'scan';
  if (!/\.\w+$/.test(s)) s += '.txt';
  return s;
}
const filesDir = (u) => path.join(userDir(u), 'files');
const saveFile = (u, name, text) => { const n = safeName(name); fs.writeFileSync(path.join(filesDir(u), n), text); return n; };
const listFiles = (u) => fs.readdirSync(filesDir(u)).map((n) => {
  const st = fs.statSync(path.join(filesDir(u), n));
  return { name: n, size: st.size, time: st.mtimeMs };
}).sort((a, b) => b.time - a.time);

// ---------- คิวคำสั่งไปยังเกม ----------
function dispatch(u, type, payload) {
  const r = rt(u);
  const useMock = C.mock && !online(u);
  if (!C.mock && !online(u)) return Promise.resolve('เกมไม่ได้เชื่อมต่อ ให้ผู้ใช้รันสคริปต์เชื่อมเกมก่อน');
  const id = crypto.randomBytes(6).toString('hex');
  const cmd = { id, type, payload, state: 'queued' };
  r.queue.push(cmd);
  log(u, 'queue', `คำสั่งเข้าคิว: ${type} (#${id})`);
  return new Promise((resolve) => {
    const timer = setTimeout(() => {
      delete r.cmds[id];
      r.queue = r.queue.filter((c) => c.id !== id);
      log(u, 'error', `คำสั่ง ${type} หมดเวลา เกมไม่ตอบ`);
      resolve('หมดเวลา เกมไม่ตอบกลับ');
    }, C.gameTimeout);
    r.cmds[id] = { cmd, done: (out) => { clearTimeout(timer); delete r.cmds[id]; resolve(out); } };
    if (useMock) setTimeout(() => finishCmd(u, id, mockResult(type, payload)), 500);
  });
}
function finishCmd(u, id, output) {
  const r = rt(u);
  const c = r.cmds[id];
  if (!c) return false;
  r.queue = r.queue.filter((x) => x.id !== id);
  log(u, 'game', `ผลจากเกม (${c.cmd.type}): ` + String(output).slice(0, 300));
  c.done(String(output));
  return true;
}
function mockResult(type, p) {
  if (type === 'game_status') return JSON.stringify({ connected: true, mock: true, place: 'Mock Place', players: 1, fps: 60 });
  if (type === 'request_dump') return 'Workspace\n ├─ Map (Model)\n │   ├─ ATM_1 (Part) [ProximityPrompt]\n │   └─ ATM_2 (Part) [ProximityPrompt]\n ├─ Cars (Folder)\n │   └─ Car_01 (Model)\n └─ SpawnLocation (Part)\n(ข้อมูลจำลอง)';
  if (type === 'run_scan') return `[จำลอง] รันสแกน "${p.name}" แล้ว (โค้ด ${String(p.code).length} ตัวอักษร)\nพบ ProximityPrompt 2 จุด: ATM_1, ATM_2`;
  return 'ok';
}

// ---------- เครื่องมือของ AI ----------
const TOOLS = [
  { type: 'function', function: { name: 'game_status', description: 'ดูสถานะเกมของผู้ใช้ว่าเชื่อมต่ออยู่ไหม', parameters: { type: 'object', properties: {} } } },
  { type: 'function', function: { name: 'request_dump', description: 'ขอให้เกมส่งโครงสร้างวัตถุในแมพ (dump) กลับมา และเก็บเป็นไฟล์', parameters: { type: 'object', properties: {} } } },
  { type: 'function', function: { name: 'run_scan', description: 'ส่งสคริปต์สแกนไปรันในเกม แล้วเก็บผลเป็นไฟล์ตามชื่อ', parameters: { type: 'object', properties: { name: { type: 'string', description: 'ชื่อสแกน ใช้เป็นชื่อไฟล์' }, code: { type: 'string', description: 'โค้ด Lua ที่จะรัน' } }, required: ['name', 'code'] } } },
  { type: 'function', function: { name: 'read_file', description: 'อ่านไฟล์ผลสแกนของผู้ใช้', parameters: { type: 'object', properties: { name: { type: 'string' } }, required: ['name'] } } },
  { type: 'function', function: { name: 'search_files', description: 'ค้นข้อความในไฟล์ผลสแกนทั้งหมดของผู้ใช้', parameters: { type: 'object', properties: { query: { type: 'string' } }, required: ['query'] } } },
];

async function runTool(u, name, args) {
  switch (name) {
    case 'game_status': {
      const out = await dispatch(u, 'game_status', {});
      return out;
    }
    case 'request_dump': {
      const out = await dispatch(u, 'request_dump', {});
      const f = saveFile(u, 'dump-' + Date.now() + '.txt', out);
      return out.slice(0, 6000) + `\n[บันทึกเป็นไฟล์ ${f}]`;
    }
    case 'run_scan': {
      if (!args.name || !args.code) return 'ต้องมี name และ code';
      const out = await dispatch(u, 'run_scan', { name: args.name, code: args.code });
      const f = saveFile(u, args.name, `-- โค้ดที่รัน\n${args.code}\n\n-- ผลลัพธ์\n${out}\n`);
      return out.slice(0, 6000) + `\n[บันทึกเป็นไฟล์ ${f}]`;
    }
    case 'read_file': {
      const p = path.join(filesDir(u), safeName(args.name));
      if (!fs.existsSync(p)) return 'ไม่พบไฟล์ ' + args.name;
      return fs.readFileSync(p, 'utf8').slice(0, 8000);
    }
    case 'search_files': {
      const q = String(args.query || '').toLowerCase();
      if (!q) return 'ต้องมี query';
      const hits = [];
      for (const f of listFiles(u)) {
        const lines = fs.readFileSync(path.join(filesDir(u), f.name), 'utf8').split('\n');
        lines.forEach((l, i) => { if (hits.length < 50 && l.toLowerCase().includes(q)) hits.push(`${f.name}:${i + 1}: ${l.slice(0, 200)}`); });
      }
      return hits.length ? hits.join('\n') : 'ไม่พบข้อความนี้ในไฟล์ใดเลย';
    }
    default: return 'ไม่มีเครื่องมือชื่อ ' + name;
  }
}

// ---------- เรียก AI (รูปแบบ OpenAI-compatible) ----------
const SYSTEM = 'คุณเป็นผู้ช่วยสำหรับนักพัฒนาเกม Roblox ตอบเป็นภาษาไทยแบบสั้น กระชับ ใช้ภาษาง่าย ถ้าต้องดูข้อมูลในเกมให้เรียกเครื่องมือที่มี ห้ามเดาข้อมูลเกมเอง';

async function callAI(messages) {
  const res = await fetch(C.base + '/chat/completions', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + C.key },
    body: JSON.stringify({ model: C.model, messages, tools: TOOLS, tool_choice: 'auto' }),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`AI ตอบผิดพลาด (${res.status}): ${text.slice(0, 300)}`);
  const j = JSON.parse(text);
  const msg = j.choices && j.choices[0] && j.choices[0].message;
  if (!msg) throw new Error('AI ตอบกลับในรูปแบบที่ไม่รู้จัก');
  return msg;
}

async function chatLoop(u, userText) {
  const hf = path.join(userDir(u), 'chat.json');
  let hist = [];
  try { hist = JSON.parse(fs.readFileSync(hf, 'utf8')); } catch (e) { hist = []; }
  const messages = [{ role: 'system', content: SYSTEM }, ...hist.slice(-20), { role: 'user', content: userText }];
  let reply = null;
  for (let round = 1; round <= C.rounds; round++) {
    const msg = await callAI(messages);
    if (!msg.tool_calls || !msg.tool_calls.length) { reply = msg.content || '(ไม่มีคำตอบ)'; break; }
    messages.push({ role: 'assistant', content: msg.content || '', tool_calls: msg.tool_calls });
    for (const tc of msg.tool_calls) {
      let args = {};
      try { args = JSON.parse(tc.function.arguments || '{}'); } catch (e) { args = {}; }
      log(u, 'tool', `รอบ ${round}/${C.rounds}: AI เรียก ${tc.function.name}` + (args.name ? ` (${args.name})` : ''));
      let out;
      try { out = await runTool(u, tc.function.name, args); } catch (e) { out = 'เครื่องมือพัง: ' + e.message; }
      messages.push({ role: 'tool', tool_call_id: tc.id, content: String(out) });
    }
  }
  if (reply === null) {
    reply = `หยุดแล้ว เพราะ AI เรียกเครื่องมือครบ ${C.rounds} รอบในข้อความเดียว ลองพิมพ์ให้เจาะจงขึ้นหรือส่งใหม่อีกครั้ง`;
    log(u, 'error', 'ครบ ' + C.rounds + ' รอบ หยุดวน');
  }
  hist.push({ role: 'user', content: userText }, { role: 'assistant', content: reply });
  fs.writeFileSync(hf, JSON.stringify(hist.slice(-60)));
  return reply;
}

// ---------- เว็บเซิร์ฟเวอร์ ----------
const send = (res, code, obj) => { res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8' }); res.end(JSON.stringify(obj)); };
const readBody = (req) => new Promise((resolve, reject) => {
  let b = '';
  req.on('data', (d) => { b += d; if (b.length > 2000000) { reject(new Error('too big')); req.destroy(); } });
  req.on('end', () => { try { resolve(b ? JSON.parse(b) : {}); } catch (e) { resolve({}); } });
});
const authUser = (req, url) => users[req.headers['x-token'] || url.searchParams.get('token')] || null;
const quotaInfo = (u) => { if (u.day !== today()) { u.day = today(); u.count = 0; } return { limit: C.limit, used: u.count, left: Math.max(0, C.limit - u.count) }; };

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x');
  const p = url.pathname;
  try {
    if (req.method === 'GET' && (p === '/' || p === '/index.html')) {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      return res.end(fs.readFileSync(path.join(__dirname, 'index.html')));
    }

    // ----- สคริปต์เชื่อมเกม (bridge) -----
    if (p === '/bridge.lua' && req.method === 'GET') {
      const bu = byCode(url.searchParams.get('code'));
      res.writeHead(bu ? 200 : 404, { 'Content-Type': 'text/plain; charset=utf-8' });
      if (!bu) return res.end('warn("รหัสจับคู่ไม่ถูกต้อง ไปคัดลอกสคริปต์ใหม่จากหน้าเว็บ")');
      const proto = String(req.headers['x-forwarded-proto'] || 'https').split(',')[0];
      const origin = process.env.PUBLIC_URL || (proto + '://' + (req.headers['x-forwarded-host'] || req.headers.host));
      const lua = fs.readFileSync(path.join(__dirname, 'bridge.lua'), 'utf8');
      return res.end(lua.replace(/__SERVER__/g, () => origin).replace(/__CODE__/g, () => bu.code));
    }
    const bm = p.match(/^\/api\/b\/([A-Za-z0-9]+)\/(\w+)$/);
    if (bm) {
      const bu = byCode(bm[1]);
      if (!bu) return send(res, 404, { error: 'รหัสไม่ถูกต้อง' });
      const br = rt(bu), act = bm[2];
      if (!br.lastSeen || Date.now() - br.lastSeen > 60000) log(bu, 'game', 'เกมเชื่อมต่อแล้ว');
      br.lastSeen = Date.now();
      if (act === 'ping' || act === 'dumpstate') { if (act === 'dumpstate') await readBody(req); return send(res, 200, { ok: true }); }
      if (act === 'hello') {
        const h = await readBody(req);
        log(bu, 'game', `ข้อมูลเกม: ผู้เล่น ${h.player || '?'} | place ${h.placeId || '?'} | ${h.executor || ''}`);
        return send(res, 200, { ok: true });
      }
      if (act === 'poll') {
        const c = br.queue.find((x) => x.state === 'queued');
        if (!c) return send(res, 200, {});
        c.state = 'sent';
        let out = { id: c.id };
        if (c.type === 'run_scan') out = { id: c.id, type: 'exec', code: c.payload.code };
        else if (c.type === 'request_dump') out = { id: c.id, type: 'dump' };
        else if (c.type === 'game_status') out = { id: c.id, type: 'exec', code: 'return "PlaceId=" .. game.PlaceId .. " | players=" .. #game:GetService("Players"):GetPlayers()' };
        else out = { id: c.id, type: c.type, ...c.payload };
        return send(res, 200, out);
      }
      if (act === 'result') {
        const b = await readBody(req);
        return send(res, 200, { ok: finishCmd(bu, String(b.id), (b.ok === false ? 'ผิดพลาด: ' : '') + (b.output == null ? '' : b.output)) });
      }
      if (act === 'dump') {
        const b = await readBody(req);
        const fname = safeName(`${b.folder || 'dump'}__${b.name || 'file'}`);
        const fp = path.join(filesDir(bu), fname);
        if (Number(b.part) > 1) fs.appendFileSync(fp, String(b.content || '')); else { fs.writeFileSync(fp, String(b.content || '')); log(bu, 'game', 'รับไฟล์สแกน: ' + fname); }
        return send(res, 200, { ok: true });
      }
      return send(res, 404, { error: 'ไม่รู้จักคำสั่ง' });
    }

    // ----- ฝั่งเกม (ใช้รหัสจับคู่) -----
    if (p === '/api/game/poll' && req.method === 'GET') {
      const u = byCode(url.searchParams.get('code'));
      if (!u) return send(res, 404, { error: 'รหัสไม่ถูกต้อง' });
      const r = rt(u);
      if (!r.lastSeen) log(u, 'game', 'เกมเชื่อมต่อแล้ว');
      r.lastSeen = Date.now();
      const cmds = r.queue.filter((c) => c.state === 'queued');
      cmds.forEach((c) => { c.state = 'sent'; });
      return send(res, 200, { commands: cmds.map((c) => ({ id: c.id, type: c.type, payload: c.payload })) });
    }
    if (p === '/api/game/result' && req.method === 'POST') {
      const u = byCode(url.searchParams.get('code'));
      if (!u) return send(res, 404, { error: 'รหัสไม่ถูกต้อง' });
      const b = await readBody(req);
      return send(res, 200, { ok: finishCmd(u, String(b.id), b.output == null ? '' : b.output) });
    }

    // ----- สมัครผู้ใช้ใหม่ -----
    if (p === '/api/register' && req.method === 'POST') {
      const token = crypto.randomBytes(24).toString('hex');
      const u = { id: crypto.randomBytes(8).toString('hex'), token, code: newCode(), day: today(), count: 0 };
      users[token] = u; saveUsers(); userDir(u);
      return send(res, 200, { token, code: u.code, ...quotaInfo(u) });
    }

    // ----- ต้องมี token ตั้งแต่ตรงนี้ -----
    const u = authUser(req, url);
    if (!u) return send(res, 401, { error: 'ไม่พบผู้ใช้ กรุณารีเฟรชหน้า' });

    if (p === '/api/me' && req.method === 'GET') {
      const r = rt(u);
      let hist = [];
      try { hist = JSON.parse(fs.readFileSync(path.join(userDir(u), 'chat.json'), 'utf8')); } catch (e) { hist = []; }
      return send(res, 200, { code: u.code, ...quotaInfo(u), mock: C.mock && !online(u), configured: !!(C.base && C.key && C.model), gameOnline: online(u), history: hist.slice(-40) });
    }

    if (p === '/api/chat' && req.method === 'POST') {
      if (!(C.base && C.key && C.model)) return send(res, 500, { error: 'ยังไม่ได้ตั้งค่า AI_BASE_URL, AI_API_KEY, AI_MODEL ที่หลังบ้าน' });
      const b = await readBody(req);
      const text = String(b.message || '').trim().slice(0, 4000);
      if (!text) return send(res, 400, { error: 'พิมพ์ข้อความก่อน' });
      const q = quotaInfo(u);
      if (q.left <= 0) return send(res, 429, { error: 'quota', message: `ใช้ครบ ${C.limit} ข้อความของวันนี้แล้ว กลับมาใหม่พรุ่งนี้ (เที่ยงคืนเวลาไทย)`, ...q });
      const r = rt(u);
      if (r.busy) return send(res, 409, { error: 'กำลังตอบข้อความก่อนหน้าอยู่ รอสักครู่' });
      r.busy = true; u.count++; saveUsers();
      log(u, 'user', text.slice(0, 200));
      try {
        const reply = await chatLoop(u, text);
        log(u, 'ai', 'AI ตอบแล้ว');
        return send(res, 200, { reply, ...quotaInfo(u) });
      } catch (e) {
        u.count = Math.max(0, u.count - 1); saveUsers(); // ถ้าพัง ไม่หักโควตา
        log(u, 'error', e.message);
        return send(res, 502, { error: e.message });
      } finally { r.busy = false; }
    }

    if (p === '/api/console' && req.method === 'GET') {
      res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache', Connection: 'keep-alive' });
      const r = rt(u);
      r.buf.slice(-60).forEach((ev) => res.write('data: ' + JSON.stringify(ev) + '\n\n'));
      r.clients.add(res);
      const ka = setInterval(() => res.write(': ping\n\n'), 20000);
      req.on('close', () => { clearInterval(ka); r.clients.delete(res); });
      return;
    }

    if (p === '/api/files' && req.method === 'GET') return send(res, 200, { files: listFiles(u) });
    if (p === '/api/file' && req.method === 'GET') {
      const f = path.join(filesDir(u), safeName(url.searchParams.get('name')));
      if (!fs.existsSync(f)) return send(res, 404, { error: 'ไม่พบไฟล์' });
      return send(res, 200, { name: path.basename(f), text: fs.readFileSync(f, 'utf8') });
    }
    if (p === '/api/clear' && req.method === 'POST') {
      try { fs.unlinkSync(path.join(userDir(u), 'chat.json')); } catch (e) { /* ไม่มีก็ข้าม */ }
      return send(res, 200, { ok: true });
    }

    send(res, 404, { error: 'ไม่พบหน้านี้' });
  } catch (e) {
    send(res, 500, { error: e.message });
  }
});

server.listen(C.port, () => {
  console.log(`เปิดแล้วที่พอร์ต ${C.port} | เครื่องมือ: ${C.mock ? 'จำลอง' : 'ของจริง'} | โควตา ${C.limit}/วัน`);
  if (!(C.base && C.key && C.model)) console.log('คำเตือน: ยังไม่ได้ตั้ง AI_BASE_URL / AI_API_KEY / AI_MODEL');
});
