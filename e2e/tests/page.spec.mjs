import { test, expect } from './people.mjs';

test('the investor makes a page of their own; only a matched owner sees it, and only after the team approves', async ({ people }) => {
  const SHOP = 'הנגרייה של גדי', ME = 'תמר המשקיעה';
  const biz = await people.business('גדי הנגר'), other = await people.business('שכן סקרן'), inv = await people.investor(ME), team = await people.team();
  const p = inv.page, card = p.locator('.dz .pv .look'), tab = name => p.locator('.dz .wide3').getByRole('button', { name, exact: true }), pick = name => p.locator('.dz .ctl').getByRole('button', { name, exact: true });
  const call = (who, path, method = 'GET', body) => who.page.evaluate(async ([path, method, body]) => {
    const api = document.documentElement.outerHTML.match(/const API = '([^']+)'/)[1], { token } = await (await fetch('/auth/token')).json();
    return (await (await fetch(api + path, { method, body: body && JSON.stringify(body), headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + token } })).json());
  }, [path, method, body]);
  const ask = async (...a) => (await call(...a))?.message;
  await biz.join({ name: SHOP, amount: 43000, pct: 12 }); await team.approve('עסקים', SHOP);
  await other.join({ name: 'השכן ממול', amount: 47000, pct: 12 });
  await expect(other.button('עיצוב העמוד')).toBeVisible();
  await inv.join({ min: 42500, max: 43500 }); await expect(inv.button('יצירת העמוד שלי')).toBeVisible(); await team.approve('משקיעים', ME);
  await p.reload(); await inv.title('שלום');

  // The picture, the colors and the words change the page at once.
  await inv.button('יצירת העמוד שלי').click(); await inv.title('העמוד שלי');
  await pick('הרים').click(); await expect(pick('הרים')).toHaveAttribute('aria-pressed', 'true'); await expect(pick('הרים')).toBeFocused();
  await pick('ערב').click(); await inv.fitsPhone();
  await tab('צבע וסמל').click(); await pick('גן').click(); await expect(card).toHaveAttribute('data-look', 'garden');
  await pick('כתב ותיק').click(); await expect(card).toHaveAttribute('data-font', 'old'); await pick('ספר').click(); await expect(card.locator('.seal .ico-book')).toBeVisible(); await inv.fitsPhone();
  await inv.button('סיימתי, לשלוח לאישור').click(); await inv.refused('w-about', 'קצת עליי');
  await p.locator('#w-about').fill('גדלתי <b>בנחלאות</b>'); await expect(card).toContainText('גדלתי <b>בנחלאות</b>');
  await p.locator('#w-why').fill('אפשר להתקשר 050-000-0000'); await inv.button('סיימתי, לשלוח לאישור').click(); await inv.refused('w-why', 'טלפון');
  await p.locator('#w-why').fill('כי מכירים את האנשים'); await inv.fitsPhone();

  // Openings and kinds of business help with the writing: they fill the field, and a second tap takes a kind away.
  await pick('אני רוצה שהשכונה תישאר חיה.').click(); await expect(p.locator('#w-why')).toHaveValue('כי מכירים את האנשים\nאני רוצה שהשכונה תישאר חיה.'); await expect(p.locator('#w-why')).toBeFocused();
  await pick('איך הכול התחיל?').click(); await expect(card.locator('.ask1')).toContainText('איך הכול התחיל?');
  await pick('מאפיות').click(); await pick('ספרים').click(); await expect(p.locator('#w-kinds')).toHaveValue('מאפיות, ספרים'); await expect(card.locator('.tags li')).toHaveText(['מאפיות', 'ספרים']);
  await pick('ספרים').click(); await expect(pick('ספרים')).toHaveAttribute('aria-pressed', 'false'); await expect(card.locator('.tags li')).toHaveText(['מאפיות']); await inv.fitsPhone();

  // A photo takes the picture's place, and what stays in view can be moved.
  await tab('רקע').click();
  await p.locator('#mine').setInputFiles({ name: 'pic.png', mimeType: 'image/png', buffer: await p.screenshot() });
  await inv.told('התמונה נוספה'); await expect(card.locator('.cover')).toHaveAttribute('src', /^data:image\/jpeg/);
  await p.locator('#at-y').focus(); await p.keyboard.press('Home'); await expect(card.locator('.cover')).toHaveCSS('object-position', '50% 0%');
  await inv.button('שמירת טיוטה').click(); await inv.told('הטיוטה נשמרה'); await inv.fitsPhone();
  const id = await card.locator('.cover').getAttribute('data-photo');

  // Interest opens the way, but until the team approves the owner sees only the profile.
  await inv.button('חזרה לחשבון').click(); await inv.like(SHOP);
  await biz.reload(); const deal = biz.page.locator('.deal', { hasText: ME }); await expect(deal).toBeVisible(); await expect(deal.locator('.ipage')).toHaveCount(0);
  expect(await ask(biz, '/api/photos/' + id)).toBe('NOT_FOUND');
  await inv.button('עיצוב העמוד שלי').click(); await inv.button('סיימתי, לשלוח לאישור').click(); await inv.told('נשלח לאישור הצוות');
  const good = { color: 'sea', sign: 'plain', scene: 'cafe', icon: 'book', night: false, about: 'x', why: '', kinds: '', ask: '' };
  expect(await ask(inv, '/api/page', 'PUT', { page: good })).toBe('DESIGN_LOCKED');
  expect(await ask(biz, '/api/page', 'PUT', { page: good })).toBe('NO_PROFILE');
  expect(await ask(biz, '/api/team/pages')).toBe('NOT_TEAM');
  expect(await ask(inv, '/api/team/pages', 'POST', { id: 'i1', version: 1, approve: true })).toBe('NOT_TEAM');

  // The team returns it with a reason, the investor sends again, and one approval publishes everything.
  await team.tab('עמודי משקיעים'); const page = team.page.locator('.shot', { hasText: ME });
  await expect(page.locator('.full img')).toHaveAttribute('src', /^data:image\/jpeg/); await team.fitsPhone();
  await page.locator('textarea').fill('כדאי לספר עוד קצת'); await page.getByRole('button', { name: /^החזרה/ }).click(); await team.told('הוחזר לתיקון');
  await p.reload(); await inv.title('שלום'); await expect(p.locator('.box.warn')).toContainText('לספר עוד קצת');
  await inv.button('עיצוב העמוד שלי').click(); await tab('קצת עליי').click(); await p.locator('#w-kinds').fill('סדנאות'); await inv.button('סיימתי, לשלוח לאישור').click(); await inv.told('נשלח לאישור הצוות');
  await team.tab('עמודי משקיעים'); await page.getByRole('button', { name: /^אישור העמוד/ }).click(); await team.told('אושר');
  await biz.reload(); await expect(deal.locator('.ipage')).toHaveAttribute('open', '');
  await expect(deal.locator('.look')).toHaveAttribute('data-look', 'garden'); await expect(deal.locator('.look')).toContainText('גדלתי <b>בנחלאות</b>'); await expect(deal.locator('.look')).toContainText('סדנאות'); await expect(deal.locator('.ask1')).toContainText('איך הכול התחיל?'); await expect(deal.locator('.seal .ico-book')).toBeVisible();
  await expect(deal.locator('.cover')).toHaveAttribute('src', /^data:image\/jpeg/); await biz.fitsPhone();
  expect(await ask(biz, '/api/photos/' + id)).toBeUndefined();
  expect(await ask(other, '/api/photos/' + id)).toBe('NOT_FOUND');

  // Deleting the page takes it away from everyone at once.
  await p.reload(); await inv.title('שלום'); await inv.button('עיצוב העמוד שלי').click(); await inv.confirm(inv.button('מחיקת העמוד'), 'למחוק את העמוד'); await inv.told('העמוד נמחק');
  await biz.reload(); await expect(deal).toBeVisible(); await expect(deal.locator('.ipage')).toHaveCount(0);
  expect(await ask(biz, '/api/photos/' + id)).toBe('NOT_FOUND');

  // A new page after that is a new version: approving the first one does not let it through.
  expect((await call(inv, '/api/page', 'PUT', { page: good, send: true })).version).toBe(3);
  const mine = (await call(team, '/api/team/pages?status=pending')).find(x => x.name === ME);
  expect(await ask(team, '/api/team/pages', 'POST', { id: mine.id, version: 1, approve: true })).toBe('DESIGN_CHANGED');
});
