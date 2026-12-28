-- A business's own design: colors, sign and decorations the owner picks, and photos; the team approves the whole page at once.
-- Run once, as one transaction, on the branch the site uses; then refresh the Data API schema cache (Neon's
-- update_data_api). Needs 006 (investor_feed is replaced with the same function plus two columns). Until it runs, the
-- design button is hidden and every business keeps the automatic look.

begin;

-- What the owner picked. null = the automatic look, worked out on the page from the profile.
-- Only names from fixed lists are stored, never colors, addresses or code.
create function public.design_valid(d jsonb) returns boolean language sql immutable set search_path = public as $$
  select d is null or coalesce(jsonb_typeof(d) = 'object'
    and (select count(*) from jsonb_object_keys(d)) = 4
    and d->>'color' in ('sea','rose','garden','plum','sun','stone','brick','coal') and jsonb_typeof(d->'color') = 'string'
    and d->>'sign' in ('plain','old','fun','thin') and jsonb_typeof(d->'sign') = 'string'
    and jsonb_typeof(d->'night') = 'boolean' and jsonb_typeof(d->'deco') = 'array'
    and jsonb_array_length(case when jsonb_typeof(d->'deco') = 'array' then d->'deco' else '[]' end) <= 6
    and d->'deco' <@ '["lights","pots","cat","board","table","flags"]'::jsonb, false) $$;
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
  select json_build_object('design', d.design, 'status', coalesce(d.status, 'none'), 'version', coalesce(d.version, 0), 'note', d.note, 'submitted_at', d.submitted_at,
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

commit;
