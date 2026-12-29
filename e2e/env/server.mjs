// Local stand-in for Neon, for the end-to-end tests only: a Postgres in memory (PGlite) with the project's real
// db/schema.sql, a small Neon Auth (sign-up, email code, sign-in, session, token) and the parts of the Data API that
// the backend uses. The page and the backend themselves are the real ones. Everything is gone when it stops.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { createHmac, randomBytes, randomUUID } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { PGlite } from '@electric-sql/pglite';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const HOST = '127.0.0.1', PORT = Number(process.env.E2E_PORT) || 5290, API_PORT = PORT + 1, ME = `http://${HOST}:${PORT}`;
const read = f => fs.readFileSync(path.join(ROOT, f), 'utf8');

// ---------------------------------------------------------------- database
const db = new PGlite();
await db.exec(`create role authenticated; create schema auth; create schema neon_auth;
  create table neon_auth."user" (id uuid primary key, name text, email text unique, role text, "emailVerified" boolean default false, banned boolean);
  create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('app.uid', true), '')::uuid $$;
  grant usage on schema auth, public to authenticated;`);
await db.exec(read('backend/db/schema.sql'));

let queue = Promise.resolve(); // one connection, so one request at a time
const locked = fn => { const p = queue.then(fn, fn); queue = p.catch(() => {}); return p; };
const as = (uid, fn) => locked(async () => {
  await db.query("select set_config('app.uid', $1, false)", [uid]); await db.exec('set role authenticated');
  try { return await fn(); } finally { await db.exec('reset role'); }
});

// ---------------------------------------------------------------- Neon Auth
const accounts = new Map(), sessions = new Map(), codes = new Map(), forReset = new Set(), secret = randomBytes(32);
async function addUser(name, email, password, role = 'user', verified = false) {
  const u = { id: randomUUID(), name, email, emailVerified: verified, password };
  await locked(() => db.query('insert into neon_auth."user" (id, name, email, role, "emailVerified") values ($1,$2,$3,$4,$5)', [u.id, name, email, role, verified]));
  accounts.set(email, u); return u;
}
const pub = u => ({ id: u.id, name: u.name, email: u.email, emailVerified: u.emailVerified });
const sign = s => createHmac('sha256', secret).update(s).digest('base64url');
const enc = o => Buffer.from(JSON.stringify(o)).toString('base64url');
const token = u => { const s = enc({ alg: 'HS256' }) + '.' + enc({ sub: u.id, iss: ME, role: 'authenticated', exp: Math.floor(Date.now() / 1000) + 900 }); return s + '.' + sign(s); };
function userOf(header) {
  const [h, p, s] = String(header || '').replace(/^Bearer /, '').split('.');
  return s && sign(h + '.' + p) === s ? JSON.parse(Buffer.from(p, 'base64url')).sub : null;
}
const newCode = (email, reset = false) => { forReset[reset ? 'add' : 'delete'](email); codes.set(email, String(Math.floor(100000 + Math.random() * 900000))); };
const no = (status, code) => { throw { status, body: { code, message: code } }; };

async function auth(route, body, sid) {
  const email = String(body.email || '').toLowerCase(), u = accounts.get(email);
  const open = user => { const id = randomUUID(); sessions.set(id, user); return { cookie: `sid=${id}; Path=/; HttpOnly; SameSite=Lax`, body: { user: pub(user) } }; };
  if (route === '/get-session') return { body: sessions.has(sid) ? { user: pub(sessions.get(sid)) } : null };
  if (route === '/token') return sessions.has(sid) ? { body: { token: token(sessions.get(sid)) } } : no(401, 'UNAUTHORIZED');
  if (route === '/sign-out') { sessions.delete(sid); return { body: { success: true } }; }
  if (route === '/sign-up/email') {
    if (String(body.password || '').length < 8) no(400, 'PASSWORD_TOO_SHORT');
    if (!u) { const n = await addUser(body.name, email, body.password); newCode(email); return { body: { user: pub(n) } }; }
    return { body: { user: { ...pub(u), emailVerified: false } } }; // Neon answers the same way for a registered email
  }
  if (route === '/sign-in/email') {
    if (!u || u.password !== body.password) no(401, 'INVALID_EMAIL_OR_PASSWORD');
    if (!u.emailVerified) { newCode(email); no(403, 'EMAIL_NOT_VERIFIED'); }
    return open(u);
  }
  if (route === '/email-otp/send-verification-otp') { if (u) newCode(email, body.type === 'forget-password'); return { body: { success: true } }; }
  if (route === '/email-otp/verify-email') {
    if (!u || forReset.has(email) || codes.get(email) !== body.otp) no(400, 'INVALID_OTP');
    codes.delete(email); u.emailVerified = true;
    await locked(() => db.query('update neon_auth."user" set "emailVerified" = true where id = $1', [u.id]));
    return open(u);
  }
  if (route === '/email-otp/reset-password') {
    if (String(body.password || '').length < 8) no(400, 'PASSWORD_TOO_SHORT');
    if (!u || !forReset.has(email) || codes.get(email) !== body.otp) no(400, 'INVALID_OTP');
    codes.delete(email); u.password = body.password; u.emailVerified = true;
    await locked(() => db.query('update neon_auth."user" set "emailVerified" = true where id = $1', [u.id]));
    return { body: { success: true } };
  }
  no(404, 'NOT_FOUND');
}

// ---------------------------------------------------------------- Data API (PostgREST)
const name = s => /^[a-z_][a-z0-9_]*$/.test(s) ? s : no(400, 'BAD_NAME');
async function data(method, url, body, uid) {
  const p = url.pathname.slice('/data/'.length), keys = Object.keys(body), vals = keys.map(k => body[k]);
  const filters = [...url.searchParams].filter(([k]) => k !== 'select');
  const where = from => filters.map(([k], i) => `${name(k)} = $${from + i + 1}`).join(' and '), args = filters.map(([, v]) => v.replace(/^eq\./, ''));
  const rows = async (sql, a) => (await db.query(sql, a)).rows.map(r => r.j);
  try {
    return await as(uid, async () => {
      if (p.startsWith('rpc/')) return (await db.query(`select to_json(public.${name(p.slice(4))}(${keys.map((k, i) => `${name(k)} => $${i + 1}`).join(', ')})) as j`, vals)).rows[0].j;
      const table = name(p);
      if (method === 'POST') return rows(`insert into ${table} as t (${keys.map(name).join(', ')}) values (${keys.map((_, i) => '$' + (i + 1)).join(', ')}) returning row_to_json(t) as j`, vals);
      if (method === 'PATCH') return rows(`update ${table} as t set ${keys.map((k, i) => `${name(k)} = $${i + 1}`).join(', ')} where ${where(keys.length)} returning row_to_json(t) as j`, [...vals, ...args]);
      const cols = url.searchParams.get('select').split(',').map(c => c === '*' ? c : name(c)).join(', ');
      return rows(`select row_to_json(x) as j from (select ${cols} from ${table} where ${where(0)}) x`, args);
    });
  } catch (e) {
    if (e.status) throw e;
    throw { status: e.code === '42501' ? 403 : e.code === '42883' ? 404 : 400, body: { code: e.code === '42883' ? 'PGRST202' : e.code, message: e.message } };
  }
}

// ---------------------------------------------------------------- the page, with its addresses pointed here
function page() {
  let s = read('frontend/index.html');
  for (const [from, to] of [[/const AUTH = '[^']+'/, `const AUTH = '${ME}/auth'`], [/const DATA = '[^']+'/, `const DATA = '${ME}/data'`], [/const API = [\s\S]*?;\n/, `const API = 'http://${HOST}:${API_PORT}';\n`]]) {
    if (!from.test(s)) throw new Error('The page no longer has ' + from + '; update e2e/env/server.mjs');
    s = s.replace(from, to);
  }
  return s;
}

const TYPES = { '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.mp4': 'video/mp4' };
http.createServer(async (req, res) => {
  const out = (status, body, extra = {}) => { res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', ...extra }); res.end(JSON.stringify(body)); };
  try {
    const url = new URL(req.url, ME), p = url.pathname; let raw = '';
    for await (const c of req) raw += c;
    const body = raw ? JSON.parse(raw) : {};
    if (p === '/health') return out(200, { ok: await fetch(`http://${HOST}:${API_PORT}/health`).then(r => r.ok) });
    if (p === '/') { res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' }); return res.end(page()); }
    if (p.startsWith('/auth/')) {
      const r = await auth(p.slice(5), body, /(?:^|; )sid=([^;]+)/.exec(req.headers.cookie || '')?.[1]);
      return out(200, r.body, r.cookie ? { 'Set-Cookie': r.cookie } : {});
    }
    if (p.startsWith('/data/')) { const uid = userOf(req.headers.authorization); return uid ? out(200, await data(req.method, url, body, uid)) : out(401, { code: 'PGRST301', message: 'JWT' }); }
    // Only for the tests: reading the emailed code, adding a team member, and moving a deal's start back in time.
    if (p === '/test/code') return out(200, { code: codes.get(url.searchParams.get('email')) || null });
    if (p === '/test/team') { await addUser(body.name, body.email, body.password, 'admin', true); return out(200, {}); }
    if (p === '/test/age') {
      const r = await locked(() => db.query(`update deals d set closed_at = closed_at - make_interval(days => $2) from businesses b where b.id = d.business_id and b.name = $1 and d.status = 'closed'`, [body.business, body.days]));
      return out(200, { changed: r.affectedRows });
    }
    const file = path.normalize(path.join(ROOT, 'frontend', decodeURIComponent(p)));
    if (TYPES[path.extname(file)] && file.startsWith(path.join(ROOT, 'frontend') + path.sep) && path.basename(file) !== 'server.js' && fs.existsSync(file)) { res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] }); return res.end(fs.readFileSync(file)); }
    out(404, { code: 'NOT_FOUND', message: 'NOT_FOUND' });
  } catch (e) { if (!e.status) console.error(e); out(e.status || 500, e.body || { code: 'SERVER', message: String(e?.message) }); }
}).listen(PORT, HOST);

// The real backend, as its own process.
const api = spawn(process.execPath, ['server.js'], { cwd: path.join(ROOT, 'backend'), stdio: 'inherit',
  env: { PATH: process.env.PATH, PORT: String(API_PORT), IP_RATE: process.env.E2E_IP_RATE || '5000', NEON_DATA_API_URL: ME + '/data', NEON_AUTH_URL: ME + '/auth' } });
for (const s of ['SIGINT', 'SIGTERM', 'exit']) process.on(s, () => { api.kill(); if (s !== 'exit') process.exit(0); });
