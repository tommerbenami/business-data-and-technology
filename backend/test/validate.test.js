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

test('terms: amount, % and a whole term of 1-10 years', () => {
  assert.deepStrictEqual(V.terms({ amount: 22500, pct: 12.5, term_years: 5 }), { amount: 22500, pct: 12.5, term_years: 5 });
  assert.strictEqual(code(() => V.terms({ amount: 20000, pct: 10, term_years: 11 })), 'INVALID');
  assert.strictEqual(code(() => V.terms({ amount: 20000, pct: 10, term_years: 0 })), 'INVALID');
  assert.strictEqual(code(() => V.terms({ amount: 20000, pct: 10, term_years: 2.5 })), 'BAD_TERMS');
  assert.strictEqual(code(() => V.terms({ amount: 20000.001, pct: 10, term_years: 5 })), 'BAD_TERMS');
  assert.strictEqual(code(() => V.terms({ amount: 0, pct: 10, term_years: 5 })), 'INVALID');
  assert.strictEqual(code(() => V.terms({ amount: 20000, pct: 100.5, term_years: 5 })), 'INVALID');
  assert.strictEqual(code(() => V.terms({ amount: '20000', pct: 10, term_years: 5 })), 'INVALID');
  assert.strictEqual(code(() => V.terms({ amount: 2e7, pct: 10, term_years: 5 })), 'INVALID');
});

test('contract fields', () => {
  const ok = { version: 1, purpose: ' תנור ', report_frequency: 'שנתי', closure_terms: 'none', closure_text: 'ignored' };
  assert.deepStrictEqual(V.contractFields(ok), { version: 1, purpose: 'תנור', report_frequency: 'שנתי', closure_terms: 'none', closure_text: null });
  assert.strictEqual(V.contractFields({ ...ok, closure_terms: 'agreed', closure_text: ' החזר חלקי ' }).closure_text, 'החזר חלקי');
  assert.strictEqual(code(() => V.contractFields({ ...ok, purpose: '  ' })), 'PURPOSE_REQUIRED');
  assert.strictEqual(code(() => V.contractFields({ ...ok, report_frequency: 'יומי' })), 'INVALID');
  assert.strictEqual(code(() => V.contractFields({ ...ok, closure_terms: 'x' })), 'INVALID');
  assert.strictEqual(code(() => V.contractFields({ ...ok, version: '1' })), 'INVALID');
  assert.strictEqual(code(() => V.contractFields({ ...ok, purpose: 'א'.repeat(1001) })), 'INVALID');
});

test('sign: version and a real boolean for the risk warning', () => {
  assert.deepStrictEqual(V.signBody({ version: 3, risk_acknowledged: true }), { version: 3, risk_acknowledged: true });
  assert.deepStrictEqual(V.signBody({ version: 3 }), { version: 3, risk_acknowledged: false });
  assert.strictEqual(code(() => V.signBody({ version: 3, risk_acknowledged: 'yes' })), 'INVALID');
  assert.strictEqual(code(() => V.signBody({ version: 0 })), 'INVALID');
});

test('payments: checkout reference, outcome, status and release', () => {
  const ref = '3f2b8c1e-9a4d-4b7e-8c21-0d5e6f7a8b9c';
  assert.strictEqual(V.checkoutRef(ref.toUpperCase()), ref);
  assert.strictEqual(code(() => V.checkoutRef('not-a-uuid')), 'INVALID');
  assert.strictEqual(code(() => V.checkoutRef("x' or 1=1")), 'INVALID');
  assert.deepStrictEqual(V.outcome({ outcome: 'approve' }), { outcome: 'approve' });
  assert.strictEqual(code(() => V.outcome({ outcome: 'refund' })), 'BAD_OUTCOME');
  assert.strictEqual(code(() => V.outcome(null)), 'INVALID');
  assert.strictEqual(V.payStatus(null), 'held');
  assert.strictEqual(V.payStatus('released'), 'released');
  assert.strictEqual(code(() => V.payStatus('stolen')), 'INVALID');
  assert.deepStrictEqual(V.release({ deal_id: 7 }), { deal_id: 7 });
  assert.strictEqual(code(() => V.release({ deal_id: '7' })), 'INVALID');
  assert.strictEqual(code(() => V.release({ deal_id: 0 })), 'INVALID');
});

test('annual report', () => {
  const pdf = b64('%PDF-1.4 x'), file = { file_name: 'דוח.pdf', mime_type: 'application/pdf', data: pdf };
  const ok = { year: 1, pre_tax_profit: -1200.5, adj_a: 0, adj_b: 10, adj_c: 0, adj_d: 0, explanation: ' ', attested: true, file };
  assert.deepStrictEqual(V.report(ok), { year: 1, pre_tax_profit: -1200.5, adj_a: 0, adj_b: 10, adj_c: 0, adj_d: 0, explanation: null,
    attested: true, file_name: 'דוח.pdf', mime_type: 'application/pdf', data: pdf });
  assert.strictEqual(code(() => V.report({ ...ok, attested: 'yes' })), 'ATTEST_REQUIRED');
  assert.strictEqual(code(() => V.report({ ...ok, adj_a: -1 })), 'INVALID');
  assert.strictEqual(code(() => V.report({ ...ok, adj_d: undefined })), 'INVALID');
  assert.strictEqual(code(() => V.report({ ...ok, pre_tax_profit: 1.234 })), 'BAD_PROFIT');
  assert.strictEqual(code(() => V.report({ ...ok, year: 11 })), 'INVALID');
  assert.strictEqual(code(() => V.report({ ...ok, file: null })), 'INVALID');
  assert.strictEqual(code(() => V.report({ ...ok, file: { ...file, mime_type: 'image/png' } })), 'BAD_FILE');
});

test('audit', () => {
  assert.deepStrictEqual(V.audit({ deal_id: 3, year: 2, profit: -5, note: '' }), { deal_id: 3, year: 2, profit: -5, note: null });
  assert.strictEqual(code(() => V.audit({ deal_id: 3, year: 0, profit: 5 })), 'INVALID');
  assert.strictEqual(code(() => V.audit({ deal_id: 3, year: 1 })), 'INVALID');
  assert.strictEqual(V.auditStatus(null), 'open');
  assert.strictEqual(code(() => V.auditStatus('x')), 'INVALID');
});

test('yearly payment release', () => {
  assert.deepStrictEqual(V.releaseAnnual({ id: 4 }), { id: 4 });
  assert.strictEqual(code(() => V.releaseAnnual({ id: '4' })), 'INVALID');
  assert.strictEqual(code(() => V.releaseAnnual({ id: 0 })), 'INVALID');
  assert.strictEqual(code(() => V.releaseAnnual(null)), 'INVALID');
});

test('reading notifications', () => {
  assert.deepStrictEqual(V.upto({ upto: 7, user_id: 'x' }), { upto: 7 });
  for (const bad of [null, {}, { upto: '7' }, { upto: 0 }, { upto: 1.5 }, { upto: 2 ** 60 }]) assert.strictEqual(code(() => V.upto(bad)), 'INVALID');
});

test('the investor\'s own page', () => {
  const d = { color: 'sea', sign: 'old', scene: 'hills', icon: 'bike', night: true, about: 'גרתי בנחלאות 20 שנה', why: '', kinds: '', ask: 'איך הכול התחיל?' };
  assert.deepStrictEqual(V.page({ page: { ...d, about: ' ' + d.about + ' ', why: null, extra: '<b>' }, send: true }), { page: d, send: true });
  assert.deepStrictEqual(V.page({ page: { ...d, cover: { id: 7, x: 50, y: 0, src: 'x' } } }), { page: { ...d, cover: { id: 7, x: 50, y: 0 } }, send: false });
  for (const bad of [null, 'x', { ...d, color: '#fff' }, { ...d, scene: 'url(x)' }, { ...d, icon: '<svg>' }, { ...d, sign: 1 }, { ...d, night: 'true' }, { ...d, cover: { id: 7 } }])
    assert.strictEqual(code(() => V.page({ page: bad })), 'BAD_DESIGN');
  for (const words of ['me@example.test', 'http://x', 'חפשו www.x', 'האתר שלי example.com', 'טלפון 050-000 0000', '(02) 000.0000'])
    assert.strictEqual(code(() => V.page({ page: { ...d, why: words } })), 'NO_CONTACT');
  assert.strictEqual(code(() => V.page({ page: { ...d, kinds: 'א'.repeat(301) } })), 'INVALID');
  assert.strictEqual(code(() => V.page({ page: { ...d, about: ' ' }, send: true })), 'ABOUT_REQUIRED');
  assert.strictEqual(V.page({ page: { ...d, about: '' } }).page.about, '');
  assert.strictEqual(V.page({ page: { ...d, why: 'בין 1990-2010 ניהלתי חנות, 20,000 לקוחות' } }).page.why, 'בין 1990-2010 ניהלתי חנות, 20,000 לקוחות');
  assert.strictEqual(code(() => V.jpeg({ data: Buffer.from('%PDF-').toString('base64') + '=' })), 'BAD_FILE');
});

test('the owner\'s design and photos', () => {
  const d = { color: 'sea', sign: 'old', night: true, deco: ['cat', 'lights'] };
  assert.deepStrictEqual(V.design({ design: { ...d, extra: '<b>' }, send: true }), { design: d, send: true });
  assert.deepStrictEqual(V.design({ design: null, send: 'yes' }), { design: null, send: false });
  for (const bad of [undefined, 'sea', [], { ...d, color: 'red' }, { ...d, color: 'constructor' }, { ...d, sign: 1 }, { ...d, night: 'yes' }, { ...d, deco: ['cat', 'cat'] }, { ...d, deco: ['dog'] }, { ...d, deco: 'cat' }])
    assert.strictEqual(code(() => V.design({ design: bad })), 'BAD_DESIGN');
  const cover = { id: 7, x: 50, y: 0 };
  assert.deepStrictEqual(V.design({ design: { ...d, cover: { ...cover, src: 'x' } } }).design, { ...d, cover });
  assert.deepStrictEqual(V.design({ design: { ...d, cover: null } }).design, d);
  for (const bad of ['7', [], { ...cover, id: '7' }, { ...cover, id: 0 }, { ...cover, x: 101 }, { ...cover, y: -1 }, { ...cover, y: 1.5 }, { id: 7 }])
    assert.strictEqual(code(() => V.design({ design: { ...d, cover: bad } })), 'BAD_DESIGN');
  const jpg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), Buffer.alloc(30)]).toString('base64');
  assert.deepStrictEqual(V.photo({ caption: ' המנה שלנו ', data: jpg }), { caption: 'המנה שלנו', data: jpg });
  assert.strictEqual(code(() => V.photo({ caption: '', data: jpg })), 'INVALID');
  assert.strictEqual(code(() => V.photo({ caption: 'א'.repeat(41), data: jpg })), 'INVALID');
  assert.strictEqual(code(() => V.photo({ caption: 'א', data: '"><svg onload=1>' })), 'BAD_FILE');
  assert.strictEqual(code(() => V.photo({ caption: 'א', data: Buffer.from('<svg></svg>').toString('base64') })), 'BAD_TYPE');
  assert.strictEqual(code(() => V.photo({ caption: 'א', data: Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), Buffer.alloc(700 * 1024)]).toString('base64') })), 'TOO_BIG');
  assert.deepStrictEqual(V.designReview({ id: 'b1', version: 2, approve: false, note: ' לא ברור ' }), { id: 'b1', version: 2, approve: false, note: 'לא ברור' });
  assert.strictEqual(code(() => V.designReview({ id: 'b1', approve: true })), 'INVALID');
  assert.strictEqual(V.designStatus(null), 'pending');
  assert.strictEqual(code(() => V.designStatus('x')), 'INVALID');
});
