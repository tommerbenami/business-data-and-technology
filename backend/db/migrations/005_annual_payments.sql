-- The yearly payment to the investor: their share of the contractual profit, through the SIMULATED provider (MockPay).
-- Run once, as one transaction, on the branch the site uses, after 004_annual_reports.sql; then refresh the Data API
-- schema cache (Neon's update_data_api). Only adds a table and functions, and replaces deal_reports().
--
-- Flow, the same trust route as the first deposit in 003:
--   report sent -> the business starts the payment ('pending', a random checkout reference) -> the provider's checkout
--   -> approved: 'held' in trust / declined: 'failed' / 'canceled' -> the team releases it to the investor: 'released'.
-- Rules:
--   * The amount is always what is still due: investor_share (after an audit, by the audited profit) less what was
--     already paid. It never comes from the page. A loss means nothing is due. No platform fee on this payment.
--   * An audit that raises the share leaves a balance to pay. One that lowers it below what was paid is shown as
--     overpaid; nothing is taken back automatically.
-- As in 003, a real provider would replace mock_pay_annual() with its signed webhook. No card or bank details exist here.

begin;

create table public.annual_payments (
  id            bigint generated always as identity primary key,
  deal_id       bigint not null,
  year          smallint not null,
  amount        numeric(12,2) not null check (amount > 0),
  status        text not null default 'pending' check (status in ('pending','held','released','failed','canceled')),
  provider      text not null default 'MockPay (סימולציה)',
  -- what the checkout page is opened with: unguessable, and only the deal's business owner ever sees it
  checkout_ref  uuid not null unique default gen_random_uuid(),
  created_at    timestamptz not null default now(),
  deposited_at  timestamptz,
  released_at   timestamptz,
  foreign key (deal_id, year) references public.annual_reports (deal_id, year) on delete cascade,
  constraint annual_payments_held_time     check (status not in ('held','released') or deposited_at is not null),
  constraint annual_payments_released_time check (status <> 'released' or released_at is not null)
);
create index annual_payments_report_idx on public.annual_payments (deal_id, year);
-- One open checkout per report, so a double click cannot pay twice.
create unique index annual_payments_one_open on public.annual_payments (deal_id, year) where status = 'pending';
-- No grants and no policies: only the functions below reach it.
alter table public.annual_payments enable row level security;

-- Internal: what the business already paid for one year (in trust or passed on).
create function public.annual_paid(p_deal_id bigint, p_year int) returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(sum(amount), 0) from annual_payments where deal_id = p_deal_id and year = p_year and status in ('held','released') $$;

-- Internal: what is still due to the investor for one year.
create function public.annual_due(p_deal_id bigint, p_year int) returns numeric language sql stable security definer set search_path = public as $$
  select greatest(investor_share - annual_paid(deal_id, year), 0) from report_payouts where deal_id = p_deal_id and year = p_year $$;

-- deal_reports() as in 004, plus what was paid, what is still due and the payments of each year.
create or replace function public.deal_reports(p_deal_id bigint) returns json language plpgsql stable security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); d deals%rowtype; n int; prev numeric; opens timestamptz;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  select * into d from deals where id = p_deal_id;
  if d.status <> 'closed' then raise exception 'NOT_CLOSED'; end if;
  select coalesce(max(year), 0) + 1 into n from annual_reports where deal_id = p_deal_id;
  select contractual_profit into prev from report_payouts where deal_id = p_deal_id and year = n - 1;
  opens := d.closed_at + make_interval(years => n);
  return json_build_object(
    'id', d.id, 'side', side, 'pct', d.pct, 'term_years', d.term_years, 'closed_at', d.closed_at,
    'next', case when n <= d.term_years then json_build_object('year', n, 'opens_at', opens, 'due_at', opens + interval '90 days',
        'open', now() >= opens, 'late', now() > opens + interval '90 days', 'prev_profit', prev,
        -- under this the explanation is required; null when there is nothing to compare with
        'explain_below', case when prev > 0 then round(prev * 0.7, 2) end) end,
    'total_released', (select coalesce(sum(amount), 0) from annual_payments where deal_id = p_deal_id and status = 'released'),
    'reports', coalesce((select json_agg(x order by x.year desc) from (
        select r.year, r.pre_tax_profit, r.adj_a, r.adj_b, r.adj_c, r.adj_d, r.contractual_profit, r.explanation, r.submitted_at,
               r.submitted_at > d.closed_at + make_interval(years => r.year::int) + interval '90 days' as late,
               p.investor_share, f.file_name, f.size_bytes,
               annual_paid(r.deal_id, r.year) as paid, greatest(p.investor_share - annual_paid(r.deal_id, r.year), 0) as due,
               greatest(annual_paid(r.deal_id, r.year) - p.investor_share, 0) as overpaid,
               coalesce((select json_agg(json_build_object('status', a.status, 'amount', a.amount, 'deposited_at', a.deposited_at, 'released_at', a.released_at) order by a.id)
                  from annual_payments a where a.deal_id = r.deal_id and a.year = r.year and a.status in ('held','released')), '[]'::json) as payments,
               r.audit_requested, r.audit_requested_at, r.audited_profit, r.audit_note, r.audited_at,
               round(audit_gap(r.contractual_profit, r.audited_profit), 2) as audit_gap,
               case when r.audited_at is not null then
                 case when audit_gap(r.contractual_profit, r.audited_profit) > 5 then 'biz' else 'inv' end end as audit_paid_by
        from annual_reports r join report_payouts p using (deal_id, year) left join report_files f using (deal_id, year)
        where r.deal_id = p_deal_id) x), '[]'::json));
end $$;

-- Business owner: start (or return to) the payment of what is due for one year. Returns the checkout reference.
create function public.start_annual_payment(p_deal_id bigint, p_year int) returns json language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); due numeric; a annual_payments%rowtype;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  if side <> 'biz' then raise exception 'NOT_PAYER'; end if;
  -- The report's row is the lock for everything that changes what is due (this, the provider's answer and an audit).
  perform 1 from annual_reports where deal_id = p_deal_id and year = p_year for update;
  if not found then raise exception 'REPORT_NOT_FOUND'; end if;
  due := annual_due(p_deal_id, p_year);
  if due <= 0 then raise exception 'NOTHING_DUE'; end if;
  select * into a from annual_payments where deal_id = p_deal_id and year = p_year and status = 'pending';
  if a.id is not null and a.amount <> due then -- an audit changed the amount: the old checkout is closed
    update annual_payments set status = 'canceled' where id = a.id;
    a := null;
  end if;
  if a.id is null then
    insert into annual_payments (deal_id, year, amount) values (p_deal_id, p_year, due) returning * into a;
  end if;
  return json_build_object('checkout_ref', a.checkout_ref, 'amount', a.amount, 'year', a.year);
end $$;

-- The provider's checkout page: what is being paid. Only the deal's business owner can open it.
create function public.annual_checkout(p_ref uuid) returns json language plpgsql stable security definer set search_path = public as $$
declare a annual_payments%rowtype;
begin
  select * into a from annual_payments where checkout_ref = p_ref;
  if a.id is null or deal_side(a.deal_id) is distinct from 'biz' then raise exception 'PAYMENT_NOT_FOUND'; end if;
  return (select json_build_object('deal_id', a.deal_id, 'year', a.year, 'status', a.status, 'amount', a.amount,
                                   'investor_name', i.name, 'provider', a.provider, 'created_at', a.created_at)
          from deals d join investors i on i.id = d.investor_id where d.id = a.deal_id);
end $$;

-- SIMULATION of the provider's answer, as mock_pay() in 003.
create function public.mock_pay_annual(p_ref uuid, p_outcome text) returns json language plpgsql security definer set search_path = public as $$
declare a annual_payments%rowtype; st text;
begin
  if p_outcome is null or p_outcome not in ('approve','decline','cancel') then raise exception 'BAD_OUTCOME'; end if;
  select * into a from annual_payments where checkout_ref = p_ref;
  if a.id is null or deal_side(a.deal_id) is distinct from 'biz' then raise exception 'PAYMENT_NOT_FOUND'; end if;
  perform 1 from annual_reports where deal_id = a.deal_id and year = a.year for update;
  select * into a from annual_payments where id = a.id for update;
  if a.status <> 'pending' then raise exception 'PAYMENT_DONE'; end if;
  if p_outcome = 'approve' and a.amount <> annual_due(a.deal_id, a.year) then raise exception 'DUE_CHANGED'; end if;
  st := case p_outcome when 'approve' then 'held' when 'decline' then 'failed' else 'canceled' end;
  update annual_payments set status = st, deposited_at = case when st = 'held' then now() end where id = a.id;
  if st = 'held' then
    perform deal_note(a.deal_id, 'העסק שילם ' || to_char(a.amount, 'FM999,999,990.00') || ' ₪ על שנה ' || a.year
      || '. הכסף מוחזק בנאמנות עד שהצוות יעביר אותו למשקיע.');
  end if;
  return json_build_object('deal_id', a.deal_id, 'year', a.year, 'status', st);
end $$;

-- The team, acting as the trustee: yearly payments by status.
create function public.team_annual_payments(p_status text) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_team() then raise exception 'NOT_TEAM'; end if;
  return coalesce((select json_agg(x order by x.at desc) from (
    select a.id, a.deal_id, a.year, a.status, a.amount, a.provider, a.created_at, a.deposited_at, a.released_at,
           coalesce(a.released_at, a.deposited_at, a.created_at) as at, b.name as business_name, i.name as investor_name,
           r.audit_requested and r.audited_at is null as audit_open
    from annual_payments a join annual_reports r using (deal_id, year) join deals d on d.id = a.deal_id
    join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
    where a.status = p_status) x), '[]'::json);
end $$;

-- The team passes held money on to the investor, in full.
create function public.release_annual_payment(p_id bigint) returns json language plpgsql security definer set search_path = public as $$
declare a annual_payments%rowtype;
begin
  if not is_team() then raise exception 'NOT_TEAM'; end if;
  select * into a from annual_payments where id = p_id for update;
  if a.id is null then raise exception 'PAYMENT_NOT_FOUND'; end if;
  if a.status <> 'held' then raise exception 'NOT_HELD'; end if;
  update annual_payments set status = 'released', released_at = now() where id = p_id;
  perform deal_note(a.deal_id, 'התשלום על שנה ' || a.year || ' הועבר למשקיע: ' || to_char(a.amount, 'FM999,999,990.00') || ' ₪.');
  return json_build_object('id', p_id, 'deal_id', a.deal_id, 'year', a.year, 'status', 'released');
end $$;

revoke execute on function public.annual_paid(bigint, int), public.annual_due(bigint, int), public.start_annual_payment(bigint, int),
  public.annual_checkout(uuid), public.mock_pay_annual(uuid, text), public.team_annual_payments(text), public.release_annual_payment(bigint) from public;
grant execute on function public.start_annual_payment(bigint, int), public.annual_checkout(uuid), public.mock_pay_annual(uuid, text),
  public.team_annual_payments(text), public.release_annual_payment(bigint) to authenticated;

commit;
