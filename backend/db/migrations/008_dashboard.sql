-- The business owner's dashboard: one read-only function over the deals, deposits, reports and yearly payments.
-- Run once, on the branch the site uses, after 004_annual_reports.sql and 005_annual_payments.sql; then refresh the
-- Data API schema cache (Neon's update_data_api). Adds no table and changes no data.

begin;

-- Business owner: open deals, the money that really moved, and what waits for the owner now.
-- Returns only the caller's own business. Declined and ended deals come apart, in 'past', and never count in the
-- totals; amounts are never a forecast.
create function public.my_dashboard() returns json language sql stable security definer set search_path = public as $$
  with mine as (
    select d.id, d.status, d.amount, d.pct, d.term_years, d.created_at, d.closed_at, i.name,
           p.status as deposit, p.net_to_business as net, coalesce(c.signed_by_business, false) as signed_by_me,
           (select count(*) from annual_reports r where r.deal_id = d.id)::int as reported,
           -- 'held' counts as paid: the money has left the business
           (select coalesce(sum(a.amount), 0) from annual_payments a where a.deal_id = d.id and a.status in ('held','released')) as paid,
           (select coalesce(sum(annual_due(r.deal_id, r.year)), 0) from annual_reports r where r.deal_id = d.id) as due
    from deals d join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
    left join payments p on p.deal_id = d.id left join contracts c on c.deal_id = d.id
    where b.owner_user_id = auth.uid() and d.status not in ('rejected','ended')
  ), list as (
    select m.*,
      -- reports are sent in order, so the next one is the year after the last (as in deal_reports)
      case when m.status = 'closed' and m.reported < m.term_years then (
        select json_build_object('year', m.reported + 1, 'opens_at', o, 'due_at', o + interval '90 days',
                                 'open', now() >= o, 'late', now() > o + interval '90 days')
        from (select m.closed_at + make_interval(years => m.reported + 1) as o) x) end as next_report
    from mine m)
  select json_build_object(
    'received', coalesce(sum(net) filter (where deposit = 'released'), 0),
    'held', coalesce(sum(net) filter (where deposit = 'held'), 0),
    'paid', coalesce(sum(paid), 0), 'due', coalesce(sum(due), 0),
    'items', coalesce(json_agg(l order by l.created_at desc, l.id desc), '[]'::json),
    'past', coalesce((select json_agg(x order by x.created_at desc, x.id desc) from (
        select d.id, d.status, d.amount, d.pct, d.created_at, i.name
        from deals d join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
        where b.owner_user_id = auth.uid() and d.status in ('rejected','ended')) x), '[]'::json))
  from list l $$;

revoke execute on function public.my_dashboard() from public;
grant execute on function public.my_dashboard() to authenticated;

commit;
