import { test, expect } from './people.mjs';

test('the owner finishes the page and sends it once; the team approves all of it, and only then investors see it', async ({ people }) => {
  const SHOP = 'הדג של רמי', biz = await people.business('רמי המעצב'), inv = await people.investor('יואב המתעניין'), team = await people.team();
  const p = biz.page, t = team.page, art = p.locator('.dz .look'), pick = name => p.locator('.dz .ctl').getByRole('button', { name, exact: true });
  const shot = { name: 'dish.png', mimeType: 'image/png', buffer: await p.screenshot() };
  await biz.join({ name: SHOP, amount: 80000, pct: 13 });
  await team.approve('עסקים', SHOP);
  await p.reload(); await biz.title('שלום');

  // Colors, sign, evening and decorations change the page at once.
  await biz.button('עיצוב העמוד').click(); await biz.title('העיצוב של העמוד שלי');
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
  await p.reload(); await biz.title('שלום'); await biz.button('עיצוב העמוד').click(); await biz.button('חזרה לעיצוב האוטומטי').click(); await expect(art.locator('text')).toHaveCount(0);
  await biz.button('סיימתי, לשלוח לאישור').click(); await biz.told('נשלח לאישור הצוות'); await expect(p.locator('.pv .look')).toHaveAttribute('data-look', 'sea');
  await team.tab('עיצובים'); await expect(page).toBeVisible();
  await biz.button('עיצוב העמוד').click(); await biz.button('ביטול השליחה').click(); await biz.told('אפשר להמשיך לערוך');
  await page.getByRole('button', { name: /^אישור העמוד/ }).click(); await expect(t.locator('.msg')).toBeVisible();
  await inv.page.reload(); await inv.button('לעסקים שמתאימים לי').click(); await expect(card).toHaveAttribute('data-look', 'sea');
});
