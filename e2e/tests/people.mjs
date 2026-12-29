// The three kinds of users, and what each of them does on the page. Everyone here is invented.
import { test as base, expect } from '@playwright/test';

export { expect };
export const PASSWORD = 'e2e-password-1'; // only for the temporary database
export const file = name => ({ name, mimeType: 'application/pdf', buffer: Buffer.from('%PDF-1.4 e2e test file') });
export const money = n => n.toLocaleString('he-IL') + ' ₪'; // as on the page
const idNumber = () => { // a made-up number with a valid check digit
  const d = String(Math.floor(Math.random() * 1e8)).padStart(8, '0');
  const sum = [...d].reduce((t, c, i) => { const n = c * (i % 2 ? 2 : 1); return t + Math.floor(n / 10) + (n % 10); }, 0);
  return d + (10 - sum % 10) % 10;
};

export class Person {
  constructor(page, name, email) { Object.assign(this, { page, name, email }); }
  /** The status message at the top of the screen. */
  async told(text) { await expect(this.page.locator('.msg')).toContainText(text); }
  /** The error under one field. */
  async refused(field, text) { await expect(this.page.locator(`#${field}-e`)).toContainText(text); }
  async title(text) { await expect(this.page.locator('#title')).toContainText(text); }
  /** The screen that is open now also fits a phone. */
  async fitsPhone() {
    const size = this.page.viewportSize();
    await this.page.setViewportSize({ width: 375, height: 812 });
    expect(await this.page.evaluate(() => document.documentElement.scrollWidth), 'page width').toBeLessThanOrEqual(375);
    await this.page.setViewportSize(size);
  }
  button(name) { return this.page.getByRole('button', { name }); }
  async home() { await this.button('חזרה לחשבון').click(); await this.title('שלום'); }
  /** Clicks a button that asks "are you sure?", checks the question, and answers yes. */
  async confirm(button, question) {
    let asked = '';
    this.page.once('dialog', d => { asked = d.message(); d.accept(); });
    await button.click();
    expect(asked).toContain(question);
  }
  async code() { return (await (await this.page.request.get('/test/code?email=' + encodeURIComponent(this.email))).json()).code; }

  async signUp(world) {
    const p = this.page;
    await p.goto('/');
    await this.button('המשך').click();
    await p.locator(`[data-world="${world}"]`).click();
    await p.locator('#name').fill(this.name); await p.locator('#email').fill(this.email); await p.locator('#pw').fill(PASSWORD);
    await this.button('הרשמה').click();
    await this.title('אימות האימייל');
    await p.locator('#otp').fill(await this.code());
    await p.getByRole('button', { name: 'אימות', exact: true }).click();
    await this.title(world === 'inv' ? 'פרופיל המשקיע' : 'פרופיל העסק');
  }
  async signIn(password = PASSWORD) {
    await this.page.goto('/');
    await this.button('כבר יש לי חשבון').click();
    await this.page.locator('#email').fill(this.email); await this.page.locator('#pw').fill(password);
    await this.page.getByRole('button', { name: 'התחברות', exact: true }).click();
  }
  async sendDocs(kinds) {
    const p = this.page;
    for (const k of kinds) {
      await p.locator('#file-' + k).setInputFiles(file(k + '.pdf'));
      await expect(p.locator('.doc', { has: p.locator('#file-' + k) })).toContainText('✓ הועלה');
    }
    await p.locator('#kname').fill(this.name); await p.locator('#kid').fill(idNumber());
    await this.button('שמירה וחזרה לסיכום').click();
    await this.told('אפשר לשלוח לבדיקת הצוות');
    await this.button('שליחה לבדיקת הצוות').click();
    await this.told('נשלח לבדיקת הצוות');
  }
  async reload() { await this.page.reload(); await this.title('שלום'); }
}

export class Business extends Person {
  async join(b) {
    const p = this.page;
    this.business = b.name;
    await this.signUp('biz');
    await p.locator('#bname').fill(b.name); await p.locator('#sector').selectOption('מאפייה'); await p.locator('#hood').fill('נחלאות');
    await p.locator('#amount').fill(String(b.amount)); await p.locator('#pct').fill(String(b.pct)); await p.locator('#purpose').fill('תנור חדש');
    await this.button('שמירה והמשך למסמכים').click();
    await this.title('פרטי זיהוי ומסמכים');
    await this.sendDocs(['id_card', 'registration', 'invoice']);
  }
}

export class Investor extends Person {
  async join(i) {
    const p = this.page;
    await this.signUp('inv');
    await p.locator('#minA').fill(String(i.min)); await p.locator('#maxA').fill(String(i.max));
    await p.locator('#f button[type=submit], #f .pri').last().click();
    await this.title('אימות זהות');
    await this.sendDocs(['id_card']);
  }
  async like(business) {
    await this.button('לעסקים שמתאימים לי').click();
    await expect(this.page.locator('#card-name')).toHaveText(business);
    await this.page.locator('#like').click();
    await expect(this.page.locator('#card')).toHaveCount(0);
    await this.home();
  }
}

export class Team extends Person {
  async tab(name) { await this.page.getByRole('group', { name: 'מה בודקים' }).getByRole('button', { name, exact: true }).click(); }
  async open(kind, name) {
    await this.tab(kind);
    await this.page.locator('.item', { hasText: name }).click();
    await this.title(name);
  }
  async approve(kind, name) { await this.open(kind, name); await this.page.locator('#approve').click(); await this.told(name); await this.told('אושר'); }
}

let n = 0;
/** `people.business()`, `.investor()`, `.team()`: each in a separate browser window. An error on any page fails the test. */
export const test = base.extend({
  people: async ({ browser }, use, info) => {
    const errors = [], open = [], id = `${info.workerIndex}-${Date.now()}`;
    const make = async (Kind, name, options = {}) => {
      const context = await browser.newContext({ baseURL: info.project.use.baseURL, locale: 'he-IL', timezoneId: 'Asia/Jerusalem', reducedMotion: 'reduce', ...options });
      open.push(context);
      const page = await context.newPage();
      page.on('pageerror', e => errors.push(`${name}: ${e.message}`));
      return new Kind(page, name, `user${++n}-${id}@example.test`);
    };
    await use({
      business: (name = 'דנה בדיקה', o) => make(Business, name, o),
      investor: (name = 'יואב בדיקה', o) => make(Investor, name, o),
      team: async () => {
        const t = await make(Team, 'צוות בדיקה');
        await t.page.request.post('/test/team', { data: { name: t.name, email: t.email, password: PASSWORD } });
        await t.signIn(); await t.title('בדיקת עסקים');
        return t;
      },
    });
    await Promise.all(open.map(c => c.close()));
    expect(errors, 'errors on the page').toEqual([]);
  },
});
