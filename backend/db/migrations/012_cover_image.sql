-- A cover image on a business's page: one of the page's photos, shown at the top instead of the drawn shop.
-- Run once, as one transaction, after 009; then refresh the Data API schema cache (Neon's update_data_api). No table
-- changes and no existing design changes. Until it runs, the page does not offer a cover ('covers' in my_design).

begin;

create or replace function public.design_valid(d jsonb) returns boolean language sql immutable set search_path = public as $$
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

create or replace function public.my_design() returns json language sql stable security definer set search_path = public as $$
  select json_build_object('design', d.design, 'status', coalesce(d.status, 'none'), 'version', coalesce(d.version, 0), 'note', d.note, 'submitted_at', d.submitted_at, 'covers', true,
    'photos', coalesce((select json_agg(json_build_object('id', p.id, 'caption', p.caption, 'live', p.live, 'removed', p.removed) order by p.id)
                        from business_photos p where p.business_id = b.id), '[]'::json))
  from businesses b left join business_designs d on d.business_id = b.id where b.owner_user_id = auth.uid() $$;

create or replace function public.save_design(p_design jsonb, p_send boolean) returns json language plpgsql security definer set search_path = public as $$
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

-- A photo that is removed also stops being the cover of the working version.
create or replace function public.remove_photo(p_id bigint) returns json language plpgsql security definer set search_path = public as $$
declare bid text := edit_design();
begin
  update business_photos set removed = true where id = p_id and business_id = bid and not removed;
  if not found then raise exception 'NOT_FOUND'; end if;
  update business_designs set design = design - 'cover' where business_id = bid and design->'cover'->>'id' = p_id::text;
  delete from business_photos where id = p_id and not live;
  return my_design();
end $$;

commit;
