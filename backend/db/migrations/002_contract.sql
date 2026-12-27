-- Negotiation of the terms and the single contract template, up to both signatures.
-- Run once, as one transaction, on the branch the site uses, after 001_deal_chat.sql; then refresh the Data API
-- schema cache (Neon's update_data_api). Only adds columns, constraints and functions.
--
-- Flow (spec): after the business owner approves the match the deal is 'negotiating'. Either side proposes amount,
-- % of the contractual profit and term (1-10 years); the investor's opening offer counts as the first proposal.
-- When the OTHER side accepts the exact terms it saw, the deal moves to 'contract' and the template opens with the
-- business's purpose. Either side fills the required fields until someone signs; then the contract is locked.
-- Signing needs every required field, and the investor must tick the risk warning. Both signatures -> 'signed'
-- (deposit is the next step, see check_deal_close). Either side may end without agreement before that.
-- Every step leaves a system message in the deal chat, so both sides see what happened.

begin;

-- The open proposal (null = the deal's own terms, i.e. the investor's opening offer).
alter table public.deals
  add column prop_by     text check (prop_by in ('biz','inv')),
  add column prop_amount numeric(12,2) check (prop_amount > 0),
  add column prop_pct    numeric(5,2)  check (prop_pct > 0 and prop_pct <= 100),
  add column prop_term   smallint      check (prop_term between 1 and 10),
  add constraint deals_prop_complete check ((prop_by is null) = (prop_amount is null)
    and (prop_by is null) = (prop_pct is null) and (prop_by is null) = (prop_term is null));

-- version: bumped on every change, so a side signs exactly the text it saw.
alter table public.contracts
  add column version          integer not null default 1,
  add column updated_at       timestamptz not null default now(),
  add column biz_signed_at    timestamptz,
  add column inv_signed_at    timestamptz,
  add constraint contracts_freq_check    check (report_frequency in ('שנתי','חצי שנתי','רבעוני')),
  add constraint contracts_closure_check check (closure_terms in ('none','agreed')),
  add constraint contracts_lengths       check (length(purpose) <= 1000 and length(coalesce(closure_text,'')) <= 2000),
  -- A signed contract always has its required fields: "agreed" closure terms need their text.
  add constraint contracts_signed_complete check (not (signed_by_business or signed_by_investor)
    or closure_terms = 'none' or btrim(coalesce(closure_text,'')) <> '');

-- Internal helpers: not granted.
create function public.side_name(p_side text) returns text language sql immutable as $$
  select case p_side when 'biz' then 'בעל העסק' when 'inv' then 'המשקיע' else '' end $$;
create function public.terms_text(p_amount numeric, p_pct numeric, p_term integer) returns text language sql immutable as $$
  select to_char(p_amount, 'FM999,999,990') || ' ₪, ' || rtrim(to_char(p_pct, 'FM990.99'), '.') || '% מהרווח החוזי, '
         || case when p_term = 1 then 'שנה אחת' else p_term || ' שנים' end $$;
create function public.deal_note(p_deal_id bigint, p_body text) returns void language sql security definer set search_path = public as $$
  insert into deal_messages (deal_id, sender, body) values (p_deal_id, 'system', p_body) $$;

-- Either side: the deal's stage, terms, open proposal and contract, and what the caller may do now.
create function public.deal_contract(p_deal_id bigint) returns json language plpgsql stable security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); d deals%rowtype; c contracts%rowtype; b businesses%rowtype; i investors%rowtype;
        pby text; missing text[] := '{}';
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  select * into d from deals where id = p_deal_id;
  select * into b from businesses where id = d.business_id;
  select * into i from investors where id = d.investor_id;
  select * into c from contracts where deal_id = p_deal_id;
  pby := coalesce(d.prop_by, 'inv');
  if c.deal_id is not null then
    if btrim(c.purpose) = '' then missing := array_append(missing, 'purpose'); end if;
    if c.closure_terms = 'agreed' and btrim(coalesce(c.closure_text,'')) = '' then missing := array_append(missing, 'closure_text'); end if;
    if d.term_years not between 1 and 10 then missing := array_append(missing, 'term'); end if;
  end if;
  return json_build_object(
    'id', d.id, 'side', side, 'status', d.status, 'business_name', b.name, 'investor_name', i.name,
    'amount', d.amount, 'pct', d.pct, 'term_years', d.term_years, 'signed_at', d.signed_at,
    'fee', round(d.amount * 0.008, 2),
    'proposal', case when d.status = 'negotiating' then json_build_object('by', pby,
        'amount', coalesce(d.prop_amount, d.amount), 'pct', coalesce(d.prop_pct, d.pct), 'term_years', coalesce(d.prop_term, d.term_years)) end,
    'can_accept', d.status = 'negotiating' and pby <> side,
    'contract', case when c.deal_id is not null then json_build_object('version', c.version, 'purpose', c.purpose,
        'report_frequency', c.report_frequency, 'closure_terms', c.closure_terms, 'closure_text', c.closure_text,
        'signed_by_business', c.signed_by_business, 'signed_by_investor', c.signed_by_investor,
        'biz_signed_at', c.biz_signed_at, 'inv_signed_at', c.inv_signed_at, 'updated_at', c.updated_at,
        'locked', c.signed_by_business or c.signed_by_investor, 'missing', to_json(missing)) end,
    'can_end', d.status in ('negotiating','contract'));
end $$;

-- Either side, while negotiating: a new proposal (counter-offer). Replaces the open one.
create function public.propose_terms(p_deal_id bigint, p_amount numeric, p_pct numeric, p_term integer) returns json
language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); s text;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  if p_amount is null or p_amount <= 0 or p_amount > 10000000 or p_amount <> round(p_amount, 2)
     or p_pct is null or p_pct <= 0 or p_pct > 100 or p_pct <> round(p_pct, 2)
     or p_term is null or p_term not between 1 and 10 then raise exception 'BAD_TERMS'; end if;
  select status into s from deals where id = p_deal_id for update;
  if s <> 'negotiating' then raise exception 'WRONG_STAGE'; end if;
  update deals set prop_by = side, prop_amount = p_amount, prop_pct = p_pct, prop_term = p_term where id = p_deal_id;
  perform deal_note(p_deal_id, 'הצעה של ' || side_name(side) || ': ' || terms_text(p_amount, p_pct, p_term));
  return deal_contract(p_deal_id);
end $$;

-- The side that did NOT make the open proposal accepts it. The page sends the terms it showed; if the proposal
-- changed meanwhile, nothing is accepted. The deal moves to 'contract' and the template opens.
create function public.accept_terms(p_deal_id bigint, p_amount numeric, p_pct numeric, p_term integer) returns json
language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); d deals%rowtype; a numeric; p numeric; t integer;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  select * into d from deals where id = p_deal_id for update;
  if d.status <> 'negotiating' then raise exception 'WRONG_STAGE'; end if;
  if coalesce(d.prop_by, 'inv') = side then raise exception 'OWN_PROPOSAL'; end if;
  a := coalesce(d.prop_amount, d.amount); p := coalesce(d.prop_pct, d.pct); t := coalesce(d.prop_term, d.term_years);
  if p_amount is distinct from a or p_pct is distinct from p or p_term is distinct from t then raise exception 'TERMS_CHANGED'; end if;
  update deals set amount = a, pct = p, term_years = t, status = 'contract',
                   prop_by = null, prop_amount = null, prop_pct = null, prop_term = null where id = p_deal_id;
  insert into contracts (deal_id, purpose)
    select p_deal_id, coalesce(nullif(btrim(b.purpose), ''), 'לפי פרופיל העסק') from businesses b where b.id = d.business_id;
  perform deal_note(p_deal_id, side_name(side) || ' אישר את התנאים: ' || terms_text(a, p, t) || '. נפתח החוזה האחיד לחתימה.');
  return deal_contract(p_deal_id);
end $$;

-- Either side, before anyone signs: the template's editable fields. p_version is the version the page showed.
create function public.save_contract(p_deal_id bigint, p_version integer, p_purpose text, p_report_frequency text,
  p_closure_terms text, p_closure_text text) returns json language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); s text; c contracts%rowtype;
        pur text := btrim(coalesce(p_purpose, '')); txt text := nullif(btrim(coalesce(p_closure_text, '')), '');
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  select status into s from deals where id = p_deal_id for update;
  if s <> 'contract' then raise exception 'WRONG_STAGE'; end if;
  select * into c from contracts where deal_id = p_deal_id;
  if c.signed_by_business or c.signed_by_investor then raise exception 'CONTRACT_LOCKED'; end if;
  if p_version is distinct from c.version then raise exception 'CONTRACT_CHANGED'; end if;
  if pur = '' then raise exception 'PURPOSE_REQUIRED'; end if;
  if length(pur) > 1000 or length(coalesce(txt, '')) > 2000
     or p_report_frequency not in ('שנתי','חצי שנתי','רבעוני') or p_closure_terms not in ('none','agreed') then
    raise exception 'BAD_FIELD';
  end if;
  if (pur, p_report_frequency, p_closure_terms, coalesce(txt, '')) is not distinct from
     (c.purpose, c.report_frequency, c.closure_terms, coalesce(c.closure_text, '')) then
    return deal_contract(p_deal_id); -- nothing changed
  end if;
  update contracts set purpose = pur, report_frequency = p_report_frequency, closure_terms = p_closure_terms,
         closure_text = case when p_closure_terms = 'agreed' then txt end, version = version + 1, updated_at = now()
   where deal_id = p_deal_id;
  perform deal_note(p_deal_id, side_name(side) || ' עדכן את פרטי החוזה. כדאי לעבור עליהם לפני החתימה.');
  return deal_contract(p_deal_id);
end $$;

-- Either side signs the version it saw. The investor must acknowledge the risk warning.
-- When both have signed the deal is 'signed' and waits for the deposit.
create function public.sign_contract(p_deal_id bigint, p_version integer, p_risk_ack boolean) returns json
language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); d deals%rowtype; c contracts%rowtype;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  select * into d from deals where id = p_deal_id for update;
  if d.status <> 'contract' then raise exception 'WRONG_STAGE'; end if;
  select * into c from contracts where deal_id = p_deal_id;
  if p_version is distinct from c.version then raise exception 'CONTRACT_CHANGED'; end if;
  if (side = 'biz' and c.signed_by_business) or (side = 'inv' and c.signed_by_investor) then raise exception 'ALREADY_SIGNED'; end if;
  if btrim(c.purpose) = '' or d.term_years not between 1 and 10
     or (c.closure_terms = 'agreed' and btrim(coalesce(c.closure_text, '')) = '') then raise exception 'MISSING_FIELDS'; end if;
  if side = 'inv' and p_risk_ack is not true then raise exception 'RISK_REQUIRED'; end if;
  if side = 'biz' then
    update contracts set signed_by_business = true, biz_signed_at = now() where deal_id = p_deal_id returning * into c;
  else
    update contracts set signed_by_investor = true, risk_acknowledged = true, inv_signed_at = now() where deal_id = p_deal_id returning * into c;
  end if;
  if c.signed_by_business and c.signed_by_investor then
    update deals set status = 'signed', signed_at = now() where id = p_deal_id;
    perform deal_note(p_deal_id, 'שני הצדדים חתמו על החוזה. השלב הבא: הפקדת הכסף דרך ספק התשלומים.');
  else
    perform deal_note(p_deal_id, side_name(side) || ' חתם על החוזה. מחכים לחתימה של ' || side_name(case side when 'biz' then 'inv' else 'biz' end) || '.');
  end if;
  return deal_contract(p_deal_id);
end $$;

-- Either side, before both have signed: no agreement. The deal ends; the chat stays readable.
create function public.end_negotiation(p_deal_id bigint) returns json language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); s text;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  select status into s from deals where id = p_deal_id for update;
  if s not in ('negotiating','contract') then raise exception 'WRONG_STAGE'; end if;
  update deals set status = 'ended', prop_by = null, prop_amount = null, prop_pct = null, prop_term = null where id = p_deal_id;
  perform deal_note(p_deal_id, side_name(side) || ' סיים את המשא ומתן בלי הסכמה. העסקה לא תתקיים.');
  return deal_contract(p_deal_id);
end $$;

-- The deal lists now also carry the term.
create or replace function public.my_interests() returns json language plpgsql stable security definer set search_path = public as $$
begin
  return coalesce((select json_agg(x order by x.created_at desc) from (
    select d.id, d.status, d.amount, d.pct, d.term_years, d.created_at, b.name, b.sector, b.neighborhood,
           (select count(*) from deal_messages m where m.deal_id = d.id and m.sender <> 'inv' and m.id > d.inv_read_id) as unread
    from deals d join investors i on i.id = d.investor_id join businesses b on b.id = d.business_id
    where i.user_id = auth.uid()) x), '[]'::json);
end $$;
create or replace function public.business_interests() returns json language plpgsql stable security definer set search_path = public as $$
begin
  return coalesce((select json_agg(x order by x.created_at desc) from (
    select d.id, d.status, d.amount, d.pct, d.term_years, d.created_at, i.name, i.neighborhood, i.strengths,
           (select count(*) from deal_messages m where m.deal_id = d.id and m.sender = 'inv' and m.id > d.biz_read_id) as unread
    from deals d join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
    where b.owner_user_id = auth.uid()) x), '[]'::json);
end $$;

revoke execute on function public.side_name(text), public.terms_text(numeric, numeric, integer), public.deal_note(bigint, text),
  public.deal_contract(bigint), public.propose_terms(bigint, numeric, numeric, integer), public.accept_terms(bigint, numeric, numeric, integer),
  public.save_contract(bigint, integer, text, text, text, text), public.sign_contract(bigint, integer, boolean),
  public.end_negotiation(bigint) from public;
grant execute on function public.deal_contract(bigint), public.propose_terms(bigint, numeric, numeric, integer),
  public.accept_terms(bigint, numeric, numeric, integer), public.save_contract(bigint, integer, text, text, text, text),
  public.sign_contract(bigint, integer, boolean), public.end_negotiation(bigint) to authenticated;

commit;
