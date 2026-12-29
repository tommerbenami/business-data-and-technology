import { test, expect } from './people.mjs';

test('the bell tells each side what the other did, opens the right screen, and shows nobody else\'s news', async ({ people }) => {
  test.setTimeout(45000);
  const SHOP = 'פרחי הפעמון', biz = await people.business('דנה הפעמון'), inv = await people.investor('יואב <b>הפעמון</b>'), other = await people.investor('נועה אחרת'), team = await people.team();
  const count = who => who.page.locator('#bell-n'), panel = who => who.page.locator('#notes'), item = (who, text) => panel(who).getByRole('button', { name: text });
  const open = async who => { await who.page.locator('#bell').click(); await expect(who.page.locator('#notes-t')).toBeFocused(); };
  // Coming back to the tab checks at once, so the test does not wait for the 30 seconds.
  const look = who => who.page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));

  await expect(team.page.locator('#bell')).toBeHidden();
  await biz.join({ name: SHOP, amount: 60000, pct: 11 }); await inv.join({ min: 59000, max: 61000 }); await other.join({ min: 1000, max: 2000 });
  await expect(biz.page.locator('#bell')).toBeVisible(); await expect(count(biz)).toBeHidden();
  await open(biz); await expect(panel(biz)).toContainText('אין עדיין התראות');
  await biz.page.keyboard.press('Escape'); await expect(panel(biz)).toBeHidden(); await expect(biz.page.locator('#bell')).toBeFocused();

  // The team's answer
  await team.approve('עסקים', SHOP); await team.approve('משקיעים', inv.name);
  await look(biz); await expect(count(biz)).toHaveText(/^1/); await expect(biz.page.locator('#live')).toContainText('התראה חדשה: העסק אומת');
  await open(biz); await expect(item(biz, 'העסק אומת')).toBeVisible(); await expect(count(biz)).toBeHidden(); await biz.fitsPhone();
  await biz.page.mouse.click(8, 600); await expect(panel(biz)).toBeHidden(); // a click outside closes it

  // Interest and a match, without reloading the page
  await inv.reload(); await expect(count(inv)).toHaveText(/^1/); await inv.like(SHOP);
  await look(biz); await open(biz); await expect(item(biz, 'משקיע חדש מתעניין')).toContainText('יואב <b>הפעמון</b>'); // shown as text
  await item(biz, 'משקיע חדש מתעניין').click(); await biz.title('שלום'); await biz.button('אישור ופתיחת צ׳אט').click(); await biz.title('צ׳אט עם');
  await look(inv); await open(inv); await item(inv, 'הצ׳אט פתוח').click(); await inv.title('צ׳אט עם ' + SHOP);

  // Messages: none for the chat that is open; several unread ones are one notification, without their text
  await biz.page.locator('#msg').fill('סוד ראשון'); await biz.page.locator('#send').click(); await expect(inv.page.locator('#chat-log')).toContainText('סוד ראשון');
  await look(inv); await expect(count(inv)).toBeHidden();
  await inv.home();
  for (const m of ['סוד שני', 'סוד שלישי']) { await biz.page.locator('#msg').fill(m); await biz.page.locator('#send').click(); await expect(biz.page.locator('#chat-log')).toContainText(m); }
  await look(inv); await expect(count(inv)).toHaveText(/^1/);
  await open(inv); await expect(item(inv, 'הודעה חדשה')).toHaveCount(1); await expect(panel(inv)).not.toContainText('סוד');
  await item(inv, 'הודעה חדשה').click(); await expect(inv.page.locator('#chat-log')).toContainText('סוד שלישי');

  // Terms open the deal
  await biz.button('התנאים וההצעות').click(); await biz.page.locator('#p-amount').fill('60500'); await biz.page.locator('#p-pct').fill('12'); await biz.page.locator('#p-term').fill('3');
  await biz.button('שליחת ההצעה').click(); await biz.told('ההצעה נשלחה');
  await look(inv); await open(inv); await item(inv, 'הצעת תנאים').click(); await inv.page.locator('#accept-terms').click(); await inv.told('התנאים אושרו');
  await look(biz); await open(biz); await expect(item(biz, 'התנאים אושרו')).toBeVisible();

  // Only their own, also when asking the server directly
  await other.reload(); await expect(other.page.locator('#bell')).toBeVisible(); await expect(count(other)).toBeHidden();
  const ask = (who, path, method = 'GET', body) => who.page.evaluate(async ([path, method, body]) => {
    const api = document.documentElement.outerHTML.match(/const API = '([^']+)'/)[1], { token } = await (await fetch('/auth/token')).json();
    return (await fetch(api + path, { method, body: body && JSON.stringify(body), headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + token } })).json();
  }, [path, method, body]);
  await inv.home(); await biz.home();
  expect((await ask(other, '/api/notifications/read', 'POST', { upto: 9e9 })).items).toEqual([]);
  expect((await ask(biz, '/api/notifications')).items.length).toBeGreaterThan(2);

  await biz.page.locator('#out').click(); await biz.told('התנתקת'); await expect(biz.page.locator('#bell')).toBeHidden(); await expect(panel(biz)).toBeHidden();
});
