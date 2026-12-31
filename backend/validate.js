// Server-side checks for everything the page sends. Pure functions, no I/O (see test/validate.test.js).
'use strict';

const MAX_FILE = 4 * 1024 * 1024; // same limit as business_documents.size_bytes
const MAX_MSG = 2000; // characters in one chat message
const SECTORS = ['מכולת', 'מאפייה', 'בית קפה', 'מספרה', 'מסעדה', 'חנות', 'סטודיו', 'שירותים'];
const DOC_KINDS = ['id_card', 'registration', 'invoice'];
const MAGIC = { // the file must really be what its type says
  'application/pdf': [Buffer.from('%PDF-')],
  'image/jpeg': [Buffer.from([0xff, 0xd8, 0xff])],
  'image/png': [Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])],
};

class Bad extends Error {
  constructor(status, code, message) { super(message || code); this.status = status; this.code = code; }
}

function ilIdValid(s) { // Israeli ID: 9 digits with a check digit
  if (typeof s !== 'string' || !/^[0-9]{9}$/.test(s)) return false;
  let total = 0;
  for (let i = 0; i < 9; i++) { const n = Number(s[i]) * (i % 2 === 0 ? 1 : 2); total += Math.floor(n / 10) + (n % 10); }
  return total % 10 === 0;
}

function text(v, name, { required = true, max = 500 } = {}) {
  if (v == null || (typeof v === 'string' && !v.trim())) {
    if (required) throw new Bad(400, 'INVALID', 'MISSING:' + name);
    return null;
  }
  if (typeof v !== 'string') throw new Bad(400, 'INVALID', name + ' must be text');
  const t = v.trim();
  if (t.length > max) throw new Bad(400, 'INVALID', name + ' is too long');
  return t;
}

function number(v, name, { required = true, lo, hi, loOpen = false } = {}) {
  if (v == null || v === '') {
    if (required) throw new Bad(400, 'INVALID', 'MISSING:' + name);
    return null;
  }
  if (typeof v !== 'number' || !Number.isFinite(v) || Math.abs(v) > 1e12) throw new Bad(400, 'INVALID', name + ' must be a number');
  if (lo !== undefined && (loOpen ? v <= lo : v < lo)) throw new Bad(400, 'INVALID', name + ' is too small');
  if (hi !== undefined && v > hi) throw new Bad(400, 'INVALID', name + ' is too large');
  return v;
}

const obj = b => { if (!b || typeof b !== 'object' || Array.isArray(b)) throw new Bad(400, 'INVALID', 'body must be an object'); return b; };

function businessRow(b) {
  obj(b);
  if (!SECTORS.includes(b.sector)) throw new Bad(400, 'INVALID', 'sector');
  return {
    name: text(b.name, 'name', { max: 120 }), sector: b.sector,
    neighborhood: text(b.neighborhood, 'neighborhood', { max: 80 }),
    requested_amount: number(b.requested_amount, 'requested_amount', { lo: 0, loOpen: true }),
    offered_pct: number(b.offered_pct, 'offered_pct', { lo: 0, loOpen: true, hi: 100 }),
    purpose: text(b.purpose, 'purpose', { max: 1000 }),
    annual_turnover: number(b.annual_turnover, 'annual_turnover', { required: false, lo: 0 }),
    description: text(b.description, 'description', { required: false, max: 2000 }),
    strengths: text(b.strengths, 'strengths', { required: false, max: 2000 }),
  };
}

function investorRow(b) {
  obj(b);
  const sectors = b.sectors == null ? [] : b.sectors;
  if (!Array.isArray(sectors) || sectors.some(s => !SECTORS.includes(s))) throw new Bad(400, 'INVALID', 'sectors');
  const row = {
    name: text(b.name, 'name', { max: 120 }),
    neighborhood: text(b.neighborhood, 'neighborhood', { required: false, max: 80 }),
    strengths: text(b.strengths, 'strengths', { required: false, max: 2000 }),
    min_amount: number(b.min_amount, 'min_amount', { lo: 0, loOpen: true }),
    max_amount: number(b.max_amount, 'max_amount', { lo: 0, loOpen: true }),
    min_pct: number(b.min_pct, 'min_pct', { lo: 0, loOpen: true, hi: 100 }),
    max_pct: number(b.max_pct, 'max_pct', { lo: 0, loOpen: true, hi: 100 }),
    sectors: [...new Set(sectors)].sort(),
  };
  if (row.max_amount < row.min_amount || row.max_pct < row.min_pct) throw new Bad(400, 'INVALID', 'max must be at least min');
  return row;
}

function kyc(b) {
  obj(b);
  const id = String(b.id_number ?? '').replace(/\D/g, '');
  const full_name = text(b.full_name, 'full_name', { max: 120 });
  if (!ilIdValid(id)) throw new Bad(400, 'BAD_ID');
  return { full_name, id_number: id };
}

function documentBody(b) { // error codes are the ones the page already shows (BAD_TYPE, TOO_BIG, BAD_FILE)
  obj(b);
  if (!Object.hasOwn(MAGIC, b.mime_type)) throw new Bad(400, 'BAD_TYPE');
  if (!DOC_KINDS.includes(b.kind)) throw new Bad(400, 'INVALID', 'kind');
  if (typeof b.data !== 'string' || !b.data) throw new Bad(400, 'BAD_FILE');
  if (b.data.length > Math.ceil(MAX_FILE * 4 / 3) + 8) throw new Bad(413, 'TOO_BIG');
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(b.data) || b.data.length % 4 !== 0) throw new Bad(400, 'BAD_FILE');
  const raw = Buffer.from(b.data, 'base64');
  if (!raw.length) throw new Bad(400, 'BAD_FILE');
  if (raw.length > MAX_FILE) throw new Bad(413, 'TOO_BIG');
  if (!MAGIC[b.mime_type].some(sig => raw.subarray(0, sig.length).equals(sig))) throw new Bad(400, 'BAD_FILE');
  const file_name = text(b.file_name, 'file_name', { max: 200 }).replace(/[\x00-\x1f\\/]/g, '_');
  return { kind: b.kind, file_name, mime_type: b.mime_type, data: b.data };
}

function swipe(b) {
  obj(b);
  if (!['like', 'pass'].includes(b.direction) || typeof b.business_id !== 'string' || !b.business_id || b.business_id.length > 64) throw new Bad(400, 'INVALID');
  return { business_id: b.business_id, direction: b.direction };
}

function review(b) {
  obj(b);
  if (typeof b.id !== 'string' || !b.id || b.id.length > 64 || typeof b.approve !== 'boolean') throw new Bad(400, 'INVALID');
  const note = text(b.note, 'note', { required: false, max: 1000 });
  if (!b.approve && !note) throw new Bad(400, 'NOTE_REQUIRED');
  return { id: b.id, approve: b.approve, note };
}

function answer(b) { // the business owner approves or declines an interested investor
  obj(b);
  if (typeof b.approve !== 'boolean') throw new Bad(400, 'INVALID', 'approve');
  return { approve: b.approve };
}

function message(b) { // one chat message; same limit as send_message() in the database
  obj(b);
  if (typeof b.body !== 'string') throw new Bad(400, 'INVALID', 'body');
  const body = b.body.replace(/\0/g, '').trim();
  if (!body) throw new Bad(400, 'EMPTY_MESSAGE');
  if (body.length > MAX_MSG) throw new Bad(400, 'MESSAGE_TOO_LONG');
  return { body };
}

function after(v) { // the last message id the page already has
  if (v == null || v === '') return 0;
  if (!/^\d{1,15}$/.test(v)) throw new Bad(400, 'INVALID', 'after');
  return Number(v);
}

// ---------------------------------------------------------------- negotiation and contract
// Same limits as propose_terms() / save_contract() in db/migrations/002_contract.sql.
const MAX_TERM = 10, MAX_AMOUNT = 10000000;
const FREQS = ['שנתי', 'חצי שנתי', 'רבעוני'];
const CLOSURES = ['none', 'agreed'];
const cents = (v, d) => Math.abs(v * 10 ** d - Math.round(v * 10 ** d)) < 1e-6;

function terms(b) { // a proposal, or the proposal being accepted
  obj(b);
  const amount = number(b.amount, 'amount', { lo: 0, loOpen: true, hi: MAX_AMOUNT });
  const pct = number(b.pct, 'pct', { lo: 0, loOpen: true, hi: 100 });
  const term_years = number(b.term_years, 'term_years', { lo: 1, hi: MAX_TERM });
  if (!Number.isInteger(term_years) || !cents(amount, 2) || !cents(pct, 2)) throw new Bad(400, 'BAD_TERMS');
  return { amount, pct, term_years };
}

function version(v) {
  if (!Number.isInteger(v) || v < 1 || v > 1e9) throw new Bad(400, 'INVALID', 'version');
  return v;
}

function contractFields(b) {
  obj(b);
  if (!FREQS.includes(b.report_frequency)) throw new Bad(400, 'INVALID', 'report_frequency');
  if (!CLOSURES.includes(b.closure_terms)) throw new Bad(400, 'INVALID', 'closure_terms');
  const purpose = text(b.purpose, 'purpose', { required: false, max: 1000 });
  if (!purpose) throw new Bad(400, 'PURPOSE_REQUIRED');
  const closure_text = b.closure_terms === 'agreed' ? text(b.closure_text, 'closure_text', { required: false, max: 2000 }) : null;
  return { version: version(b.version), purpose, report_frequency: b.report_frequency, closure_terms: b.closure_terms, closure_text };
}

function signBody(b) {
  obj(b);
  if (b.risk_acknowledged != null && typeof b.risk_acknowledged !== 'boolean') throw new Bad(400, 'INVALID', 'risk_acknowledged');
  return { version: version(b.version), risk_acknowledged: b.risk_acknowledged === true };
}

// ---------------------------------------------------------------- deposit and payout (db/migrations/003_payments.sql)
const PAY_STATUSES = ['pending', 'held', 'released', 'failed', 'canceled'];
const OUTCOMES = ['approve', 'decline', 'cancel'];

function checkoutRef(v) { // the random checkout reference start_deposit() returned (a UUID)
  if (typeof v !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v)) throw new Bad(400, 'INVALID', 'ref');
  return v.toLowerCase();
}

function outcome(b) { // the simulated provider's answer; there are never card or bank details to check
  obj(b);
  if (!OUTCOMES.includes(b.outcome)) throw new Bad(400, 'BAD_OUTCOME');
  return { outcome: b.outcome };
}

function payStatus(v) {
  const s = v == null || v === '' ? 'held' : v;
  if (!PAY_STATUSES.includes(s)) throw new Bad(400, 'INVALID', 'status');
  return s;
}

function release(b) { // the team releases held money to the business
  obj(b);
  if (!Number.isInteger(b.deal_id) || b.deal_id < 1 || b.deal_id > 1e15) throw new Bad(400, 'INVALID', 'deal_id');
  return { deal_id: b.deal_id };
}

// ---------------------------------------------------------------- annual reports (db/migrations/004_annual_reports.sql)
// The contractual profit, the investor's share and whether an explanation is required are worked out in the database.
const MAX_PROFIT = 100000000;

function profit(v, name, lo, hi = MAX_PROFIT) {
  const n = number(v, name, { lo, hi });
  if (!cents(n, 2)) throw new Bad(400, 'BAD_PROFIT');
  return n;
}

function reportYear(v) {
  if (!Number.isInteger(v) || v < 1 || v > MAX_TERM) throw new Bad(400, 'INVALID', 'year');
  return v;
}

function report(b) { // the business owner's report of one contract year, with the approved profit-and-loss report attached
  obj(b);
  const f = documentBody({ ...obj(b.file), kind: 'invoice' }); // the same file checks as the sign-up documents
  if (b.attested !== true) throw new Bad(400, 'ATTEST_REQUIRED');
  return {
    year: reportYear(b.year), pre_tax_profit: profit(b.pre_tax_profit, 'pre_tax_profit', -MAX_PROFIT),
    adj_a: profit(b.adj_a, 'adj_a', 0), adj_b: profit(b.adj_b, 'adj_b', 0), adj_c: profit(b.adj_c, 'adj_c', 0), adj_d: profit(b.adj_d, 'adj_d', 0),
    explanation: text(b.explanation, 'explanation', { required: false, max: 2000 }), attested: true,
    file_name: f.file_name, mime_type: f.mime_type, data: f.data,
  };
}

function releaseAnnual(b) { // the team passes a held yearly payment on to the investor
  obj(b);
  if (!Number.isInteger(b.id) || b.id < 1 || b.id > 1e15) throw new Bad(400, 'INVALID', 'id');
  return { id: b.id };
}

function auditStatus(v) {
  const s = v == null || v === '' ? 'open' : v;
  if (!['open', 'audited'].includes(s)) throw new Bad(400, 'INVALID', 'status');
  return s;
}

function audit(b) { // the team records the contractual profit the accountant found
  return { deal_id: release(b).deal_id, year: reportYear(b.year), profit: profit(b.profit, 'profit', -5 * MAX_PROFIT, 5 * MAX_PROFIT),
    note: text(b.note, 'note', { required: false, max: 1000 }) };
}

// The owner's design: only names from fixed lists, so nothing from it can be a color, an address or code. null = automatic.
const DESIGN = { color: ['sea', 'rose', 'garden', 'plum', 'sun', 'stone', 'brick', 'coal'], sign: ['plain', 'old', 'fun', 'thin'], deco: ['lights', 'pots', 'cat', 'board', 'table', 'flags'] };
function design(b) {
  const d = obj(b).design, send = b.send === true;
  if (d === null) return { design: null, send };
  if (!d || typeof d !== 'object' || !DESIGN.color.includes(d.color) || !DESIGN.sign.includes(d.sign) || typeof d.night !== 'boolean'
    || !Array.isArray(d.deco) || d.deco.some(x => !DESIGN.deco.includes(x)) || new Set(d.deco).size !== d.deco.length) throw new Bad(400, 'BAD_DESIGN');
  return { design: { color: d.color, sign: d.sign, night: d.night, deco: d.deco, ...cover(d.cover) }, send };
}
function cover(c) { // one of the page's photos, and which part of it to keep in view; the database checks whose photo it is
  if (c == null) return {};
  const at = n => Number.isInteger(n) && n >= 0 && n <= 100;
  if (typeof c !== 'object' || !Number.isSafeInteger(c.id) || c.id < 1 || c.id > 999999999999999 || !at(c.x) || !at(c.y)) throw new Bad(400, 'BAD_DESIGN');
  return { cover: { id: c.id, x: c.x, y: c.y } };
}

// The investor's own page: a picture and colors from fixed lists, and four short texts without contact details.
const SCENES = ['bridge', 'roofs', 'hills', 'market', 'cafe', 'books'], ICONS = ['person', 'coffee', 'book', 'leaf', 'music', 'paint', 'bike', 'paw'], WORDS = ['about', 'why', 'kinds', 'ask'], MAX_WORDS = 300; // same limit as page_text()
const CONTACT = /@|https?:|www\.|\.(com|net|org|co|il)([^a-z]|$)|(^|[^0-9])(0|972)([-. ()]{0,2}[0-9]){7}/i;
function page(b) {
  const d = obj(b).page, send = b.send === true;
  if (!d || typeof d !== 'object' || !DESIGN.color.includes(d.color) || !DESIGN.sign.includes(d.sign) || !SCENES.includes(d.scene) || !ICONS.includes(d.icon) || typeof d.night !== 'boolean') throw new Bad(400, 'BAD_DESIGN');
  const words = {};
  for (const k of WORDS) {
    words[k] = text(d[k], k, { required: false, max: MAX_WORDS }) || '';
    if (CONTACT.test(words[k])) throw new Bad(400, 'NO_CONTACT');
  }
  if (send && !words.about) throw new Bad(400, 'ABOUT_REQUIRED');
  return { page: { color: d.color, sign: d.sign, scene: d.scene, icon: d.icon, night: d.night, ...words, ...cover(d.cover) }, send };
}

const MAX_PHOTO = 700 * 1024; // same limit as business_photos.size_bytes
function photo(b) {
  return { caption: text(obj(b).caption, 'caption', { max: 40 }), ...jpeg(b) };
}
function jpeg(b) {
  obj(b);
  if (typeof b.data !== 'string' || !b.data || b.data.length % 4 || !/^[A-Za-z0-9+/]+={0,2}$/.test(b.data)) throw new Bad(400, 'BAD_FILE');
  const bytes = Buffer.from(b.data, 'base64');
  if (bytes.length > MAX_PHOTO) throw new Bad(413, 'TOO_BIG');
  if (!bytes.subarray(0, 3).equals(MAGIC['image/jpeg'][0])) throw new Bad(400, 'BAD_TYPE');
  return { data: b.data };
}

function designReview(b) {
  const r = review(b); // { id, approve, note }
  if (!Number.isSafeInteger(b.version) || b.version < 1) throw new Bad(400, 'INVALID', 'version');
  return { ...r, version: b.version };
}
function upto(b) { // the newest notification the page showed
  if (!Number.isSafeInteger(obj(b).upto) || b.upto < 1) throw new Bad(400, 'INVALID', 'upto');
  return { upto: b.upto };
}
function designStatus(s) {
  if (s == null) return 'pending';
  if (!['pending', 'approved', 'rejected'].includes(s)) throw new Bad(400, 'INVALID', 'status');
  return s;
}

module.exports = { Bad, MAX_FILE, SECTORS, ilIdValid, businessRow, investorRow, kyc, documentBody, swipe, review, answer, message, after,
  terms, contractFields, signBody, checkoutRef, outcome, payStatus, release,
  report, reportYear, releaseAnnual, auditStatus, audit,
  design, page, photo, jpeg, designReview, designStatus, upto };
