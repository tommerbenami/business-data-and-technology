-- The business's annual report: contractual profit, a written explanation for a sharp drop, and the investor's audit.
-- Run once, as one transaction, on the branch the site uses, after 003_payments.sql; then refresh the Data API
-- schema cache (Neon's update_data_api). Only adds columns, one table and functions, and replaces the report_payouts view.
--
-- Rules (spec and prototype):
--   * Only on a closed deal (signed and deposited). Contract year n ends n years after closed_at; its report opens
--     then and is due 90 days later. Reports go in order, one per year, up to the term.
--   * Contractual profit = pre-tax profit as filed with the tax authority + adjustments (a)-(d), which are never negative.
--   * A contractual profit under 70% of last year's (when that was positive) needs a written explanation.
--   * The approved profit-and-loss report is attached. A sent report cannot be changed; only an audit corrects it.
--   * The investor may ask for an audit of each report. The team records the audited profit. A gap of more than 5%
--     of the reported profit, in either direction, makes the business pay for the audit, else the investor does.
--     From then on the audited profit is the one that counts.
-- The yearly payment itself is not here: it reads investor_share from the report_payouts view.

begin;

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

commit;
