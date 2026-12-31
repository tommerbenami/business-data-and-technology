-- Schema for the small business <-> investor matching platform.
-- Neon project MiniVest (small-sky-66058389), database neondb.
-- This file mirrors the live database on branch feature/signup-auth (br-orange-violet-bgrh7l59).
-- The tables came from the production branch; the parts marked "signup-auth" were added on this branch
-- and are not on production yet.
-- The deal chat parts are live only where migrations/001_deal_chat.sql has been run, and the negotiation and
-- contract parts only where migrations/002_contract.sql has been run. The annual reports and
-- yearly payments need migrations/004_annual_reports.sql and 005_annual_payments.sql.
-- Users come from Neon Auth (neon_auth."user"). Requests from the browser go through the Neon Data API
-- (https://ep-lingering-hat-bgx0t85b.apirest.c-9.eu-central-1.aws.neon.tech/neondb/rest/v1) with a Neon Auth JWT;
-- auth.uid() is the signed-in user's id.

-- ---------------------------------------------------------------- profiles

create table public.businesses (
  id               text primary key default gen_random_uuid()::text,  -- seed rows use b1..b12
  name             text not null,
  neighborhood     text not null,
  sector           text not null,
  annual_turnover  numeric(12,2) check (annual_turnover >= 0),
  requested_amount numeric(12,2) not null check (requested_amount > 0),
  offered_pct      numeric(5,2)  not null check (offered_pct > 0 and offered_pct <= 100),
  purpose          text not null,
  description      text,
  strengths        text,
  profile_score    smallint check (profile_score between 1 and 10),
  verified         boolean not null default false,  -- set only by the team (manual verification)
  published        boolean not null default false,
  created_at       timestamptz not null default now(),
  -- signup-auth: owner account (null for seed rows), last edit
  owner_user_id    uuid unique default auth.uid() references neon_auth."user"(id) on delete cascade,
  updated_at       timestamptz not null default now(),
  -- signup-auth: the team's manual review. draft -> pending (owner sends) -> approved | rejected (team).
  -- Seed rows are 'approved'. Changed only through submit_for_review() and review_business().
  review_status    text not null default 'draft' check (review_status in ('draft','pending','approved','rejected')),
  submitted_at     timestamptz,
  reviewed_at      timestamptz,
  reviewed_by      uuid references neon_auth."user"(id) on delete set null,
  review_note      text,  -- the team's note to the owner when sending back for corrections
  constraint businesses_sector_check check (sector in ('מכולת','מאפייה','בית קפה','מספרה','מסעדה','חנות','סטודיו','שירותים')),
  constraint businesses_published_needs_verified check (not published or verified)
);

create table public.investors (
  id            text primary key default gen_random_uuid()::text,  -- seed rows use i1..i5
  name          text not null,
  neighborhood  text,
  strengths     text,
  min_amount    numeric(12,2) not null default 20000 check (min_amount > 0),
  max_amount    numeric(12,2) not null default 25000,
  min_pct       numeric(5,2)  not null default 8  check (min_pct > 0),
  max_pct       numeric(5,2)  not null default 15 check (max_pct <= 100),
  sectors       text[] not null default '{}',  -- empty = all sectors
  created_at    timestamptz not null default now(),
  -- signup-auth: investor account (null for seed rows), last edit
  user_id       uuid unique default auth.uid() references neon_auth."user"(id) on delete cascade,
  updated_at    timestamptz not null default now(),
  profile_score smallint check (profile_score between 1 and 10),
  -- signup-auth: the team's KYC review, as for businesses. Seed rows are 'approved'. Only an approved
  -- investor can express interest; from 'pending' on, the investor can already browse the feed.
  review_status text not null default 'draft' check (review_status in ('draft','pending','approved','rejected')),
  submitted_at  timestamptz,
  reviewed_at   timestamptz,
  reviewed_by   uuid references neon_auth."user"(id) on delete set null,
  review_note   text,
  check (min_amount <= max_amount),
  check (min_pct <= max_pct)
);

-- ---------------------------------------------------------------- signup-auth: KYC and business documents
-- Kept out of businesses so ID details never reach investors. Read by the owner and the team only.

-- Israeli ID number: 9 digits with a check digit.
create function public.il_id_valid(id text) returns boolean language sql immutable as $$
  select id ~ '^[0-9]{9}$'
     and (select sum((d * w) / 10 + (d * w) % 10)
          from (select substr(id, i, 1)::int as d, case when i % 2 = 1 then 1 else 2 end as w
                from generate_series(1, 9) as i) s) % 10 = 0 $$;

create table public.owner_kyc (
  user_id     uuid primary key default auth.uid() references neon_auth."user"(id) on delete cascade,
  full_name   text not null check (btrim(full_name) <> ''),
  id_number   text not null check (public.il_id_valid(id_number)),
  updated_at  timestamptz not null default now()
);

-- The three documents the team checks. Files are stored in the database (up to 4 MB each).
create table public.business_documents (
  id           bigint generated always as identity primary key,
  business_id  text not null references public.businesses(id) on delete cascade,
  kind         text not null check (kind in ('id_card','registration','invoice')),
  file_name    text not null,
  mime_type    text not null check (mime_type in ('application/pdf','image/jpeg','image/png')),
  size_bytes   integer not null check (size_bytes > 0 and size_bytes <= 4194304),
  content      bytea not null,
  uploaded_at  timestamptz not null default now(),
  unique (business_id, kind)
);

-- The investor's ID card. Ids come from the same sequence as business_documents, so get_document() can take either.
create table public.investor_documents (
  id           bigint primary key default nextval('public.business_documents_id_seq'),
  investor_id  text not null references public.investors(id) on delete cascade,
  kind         text not null check (kind in ('id_card')),
  file_name    text not null,
  mime_type    text not null check (mime_type in ('application/pdf','image/jpeg','image/png')),
  size_bytes   integer not null check (size_bytes > 0 and size_bytes <= 4194304),
  content      bytea not null,
  uploaded_at  timestamptz not null default now(),
  unique (investor_id, kind)
);

-- ---------------------------------------------------------------- matching and deals

create table public.swipes (
  investor_id  text not null references public.investors(id) on delete cascade,
  business_id  text not null references public.businesses(id) on delete cascade,
  direction    text not null check (direction in ('like','pass')),
  created_at   timestamptz not null default now(),
  primary key (investor_id, business_id)
);

-- One deal per business/investor pair.
-- Status flow: interested -> negotiating -> contract -> signed -> closed (or rejected / ended).
create table public.deals (
  id          bigint generated always as identity primary key,
  business_id text not null references public.businesses(id),
  investor_id text not null references public.investors(id),
  status      text not null default 'interested'
              check (status in ('interested','negotiating','contract','signed','closed','rejected','ended')),
  amount      numeric(12,2) not null check (amount > 0),
  pct         numeric(5,2)  not null check (pct > 0 and pct <= 100),
  term_years  smallint      not null default 5 check (term_years between 1 and 10),
  created_at  timestamptz not null default now(),
  signed_at   timestamptz,
  closed_at   timestamptz,
  -- deal chat: the last message each side has read
  biz_read_id bigint not null default 0,
  inv_read_id bigint not null default 0,
  -- negotiation: the open proposal (null = the deal's own terms, the investor's opening offer)
  prop_by     text check (prop_by in ('biz','inv')),
  prop_amount numeric(12,2) check (prop_amount > 0),
  prop_pct    numeric(5,2)  check (prop_pct > 0 and prop_pct <= 100),
  prop_term   smallint      check (prop_term between 1 and 10),
  constraint deals_prop_complete check ((prop_by is null) = (prop_amount is null)
    and (prop_by is null) = (prop_pct is null) and (prop_by is null) = (prop_term is null)),
  unique (business_id, investor_id)
);

create table public.deal_messages (
  id          bigint generated always as identity primary key,
  deal_id     bigint not null references public.deals(id) on delete cascade,
  sender      text not null check (sender in ('biz','inv','system')),
  body        text not null,
  created_at  timestamptz not null default now()
);
create index deal_messages_deal_idx on public.deal_messages (deal_id, id);

-- The single contract template's required fields.
create table public.contracts (
  deal_id             bigint primary key references public.deals(id) on delete cascade,
  purpose             text not null check (btrim(purpose) <> ''),
  report_frequency    text not null default 'שנתי',
  closure_terms       text not null default 'none',
  closure_text        text,
  signed_by_business  boolean not null default false,
  signed_by_investor  boolean not null default false,
  risk_acknowledged   boolean not null default false,
  -- bumped on every change, so a side signs exactly the text it saw (migrations/002_contract.sql)
  version             integer not null default 1,
  updated_at          timestamptz not null default now(),
  biz_signed_at       timestamptz,
  inv_signed_at       timestamptz,
  -- The investor cannot sign without ticking the risk warning.
  check (not signed_by_investor or risk_acknowledged),
  constraint contracts_freq_check    check (report_frequency in ('שנתי','חצי שנתי','רבעוני')),
  constraint contracts_closure_check check (closure_terms in ('none','agreed')),
  constraint contracts_lengths       check (length(purpose) <= 1000 and length(coalesce(closure_text,'')) <= 2000),
  constraint contracts_signed_complete check (not (signed_by_business or signed_by_investor)
    or closure_terms = 'none' or btrim(coalesce(closure_text,'')) <> '')
);

-- Money held by the payment provider / licensed trustee. The 0.8% fee is paid by the business.
create table public.payments (
  deal_id       bigint primary key references public.deals(id) on delete cascade,
  amount        numeric(12,2) not null check (amount > 0),
  platform_fee  numeric(12,2) generated always as (round(amount * 0.008, 2)) stored,
  provider      text not null default 'ספק תשלומים / נאמן מורשה',
  deposited_at  timestamptz not null default now()
);

-- Annual reports. Contractual profit = pre-tax profit + adjustments (a)-(d).
create table public.annual_reports (
  deal_id             bigint not null references public.deals(id) on delete cascade,
  year                smallint not null check (year between 1 and 10),
  pre_tax_profit      numeric(12,2) not null,
  adj_a               numeric(12,2) not null default 0,
  adj_b               numeric(12,2) not null default 0,
  adj_c               numeric(12,2) not null default 0,
  adj_d               numeric(12,2) not null default 0,
  contractual_profit  numeric(12,2) generated always as (pre_tax_profit + adj_a + adj_b + adj_c + adj_d) stored,
  explanation         text,
  file_url            text,
  audit_requested     boolean not null default false,
  submitted_at        timestamptz not null default now(),
  primary key (deal_id, year)
);

-- ---------------------------------------------------------------- views

-- Verified businesses inside each investor's amount, % and sector ranges.
create view public.matches as
select i.id as investor_id, b.id as business_id, b.name as business_name, b.sector,
       b.requested_amount, b.offered_pct, b.profile_score
from public.investors i
join public.businesses b
  on b.requested_amount between i.min_amount and i.max_amount
 and b.offered_pct between i.min_pct and i.max_pct
 and (cardinality(i.sectors) = 0 or b.sector = any (i.sectors))
where b.verified;

-- The investor's share of each annual report (no share on a loss).
create view public.report_payouts as
select r.deal_id, r.year, r.contractual_profit, d.pct,
       round(greatest(r.contractual_profit, 0) * d.pct / 100, 2) as investor_share,
       r.audit_requested
from public.annual_reports r
join public.deals d on d.id = r.deal_id;

-- ---------------------------------------------------------------- signup-auth: triggers

create function public.touch_updated_at() returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;
create trigger businesses_touch before update on public.businesses for each row execute function public.touch_updated_at();
create trigger investors_touch  before update on public.investors  for each row execute function public.touch_updated_at();
create trigger owner_kyc_touch  before update on public.owner_kyc  for each row execute function public.touch_updated_at();

-- Profile completeness score (migrations/006_profile_score.sql).
-- 1 to 10: 1 + up to 7 by the share of filled fields + 2 once the team has verified. The prototype's formula.
create function public.completeness(p_filled int, p_total int, p_verified boolean) returns smallint language sql immutable as $$
  select least(10, 1 + round(p_filled * 7.0 / p_total) + case when p_verified then 2 else 0 end)::smallint $$;

-- The score is worked out on every save and review, so nobody types it in. Rows without an account (the demo
-- businesses and investors) keep the score they were given.
create function public.business_profile_score() returns trigger language plpgsql set search_path = public as $$
begin
  new.profile_score := completeness(
    num_nonnulls(new.requested_amount, new.offered_pct, new.annual_turnover)
      + (select count(*)::int from unnest(array[new.name, new.sector, new.purpose, new.description, new.strengths]) t where t ~ '\S'),
    8, new.verified);
  return new;
end $$;
-- An empty list of sectors means "all of them", so it does not count as missing.
create function public.investor_profile_score() returns trigger language plpgsql set search_path = public as $$
begin
  new.profile_score := completeness(
    num_nonnulls(new.max_amount, new.max_pct)
      + (select count(*)::int from unnest(array[new.name, new.neighborhood, new.strengths]) t where t ~ '\S'),
    5, new.review_status = 'approved');
  return new;
end $$;
create trigger businesses_score before insert or update on public.businesses
  for each row when (new.owner_user_id is not null) execute function public.business_profile_score();
create trigger investors_score before insert or update on public.investors
  for each row when (new.user_id is not null) execute function public.investor_profile_score();

-- An account is a business owner or an investor, not both.
create function public.business_owner_not_investor() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.owner_user_id is not null and exists (select 1 from public.investors where user_id = new.owner_user_id) then
    raise exception 'user already has an investor profile' using errcode = '23505';
  end if;
  return new;
end $$;
create function public.investor_not_business_owner() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.user_id is not null and exists (select 1 from public.businesses where owner_user_id = new.user_id) then
    raise exception 'user already has a business profile' using errcode = '23505';
  end if;
  return new;
end $$;
create trigger businesses_one_role before insert or update of owner_user_id on public.businesses
  for each row execute function public.business_owner_not_investor();
create trigger investors_one_role before insert or update of user_id on public.investors
  for each row execute function public.investor_not_business_owner();

-- ---------------------------------------------------------------- signup-auth: the team
-- A team member is a Neon Auth user with role 'admin' (set with Neon's update_auth_user_role, never from the browser).
create function public.is_team() returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from neon_auth."user" where id = auth.uid() and role = 'admin') $$;

-- ---------------------------------------------------------------- signup-auth: Data API access
-- The Data API runs requests as the "authenticated" role. Row-level security keeps each user to their
-- own rows (the team sees all), and column grants keep verified / published / review_* / owner away from owners.

alter table public.businesses         enable row level security;
alter table public.investors          enable row level security;
alter table public.owner_kyc          enable row level security;
alter table public.business_documents enable row level security;
alter table public.investor_documents enable row level security;

create policy businesses_select on public.businesses for select to authenticated using (owner_user_id = auth.uid() or public.is_team());
create policy businesses_own_insert on public.businesses for insert to authenticated with check (owner_user_id = auth.uid());
-- The owner edits the profile only before sending it for review, or after the team sends it back.
create policy businesses_own_update on public.businesses for update to authenticated
  using (owner_user_id = auth.uid() and review_status in ('draft','rejected'))
  with check (owner_user_id = auth.uid() and review_status in ('draft','rejected'));
create policy owner_kyc_select on public.owner_kyc for select to authenticated using (user_id = auth.uid() or public.is_team());
create policy business_documents_select on public.business_documents for select to authenticated
  using (public.is_team() or exists (select 1 from public.businesses b where b.id = business_id and b.owner_user_id = auth.uid()));
create policy investor_documents_select on public.investor_documents for select to authenticated
  using (public.is_team() or exists (select 1 from public.investors i where i.id = investor_id and i.user_id = auth.uid()));
-- Investors don't read businesses directly: their feed comes from investor_feed(), with only the public columns.
create policy investors_select      on public.investors  for select to authenticated using (user_id = auth.uid() or public.is_team());
create policy investors_own_insert  on public.investors  for insert to authenticated with check (user_id = auth.uid());
create policy investors_own_update  on public.investors  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

grant select on public.businesses, public.investors to authenticated;
grant insert (name, neighborhood, sector, annual_turnover, requested_amount, offered_pct, purpose, description, strengths),
      update (name, neighborhood, sector, annual_turnover, requested_amount, offered_pct, purpose, description, strengths)
   on public.businesses to authenticated;
grant insert (name, neighborhood, strengths, min_amount, max_amount, min_pct, max_pct, sectors),
      update (name, neighborhood, strengths, min_amount, max_amount, min_pct, max_pct, sectors)
   on public.investors to authenticated;
-- KYC and documents are written only through the functions below; the file content is read only through get_document().
grant select on public.owner_kyc to authenticated;
grant select (id, business_id, kind, file_name, mime_type, size_bytes, uploaded_at) on public.business_documents to authenticated;
grant select (id, investor_id, kind, file_name, mime_type, size_bytes, uploaded_at) on public.investor_documents to authenticated;
-- The other tables (swipes, deals, ...) have no grants, so the Data API reaches them only through the functions below.

-- ---------------------------------------------------------------- signup-auth: functions the page calls (POST /rpc/<name>)
-- security definer, so each one checks the caller itself. Errors are raised as short codes
-- (LOCKED, BAD_ID, BAD_TYPE, TOO_BIG, MISSING:..., NOT_TEAM, ...) that the page turns into Hebrew messages.

-- Business owner or investor: save name and ID number. Locked while their review is pending or approved.
create function public.save_kyc(p_full_name text, p_id_number text) returns json language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if exists (select 1 from businesses where owner_user_id = uid and review_status in ('pending','approved'))
     or exists (select 1 from investors where user_id = uid and review_status in ('pending','approved')) then raise exception 'LOCKED'; end if;
  if coalesce(btrim(p_full_name), '') = '' then raise exception 'NAME_REQUIRED'; end if;
  if not il_id_valid(p_id_number) then raise exception 'BAD_ID'; end if;
  insert into owner_kyc (user_id, full_name, id_number) values (uid, btrim(p_full_name), p_id_number)
  on conflict (user_id) do update set full_name = excluded.full_name, id_number = excluded.id_number;
  return json_build_object('full_name', btrim(p_full_name), 'id_number', p_id_number);
end $$;

-- Business owner or investor: upload (or replace) one document, sent as base64.
-- Checks the type by the file's first bytes, not only its name. Investors upload only the ID card.
create function public.upload_document(p_kind text, p_file_name text, p_mime_type text, p_data text) returns json language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); bid text; iid text; st text; bytes bytea;
        fname text := left(coalesce(nullif(btrim(p_file_name), ''), 'file'), 200); doc_id bigint;
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  select b.id, b.review_status into bid, st from businesses b where b.owner_user_id = uid;
  if bid is null then select i.id, i.review_status into iid, st from investors i where i.user_id = uid; end if;
  if bid is null and iid is null then raise exception 'NO_PROFILE'; end if;
  if st not in ('draft','rejected') then raise exception 'LOCKED'; end if;
  if (bid is not null and p_kind not in ('id_card','registration','invoice')) or (iid is not null and p_kind <> 'id_card') then raise exception 'BAD_KIND'; end if;
  begin bytes := decode(p_data, 'base64'); exception when others then raise exception 'BAD_FILE'; end;
  if bytes is null or octet_length(bytes) = 0 then raise exception 'BAD_FILE'; end if;
  if octet_length(bytes) > 4194304 then raise exception 'TOO_BIG'; end if;
  if not ((p_mime_type = 'application/pdf' and substring(bytes from 1 for 4) = '\x25504446'::bytea)
       or (p_mime_type = 'image/png'       and substring(bytes from 1 for 4) = '\x89504e47'::bytea)
       or (p_mime_type = 'image/jpeg'      and substring(bytes from 1 for 3) = '\xffd8ff'::bytea)) then
    raise exception 'BAD_TYPE';
  end if;
  if bid is not null then
    insert into business_documents (business_id, kind, file_name, mime_type, size_bytes, content)
    values (bid, p_kind, fname, p_mime_type, octet_length(bytes), bytes)
    on conflict (business_id, kind) do update set file_name = excluded.file_name, mime_type = excluded.mime_type,
      size_bytes = excluded.size_bytes, content = excluded.content, uploaded_at = now()
    returning id into doc_id;
  else
    insert into investor_documents (investor_id, kind, file_name, mime_type, size_bytes, content)
    values (iid, p_kind, fname, p_mime_type, octet_length(bytes), bytes)
    on conflict (investor_id, kind) do update set file_name = excluded.file_name, mime_type = excluded.mime_type,
      size_bytes = excluded.size_bytes, content = excluded.content, uploaded_at = now()
    returning id into doc_id;
  end if;
  return json_build_object('id', doc_id, 'kind', p_kind, 'file_name', fname, 'mime_type', p_mime_type,
                           'size_bytes', octet_length(bytes), 'uploaded_at', now());
end $$;

-- Business owner or investor: send for review once KYC and the documents are in
-- (a business: ID card, registration, invoice; an investor: ID card).
create function public.submit_for_review() returns json language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); b businesses%rowtype; i investors%rowtype; k text; missing text[] := '{}';
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if not exists (select 1 from owner_kyc where user_id = uid) then missing := missing || 'kyc'::text; end if;
  select * into b from businesses where owner_user_id = uid;
  if found then
    if b.review_status not in ('draft','rejected') then raise exception 'LOCKED'; end if;
    foreach k in array array['id_card','registration','invoice'] loop
      if not exists (select 1 from business_documents where business_id = b.id and kind = k) then missing := missing || k; end if;
    end loop;
    if cardinality(missing) > 0 then raise exception 'MISSING:%', array_to_string(missing, ','); end if;
    update businesses set review_status = 'pending', submitted_at = now(), review_note = null where id = b.id;
    return json_build_object('review_status', 'pending', 'submitted_at', now());
  end if;
  select * into i from investors where user_id = uid;
  if not found then raise exception 'NO_PROFILE'; end if;
  if i.review_status not in ('draft','rejected') then raise exception 'LOCKED'; end if;
  if not exists (select 1 from investor_documents where investor_id = i.id and kind = 'id_card') then missing := missing || 'id_card'::text; end if;
  if cardinality(missing) > 0 then raise exception 'MISSING:%', array_to_string(missing, ','); end if;
  update investors set review_status = 'pending', submitted_at = now(), review_note = null where id = i.id;
  return json_build_object('review_status', 'pending', 'submitted_at', now());
end $$;

-- The document's owner or the team: one document's content (business or investor), as base64.
create function public.get_document(p_id bigint) returns json language plpgsql security definer set search_path = public as $$
declare r record;
begin
  select d.file_name, d.mime_type, d.content, b.owner_user_id as uid into r
  from business_documents d join businesses b on b.id = d.business_id where d.id = p_id;
  if not found then
    select d.file_name, d.mime_type, d.content, i.user_id as uid into r
    from investor_documents d join investors i on i.id = d.investor_id where d.id = p_id;
    if not found then raise exception 'NOT_FOUND'; end if;
  end if;
  if not (r.uid = auth.uid() or is_team()) then raise exception 'NOT_FOUND'; end if;
  return json_build_object('file_name', r.file_name, 'mime_type', r.mime_type, 'data', translate(encode(r.content, 'base64'), E'\n', ''));
end $$;

-- Team: approve (verified and shown to investors) or send back with a note.
create function public.review_business(p_business_id text, p_approve boolean, p_note text) returns json language plpgsql security definer set search_path = public as $$
declare note text := nullif(btrim(p_note), '');
begin
  if not is_team() then raise exception 'NOT_TEAM' using errcode = '42501'; end if;
  if not p_approve and note is null then raise exception 'NOTE_REQUIRED'; end if;
  update businesses set review_status = case when p_approve then 'approved' else 'rejected' end,
    verified = p_approve, published = p_approve, reviewed_at = now(), reviewed_by = auth.uid(), review_note = note
  where id = p_business_id and review_status = 'pending';
  if not found then raise exception 'NOT_PENDING'; end if;
  return json_build_object('review_status', case when p_approve then 'approved' else 'rejected' end);
end $$;

-- Team: businesses with owner accounts in one review status, with owner, KYC and document details.
create function public.team_businesses(p_status text) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_team() then raise exception 'NOT_TEAM' using errcode = '42501'; end if;
  return coalesce((select json_agg(x order by x.submitted_at) from (
    select b.id, b.name, b.sector, b.neighborhood, b.requested_amount, b.offered_pct, b.purpose, b.annual_turnover,
           b.description, b.strengths, b.review_status, b.submitted_at, b.reviewed_at, b.review_note,
           u.email as owner_email, u.name as owner_name, k.full_name as kyc_name, k.id_number as kyc_id,
           (select json_agg(json_build_object('id', d.id, 'kind', d.kind, 'file_name', d.file_name,
                   'mime_type', d.mime_type, 'size_bytes', d.size_bytes) order by d.kind)
            from business_documents d where d.business_id = b.id) as docs
    from businesses b
    left join neon_auth."user" u on u.id = b.owner_user_id
    left join owner_kyc k on k.user_id = b.owner_user_id
    where b.review_status = p_status and b.owner_user_id is not null) x), '[]'::json);
end $$;

-- Team: approve an investor (they can then express interest) or send back with a note.
create function public.review_investor(p_investor_id text, p_approve boolean, p_note text) returns json language plpgsql security definer set search_path = public as $$
declare note text := nullif(btrim(p_note), '');
begin
  if not is_team() then raise exception 'NOT_TEAM' using errcode = '42501'; end if;
  if not p_approve and note is null then raise exception 'NOTE_REQUIRED'; end if;
  update investors set review_status = case when p_approve then 'approved' else 'rejected' end,
    reviewed_at = now(), reviewed_by = auth.uid(), review_note = note
  where id = p_investor_id and review_status = 'pending';
  if not found then raise exception 'NOT_PENDING'; end if;
  return json_build_object('review_status', case when p_approve then 'approved' else 'rejected' end);
end $$;

-- Team: investors with accounts in one review status, with account, KYC and document details.
create function public.team_investors(p_status text) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_team() then raise exception 'NOT_TEAM' using errcode = '42501'; end if;
  return coalesce((select json_agg(x order by x.submitted_at) from (
    select i.id, i.name, i.neighborhood, i.min_amount, i.max_amount, i.min_pct, i.max_pct, i.sectors, i.strengths,
           i.review_status, i.submitted_at, i.reviewed_at, i.review_note,
           u.email as owner_email, u.name as owner_name, k.full_name as kyc_name, k.id_number as kyc_id,
           (select json_agg(json_build_object('id', d.id, 'kind', d.kind, 'file_name', d.file_name,
                   'mime_type', d.mime_type, 'size_bytes', d.size_bytes) order by d.kind)
            from investor_documents d where d.investor_id = i.id) as docs
    from investors i
    left join neon_auth."user" u on u.id = i.user_id
    left join owner_kyc k on k.user_id = i.user_id
    where i.review_status = p_status and i.user_id is not null) x), '[]'::json);
end $$;

-- ---------------------------------------------------------------- signup-auth: the investor's feed and swipes

-- Investor (after sending KYC): verified businesses inside their amount, % and sector ranges that they haven't
-- swiped yet, best profile first, with only the columns investors may see. Also how many verified businesses
-- are outside the ranges, how many were skipped, and whether the investor may express interest yet.
create function public.investor_feed() returns json language plpgsql stable security definer set search_path = public as $$
declare i investors%rowtype;
begin
  select * into i from investors where user_id = auth.uid();
  if not found then raise exception 'NO_PROFILE'; end if;
  if i.review_status = 'draft' then raise exception 'KYC_FIRST'; end if;
  return json_build_object(
    'can_like', i.review_status = 'approved',
    'items', coalesce((select json_agg(x) from (
      select b.id, b.name, b.sector, b.neighborhood, b.requested_amount, b.offered_pct, b.purpose,
             b.description, b.strengths, b.annual_turnover, b.profile_score
      from businesses b
      where b.published and b.verified
        and b.requested_amount between i.min_amount and i.max_amount
        and b.offered_pct between i.min_pct and i.max_pct
        and (cardinality(i.sectors) = 0 or b.sector = any (i.sectors))
        and not exists (select 1 from swipes s where s.investor_id = i.id and s.business_id = b.id)
      order by b.profile_score desc nulls last, b.created_at, b.id) x), '[]'::json),
    'outside', (select count(*) from businesses b where b.published and b.verified
        and not exists (select 1 from swipes s where s.investor_id = i.id and s.business_id = b.id)
        and not (b.requested_amount between i.min_amount and i.max_amount
                 and b.offered_pct between i.min_pct and i.max_pct
                 and (cardinality(i.sectors) = 0 or b.sector = any (i.sectors)))),
    'passed', (select count(*) from swipes s where s.investor_id = i.id and s.direction = 'pass'));
end $$;

-- Investor: swipe a business. 'pass' is allowed from 'pending' on; 'like' only once approved, and it opens an
-- 'interested' deal at the business's requested amount and %.
create function public.swipe(p_business_id text, p_direction text) returns json language plpgsql security definer set search_path = public as $$
declare i investors%rowtype; b businesses%rowtype;
begin
  select * into i from investors where user_id = auth.uid();
  if not found then raise exception 'NO_PROFILE'; end if;
  if i.review_status = 'draft' then raise exception 'KYC_FIRST'; end if;
  if p_direction not in ('like','pass') then raise exception 'BAD_DIRECTION'; end if;
  if p_direction = 'like' and i.review_status <> 'approved' then raise exception 'NOT_APPROVED'; end if;
  select * into b from businesses where id = p_business_id and published and verified;
  if not found then raise exception 'NOT_FOUND'; end if;
  insert into swipes (investor_id, business_id, direction) values (i.id, b.id, p_direction)
  on conflict (investor_id, business_id) do update set direction = excluded.direction, created_at = now();
  if p_direction = 'like' then
    insert into deals (business_id, investor_id, amount, pct) values (b.id, i.id, b.requested_amount, b.offered_pct)
    on conflict (business_id, investor_id) do nothing;
  end if;
  return json_build_object('business_id', b.id, 'direction', p_direction);
end $$;

-- Investor: bring skipped businesses back into the feed. Returns how many.
create function public.reset_passes() returns integer language plpgsql security definer set search_path = public as $$
declare iid text; n integer;
begin
  select id into iid from investors where user_id = auth.uid();
  if iid is null then raise exception 'NO_PROFILE'; end if;
  delete from swipes where investor_id = iid and direction = 'pass';
  get diagnostics n = row_count;
  return n;
end $$;

-- Investor: their deals (the businesses they expressed interest in), newest first.
create function public.my_interests() returns json language plpgsql stable security definer set search_path = public as $$
begin
  return coalesce((select json_agg(x order by x.created_at desc) from (
    select d.id, d.status, d.amount, d.pct, d.term_years, d.created_at, b.name, b.sector, b.neighborhood,
           (select count(*) from deal_messages m where m.deal_id = d.id and m.sender <> 'inv' and m.id > d.inv_read_id) as unread
    from deals d join investors i on i.id = d.investor_id join businesses b on b.id = d.business_id
    where i.user_id = auth.uid()) x), '[]'::json);
end $$;

-- ---------------------------------------------------------------- deal chat (migrations/001_deal_chat.sql)

-- Which side of a deal the caller is on: 'biz', 'inv', or null when it is not their deal. Internal: not granted.
create function public.deal_side(p_deal_id bigint) returns text language sql stable security definer set search_path = public as $$
  select case when b.owner_user_id = auth.uid() then 'biz' when i.user_id = auth.uid() then 'inv' end
  from deals d join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
  where d.id = p_deal_id $$;

-- Business owner: the investors who expressed interest, newest first, with only what investors show to businesses.
create function public.business_interests() returns json language plpgsql stable security definer set search_path = public as $$
begin
  return coalesce((select json_agg(x order by x.created_at desc) from (
    select d.id, d.status, d.amount, d.pct, d.term_years, d.created_at, i.name, i.neighborhood, i.strengths, i.profile_score,
           (select count(*) from deal_messages m where m.deal_id = d.id and m.sender = 'inv' and m.id > d.biz_read_id) as unread
    from deals d join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
    where b.owner_user_id = auth.uid()) x), '[]'::json);
end $$;

-- Business owner: approve an interested investor (a match: negotiation and the chat open) or decline.
create function public.respond_interest(p_deal_id bigint, p_approve boolean) returns json language plpgsql security definer set search_path = public as $$
declare st text := case when p_approve then 'negotiating' else 'rejected' end;
begin
  if p_approve is null then raise exception 'BAD_REQUEST'; end if;
  if deal_side(p_deal_id) is distinct from 'biz' then raise exception 'DEAL_NOT_FOUND'; end if;
  update deals set status = st where id = p_deal_id and status = 'interested';
  if not found then raise exception 'NOT_INTERESTED'; end if;
  if p_approve then
    insert into deal_messages (deal_id, sender, body) values (p_deal_id, 'system', 'בעל העסק אישר את ההתאמה. אפשר להתחיל לדבר על פרטי ההשקעה.');
  end if;
  return json_build_object('id', p_deal_id, 'status', st);
end $$;

-- Either side: messages after p_after (0 = the latest 200), oldest first. Marks what is returned as read.
create function public.deal_chat(p_deal_id bigint, p_after bigint default 0) returns json language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); d deals%rowtype; msgs json; last_id bigint;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  select json_agg(m order by m.id), max(m.id) into msgs, last_id from (
    select id, sender, body, created_at from deal_messages
    where deal_id = p_deal_id and id > coalesce(p_after, 0) order by id desc limit 200) m;
  if side = 'biz' then update deals set biz_read_id = last_id where id = p_deal_id and biz_read_id < last_id;
  else                 update deals set inv_read_id = last_id where id = p_deal_id and inv_read_id < last_id; end if;
  select * into d from deals where id = p_deal_id;
  return json_build_object('side', side, 'status', d.status, 'amount', d.amount, 'pct', d.pct, 'term_years', d.term_years,
    'can_send', d.status in ('negotiating','contract','signed','closed'), 'messages', coalesce(msgs, '[]'::json));
end $$;

-- Either side: send one message. The side comes from the account, never from the browser.
create function public.send_message(p_deal_id bigint, p_body text) returns json language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); txt text := btrim(coalesce(p_body, ''), E' \t\r\n'); s text; m deal_messages%rowtype;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  if txt = '' then raise exception 'EMPTY_MESSAGE'; end if;
  if length(txt) > 2000 then raise exception 'MESSAGE_TOO_LONG'; end if;
  -- The lock keeps message ids in commit order inside a deal, so reading "after id" never skips one.
  select status into s from deals where id = p_deal_id for update;
  if s not in ('negotiating','contract','signed','closed') then raise exception 'CHAT_CLOSED'; end if;
  if (select count(*) from deal_messages where deal_id = p_deal_id and sender = side and created_at > now() - interval '1 minute') >= 20 then
    raise exception 'TOO_FAST';
  end if;
  insert into deal_messages (deal_id, sender, body) values (p_deal_id, side, txt) returning * into m;
  return json_build_object('id', m.id, 'sender', m.sender, 'body', m.body, 'created_at', m.created_at);
end $$;

-- ---------------------------------------------------------------- negotiation and contract (migrations/002_contract.sql)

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

revoke execute on function public.is_team(), public.il_id_valid(text), public.save_kyc(text, text),
  public.upload_document(text, text, text, text), public.submit_for_review(), public.get_document(bigint),
  public.review_business(text, boolean, text), public.team_businesses(text),
  public.review_investor(text, boolean, text), public.team_investors(text), public.investor_feed(),
  public.swipe(text, text), public.reset_passes(), public.my_interests(),
  public.deal_side(bigint), public.business_interests(), public.respond_interest(bigint, boolean),
  public.deal_chat(bigint, bigint), public.send_message(bigint, text) from public;
grant execute on function public.is_team(), public.il_id_valid(text), public.save_kyc(text, text),
  public.upload_document(text, text, text, text), public.submit_for_review(), public.get_document(bigint),
  public.review_business(text, boolean, text), public.team_businesses(text),
  public.review_investor(text, boolean, text), public.team_investors(text), public.investor_feed(),
  public.swipe(text, text), public.reset_passes(), public.my_interests(),
  public.business_interests(), public.respond_interest(bigint, boolean),
  public.deal_chat(bigint, bigint), public.send_message(bigint, text) to authenticated;
revoke execute on function public.side_name(text), public.terms_text(numeric, numeric, integer), public.deal_note(bigint, text),
  public.deal_contract(bigint), public.propose_terms(bigint, numeric, numeric, integer), public.accept_terms(bigint, numeric, numeric, integer),
  public.save_contract(bigint, integer, text, text, text, text), public.sign_contract(bigint, integer, boolean),
  public.end_negotiation(bigint) from public;
grant execute on function public.deal_contract(bigint), public.propose_terms(bigint, numeric, numeric, integer),
  public.accept_terms(bigint, numeric, numeric, integer), public.save_contract(bigint, integer, text, text, text, text),
  public.sign_contract(bigint, integer, boolean), public.end_negotiation(bigint) to authenticated;

-- ---------------------------------------------------------------- payments: deposit and payout (migrations/003_payments.sql)
-- Applied on top of the payments table above: adds status, checkout_ref, created_at, released_at, fail_reason and
-- net_to_business, and replaces check_deal_close() and deal_contract(). The statements, exactly as run:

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
-- Already on the live database before 003 (it was missing from this file).
create trigger deals_close_rule before insert or update of status on public.deals for each row execute function public.check_deal_close();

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

-- ---------------------------------------------------------------- annual reports (migrations/004_annual_reports.sql)
-- Applied on top of the annual_reports table and the report_payouts view above. The statements, exactly as run:

alter table public.annual_reports
  add column attested           boolean not null default false,
  add column audit_requested_at timestamptz,
  add column audited_profit     numeric(12,2),
  add column audit_note         text check (length(audit_note) <= 1000),
  add column audited_at         timestamptz,
  add constraint reports_adjustments check (adj_a >= 0 and adj_b >= 0 and adj_c >= 0 and adj_d >= 0),
  add constraint reports_explanation check (length(explanation) <= 2000),
  add constraint reports_audit       check ((audited_profit is null) = (audited_at is null) and (audited_at is null or audit_requested));

-- The profit-and-loss report itself, apart from the numbers so that reading them never loads the file.
create table public.report_files (
  deal_id     bigint not null,
  year        smallint not null,
  file_name   text not null,
  mime_type   text not null check (mime_type in ('application/pdf','image/jpeg','image/png')),
  size_bytes  integer not null check (size_bytes > 0 and size_bytes <= 4194304),
  content     bytea not null,
  primary key (deal_id, year),
  foreign key (deal_id, year) references public.annual_reports (deal_id, year) on delete cascade
);

-- Like the other deal tables: no grants and no policies, so only the functions below reach them.
alter table public.annual_reports enable row level security;
alter table public.report_files   enable row level security;

-- The investor's share now follows the audited profit, once there is one (no share on a loss).
create or replace view public.report_payouts as
select r.deal_id, r.year, coalesce(r.audited_profit, r.contractual_profit)::numeric(12,2) as contractual_profit, d.pct,
       round(greatest(coalesce(r.audited_profit, r.contractual_profit), 0) * d.pct / 100, 2) as investor_share,
       r.audit_requested
from public.annual_reports r
join public.deals d on d.id = r.deal_id;

-- Internal: the audit gap in % of the reported profit. Any difference from a reported zero counts as 100%.
create function public.audit_gap(p_reported numeric, p_audited numeric) returns numeric language sql immutable set search_path = public as $$
  select case when p_audited is null then null when p_audited = p_reported then 0 when p_reported = 0 then 100
              else abs(p_audited - p_reported) / abs(p_reported) * 100 end $$;

-- Either side: the deal's reports, the next one and when it opens, and what the caller may do now.
create function public.deal_reports(p_deal_id bigint) returns json language plpgsql stable security definer set search_path = public as $$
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
    'reports', coalesce((select json_agg(x order by x.year desc) from (
        select r.year, r.pre_tax_profit, r.adj_a, r.adj_b, r.adj_c, r.adj_d, r.contractual_profit, r.explanation, r.submitted_at,
               r.submitted_at > d.closed_at + make_interval(years => r.year::int) + interval '90 days' as late,
               p.investor_share, f.file_name, f.size_bytes,
               r.audit_requested, r.audit_requested_at, r.audited_profit, r.audit_note, r.audited_at,
               round(audit_gap(r.contractual_profit, r.audited_profit), 2) as audit_gap,
               case when r.audited_at is not null then
                 case when audit_gap(r.contractual_profit, r.audited_profit) > 5 then 'biz' else 'inv' end end as audit_paid_by
        from annual_reports r join report_payouts p using (deal_id, year) left join report_files f using (deal_id, year)
        where r.deal_id = p_deal_id) x), '[]'::json));
end $$;

-- Business owner: send the report of the next contract year. The contractual profit and the investor's share are
-- worked out here, never taken from the page. p_year must be the year the owner saw, so a double click sends one report.
create function public.submit_report(p_deal_id bigint, p_year int, p_pre_tax numeric, p_adj_a numeric, p_adj_b numeric, p_adj_c numeric, p_adj_d numeric,
  p_explanation text, p_attested boolean, p_file_name text, p_mime_type text, p_data text) returns json language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); d deals%rowtype; n int; prev numeric; total numeric; share numeric; bytes bytea;
        expl text := nullif(btrim(p_explanation), '');
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  if side <> 'biz' then raise exception 'NOT_BUSINESS'; end if;
  select * into d from deals where id = p_deal_id for update;
  if d.status <> 'closed' then raise exception 'NOT_CLOSED'; end if;
  select coalesce(max(year), 0) + 1 into n from annual_reports where deal_id = p_deal_id;
  if n > d.term_years or p_year is distinct from n then raise exception 'REPORT_YEAR'; end if;
  if now() < d.closed_at + make_interval(years => n) then raise exception 'REPORT_NOT_OPEN'; end if;
  if p_pre_tax is null or p_adj_a is null or p_adj_b is null or p_adj_c is null or p_adj_d is null
     or abs(p_pre_tax) > 100000000 or least(p_adj_a, p_adj_b, p_adj_c, p_adj_d) < 0 or greatest(p_adj_a, p_adj_b, p_adj_c, p_adj_d) > 100000000
     or 'NaN'::numeric in (p_pre_tax, p_adj_a, p_adj_b, p_adj_c, p_adj_d) then raise exception 'BAD_PROFIT'; end if;
  if p_attested is not true then raise exception 'ATTEST_REQUIRED'; end if;
  if length(expl) > 2000 then raise exception 'BAD_FIELD'; end if;
  total := round(p_pre_tax, 2) + round(p_adj_a, 2) + round(p_adj_b, 2) + round(p_adj_c, 2) + round(p_adj_d, 2);
  select contractual_profit into prev from report_payouts where deal_id = p_deal_id and year = n - 1;
  if prev > 0 and total < round(prev * 0.7, 2) and expl is null then raise exception 'EXPLANATION_REQUIRED'; end if;

  begin bytes := decode(p_data, 'base64'); exception when others then raise exception 'BAD_FILE'; end;
  if bytes is null or octet_length(bytes) = 0 then raise exception 'BAD_FILE'; end if;
  if octet_length(bytes) > 4194304 then raise exception 'TOO_BIG'; end if;
  if not coalesce((p_mime_type = 'application/pdf' and substring(bytes from 1 for 4) = '\x25504446'::bytea)
       or (p_mime_type = 'image/png'  and substring(bytes from 1 for 4) = '\x89504e47'::bytea)
       or (p_mime_type = 'image/jpeg' and substring(bytes from 1 for 3) = '\xffd8ff'::bytea), false) then raise exception 'BAD_TYPE'; end if;

  insert into annual_reports (deal_id, year, pre_tax_profit, adj_a, adj_b, adj_c, adj_d, explanation, attested)
  values (p_deal_id, n, p_pre_tax, p_adj_a, p_adj_b, p_adj_c, p_adj_d, expl, true);
  insert into report_files (deal_id, year, file_name, mime_type, size_bytes, content)
  values (p_deal_id, n, left(coalesce(nullif(btrim(p_file_name), ''), 'file'), 200), p_mime_type, octet_length(bytes), bytes);
  select investor_share into share from report_payouts where deal_id = p_deal_id and year = n;
  perform deal_note(p_deal_id, 'הדוח השנתי של שנה ' || n || ' הוגש. רווח חוזי: ' || to_char(total, 'FM999,999,990.00')
    || ' ₪. חלק המשקיע: ' || to_char(share, 'FM999,999,990.00') || ' ₪.');
  return deal_reports(p_deal_id);
end $$;

-- Either side of the deal, or the team: the attached profit-and-loss report, as base64.
create function public.report_file(p_deal_id bigint, p_year int) returns json language plpgsql stable security definer set search_path = public as $$
declare f report_files%rowtype;
begin
  if deal_side(p_deal_id) is null and not is_team() then raise exception 'NOT_FOUND'; end if;
  select * into f from report_files where deal_id = p_deal_id and year = p_year;
  if not found then raise exception 'NOT_FOUND'; end if;
  return json_build_object('file_name', f.file_name, 'mime_type', f.mime_type, 'data', translate(encode(f.content, 'base64'), E'\n', ''));
end $$;

-- Investor: ask for an accountant's audit of one report (a right in the contract template).
create function public.request_audit(p_deal_id bigint, p_year int) returns json language plpgsql security definer set search_path = public as $$
declare side text := deal_side(p_deal_id); asked boolean;
begin
  if side is null then raise exception 'DEAL_NOT_FOUND'; end if;
  if side <> 'inv' then raise exception 'AUDIT_INVESTOR_ONLY'; end if;
  select audit_requested into asked from annual_reports where deal_id = p_deal_id and year = p_year for update;
  if asked is null then raise exception 'REPORT_NOT_FOUND'; end if;
  if asked then raise exception 'AUDIT_ASKED'; end if;
  update annual_reports set audit_requested = true, audit_requested_at = now() where deal_id = p_deal_id and year = p_year;
  perform deal_note(p_deal_id, 'המשקיע ביקש בדיקת רו״ח לדוח של שנה ' || p_year || '.');
  return deal_reports(p_deal_id);
end $$;

-- Team: the audits that wait for a result, or the finished ones.
create function public.team_audits(p_status text) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_team() then raise exception 'NOT_TEAM'; end if;
  return coalesce((select json_agg(x order by x.audit_requested_at desc) from (
    select r.deal_id, r.year, b.name as business_name, i.name as investor_name, d.pct, r.pre_tax_profit, r.adj_a, r.adj_b, r.adj_c, r.adj_d,
           r.contractual_profit, r.explanation, r.audit_requested_at, r.audited_profit, r.audited_at, r.audit_note,
           round(audit_gap(r.contractual_profit, r.audited_profit), 2) as audit_gap,
           case when r.audited_at is not null then
             case when audit_gap(r.contractual_profit, r.audited_profit) > 5 then 'biz' else 'inv' end end as audit_paid_by
    from annual_reports r join deals d on d.id = r.deal_id join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
    where r.audit_requested and (r.audited_at is not null) = (p_status = 'audited')) x), '[]'::json);
end $$;

-- Team: record the contractual profit the accountant found. Once per report.
create function public.record_audit(p_deal_id bigint, p_year int, p_profit numeric, p_note text) returns json language plpgsql security definer set search_path = public as $$
declare r annual_reports%rowtype; gap numeric; share numeric;
begin
  if not is_team() then raise exception 'NOT_TEAM'; end if;
  if p_profit is null or p_profit = 'NaN'::numeric or abs(p_profit) > 500000000 then raise exception 'BAD_PROFIT'; end if;
  if length(btrim(p_note)) > 1000 then raise exception 'BAD_FIELD'; end if;
  select * into r from annual_reports where deal_id = p_deal_id and year = p_year for update;
  if r.deal_id is null then raise exception 'REPORT_NOT_FOUND'; end if;
  if not r.audit_requested or r.audited_at is not null then raise exception 'AUDIT_DONE'; end if;
  update annual_reports set audited_profit = round(p_profit, 2), audited_at = now(), audit_note = nullif(btrim(p_note), '')
   where deal_id = p_deal_id and year = p_year;
  gap := audit_gap(r.contractual_profit, round(p_profit, 2));
  select investor_share into share from report_payouts where deal_id = p_deal_id and year = p_year;
  perform deal_note(p_deal_id, 'בדיקת רו״ח לדוח של שנה ' || p_year || ' הסתיימה. רווח חוזי אחרי הבדיקה: ' || to_char(p_profit, 'FM999,999,990.00')
    || ' ₪. חלק המשקיע: ' || to_char(share, 'FM999,999,990.00') || ' ₪. עלות הבדיקה על '
    || case when gap > 5 then 'העסק, כי הפער גדול מ־5%.' else 'המשקיע, כי הפער לא עולה על 5%.' end);
  return json_build_object('deal_id', p_deal_id, 'year', p_year, 'audit_gap', round(gap, 2), 'audit_paid_by', case when gap > 5 then 'biz' else 'inv' end);
end $$;

revoke all on public.report_files from public;
revoke execute on function public.audit_gap(numeric, numeric), public.deal_reports(bigint),
  public.submit_report(bigint, int, numeric, numeric, numeric, numeric, numeric, text, boolean, text, text, text),
  public.report_file(bigint, int), public.request_audit(bigint, int), public.team_audits(text),
  public.record_audit(bigint, int, numeric, text) from public;
grant execute on function public.deal_reports(bigint),
  public.submit_report(bigint, int, numeric, numeric, numeric, numeric, numeric, text, boolean, text, text, text),
  public.report_file(bigint, int), public.request_audit(bigint, int), public.team_audits(text),
  public.record_audit(bigint, int, numeric, text) to authenticated;

-- ---------------------------------------------------------------- yearly payments (migrations/005_annual_payments.sql)
-- Replaces deal_reports() above. The statements, exactly as run:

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

-- ---------------------------------------------------------------- the investor's portfolio (migrations/007_portfolio.sql)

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

-- ---------------------------------------------------------------- the business owner's dashboard (migrations/008_dashboard.sql)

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

-- After changing tables or functions, refresh the Data API schema cache (Neon's update_data_api, or the Console).

-- ---------------------------------------------------------------- the owner's own design (migrations/009_own_design.sql)

-- What the owner picked. null = the automatic look, worked out on the page from the profile.
-- Only names from fixed lists are stored, never colors, addresses or code.
create function public.design_valid(d jsonb) returns boolean language sql immutable set search_path = public as $$
  select d is null or coalesce(jsonb_typeof(d) = 'object'
    and (select count(*) from jsonb_object_keys(d - 'cover')) = 4
    and d->>'color' in ('sea','rose','garden','plum','sun','stone','brick','coal') and jsonb_typeof(d->'color') = 'string'
    and d->>'sign' in ('plain','old','fun','thin') and jsonb_typeof(d->'sign') = 'string'
    and jsonb_typeof(d->'night') = 'boolean' and jsonb_typeof(d->'deco') = 'array'
    and jsonb_array_length(case when jsonb_typeof(d->'deco') = 'array' then d->'deco' else '[]' end) <= 6
    and d->'deco' <@ '["lights","pots","cat","board","table","flags"]'::jsonb
    -- The cover: one of the page's photos, and which part of it to keep in view (0 to 100, from the left and from the top).
    and (not d ? 'cover' or (jsonb_typeof(d->'cover') = 'object'
      and (select count(*) = 3 and bool_and(k in ('id','x','y') and jsonb_typeof(v) = 'number' and v::text ~ '^[0-9]{1,15}$'
                                            and (k = 'id' or v::text ~ '^([0-9]{1,2}|100)$'))
           from jsonb_each(case when jsonb_typeof(d->'cover') = 'object' then d->'cover' else '{}' end) e(k, v)))), false) $$;
-- The design investors see now. It changes only when the team approves a page (review_design).
alter table public.businesses add column design jsonb,
  add constraint businesses_design_check check (public.design_valid(design));

-- The owner's working version of the page. The owner finishes all of it, sends it once, and the team approves the whole
-- page at once. Until then investors keep seeing the approved one.
create table public.business_designs (
  business_id   text primary key references public.businesses(id) on delete cascade,
  design        jsonb check (public.design_valid(design)),
  status        text not null default 'draft' check (status in ('draft','pending','approved','rejected')),
  version       integer not null default 0,  -- goes up with every sending, so the team approves exactly what it saw
  note          text,                        -- the team's note when sending back
  submitted_at  timestamptz,
  reviewed_at   timestamptz,
  reviewed_by   uuid references neon_auth."user"(id) on delete set null
);

-- Up to 6 photos on the page. live: on the approved page, so investors may see it. removed: taken off the working
-- version, and deleted once that version is approved.
create table public.business_photos (
  id           bigint generated always as identity primary key,
  business_id  text not null references public.businesses(id) on delete cascade,
  caption      text not null check (btrim(caption) <> '' and length(caption) <= 40),
  size_bytes   integer not null check (size_bytes > 0 and size_bytes <= 716800),
  content      bytea not null,  -- always a JPEG; the page redraws the photo first, which drops its location data
  live         boolean not null default false,
  removed      boolean not null default false,
  created_at   timestamptz not null default now()
);
create index business_photos_business_idx on public.business_photos (business_id, id);
-- No policies and no grants: both are reached only through the functions below.
alter table public.business_designs enable row level security;
alter table public.business_photos  enable row level security;

-- Business owner: the working version, or null for an account without a business.
create function public.my_design() returns json language sql stable security definer set search_path = public as $$
  select json_build_object('design', d.design, 'status', coalesce(d.status, 'none'), 'version', coalesce(d.version, 0), 'note', d.note, 'submitted_at', d.submitted_at, 'covers', true,
    'photos', coalesce((select json_agg(json_build_object('id', p.id, 'caption', p.caption, 'live', p.live, 'removed', p.removed) order by p.id)
                        from business_photos p where p.business_id = b.id), '[]'::json))
  from businesses b left join business_designs d on d.business_id = b.id where b.owner_user_id = auth.uid() $$;

-- Opens the caller's working version for a change and returns the business. Internal: not granted. While the team is
-- checking it, it is locked; the row lock also makes changes, sending and approval wait for each other.
create function public.edit_design() returns text language plpgsql security definer set search_path = public as $$
declare bid text; st text;
begin
  select id into bid from businesses where owner_user_id = auth.uid();
  if bid is null then raise exception 'NO_PROFILE'; end if;
  insert into business_designs (business_id, design) select id, design from businesses where id = bid on conflict (business_id) do nothing;
  select status into st from business_designs where business_id = bid for update;
  if st = 'pending' then raise exception 'DESIGN_LOCKED'; end if;
  if st = 'approved' then update business_designs set status = 'draft' where business_id = bid; end if;
  return bid;
end $$;

-- Business owner: keep the design as a draft, or send the whole page to the team. null = the automatic look.
create function public.save_design(p_design jsonb, p_send boolean) returns json language plpgsql security definer set search_path = public as $$
declare d jsonb := nullif(p_design, 'null'::jsonb); bid text;
begin
  if not design_valid(d) then raise exception 'BAD_DESIGN'; end if;
  bid := edit_design();
  if d ? 'cover' and not exists (select 1 from business_photos where id = (d->'cover'->>'id')::bigint and business_id = bid and not removed) then
    raise exception 'BAD_DESIGN';
  end if;
  update business_designs set design = d where business_id = bid;
  if p_send then
    update business_designs set status = 'pending', version = version + 1, note = null, submitted_at = now() where business_id = bid;
  end if;
  return my_design();
end $$;

-- Business owner: take the page back from the team to change it.
create function public.withdraw_design() returns json language plpgsql security definer set search_path = public as $$
begin
  update business_designs d set status = 'draft' from businesses b
  where b.id = d.business_id and b.owner_user_id = auth.uid() and d.status = 'pending';
  if not found then raise exception 'NOT_PENDING'; end if;
  return my_design();
end $$;

create function public.upload_photo(p_caption text, p_data text) returns json language plpgsql security definer set search_path = public as $$
declare bid text := edit_design(); bytes bytea; cap text := btrim(coalesce(p_caption, ''));
begin
  if cap = '' or length(cap) > 40 then raise exception 'BAD_CAPTION'; end if;
  if (select count(*) from business_photos where business_id = bid and not removed) >= 6 then raise exception 'TOO_MANY'; end if;
  begin bytes := decode(p_data, 'base64'); exception when others then raise exception 'BAD_FILE'; end;
  if bytes is null or octet_length(bytes) = 0 then raise exception 'BAD_FILE'; end if;
  if octet_length(bytes) > 716800 then raise exception 'TOO_BIG'; end if;
  if substring(bytes from 1 for 3) <> '\xffd8ff'::bytea then raise exception 'BAD_TYPE'; end if;
  insert into business_photos (business_id, caption, size_bytes, content) values (bid, cap, octet_length(bytes), bytes);
  return my_design();
end $$;

-- Business owner: take a photo off the working version. One that investors see now stays until the change is approved.
create function public.remove_photo(p_id bigint) returns json language plpgsql security definer set search_path = public as $$
declare bid text := edit_design();
begin
  update business_photos set removed = true where id = p_id and business_id = bid and not removed;
  if not found then raise exception 'NOT_FOUND'; end if;
  update business_designs set design = design - 'cover' where business_id = bid and design->'cover'->>'id' = p_id::text;
  delete from business_photos where id = p_id and not live;
  return my_design();
end $$;

-- One photo's content: its owner, the team, or an investor who may browse the feed, and then only a photo on the
-- approved page of a published business.
create function public.get_photo(p_id bigint) returns json language plpgsql stable security definer set search_path = public as $$
declare r record;
begin
  select p.content, p.live, b.owner_user_id as uid, b.published and b.verified as shown into r
  from business_photos p join businesses b on b.id = p.business_id where p.id = p_id;
  if not found or not coalesce(r.uid = auth.uid() or is_team() or (r.live and r.shown
      and exists (select 1 from investors i where i.user_id = auth.uid() and i.review_status <> 'draft')), false) then
    raise exception 'NOT_FOUND';
  end if;
  return json_build_object('data', translate(encode(r.content, 'base64'), E'\n', ''));
end $$;

-- Team: the pages in one status, with everything needed to show each one as investors will see it.
create function public.team_designs(p_status text) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_team() then raise exception 'NOT_TEAM' using errcode = '42501'; end if;
  return coalesce((select json_agg(x order by x.submitted_at) from (
    select b.id, b.name, b.sector, b.neighborhood, b.requested_amount, b.offered_pct, b.purpose, b.description, b.strengths,
           b.annual_turnover, d.design, d.version, d.note, d.submitted_at, d.reviewed_at,
           (select json_agg(json_build_object('id', p.id, 'caption', p.caption) order by p.id)
            from business_photos p where p.business_id = b.id and not p.removed) as photos
    from business_designs d join businesses b on b.id = d.business_id where d.status = p_status) x), '[]'::json);
end $$;

-- Team: approve the whole page (investors see it from now on) or send it back with a note.
create function public.review_design(p_business_id text, p_version integer, p_approve boolean, p_note text) returns json language plpgsql security definer set search_path = public as $$
declare v_note text := left(nullif(btrim(p_note), ''), 500); d business_designs%rowtype;
begin
  if not is_team() then raise exception 'NOT_TEAM' using errcode = '42501'; end if;
  if p_approve is null then raise exception 'INVALID'; end if;
  if not p_approve and v_note is null then raise exception 'NOTE_REQUIRED'; end if;
  select * into d from business_designs where business_id = p_business_id for update;
  if not found or d.status <> 'pending' then raise exception 'NOT_PENDING'; end if;
  if p_version is distinct from d.version then raise exception 'DESIGN_CHANGED'; end if;
  update business_designs set status = case when p_approve then 'approved' else 'rejected' end,
    note = case when p_approve then null else v_note end, reviewed_at = now(), reviewed_by = auth.uid() where business_id = d.business_id;
  if p_approve then
    update businesses set design = d.design where id = d.business_id;
    delete from business_photos where business_id = d.business_id and removed;
    update business_photos set live = true where business_id = d.business_id and not live;
  end if;
  return json_build_object('status', case when p_approve then 'approved' else 'rejected' end);
end $$;

-- The feed also returns the approved design and its photos.
create or replace function public.investor_feed() returns json language plpgsql stable security definer set search_path = public as $$
declare i investors%rowtype;
begin
  select * into i from investors where user_id = auth.uid();
  if not found then raise exception 'NO_PROFILE'; end if;
  if i.review_status = 'draft' then raise exception 'KYC_FIRST'; end if;
  return json_build_object(
    'can_like', i.review_status = 'approved',
    'items', coalesce((select json_agg(x) from (
      select b.id, b.name, b.sector, b.neighborhood, b.requested_amount, b.offered_pct, b.purpose,
             b.description, b.strengths, b.annual_turnover, b.profile_score, b.design,
             (select json_agg(json_build_object('id', p.id, 'caption', p.caption) order by p.id)
              from business_photos p where p.business_id = b.id and p.live) as photos
      from businesses b
      where b.published and b.verified
        and b.requested_amount between i.min_amount and i.max_amount
        and b.offered_pct between i.min_pct and i.max_pct
        and (cardinality(i.sectors) = 0 or b.sector = any (i.sectors))
        and not exists (select 1 from swipes s where s.investor_id = i.id and s.business_id = b.id)
      order by b.profile_score desc nulls last, b.created_at, b.id) x), '[]'::json),
    'outside', (select count(*) from businesses b where b.published and b.verified
        and not exists (select 1 from swipes s where s.investor_id = i.id and s.business_id = b.id)
        and not (b.requested_amount between i.min_amount and i.max_amount
                 and b.offered_pct between i.min_pct and i.max_pct
                 and (cardinality(i.sectors) = 0 or b.sector = any (i.sectors)))),
    'passed', (select count(*) from swipes s where s.investor_id = i.id and s.direction = 'pass'));
end $$;

revoke all on public.business_designs, public.business_photos from public;
revoke execute on function public.edit_design(), public.design_valid(jsonb), public.my_design(), public.save_design(jsonb, boolean), public.withdraw_design(),
  public.upload_photo(text, text), public.remove_photo(bigint), public.get_photo(bigint), public.team_designs(text),
  public.review_design(text, integer, boolean, text) from public;
-- design_valid runs inside the check on businesses, also when owners save their profile.
grant execute on function public.design_valid(jsonb), public.my_design(), public.save_design(jsonb, boolean), public.withdraw_design(),
  public.upload_photo(text, text), public.remove_photo(bigint), public.get_photo(bigint), public.team_designs(text),
  public.review_design(text, integer, boolean, text) to authenticated;

-- ---------------------------------------------------------------- notifications (migrations/010_notifications.sql)

-- One row per event for one person. Only what happened is stored (kind, deal, year), never a message's text or an amount.
create table public.notifications (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references neon_auth."user"(id) on delete cascade,
  kind        text not null check (kind in ('review_ok','review_back','design_ok','design_back','interest','matched','declined','message',
                'terms','agreed','sign','signed','ended','deposited','released','report','audit','audited','yearly',
                'report_soon','report_open','report_due','report_late')),
  deal_id     bigint references public.deals(id) on delete cascade,
  year        smallint,
  created_at  timestamptz not null default now(),
  read_at     timestamptz
);
create index notifications_user_idx on public.notifications (user_id, id desc);
-- One reminder of a kind for each report, also when two tabs check at the same moment.
create unique index notifications_remind_key on public.notifications (user_id, deal_id, year, kind)
  where kind in ('report_soon','report_open','report_due','report_late');
-- No policies and no grants: reached only through the functions below.
alter table public.notifications enable row level security;

-- Internal. Nobody is told about their own action, and rows without an account (demo data) are skipped.
create function public.add_notice(p_user uuid, p_kind text, p_deal_id bigint default null, p_year int default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_user is null or p_user is not distinct from auth.uid() then return; end if;
  -- One chat has one message notification, the newest.
  if p_kind = 'message' then
    delete from notifications where user_id = p_user and deal_id = p_deal_id and kind = 'message';
  end if;
  insert into notifications (user_id, kind, deal_id, year) values (p_user, p_kind, p_deal_id, p_year);
end $$;

-- Internal: tells the sides of a deal. p_side: 'biz', 'inv', or null for both (whoever acted is skipped by add_notice).
create function public.deal_notice(p_deal_id bigint, p_side text, p_kind text, p_year int default null) returns void
language plpgsql security definer set search_path = public as $$
declare b uuid; i uuid;
begin
  select bz.owner_user_id, iv.user_id into b, i
  from deals d join businesses bz on bz.id = d.business_id join investors iv on iv.id = d.investor_id where d.id = p_deal_id;
  if p_side is distinct from 'inv' then perform add_notice(b, p_kind, p_deal_id, p_year); end if;
  if p_side is distinct from 'biz' then perform add_notice(i, p_kind, p_deal_id, p_year); end if;
end $$;

-- The events. Triggers, so every path that changes a status tells the other side.
create function public.notice_review() returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform add_notice(case when tg_table_name = 'businesses' then (to_jsonb(new)->>'owner_user_id')::uuid else (to_jsonb(new)->>'user_id')::uuid end,
    case new.review_status when 'approved' then 'review_ok' else 'review_back' end);
  return null;
end $$;
create trigger businesses_notice after update of review_status on public.businesses for each row
  when (old.review_status = 'pending' and new.review_status in ('approved','rejected')) execute function public.notice_review();
create trigger investors_notice after update of review_status on public.investors for each row
  when (old.review_status = 'pending' and new.review_status in ('approved','rejected')) execute function public.notice_review();

create function public.notice_design() returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform add_notice((select owner_user_id from businesses where id = new.business_id), case new.status when 'approved' then 'design_ok' else 'design_back' end);
  return null;
end $$;
create trigger business_designs_notice after update of status on public.business_designs for each row
  when (old.status = 'pending' and new.status in ('approved','rejected')) execute function public.notice_design();

create function public.notice_deal() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if new.status = 'interested' then perform deal_notice(new.id, 'biz', 'interest'); end if;
    return null;
  end if;
  if new.status <> old.status then
    case new.status
      when 'negotiating' then perform deal_notice(new.id, 'inv', 'matched');
      when 'rejected'    then perform deal_notice(new.id, 'inv', 'declined');
      when 'contract'    then perform deal_notice(new.id, null, 'agreed');
      when 'signed'      then perform deal_notice(new.id, null, 'signed');
      when 'closed'      then perform deal_notice(new.id, 'biz', 'deposited');
      when 'ended'       then perform deal_notice(new.id, null, 'ended');
      else null;
    end case;
  elsif new.prop_by is not null and (new.prop_by, new.prop_amount, new.prop_pct, new.prop_term)
        is distinct from (old.prop_by, old.prop_amount, old.prop_pct, old.prop_term) then
    perform deal_notice(new.id, case new.prop_by when 'biz' then 'inv' else 'biz' end, 'terms');
  end if;
  -- Reading the chat also clears its notification.
  if new.biz_read_id > old.biz_read_id or new.inv_read_id > old.inv_read_id then
    update notifications set read_at = now() where user_id = auth.uid() and deal_id = new.id and kind = 'message' and read_at is null;
  end if;
  return null;
end $$;
create trigger deals_notice after insert or update on public.deals for each row execute function public.notice_deal();

create function public.notice_message() returns trigger language plpgsql security definer set search_path = public as $$
begin perform deal_notice(new.deal_id, case new.sender when 'biz' then 'inv' else 'biz' end, 'message'); return null; end $$;
create trigger deal_messages_notice after insert on public.deal_messages for each row
  when (new.sender in ('biz','inv')) execute function public.notice_message();

-- The first signature. The second one moves the deal to 'signed', which has its own notification.
create function public.notice_contract() returns trigger language plpgsql security definer set search_path = public as $$
begin perform deal_notice(new.deal_id, case when new.signed_by_business then 'inv' else 'biz' end, 'sign'); return null; end $$;
create trigger contracts_notice after update on public.contracts for each row
  when (not (old.signed_by_business or old.signed_by_investor) and (new.signed_by_business <> new.signed_by_investor)) execute function public.notice_contract();

create function public.notice_payment() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'payments' then perform deal_notice(new.deal_id, 'biz', 'released');
  else perform deal_notice(new.deal_id, 'inv', 'yearly', (to_jsonb(new)->>'year')::int); end if;
  return null;
end $$;
create trigger payments_notice after update of status on public.payments for each row
  when (old.status <> 'released' and new.status = 'released') execute function public.notice_payment();
create trigger annual_payments_notice after update of status on public.annual_payments for each row
  when (old.status <> 'released' and new.status = 'released') execute function public.notice_payment();

create function public.notice_report() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then perform deal_notice(new.deal_id, 'inv', 'report', new.year); return null; end if;
  if new.audit_requested and not old.audit_requested then perform deal_notice(new.deal_id, 'biz', 'audit', new.year); end if;
  if new.audited_at is not null and old.audited_at is null then perform deal_notice(new.deal_id, null, 'audited', new.year); end if;
  return null;
end $$;
create trigger annual_reports_notice after insert or update on public.annual_reports for each row execute function public.notice_report();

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
create function public.my_notifications() returns json language plpgsql security definer set search_path = public as $$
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

-- Marks the caller's own notifications as read, up to the newest one the page showed.
create function public.read_notifications(p_upto bigint) returns json language plpgsql security definer set search_path = public as $$
begin
  update notifications set read_at = now() where user_id = auth.uid() and id <= p_upto and read_at is null;
  return my_notifications();
end $$;

revoke all on public.notifications from public;
revoke execute on function public.add_notice(uuid, text, bigint, int), public.deal_notice(bigint, text, text, int), public.notice_review(),
  public.notice_design(), public.notice_deal(), public.notice_message(), public.notice_contract(), public.notice_payment(), public.notice_report(),
  public.remind_reports(), public.my_notifications(), public.read_notifications(bigint) from public;
grant execute on function public.my_notifications(), public.read_notifications(bigint) to authenticated;

-- ---------------------------------------------------------------- the investor's own page (migrations/013_investor_page.sql)

-- An investor's own page: a picture, colors and a few words, seen only by owners of businesses the investor showed
-- interest in. It works like the owner's design: a working version, sent once, and the team approves the whole page.
create function public.page_text(v jsonb) returns boolean language sql immutable set search_path = public as $$
  select coalesce(jsonb_typeof(v) = 'string' and length(v #>> '{}') <= 300
    and (v #>> '{}') !~* '@|https?:|www\.|\.(com|net|org|co|il)([^a-z]|$)|(^|[^0-9])(0|972)([-. ()]{0,2}[0-9]){7}', false) $$;

create function public.page_valid(p jsonb) returns boolean language sql immutable set search_path = public as $$
  select p is null or coalesce(jsonb_typeof(p) = 'object'
    and (select count(*) = 9 and bool_and(case k
           when 'color' then jsonb_typeof(v) = 'string' and v #>> '{}' in ('sea','rose','garden','plum','sun','stone','brick','coal')
           when 'sign'  then jsonb_typeof(v) = 'string' and v #>> '{}' in ('plain','old','fun','thin')
           when 'scene' then jsonb_typeof(v) = 'string' and v #>> '{}' in ('bridge','roofs','hills','market','cafe','books')
           when 'icon'  then jsonb_typeof(v) = 'string' and v #>> '{}' in ('person','coffee','book','leaf','music','paint','bike','paw')
           when 'night' then jsonb_typeof(v) = 'boolean'
           -- The words. No e-mail, link or phone number: the two sides talk in the site's own chat.
           when 'about' then page_text(v) when 'why' then page_text(v) when 'kinds' then page_text(v) when 'ask' then page_text(v)
           else false end)
         from jsonb_each(case when jsonb_typeof(p) = 'object' then p - 'cover' else '{}' end) e(k, v))
    -- The cover, as in design_valid: the investor's photo, and which part of it to keep in view.
    and (not p ? 'cover' or (jsonb_typeof(p->'cover') = 'object'
      and (select count(*) = 3 and bool_and(k in ('id','x','y') and jsonb_typeof(v) = 'number' and v::text ~ '^[0-9]{1,15}$'
                                            and (k = 'id' or v::text ~ '^([0-9]{1,2}|100)$'))
           from jsonb_each(case when jsonb_typeof(p->'cover') = 'object' then p->'cover' else '{}' end) e(k, v)))), false) $$;

-- The page investors' matches see now. It changes only when the team approves (review_page) or the investor removes it.
alter table public.investors add column page jsonb,
  add constraint investors_page_check check (public.page_valid(page));

create table public.investor_pages (
  investor_id   text primary key references public.investors(id) on delete cascade,
  page          jsonb check (public.page_valid(page)),
  status        text not null default 'draft' check (status in ('draft','pending','approved','rejected')),
  version       integer not null default 0,  -- goes up with every sending, so the team approves exactly what it saw
  note          text,
  submitted_at  timestamptz,
  reviewed_at   timestamptz,
  reviewed_by   uuid references neon_auth."user"(id) on delete set null
);

-- One photo on the approved page (live) and at most one waiting on the working version. Ids come from the same sequence
-- as business_photos, so get_photo() can take either.
create table public.investor_photos (
  id           bigint primary key default nextval('public.business_photos_id_seq'),
  investor_id  text not null references public.investors(id) on delete cascade,
  size_bytes   integer not null check (size_bytes > 0 and size_bytes <= 716800),
  content      bytea not null,  -- always a JPEG that the page redrew, which drops its location data
  live         boolean not null default false,
  created_at   timestamptz not null default now()
);
create unique index investor_photos_one_each on public.investor_photos (investor_id, live);
-- No policies and no grants: both are reached only through the functions below.
alter table public.investor_pages  enable row level security;
alter table public.investor_photos enable row level security;

-- Investor: the working version, or null for an account without an investor profile.
create function public.my_page() returns json language sql stable security definer set search_path = public as $$
  select json_build_object('design', g.page, 'status', case when g.page is null then 'none' else g.status end, 'version', coalesce(g.version, 0), 'note', g.note, 'submitted_at', g.submitted_at,
    'live', i.page is not null, 'photos', coalesce((select json_agg(json_build_object('id', p.id, 'live', p.live) order by p.id)
                                                   from investor_photos p where p.investor_id = i.id), '[]'::json))
  from investors i left join investor_pages g on g.investor_id = i.id where i.user_id = auth.uid() $$;

-- Opens the caller's working version for a change and returns the investor. Internal: not granted (see edit_design).
create function public.edit_page() returns text language plpgsql security definer set search_path = public as $$
declare iid text; st text;
begin
  select id into iid from investors where user_id = auth.uid();
  if iid is null then raise exception 'NO_PROFILE'; end if;
  insert into investor_pages (investor_id, page) select id, page from investors where id = iid on conflict (investor_id) do nothing;
  select status into st from investor_pages where investor_id = iid for update;
  if st = 'pending' then raise exception 'DESIGN_LOCKED'; end if;
  if st = 'approved' then update investor_pages set status = 'draft' where investor_id = iid; end if;
  return iid;
end $$;

-- Investor: keep the page as a draft, or send all of it to the team.
create function public.save_page(p_page jsonb, p_send boolean) returns json language plpgsql security definer set search_path = public as $$
declare iid text; pic bigint;
begin
  if p_page is null or p_page = 'null'::jsonb or not page_valid(p_page) then raise exception 'BAD_DESIGN'; end if;
  if p_send and btrim(p_page->>'about') = '' then raise exception 'ABOUT_REQUIRED'; end if;
  iid := edit_page(); pic := (p_page->'cover'->>'id')::bigint;
  if pic is not null and not exists (select 1 from investor_photos where id = pic and investor_id = iid) then raise exception 'BAD_DESIGN'; end if;
  update investor_pages set page = p_page where investor_id = iid;
  -- A new photo that was not kept is not stored.
  delete from investor_photos where investor_id = iid and not live and id is distinct from pic;
  if p_send then
    update investor_pages set status = 'pending', version = version + 1, note = null, submitted_at = now() where investor_id = iid;
  end if;
  return my_page();
end $$;

-- Investor: take the page back from the team to change it.
create function public.withdraw_page() returns json language plpgsql security definer set search_path = public as $$
begin
  update investor_pages g set status = 'draft' from investors i
  where i.id = g.investor_id and i.user_id = auth.uid() and g.status = 'pending';
  if not found then raise exception 'NOT_PENDING'; end if;
  return my_page();
end $$;

-- Investor: delete the page and its photos, also the approved ones, at once.
create function public.remove_page() returns json language plpgsql security definer set search_path = public as $$
declare iid text;
begin
  select id into iid from investors where user_id = auth.uid();
  if iid is null then raise exception 'NO_PROFILE'; end if;
  -- The row stays, so version never starts again and the team cannot approve a new page while looking at the old one.
  update investor_pages set page = null, status = 'draft', note = null, submitted_at = null, reviewed_at = null, reviewed_by = null where investor_id = iid;
  delete from investor_photos where investor_id = iid;
  update investors set page = null where id = iid;
  return my_page();
end $$;

-- Investor: a new photo for the working version. It replaces one that was not approved yet.
create function public.upload_page_photo(p_data text) returns json language plpgsql security definer set search_path = public as $$
declare iid text := edit_page(); bytes bytea;
begin
  begin bytes := decode(p_data, 'base64'); exception when others then raise exception 'BAD_FILE'; end;
  if bytes is null or octet_length(bytes) = 0 then raise exception 'BAD_FILE'; end if;
  if octet_length(bytes) > 716800 then raise exception 'TOO_BIG'; end if;
  if substring(bytes from 1 for 3) <> '\xffd8ff'::bytea then raise exception 'BAD_TYPE'; end if;
  update investor_pages set page = page - 'cover' where investor_id = iid
    and (page->'cover'->>'id')::bigint in (select id from investor_photos where investor_id = iid and not live);
  delete from investor_photos where investor_id = iid and not live;
  insert into investor_photos (investor_id, size_bytes, content) values (iid, octet_length(bytes), bytes);
  return my_page();
end $$;

-- One photo's content. A business's photo: its owner, the team, or an investor who may browse the feed, and then only one on
-- the approved page of a published business. An investor's photo: that investor, the team, or the owner of a business the
-- investor showed interest in, and then only the one on the approved page.
create or replace function public.get_photo(p_id bigint) returns json language plpgsql stable security definer set search_path = public as $$
declare r record;
begin
  select p.content, p.live, b.owner_user_id as uid, b.published and b.verified as shown into r
  from business_photos p join businesses b on b.id = p.business_id where p.id = p_id;
  if found then
    if not coalesce(r.uid = auth.uid() or is_team() or (r.live and r.shown
        and exists (select 1 from investors i where i.user_id = auth.uid() and i.review_status <> 'draft')), false) then
      raise exception 'NOT_FOUND';
    end if;
  else
    select p.content, p.live, p.investor_id, i.user_id as uid into r
    from investor_photos p join investors i on i.id = p.investor_id where p.id = p_id;
    if not found or not coalesce(r.uid = auth.uid() or is_team() or (r.live
        and exists (select 1 from deals d join businesses b on b.id = d.business_id where d.investor_id = r.investor_id and b.owner_user_id = auth.uid())), false) then
      raise exception 'NOT_FOUND';
    end if;
  end if;
  return json_build_object('data', translate(encode(r.content, 'base64'), E'\n', ''));
end $$;

-- Team: investors' pages in one status, each as business owners will see it.
create function public.team_pages(p_status text) returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not is_team() then raise exception 'NOT_TEAM' using errcode = '42501'; end if;
  return coalesce((select json_agg(x order by x.submitted_at) from (
    select i.id, i.name, i.neighborhood, i.strengths, g.page, g.version, g.note, g.submitted_at, g.reviewed_at
    from investor_pages g join investors i on i.id = g.investor_id where g.status = p_status) x), '[]'::json);
end $$;

-- Team: approve the whole page (matched owners see it from now on) or send it back with a note.
create function public.review_page(p_investor_id text, p_version integer, p_approve boolean, p_note text) returns json language plpgsql security definer set search_path = public as $$
declare v_note text := left(nullif(btrim(p_note), ''), 500); g investor_pages%rowtype; pic bigint;
begin
  if not is_team() then raise exception 'NOT_TEAM' using errcode = '42501'; end if;
  if p_approve is null then raise exception 'INVALID'; end if;
  if not p_approve and v_note is null then raise exception 'NOTE_REQUIRED'; end if;
  select * into g from investor_pages where investor_id = p_investor_id for update;
  if not found or g.status <> 'pending' then raise exception 'NOT_PENDING'; end if;
  if p_version is distinct from g.version then raise exception 'DESIGN_CHANGED'; end if;
  update investor_pages set status = case when p_approve then 'approved' else 'rejected' end,
    note = case when p_approve then null else v_note end, reviewed_at = now(), reviewed_by = auth.uid() where investor_id = g.investor_id;
  if p_approve then
    pic := (g.page->'cover'->>'id')::bigint;
    update investors set page = g.page where id = g.investor_id;
    delete from investor_photos where investor_id = g.investor_id and id is distinct from pic;
    update investor_photos set live = true where investor_id = g.investor_id and not live;
  end if;
  return json_build_object('status', case when p_approve then 'approved' else 'rejected' end);
end $$;

-- The list of interested investors also returns each one's approved page.
create or replace function public.business_interests() returns json language plpgsql stable security definer set search_path = public as $$
begin
  return coalesce((select json_agg(x order by x.created_at desc) from (
    select d.id, d.status, d.amount, d.pct, d.term_years, d.created_at, i.name, i.neighborhood, i.strengths, i.profile_score, i.page,
           (select count(*) from deal_messages m where m.deal_id = d.id and m.sender = 'inv' and m.id > d.biz_read_id) as unread
    from deals d join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
    where b.owner_user_id = auth.uid()) x), '[]'::json);
end $$;

-- The bell: the same two kinds as for a business's design.
create function public.notice_page() returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform add_notice((select user_id from investors where id = new.investor_id), case new.status when 'approved' then 'design_ok' else 'design_back' end);
  return null;
end $$;
create trigger investor_pages_notice after update of status on public.investor_pages for each row
  when (old.status = 'pending' and new.status in ('approved','rejected')) execute function public.notice_page();

revoke all on public.investor_pages, public.investor_photos from public;
revoke execute on function public.edit_page(), public.notice_page(), public.page_text(jsonb), public.page_valid(jsonb), public.my_page(), public.save_page(jsonb, boolean),
  public.withdraw_page(), public.remove_page(), public.upload_page_photo(text), public.team_pages(text),
  public.review_page(text, integer, boolean, text) from public;
-- page_valid and page_text run inside the check on investors, also when investors save their profile.
grant execute on function public.page_text(jsonb), public.page_valid(jsonb), public.my_page(), public.save_page(jsonb, boolean),
  public.withdraw_page(), public.remove_page(), public.upload_page_photo(text), public.team_pages(text),
  public.review_page(text, integer, boolean, text) to authenticated;
