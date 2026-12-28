-- The investor's portfolio: one read-only function over the deals, reports and yearly payments.
-- Run once, on the branch the site uses, after 004_annual_reports.sql and 005_annual_payments.sql; then refresh the
-- Data API schema cache (Neon's update_data_api). Adds no table and changes no data.

begin;

-- Investor: the deals they signed or invested in, what was received, what is on its way, and the next report.
-- Returns only the caller's own deals. Totals count money that really moved: nothing here is a forecast.
create function public.my_portfolio() returns json language sql stable security definer set search_path = public as $$
  with mine as (
    select d.id, d.status, d.amount, d.pct, d.term_years, d.signed_at, d.closed_at, b.name, b.sector, b.neighborhood,
           p.status as deposit, p.released_at as deposit_released_at,
           (select count(*) from annual_reports r where r.deal_id = d.id)::int as reported
    from deals d join investors i on i.id = d.investor_id join businesses b on b.id = d.business_id
    left join payments p on p.deal_id = d.id
    where i.user_id = auth.uid() and d.status in ('signed','closed')
  ), full_list as (
    select m.*,
      (select coalesce(sum(amount), 0) from annual_payments a where a.deal_id = m.id and a.status = 'released') as received,
      (select coalesce(sum(amount), 0) from annual_payments a where a.deal_id = m.id and a.status = 'held') as held,
      (select coalesce(sum(annual_due(r.deal_id, r.year)), 0) from annual_reports r where r.deal_id = m.id) as due,
      -- what the business still has to pay, year by year
      coalesce((select json_agg(json_build_object('year', r.year, 'amount', annual_due(r.deal_id, r.year)) order by r.year)
         from annual_reports r where r.deal_id = m.id and annual_due(r.deal_id, r.year) > 0), '[]'::json) as dues,
      coalesce((select json_agg(json_build_object('year', a.year, 'amount', a.amount, 'status', a.status,
            'deposited_at', a.deposited_at, 'released_at', a.released_at) order by a.year desc, a.id desc)
         from annual_payments a where a.deal_id = m.id and a.status in ('held','released')), '[]'::json) as payments,
      -- reports are sent in order, so the next one is the year after the last (as in deal_reports)
      case when m.status = 'closed' and m.reported < m.term_years then (
        select json_build_object('year', m.reported + 1, 'opens_at', o, 'due_at', o + interval '90 days',
                                 'open', now() >= o, 'late', now() > o + interval '90 days')
        from (select m.closed_at + make_interval(years => m.reported + 1) as o) x) end as next_report
    from mine m)
  select json_build_object(
    'invested', coalesce(sum(amount) filter (where status = 'closed'), 0),
    'received', coalesce(sum(received), 0), 'held', coalesce(sum(held), 0), 'due', coalesce(sum(due), 0),
    'items', coalesce(json_agg(f order by f.closed_at desc nulls first, f.id desc), '[]'::json))
  from full_list f $$;

revoke execute on function public.my_portfolio() from public;
grant execute on function public.my_portfolio() to authenticated;

commit;
