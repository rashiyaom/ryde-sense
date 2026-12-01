-- Owner lock protects rate limits across kinds. Kind lock protects spatial matching
-- without cell-boundary races. Always acquire owner before kind to avoid deadlocks.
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
  perform pg_advisory_xact_lock(hashtextextended('crowd-owner:' || actor::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('crowd-kind:' || coalesce(kind, ''), 0));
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

create or replace function public.withdraw_crowd_report(report_key text) returns void
language plpgsql security definer set search_path = '' as $$
declare target uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('crowd-owner:' || auth.uid()::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('crowd-kind:' || coalesce((select payload->>'eventType' from public.crowd_reports where "reportKey" = report_key and "ownerUid" = auth.uid()), ''), 0));
  update public.crowd_reports set withdrawn = true
    where "reportKey" = report_key and "ownerUid" = auth.uid() returning shared_event_id into target;
  if not found then raise exception 'Report not found' using errcode = '42501'; end if;
  if target is not null then perform public.refresh_hazard(target); end if;
end; $$;

create or replace function public.report_hazard_absent(target uuid, lat double precision, lon double precision, accuracy double precision)
returns void language plpgsql security definer set search_path = '' as $$
declare h public.shared_road_events;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  perform pg_advisory_xact_lock(hashtextextended('crowd-owner:' || auth.uid()::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('crowd-kind:' || coalesce((select "eventType" from public.shared_road_events where id = target), ''), 0));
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
