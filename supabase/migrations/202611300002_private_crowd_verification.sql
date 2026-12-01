-- Private observations become public only after two independent recent confirmations.
alter table public.shared_road_events add column heading_deg double precision;
alter table public.crowd_reports add column shared_event_id uuid references public.shared_road_events(id);
alter table public.crowd_reports add column withdrawn boolean not null default false;
update public.crowd_reports r set shared_event_id = x."sharedEventId"
from public.crowd_report_results x where x."reportKey" = r."reportKey";
create index crowd_reports_hazard on public.crowd_reports(shared_event_id);
create index crowd_reports_owner_time on public.crowd_reports("ownerUid", "createdAt");

create table public.hazard_absence_votes (
  event_id uuid references public.shared_road_events(id) on delete cascade,
  owner_uid uuid references auth.users(id) on delete cascade,
  observed_at timestamptz not null default now(),
  primary key(event_id, owner_uid)
);
alter table public.hazard_absence_votes enable row level security;
revoke all on public.hazard_absence_votes from anon, authenticated;

create function public.refresh_hazard(target uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare n integer; reports integer; absent integer;
begin
  select count(distinct "ownerUid"), count(*) into n, reports from public.crowd_reports
  where shared_event_id = target and not withdrawn
    and (payload->>'observedAtUtc')::timestamptz >= now() - interval '30 days';
  select count(*) into absent from public.hazard_absence_votes v
  where event_id = target and observed_at > now() - interval '30 days'
    and not exists (select 1 from public.crowd_reports r where r.shared_event_id = target
      and r."ownerUid" = v.owner_uid and not r.withdrawn
      and (r.payload->>'observedAtUtc')::timestamptz > v.observed_at);
  update public.shared_road_events set "independentDriverCount" = n, "reportCount" = reports,
    status = case when absent >= 2 then 'disputed' when n >= 2 then 'verified' else 'candidate' end
    where id = target;
  update public.crowd_report_results set "verificationStatus" =
    (select status from public.shared_road_events where id = target) where "sharedEventId" = target;
end; $$;
revoke all on function public.refresh_hazard(uuid) from public, anon, authenticated;

create function public.hazard_is_public(target uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select count(distinct r."ownerUid") >= 2 from public.crowd_reports r
  where r.shared_event_id = target and not r.withdrawn
    and (r.payload->>'observedAtUtc')::timestamptz >= now() - interval '30 days';
$$;
revoke all on function public.hazard_is_public(uuid) from public, anon;
grant execute on function public.hazard_is_public(uuid) to authenticated;
drop policy shared_read on public.shared_road_events;
create policy shared_read on public.shared_road_events for select to authenticated using (
  status = 'verified' and "lastObservedAt" >= now() - interval '30 days'
  and public.hazard_is_public(id)
);
create or replace function public.submit_crowd_report(report jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := auth.uid();
  report_key text := report->>'reportKey';
  previous public.crowd_reports;
  hazard public.shared_road_events;
  lat double precision;
  lon double precision;
  accuracy double precision;
  confidence double precision;
  observed timestamptz;
  reason text;
  new_driver integer;
  kind text := report->>'eventType';
  heading double precision;
begin
  if actor is null or (report->>'ownerUid') is distinct from actor::text then
    raise exception 'Report owner must match the signed-in user' using errcode = '42501';
  end if;
  if jsonb_typeof(report) <> 'object' or report_key is null or char_length(report_key) not between 1 and 200
    or octet_length(report::text) > 65536 then raise exception 'Invalid report payload'; end if;
  perform pg_advisory_xact_lock(73918261129);
  select * into previous from public.crowd_reports where "reportKey" = report_key;
  if found then
    if previous."ownerUid" <> actor or previous.payload <> report then
      raise exception 'Reports are immutable' using errcode = '42501';
    end if;
    return;
  end if;
  begin
    lat := (report->>'latitude')::double precision;
    lon := (report->>'longitude')::double precision;
    accuracy := (report->>'horizontalAccuracyM')::double precision;
    confidence := (report->>'evidenceConfidence')::double precision;
    observed := (report->>'observedAtUtc')::timestamptz;
    heading := (report->>'headingDeg')::double precision;
  exception when others then reason := 'invalid_payload';
  end;
  if reason is not null then null;
  elsif kind is null or kind not in ('road_impact','bump','pothole','hazard','turn','braking','acceleration') then reason := 'unsupported_event_type';
  elsif lat is null or lon is null or not (lat between -90 and 90 and lon between -180 and 180) then reason := 'invalid_location';
  elsif accuracy is null or not (accuracy > 0 and accuracy <= 15) then reason := 'invalid_gps_accuracy';
  elsif report->>'source' is null or report->>'source' not in ('ml','camera','voice','manual')
    or coalesce(length(trim(report->>'evidenceKind')),0) = 0 then reason := 'invalid_evidence_source';
  elsif report->'driverConfirmed' is distinct from 'true'::jsonb or report->'locationShareConsented' is distinct from 'true'::jsonb then reason := 'missing_confirmation_or_consent';
  elsif heading is not null and not (heading >= 0 and heading < 360) then reason := 'invalid_heading';
  elsif confidence is not null and not (confidence between 0 and 1) then reason := 'invalid_confidence';
  elsif observed is null or not isfinite(observed) or observed > now() + interval '5 minutes' then reason := 'invalid_observation_time';
  elsif observed < now() - interval '30 days' then reason := 'stale_report';
  end if;
  if (select count(*) from public.crowd_reports where "ownerUid" = actor and "createdAt" > now() - interval '1 hour') >= 60 then
    raise exception 'Hourly report limit reached; retry later' using errcode = 'P0001';
  end if;
  insert into public.crowd_reports ("reportKey", "ownerUid", payload) values (report_key, actor, report);
  if reason is not null then
    insert into public.crowd_report_results ("reportKey", "ownerUid", "resultStatus", "reasonCode")
      values (report_key, actor, case when reason = 'stale_report' then 'stale' else 'rejected' end, reason);
    return;
  end if;
  select * into hazard from public.shared_road_events
    where "lastObservedAt" >= now() - interval '30 days'
      and "eventType" = kind
      and (heading is null or heading_deg is null or least(abs(heading-heading_deg),360-abs(heading-heading_deg)) <= 60)
      and public.road_distance_m(lat, lon, latitude, longitude) <= 25
    order by public.road_distance_m(lat, lon, latitude, longitude), id limit 1;
  if not found then
    insert into public.shared_road_events ("eventType", heading_deg, latitude, longitude, status, "independentDriverCount", "reportCount", "firstObservedAt", "lastObservedAt")
      values (kind, heading, lat, lon, 'candidate', 0, 0, observed, observed) returning * into hazard;
  end if;
  insert into public.event_contributors values (hazard.id, actor) on conflict do nothing;
  get diagnostics new_driver = row_count;
  update public.shared_road_events set
    "firstObservedAt" = least("firstObservedAt", observed),
    "lastObservedAt" = greatest("lastObservedAt", observed)
    where id = hazard.id;
  update public.crowd_reports set shared_event_id = hazard.id where "reportKey" = report_key;
  perform public.refresh_hazard(hazard.id);
  select * into hazard from public.shared_road_events where id = hazard.id;
  insert into public.crowd_report_results ("reportKey", "ownerUid", "resultStatus", "sharedEventId", "verificationStatus")
    values (report_key, actor, 'published', hazard.id, hazard.status);
end;
$$;

create or replace function public.nearby_road_events(lat double precision, lon double precision)
returns setof public.shared_road_events language sql stable security invoker set search_path = '' as $$
  select * from public.shared_road_events
  where lat between -90 and 90 and lon between -180 and 180
    and status = 'verified' and "lastObservedAt" >= now() - interval '30 days'
    and public.road_distance_m(lat, lon, latitude, longitude) <= 10000
  order by public.road_distance_m(lat, lon, latitude, longitude), id limit 200;
$$;

create function public.community_report_statuses() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
    'reportKey', x."reportKey", 'resultStatus', x."resultStatus", 'sharedEventId', x."sharedEventId",
    'verificationStatus', case when r.withdrawn then 'withdrawn'
       when h.status = 'disputed' then 'disputed'
       when public.hazard_is_public(h.id) then 'verified' when h.id is not null then 'candidate' else x."verificationStatus" end,
    'reasonCode', x."reasonCode"))
    from public.crowd_report_results x join public.crowd_reports r using ("reportKey")
    left join public.shared_road_events h on h.id = x."sharedEventId"
    where x."ownerUid" = auth.uid()), '[]'::jsonb);
end; $$;
revoke all on function public.community_report_statuses() from public, anon;
grant execute on function public.community_report_statuses() to authenticated;

create function public.withdraw_crowd_report(report_key text) returns void
language plpgsql security definer set search_path = '' as $$
declare target uuid;
begin
  perform pg_advisory_xact_lock(73918261129);
  update public.crowd_reports set withdrawn = true
    where "reportKey" = report_key and "ownerUid" = auth.uid() returning shared_event_id into target;
  if not found then raise exception 'Report not found' using errcode = '42501'; end if;
  if target is not null then perform public.refresh_hazard(target); end if;
end; $$;
revoke all on function public.withdraw_crowd_report(text) from public, anon;
grant execute on function public.withdraw_crowd_report(text) to authenticated;

create function public.report_hazard_absent(target uuid, lat double precision, lon double precision, accuracy double precision)
returns void language plpgsql security definer set search_path = '' as $$
declare h public.shared_road_events;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  perform pg_advisory_xact_lock(73918261129);
  select * into h from public.shared_road_events where id = target;
  if not found or lat is null or lon is null or accuracy is null or not
    (lat between -90 and 90 and lon between -180 and 180 and accuracy > 0 and accuracy <= 15)
    or public.road_distance_m(lat, lon, h.latitude, h.longitude) > 50 then
    raise exception 'A precise current location within 50m is required';
  end if;
  if (select count(*) from public.hazard_absence_votes where owner_uid = auth.uid()
      and observed_at > now() - interval '1 hour') >= 60 then raise exception 'Hourly limit reached'; end if;
  insert into public.hazard_absence_votes values (target, auth.uid(), now())
    on conflict(event_id, owner_uid) do update set observed_at = excluded.observed_at;
  perform public.refresh_hazard(target);
end; $$;
revoke all on function public.report_hazard_absent(uuid,double precision,double precision,double precision) from public, anon;
grant execute on function public.report_hazard_absent(uuid,double precision,double precision,double precision) to authenticated;

-- Recalculate existing records; candidates remain private under the new RLS.
do $$ declare h record; begin for h in select id from public.shared_road_events loop
  perform public.refresh_hazard(h.id); end loop; end $$;

