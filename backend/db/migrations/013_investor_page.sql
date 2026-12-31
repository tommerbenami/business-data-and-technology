-- The investor's own page: a picture, colors and a few words, for owners of businesses the investor showed interest in.
-- Run once, as one transaction, after 010 and 012; then refresh the Data API schema cache (Neon's update_data_api).
-- It only adds: one empty column on investors, two tables and their functions, and replaces get_photo and
-- business_interests. Until it runs, the page does not offer it.

begin;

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

commit;
