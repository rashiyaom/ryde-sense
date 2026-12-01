-- All mobile access uses the public key and the signed-in user's JWT.
create table public.user_profiles (
  uid uuid primary key references auth.users(id) on delete cascade,
  name text not null check (char_length(trim(name)) between 2 and 100),
  email text not null check (char_length(email) <= 254),
  "ageBand" text not null check ("ageBand" in ('18–24','25–34','35–44','45–54','55+','Prefer not to say')),
  "ridingExperience" text not null check ("ridingExperience" in ('Less than 1 year','1–3 years','4–7 years','8+ years','Prefer not to say')),
  "vehicleDescription" text not null check (char_length(trim("vehicleDescription")) between 2 and 120),
  "profileConsent" boolean not null check ("profileConsent"),
  "profileConsentVersion" text not null default 'profile-v1' check ("profileConsentVersion" = 'profile-v1'),
  "profileConsentedAt" timestamptz not null default now(),
  "createdAt" timestamptz not null default now()
);
create table public.crowd_reports (
  "reportKey" text primary key check (char_length("reportKey") between 1 and 200),
  "ownerUid" uuid not null references auth.users(id) on delete cascade,
  payload jsonb not null,
  "createdAt" timestamptz not null default now()
);
create table public.shared_road_events (
  id uuid primary key default gen_random_uuid(),
  "eventType" text not null default 'road_impact',
  latitude double precision not null,
  longitude double precision not null,
  status text not null check (status in ('candidate','corroborated','verified','disputed')),
  "independentDriverCount" integer not null,
  "reportCount" integer not null,
  "firstObservedAt" timestamptz not null,
  "lastObservedAt" timestamptz not null
);
create index shared_events_recent on public.shared_road_events ("lastObservedAt");
create table public.event_contributors (
  event_id uuid references public.shared_road_events(id) on delete cascade,
  owner_uid uuid references auth.users(id) on delete cascade,
  primary key (event_id, owner_uid)
);
create table public.crowd_report_results (
  "reportKey" text primary key references public.crowd_reports("reportKey") on delete cascade,
  "ownerUid" uuid not null references auth.users(id) on delete cascade,
  "resultStatus" text not null check ("resultStatus" in ('published','rejected','stale')),
  "sharedEventId" uuid references public.shared_road_events(id),
  "verificationStatus" text,
  "reasonCode" text,
  "processedAt" timestamptz not null default now()
);
alter table public.user_profiles enable row level security;
alter table public.crowd_reports enable row level security;
alter table public.shared_road_events enable row level security;
alter table public.event_contributors enable row level security;
alter table public.crowd_report_results enable row level security;
revoke all on public.user_profiles, public.crowd_reports, public.shared_road_events,
  public.event_contributors, public.crowd_report_results from anon, authenticated;
grant select on public.user_profiles, public.crowd_reports, public.shared_road_events,
  public.crowd_report_results to authenticated;
grant insert (uid, name, email, "ageBand", "ridingExperience", "vehicleDescription", "profileConsent")
  on public.user_profiles to authenticated;
create policy profile_read on public.user_profiles for select to authenticated using (uid = (select auth.uid()));
create policy profile_create on public.user_profiles for insert to authenticated
  with check (uid = (select auth.uid()) and email = (select auth.jwt()->>'email'));
create policy report_read on public.crowd_reports for select to authenticated using ("ownerUid" = (select auth.uid()));
create policy result_read on public.crowd_report_results for select to authenticated using ("ownerUid" = (select auth.uid()));
create policy shared_read on public.shared_road_events for select to authenticated using (true);
-- No client write policies for reports, results, contributors or shared hazards.

create function public.road_distance_m(lat1 double precision, lon1 double precision, lat2 double precision, lon2 double precision)
returns double precision language sql immutable strict set search_path = '' as $$
  select 12742017.6 * asin(least(1.0, sqrt(
    power(sin(radians(lat2-lat1)/2),2) + cos(radians(lat1))*cos(radians(lat2))*power(sin(radians(lon2-lon1)/2),2)
  )));
$$;

-- Transactional, authenticated, idempotent submission. Serialization also prevents
-- simultaneous first reports creating two candidates for the same hazard.
create function public.submit_crowd_report(report jsonb)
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
  exception when others then reason := 'invalid_payload';
  end;
  if reason is not null then null;
  elsif report->>'eventType' is distinct from 'road_impact' then reason := 'unsupported_event_type';
  elsif lat is null or lon is null or not (lat between -90 and 90 and lon between -180 and 180) then reason := 'invalid_location';
  elsif accuracy is null or not (accuracy > 0 and accuracy <= 15) then reason := 'invalid_gps_accuracy';
  elsif report->>'source' is null or report->>'source' not in ('ml','camera','voice','manual')
    or coalesce(length(trim(report->>'evidenceKind')),0) = 0 then reason := 'invalid_evidence_source';
  elsif report->'driverConfirmed' is distinct from 'true'::jsonb or report->'locationShareConsented' is distinct from 'true'::jsonb then reason := 'missing_confirmation_or_consent';
  elsif confidence is not null and not (confidence between 0 and 1) then reason := 'invalid_confidence';
  elsif observed is null or not isfinite(observed) or observed > now() + interval '5 minutes' then reason := 'invalid_observation_time';
  elsif observed < now() - interval '30 days' then reason := 'stale_report';
  end if;
  insert into public.crowd_reports ("reportKey", "ownerUid", payload) values (report_key, actor, report);
  if reason is not null then
    insert into public.crowd_report_results ("reportKey", "ownerUid", "resultStatus", "reasonCode")
      values (report_key, actor, case when reason = 'stale_report' then 'stale' else 'rejected' end, reason);
    return;
  end if;
  select * into hazard from public.shared_road_events
    where "lastObservedAt" >= now() - interval '30 days'
      and public.road_distance_m(lat, lon, latitude, longitude) <= 35
    order by public.road_distance_m(lat, lon, latitude, longitude), id limit 1;
  if not found then
    insert into public.shared_road_events (latitude, longitude, status, "independentDriverCount", "reportCount", "firstObservedAt", "lastObservedAt")
      values (lat, lon, 'candidate', 0, 0, observed, observed) returning * into hazard;
  end if;
  insert into public.event_contributors values (hazard.id, actor) on conflict do nothing;
  get diagnostics new_driver = row_count;
  update public.shared_road_events set
    "independentDriverCount" = "independentDriverCount" + new_driver,
    "reportCount" = "reportCount" + 1,
    "firstObservedAt" = least("firstObservedAt", observed),
    "lastObservedAt" = greatest("lastObservedAt", observed),
    status = case when "independentDriverCount" + new_driver >= 3 then 'verified'
      when "independentDriverCount" + new_driver >= 2 then 'corroborated' else 'candidate' end
    where id = hazard.id returning * into hazard;
  insert into public.crowd_report_results ("reportKey", "ownerUid", "resultStatus", "sharedEventId", "verificationStatus")
    values (report_key, actor, 'published', hazard.id, hazard.status);
end;
$$;
revoke all on function public.submit_crowd_report(jsonb) from public, anon;
grant execute on function public.submit_crowd_report(jsonb) to authenticated;

create function public.nearby_road_events(lat double precision, lon double precision)
returns setof public.shared_road_events language sql stable security invoker set search_path = '' as $$
  select * from public.shared_road_events
  where lat between -90 and 90 and lon between -180 and 180
    and status in ('candidate','corroborated','verified')
    and "lastObservedAt" >= now() - interval '30 days'
    and public.road_distance_m(lat, lon, latitude, longitude) <= 10000
  order by public.road_distance_m(lat, lon, latitude, longitude), id limit 200;
$$;
revoke all on function public.nearby_road_events(double precision, double precision) from public, anon;
grant execute on function public.nearby_road_events(double precision, double precision) to authenticated;
