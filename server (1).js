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
  visionModel: process.env.AI_VISION_MODEL || ((process.env.AI_BASE_URL || '').includes('groq.com') ? 'qwen/qwen3.6-27b' : (process.env.AI_MODEL || '')),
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
  if (type === 'tree') return `${p.path} (Folder)\n ├─ Part1\n └─ Part2\n(ข้อมูลจำลอง)`;
  if (type === 'decompile') return '-- (จำลอง) โค้ดของ ' + p.path;
  if (type === 'run_scan') return `[จำลอง] รันสแกน "${p.name}" แล้ว (โค้ด ${String(p.code).length} ตัวอักษร)\nพบ ProximityPrompt 2 จุด: ATM_1, ATM_2`;
  return 'ok';
}

// ---------- เครื่องมือของ AI ----------
const TOOLS = [
  { type: 'function', function: { name: 'game_status', description: 'ดูสถานะสดของเกมตอนนี้ (PlaceId, จำนวนผู้เล่น)', parameters: { type: 'object', properties: {} } } },
  { type: 'function', function: { name: 'request_dump', description: 'สั่งให้เกมสแกนและดัมข้อมูลแมพทั้งหมดใหม่ตอนนี้ (ใช้เวลาราว 2 นาที) ผลเก็บเป็นไฟล์', parameters: { type: 'object', properties: {} } } },
  { type: 'function', function: { name: 'run_scan', description: 'รันโค้ด Lua ในเกมที่เปิดอยู่ตอนนี้ ใช้ได้ทั้งสแกนข้อมูลสด และทำระบบต่างๆ (เช่น สเตมีนาไม่จำกัด) ใช้ return เพื่อส่งผลกลับ ต้องใส่ code เสมอ', parameters: { type: 'object', properties: { code: { type: 'string', description: 'โค้ด Lua ที่จะรัน (จำเป็น)' }, name: { type: 'string', description: 'ชื่อสแกน ใช้เป็นชื่อไฟล์ (ไม่ใส่ก็ได้)' } }, required: ['code'] } } },
  { type: 'function', function: { name: 'game_tree', description: 'ดูโครงสร้างวัตถุในเกมสดตอนนี้ตามเส้นทาง เช่น Workspace หรือ ReplicatedStorage', parameters: { type: 'object', properties: { path: { type: 'string' }, depth: { type: 'number' } } } } },
  { type: 'function', function: { name: 'decompile_script', description: 'อ่านโค้ดของสคริปต์ในเกมตามเส้นทาง (ถ้าโปรแกรมรองรับ)', parameters: { type: 'object', properties: { path: { type: 'string' } }, required: ['path'] } } },
  { type: 'function', function: { name: 'read_file', description: 'อ่านไฟล์เก่าที่เก็บไว้ หรือไฟล์ที่ผู้ใช้ส่งมา ใช้เมื่อผู้ใช้ขอดูผลเก่า/ไฟล์ที่ส่งมาเท่านั้น ห้ามใช้แทนการสแกนสด', parameters: { type: 'object', properties: { name: { type: 'string' } }, required: ['name'] } } },
  { type: 'function', function: { name: 'search_files', description: 'ค้นข้อความในไฟล์เก่าที่เก็บไว้ ใช้เมื่อผู้ใช้ขอค้นผลเก่าเท่านั้น ห้ามใช้แทนการสแกนสด', parameters: { type: 'object', properties: { query: { type: 'string' } }, required: ['query'] } } },
];
const LIVE_TOOLS = ['game_status', 'request_dump', 'run_scan', 'game_tree', 'decompile_script'];

async function runTool(u, name, args) {
  switch (name) {
    case 'game_status': return await dispatch(u, 'game_status', {});
    case 'request_dump': {
      const out = await dispatch(u, 'request_dump', {});
      return out.slice(0, 6000) + '\n(ผลดัมจะเข้าไปอยู่ในรายการไฟล์เมื่อสแกนเสร็จ ราว 2 นาที)';
    }
    case 'run_scan': {
      if (!args.code) return 'ผิดพลาด: ต้องใส่ code (โค้ด Lua) เรียกใหม่ให้ครบ';
      const nm = args.name || 'scan-' + Date.now();
      const out = await dispatch(u, 'run_scan', { name: nm, code: args.code });
      const f = saveFile(u, nm, `-- โค้ดที่รัน\n${args.code}\n\n-- ผลลัพธ์\n${out}\n`);
      return out.slice(0, 8000) + `\n[บันทึกเป็นไฟล์ ${f}]`;
    }
    case 'game_tree': {
      const out = await dispatch(u, 'tree', { path: args.path || 'Workspace', depth: Number(args.depth) || 3 });
      return out.slice(0, 8000);
    }
    case 'decompile_script': {
      if (!args.path) return 'ผิดพลาด: ต้องใส่ path';
      const out = await dispatch(u, 'decompile', { path: args.path });
      return out.slice(0, 12000);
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
const SYSTEM = `คุณเป็นผู้ช่วยลงมือทำสำหรับนักพัฒนาสคริปต์ Roblox ที่ใช้งานผ่านมือถือ ตอบเป็นภาษาไทยง่ายๆ สั้น กระชับ
กติกาสำคัญ:
1. ผู้ใช้สั่งให้ทำอะไรในเกม ให้ลงมือทำเลยด้วยเครื่องมือ ห้ามตอบแค่คำแนะนำ ห้ามบอกว่าทำไม่ได้โดยยังไม่ลอง
2. ต้องการข้อมูลสดตอนนี้ (สแกน หาตัวแปร ดูสถานะ) ให้เรียก run_scan เขียนโค้ด Lua สแกนในเกมที่เปิดอยู่ตอนนี้ ห้ามเอาไฟล์เก่ามาตอบแทน ใช้ read_file และ search_files เฉพาะเมื่อผู้ใช้ขอดูผลเก่าหรือไฟล์ที่ส่งมาเอง
3. จะทำระบบ (เช่น สเตมีนาไม่จำกัด วิ่งเร็ว กระโดดสูง ฟาร์ม) ให้ทำตามลำดับ: สแกนหาตัวแปรหรือสคริปต์ที่เกี่ยวข้องด้วย run_scan, game_tree, decompile_script แล้วเขียนโค้ดทำระบบ รันด้วย run_scan แล้วตรวจผลว่าได้ผลจริง
4. โค้ดที่ต้องทำงานต่อเนื่องให้ครอบด้วย task.spawn และลูป while ที่มี task.wait และใช้ pcall กันพัง ใช้ return ส่งผลกลับเสมอ
5. ถ้าครั้งแรกไม่สำเร็จ ให้ลองวิธีอื่นอีกอย่างน้อย 2 วิธีก่อนรายงาน ถ้าระบบถูกควบคุมจากฝั่งเซิร์ฟเวอร์จนแก้ฝั่งผู้เล่นไม่ได้ ให้บอกเหตุผลตามที่สแกนเจอจริง
6. เรียกเครื่องมือให้ครบพารามิเตอร์เสมอ (run_scan ต้องมี code)
7. สรุปผลสั้นๆ ว่าทำอะไรไปและได้ผลอย่างไร`;

async function callAI(u, messages, model) {
  let lastErr;
  for (let attempt = 0; attempt < 3; attempt++) {
    const msgs = attempt === 0 ? messages : [...messages, { role: 'user', content: '(ระบบ) เรียกเครื่องมือผิดรูปแบบ ลองใหม่ ใส่พารามิเตอร์ให้ครบ (run_scan ต้องมี code)' }];
    const res = await fetch(C.base + '/chat/completions', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + C.key },
      body: JSON.stringify({ model, messages: msgs, tools: TOOLS, tool_choice: 'auto', temperature: 0.3 }),
    });
    const text = await res.text();
    if (res.ok) {
      const j = JSON.parse(text);
      const msg = j.choices && j.choices[0] && j.choices[0].message;
      if (!msg) throw new Error('AI ตอบกลับในรูปแบบที่ไม่รู้จัก');
      return msg;
    }
    lastErr = new Error(`AI ตอบผิดพลาด (${res.status}): ${text.slice(0, 300)}`);
    if (res.status === 400 && /tool_use_failed|validation|failed_generation/i.test(text)) {
      log(u, 'error', 'AI เรียกเครื่องมือผิดรูปแบบ กำลังลองใหม่ (' + (attempt + 1) + '/3)');
      continue;
    }
    break;
  }
  throw lastErr;
}

const TEXT_EXT = /\.(txt|lua|luau|json|csv|md|log|xml|html|css|js|ts|py|ini|cfg|yml|yaml)$/i;
function loadAtt(u, id) {
  if (!/^[a-f0-9]{12}$/.test(id)) return null;
  const dir = path.join(userDir(u), 'uploads');
  let meta, buf;
  try { meta = JSON.parse(fs.readFileSync(path.join(dir, id + '.json'), 'utf8')); buf = fs.readFileSync(path.join(dir, id)); } catch (e) { return null; }
  const a = { name: meta.name, size: meta.size, type: meta.type };
  if (/^image\//.test(meta.type)) { a.image = true; a.dataUrl = `data:${meta.type};base64,` + buf.toString('base64'); }
  else if ((TEXT_EXT.test(meta.name) || /^text\//.test(meta.type)) && !buf.subarray(0, 1000).includes(0)) {
    a.text = buf.toString('utf8');
    a.saved = saveFile(u, 'ส่งมา__' + meta.name, a.text);
  }
  return a;
}

async function chatLoop(u, userText, atts) {
  const hf = path.join(userDir(u), 'chat.json');
  let hist = [];
  try { hist = JSON.parse(fs.readFileSync(hf, 'utf8')); } catch (e) { hist = []; }
  let note = '';
  const imgs = [];
  for (const a of atts) {
    if (a.image) { if (imgs.length < 3) imgs.push(a); else note += `\n[รูป ${a.name} ไม่ได้ส่งให้ดู เพราะส่งได้สูงสุด 3 รูปต่อครั้ง]`; if (imgs.includes(a)) note += `\n[รูปแนบ: ${a.name}]`; }
    else if (a.text != null) note += `\n\n[ไฟล์แนบ: ${a.name} (${a.size} ไบต์) เก็บในรายการไฟล์ชื่อ ${a.saved} อ่านต่อด้วย read_file ได้]\n${a.text.slice(0, 12000)}${a.text.length > 12000 ? '\n...(ตัดท้าย)' : ''}`;
    else note += `\n[ไฟล์แนบ: ${a.name} (${a.size} ไบต์) เป็นไฟล์ที่อ่านเป็นข้อความไม่ได้]`;
  }
  const model = imgs.length ? C.visionModel : C.model;
  const content = imgs.length
    ? [{ type: 'text', text: userText + note }, ...imgs.map((i) => ({ type: 'image_url', image_url: { url: i.dataUrl } }))]
    : userText + note;
  const messages = [{ role: 'system', content: SYSTEM }, ...hist.slice(-20), { role: 'user', content }];

  const wantsAct = /สแกน|รัน|ตอนนี้|ปัจจุบัน|ทำให้|ทำระบบ|เปิดระบบ|ใส่ระบบ|สร้างระบบ|สเตมีนา|ไม่จำกัด/.test(userText);
  const wantsLive = /สแกน|รัน|ตอนนี้|ปัจจุบัน|สด|ล่าสุด/.test(userText) && !atts.length;
  let ranLive = false, usedAny = false, nudged = false, reply = null;

  for (let round = 1; round <= C.rounds; round++) {
    const msg = await callAI(u, messages, model);
    if (!msg.tool_calls || !msg.tool_calls.length) {
      if (wantsAct && !usedAny && !nudged) {
        nudged = true;
        messages.push({ role: 'assistant', content: msg.content || '...' }, { role: 'user', content: '(ระบบ) ผู้ใช้สั่งให้ลงมือทำในเกมตอนนี้ ให้เรียกเครื่องมือเดี๋ยวนี้ ห้ามตอบแค่คำพูด' });
        log(u, 'error', 'AI ยังไม่ลงมือ กำลังสั่งซ้ำ');
        continue;
      }
      reply = msg.content || '(ไม่มีคำตอบ)';
      break;
    }
    usedAny = true;
    messages.push({ role: 'assistant', content: msg.content || '', tool_calls: msg.tool_calls });
    for (const tc of msg.tool_calls) {
      let args = {};
      try { args = JSON.parse(tc.function.arguments || '{}'); } catch (e) { args = {}; }
      const tn = tc.function.name;
      log(u, 'tool', `รอบ ${round}/${C.rounds}: AI เรียก ${tn}` + (args.name ? ` (${args.name})` : ''));
      let out;
      if ((tn === 'read_file' || tn === 'search_files') && wantsLive && !ranLive) {
        out = 'ปฏิเสธ: ผู้ใช้ต้องการข้อมูลสดตอนนี้ ต้องเรียก run_scan หรือ game_status ก่อน แล้วค่อยดูไฟล์เก่า';
        log(u, 'error', 'บล็อกการอ่านไฟล์เก่า ให้สแกนสดก่อน');
      } else {
        try { out = await runTool(u, tn, args); } catch (e) { out = 'เครื่องมือพัง: ' + e.message; }
        if (LIVE_TOOLS.includes(tn)) ranLive = true;
      }
      messages.push({ role: 'tool', tool_call_id: tc.id, content: String(out) });
    }
  }
  if (reply === null) {
    reply = `หยุดแล้ว เพราะ AI เรียกเครื่องมือครบ ${C.rounds} รอบในข้อความเดียว ลองพิมพ์ให้เจาะจงขึ้นหรือส่งใหม่อีกครั้ง`;
    log(u, 'error', 'ครบ ' + C.rounds + ' รอบ หยุดวน');
  }
  const names = atts.map((a) => a.name).join(', ');
  hist.push({ role: 'user', content: userText + (names ? `\n[แนบ: ${names}]` : '') }, { role: 'assistant', content: reply });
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
const readRaw = (req, max) => new Promise((resolve, reject) => {
  const ch = []; let n = 0;
  req.on('data', (d) => { n += d.length; if (n > max) { reject(new Error('ไฟล์ใหญ่เกิน 10MB')); return; } ch.push(d); });
  req.on('end', () => resolve(Buffer.concat(ch)));
  req.on('error', reject);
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

    if (p === '/api/upload' && req.method === 'POST') {
      const MAX = 10 * 1024 * 1024;
      if (Number(req.headers['content-length'] || 0) > MAX) { req.resume(); return send(res, 413, { error: 'ไฟล์ใหญ่เกิน 10MB' }); }
      let buf;
      try { buf = await readRaw(req, MAX); } catch (e) { return send(res, 413, { error: e.message }); }
      const name = (String(url.searchParams.get('name') || 'file').replace(/[^\w\-.\u0E00-\u0E7F]/g, '_').replace(/^\.+/, '').slice(-80)) || 'file';
      const type = String(req.headers['content-type'] || 'application/octet-stream').split(';')[0];
      const id = crypto.randomBytes(6).toString('hex');
      const dir = path.join(userDir(u), 'uploads');
      fs.mkdirSync(dir, { recursive: true });
      fs.writeFileSync(path.join(dir, id), buf);
      fs.writeFileSync(path.join(dir, id + '.json'), JSON.stringify({ name, type, size: buf.length }));
      return send(res, 200, { id, name, type, size: buf.length, image: /^image\//.test(type) });
    }

    if (p === '/api/chat' && req.method === 'POST') {
      if (!(C.base && C.key && C.model)) return send(res, 500, { error: 'ยังไม่ได้ตั้งค่า AI_BASE_URL, AI_API_KEY, AI_MODEL ที่หลังบ้าน' });
      const b = await readBody(req);
      const atts = (Array.isArray(b.attachments) ? b.attachments : []).slice(0, 5).map((a) => loadAtt(u, String((a && a.id) || ''))).filter(Boolean);
      let text = String(b.message || '').trim().slice(0, 4000);
      if (!text && atts.length) text = '(ดูไฟล์ที่แนบ)';
      if (!text) return send(res, 400, { error: 'พิมพ์ข้อความก่อน' });
      const q = quotaInfo(u);
      if (q.left <= 0) return send(res, 429, { error: 'quota', message: `ใช้ครบ ${C.limit} ข้อความของวันนี้แล้ว กลับมาใหม่พรุ่งนี้ (เที่ยงคืนเวลาไทย)`, ...q });
      const r = rt(u);
      if (r.busy) return send(res, 409, { error: 'กำลังตอบข้อความก่อนหน้าอยู่ รอสักครู่' });
      r.busy = true; u.count++; saveUsers();
      log(u, 'user', text.slice(0, 200));
      try {
        const reply = await chatLoop(u, text, atts);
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
