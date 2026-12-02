-- Append-only attachments do not mutate immutable crowd report payloads.
create table public.crowd_photo_attachments (
  report_key text not null references public.crowd_reports("reportKey") on delete cascade,
  path text primary key,
  metadata jsonb not null,
  consented_at timestamptz not null default now()
);
alter table public.crowd_photo_attachments enable row level security;
revoke all on public.crowd_photo_attachments from public, anon, authenticated;

create function public.crowd_photo_manifest(report_key text) returns jsonb
language sql stable security definer set search_path = '' as $$
 select (case when r.payload->'evidence'->'photoShareConsented' = 'true'::jsonb
   and jsonb_typeof(r.payload->'evidence'->'photos') = 'array'
   then r.payload->'evidence'->'photos' else '[]'::jsonb end) ||
   coalesce((select jsonb_agg(a.metadata order by a.path) from public.crowd_photo_attachments a
      where a.report_key = r."reportKey"), '[]'::jsonb)
 from public.crowd_reports r where r."reportKey" = report_key;
$$;
revoke all on function public.crowd_photo_manifest(text) from public, anon, authenticated;

create function public.attach_crowd_photos(report_key text, photos jsonb, consented boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.crowd_reports; p jsonb; object_path text; existing jsonb; manifest jsonb;
begin
 if auth.uid() is null or consented is distinct from true then raise exception 'Explicit photo consent required'; end if;
 if jsonb_typeof(photos) is distinct from 'array' or jsonb_array_length(photos) not between 1 and 8
    or octet_length(photos::text) > 16384 then raise exception 'Provide 1..8 photos'; end if;
 select * into r from public.crowd_reports x where x."reportKey" = report_key and x."ownerUid" = auth.uid() for update;
 if not found or r.withdrawn then raise exception 'Report unavailable'; end if;
 if not exists(select 1 from public.crowd_report_results x where x."reportKey" = report_key
     and x."resultStatus" = 'published') then raise exception 'Report not accepted'; end if;
 for p in select value from jsonb_array_elements(photos) loop
   if jsonb_typeof(p) is distinct from 'object' or coalesce(p->>'id','') !~ '^[1-9][0-9]{0,18}$'
      or coalesce(p->>'phase','') not in ('before','after','uncertain','manual','incident','interval','camera_button')
      or coalesce(p->>'sha256','') !~ '^[a-f0-9]{64}$'
      or coalesce(p->>'capturedAt','') = '' then raise exception 'Invalid photo metadata'; end if;
   perform (p->>'capturedAt')::timestamptz;
   object_path := auth.uid()::text || '/' || report_key || '/' || (p->>'id') || '.jpg';
   p := jsonb_build_object('id',p->>'id','phase',p->>'phase','capturedAt',p->>'capturedAt',
      'sha256',p->>'sha256','path',object_path);
   select a.metadata into existing from public.crowd_photo_attachments a where a.path = object_path;
   if found then
     if existing <> p then raise exception 'Attachment metadata is immutable'; end if;
     continue;
   end if;
   manifest := public.crowd_photo_manifest(report_key);
   if exists(select 1 from jsonb_array_elements(manifest) item where item->>'path' = object_path) then continue; end if;
   if jsonb_array_length(manifest) >= 8 then raise exception 'At most eight photos per report'; end if;
   insert into public.crowd_photo_attachments values(report_key,object_path,p,now());
 end loop;
 return public.crowd_photo_manifest(report_key);
end; $$;
revoke all on function public.attach_crowd_photos(text,jsonb,boolean) from public, anon;
grant execute on function public.attach_crowd_photos(text,jsonb,boolean) to authenticated;

create or replace function public.can_write_crowd_photo(object_name text) returns boolean
language sql stable security definer set search_path = '' as $$
 select exists(select 1 from public.crowd_reports r,
   jsonb_array_elements(public.crowd_photo_manifest(r."reportKey")) p
 where r."ownerUid" = auth.uid() and not r.withdrawn
   and r."reportKey" = split_part(object_name,'/',2)
   and exists(select 1 from public.crowd_report_results x where x."reportKey"=r."reportKey" and x."resultStatus"='published')
   and p->>'path' = object_name and split_part(object_name,'/',1) = auth.uid()::text);
$$;
create or replace function public.can_read_crowd_photo(object_name text) returns boolean
language sql stable security definer set search_path = '' as $$
 select exists(select 1 from public.crowd_reports r join public.shared_road_events h on h.id = r.shared_event_id,
   jsonb_array_elements(public.crowd_photo_manifest(r."reportKey")) p
 where r."reportKey" = split_part(object_name,'/',2) and r."ownerUid"::text = split_part(object_name,'/',1)
 and p->>'path' = object_name and not r.withdrawn and h.status = 'verified' and public.hazard_is_public(h.id));
$$;
create or replace function public.community_evidence(target uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
 select coalesce(jsonb_agg(grouped.photos),'[]'::jsonb) from (
   select jsonb_agg(p) as photos
   from public.crowd_reports r join public.shared_road_events h on h.id = r.shared_event_id,
     jsonb_array_elements(public.crowd_photo_manifest(r."reportKey")) p
   where auth.uid() is not null and h.id = target and h.status = 'verified'
     and public.hazard_is_public(h.id) and not r.withdrawn
     and exists(select 1 from storage.objects o where o.bucket_id = 'community-evidence' and o.name = p->>'path')
   group by r."reportKey"
 ) grouped;
$$;
