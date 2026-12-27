/* Accessibility menu and statement of the site (IS 5568 / WCAG 2.0 AA). Self-contained: it adds its own elements to <body>,
   outside #app, which render() rebuilds, and keeps its own state in localStorage. The options are classes on <html> (a11y.css).
   index.html uses only A11Y.zoom() and A11Y.still(). Loaded at the end of <body>, before the page's own script. */
const A11Y = (() => {
  const KEY = 'minivest-a11y-v1', ZOOM = [0.9, 1, 1.15, 1.3, 1.5];
  const OPTS = [['contrast', 'ניגודיות גבוהה'], ['gray', 'גווני אפור'], ['invert', 'צבעים הפוכים'], ['links', 'הדגשת קישורים וכפתורים'],
    ['font', 'גופן קריא'], ['spacing', 'ריווח טקסט'], ['nomotion', 'עצירת אנימציות'], ['cursor', 'סמן עכבר גדול'],
    ['focus', 'פוקוס מודגש'], ['guide', 'סרגל קריאה']];
  const html = document.documentElement, $ = s => document.querySelector(s);
  /* Only known keys are taken from storage, so a damaged value cannot break the page. */
  const load = () => {
    let s = null; try { s = JSON.parse(localStorage.getItem(KEY)); } catch (e) {}
    const out = { z: Number.isInteger(s?.z) && ZOOM[s.z] ? s.z : 1 };
    for (const [k] of OPTS) out[k] = s?.[k] === true;
    return out;
  };
  let S = load();

  document.body.insertAdjacentHTML('beforeend', `
<footer class="foot">
  <button type="button" class="link" data-a11y="statement">הצהרת נגישות</button>
  <button type="button" class="link" data-a11y="menu">תפריט נגישות</button>
</footer>
<button type="button" class="a11y-fab" data-a11y="menu" aria-label="תפריט נגישות" aria-haspopup="dialog" aria-keyshortcuts="Alt+A" title="תפריט נגישות (Alt+A)">
  <svg viewBox="0 0 24 24" width="28" height="28" aria-hidden="true" focusable="false"><circle cx="12" cy="4" r="2.2" fill="currentColor"/><path d="M4 8.2c2.7.8 5.3 1.1 8 1.1s5.3-.3 8-1.1M12 9.3v5.2m0 0-3.2 7m3.2-7 3.2 7" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>
</button>
<div id="a11yGuide" aria-hidden="true"></div>
<dialog class="a11y-dlg" id="a11yMenu" aria-labelledby="a11yMenuT">
  <div class="a11y-head"><h2 id="a11yMenuT">תפריט נגישות</h2><button type="button" data-a11y="close" aria-label="סגירת תפריט הנגישות">✕</button></div>
  <div class="a11y-size" role="group" aria-labelledby="a11ySizeL"><span id="a11ySizeL">גודל טקסט</span>
    <button type="button" data-a11y="smaller" aria-label="הקטנת טקסט">א−</button>
    <output id="a11ySize"></output>
    <button type="button" data-a11y="bigger" aria-label="הגדלת טקסט">א+</button></div>
  <div class="a11y-opts" role="group" aria-label="אפשרויות תצוגה">${OPTS.map(([k, l]) => `<button type="button" data-a11y-opt="${k}">${l}</button>`).join('')}</div>
  <div class="a11y-foot"><button type="button" data-a11y="reset">איפוס ההגדרות</button><button type="button" data-a11y="statement">הצהרת נגישות</button></div>
  <p class="hint">ההגדרות נשמרות בדפדפן הזה. Alt+A פותח את התפריט, Esc סוגר.</p>
  <div class="sr-only" aria-live="polite" id="a11ySay"></div>
</dialog>
<dialog class="a11y-dlg doc-dlg" id="a11yStatement" aria-labelledby="a11yStT">
  <div class="a11y-head"><h2 id="a11yStT" tabindex="-1">הצהרת נגישות</h2><button type="button" data-a11y="close" aria-label="סגירת הצהרת הנגישות">✕</button></div>
  <p>חשוב לנו שכל אדם יוכל להשתמש ב־MiniVest, גם אנשים עם מוגבלות. אנחנו פועלים לפי חוק שוויון זכויות לאנשים עם מוגבלות, התשנ״ח־1998, ותקנות שוויון זכויות לאנשים עם מוגבלות (התאמות נגישות לשירות), התשע״ג־2013.</p>
  <h3>רמת הנגישות</h3>
  <p>היעד שלנו הוא תקן ישראלי 5568 ברמה AA, המבוסס על הנחיות WCAG 2.0. הבדיקות נעשו על ידי צוות הפיתוח, בכלי בדיקה אוטומטי ובמקלדת. עדיין לא נעשתה בדיקה של מומחה נגישות חיצוני.</p>
  <h3>מה הונגש באתר</h3>
  <ul>
    <li>תפריט נגישות: גודל טקסט, ניגודיות גבוהה, גווני אפור, צבעים הפוכים, הדגשת קישורים, גופן קריא, ריווח, עצירת אנימציות, סמן גדול, פוקוס מודגש וסרגל קריאה.</li>
    <li>שימוש באתר במקלדת בלבד, עם קישור דילוג לתוכן וסימון ברור של המיקום.</li>
    <li>כותרת לכל מסך, תוויות לשדות, וסימון של שדות חובה ושל שגיאות עבור קוראי מסך.</li>
    <li>כפתורים שמחליפים את גרירת הכרטיסים במסך העסקים.</li>
    <li>התחשבות בהגדרת ״הפחתת תנועה״ של המכשיר.</li>
  </ul>
  <h3>מגבלות ידועות</h3>
  <ul>
    <li>מסמכים שמשתמשים מעלים, כמו צילומי תעודות וקובצי PDF, מוצגים כפי שהועלו וייתכן שאינם נגישים.</li>
    <li>האתר בשלבי פיתוח, ועוד לא נבדק עם כל קוראי המסך.</li>
  </ul>
  <h3>פנייה בנושא נגישות</h3>
  <p>נתקלתם בבעיה? כתבו לנו באיזה מסך ומה קרה, ונחזור אליכם תוך 14 ימים לכל היותר.</p>
  <ul>
    <li>רכז/ת הנגישות: ורוניקה סובינה</li>
    <li>טלפון: <a href="tel:0537434766" dir="ltr">053-743-4766</a></li>
    <li>אימייל: <a href="mailto:veronika.sp.16@gmail.com" dir="ltr">veronika.sp.16@gmail.com</a></li>
  </ul>
  <p class="hint">ההצהרה עודכנה ב־27.12.2026.</p>
</dialog>`);
  const menu = $('#a11yMenu'), statement = $('#a11yStatement'), guide = $('#a11yGuide');
  const btn = a => menu.querySelector(`[data-a11y="${a}"]`);
  const say = t => { const el = $('#a11ySay'); el.textContent = ''; setTimeout(() => { el.textContent = t; }, 60); };

  function apply() {
    html.style.setProperty('--a11y-zoom', ZOOM[S.z]);
    html.classList.toggle('a11y-big', S.z > 1);
    for (const [k] of OPTS) {
      html.classList.toggle('a11y-' + k, S[k]);
      menu.querySelector(`[data-a11y-opt="${k}"]`).setAttribute('aria-pressed', S[k]);
    }
    $('#a11ySize').textContent = Math.round(ZOOM[S.z] * 100) + '%';
    btn('smaller').disabled = S.z === 0; btn('bigger').disabled = S.z === ZOOM.length - 1;
  }
  function change(patch) { Object.assign(S, patch); try { localStorage.setItem(KEY, JSON.stringify(S)); } catch (e) {} apply(); }

  /* A native modal dialog keeps Tab inside, closes on Esc and gives the focus back to the button that opened it. */
  const acts = {
    menu: () => { if (!menu.open && !statement.open) menu.showModal(); },
    statement: () => { menu.close(); statement.showModal(); statement.scrollTop = 0; $('#a11yStT').focus(); },
    close: b => b.closest('dialog').close(),
    smaller: () => size(-1), bigger: () => size(1),
    reset: () => { change({ z: 1, ...Object.fromEntries(OPTS.map(([k]) => [k, false])) }); say('הגדרות הנגישות אופסו'); },
  };
  function size(d) {
    change({ z: Math.max(0, Math.min(ZOOM.length - 1, S.z + d)) });
    /* A button that has just become disabled would lose the focus. */
    if (btn(d > 0 ? 'bigger' : 'smaller').disabled) btn(d > 0 ? 'smaller' : 'bigger').focus();
    say('גודל טקסט ' + $('#a11ySize').textContent);
  }
  document.addEventListener('click', e => {
    if (e.target === menu || e.target === statement) { /* the backdrop, not the padding */
      const r = e.target.getBoundingClientRect();
      if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom) e.target.close();
      return;
    }
    const opt = e.target.closest('[data-a11y-opt]'), b = e.target.closest('[data-a11y]');
    if (opt) change({ [opt.dataset.a11yOpt]: !S[opt.dataset.a11yOpt] });
    else if (b) acts[b.dataset.a11y](b);
  });
  document.addEventListener('keydown', e => {
    if (e.altKey && !e.ctrlKey && !e.metaKey && e.code === 'KeyA') { e.preventDefault(); menu.open ? menu.close() : acts.menu(); }
  });
  const moveGuide = y => { if (S.guide) guide.style.top = Math.max(0, y - 24) + 'px'; };
  document.addEventListener('pointermove', e => moveGuide(e.clientY));
  document.addEventListener('focusin', e => { const r = e.target.getBoundingClientRect(); moveGuide(r.top + Math.min(r.height / 2, 60)); });
  /* The skip link goes to the title of the screen that is open now. */
  $('.skip').addEventListener('click', e => { e.preventDefault(); ($('#title') || $('#app')).focus(); });
  apply();
  return { zoom: () => ZOOM[S.z], still: () => S.nomotion || matchMedia('(prefers-reduced-motion: reduce)').matches };
})();
