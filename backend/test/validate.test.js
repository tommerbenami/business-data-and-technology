// Run: node --test backend/test   (Node 18+, no installs)
'use strict';
const test = require('node:test');
const assert = require('node:assert');
const V = require('../validate');

const code = fn => { try { fn(); } catch (e) { return e.code; } return null; };
const b64 = buf => Buffer.from(buf).toString('base64');
const png = b64(Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.alloc(20)]));

test('Israeli ID check digit', () => {
  assert.ok(V.ilIdValid('000000018'));
  assert.ok(!V.ilIdValid('000000019'));
  assert.ok(!V.ilIdValid('12345'));
  assert.ok(!V.ilIdValid('12345678a'));
});

test('KYC strips non-digits and rejects a bad ID', () => {
  assert.deepStrictEqual(V.kyc({ full_name: ' דנה ', id_number: '00000001-8' }), { full_name: 'דנה', id_number: '000000018' });
  assert.strictEqual(code(() => V.kyc({ full_name: 'דנה', id_number: '123' })), 'BAD_ID');
});

test('business row', () => {
  const ok = { name: 'קפה', sector: 'בית קפה', neighborhood: 'רחביה', requested_amount: 20000, offered_pct: 10, purpose: 'ציוד' };
  assert.strictEqual(V.businessRow(ok).annual_turnover, null);
  assert.strictEqual(code(() => V.businessRow({ ...ok, sector: 'אחר' })), 'INVALID');
  assert.strictEqual(code(() => V.businessRow({ ...ok, offered_pct: 101 })), 'INVALID');
  assert.strictEqual(code(() => V.businessRow({ ...ok, requested_amount: 0 })), 'INVALID');
  assert.strictEqual(code(() => V.businessRow({ ...ok, requested_amount: '20000' })), 'INVALID');
});

test('investor row: max must be at least min', () => {
  const ok = { name: 'י', min_amount: 20000, max_amount: 25000, min_pct: 8, max_pct: 15, sectors: ['חנות'] };
  assert.ok(V.investorRow(ok));
  assert.strictEqual(code(() => V.investorRow({ ...ok, max_amount: 100 })), 'INVALID');
  assert.strictEqual(code(() => V.investorRow({ ...ok, sectors: ['x'] })), 'INVALID');
});

test('documents: type, signature, size', () => {
  const ok = { kind: 'id_card', file_name: 'a/b.png', mime_type: 'image/png', data: png };
  assert.strictEqual(V.documentBody(ok).file_name, 'a_b.png');
  assert.strictEqual(code(() => V.documentBody({ ...ok, mime_type: 'text/html' })), 'BAD_TYPE');
  assert.strictEqual(code(() => V.documentBody({ ...ok, mime_type: 'application/pdf' })), 'BAD_FILE'); // PNG bytes labelled PDF
  assert.strictEqual(code(() => V.documentBody({ ...ok, data: '!!!' })), 'BAD_FILE');
  assert.strictEqual(code(() => V.documentBody({ ...ok, data: 'A'.repeat(6 * 1024 * 1024) })), 'TOO_BIG');
  assert.strictEqual(code(() => V.documentBody({ ...ok, kind: 'x' })), 'INVALID');
});

test('review: sending back needs a note', () => {
  assert.strictEqual(code(() => V.review({ id: 'b1', approve: false })), 'NOTE_REQUIRED');
  assert.ok(V.review({ id: 'b1', approve: true }));
});

test('chat: message, answer, after', () => {
  assert.strictEqual(V.message({ body: '  שלום <b>\n' }).body, 'שלום <b>');
  assert.strictEqual(code(() => V.message({ body: ' \n ' })), 'EMPTY_MESSAGE');
  assert.strictEqual(code(() => V.message({ body: 'א'.repeat(2001) })), 'MESSAGE_TOO_LONG');
  assert.strictEqual(code(() => V.message({ body: 5 })), 'INVALID');
  assert.strictEqual(code(() => V.answer({ approve: 'yes' })), 'INVALID');
  assert.strictEqual(V.after(null), 0);
  assert.strictEqual(V.after('12'), 12);
  assert.strictEqual(code(() => V.after('1;drop')), 'INVALID');
});
