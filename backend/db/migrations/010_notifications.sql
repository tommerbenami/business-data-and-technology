-- Notifications in the site: the bell tells business owners and investors what happened while they were away.
-- Run once, as one transaction, on the branch the site uses; then refresh the Data API schema cache (Neon's
-- update_data_api). Needs 001-005 and 009. Until it runs, the bell is hidden and everything else works.

begin;

-- One row per event for one person. Only what happened is stored (kind, deal, year), never a message's text or an amount.
create table public.notifications (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references neon_auth."user"(id) on delete cascade,
  kind        text not null check (kind in ('review_ok','review_back','design_ok','design_back','interest','matched','declined','message',
                'terms','agreed','sign','signed','ended','deposited','released','report','audit','audited','yearly')),
  deal_id     bigint references public.deals(id) on delete cascade,
  year        smallint,
  created_at  timestamptz not null default now(),
  read_at     timestamptz
);
create index notifications_user_idx on public.notifications (user_id, id desc);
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

-- The caller's own notifications: the latest 30, newest first, with the other side's name, and how many are unread.
create function public.my_notifications() returns json language sql stable security definer set search_path = public as $$
  select json_build_object(
    'unread', (select count(*) from notifications where user_id = auth.uid() and read_at is null),
    'items', coalesce((select json_agg(x order by x.id desc) from (
      select n.id, n.kind, n.deal_id, n.year, n.created_at, n.read_at is not null as read,
             case when b.owner_user_id = auth.uid() then i.name else b.name end as name
      from notifications n left join deals d on d.id = n.deal_id left join businesses b on b.id = d.business_id left join investors i on i.id = d.investor_id
      where n.user_id = auth.uid() order by n.id desc limit 30) x), '[]'::json)) $$;

-- Marks the caller's own notifications as read, up to the newest one the page showed.
create function public.read_notifications(p_upto bigint) returns json language plpgsql security definer set search_path = public as $$
begin
  update notifications set read_at = now() where user_id = auth.uid() and id <= p_upto and read_at is null;
  return my_notifications();
end $$;

revoke all on public.notifications from public;
revoke execute on function public.add_notice(uuid, text, bigint, int), public.deal_notice(bigint, text, text, int), public.notice_review(),
  public.notice_design(), public.notice_deal(), public.notice_message(), public.notice_contract(), public.notice_payment(), public.notice_report(),
  public.my_notifications(), public.read_notifications(bigint) from public;
grant execute on function public.my_notifications(), public.read_notifications(bigint) to authenticated;

commit;
