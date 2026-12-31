// MiniVest API: a secure layer between the web page and Neon (Data API).
//
// The page sends the user's Neon Auth JWT as "Authorization: Bearer ...". This service checks the request
// (origin, rate limit, token shape and expiry, every field and file) and only then forwards it to the Neon
// Data API with the SAME token. Neon verifies the token's signature and row-level security decides what the
// user may see or change, so a bug here can never give a user more than their own rights. No dependencies.
//
// Environment variables (Railway):
//   NEON_DATA_API_URL  https://...apirest...neon.tech/neondb/rest/v1   (required)
//   NEON_AUTH_URL      https://...neonauth...neon.tech/neondb/auth      (the token's "iss" must be on its host)
//   ALLOWED_ORIGINS    comma-separated origins that may call the API, e.g. https://minivest.up.railway.app
//   IP_RATE            requests per minute from one address (default 360); the end-to-end tests raise it, because all their users share one
//   PORT               provided by Railway
'use strict';
const http = require('http');
const V = require('./validate');
const { Bad } = V;

const DATA = (process.env.NEON_DATA_API_URL || '').replace(/\/+$/, '');
const AUTH = (process.env.NEON_AUTH_URL || '').replace(/\/+$/, '');
const ORIGINS = new Set((process.env.ALLOWED_ORIGINS || '').split(',').map(s => s.trim().replace(/\/+$/, '')).filter(Boolean));
const LOCAL = /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/; // local development only
const MAX_BODY = Math.ceil(V.MAX_FILE * 4 / 3) + 64 * 1024; // a 4 MB file in base64 plus the JSON around it
const RATE = 120, IP_RATE = Number(process.env.IP_RATE) || 360, UPLOADS = 12, WINDOW = 60000; // requests per minute

// ---------------------------------------------------------------- rate limit
const hits = new Map();
function limit(key, max) {
  const now = Date.now();
  if (hits.size > 5000) for (const [k, v] of hits) if (!v.length || now - v[v.length - 1] > WINDOW) hits.delete(k);
  const h = (hits.get(key) || []).filter(t => now - t < WINDOW);
  if (h.length >= max) { hits.set(key, h); throw new Bad(429, 'RATE_LIMIT', 'Too many requests, try again in a minute'); }
  h.push(now); hits.set(key, h);
}

// ---------------------------------------------------------------- token
// Claims are read unverified: Neon checks the signature. This only rejects junk early and keys the rate limit.
function claims(token) {
  let c;
  try { c = JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString()); } catch { c = null; }
  if (token.split('.').length !== 3 || !c || typeof c.sub !== 'string') throw new Bad(401, 'NO_SESSION', 'Invalid token');
  if (typeof c.exp !== 'number' || c.exp * 1000 < Date.now()) throw new Bad(401, 'NO_SESSION', 'Token expired');
  if (AUTH) { let host = ''; try { host = new URL(String(c.iss)).host; } catch {} if (host !== new URL(AUTH).host) throw new Bad(401, 'NO_SESSION', 'Wrong issuer'); }
  return c;
}

// ---------------------------------------------------------------- Neon
async function neon(token, path, method = 'GET', body) {
  let res;
  try {
    res = await fetch(DATA + path, {
      method, body: body === undefined ? undefined : JSON.stringify(body), signal: AbortSignal.timeout(25000),
      headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json', Accept: 'application/json', Prefer: 'return=representation' },
    });
  } catch { throw new Bad(502, 'UPSTREAM', 'The database did not answer. Try again.'); }
  let data = null;
  try { data = await res.json(); } catch {}
  if (!res.ok) {
    // Neon's own code and message are passed on: the database functions raise codes such as BAD_ID or NOT_APPROVED.
    const status = [400, 401, 403, 404, 409, 413].includes(res.status) ? res.status : res.status >= 500 ? 502 : 400;
    throw new Bad(status, String(data?.code || 'HTTP_' + res.status), String(data?.message || 'Request failed'));
  }
  return data;
}
const rpc = (token, fn, args = {}) => neon(token, '/rpc/' + fn, 'POST', args);
const q = s => encodeURIComponent(s);

async function me(token, uid) {
  const [b] = await neon(token, `/businesses?select=*&owner_user_id=eq.${q(uid)}`);
  const [i] = b ? [] : await neon(token, `/investors?select=*&user_id=eq.${q(uid)}`);
  const row = b || i;
  if (!row) return null;
  const [kyc, docs, interests, look] = await Promise.all([
    neon(token, `/owner_kyc?select=full_name,id_number&user_id=eq.${q(uid)}`),
    neon(token, b ? `/business_documents?select=id,kind,file_name,mime_type,size_bytes,uploaded_at&business_id=eq.${q(row.id)}`
      : `/investor_documents?select=id,kind,file_name,mime_type,size_bytes,uploaded_at&investor_id=eq.${q(row.id)}`),
    // PGRST202: db/migrations/001_deal_chat.sql has not run on this database yet; the rest of the account still works.
    i ? rpc(token, 'my_interests') : rpc(token, 'business_interests').catch(e => { if (e.code === 'PGRST202') return null; throw e; }),
    // null until db/migrations/009_own_design.sql, or 013_investor_page.sql for an investor, has run
    b && 'design' in b ? rpc(token, 'my_design') : i && 'page' in i ? rpc(token, 'my_page') : null,
  ]);
  return { role: b ? 'biz' : 'inv', row, kyc: kyc[0] || null, docs, interests, look };
}

async function saveProfile(token, uid, role, body) {
  const [table, key, row] = role === 'biz' ? ['businesses', 'owner_user_id', V.businessRow(body)] : ['investors', 'user_id', V.investorRow(body)];
  const [existing] = await neon(token, `/${table}?select=id&${key}=eq.${q(uid)}`);
  const res = existing ? await neon(token, `/${table}?id=eq.${q(existing.id)}`, 'PATCH', row) : await neon(token, `/${table}`, 'POST', row);
  if (!res?.[0]) throw new Bad(409, 'LOCKED', 'LOCKED'); // row-level security refused: under review or already approved
  return res[0];
}

// ---------------------------------------------------------------- routes
async function route(method, url, body, token, uid) {
  const p = url.pathname.replace(/\/+$/, '');
  const is = (m, path) => method === m && p === path;
  const team = p.match(/^\/api\/team\/(biz|inv)$/);
  const doc = p.match(/^\/api\/documents\/(\d{1,15})$/);
  const photo = p.match(/^\/api\/photos\/(\d{1,15})(\/remove)?$/);
  const deal = p.match(/^\/api\/deals\/(\d{1,15})\/(answer|chat|messages|contract|propose|accept|sign|end|deposit|reports)$/);
  const rep = p.match(/^\/api\/deals\/(\d{1,15})\/reports\/(\d{1,2})\/(file|audit|pay)$/);
  const annual = p.match(/^\/api\/annual-checkout\/([^/]{1,64})$/);
  const pay = p.match(/^\/api\/checkout\/([^/]{1,64})$/);

  if (is('GET', '/api/me')) return me(token, uid);
  if (is('GET', '/api/is-team')) return rpc(token, 'is_team');
  if (is('PUT', '/api/profile/biz')) return saveProfile(token, uid, 'biz', body);
  if (is('PUT', '/api/profile/inv')) return saveProfile(token, uid, 'inv', body);
  if (is('PUT', '/api/kyc')) { const k = V.kyc(body); return rpc(token, 'save_kyc', { p_full_name: k.full_name, p_id_number: k.id_number }); }
  if (is('POST', '/api/documents')) {
    const d = V.documentBody(body); limit('up:' + uid, UPLOADS);
    return rpc(token, 'upload_document', { p_kind: d.kind, p_file_name: d.file_name, p_mime_type: d.mime_type, p_data: d.data });
  }
  if (doc && method === 'GET') return rpc(token, 'get_document', { p_id: Number(doc[1]) });
  // The owner's design and photos (db/migrations/009_own_design.sql). The database decides who may see each photo.
  if (is('PUT', '/api/design')) { const d = V.design(body); return rpc(token, 'save_design', { p_design: d.design, p_send: d.send }); }
  if (is('POST', '/api/design/withdraw')) return rpc(token, 'withdraw_design');
  if (is('POST', '/api/photos')) { const f = V.photo(body); limit('up:' + uid, UPLOADS); return rpc(token, 'upload_photo', { p_caption: f.caption, p_data: f.data }); }
  if (photo && !photo[2] && method === 'GET') return rpc(token, 'get_photo', { p_id: Number(photo[1]) });
  if (photo && photo[2] && method === 'POST') return rpc(token, 'remove_photo', { p_id: Number(photo[1]) });
  if (is('GET', '/api/team/designs')) return rpc(token, 'team_designs', { p_status: V.designStatus(url.searchParams.get('status')) });
  if (is('POST', '/api/team/designs')) { const r = V.designReview(body); return rpc(token, 'review_design', { p_business_id: r.id, p_version: r.version, p_approve: r.approve, p_note: r.note }); }
  // The investor's own page (db/migrations/013_investor_page.sql). Its photo is read through /api/photos/:id.
  if (is('PUT', '/api/page')) { const d = V.page(body); return rpc(token, 'save_page', { p_page: d.page, p_send: d.send }); }
  if (is('POST', '/api/page/withdraw')) return rpc(token, 'withdraw_page');
  if (is('POST', '/api/page/remove')) return rpc(token, 'remove_page');
  if (is('POST', '/api/page/photo')) { const f = V.jpeg(body); limit('up:' + uid, UPLOADS); return rpc(token, 'upload_page_photo', { p_data: f.data }); }
  if (is('GET', '/api/team/pages')) return rpc(token, 'team_pages', { p_status: V.designStatus(url.searchParams.get('status')) });
  if (is('POST', '/api/team/pages')) { const r = V.designReview(body); return rpc(token, 'review_page', { p_investor_id: r.id, p_version: r.version, p_approve: r.approve, p_note: r.note }); }
  if (is('POST', '/api/submit')) return rpc(token, 'submit_for_review');
  // The bell (db/migrations/010_notifications.sql): only the caller's own notifications.
  if (is('GET', '/api/notifications')) return rpc(token, 'my_notifications');
  if (is('POST', '/api/notifications/read')) return rpc(token, 'read_notifications', { p_upto: V.upto(body).upto });
  if (is('GET', '/api/dashboard')) return rpc(token, 'my_dashboard'); // db/migrations/008_dashboard.sql
  if (is('GET', '/api/portfolio')) return rpc(token, 'my_portfolio'); // db/migrations/007_portfolio.sql
  if (is('GET', '/api/feed')) return rpc(token, 'investor_feed');
  if (is('POST', '/api/swipe')) { const s = V.swipe(body); return rpc(token, 'swipe', { p_business_id: s.business_id, p_direction: s.direction }); }
  if (is('POST', '/api/reset-passes')) return rpc(token, 'reset_passes');
  // Deal chat. The database functions check that the caller is a side of the deal and set the sender from the account.
  if (deal) {
    const id = Number(deal[1]), at = method + ' ' + deal[2];
    if (at === 'POST answer') return rpc(token, 'respond_interest', { p_deal_id: id, p_approve: V.answer(body).approve });
    if (at === 'GET chat') return rpc(token, 'deal_chat', { p_deal_id: id, p_after: V.after(url.searchParams.get('after')) });
    if (at === 'POST messages') return rpc(token, 'send_message', { p_deal_id: id, p_body: V.message(body).body });
    // Negotiation and contract (db/migrations/002_contract.sql). The database decides the stage, whose turn it is
    // and the required fields; the version makes sure a side signs exactly the text it saw.
    if (at === 'GET contract') return rpc(token, 'deal_contract', { p_deal_id: id });
    if (at === 'POST propose' || at === 'POST accept') {
      const t = V.terms(body);
      return rpc(token, deal[2] === 'propose' ? 'propose_terms' : 'accept_terms', { p_deal_id: id, p_amount: t.amount, p_pct: t.pct, p_term: t.term_years });
    }
    if (at === 'PUT contract') {
      const c = V.contractFields(body);
      return rpc(token, 'save_contract', { p_deal_id: id, p_version: c.version, p_purpose: c.purpose,
        p_report_frequency: c.report_frequency, p_closure_terms: c.closure_terms, p_closure_text: c.closure_text });
    }
    if (at === 'POST sign') { const s = V.signBody(body); return rpc(token, 'sign_contract', { p_deal_id: id, p_version: s.version, p_risk_ack: s.risk_acknowledged }); }
    if (at === 'POST end') return rpc(token, 'end_negotiation', { p_deal_id: id });
    // Deposit (db/migrations/003_payments.sql): only the investor starts it; the amount always comes from the deal.
    if (at === 'POST deposit') return rpc(token, 'start_deposit', { p_deal_id: id });
    // Annual reports (db/migrations/004_annual_reports.sql). The database works out the profit, the share and the rules.
    if (at === 'GET reports') return rpc(token, 'deal_reports', { p_deal_id: id });
    if (at === 'POST reports') {
      const r = V.report(body); limit('up:' + uid, UPLOADS);
      return rpc(token, 'submit_report', { p_deal_id: id, p_year: r.year, p_pre_tax: r.pre_tax_profit, p_adj_a: r.adj_a, p_adj_b: r.adj_b,
        p_adj_c: r.adj_c, p_adj_d: r.adj_d, p_explanation: r.explanation, p_attested: r.attested,
        p_file_name: r.file_name, p_mime_type: r.mime_type, p_data: r.data });
    }
  }
  if (rep) {
    const args = { p_deal_id: Number(rep[1]), p_year: V.reportYear(Number(rep[2])) };
    if (method === 'GET' && rep[3] === 'file') return rpc(token, 'report_file', args);
    if (method === 'POST' && rep[3] === 'audit') return rpc(token, 'request_audit', args);
    // The yearly payment (db/migrations/005_annual_payments.sql): only the business starts it, for what the database says is due.
    if (method === 'POST' && rep[3] === 'pay') return rpc(token, 'start_annual_payment', args);
  }
  // The SIMULATED payment provider's checkout page. Only the deal's investor can open or answer it. A real provider
  // sends a signed webhook here instead (checked with its secret), and the card is typed only on the provider's page.
  if (pay && method === 'GET') return rpc(token, 'checkout', { p_ref: V.checkoutRef(pay[1]) });
  if (pay && method === 'POST') {
    const ref = V.checkoutRef(pay[1]), o = V.outcome(body); limit('pay:' + uid, 20);
    return rpc(token, 'mock_pay', { p_ref: ref, p_outcome: o.outcome });
  }
  // The same SIMULATED provider for the yearly payment. Only the deal's business owner can open or answer it.
  if (annual && method === 'GET') return rpc(token, 'annual_checkout', { p_ref: V.checkoutRef(annual[1]) });
  if (annual && method === 'POST') {
    const ref = V.checkoutRef(annual[1]), o = V.outcome(body); limit('pay:' + uid, 20);
    return rpc(token, 'mock_pay_annual', { p_ref: ref, p_outcome: o.outcome });
  }
  if (is('GET', '/api/team/annual-payments')) return rpc(token, 'team_annual_payments', { p_status: V.payStatus(url.searchParams.get('status')) });
  if (is('POST', '/api/team/annual-payments')) return rpc(token, 'release_annual_payment', { p_id: V.releaseAnnual(body).id });
  // The team, acting as the trustee: payments by status, and releasing held money to the business.
  if (is('GET', '/api/team/payments')) return rpc(token, 'team_payments', { p_status: V.payStatus(url.searchParams.get('status')) });
  if (is('POST', '/api/team/payments')) return rpc(token, 'release_funds', { p_deal_id: V.release(body).deal_id });
  // The team: accountant's audits that investors asked for, and recording their result.
  if (is('GET', '/api/team/audits')) return rpc(token, 'team_audits', { p_status: V.auditStatus(url.searchParams.get('status')) });
  if (is('POST', '/api/team/audits')) { const a = V.audit(body); return rpc(token, 'record_audit', { p_deal_id: a.deal_id, p_year: a.year, p_profit: a.profit, p_note: a.note }); }
  if (team && method === 'GET') {
    const status = url.searchParams.get('status') || 'pending';
    if (!['draft', 'pending', 'approved', 'rejected'].includes(status)) throw new Bad(400, 'INVALID', 'status');
    return rpc(token, team[1] === 'biz' ? 'team_businesses' : 'team_investors', { p_status: status });
  }
  if (team && method === 'POST') {
    const r = V.review(body);
    return team[1] === 'biz' ? rpc(token, 'review_business', { p_business_id: r.id, p_approve: r.approve, p_note: r.note })
      : rpc(token, 'review_investor', { p_investor_id: r.id, p_approve: r.approve, p_note: r.note });
  }
  throw new Bad(404, 'NOT_FOUND');
}

// ---------------------------------------------------------------- HTTP
function readBody(req) {
  return new Promise((ok, no) => {
    const len = Number(req.headers['content-length'] || 0);
    if (!Number.isFinite(len) || len < 0) return no(new Bad(400, 'INVALID', 'Bad Content-Length'));
    if (len > MAX_BODY) return no(new Bad(413, 'TOO_BIG'));
    const chunks = []; let n = 0;
    req.on('data', c => { n += c.length; if (n > MAX_BODY) { no(new Bad(413, 'TOO_BIG')); req.destroy(); } else chunks.push(c); });
    req.on('end', () => {
      if (!n) return ok({});
      try { ok(JSON.parse(Buffer.concat(chunks).toString())); } catch { no(new Bad(400, 'INVALID', 'Body is not JSON')); }
    });
    req.on('error', () => no(new Bad(400, 'INVALID', 'Request failed')));
  });
}

function originOf(req) {
  const o = String(req.headers.origin || '').replace(/\/+$/, '');
  return o && (ORIGINS.has(o) || LOCAL.test(o)) ? o : null;
}

function send(req, res, status, payload, extra = {}) {
  const body = payload === undefined ? '' : JSON.stringify(payload);
  const h = { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer', ...extra };
  const o = originOf(req);
  if (o) { h['Access-Control-Allow-Origin'] = o; h.Vary = 'Origin'; }
  res.writeHead(status, h);
  res.end(req.method === 'HEAD' ? undefined : body);
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://x');
    if (req.method === 'OPTIONS') {
      if (!originOf(req)) throw new Bad(403, 'ORIGIN', 'Origin not allowed');
      return send(req, res, 204, undefined, { 'Access-Control-Allow-Methods': 'GET, POST, PUT, OPTIONS', 'Access-Control-Allow-Headers': 'Authorization, Content-Type', 'Access-Control-Max-Age': '600' });
    }
    if (req.method === 'GET' && (url.pathname === '/health' || url.pathname === '/')) return send(req, res, 200, { status: 'ok' });
    if (req.method === 'GET' && url.pathname === '/api/info') return send(req, res, 200, { service: 'backend', env: process.env.RAILWAY_ENVIRONMENT_NAME || 'local', databaseConfigured: Boolean(DATA) });
    if (req.headers.origin && !originOf(req)) throw new Bad(403, 'ORIGIN', 'Origin not allowed');
    limit('ip:' + String(req.headers['x-forwarded-for'] || req.socket.remoteAddress).split(',')[0].trim(), IP_RATE);
    if (!DATA) throw new Bad(503, 'NOT_CONFIGURED', 'NEON_DATA_API_URL is not set');
    const auth = String(req.headers.authorization || '');
    if (!auth.startsWith('Bearer ') || auth.length > 4096) throw new Bad(401, 'NO_SESSION', 'Missing token');
    const token = auth.slice(7).trim();
    const c = claims(token);
    limit('u:' + c.sub, RATE);
    const body = req.method === 'POST' || req.method === 'PUT' ? await readBody(req) : undefined;
    send(req, res, 200, await route(req.method, url, body, token, c.sub));
  } catch (e) {
    if (e instanceof Bad) return send(req, res, e.status, { code: e.code, message: e.message });
    console.error('ERROR', e?.name, e?.message); // never the token or the body
    send(req, res, 500, { code: 'SERVER', message: 'Server error' });
  }
});

if (require.main === module) {
  if (!DATA) console.warn('WARNING: NEON_DATA_API_URL is not set; only /health works');
  server.listen(process.env.PORT || 3000, () => console.log('backend listening'));
}
module.exports = { server, claims };
