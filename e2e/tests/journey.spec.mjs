// The whole way of one deal, as three people see it: sign-up, review, swipe, chat, terms, contract, deposit, first year.
import { test, expect, money, file } from './people.mjs';

test('from sign-up to the first yearly payment', async ({ people }) => {
  test.setTimeout(process.env.SLOWMO ? 900000 : 180000);
  const SHOP = 'מאפיית המסלול';
  const [biz, inv, team] = [await people.business('דנה המסלול'), await people.investor('יואב המסלול'), await people.team()];

  await test.step('both sides sign up and send their details', async () => {
    await biz.join({ name: SHOP, amount: 20000, pct: 10 });
    await inv.join({ min: 19000, max: 21000 });
  });

  await test.step('before approval the business is not shown', async () => {
    await inv.button('לעסקים שמתאימים לי').click();
    await expect(inv.page.getByText('אין כרגע עוד עסקים')).toBeVisible();
    await inv.home();
  });

  await test.step('the team approves both', async () => {
    await team.approve('עסקים', SHOP);
    await team.approve('משקיעים', inv.name);
  });

  await test.step('the investor is interested and the business agrees to talk', async () => {
    await inv.reload(); await inv.like(SHOP);
    await biz.reload();
    await biz.button('אישור ופתיחת צ׳אט').click();
    await biz.title('צ׳אט עם ' + inv.name);
  });

  await test.step('they chat, and each sees the other without reloading', async () => {
    await inv.reload();
    await inv.button('צ׳אט עם ' + SHOP).click();
    await inv.page.locator('#msg').fill('שלום, אפשר לשמוע על התנור?'); await inv.page.locator('#send').click();
    await expect(biz.page.locator('#chat-log')).toContainText('אפשר לשמוע על התנור?');
    await biz.page.locator('#msg').fill('<b>בשמחה</b>'); await biz.page.locator('#msg').press('Enter');
    await expect(inv.page.locator('#chat-log')).toContainText('<b>בשמחה</b>'); // shown as text, not as HTML
    await expect(biz.page.locator('.way [aria-current]')).toContainText('תנאים');
    await biz.fitsPhone(); await inv.fitsPhone();
  });

  await test.step('the business offers other terms and the investor accepts', async () => {
    await biz.button('התנאים וההצעות').click();
    await biz.page.locator('#p-amount').fill('22000'); await biz.page.locator('#p-pct').fill('12'); await biz.page.locator('#p-term').fill('2');
    await biz.button('שליחת ההצעה').click(); await biz.told('ההצעה נשלחה');
    await expect(biz.page.locator('#accept-terms')).toHaveCount(0); // nobody accepts their own offer
    await inv.button('התנאים וההצעות').click();
    await expect(inv.page.locator('#accept-terms')).toBeVisible();
    await expect(inv.page.locator('.terms').first()).toContainText(money(22000));
    await inv.page.locator('#accept-terms').click(); await inv.told('התנאים אושרו');
  });

  await test.step('both sign the contract, the investor only after the risk warning', async () => {
    await biz.page.locator('#deal-reload').click(); await biz.title('החוזה');
    await expect(biz.page.locator('.way [aria-current]')).toContainText('חוזה');
    await biz.fitsPhone();
    await biz.page.locator('#c-purpose').fill('תנור חדש ומקרר'); await biz.page.locator('#save-contract').click(); await biz.told('החוזה נשמר');
    await biz.confirm(biz.page.locator('#sign'), 'לחתום על החוזה'); await biz.told('מחכים לצד השני');
    await inv.page.locator('#deal-reload').click();
    await expect(inv.page.getByText('תנור חדש ומקרר')).toBeVisible();
    await inv.page.locator('#sign').click();
    await expect(inv.page.locator('#risk-e')).toBeVisible();
    await inv.page.locator('#risk').check();
    await inv.confirm(inv.page.locator('#sign'), 'לחתום על החוזה'); await inv.told('שני הצדדים חתמו');
    await expect(inv.page.locator('.way [aria-current]')).toContainText('הפקדה');
    await inv.fitsPhone();
  });

  await test.step('the deposit: declined once, then paid', async () => {
    await inv.page.locator('#deposit').click(); await inv.title('תשלום לנאמנות');
    await expect(inv.page.locator('dl')).toContainText(money(22000));
    await expect(inv.page.locator('#app input, #app textarea')).toHaveCount(0); // no card details, ever
    await inv.page.locator('#pay-decline').click(); await inv.told('דחה את התשלום');
    await inv.page.locator('#deposit').click(); await inv.title('תשלום לנאמנות');
    await inv.confirm(inv.page.locator('#pay-approve'), money(22000)); await inv.told('העסקה נסגרה');
    await expect(inv.page.locator('.way .done')).toHaveCount(3);
  });

  await test.step('the team passes the money on, less the 0.8% fee', async () => {
    await team.tab('כספים בנאמנות');
    await team.confirm(team.page.locator('.deal', { hasText: SHOP }).getByRole('button'), money(21824)); // 22,000 - 176
    await team.told('הכסף הועבר ל' + SHOP);
    await biz.home(); await biz.button('לוח הבקרה').click();
    await expect(biz.page.locator('.tot')).toContainText(money(21824));
    await biz.fitsPhone();
  });

  await test.step('the bell reminds only the business about the report, one reminder at a time', async () => {
    const REMIND = /הדוח של שנה 1/, note = who => who.page.locator('#notes').getByRole('button', { name: REMIND });
    const later = async days => {
      const moved = await (await biz.page.request.post('/test/age', { data: { business: SHOP, days } })).json(); expect(moved.changed).toBe(1);
      await biz.page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
    };
    const see = async text => {
      await expect(biz.page.locator('#live')).toContainText(text);
      await biz.page.locator('#bell').click(); await expect(note(biz)).toHaveCount(1); await expect(note(biz)).toContainText(text); await expect(note(biz)).toContainText(inv.name);
    };
    const close = () => biz.page.keyboard.press('Escape');
    await biz.page.locator('#bell').click(); await expect(note(biz)).toHaveCount(0); await close(); // nothing a year ahead
    await later(345); await see('בקרוב ייפתח'); await biz.fitsPhone(); await close();
    await later(100); await see('המועד האחרון'); await close();
    await later(20); await see('עדיין לא הוגש'); await close();
    await later(-95); await see('ואפשר להגיש אותו');
    await note(biz).click(); await biz.title('דוחות ותשלומים');
    await inv.reload(); await inv.page.locator('#bell').click(); await expect(inv.page.locator('#notes-t')).toBeFocused(); await expect(note(inv)).toHaveCount(0); await inv.page.keyboard.press('Escape');
  });

  await test.step('a year later the business sends its report', async () => {
    await biz.title('דוחות ותשלומים'); await expect(biz.page.locator('#r-pre')).toBeVisible();
    await biz.fitsPhone();
    await biz.page.locator('#r-file').setInputFiles(file('report.pdf'));
    await biz.page.locator('#r-pre').fill('100000'); await biz.page.locator('#r-a').fill('5000');
    await expect(biz.page.locator('#r-calc')).toContainText(money(12600)); // 12% of 105,000
    await biz.page.locator('#r-ack').check();
    await biz.confirm(biz.button('הגשת הדוח'), money(105000)); await biz.told('הדוח של שנה 1 הוגש');
    await biz.page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
    await biz.page.locator('#bell').click(); await expect(biz.page.locator('#notes')).not.toContainText('נפתח, ואפשר להגיש'); await biz.page.keyboard.press('Escape');
  });

  await test.step('the business pays the share and the team passes it to the investor', async () => {
    await biz.page.locator('[data-pay-year="1"]').click(); await biz.title('תשלום לנאמנות');
    await biz.confirm(biz.page.locator('#pay-approve'), money(12600)); await biz.told('התשלום התקבל');
    await team.tab('תשלומים שנתיים');
    await team.confirm(team.page.locator('.deal', { hasText: SHOP }).getByRole('button'), money(12600));
    await team.told('הכסף הועבר ל' + inv.name);
  });

  await test.step('the investor sees it in the portfolio', async () => {
    await inv.button('תיק ההשקעות שלי').click();
    const card = inv.page.locator('.deal', { hasText: SHOP });
    await expect(card).toContainText('השקעה פעילה'); await expect(card).toContainText('1 מתוך 2');
    await expect(card.locator('.got')).toContainText(money(12600));
    await inv.fitsPhone();
  });
});
