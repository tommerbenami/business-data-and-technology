// What the site must refuse, and the ways a deal stops. Each test uses its own range of amounts, so it sees only its own business.
import { test, expect, file, PASSWORD } from './people.mjs';

test('sign-up and sign-in: short password, wrong code, wrong password', async ({ people }) => {
  const p = await people.business();
  await p.page.goto('/');
  await p.button('המשך').click();
  await p.page.locator('[data-world="biz"]').click();
  await p.page.locator('#name').fill(p.name); await p.page.locator('#email').fill(p.email); await p.page.locator('#pw').fill('short');
  await p.button('הרשמה').click(); await p.refused('pw', 'לפחות 8 תווים');
  await p.page.locator('#pw').fill(PASSWORD); await p.button('הרשמה').click(); await p.title('אימות האימייל');
  const right = await p.code();
  await p.page.locator('#otp').fill(right === '111111' ? '222222' : '111111');
  await p.page.getByRole('button', { name: 'אימות', exact: true }).click(); await p.refused('otp', 'הקוד שגוי');
  await p.page.locator('#otp').fill(right);
  await p.page.getByRole('button', { name: 'אימות', exact: true }).click(); await p.title('פרופיל העסק');
  await p.page.locator('#out').click(); await p.told('התנתקת');
  await p.signIn('wrong-password'); await p.refused('pw', 'האימייל או הסיסמה שגויים');
  await p.signIn(); await p.title('פרופיל העסק'); // this browser remembers the choice made at sign-up
});

test('forgotten password: a code by email and a new password, and the old one stops working', async ({ people }) => {
  const p = await people.business(), NEW = 'e2e-password-2';
  const ask = async email => { await p.page.locator('#email').fill(email); await p.button('שליחת קוד').click(); await p.title('סיסמה חדשה'); };
  await p.signUp('biz'); await p.page.locator('#out').click(); await p.told('התנתקת');
  await p.page.locator('#email').fill(p.email); await p.button('שכחתי סיסמה').click(); await p.title('שכחת סיסמה?');
  await expect(p.page.locator('#email')).toHaveValue(p.email); // carried over from sign-in
  await p.page.locator('#email').fill('not-an-email'); await p.button('שליחת קוד').click(); await p.refused('email', 'לא תקינה');

  // An email without an account gets the same screen, and no code works for it
  await ask('nobody-' + p.email); await expect(p.page.locator('main')).toContainText('אם יש חשבון עם האימייל הזה');
  await p.page.locator('#otp').fill('123456'); await p.page.locator('#pw').fill(NEW); await p.button('שמירת הסיסמה').click(); await p.refused('otp', 'הקוד שגוי');

  await p.button('אימייל אחר').click(); await ask(p.email); await p.fitsPhone();
  const right = await p.code();
  await p.page.locator('#otp').fill(right); await p.page.locator('#pw').fill('short'); await p.button('שמירת הסיסמה').click(); await p.refused('pw', 'לפחות 8 תווים');
  await p.page.locator('#pw').fill(NEW); await p.page.locator('#otp').fill(right === '111111' ? '222222' : '111111');
  await p.button('שמירת הסיסמה').click(); await p.refused('otp', 'הקוד שגוי');
  await p.page.locator('#otp').fill(right); await p.button('שמירת הסיסמה').click(); await p.told('הסיסמה הוחלפה');
  await p.signIn(); await p.refused('pw', 'האימייל או הסיסמה שגויים');
  await p.signIn(NEW); await p.title('פרופיל העסק');
});

test('details: a wrong ID number and a wrong file type are refused, and nothing is sent while something is missing', async ({ people }) => {
  const p = await people.investor();
  await p.signUp('inv');
  await p.page.locator('#f button[type=submit], #f .pri').last().click(); await p.title('אימות זהות');
  await p.page.locator('#file-id_card').setInputFiles({ name: 'a.txt', mimeType: 'text/plain', buffer: Buffer.from('x') });
  await expect(p.page.locator('.doc')).toContainText('אפשר להעלות רק קובץ PDF, JPG או PNG.');
  await p.page.locator('#kid').fill('123456789'); await p.button('שמירה וחזרה לסיכום').click(); await p.refused('kid', 'מספר הזהות לא תקין');
  await p.button('חזרה בלי לשמור').click();
  await expect(p.page.locator('#submit-review')).toBeDisabled();
});

test('the team returns a business for correction, and it is sent again', async ({ people }) => {
  const biz = await people.business('דנה התיקון'), team = await people.team(), SHOP = 'מאפיית התיקון';
  await biz.join({ name: SHOP, amount: 30000, pct: 10 });
  await team.open('עסקים', SHOP);
  await team.page.locator('#reject').click(); await team.refused('note', 'צריך לכתוב לבעל העסק מה לתקן');
  await team.page.locator('#note').fill('החשבונית לא קריאה'); await team.page.locator('#reject').click(); await team.told('הוחזרה לתיקון');
  await biz.reload(); await expect(biz.page.getByText('החשבונית לא קריאה')).toBeVisible();
  await biz.button('פרטי זיהוי ומסמכים').click();
  await biz.page.locator('#file-invoice').setInputFiles(file('invoice-2.pdf')); await expect(biz.page.getByText('invoice-2.pdf')).toBeVisible();
  await biz.button('שמירה וחזרה לסיכום').click();
  await biz.button('שליחה מחדש לבדיקה').click(); await biz.told('נשלח לבדיקת הצוות');
  await team.approve('עסקים', SHOP);
});

test('an investor who was not approved can look but not show interest; a declined investor gets no chat', async ({ people }) => {
  const biz = await people.business('דנה הדחייה'), inv = await people.investor('יואב הדחייה'), team = await people.team(), SHOP = 'מאפיית הדחייה';
  await biz.join({ name: SHOP, amount: 40000, pct: 10 }); await inv.join({ min: 39000, max: 41000 });
  await team.approve('עסקים', SHOP);
  await inv.button('לעסקים שמתאימים לי').click();
  await expect(inv.page.locator('#card-name')).toHaveText(SHOP); await expect(inv.page.locator('#like')).toBeDisabled();
  await team.approve('משקיעים', inv.name);
  await inv.reload(); await inv.like(SHOP);
  await biz.reload(); await biz.confirm(biz.button('דחייה של ' + inv.name), 'לדחות את'); await biz.told('דחית את ' + inv.name);
  await inv.reload();
  await expect(inv.page.getByText('העסק דחה')).toBeVisible(); await expect(inv.button('צ׳אט עם')).toHaveCount(0);
});

test('the talks end without an agreement', async ({ people }) => {
  const biz = await people.business('דנה הסיום'), inv = await people.investor('יואב הסיום'), team = await people.team(), SHOP = 'מאפיית הסיום';
  await biz.join({ name: SHOP, amount: 50000, pct: 10 }); await inv.join({ min: 49000, max: 51000 });
  await team.approve('עסקים', SHOP); await team.approve('משקיעים', inv.name);
  await inv.reload(); await inv.like(SHOP);
  await biz.reload(); await biz.button('אישור ופתיחת צ׳אט').click(); await biz.button('התנאים וההצעות').click();
  await biz.confirm(biz.page.locator('#end-deal'), 'לסיים את המשא ומתן'); await biz.told('המשא ומתן הסתיים');
  await inv.reload(); await inv.button('צ׳אט עם ' + SHOP).click();
  await expect(inv.page.getByText('הצ׳אט סגור')).toBeVisible(); await expect(inv.page.locator('#msg')).toHaveCount(0);
});

test('the server refuses team actions and other people\'s deals from a regular account', async ({ people }) => {
  const p = await people.investor(); await p.signUp('inv');
  const tried = await p.page.evaluate(async () => {
    const { token } = await (await fetch('/auth/token')).json();
    const api = 'http://127.0.0.1:' + (Number(location.port) + 1), call = async (path, body, t = token) => {
      const r = await fetch(api + path, { method: body ? 'POST' : 'GET', body: body && JSON.stringify(body), headers: { 'Content-Type': 'application/json', ...(t ? { Authorization: 'Bearer ' + t } : {}) } });
      return { status: r.status, message: (await r.json()).message };
    };
    return { list: await call('/api/team/biz?status=pending'), release: await call('/api/team/payments', { deal_id: 1 }), chat: await call('/api/deals/999999/messages'), none: await call('/api/me', null, '') };
  });
  expect(tried.list.message).toBe('NOT_TEAM'); expect(tried.release.message).toBe('NOT_TEAM');
  expect(tried.chat.status).toBeGreaterThanOrEqual(400); expect(tried.none.status).toBe(401);
});

test('welcome: the picture leads to the choice or to sign-in, and a signed-in user skips it', async ({ people }) => {
  const p = await people.business('דנה הפותחת'), page = p.page;
  await page.emulateMedia({ reducedMotion: 'no-preference' }); // the other tests ask for less motion
  await page.goto('/'); await p.title('כל השקעה מתחילה בחיבור');
  await expect(page.locator('.film video')).toHaveJSProperty('muted', true);
  await expect.poll(() => page.locator('.film video').evaluate(v => v.currentTime)).toBeGreaterThan(0);
  await expect(page.locator('.film video')).toHaveJSProperty('loop', true);
  await p.button('עצירת התנועה').click(); await expect(page.locator('.film video')).toHaveJSProperty('paused', true);
  await p.button('הפעלת התנועה').click(); await expect(page.locator('.film video')).toHaveJSProperty('paused', false);
  await p.button('המשך').click();
  await expect(page.locator('[data-world="biz"]')).toBeVisible(); await expect(page.locator('[data-world="inv"]')).toBeVisible();
  await page.goto('/'); await p.button('כבר יש לי חשבון').click(); await p.title('התחברות');
  await p.signUp('biz');
  await page.goto('/'); await p.title('פרופיל העסק');
  await page.emulateMedia({ reducedMotion: 'reduce' }); await page.context().clearCookies();
  await page.goto('/'); await p.title('כל השקעה מתחילה בחיבור'); await expect(page.locator('.film video')).toHaveCount(0);
});

test('welcome: a device that refuses to play videos gets the moving picture, with nothing to tap', async ({ people }) => {
  const p = await people.business('דנה החוסכת'), page = p.page;
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await page.addInitScript(() => { HTMLMediaElement.prototype.play = () => Promise.reject(new DOMException('no', 'NotAllowedError')); });
  await page.goto('/'); await p.title('כל השקעה מתחילה בחיבור');
  await expect.poll(() => page.locator('.film img').evaluate(i => i.naturalWidth)).toBe(800);
  await expect(page.locator('.film video')).toHaveCount(0);
  await p.button('עצירת התנועה').click(); await expect(page.locator('.film img')).toBeHidden();
  await p.button('הפעלת התנועה').click(); await expect(page.locator('.film img')).toBeVisible();
});

test('phone: the main screens fit the width in both worlds', async ({ people }) => {
  const phone = { viewport: { width: 375, height: 812 }, hasTouch: true, isMobile: true };
  // Not innerWidth: a phone browser zooms out and widens it when the page is too wide.
  const fits = async p => expect(await p.page.evaluate(() => document.documentElement.scrollWidth), 'page width').toBeLessThanOrEqual(375);
  const biz = await people.business('דנה הנייד', phone), inv = await people.investor('יואב הנייד', phone);
  await biz.page.goto('/'); await biz.title('כל השקעה'); await fits(biz);
  await biz.button('המשך').click(); await fits(biz);
  await biz.join({ name: 'מאפיית הנייד', amount: 60000, pct: 10 }); await fits(biz);
  await inv.join({ min: 59000, max: 61000 }); await fits(inv);
  await inv.button('לעסקים שמתאימים לי').click(); await inv.title('עסקים שמתאימים לך'); await fits(inv);
});

test('the card gets a look from what the owner writes, and investors see the same one', async ({ people }) => {
  const biz = await people.business('דנה המעצבת'), inv = await people.investor('יואב הצופה'), team = await people.team(), p = biz.page;
  await biz.signUp('biz');
  const look = p.locator('#pv .look'), fill = (id, v) => p.locator('#' + id).fill(v);
  await fill('bname', 'מתוק ללב'); await p.locator('#sector').selectOption('מאפייה');
  await fill('desc', 'שוקולד בעבודת יד'); await expect(look).toHaveAttribute('data-look', 'stone');
  await fill('desc', 'עוגות חתונה וקינוחים <u>מעוצבים</u>'); await expect(look).toHaveAttribute('data-look', 'rose');
  await expect(look.locator('u')).toHaveCount(0); // what the owner wrote stays text
  await fill('hood', 'נחלאות'); await fill('amount', '70000'); await fill('pct', '10'); await fill('purpose', 'תנור חדש');
  await biz.button('שמירה והמשך למסמכים').click(); await biz.title('פרטי זיהוי ומסמכים');
  await biz.sendDocs(['id_card', 'registration', 'invoice']);
  await team.approve('עסקים', 'מתוק ללב');
  await inv.join({ min: 69000, max: 71000 });
  await inv.button('לעסקים שמתאימים לי').click();
  await expect(inv.page.locator('#card')).toHaveAttribute('data-look', 'rose');
  await expect(inv.page.locator('#card u')).toHaveCount(0);
  await inv.page.locator('#card').screenshot({ path: 'test-results/look.png' });
});
