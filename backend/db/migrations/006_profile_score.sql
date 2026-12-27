-- The 1-10 profile completeness score, worked out by the database for businesses and investors.
-- Run once, as one transaction, on the branch the site uses; then refresh the Data API schema cache (Neon's
-- update_data_api). Independent of 004 and 005: it can run before or after them.
--
-- Until now businesses.profile_score existed and investor_feed() already sorts by it, but nothing filled it in, so
-- real businesses had no score and came last. The score says only how complete and verified a profile is; it is not
-- a recommendation. Owners cannot set it: the column grants on both tables leave it out.

begin;

alter table public.investors add column profile_score smallint check (profile_score between 1 and 10);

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

-- Profiles that already exist: any update makes the triggers work the score out.
update public.businesses set profile_score = profile_score where owner_user_id is not null;
update public.investors  set profile_score = profile_score where user_id is not null;

-- business_interests() as in 001, plus the investor's score.
create or replace function public.business_interests() returns json language plpgsql stable security definer set search_path = public as $$
begin
  return coalesce((select json_agg(x order by x.created_at desc) from (
    select d.id, d.status, d.amount, d.pct, d.term_years, d.created_at, i.name, i.neighborhood, i.strengths, i.profile_score,
           (select count(*) from deal_messages m where m.deal_id = d.id and m.sender = 'inv' and m.id > d.biz_read_id) as unread
    from deals d join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
    where b.owner_user_id = auth.uid()) x), '[]'::json);
end $$;

commit;
