-- Deposit and payout through a SIMULATED payment provider ("MockPay"), up to the money reaching the business.
-- Run once, as one transaction, on the branch the site uses, after 002_contract.sql; then refresh the Data API
-- schema cache (Neon's update_data_api). Only adds columns, constraints and functions, and replaces
-- check_deal_close() and deal_contract().
--
-- Flow (spec: the money is held by a payment provider or licensed trustee, the 0.8% fee is paid by the business,
-- a deal closes only when it is signed AND deposited):
--   signed deal -> the investor starts a deposit (payment 'pending', a random checkout reference)
--   -> the provider's checkout page -> approved: payment 'held', deal 'closed' / declined: 'failed' / 'canceled'
--   -> the team, acting as the trustee, releases it: payment 'released', net amount to the business.
--
-- SIMULATION. No card or bank details exist anywhere in this system: the checkout page only has "approve" and
-- "decline" buttons, and mock_pay() is called with the investor's own session. With a real provider, mock_pay()
-- is replaced by the provider's signed webhook to the backend (checked with the provider's secret, never sent
-- to the browser), and the card details are typed only on the provider's own page.

begin;

alter table public.payments
  alter column deposited_at drop not null,
  alter column deposited_at drop default,
  alter column provider set default 'MockPay (סימולציה)';
alter table public.payments
  add column status          text not null default 'pending'
                             check (status in ('pending','held','released','failed','canceled')),
  -- what the checkout page is opened with: unguessable, and only the deal's investor ever sees it
  add column checkout_ref    uuid not null unique default gen_random_uuid(),
  add column created_at      timestamptz not null default now(),
  add column released_at     timestamptz,
  add column fail_reason     text check (length(fail_reason) <= 200),
  add column net_to_business numeric(12,2) generated always as (amount - round(amount * 0.008, 2)) stored,
  add constraint payments_held_time     check (status not in ('held','released') or deposited_at is not null),
  add constraint payments_released_time check (status <> 'released' or released_at is not null);

-- A deal closes only with both signatures and money that the provider really holds (not a pending or failed try).
create or replace function public.check_deal_close() returns trigger language plpgsql as $$
begin
  if new.status = 'closed' then
    if tg_op = 'UPDATE' and old.status = 'closed' then return new; end if;
    if not exists (select 1 from contracts c where c.deal_id = new.id and c.signed_by_business and c.signed_by_investor) then
      raise exception 'Deal % cannot close: contract not signed by both sides', new.id;
    end if;
    if not exists (select 1 from payments p where p.deal_id = new.id and p.status in ('held','released')) then
      raise exception 'Deal % cannot close: money not deposited', new.id;
    end if;
    new.closed_at := coalesce(new.closed_at, now());
  end if;
  return new;
end $$;

-- Internal: the deal's payment as each side may see it. Only the investor gets the checkout reference.
create function public.payment_json(p_deal_id bigint, p_side text) returns json language sql stable security definer set search_path = public as $$
  select json_build_object('status', p.status, 'amount', p.amount, 'fee', p.platform_fee, 'net', p.net_to_business,
    'provider', p.provider, 'created_at', p.created_at, 'deposited_at', p.deposited_at, 'released_at', p.released_at,
    'fail_reason', p.fail_reason, 'checkout_ref', case when p_side = 'inv' and p.status = 'pending' then p.checkout_ref end)
  from payments p where p.deal_id = p_deal_id $$;

-- deal_contract() as in 002, plus the payment and whether the caller may deposit now.
create or replace function public.deal_contract(p_deal_id bigint) returns json language plpgsql stable security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); d deals%rowtype; c contracts%rowtype; b businesses%rowtype; i investors%rowtype;
        pby text; missing text[] := '{}'; ps text;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  select * into d from deals where id = p_deal_id;
  select * into b from businesses where id = d.business_id;
  select * into i from investors where id = d.investor_id;
  select * into c from contracts where deal_id = p_deal_id;
  select status into ps from payments where deal_id = p_deal_id;
  pby := coalesce(d.prop_by, 'inv');
  if c.deal_id is not null then
    if btrim(c.purpose) = '' then missing := array_append(missing, 'purpose'); end if;
    if c.closure_terms = 'agreed' and btrim(coalesce(c.closure_text,'')) = '' then missing := array_append(missing, 'closure_text'); end if;
    if d.term_years not between 1 and 10 then missing := array_append(missing, 'term'); end if;
  end if;
  return json_build_object(
    'id', d.id, 'side', side, 'status', d.status, 'business_name', b.name, 'investor_name', i.name,
    'amount', d.amount, 'pct', d.pct, 'term_years', d.term_years, 'signed_at', d.signed_at, 'closed_at', d.closed_at,
    'fee', round(d.amount * 0.008, 2),
    'proposal', case when d.status = 'negotiating' then json_build_object('by', pby,
        'amount', coalesce(d.prop_amount, d.amount), 'pct', coalesce(d.prop_pct, d.pct), 'term_years', coalesce(d.prop_term, d.term_years)) end,
    'can_accept', d.status = 'negotiating' and pby <> side,
    'contract', case when c.deal_id is not null then json_build_object('version', c.version, 'purpose', c.purpose,
        'report_frequency', c.report_frequency, 'closure_terms', c.closure_terms, 'closure_text', c.closure_text,
        'signed_by_business', c.signed_by_business, 'signed_by_investor', c.signed_by_investor,
        'biz_signed_at', c.biz_signed_at, 'inv_signed_at', c.inv_signed_at, 'updated_at', c.updated_at,
        'locked', c.signed_by_business or c.signed_by_investor, 'missing', to_json(missing)) end,
    'payment', payment_json(p_deal_id, side),
    'can_deposit', side = 'inv' and d.status = 'signed' and coalesce(ps, 'none') in ('none','pending','failed','canceled'),
    'can_end', d.status in ('negotiating','contract'));
end $$;

-- Investor, on a signed deal: starts (or restarts after a failed or canceled try) the deposit of the agreed
-- amount. The amount always comes from the deal, never from the page. Returns the deal with the checkout reference.
create function public.start_deposit(p_deal_id bigint) returns json language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); d deals%rowtype; ps text;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  if side <> 'inv' then raise exception 'NOT_INVESTOR'; end if;
  select * into d from deals where id = p_deal_id for update;
  if d.status <> 'signed' then raise exception 'WRONG_STAGE'; end if;
  select status into ps from payments where deal_id = p_deal_id for update;
  if ps in ('held','released') then raise exception 'ALREADY_PAID'; end if;
  if ps is null then
    insert into payments (deal_id, amount) values (p_deal_id, d.amount);
  elsif ps in ('failed','canceled') then
    update payments set status = 'pending', amount = d.amount, checkout_ref = gen_random_uuid(), fail_reason = null, created_at = now()
     where deal_id = p_deal_id;
  end if; -- 'pending': the same checkout stays open
  if ps is distinct from 'pending' then
    perform deal_note(p_deal_id, 'המשקיע התחיל הפקדה של ' || to_char(d.amount, 'FM999,999,990') || ' ₪ דרך ספק התשלומים.');
  end if;
  return deal_contract(p_deal_id);
end $$;

-- The provider's checkout page: what is being paid. Only the deal's investor can open it.
create function public.checkout(p_ref uuid) returns json language plpgsql stable security definer set search_path = public as $$
declare p payments%rowtype; b businesses%rowtype;
begin
  select * into p from payments where checkout_ref = p_ref;
  if p.deal_id is null or deal_side(p.deal_id) is distinct from 'inv' then raise exception 'PAYMENT_NOT_FOUND'; end if;
  select b2.* into b from deals d join businesses b2 on b2.id = d.business_id where d.id = p.deal_id;
  return json_build_object('deal_id', p.deal_id, 'status', p.status, 'amount', p.amount, 'business_name', b.name,
                           'provider', p.provider, 'created_at', p.created_at);
end $$;

-- SIMULATION of the provider's answer (a real provider sends a signed webhook instead, see the top of this file).
-- approve: the money is held by the provider / trustee and the deal closes. decline / cancel: nothing moved,
-- and the investor may try again.
create function public.mock_pay(p_ref uuid, p_outcome text) returns json language plpgsql security definer set search_path = public as $$
declare p payments%rowtype; s text;
begin
  if p_outcome not in ('approve','decline','cancel') then raise exception 'BAD_OUTCOME'; end if;
  select * into p from payments where checkout_ref = p_ref for update;
  if p.deal_id is null or deal_side(p.deal_id) is distinct from 'inv' then raise exception 'PAYMENT_NOT_FOUND'; end if;
  if p.status <> 'pending' then raise exception 'PAYMENT_DONE'; end if;
  select status into s from deals where id = p.deal_id for update;
  if s <> 'signed' then raise exception 'WRONG_STAGE'; end if;
  if p_outcome = 'approve' then
    update payments set status = 'held', deposited_at = now() where deal_id = p.deal_id;
    update deals set status = 'closed' where id = p.deal_id; -- check_deal_close() checks both signatures and the money
    perform deal_note(p.deal_id, 'ההפקדה של ' || to_char(p.amount, 'FM999,999,990') || ' ₪ התקבלה אצל ספק התשלומים. העסקה נסגרה. '
      || 'הכסף מוחזק בנאמנות עד שהצוות יעביר אותו לעסק.');
  elsif p_outcome = 'decline' then
    update payments set status = 'failed', fail_reason = 'התשלום נדחה אצל ספק התשלומים (סימולציה)' where deal_id = p.deal_id;
    perform deal_note(p.deal_id, 'ההפקדה נדחתה אצל ספק התשלומים. לא עבר כסף, ואפשר לנסות שוב.');
  else
    update payments set status = 'canceled' where deal_id = p.deal_id;
  end if;
  return json_build_object('deal_id', p.deal_id, 'status', case p_outcome when 'approve' then 'held' when 'decline' then 'failed' else 'canceled' end);
end $$;

-- The team, acting as the trustee: payments by status, with the two sides.
create function public.team_payments(p_status text) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_team() then raise exception 'NOT_TEAM'; end if;
  return coalesce((select json_agg(x order by x.at desc) from (
    select p.deal_id, p.status, p.amount, p.platform_fee as fee, p.net_to_business as net, p.provider,
           p.created_at, p.deposited_at, p.released_at, coalesce(p.released_at, p.deposited_at, p.created_at) as at,
           b.name as business_name, i.name as investor_name, d.pct, d.term_years
    from payments p join deals d on d.id = p.deal_id join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
    where p.status = p_status) x), '[]'::json);
end $$;

-- The team releases held money to the business: the amount less the platform fee, which the business pays.
create function public.release_funds(p_deal_id bigint) returns json language plpgsql security definer set search_path = public as $$
declare p payments%rowtype;
begin
  if not is_team() then raise exception 'NOT_TEAM'; end if;
  select * into p from payments where deal_id = p_deal_id for update;
  if p.deal_id is null then raise exception 'PAYMENT_NOT_FOUND'; end if;
  if p.status <> 'held' then raise exception 'NOT_HELD'; end if;
  update payments set status = 'released', released_at = now() where deal_id = p_deal_id;
  perform deal_note(p_deal_id, 'הכסף הועבר לעסק: ' || to_char(p.net_to_business, 'FM999,999,990.00') || ' ₪ נטו, אחרי עמלת פלטפורמה של 0.8% ('
    || to_char(p.platform_fee, 'FM999,999,990.00') || ' ₪) שמשולמת על ידי העסק.');
  return json_build_object('deal_id', p_deal_id, 'status', 'released');
end $$;

revoke execute on function public.payment_json(bigint, text), public.start_deposit(bigint), public.checkout(uuid),
  public.mock_pay(uuid, text), public.team_payments(text), public.release_funds(bigint) from public;
grant execute on function public.start_deposit(bigint), public.checkout(uuid), public.mock_pay(uuid, text),
  public.team_payments(text), public.release_funds(bigint) to authenticated;

commit;
