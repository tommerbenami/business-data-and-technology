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

module.exports = { Bad, MAX_FILE, SECTORS, ilIdValid, businessRow, investorRow, kyc, documentBody, swipe, review, answer, message, after };
