-- Synthetic demo data for the platform schema (db/schema.sql).
-- Businesses and investors come from the prototype's BIZ and SEED_INV lists.
-- Users are placeholder Neon Auth rows with @example.com emails and no password, so nobody can sign in as them.
-- Run as one transaction. To remove it all: delete from neon_auth."user" where email like '%@example.com';
-- (businesses/investors cascade; delete deals first, since deals restrict deletes).

-- 1. Placeholder users
insert into neon_auth."user" (id, name, email, "emailVerified", "createdAt", "updatedAt")
select gen_random_uuid(), v.n, v.e, true, now(), now() from (values
 ('בעלים: מכולת אורן','owner.b1@example.com'),('בעלים: מאפיית הגפן','owner.b2@example.com'),
 ('בעלים: קפה הצומת','owner.b3@example.com'),('בעלים: מספרת הרחוב','owner.b4@example.com'),
 ('בעלים: מסעדת הפינה','owner.b5@example.com'),('בעלים: פרחי השוק','owner.b6@example.com'),
 ('בעלים: סטודיו נשימה','owner.b7@example.com'),('בעלים: מכולת הגבעה','owner.b8@example.com'),
 ('בעלים: מאפיית שחר','owner.b9@example.com'),('בעלים: הפינה הירוקה','owner.b10@example.com'),
 ('בעלים: ספרי הקשת','owner.b11@example.com'),('בעלים: מכבסת הדר','owner.b12@example.com'),
 ('משקיע א׳','investor.i1@example.com'),('משקיעה ב׳','investor.i2@example.com'),
 ('משקיע ג׳','investor.i3@example.com'),('משקיעה ד׳','investor.i4@example.com'),
 ('משקיע ה׳','investor.i5@example.com')) v(n,e);

-- 2. Businesses
insert into public.businesses (owner_user_id,name,neighborhood,sector,annual_turnover,requested_amount,offered_pct,purpose,description,strengths,profile_score,verified,published)
select u.id,v.name,v.hood,v.sector,v.turnover,v.amount,v.pct,v.purpose,v.descr,v.strengths,v.score,true,true from (values
 ('owner.b1@example.com','מכולת אורן','קטמון','מכולת',1100000,20000,10,'הקמת אגף מאפים וקירור חדש','מכולת שכונתית פתוחה 11 שנה, לקוחות קבועים ומשלוחים לבניינים סמוכים.','לקוחות קבועים, מיקום ברחוב ראשי',8),
 ('owner.b2@example.com','מאפיית הגפן','נחלאות','מאפייה',780000,25000,12,'החלפת תנור וחידוש ציוד אפייה','מאפייה משפחתית שמוכרת גם לקייטרינג ולקפה בסביבה.','מתכונים ייחודיים, הזמנות קבועות מבתי קפה',9),
 ('owner.b3@example.com','קפה הצומת','בקעה','בית קפה',640000,22000,14,'הרחבת ישיבה בחוץ ומערכת הזמנות','בית קפה קטן בצומת עמוס, בעיקר בוקר וצהריים.','תנועת הולכי רגל גבוהה',7),
 ('owner.b4@example.com','מספרת הרחוב','רחביה','מספרה',310000,15000,8,'כיסאות וציוד חדשים','מספרה עם שלוש עמדות.','תור קבוע',6),
 ('owner.b5@example.com','מסעדת הפינה','מחנה יהודה','מסעדה',1800000,60000,9,'שיפוץ מטבח','מסעדה ותיקה בשוק.','שם מוכר באזור',8),
 ('owner.b6@example.com','פרחי השוק','מחנה יהודה','חנות',420000,24000,11,'מקרר תצוגה ומלאי לחגים','חנות פרחים עם הזמנות לאירועים.','הזמנות מראש לחגים',6),
 ('owner.b7@example.com','סטודיו נשימה','עמק רפאים','סטודיו',260000,20000,20,'שיפוץ אולם ומזרנים','סטודיו ליוגה ופילאטיס.','קהילה קבועה',5),
 ('owner.b8@example.com','מכולת הגבעה','גבעת שאול','מכולת',950000,23000,9,'מדפים חדשים ומערכת קופה','מכולת שכונתית עם משלוחים.','שירות אישי, משלוחים',8),
 ('owner.b9@example.com','מאפיית שחר','בית הכרם','מאפייה',690000,25000,15,'רכישת רכב משלוחים קטן','מאפייה עם מכירה לחנויות.','חוזים עם שלוש חנויות',7),
 ('owner.b10@example.com','הפינה הירוקה','תלפיות','בית קפה',380000,21000,13,'מכונת קפה מקצועית','בית קפה שכונתי עם אפשרות ישיבה בחצר.','חצר שקטה',6),
 ('owner.b11@example.com','ספרי הקשת','האוניברסיטה','חנות',210000,20000,7,'מלאי ספרי לימוד','חנות ספרים משומשים.','סטודנטים, מלאי עשיר',5),
 ('owner.b12@example.com','מכבסת הדר','גילה','שירותים',540000,25000,12,'מכונת כביסה תעשייתית','מכבסה עם לקוחות מלונות קטנים.','חוזה קבוע עם שני מלונות',7)
) v(email,name,hood,sector,turnover,amount,pct,purpose,descr,strengths,score)
join neon_auth."user" u on u.email=v.email;

-- 3. Investors
insert into public.investors (user_id,display_name,neighborhood,strengths,min_amount,max_amount,min_pct,max_pct,sectors)
select u.id,v.name,v.hood,v.strengths,v.mn,v.mx,v.pmn,v.pmx,v.sectors from (values
 ('investor.i1@example.com','משקיע א׳','רחביה','לקוח קבוע של העסק, ניסיון בקמעונאות',18000,22000,8,12,array['מכולת','חנות']),
 ('investor.i2@example.com','משקיעה ב׳','בית וגן','ניהלה עסק משפחתי 15 שנה',20000,25000,10,14,array['מאפייה','מספרה','סטודיו']),
 ('investor.i3@example.com','משקיע ג׳','תלפיות','רואה חשבון, מבין בדוחות',20000,25000,8,15,array['מכולת','מאפייה','שירותים']),
 ('investor.i4@example.com','משקיעה ד׳','קריית יובל','שכנה, קונה בעסק כל שבוע',18000,22000,12,18,array['בית קפה','שירותים']),
 ('investor.i5@example.com','משקיע ה׳','הר נוף','משקיע פרטי בעסקים קטנים',22000,25000,8,12,array['מסעדה','בית קפה'])
) v(email,name,hood,strengths,mn,mx,pmn,pmx,sectors)
join neon_auth."user" u on u.email=v.email;

-- 4. Swipes
insert into public.swipes (investor_id,business_id,direction,created_at)
select i.id,b.id,v.dir,v.at::timestamptz from (values
 ('משקיע א׳','מכולת אורן','like','2024-11-20'),('משקיע א׳','פרחי השוק','like','2026-10-02'),('משקיע א׳','ספרי הקשת','pass','2026-10-02'),
 ('משקיעה ב׳','מאפיית הגפן','like','2026-08-15'),('משקיעה ב׳','מספרת הרחוב','like','2026-07-01'),('משקיעה ב׳','סטודיו נשימה','pass','2026-08-15'),
 ('משקיע ג׳','מכולת הגבעה','like','2025-01-10'),('משקיע ג׳','מאפיית שחר','like','2026-11-28'),('משקיע ג׳','מכבסת הדר','pass','2026-11-28'),
 ('משקיעה ד׳','קפה הצומת','like','2026-10-20'),('משקיעה ד׳','מכבסת הדר','like','2026-12-05'),('משקיעה ד׳','הפינה הירוקה','pass','2026-12-05'),
 ('משקיע ה׳','מסעדת הפינה','like','2024-04-10'),('משקיע ה׳','הפינה הירוקה','like','2026-05-12'),('משקיע ה׳','קפה הצומת','pass','2026-05-12')
) v(inv,biz,dir,at)
join public.investors i on i.display_name=v.inv join public.businesses b on b.name=v.biz;

-- 5. Deals (one of each status, three active)
insert into public.deals (business_id,investor_id,status,matched,negotiated,amount,pct,term_years,started_at,created_at,updated_at)
select b.id,i.id,v.st,v.m,v.n,v.amount,v.pct,v.term,v.started,v.created,coalesce(v.started,v.created) from (values
 ('מכולת אורן','משקיע א׳','closed',true,true,20000::numeric,10::numeric,5::smallint,'2025-01-15'::timestamptz,'2024-11-20'::timestamptz),
 ('מכולת הגבעה','משקיע ג׳','closed',true,true,23000,9,4,'2025-03-01','2025-01-10'),
 ('מסעדת הפינה','משקיע ה׳','closed',true,true,24000,9,6,'2024-06-01','2024-04-10'),
 ('מאפיית הגפן','משקיעה ב׳','signed',true,true,22000,12,5,null,'2026-08-15'),
 ('קפה הצומת','משקיעה ד׳','contract',true,true,20000,14,4,null,'2026-10-20'),
 ('פרחי השוק','משקיע א׳','negotiating',true,false,null,null,null,null,'2026-10-02'),
 ('מאפיית שחר','משקיע ג׳','interested',false,false,null,null,null,null,'2026-11-28'),
 ('מכבסת הדר','משקיעה ד׳','interested',false,false,null,null,null,null,'2026-12-05'),
 ('מספרת הרחוב','משקיעה ב׳','rejected',false,false,null,null,null,null,'2026-07-01'),
 ('הפינה הירוקה','משקיע ה׳','ended',true,false,null,null,null,null,'2026-05-12')
) v(biz,inv,st,m,n,amount,pct,term,started,created)
join public.businesses b on b.name=v.biz join public.investors i on i.display_name=v.inv;

-- 6. Proposals (opening offers and counter-offers)
insert into public.deal_proposals (deal_id,proposed_by,amount,pct,term_years,created_at)
select d.id,v.by,v.amount,v.pct,v.term,v.at::timestamptz from (values
 ('מכולת אורן','משקיע א׳','inv',20000,10,5,'2024-11-20'),
 ('מכולת הגבעה','משקיע ג׳','inv',23000,8,5,'2025-01-10'),('מכולת הגבעה','משקיע ג׳','biz',23000,9,4,'2025-01-18'),
 ('מסעדת הפינה','משקיע ה׳','inv',24000,9,6,'2024-04-10'),
 ('מאפיית הגפן','משקיעה ב׳','inv',22000,11,5,'2026-08-15'),('מאפיית הגפן','משקיעה ב׳','biz',22000,12,5,'2026-08-22'),
 ('קפה הצומת','משקיעה ד׳','inv',20000,14,4,'2026-10-20'),
 ('פרחי השוק','משקיע א׳','inv',20000,10,5,'2026-10-02'),('פרחי השוק','משקיע א׳','biz',22000,11,4,'2026-10-15'),
 ('מאפיית שחר','משקיע ג׳','inv',25000,13,5,'2026-11-28'),
 ('מכבסת הדר','משקיעה ד׳','inv',20000,12,5,'2026-12-05'),
 ('מספרת הרחוב','משקיעה ב׳','inv',20000,10,5,'2026-07-01'),
 ('הפינה הירוקה','משקיע ה׳','inv',22000,9,5,'2026-05-12'),('הפינה הירוקה','משקיע ה׳','biz',21000,13,3,'2026-05-20')
) v(biz,inv,by,amount,pct,term,at)
join public.businesses b on b.name=v.biz join public.investors i on i.display_name=v.inv
join public.deals d on d.business_id=b.id and d.investor_id=i.id;

-- 7. Deal log
insert into public.deal_messages (deal_id,author,body,created_at)
select d.id,v.au,v.body,v.at::timestamptz from (values
 ('מכולת אורן','משקיע א׳','inv','הצעת פתיחה: 20,000 ₪ תמורת 10% מהרווח החוזי השנתי, ל־5 שנים','2024-11-20'),
 ('מכולת אורן','משקיע א׳','system','החוזה נחתם על ידי שני הצדדים','2025-01-13'),
 ('מכולת אורן','משקיע א׳','system','הכסף הופקד דרך ספק התשלומים. העסקה נסגרה','2025-01-15'),
 ('מכולת הגבעה','משקיע ג׳','inv','הצעת פתיחה: 23,000 ₪ תמורת 8% מהרווח החוזי השנתי, ל־5 שנים','2025-01-10'),
 ('מכולת הגבעה','משקיע ג׳','biz','הצעה נגדית: 9% ל־4 שנים','2025-01-18'),
 ('מכולת הגבעה','משקיע ג׳','system','הכסף הופקד דרך ספק התשלומים. העסקה נסגרה','2025-03-01'),
 ('מסעדת הפינה','משקיע ה׳','inv','הצעת פתיחה: 24,000 ₪ תמורת 9% מהרווח החוזי השנתי, ל־6 שנים','2024-04-10'),
 ('מסעדת הפינה','משקיע ה׳','system','הכסף הופקד דרך ספק התשלומים. העסקה נסגרה','2024-06-01'),
 ('מסעדת הפינה','משקיע ה׳','biz','דוח שנה 2: ירידה ברווח בגלל סגירת המטבח לשיפוץ','2026-06-20'),
 ('מאפיית הגפן','משקיעה ב׳','inv','הצעת פתיחה: 22,000 ₪ תמורת 11% מהרווח החוזי השנתי, ל־5 שנים','2026-08-15'),
 ('מאפיית הגפן','משקיעה ב׳','biz','הצעה נגדית: 12%','2026-08-22'),
 ('מאפיית הגפן','משקיעה ב׳','system','החוזה נחתם, ממתין להפקדה','2026-09-04'),
 ('קפה הצומת','משקיעה ד׳','inv','הצעת פתיחה: 20,000 ₪ תמורת 14% מהרווח החוזי השנתי, ל־4 שנים','2026-10-20'),
 ('קפה הצומת','משקיעה ד׳','system','ההצעה התקבלה. נוצר חוזה לחתימה','2026-11-03'),
 ('פרחי השוק','משקיע א׳','inv','הצעת פתיחה: 20,000 ₪ תמורת 10% מהרווח החוזי השנתי, ל־5 שנים','2026-10-02'),
 ('פרחי השוק','משקיע א׳','biz','הצעה נגדית: 22,000 ₪ תמורת 11% ל־4 שנים','2026-10-15'),
 ('מאפיית שחר','משקיע ג׳','inv','הצעת פתיחה: 25,000 ₪ תמורת 13% מהרווח החוזי השנתי, ל־5 שנים','2026-11-28'),
 ('מכבסת הדר','משקיעה ד׳','inv','הצעת פתיחה: 20,000 ₪ תמורת 12% מהרווח החוזי השנתי, ל־5 שנים','2026-12-05'),
 ('מספרת הרחוב','משקיעה ב׳','inv','הצעת פתיחה: 20,000 ₪ תמורת 10% מהרווח החוזי השנתי, ל־5 שנים','2026-07-01'),
 ('מספרת הרחוב','משקיעה ב׳','biz','בעל העסק דחה את ההצעה','2026-07-04'),
 ('הפינה הירוקה','משקיע ה׳','inv','הצעת פתיחה: 22,000 ₪ תמורת 9% מהרווח החוזי השנתי, ל־5 שנים','2026-05-12'),
 ('הפינה הירוקה','משקיע ה׳','biz','הצעה נגדית: 21,000 ₪ תמורת 13% ל־3 שנים','2026-05-20'),
 ('הפינה הירוקה','משקיע ה׳','system','חלון המשא ומתן הסתיים ללא הסכמה','2026-06-03')
) v(biz,inv,au,body,at)
join public.businesses b on b.name=v.biz join public.investors i on i.display_name=v.inv
join public.deals d on d.business_id=b.id and d.investor_id=i.id;

-- 8. Contracts (for deals at contract stage or later)
insert into public.contracts (deal_id,purpose,risk_ack,signed_by_business_at,signed_by_investor_at,created_at)
select d.id, b.purpose,
       d.status in ('signed','closed'),
       case when d.status in ('signed','closed') then coalesce(d.started_at - interval '2 days', d.created_at + interval '20 days') end,
       case when d.status in ('signed','closed') then coalesce(d.started_at - interval '2 days', d.created_at + interval '20 days') end,
       coalesce(d.started_at - interval '10 days', d.created_at + interval '14 days')
from public.deals d join public.businesses b on b.id=d.business_id
where d.status in ('contract','signed','closed');

-- 9. Deposits (closed deals only; 0.8% fee paid by the business)
insert into public.deposits (deal_id,amount,fee_amount,provider,provider_ref,deposited_at)
select d.id, d.amount, round(d.amount*0.008,2), 'ספק תשלומים (דמו)', 'DEMO-'||d.id, d.started_at
from public.deals d where d.status='closed';

-- 10. Annual reports (investor share = max(0, contractual profit) x deal %)
insert into public.annual_reports (deal_id,year_no,pre_tax_profit,adj_a,adj_b,adj_c,adj_d,investor_share,drop_explanation,audited,submitted_at)
select d.id,v.yr,v.pre,v.a,v.b,v.c,v.dd, round(greatest(0,v.pre+v.a+v.b+v.c+v.dd)*d.pct/100,2), v.expl, v.aud, v.at::timestamptz from (values
 ('מכולת אורן','משקיע א׳',1,180000,12000,0,5000,-3000,null,false,'2026-01-20'),
 ('מכולת הגבעה','משקיע ג׳',1,150000,8000,0,0,0,null,false,'2026-03-10'),
 ('מסעדת הפינה','משקיע ה׳',1,320000,15000,0,10000,0,null,false,'2025-06-15'),
 ('מסעדת הפינה','משקיע ה׳',2,210000,10000,0,5000,0,'המטבח נסגר לחודשיים לשיפוץ, שמומן מכספי ההשקעה',true,'2026-06-20')
) v(biz,inv,yr,pre,a,b,c,dd,expl,aud,at)
join public.businesses b on b.name=v.biz join public.investors i on i.display_name=v.inv
join public.deals d on d.business_id=b.id and d.investor_id=i.id;
