-- The bell reminds a business owner about a yearly report: before it opens, when it opens, before the deadline and after it.
-- Run once, as one transaction, after 010, once the page that knows these kinds is live; then refresh the Data API schema
-- cache (Neon's update_data_api). Until it runs, the bell works as before, without reminders.

begin;

alter table public.notifications drop constraint notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check check (kind in ('review_ok','review_back','design_ok','design_back','interest','matched','declined','message',
                'terms','agreed','sign','signed','ended','deposited','released','report','audit','audited','yearly',
                'report_soon','report_open','report_due','report_late'));
-- One reminder of a kind for each report, also when two tabs check at the same moment.
create unique index notifications_remind_key on public.notifications (user_id, deal_id, year, kind)
  where kind in ('report_soon','report_open','report_due','report_late');

-- The caller's own reminders about the next yearly report they have to send: a month before it opens, when it opens, two weeks
-- before the deadline, and after it. There is no scheduler: they are worked out whenever the bell is checked. Each report
-- has one reminder, the newest stage, and it goes away once the report is sent.
create function public.remind_reports() returns void language sql security definer set search_path = public as $$
  with cur as (
    select x.id, x.n, case when now() > x.opens + interval '90 days' then 'report_late' when now() > x.opens + interval '76 days' then 'report_due'
                           when now() >= x.opens then 'report_open' when now() > x.opens - interval '30 days' then 'report_soon' end as kind
    from (select d.id, r.n, d.closed_at + make_interval(years => r.n) as opens
          from businesses b join deals d on d.business_id = b.id
          cross join lateral (select count(*)::int + 1 as n from annual_reports where deal_id = d.id) r
          where b.owner_user_id = auth.uid() and d.status = 'closed' and r.n <= d.term_years) x),
  gone as (
    delete from notifications o where o.user_id = auth.uid() and o.kind in ('report_soon','report_open','report_due','report_late')
      and not exists (select 1 from cur where cur.id = o.deal_id and cur.n = o.year and cur.kind = o.kind))
  insert into notifications (user_id, kind, deal_id, year) select auth.uid(), kind, id, n from cur where kind is not null
  on conflict do nothing $$;

-- The caller's own notifications: the latest 30, newest first, with the other side's name, and how many are unread.
create or replace function public.my_notifications() returns json language plpgsql security definer set search_path = public as $$
begin
  perform remind_reports();
  return json_build_object(
    'unread', (select count(*) from notifications where user_id = auth.uid() and read_at is null),
    'items', coalesce((select json_agg(x order by x.id desc) from (
      select n.id, n.kind, n.deal_id, n.year, n.created_at, n.read_at is not null as read,
             case when b.owner_user_id = auth.uid() then i.name else b.name end as name
      from notifications n left join deals d on d.id = n.deal_id left join businesses b on b.id = d.business_id left join investors i on i.id = d.investor_id
      where n.user_id = auth.uid() order by n.id desc limit 30) x), '[]'::json));
end $$;

revoke execute on function public.remind_reports() from public;

commit;
