import { test, expect } from './people.mjs';

test('the owner finishes the page and sends it once; the team approves all of it, and only then investors see it', async ({ people }) => {
  const SHOP = 'הדג של רמי', biz = await people.business('רמי המעצב'), inv = await people.investor('יואב המתעניין'), team = await people.team();
  const p = biz.page, t = team.page, art = p.locator('.dz .look'), pick = name => p.locator('.dz .ctl').getByRole('button', { name, exact: true });
  const shot = { name: 'dish.png', mimeType: 'image/png', buffer: await p.screenshot() };
  await biz.join({ name: SHOP, amount: 80000, pct: 13 });
  await team.approve('עסקים', SHOP);
  await p.reload(); await biz.title('שלום');

  // Colors, sign, evening and decorations change the page at once.
  await biz.button('עיצוב העמוד').click(); await biz.title('העיצוב של העמוד שלי'); await pick('צבע ושלט').click();
  await pick('ים').click(); await expect(art).toHaveAttribute('data-look', 'sea'); await expect(pick('ים')).toBeFocused();
  await pick('שלט ותיק').click(); await expect(art.locator('text.f-old')).toHaveText(SHOP);
  await pick('ערב').click(); await biz.fitsPhone();
  await pick('קישוטים').click(); await pick('חתול').click(); await pick('אורות').click(); await expect(pick('חתול')).toHaveAttribute('aria-pressed', 'true');
  await biz.button('שמירת טיוטה').click(); await biz.told('הטיוטה נשמרה');

  // Photos join the same page; both fields are needed.
  await pick('תמונות').click();
  await biz.button('הוספת התמונה').click(); await biz.refused('ph', 'צריך לבחור תמונה');
  for (const cap of ['המנה <u>שלנו</u>', 'הדוכן בשוק']) {
    await p.locator('#ph').setInputFiles(shot); await p.locator('#cap').fill(cap); await biz.button('הוספת התמונה').click();
    await expect(p.locator('.ph li', { hasText: cap })).toBeVisible();
  }
  await biz.fitsPhone();
  const ids = await p.locator('.ph img').evaluateAll(l => l.map(i => i.dataset.photo));
  await biz.button('סיימתי, לשלוח לאישור').click(); await biz.told('נשלח לאישור הצוות');

  // Waiting: the owner cannot change it, and investors still see the automatic page, also when they ask the server directly.
  const ask = (who, path, method = 'GET', body) => who.page.evaluate(async ([path, method, body]) => {
    const api = document.documentElement.outerHTML.match(/const API = '([^']+)'/)[1], { token } = await (await fetch('/auth/token')).json();
    return (await (await fetch(api + path, { method, body: body && JSON.stringify(body), headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + token } })).json())?.message;
  }, [path, method, body]);
  expect(await ask(biz, `/api/photos/${ids[0]}/remove`, 'POST', {})).toBe('DESIGN_LOCKED');
  expect(await ask(biz, '/api/design', 'PUT', { design: null })).toBe('DESIGN_LOCKED');
  await inv.join({ min: 79000, max: 81000 }); await inv.button('לעסקים שמתאימים לי').click();
  const card = inv.page.locator('#card');
  await expect(card).toHaveAttribute('data-look', 'stone'); await expect(card.locator('.snaps, text')).toHaveCount(0);
  expect(await ask(inv, '/api/photos/' + ids[0])).toBe('NOT_FOUND');
  expect(await ask(inv, '/api/team/designs')).toBe('NOT_TEAM');
  expect(await ask(biz, '/api/team/designs', 'POST', { id: 'b1', version: 1, approve: true })).toBe('NOT_TEAM');
  expect(await ask(inv, '/api/design', 'PUT', { design: null })).toBe('NO_PROFILE');

  // The team sees the whole page and sends it back with a reason.
  await team.tab('עיצובים'); const page = t.locator('.shot', { hasText: SHOP });
  await expect(page.locator('.look')).toHaveAttribute('data-look', 'sea'); await expect(page.locator('.full img')).toHaveCount(2);
  await expect(page.locator('.full img').first()).toHaveAttribute('src', /^data:image\/jpeg/); await team.fitsPhone();
  await page.getByRole('button', { name: /^החזרה/ }).click(); await expect(page.locator('.err')).toBeVisible();
  await page.locator('textarea').fill('בתמונת הדוכן רואים מספר טלפון'); await page.getByRole('button', { name: /^החזרה/ }).click(); await team.told('הוחזר לתיקון');

  // The owner fixes and sends again; one approval publishes everything.
  await p.reload(); await biz.title('שלום'); await expect(p.locator('.box.warn')).toContainText('מספר טלפון');
  await biz.button('עיצוב העמוד').click(); await pick('תמונות').click();
  await biz.confirm(p.locator('.ph li', { hasText: 'הדוכן' }).getByRole('button'), 'להסיר את התמונה'); await expect(p.locator('.ph li')).toHaveCount(1);
  await biz.button('סיימתי, לשלוח לאישור').click(); await biz.told('נשלח לאישור הצוות');
  await team.tab('עיצובים'); await page.getByRole('button', { name: /^אישור העמוד/ }).click(); await team.told('אושר ומוצג למשקיעים');
  await inv.page.reload(); await inv.button('לעסקים שמתאימים לי').click();
  await expect(card).toHaveAttribute('data-look', 'sea'); await expect(card.locator('text')).toHaveText(SHOP);
  await expect(card.locator('.snaps figcaption')).toHaveText(['המנה <u>שלנו</u>']); await expect(card.locator('.snaps img')).toHaveAttribute('src', /^data:image\/jpeg/);

  // A later change waits too, and the owner can take it back. What investors see stays.
  await p.reload(); await biz.title('שלום'); await biz.button('עיצוב העמוד').click(); await pick('צבע ושלט').click(); await biz.button('חזרה לעיצוב האוטומטי').click(); await expect(art.locator('text')).toHaveCount(0);
  await biz.button('סיימתי, לשלוח לאישור').click(); await biz.told('נשלח לאישור הצוות'); await expect(p.locator('.pv .look')).toHaveAttribute('data-look', 'sea');
  await team.tab('עיצובים'); await expect(page).toBeVisible();
  await biz.button('עיצוב העמוד').click(); await biz.button('ביטול השליחה').click(); await biz.told('אפשר להמשיך לערוך');
  await page.getByRole('button', { name: /^אישור העמוד/ }).click(); await expect(t.locator('.msg')).toBeVisible();
  await inv.page.reload(); await inv.button('לעסקים שמתאימים לי').click(); await expect(card).toHaveAttribute('data-look', 'sea');
});

test('a photo becomes the cover: the owner picks what stays in view and matching colors, and investors see it once approved', async ({ people }) => {
  const SHOP = 'הפינה של נגה', biz = await people.business('נגה המצלמת'), inv = await people.investor('אורי הסקרן'), team = await people.team();
  const p = biz.page, art = p.locator('.dz .look').first(), tab = name => p.locator('.dz .tabs4').getByRole('button', { name, exact: true });
  /* A picture of one color, drawn by the browser. */
  const picture = async (color, w, h) => ({ name: 'pic.png', mimeType: 'image/png', buffer: Buffer.from(await p.evaluate(([color, w, h]) => {
    const c = document.createElement('canvas'); c.width = w; c.height = h; const g = c.getContext('2d'); g.fillStyle = color; g.fillRect(0, 0, w, h); return c.toDataURL('image/png').split(',')[1];
  }, [color, w, h]), 'base64') });
  const save = (design, who = biz) => who.page.evaluate(async design => {
    const api = document.documentElement.outerHTML.match(/const API = '([^']+)'/)[1], { token } = await (await fetch('/auth/token')).json();
    const r = await fetch(api + '/api/design', { method: 'PUT', body: JSON.stringify({ design, send: false }), headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + token } });
    return r.ok ? 'ok' : (await r.json()).message;
  }, design);
  await biz.join({ name: SHOP, amount: 64000, pct: 11 }); await team.approve('עסקים', SHOP);
  await p.reload(); await biz.title('שלום'); await biz.button('עיצוב העמוד').click(); await biz.title('העיצוב של העמוד שלי');

  // The Canva guide is a plain link: nothing about the owner goes with it.
  await p.getByText('רוצים לעצב תמונה ב-Canva?').click();
  const canva = p.getByRole('link', { name: 'פתיחת Canva' });
  await expect(canva).toHaveAttribute('href', 'https://www.canva.com/'); await expect(canva).toHaveAttribute('rel', 'noopener noreferrer');

  // A small picture gets a warning, a wide one does not. The suggested colors follow the picture.
  const add = async (file, cap) => { await p.locator('#ph').setInputFiles(file); await p.locator('#cap').fill(cap); await biz.button('הוספה כתמונת נושא').click(); await expect(art.locator('.cover')).toHaveAttribute('alt', cap); };
  await add(await picture('#2F9E44', 300, 200), 'שדה קטן'); await expect(p.locator('#small')).toBeVisible();
  await expect(p.locator('[data-dz^="mix:"]').first()).toHaveAttribute('data-dz', /^mix:garden/);
  await add(await picture('#1C7ED6', 1200, 700), 'הים שלנו'); await expect(p.locator('#small')).toBeHidden();
  await expect(p.locator('[data-dz^="mix:"]')).toHaveCount(3); await expect(p.locator('[data-dz^="mix:"]').first()).toHaveAttribute('data-dz', /^mix:sea/);
  await p.locator('[data-dz^="mix:sea"]').click(); await expect(art).toHaveAttribute('data-look', 'sea'); await expect(p.locator('[data-dz^="mix:sea"]')).toBeFocused();
  await expect(art.locator('svg.pic')).toHaveCount(0); await expect(art.locator('.snaps figcaption')).toHaveText(['שדה קטן']);
  await p.locator('#at-y').focus(); await p.keyboard.press('Home'); await expect(art.locator('.cover')).toHaveCSS('object-position', '50% 0%'); await expect(p.locator('.frames .wideshot')).toHaveCSS('object-position', '50% 0%'); await expect(p.locator('#at-y')).toBeFocused();
  await biz.fitsPhone();

  // Only a photo of this page can be the cover.
  const base = { color: 'sea', sign: 'plain', night: false, deco: [] };
  expect(await save({ ...base, cover: { id: 999999, x: 0, y: 0 } })).toBe('BAD_DESIGN');
  expect(await save({ ...base, cover: { id: 1, x: 0, y: 500 } })).toBe('BAD_DESIGN');

  // Removing the cover's photo brings the drawing back; choosing another photo of the page puts it on top.
  await tab('תמונות').click(); await biz.confirm(p.locator('.ph li', { hasText: 'שדה קטן' }).getByRole('button'), 'להסיר את התמונה');
  await tab('תמונת נושא').click(); await biz.button('הסרת תמונת הנושא וחזרה לציור').click(); await expect(art.locator('.cover')).toHaveCount(0); await expect(art.locator('svg.pic')).toHaveCount(1);
  await p.locator('.shotpick').click(); await expect(art.locator('.cover')).toHaveCount(1);

  await biz.button('סיימתי, לשלוח לאישור').click(); await biz.told('נשלח לאישור הצוות');
  await inv.join({ min: 63500, max: 64500 }); await inv.button('לעסקים שמתאימים לי').click();
  const card = inv.page.locator('#card'); await expect(card).toBeVisible(); await expect(card.locator('.cover')).toHaveCount(0);
  await team.tab('עיצובים'); const page = team.page.locator('.shot', { hasText: SHOP });
  await expect(page.locator('.cover')).toHaveAttribute('src', /^data:image\/jpeg/); await expect(page.locator('.full img')).toHaveCount(1);
  await page.getByRole('button', { name: /^אישור העמוד/ }).click(); await team.told('אושר ומוצג למשקיעים');
  await inv.page.reload(); await inv.button('לעסקים שמתאימים לי').click();
  await expect(card.locator('.cover')).toHaveAttribute('src', /^data:image\/jpeg/); await expect(card.locator('.cover')).toHaveAttribute('alt', 'הים שלנו');
  await expect(card.locator('#card-name')).toHaveText(SHOP); await inv.fitsPhone();
});
