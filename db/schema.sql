-- Schema for the small business <-> investor matching platform.
-- Neon project plain-shape-56192103, branch production (br-snowy-night-bg6y08do), database neondb.
-- Mirrors the data model of mvp-prototype/index.html. Users come from Neon Auth (neon_auth."user").

create table public.businesses (
  id               uuid primary key default gen_random_uuid(),
  owner_user_id    uuid not null references neon_auth."user"(id) on delete cascade,
  name             text not null,
  neighborhood     text,
  sector           text not null check (sector in ('מכולת','מאפייה','בית קפה','מספרה','מסעדה','חנות','סטודיו','שירותים')),
  annual_turnover  numeric(14,2) check (annual_turnover >= 0),
  requested_amount numeric(12,2) check (requested_amount > 0),
  offered_pct      numeric(5,2)  check (offered_pct > 0 and offered_pct <= 100),
  purpose          text,
  description      text,
  strengths        text,
  profile_score    smallint check (profile_score between 1 and 10),
  verified         boolean not null default false,
  published        boolean not null default false,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  -- Only verified businesses can be published to the investor feed.
  check (not published or verified)
);

create table public.investors (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null unique references neon_auth."user"(id) on delete cascade,
  display_name  text not null,
  neighborhood  text,
  strengths     text,
  min_amount    numeric(12,2) not null default 20000 check (min_amount > 0),
  max_amount    numeric(12,2) not null default 25000,
  min_pct       numeric(5,2)  not null default 8  check (min_pct > 0),
  max_pct       numeric(5,2)  not null default 15 check (max_pct <= 100),
  sectors       text[] not null default '{}',
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  check (min_amount <= max_amount),
  check (min_pct <= max_pct)
);

-- Investor swipes on the business feed.
create table public.swipes (
  investor_id  uuid not null references public.investors(id) on delete cascade,
  business_id  uuid not null references public.businesses(id) on delete cascade,
  direction    text not null check (direction in ('like','pass')),
  created_at   timestamptz not null default now(),
  primary key (investor_id, business_id)
);

-- One deal per business/investor pair.
-- Status flow: interested -> negotiating -> contract -> signed -> closed (or rejected / ended).
create table public.deals (
  id           bigint generated always as identity primary key,
  business_id  uuid not null references public.businesses(id) on delete restrict,
  investor_id  uuid not null references public.investors(id) on delete restrict,
  status       text not null default 'interested'
               check (status in ('interested','negotiating','contract','signed','closed','rejected','ended')),
  matched      boolean not null default false,
  negotiated   boolean not null default false,
  -- Agreed terms (set when negotiation ends and the contract is drafted).
  amount       numeric(12,2) check (amount > 0),
  pct          numeric(5,2)  check (pct > 0 and pct <= 100),
  term_years   smallint      check (term_years between 1 and 10),
  started_at   timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (business_id, investor_id),
  check (status not in ('contract','signed','closed') or (amount is not null and pct is not null and term_years is not null))
);
create index deals_investor_idx on public.deals (investor_id);
create index deals_status_idx   on public.deals (status);

-- Offers and counter-offers during the negotiation window.
create table public.deal_proposals (
  id           bigint generated always as identity primary key,
  deal_id      bigint not null references public.deals(id) on delete cascade,
  proposed_by  text not null check (proposed_by in ('biz','inv')),
  amount       numeric(12,2) not null check (amount > 0),
  pct          numeric(5,2)  not null check (pct > 0 and pct <= 100),
  term_years   smallint      not null check (term_years between 1 and 10),
  created_at   timestamptz not null default now()
);
create index deal_proposals_deal_idx on public.deal_proposals (deal_id);

-- Deal activity log / messages.
create table public.deal_messages (
  id          bigint generated always as identity primary key,
  deal_id     bigint not null references public.deals(id) on delete cascade,
  author      text not null check (author in ('biz','inv','system')),
  body        text not null,
  created_at  timestamptz not null default now()
);
create index deal_messages_deal_idx on public.deal_messages (deal_id, created_at);

-- The single contract template's required fields.
create table public.contracts (
  deal_id                bigint primary key references public.deals(id) on delete cascade,
  purpose                text not null,
  reporting_frequency    text not null default 'שנתי',
  closure_clause         text not null default 'none',
  closure_text           text,
  fee_rate               numeric(5,4) not null default 0.008,
  risk_ack               boolean not null default false,
  signed_by_business_at  timestamptz,
  signed_by_investor_at  timestamptz,
  created_at             timestamptz not null default now(),
  -- The investor cannot sign without ticking the risk warning.
  check (signed_by_investor_at is null or risk_ack)
);

-- Money held by the payment provider / licensed trustee. The 0.8% fee is paid by the business.
create table public.deposits (
  id            bigint generated always as identity primary key,
  deal_id       bigint not null unique references public.deals(id) on delete restrict,
  amount        numeric(12,2) not null check (amount > 0),
  fee_amount    numeric(12,2) not null check (fee_amount >= 0),
  provider      text not null,
  provider_ref  text,
  deposited_at  timestamptz not null default now()
);

-- Annual reports. Contractual profit = pre-tax profit + adjustments (a)-(d).
create table public.annual_reports (
  id                  bigint generated always as identity primary key,
  deal_id             bigint not null references public.deals(id) on delete cascade,
  year_no             smallint not null check (year_no between 1 and 10),
  pre_tax_profit      numeric(14,2) not null,
  adj_a               numeric(14,2) not null default 0,
  adj_b               numeric(14,2) not null default 0,
  adj_c               numeric(14,2) not null default 0,
  adj_d               numeric(14,2) not null default 0,
  contractual_profit  numeric(14,2) generated always as (pre_tax_profit + adj_a + adj_b + adj_c + adj_d) stored,
  investor_share      numeric(14,2) not null check (investor_share >= 0),
  drop_explanation    text,
  file_url            text,
  audited             boolean not null default false,
  submitted_at        timestamptz not null default now(),
  unique (deal_id, year_no)
);
