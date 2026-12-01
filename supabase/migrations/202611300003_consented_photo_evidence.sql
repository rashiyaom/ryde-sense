-- A separate, private bucket for explicitly consented event photos.
create function public.can_write_crowd_photo(object_name text) returns boolean
language sql stable security definer set search_path = '' as $$
 select exists(select 1 from public.crowd_reports r,
   jsonb_array_elements(case when jsonb_typeof(r.payload->'evidence'->'photos')='array'
     then r.payload->'evidence'->'photos' else '[]'::jsonb end) p
 where r."ownerUid" = auth.uid() and not r.withdrawn
   and exists(select 1 from public.crowd_report_results x where x."reportKey"=r."reportKey" and x."resultStatus"='published')
   and r.payload->'evidence'->'photoShareConsented' = 'true'::jsonb
   and jsonb_array_length(r.payload->'evidence'->'photos') <= 8
   and r."reportKey" = split_part(object_name,'/',2)
   and r."ownerUid"::text = split_part(object_name,'/',1)
   and p->>'path' = object_name);
$$;
create function public.can_read_crowd_photo(object_name text) returns boolean
language sql stable security definer set search_path = '' as $$
 select exists(select 1 from public.crowd_reports r join public.shared_road_events h on h.id = r.shared_event_id,
   jsonb_array_elements(case when jsonb_typeof(r.payload->'evidence'->'photos')='array'
     then r.payload->'evidence'->'photos' else '[]'::jsonb end) p
 where r."reportKey" = split_part(object_name,'/',2) and r."ownerUid"::text = split_part(object_name,'/',1)
 and p->>'path' = object_name and r.payload->'evidence'->'photoShareConsented' = 'true'::jsonb
 and not r.withdrawn and h.status = 'verified' and public.hazard_is_public(h.id));
$$;
revoke all on function public.can_write_crowd_photo(text), public.can_read_crowd_photo(text) from public, anon;
grant execute on function public.can_write_crowd_photo(text), public.can_read_crowd_photo(text) to authenticated;

do $$ begin
 if to_regclass('storage.buckets') is not null then
  insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
    values('community-evidence','community-evidence',false,10485760,array['image/jpeg']) on conflict(id) do update set public=false,file_size_limit=10485760,allowed_mime_types=array['image/jpeg'];
  execute $policy$create policy crowd_photo_insert on storage.objects for insert to authenticated
    with check(bucket_id = 'community-evidence' and public.can_write_crowd_photo(name))$policy$;
  execute $policy$create policy crowd_photo_update on storage.objects for update to authenticated
    using(bucket_id = 'community-evidence' and public.can_write_crowd_photo(name))
    with check(bucket_id = 'community-evidence' and public.can_write_crowd_photo(name))$policy$;
  execute $policy$create policy crowd_photo_read on storage.objects for select to authenticated
    using(bucket_id = 'community-evidence' and (split_part(name,'/',1) = auth.uid()::text or public.can_read_crowd_photo(name)))$policy$;
  execute $policy$create policy crowd_photo_delete on storage.objects for delete to authenticated
    using(bucket_id = 'community-evidence' and split_part(name,'/',1) = auth.uid()::text)$policy$;
 end if;
end $$;

create function public.community_evidence(target uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
 select coalesce(jsonb_agg(r.payload->'evidence'->'photos'),'[]'::jsonb)
 from public.crowd_reports r join public.shared_road_events h on h.id = r.shared_event_id
 where auth.uid() is not null and h.id = target and h.status = 'verified'
 and public.hazard_is_public(h.id) and not r.withdrawn
 and r.payload->'evidence'->'photoShareConsented' = 'true'::jsonb
 and jsonb_typeof(r.payload->'evidence'->'photos')='array';
$$;
revoke all on function public.community_evidence(uuid) from public, anon;
grant execute on function public.community_evidence(uuid) to authenticated;
