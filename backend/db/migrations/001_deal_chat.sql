-- Chat between the investor and the business owner of one deal, and the business owner's answer to interest.
-- Run once, as one transaction, on the branch the site uses; then refresh the Data API schema cache
-- (Neon's update_data_api, or the Console). Only adds columns, an index and functions, and adds keys to my_interests().

begin;

-- The last message each side has read, for the unread count.
alter table public.deals add column biz_read_id bigint not null default 0,
                         add column inv_read_id bigint not null default 0;
create index deal_messages_deal_idx on public.deal_messages (deal_id, id);

-- Which side of a deal the caller is on: 'biz', 'inv', or null when it is not their deal. Internal: not granted.
create function public.deal_side(p_deal_id bigint) returns text language sql stable security definer set search_path = public as $$
  select case when b.owner_user_id = auth.uid() then 'biz' when i.user_id = auth.uid() then 'inv' end
  from deals d join businesses b on b.id = d.business_id join investors i on i.id = d.investor_id
  where d.id = p_deal_id $$;

-- Business owner: the investors who expressed interest, newest first, with only what investors show to businesses.
create function public.business_interests() returns json language plpgsql stable security definer set search_path = public as $$
begin
  return coalesce((select json_agg(x order by x.created_at desc) from (
    select d.id, d.status, d.amount, d.pct, d.created_at, i.name, i.neighborhood, i.strengths,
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

-- Investor: their deals, now with the number of unread messages.
create or replace function public.my_interests() returns json language plpgsql stable security definer set search_path = public as $$
begin
  return coalesce((select json_agg(x order by x.created_at desc) from (
    select d.id, d.status, d.amount, d.pct, d.created_at, b.name, b.sector, b.neighborhood,
           (select count(*) from deal_messages m where m.deal_id = d.id and m.sender <> 'inv' and m.id > d.inv_read_id) as unread
    from deals d join investors i on i.id = d.investor_id join businesses b on b.id = d.business_id
    where i.user_id = auth.uid()) x), '[]'::json);
end $$;

revoke execute on function public.deal_side(bigint), public.business_interests(), public.respond_interest(bigint, boolean),
  public.deal_chat(bigint, bigint), public.send_message(bigint, text) from public;
grant execute on function public.business_interests(), public.respond_interest(bigint, boolean),
  public.deal_chat(bigint, bigint), public.send_message(bigint, text) to authenticated;

commit;
